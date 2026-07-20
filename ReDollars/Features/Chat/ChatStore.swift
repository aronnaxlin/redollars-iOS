import Foundation
import Observation
import OSLog

/// UI 的唯一状态源。所有 actor 的产出在此汇聚成 `@MainActor @Observable` 状态。
///
/// Phase 1 当前范围：WS 接入 + REST 首屏 + 在线人数节流。
/// 尚未接入：SwiftData 缓存、补洞合并、发送闭环（依次在后续任务落地）。
@MainActor
@Observable
final class ChatStore {

    private let logger = Logger(subsystem: "mk.ry.redollars", category: "store")

    private let rest = RestClient()
    private let socket = DollarsSocket()

    /// WebView 引擎由 `BangumiSession` 持有 —— 发帖需要它，启动时注入
    @ObservationIgnored
    private weak var engine: BangumiWebEngine?

    func attach(engine: BangumiWebEngine) {
        self.engine = engine
    }

    private var consumeTask: Task<Void, Never>?
    private var onlineCountDebounce: Task<Void, Never>?

    // MARK: - 对 UI 暴露的状态

    private(set) var messages: [MessageDTO] = []

    /// ⚠️ 分组结果**在此缓存**，不要放在 View 的计算属性里。
    /// 放在 View 里会在每次视图更新时重算（在线人数每秒变一次就会触发），
    /// 导致 `AsyncImage` 被反复重建、正在进行的图片请求被取消（NSURLError -999），
    /// 头像永远加载不出来。只在 messages 真正变化时重算。
    private(set) var displayItems: [MessageGrouping.Item] = []

    /// 发送中的乐观气泡，按 tempID 索引
    private(set) var outbox: [String: OutboxEntry] = [:]
    /// 已节流。原始帧约 0.7 帧/秒，直接驱动 UI 会拖累列表渲染（`SPIKE.md` §3）。
    private(set) var onlineCount: Int = 0
    private(set) var connectionState: ConnectionState = .idle
    private(set) var typingUsers: [String: String] = [:]   // uid → nickname

    /// 当前登录用户的 uid。决定气泡左右对齐，并透传给 WS 的 identify。
    private(set) var currentUID: Int64?

    /// 登录态变化时调用。
    /// ⚠️ 必须把 uid 补发给 WS —— 后端按 uid + 内容哈希登记 pending_message，
    /// 不带 uid 时 tempId 永不回传，发送闭环会静默失败（`SPIKE.md` §2 坑 4）。
    func applySignedInUID(_ uid: Int64?) async {
        guard currentUID != uid else { return }
        currentUID = uid
        rebuildDisplayItems()
        if let uid {
            await socket.updateUID(String(uid))
        }
    }

    enum ConnectionState: Equatable {
        case idle
        case connecting
        case live
        case failed(String)
    }

    // MARK: - 启动

    func start() async {
        guard consumeTask == nil else { return }
        connectionState = .connecting

        await loadInitialMessages()

        let stream = socket.events
        consumeTask = Task { [weak self] in
            for await event in stream {
                await self?.apply(event)
            }
        }
        await socket.connect(uid: currentUID.map(String.init))
    }

    func stop() async {
        consumeTask?.cancel()
        consumeTask = nil
        await socket.disconnect()
        connectionState = .idle
    }

    // MARK: - REST 首屏

    private func loadInitialMessages() async {
        do {
            let recent = try await rest.recentMessages(limit: 40)
            // 后端按时间倒序返回，UI 需要正序（旧→新）
            messages = recent.sorted { $0.id < $1.id }
            rebuildDisplayItems()
            logger.info("首屏加载 \(recent.count) 条")
        } catch {
            logger.error("首屏加载失败：\(error.localizedDescription, privacy: .public)")
            connectionState = .failed(error.localizedDescription)
        }
    }

    // MARK: - WS 事件

    private func apply(_ event: WsEvent) async {
        switch event {
        case .newMessages(let incoming):
            merge(incoming)
            connectionState = .live

        case .onlineCount(let count):
            debounceOnlineCount(count)
            connectionState = .live

        case .typingStart(let user):
            if let uid = user.uid {
                typingUsers[uid] = user.nickname ?? "有人"
            }

        case .typingStop(let user):
            if let uid = user.uid {
                typingUsers.removeValue(forKey: uid)
            }

        case .pong:
            connectionState = .live

        case .unhandled(let type, _):
            if type == "__reconnected" {
                // TODO: gap recovery —— 拿本地最大 dbId 调 since_db_id 补洞后再消费实时流
                logger.info("重连完成，待接入 gap recovery")
            }
        }
    }

