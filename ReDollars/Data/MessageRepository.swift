import Foundation
import OSLog

/// 消息的单一事实源：合并 WS 实时流 + REST 分页 + 本地缓存（对标 Android 的 `MessageRepository`）。
///
/// 三条数据入口，同一份有序集合：
/// - **冷启动**：先出缓存（秒开），再拉 REST 校正
/// - **上滑翻页**：`before_id` 游标向前取历史
/// - **断线重连**：`since_db_id` 补洞，再恢复实时消费
actor MessageRepository {

    private let logger = Logger(subsystem: "mk.ry.redollars", category: "repo")

    private let rest: RestClient
    private let store: MessageStore?

    /// 按 id 升序（旧→新）的全量集合
    private var byID: [Int64: MessageDTO] = [:]

    /// 历史是否已到顶 —— 到顶后不再重复请求
    private(set) var hasReachedOldest = false
    private var isLoadingOlder = false

    /// Bumped on every change, so callers can drop a window older than one they already showed.
    private var version = 0
    /// Live changes (WS frames) stamp the message; a REST page fetched before the stamp must not overwrite it.
    private var liveGeneration = 0
    private var liveStamps: [Int64: Int] = [:]
    /// Messages pulled in around a jump target, not yet joined to the window that ends at the newest message.
    private var islandIDs: Set<Int64> = []

    static let gapPageSize = 100
    static let gapMaxPages = 10

    struct Window: Sendable {
        let version: Int
        let messages: [MessageDTO]
        let reachedOldest: Bool
    }

    init(rest: RestClient, store: MessageStore?) {
        self.rest = rest
        self.store = store
    }

    private var sorted: [MessageDTO] {
        byID.values.sorted { $0.id < $1.id }
    }

    func window() -> Window {
        Window(version: version, messages: sorted, reachedOldest: hasReachedOldest)
    }

    // MARK: - 冷启动

    /// 先返回缓存（供 UI 立刻上屏），调用方随后应调用 `refreshFromNetwork()`。
    func loadCached() async -> [MessageDTO] {
        guard let store else { return [] }
        let cached = await store.recent()
        for message in cached { byID[message.id.value] = message }
        version += 1
        trimToContiguousWindow()
        logger.info("缓存加载 \(cached.count) 条")
        return sorted
    }

    /// 拉最近一页并合并。
    @discardableResult
    func refreshFromNetwork(limit: Int = 40) async throws -> [MessageDTO] {
        let started = liveGeneration
        let recent = try await rest.recentMessages(limit: limit)
        await absorb(recent, fetchedAt: started)
        trimToContiguousWindow()
        logger.info("网络刷新 \(recent.count) 条")
        return sorted
    }

    /// 把内存滚动窗口收敛成「从最新往回连续」的一段，**丢弃远古孤岛**。
    ///
    /// ⚠️ 背景：搜索/通知/回复引用「跳到某条」会经 `absorb` 把远古上下文也存进缓存，
    /// 冷启动 `loadCached` 一并加载 → 它们按 id 排到最前 → 翻完今天的消息「再翻就直接
    /// 撞上 5 月」（真机实测）。这些孤岛不属于主滚动窗口，翻页历史应由 `loadOlder`
    /// 的 `before_id` **连续**补齐。
    ///
    /// 判据用**相邻消息时间跨度**：超过阈值（默认 2 天）即视为孤岛边界，只保留边界以新的一段。
    /// 正常几小时/隔夜的安静期不受影响；78 天那种跳变会被一刀切掉。误切（真有 2 天以上安静期）
    /// 也无害 —— 往上翻时 `loadOlder` 会把跨隙那页重新连续拉回来。
    private func trimToContiguousWindow(maxGap: TimeInterval = 2 * 24 * 3600) {
        let all = sorted   // 升序（旧→新）
        guard all.count > 1 else { return }
        var cutIndex = 0   // 保留 all[cutIndex...]
        for i in stride(from: all.count - 1, to: 0, by: -1) {
            if all[i].sentAt.timeIntervalSince(all[i - 1].sentAt) > maxGap {
                cutIndex = i
                break
            }
        }
        guard cutIndex > 0 else { return }
        let keep = Set(all[cutIndex...].map(\.id.value))
        byID = byID.filter { keep.contains($0.key) }
        liveStamps = liveStamps.filter { keep.contains($0.key) }
        islandIDs.formIntersection(keep)
        hasReachedOldest = false
        version += 1
        logger.info("收敛滚动窗口：丢弃 \(all.count - keep.count) 条远古孤岛")
    }

    // MARK: - 分页

    /// 上滑加载更早的历史。
    /// ⚠️ 游标用 `id`（不是 `dbId`）—— `before_id` 与 `since_db_id` 语义不同，不可混用。
    func loadOlder(pageSize: Int = 40) async throws -> [MessageDTO]? {
        guard !hasReachedOldest, !isLoadingOlder else { return nil }
        guard let oldest = sorted.first(where: { !islandIDs.contains($0.id.value) }) ?? sorted.first
        else { return nil }

        isLoadingOlder = true
        defer { isLoadingOlder = false }

        let started = liveGeneration
        let page = try await rest.messages(before: oldest.id, limit: pageSize)
        guard !page.isEmpty else {
            hasReachedOldest = true
            version += 1
            logger.info("历史已到顶")
            return nil
        }
        islandIDs.subtract(page.map(\.id.value))
        await absorb(page, fetchedAt: started)
        logger.info("向前翻页 \(page.count) 条")
        return sorted
    }

    // MARK: - 补洞

    /// 断线重连后补齐缺口。
    ///
    /// ⚠️ 游标用 **`dbId`** 而非 `id`（两者同值但分页语义不同）。
    /// 不补洞的后果：断线期间的消息永久缺失，且因为 WS 只推增量，界面上看不出少了东西。
    /// The server returns at most `gapPageSize` messages after the cursor, oldest first, so page until a short page.
    /// Too far behind to stitch → restart from the newest page rather than leave a hole in the middle.
    @discardableResult
    func recoverGap() async throws -> Bool {
        // ?? 的右侧是 autoclosure，不支持 await —— 必须拆开写
        var cursor = sorted.last(where: { !islandIDs.contains($0.id.value) })?.dbId
        if cursor == nil, let store {
            cursor = await store.maxDbID().map { FlexInt64($0) }
        }
        guard var cursor else { return false }

        let started = liveGeneration
        var missed: [MessageDTO] = []
        for _ in 0..<Self.gapMaxPages {
            let page = try await rest.messages(sinceDbID: cursor, limit: Self.gapPageSize)
            missed += page
            guard page.count >= Self.gapPageSize, let last = page.map(\.dbId.value).max() else {
                await absorb(missed, fetchedAt: started)
                logger.info("补洞补回 \(missed.count) 条")
                return !missed.isEmpty
            }
            cursor = FlexInt64(last)
        }

        logger.info("补洞超过 \(Self.gapMaxPages) 页，丢弃旧窗口")
        let recent = try await rest.recentMessages(limit: 40)
        byID = byID.filter { (liveStamps[$0.key] ?? 0) > started }
        islandIDs.removeAll()
        hasReachedOldest = false
        await store?.clear()
        await absorb(recent, fetchedAt: started)
        return true
    }

    /// Context around a jump target; kept apart from the main window so paging and gap recovery skip it.
    func loadContext(of id: Int64) async throws -> Bool {
        let started = liveGeneration
        let context = try await rest.context(of: FlexInt64(id))
        let newIDs = context.map(\.id.value).filter { byID[$0] == nil }
        let newest = sorted.last?.id.value ?? .max
        islandIDs.formUnion(newIDs.filter { $0 < newest })
        await absorb(context, fetchedAt: started)
        return byID[id] != nil
    }

    // MARK: - 实时流

    /// 合并 WS 推来的新消息，返回受影响后的全量集合。
    @discardableResult
    func apply(_ incoming: [MessageDTO]) async -> [MessageDTO] {
        guard !incoming.isEmpty else { return sorted }
        stampLive(incoming.map(\.id.value))
        await absorb(incoming)
        return sorted
    }

    /// Changes a loaded message in place from its current copy here; returns false when it is not loaded.
    @discardableResult
    func update(_ id: Int64, _ transform: @Sendable (MessageDTO) -> MessageDTO?) async -> Bool {
        guard let current = byID[id], let updated = transform(current) else { return false }
        stampLive([id])
        await absorb([updated])
        return true
    }

    /// 已被 tempId 回填/删除等场景使用
    func snapshot() -> [MessageDTO] { sorted }

    // MARK: - 内部

    private func stampLive(_ ids: [Int64]) {
        liveGeneration += 1
        for id in ids { liveStamps[id] = liveGeneration }
    }

    /// `fetchedAt`: the live generation when the REST request went out; newer live copies win over it.
    private func absorb(_ messages: [MessageDTO], fetchedAt: Int? = nil) async {
        let fresh = fetchedAt.map { started in messages.filter { (liveStamps[$0.id.value] ?? 0) <= started } }
            ?? messages
        guard !fresh.isEmpty else { return }
        for message in fresh {
            byID[message.id.value] = message   // 同 id 覆盖：消息可能被编辑
        }
        version += 1
        await store?.save(fresh)
    }
}
