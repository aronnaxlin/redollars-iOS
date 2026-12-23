import Foundation
import OSLog

/// WebSocket 客户端（对标 Android 的 `DollarsWs.kt`）。
///
/// ⚠️ **生命周期必须挂在 App/Scene 级，不能绑到任何单个视图。**
/// Phase 0 踩过：把接收循环绑在 `View.onDisappear` 上，切换标签页即被取消 ——
/// 症状是发送正常、心跳照发、连接看似活着，但再也收不到任何帧。
actor DollarsSocket {

    private let logger = Logger(subsystem: "mk.ry.redollars", category: "socket")

    private var task: URLSessionWebSocketTask?
    private var receiveLoop: Task<Void, Never>?
    private var heartbeat: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    /// Frames go out in order, the handshake first, so identify always precedes pending_message.
    private var outgoing: Task<Void, Never>?
    private var reconnectAttempts = 0
    /// Handshake finished on the current socket. pending_message waits for this.
    private var handshakeReady = false
    private var pendingRegistrations: [PendingRegistration] = []
    private var inFlightPending: PendingRegistration?

    private let continuation: AsyncStream<WsEvent>.Continuation
    private var uid: String?
    private var isStopping = false

    private var lastInboundAt = ContinuousClock.now

    /// 开启 presence 分享后的资料（供 `join` 帧携带）。非 nil 即「已授权分享在线/打字状态」。
    /// 断线重连时据此重发 join —— 否则重连后打字状态又发不出去了。
    private var presenceProfile: (name: String?, avatar: String?)?
    private var isListenJoined = false

    /// 事件流。调用方持有一份，**App 生命周期内长驻消费**。
    nonisolated let events: AsyncStream<WsEvent>

    init() {
        let (stream, continuation) = AsyncStream<WsEvent>.makeStream(bufferingPolicy: .bufferingNewest(256))
        self.events = stream
        self.continuation = continuation
    }

    // MARK: - 生命周期

    /// 连接。`uid` 可为 nil（未登录时），拿到之后用 `updateUID(_:)` 补发 identify。
    func connect(uid: String?) {
        self.uid = uid
        isStopping = false
        openSocket()
    }

    func disconnect() {
        isStopping = true
        reconnectTask?.cancel()
        reconnectTask = nil
        failPendingRegistrations()
        teardown()
        logger.info("WS 主动断开")
    }

    /// 回到前台时强制重连。
    /// ⚠️ 后台期间系统会挂起进程、关掉 socket，但 `receive()` **不一定已经抛错**（进程被冻结，
    /// 错误还没送达）—— 于是既不重连、也收不到新帧，界面停在离线那一刻。前台主动重开兜底。
    /// `openSocket` 内部 `teardown()` 会取消旧 receive loop，配合 catch 里的 `!Task.isCancelled`
    /// 守卫，杜绝旧 loop 抛错后再排一个竞争的重连。
    func reconnect() {
        guard !isStopping else { return }
        reconnectTask?.cancel()
        reconnectTask = nil
        logger.info("WS 前台强制重连")
        openSocket()
    }

    /// 拿到 uid 后补发 identify。
    /// ⚠️ 冷启动时 uid 必然为空（来自页面 JS），此时只能发不带 uid 的 identify，
    /// 而后端按 uid + 内容哈希登记 pending —— 不补发则 tempId 永不回传。
    func updateUID(_ uid: String) async {
        guard self.uid != uid else { return }
        presenceProfile = nil
        self.uid = uid
        send(.identify(uid: uid))
        logger.info("已补发带 uid 的 identify")
    }

    /// 开启 presence 分享：记录资料并立即发 `join`（若已连接）。
    /// 之后本连接才能收发打字/在线状态（见 `WsCommand.join` 注释）。
    func enablePresence(uid: String, name: String?, avatar: String?) async {
        self.uid = uid
        presenceProfile = (name: name, avatar: avatar)
        send(.join(uid: uid, name: name, avatar: avatar))
        logger.info("已发送 join，开启 presence 分享")
    }

    /// 关闭 presence 分享（隐私开关关掉时）。后续不再随连接重发 join。
    func disablePresence() {
        presenceProfile = nil
    }

    /// The server keeps a socket's identity and presence until it closes, so signing out reopens anonymously.
    func signOut() {
        uid = nil
        presenceProfile = nil
        guard !isStopping, task != nil else { return }
        reconnectTask?.cancel()
        reconnectTask = nil
        openSocket()
    }

    func setListenJoined(_ joined: Bool) async {
        guard joined != isListenJoined else { return }
        isListenJoined = joined
        send(joined ? .listenJoin : .listenLeave)
    }

    // MARK: - 发送

    func send(_ command: WsCommand) {
        guard let socket = task else { return }
        let previous = outgoing
        outgoing = Task { [weak self] in
            await previous?.value
            await self?.transmit(command.json, on: socket)
        }
    }

    /// 等到 `pending_message` 真正写出。socket 断开时排队，重连并完成 handshake 后再发。
    func registerPendingMessage(tempID: String, content: String) async -> Bool {
        let id = UUID()
        let json = WsCommand.pendingMessage(tempID: tempID, content: content).json
        return await withCheckedContinuation { continuation in
            pendingRegistrations.append(PendingRegistration(id: id, json: json, continuation: continuation))
            if task == nil, !isStopping { scheduleReconnect() }
            flushPendingRegistrations()
            Task { [weak self] in
                try? await Task.sleep(for: AppConfig.pendingTransmitTimeout)
                await self?.timeoutPendingRegistration(id)
            }
        }
    }

    /// A failure on a socket that has since been replaced is our own teardown, not a broken link.
    @discardableResult
    private func transmit(_ text: String, on socket: URLSessionWebSocketTask) async -> Bool {
        guard socket === task else { return false }
        do {
            try await socket.send(.string(text))
            return true
        } catch {
            guard socket === task, !isStopping else { return false }
            logger.error("WS 发送失败：\(error.localizedDescription, privacy: .public)")
            scheduleReconnect()
            return false
        }
    }

    // MARK: - 内部

    private func openSocket() {
        teardown()
        handshakeReady = false

        let socket = URLSession.shared.webSocketTask(with: AppConfig.websocket)
        task = socket
        socket.resume()
        logger.info("WS 连接中")

        var frames: [String] = []
        if let uid {
            frames.append(WsCommand.identify(uid: uid).json)
            // 已授权分享 presence → 重发 join，重连后打字/在线状态才继续可用。
            if let presenceProfile {
                frames.append(WsCommand.join(uid: uid, name: presenceProfile.name, avatar: presenceProfile.avatar).json)
            }
        } else {
            // 未登录也能读，identify 不带 uid
            frames.append(#"{"type":"identify"}"#)
        }
        if isListenJoined { frames.append(WsCommand.listenJoin.json) }
        outgoing = Task { [weak self] in
            for frame in frames {
                guard let self, await self.transmit(frame, on: socket) else { return }
            }
            await self?.didHandshake(on: socket)
        }

        lastInboundAt = .now
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: AppConfig.heartbeatInterval)
                guard !Task.isCancelled, let self else { break }
                if await self.isLinkStale() {
                    await self.handleStaleLink()
                    break
                }
                await self.send(.ping)
            }
        }

        receiveLoop = Task { [weak self] in
            await self?.runReceiveLoop()
        }
    }

    private func didHandshake(on socket: URLSessionWebSocketTask) {
        guard socket === task else { return }
        reconnectAttempts = 0
        handshakeReady = true
        continuation.yield(.connected)
        flushPendingRegistrations()
    }

    private func runReceiveLoop() async {
        guard let task else { return }
        while !Task.isCancelled {
            do {
                let message = try await task.receive()
                switch message {
                case .string(let text):
                    handle(text)
                case .data(let data):
                    handle(String(decoding: data, as: UTF8.self))
                @unknown default:
                    break
                }
            } catch {
                // `!Task.isCancelled`：本 loop 被 `teardown()` 主动取消（重连/前台重开）时，
                // 旧 socket 的 receive 会抛错 —— 若不拦，就会再排一个重连，把刚开的新 socket
                // 拆掉，形成「每 reconnectDelay 自我重连」的风暴。取消是我方主动行为，不补重连。
                guard !isStopping, !Task.isCancelled else { return }
                logger.error("WS 接收中断：\(error.localizedDescription, privacy: .public)")
                scheduleReconnect()
                return
            }
        }
    }

    private func isLinkStale() -> Bool {
        ContinuousClock.now - lastInboundAt > AppConfig.heartbeatInterval * 2 + .seconds(5)
    }

    private func handleStaleLink() {
        guard !isStopping else { return }
        logger.error("WS 看门狗：超过两个心跳周期无任何回帧，重连")
        teardown()
        scheduleReconnect()
    }

    private func handle(_ text: String) {
        lastInboundAt = .now
        do {
            let event = try WsEventDecoder.decode(text)
            if case .unhandled(let type, _) = event {
                logger.debug("未建模的帧类型：\(type, privacy: .public)")
            }
            continuation.yield(event)
        } catch {
            logger.error("帧解码失败：\(error.localizedDescription, privacy: .public)")
        }
    }

    private func scheduleReconnect() {
        guard !isStopping, reconnectTask == nil else { return }
        continuation.yield(.connectionLost)
        let delay = min(AppConfig.reconnectDelay * (1 << min(reconnectAttempts, 4)), .seconds(30))
        reconnectAttempts += 1
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled else { return }
            await self.performReconnect()
        }
    }

    private func performReconnect() {
        reconnectTask = nil
        guard !isStopping else { return }
        logger.info("WS 重连")
        openSocket()
    }

    private func teardown() {
        handshakeReady = false
        outgoing?.cancel()
        outgoing = nil
        heartbeat?.cancel()
        heartbeat = nil
        receiveLoop?.cancel()
        receiveLoop = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
    }

    private func flushPendingRegistrations() {
        guard handshakeReady, task != nil, !pendingRegistrations.isEmpty else { return }
        let previous = outgoing
        outgoing = Task { [weak self] in
            await previous?.value
            await self?.drainPendingRegistrations()
        }
    }

    private func drainPendingRegistrations() async {
        guard handshakeReady, let socket = task else { return }
        while let item = pendingRegistrations.first {
            pendingRegistrations.removeFirst()
            if item.isFinished { continue }
            if Task.isCancelled {
                pendingRegistrations.insert(item, at: 0)
                return
            }
            inFlightPending = item
            let ok = await transmit(item.json, on: socket)
            if inFlightPending === item { inFlightPending = nil }
            if item.isFinished { continue }
            if ok {
                item.resume(true)
            } else {
                pendingRegistrations.insert(item, at: 0)
                if !isStopping, task == nil { scheduleReconnect() }
                return
            }
        }
    }

    private func timeoutPendingRegistration(_ id: UUID) {
        if let item = inFlightPending, item.id == id {
            inFlightPending = nil
            logger.error("pending_message 超时仍未写出")
            item.resume(false)
            return
        }
        guard let index = pendingRegistrations.firstIndex(where: { $0.id == id }) else { return }
        let item = pendingRegistrations.remove(at: index)
        logger.error("pending_message 超时仍未写出")
        item.resume(false)
    }

    private func failPendingRegistrations() {
        if let item = inFlightPending {
            inFlightPending = nil
            item.resume(false)
        }
        let batch = pendingRegistrations
        pendingRegistrations.removeAll()
        for item in batch {
            item.resume(false)
        }
    }
}

private final class PendingRegistration {
    let id: UUID
    let json: String
    private var continuation: CheckedContinuation<Bool, Never>?

    init(id: UUID, json: String, continuation: CheckedContinuation<Bool, Never>) {
        self.id = id
        self.json = json
        self.continuation = continuation
    }

    var isFinished: Bool { continuation == nil }

    func resume(_ ok: Bool) {
        continuation?.resume(returning: ok)
        continuation = nil
    }
}
