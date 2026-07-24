import Foundation

/// `GET /users/:id` 的 `data`（后端 `userService.getUser`）。
///
/// `avatar` 三档都是绝对 URL；`stats` 是聊天活跃度（后端按 `messages` 表现算）。
/// 时间是 ISO-8601 字符串。`id` 后端可能回数字或字符串，故用 `FlexInt64`。
struct UserProfile: Decodable, Equatable, Sendable {
    let id: FlexInt64
    let username: String
    let nickname: String
    let avatar: Avatar?
    let sign: String?
    let url: String?
    let stats: Stats?

    struct Avatar: Decodable, Equatable, Sendable {
        let large: String?
        let medium: String?
        let small: String?
    }

    struct Stats: Decodable, Equatable, Sendable {
        let messageCount: Int
        let averagePerDay: Double
        let firstMessageTime: String?
        let lastMessageTime: String?

        enum CodingKeys: String, CodingKey {
            case messageCount = "message_count"
            case averagePerDay = "average_messages_per_day"
            case firstMessageTime = "first_message_time"
            case lastMessageTime = "last_message_time"
        }
    }

    /// 头像最佳档（大→中→小）。
    var avatarURL: URL? {
        AppConfig.avatarURL(avatar?.large ?? avatar?.medium ?? avatar?.small)
    }
}

/// `GET /users/search` 的一条结果（@ 提及自动补全）。
/// `username` 是登录 slug（没设过的用户就是 uid 数字串），`nickname` 是显示名。
struct UserSearchResult: Decodable, Equatable, Identifiable, Sendable {
    let id: FlexInt64
    let username: String
    let nickname: String
    let avatarUrl: String?

    enum CodingKeys: String, CodingKey {
        case id, username, nickname
        case avatarUrl = "avatar_url"
    }

    var uid: Int64 { id.value }
    var avatarURL: URL? { AppConfig.avatarURL(avatarUrl) }
    /// 列表显示名，昵称空则退回 username。
    var displayName: String { nickname.isEmpty ? username : nickname }
}