    /// 按 `id` 去重合并并保持正序。tempId 回填的替换逻辑在发送闭环落地时补。
    private func merge(_ incoming: [MessageDTO]) {
        guard !incoming.isEmpty else { return }

        // ★ tempId 回填：后端在广播时把客户端登记的 tempId 附在**消息对象内**回传，
        // 命中即移除对应乐观气泡（`SPIKE.md` §2/§3）
        for message in incoming {
            if let tempID = message.tempID, outbox.removeValue(forKey: tempID) != nil {
                logger.info("tempId 回传命中，乐观气泡已替换")
            }
        }
        var byID = Dictionary(uniqueKeysWithValues: messages.map { ($0.id, $0) })
        for message in incoming {
            byID[message.id] = message
        }
        messages = byID.values.sorted { $0.id < $1.id }
        rebuildDisplayItems()
    }

    private func rebuildDisplayItems() {
        var combined = messages
        // 乐观气泡追加在末尾（哨兵 id 保证排序靠后）
        if let uid = currentUID {
            let pending = outbox.values
                .sorted { $0.createdAt < $1.createdAt }
                .map { $0.asDisplayMessage(uid: uid, nickname: nil, avatar: nil) }
            combined.append(contentsOf: pending)
        }
        displayItems = MessageGrouping.build(from: combined, currentUID: currentUID)
    }

    // MARK: - 发送闭环

    /// 发送一条消息。整条链路 Phase 0 已端到端验证（真机回传 0.35s）。
    func send(_ text: String) async {
        let content = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return }
        guard currentUID != nil else {
            logger.error("未登录，无法发送")
            return
        }
        guard let engine else {
            logger.error("WebView 引擎未注入，无法发送")
            return
        }

        // ① 乐观气泡先上屏
        var entry = OutboxEntry(content: content)
        outbox[entry.id] = entry
        rebuildDisplayItems()

        // ② WS 登记 —— **必须先于发帖**，后端按 uid + 内容哈希登记，窗口 10 秒。
        //    identify 必须已带 uid，否则匹配不上（applySignedInUID 已保证）。
        await socket.send(.pendingMessage(tempID: entry.id, content: content))

        // ③ 同源发帖。前置：WebView 需停在 bgm.tv 域下
        await engine.ensureOnBangumiOrigin()
        let result = await engine.postToDollars(content)

        guard result.ok else {
            entry.state = .failed(reason: "HTTP \(result.httpStatus)")
            outbox[entry.id] = entry
            rebuildDisplayItems()
            logger.error("发帖失败 HTTP \(result.httpStatus)")
            return
        }

        entry.state = .awaitingEcho
        outbox[entry.id] = entry
        logger.info("发帖成功，等待 tempId 回传")

        // ④ 兜底：窗口内未收到回传就标失败。
        //    正常情况下 merge() 里的 tempId 命中会先一步移除这条。
        //    TODO: 走 POST /messages/confirm 兜底，而非直接判失败
        Task { [weak self] in
            try? await Task.sleep(for: AppConfig.pendingMessageWindow)
            guard let self, var stale = self.outbox[entry.id] else { return }
            stale.state = .failed(reason: "未收到回传")
            self.outbox[entry.id] = stale
            self.rebuildDisplayItems()
            self.logger.error("tempId 未在窗口内回传")
        }
    }

    /// 重试失败的乐观气泡
    func retry(_ tempID: String) async {
        guard let entry = outbox[tempID] else { return }
        outbox.removeValue(forKey: tempID)
        rebuildDisplayItems()
        await send(entry.content)
    }

    func discard(_ tempID: String) {
        outbox.removeValue(forKey: tempID)
        rebuildDisplayItems()
    }

    /// 1 秒 debounce —— 高频帧不逐个驱动 UI。
    private func debounceOnlineCount(_ count: Int) {
        onlineCountDebounce?.cancel()
        onlineCountDebounce = Task { [weak self] in
            try? await Task.sleep(for: AppConfig.onlineCountDebounce)
            guard !Task.isCancelled else { return }
            self?.onlineCount = count
        }
    }
}
