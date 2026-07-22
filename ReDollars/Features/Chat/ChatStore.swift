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
    private let repository: MessageRepository

    init(store: MessageStore?) {
        // ⚠️ **必须复用同一个 `rest` 实例**。早期这里另建了一个 `RestClient()`，
        // 于是 store 与 repository 各持一个客户端 —— 给其中一个设 Bearer token，
        // 另一个发出的请求依然是匿名的。
        self.repository = MessageRepository(rest: rest, store: store)
    }

    /// 把 rymk-auth 的 JWT 交给 REST 层。授权完成、或启动时从 Keychain 恢复后调用。
    ///
    /// 顺带用 `auth/me` 回执验证 token 到底认不认 ——
    /// JWT 载荷里解不出 uid，光看本地那串字符证明不了鉴权成立。
    func applyAuthToken(_ token: String?) async {
        await rest.setAuthToken(token)
        guard token != nil else { return }
        do {
            let ok = try await rest.isAuthenticated()
            logger.notice("后端鉴权校验：\(ok ? "通过" : "未通过（token 不被接受）", privacy: .public)")
        } catch {
            logger.error("后端鉴权校验请求失败：\(error.localizedDescription, privacy: .public)")
        }
    }

    private(set) var isLoadingOlder = false
    private(set) var hasReachedOldest = false
    /// 首屏（缓存 + 网络）是否已落定。
    /// ⚠️ 在此之前**不能**让顶部翻页哨兵生效 —— 初次布局时 LazyVStack 会物化它，
    /// 立刻触发向前翻页往列表头部插内容，把滚动位置从底部推走。
    private(set) var hasLoadedInitial = false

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

    // MARK: - 翻阅历史时的未读积累（对照 refs/preact `useScrollManager` + `FloatingUI`）

    /// 列表是否贴在底部。由 `ChatScreen` 的滚动测量驱动。
    ///
    /// ⚠️ 语义是「用户在不在看最新消息」，**不是**「要不要自动滚动」。
    /// 新消息只在贴底时才自动跟随；不贴底时改为累计未读并亮出跳转按钮。
    private(set) var isAtBottom = true {
        didSet {
            // 回到底部即视为全部追上 —— 与 preact 中 `atBottom` 时清零一致
            if isAtBottom { markCaughtUp() }
        }
    }

    /// 右下角「回到底部」按钮是否可见。
    ///
    /// ⚠️ **与 `isAtBottom` 分开、用不同阈值**。贴底判定 50pt，按钮显隐用带迟滞的
    /// 120/60pt：明显上翻（>120）才亮，靠近底部（<60）才灭，中间区间保持原状。
    /// 两套阈值 + 迟滞区把「显隐」和「贴底」拉开间距，避免在单一临界点附近来回抖动
    /// 造成按钮闪烁 —— 这正是早期用同一个 50pt 阈值既管贴底又管显隐时的病根。
    /// 对照 preact：`isAtBottom` 用 SCROLL_BOTTOM_THRESHOLD=50，按钮用 NEAR_BOTTOM_THRESHOLD=150。
    private(set) var showScrollButton = false

    /// 滚动测量的统一入口。倒置表把「距底距离」直接给成 `contentOffset.y`：
    /// 贴底（最新消息）为 0，越大越往上翻（见 InvertedMessageList）。
    /// 一处收敛「贴底」（20pt）与「按钮显隐」（带迟滞的 120/60pt，消临界抖动）两个派生状态。
    func updateScrollOffset(_ offset: CGFloat) {
        let atBottom = offset <= 20
        if atBottom != isAtBottom { isAtBottom = atBottom }

        if offset > 120 {
            if !showScrollButton { showScrollButton = true }
        } else if offset < 60 {
            if showScrollButton { showScrollButton = false }
        }
    }

    /// 翻阅历史期间到达的新消息条数（不含自己发的）。
    private(set) var unreadWhileScrolled = 0

    /// 本轮未读中**最早**那条的 id。⌄ 两段式跳转的第一跳目标（Telegram 式）：
    /// 有未读 → 先跳到最早未读（置于屏幕顶，往下就是新消息）；消费后置 nil，下一跳才回最底。
    private(set) var firstUnreadID: Int64?

    /// 翻阅历史期间收到的、@ 到自己的消息 id，按时间正序。
    private(set) var mentionJumpList: [Int64] = []

    /// 已追上最新：清空未读、最早未读锚点与提及队列。
    func markCaughtUp() {
        firstUnreadID = nil
        guard unreadWhileScrolled != 0 || !mentionJumpList.isEmpty else { return }
        unreadWhileScrolled = 0
        mentionJumpList = []
    }

    /// ⌄ 第一跳消费掉最早未读锚点（保留未读计数徽标，第二跳再回最底）。
    func consumeFirstUnread() {
        firstUnreadID = nil
    }

    /// 取出下一个待跳转的提及消息 id，并从队列移除。
    func consumeNextMention() -> Int64? {
        guard !mentionJumpList.isEmpty else { return nil }
        return mentionJumpList.removeFirst()
    }

    /// 图片墙用：扫全部消息正文里的 `[img]…[/img]`，取图片 URL（新→旧）。
    /// 遮罩图 `[mask][img]…[/img][/mask]` 里的内层 `[img]` 同样命中。
    func galleryImageURLs() -> [String] {
        guard let regex = try? NSRegularExpression(
            pattern: "\\[img\\]([\\s\\S]*?)\\[/img\\]", options: .caseInsensitive) else { return [] }
        var urls: [String] = []
        for message in messages.reversed() {
            let text = message.message
            let ns = text as NSString
            for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            where match.numberOfRanges > 1 {
                let url = ns.substring(with: match.range(at: 1))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !url.isEmpty { urls.append(url) }
            }
        }
        return urls
    }

    /// 这条消息是否 @ 了我。
    ///
    /// 后端把提及序列化成 BBCode `[user=<uid>]昵称[/user]`（见 preact `utils/mentions.ts`），
    /// 所以本地扫正文即可判定，**不需要**依赖通知接口 —— iOS 侧目前也还没接通知。
    private func mentionsMe(_ message: MessageDTO) -> Bool {
        guard let uid = currentUID else { return false }
        return message.message.contains("[user=\(uid)]")
    }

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

        // ① 先出缓存 —— 冷启动秒开，不等网络
        let cached = await repository.loadCached()
        if !cached.isEmpty {
            messages = cached
            rebuildDisplayItems()
        }

        // ② 再拉网络校正
        await loadInitialMessages()
        hasLoadedInitial = true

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
            messages = try await repository.refreshFromNetwork(limit: 40)
            rebuildDisplayItems()
        } catch {
            logger.error("首屏加载失败：\(error.localizedDescription, privacy: .public)")
            // 有缓存时不把整屏判为失败 —— 用户仍能看历史
            if messages.isEmpty {
                connectionState = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: - 分页与补洞

    /// 上滑到顶时加载更早的历史。
    func loadOlderIfNeeded() async {
        guard !isLoadingOlder, !hasReachedOldest else { return }
        isLoadingOlder = true
        defer { isLoadingOlder = false }
        do {
            if let updated = try await repository.loadOlder() {
                messages = updated
                rebuildDisplayItems()
            } else {
                hasReachedOldest = await repository.hasReachedOldest
            }
        } catch {
            logger.error("翻页失败：\(error.localizedDescription, privacy: .public)")
        }
    }

    /// 断线重连后补齐缺口，再恢复实时消费。
    private func recoverGap() async {
        do {
            if let updated = try await repository.recoverGap() {
                messages = updated
                rebuildDisplayItems()
            }
        } catch {
            logger.error("补洞失败：\(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - WS 事件

    private func apply(_ event: WsEvent) async {
        switch event {
        case .newMessages(let incoming):
            merge(incoming)
            connectionState = .live

        case .messageDeleted(let id):
            applyDeletion(id)
            connectionState = .live

        case .messageEdited(let updated):
            applyEdit(updated)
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
                logger.info("重连完成，开始补洞")
                await recoverGap()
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
        // 翻阅历史期间才累计未读；贴底时新消息会被自动跟随，不算未读。
        // 自己发的消息一律不计（对照 preact：`uid === currentUserId` 直接标已读）。
        if !isAtBottom {
            let known = Set(messages.map(\.id.value))
            let fresh = incoming.filter { !known.contains($0.id.value) && $0.uid.value != currentUID }
            // 本轮首批未读 → 记下最早那条作为 ⌄ 第一跳锚点（incoming 已按时间正序）。
            if firstUnreadID == nil, let earliest = fresh.first {
                firstUnreadID = earliest.id.value
            }
            unreadWhileScrolled += fresh.count
            mentionJumpList.append(contentsOf: fresh.filter(mentionsMe).map(\.id.value))
        }

        Task { [weak self] in
            guard let self else { return }
            let updated = await self.repository.apply(incoming)
            self.messages = updated
            self.rebuildDisplayItems()
        }
    }

    /// 撤回：把本地对应消息就地改成「已撤回」（正文清空 + isDeleted），重建展示项。
    /// 若该条不在已加载范围内则忽略；下次网络刷新会带回 `is_deleted=true` 自愈。
    private func applyDeletion(_ id: Int64) {
        guard let idx = messages.firstIndex(where: { $0.id.value == id }) else { return }
        guard messages[idx].isDeleted != true else { return }
        messages[idx] = messages[idx].markingDeleted()
        rebuildDisplayItems()
    }

    /// 编辑：用后端下发的完整新消息替换本地同 id 那条（正文/`edited_at` 都更新），重建。
    /// 不在已加载范围内则忽略。已发出的消息也会因此实时反映网页端/别处的编辑。
    private func applyEdit(_ updated: MessageDTO) {
        guard let idx = messages.firstIndex(where: { $0.id.value == updated.id.value }) else { return }
        messages[idx] = updated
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

        // ④ 兜底：窗口内未收到回传时走 confirm 查证。
        //    正常情况下 merge() 里的 tempId 命中会先一步移除这条。
        //    ⚠️ confirm 服务端只回溯 20 秒，所以窗口一到就得查，不能再拖。
        Task { [weak self] in
            try? await Task.sleep(for: AppConfig.pendingMessageWindow)
            guard let self, self.outbox[entry.id] != nil else { return }
            await self.confirmFallback(entry)
        }
    }

    /// tempId 未回传时的兜底：直接问后端「这条到底入库了没」。
    ///
    /// 这一步的意义在于避免**假阴性** —— 消息其实发出去了，只是回传丢了；
    /// 若直接判失败，用户会重试并发出重复消息。
    private func confirmFallback(_ entry: OutboxEntry) async {
        guard let uid = currentUID else { return }
        do {
            if let confirmed = try await rest.confirmMessage(uid: uid, message: entry.content) {
                logger.info("confirm 查到消息已入库，乐观气泡替换为真实消息")
                outbox.removeValue(forKey: entry.id)
                messages = await repository.apply([confirmed])
                rebuildDisplayItems()
                return
            }
            markFailed(entry, reason: "未确认送达")
        } catch {
            logger.error("confirm 失败：\(error.localizedDescription, privacy: .public)")
            markFailed(entry, reason: "确认失败")
        }
    }

    private func markFailed(_ entry: OutboxEntry, reason: String) {
        guard var stale = outbox[entry.id] else { return }
        stale.state = .failed(reason: reason)
        outbox[entry.id] = stale
        rebuildDisplayItems()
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
