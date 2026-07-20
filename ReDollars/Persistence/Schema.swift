import Foundation
import SwiftData

/// 本地消息缓存。
///
/// ⚠️ **存原始 JSON 而非逐字段建模**：
/// 后端字段随时可能增减（Phase 0 已经吃过 `edited_at` 类型判断错误的亏），
/// 逐字段建模会把每次协议漂移变成一次 SwiftData 迁移。
/// 存 payload 则解码逻辑集中在 `MessageDTO` 一处，缓存层不需要跟着改 schema。
@Model
final class CachedMessage {

    /// 后端消息 id。唯一，用于去重。
    @Attribute(.unique) var id: Int64

    /// 分页游标用。与 `id` 同值但语义不同（`since_db_id` vs `before_id`），不可混用。
    var dbID: Int64

    /// 排序与时间分隔用
    var timestamp: Int64

    /// `MessageDTO` 的 JSON 原文
    var payload: Data

    init(id: Int64, dbID: Int64, timestamp: Int64, payload: Data) {
        self.id = id
        self.dbID = dbID
        self.timestamp = timestamp
        self.payload = payload
    }
}

extension CachedMessage {

    static func make(from dto: MessageDTO, encoder: JSONEncoder) throws -> CachedMessage {
        CachedMessage(
            id: dto.id.value,
            dbID: dto.dbId.value,
            timestamp: dto.timestamp.value,
            payload: try encoder.encode(dto)
        )
    }

    func decoded(using decoder: JSONDecoder) -> MessageDTO? {
        try? decoder.decode(MessageDTO.self, from: payload)
    }
}
