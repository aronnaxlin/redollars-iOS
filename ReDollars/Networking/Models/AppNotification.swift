import Foundation

/// 一条应用通知（@ 提及、回复等）。
/// 对照后端 `notificationsService.ts` 的返回形状。
struct AppNotification: Codable, Hashable, Sendable, Identifiable {
    let id: Int64
    let type: String
    let timestamp: Int64
    let messageId: Int64
    let message: NotificationMessage

    enum CodingKeys: String, CodingKey {
        case id
        case type
        case timestamp
        case messageId = "message_id"
        case message
    }
}

/// 通知里嵌套的消息预览。
struct NotificationMessage: Codable, Hashable, Sendable {
    let id: String
    let uid: String
    let nickname: String
    let avatar: String?
    let content: String
}
