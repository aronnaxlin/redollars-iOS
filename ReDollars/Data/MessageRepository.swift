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

    init(rest: RestClient, store: MessageStore?) {
        self.rest = rest
        self.store = store
    }

    private var sorted: [MessageDTO] {
        byID.values.sorted { $0.id < $1.id }
    }

    // MARK: - 冷启动

    /// 先返回缓存（供 UI 立刻上屏），调用方随后应调用 `refreshFromNetwork()`。
    func loadCached() async -> [MessageDTO] {
        guard let store else { return [] }
        let cached = await store.recent()
        for message in cached { byID[message.id.value] = message }
        trimToContiguousWindow()
        logger.info("缓存加载 \(cached.count) 条")
        return sorted
    }

    /// 拉最近一页并合并。
    func refreshFromNetwork(limit: Int = 40) async throws -> [MessageDTO] {
        let recent = try await rest.recentMessages(limit: limit)
        await absorb(recent)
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
        logger.info("收敛滚动窗口：丢弃 \(all.count - keep.count) 条远古孤岛")
    }

    // MARK: - 分页

    /// 上滑加载更早的历史。
    /// ⚠️ 游标用 `id`（不是 `dbId`）—— `before_id` 与 `since_db_id` 语义不同，不可混用。
    func loadOlder(pageSize: Int = 40) async throws -> [MessageDTO]? {
        guard !hasReachedOldest, !isLoadingOlder else { return nil }
        guard let oldest = sorted.first else { return nil }

        isLoadingOlder = true
        defer { isLoadingOlder = false }

        let page = try await rest.messages(before: oldest.id, limit: pageSize)
        guard !page.isEmpty else {
            hasReachedOldest = true
            logger.info("历史已到顶")
            return nil
        }
        await absorb(page)
        logger.info("向前翻页 \(page.count) 条")
        return sorted
    }

    // MARK: - 补洞

    /// 断线重连后补齐缺口。
    ///
    /// ⚠️ 游标用 **`dbId`** 而非 `id`（`VERIFICATION.md` M2：两者同值但分页语义不同）。
    /// 不补洞的后果：断线期间的消息永久缺失，且因为 WS 只推增量，界面上看不出少了东西。
    func recoverGap() async throws -> [MessageDTO]? {
        // ?? 的右侧是 autoclosure，不支持 await —— 必须拆开写
        var cursor = sorted.last?.dbId
        if cursor == nil, let store {
            cursor = await store.maxDbID().map { FlexInt64($0) }
        }
        guard let cursor else { return nil }

        let missed = try await rest.messages(sinceDbID: cursor)
        guard !missed.isEmpty else {
            logger.info("补洞：无缺口")
            return nil
        }
        await absorb(missed)
        logger.info("补洞补回 \(missed.count) 条")
        return sorted
    }

    // MARK: - 实时流

    /// 合并 WS 推来的新消息，返回受影响后的全量集合。
    func apply(_ incoming: [MessageDTO]) async -> [MessageDTO] {
        guard !incoming.isEmpty else { return sorted }
        await absorb(incoming)
        return sorted
    }

    /// 已被 tempId 回填/删除等场景使用
    func snapshot() -> [MessageDTO] { sorted }

    // MARK: - 内部

    private func absorb(_ messages: [MessageDTO]) async {
        for message in messages {
            byID[message.id.value] = message   // 同 id 覆盖：消息可能被编辑
        }
        await store?.save(messages)
    }
}
