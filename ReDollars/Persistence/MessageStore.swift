import Foundation
import OSLog
import SwiftData

/// 消息缓存的读写。`@ModelActor` 保证所有 SwiftData 操作在同一隔离域内。
@ModelActor
actor MessageStore {

    private var logger: Logger { Logger(subsystem: "mk.ry.redollars", category: "store.db") }

    /// 冷启动只加载最近这么多条 —— 再多对首屏无意义，还拖慢启动。
    static let coldStartLimit = 200

    /// 缓存上限。超过就裁掉最旧的，避免无限增长。
    static let retentionLimit = 2_000

    // MARK: - 读

    /// 冷启动加载：按 id 倒序取最近 N 条，返回时转为正序（旧→新）。
    func recent(limit: Int = coldStartLimit) -> [MessageDTO] {
        var descriptor = FetchDescriptor<CachedMessage>(
            sortBy: [SortDescriptor(\.id, order: .reverse)]
        )
        descriptor.fetchLimit = limit

        guard let rows = try? modelContext.fetch(descriptor) else { return [] }
        let decoder = JSONDecoder()
        return rows
            .compactMap { $0.decoded(using: decoder) }
            .sorted { $0.id < $1.id }
    }

    /// 本地已有的最大 dbID —— 断线重连后 gap recovery 的游标。
    func maxDbID() -> Int64? {
        var descriptor = FetchDescriptor<CachedMessage>(
            sortBy: [SortDescriptor(\.dbID, order: .reverse)]
        )
        descriptor.fetchLimit = 1
        return try? modelContext.fetch(descriptor).first?.dbID
    }

    // MARK: - 写

    /// 幂等 upsert。相同 id 覆盖（消息可能被编辑）。
    func save(_ messages: [MessageDTO]) {
        guard !messages.isEmpty else { return }
        let encoder = JSONEncoder()

        for dto in messages {
            let id = dto.id.value
            let existing = try? modelContext.fetch(
                FetchDescriptor<CachedMessage>(predicate: #Predicate { $0.id == id })
            ).first

            guard let row = try? CachedMessage.make(from: dto, encoder: encoder) else { continue }

            if let existing {
                existing.payload = row.payload
                existing.timestamp = row.timestamp
                existing.dbID = row.dbID
            } else {
                modelContext.insert(row)
            }
        }

        do {
            try modelContext.save()
        } catch {
            logger.error("缓存写入失败：\(error.localizedDescription, privacy: .public)")
        }

        prune()
    }

    /// 超过上限时裁掉最旧的。
    private func prune() {
        let count = (try? modelContext.fetchCount(FetchDescriptor<CachedMessage>())) ?? 0
        guard count > Self.retentionLimit else { return }

        var descriptor = FetchDescriptor<CachedMessage>(sortBy: [SortDescriptor(\.id, order: .forward)])
        descriptor.fetchLimit = count - Self.retentionLimit
        guard let stale = try? modelContext.fetch(descriptor) else { return }

        for row in stale { modelContext.delete(row) }
        try? modelContext.save()
        logger.debug("缓存裁剪 \(stale.count) 条")
    }

    func clear() {
        try? modelContext.delete(model: CachedMessage.self)
        try? modelContext.save()
    }
}
