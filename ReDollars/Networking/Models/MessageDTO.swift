import Foundation

/// 一条聊天消息。字段形状经 Phase 0 真机实测确认（`SPIKE.md` §3）。
///
/// ⚠️ **必填字段一律用非可选类型。**
/// Phase 0 踩过：把正文字段写成 `content: String?`（实为 `message`），
/// 可选类型让解码"成功"而正文恒为 nil，20 条全中而未被察觉。
/// 非可选类型会让字段名不匹配**立刻抛错**，而不是静默降级。
struct MessageDTO: Codable, Hashable, Sendable, Identifiable {

    // MARK: 必填 —— 缺失即视为协议破坏，应当解码失败

    let id: FlexInt64
    /// 与 `id` 在实测样本中同值（20/20），但**分页语义不同**：
    /// `since_db_id` 用 `dbId`，`before_id` 用 `id`，不可混用（`VERIFICATION.md` M2）。
    let dbId: FlexInt64
    let uid: FlexInt64
    /// ⚠️ 后端字段名是 `message`，不是 `content`。REST 与 WS 两侧一致。
    let message: String
    let timestamp: FlexInt64

    // MARK: 选填 —— 后端确实可能给 null

    let bangumiId: FlexInt64?
    let nickname: String?
    /// 相对路径（如 `000/74/41/744160_x.jpg`），用 `AppConfig.avatarURL(_:)` 归一化
    let avatar: String?
    /// 每用户一色，如 `#d24b4b`
    let color: String?
    let isHTML: Bool?
    /// 消息种类，实测值 `"text"`。
    /// ⚠️ 与 WS 信封的 `type`（值 `"new_messages"`）**同名不同义**，勿混。
    let kind: String?
    let replyToID: FlexInt64?
    let isDeleted: Bool?
    let editedAt: FlexInt64?
    let originalContent: String?
    let replyDetails: ReplyDetails?

    /// 客户端发送时登记的 tempId，后端在广播时回填。
    /// ⚠️ 挂在**消息对象内**，不是帧级 —— 乐观气泡按此替换（`SPIKE.md` §3）。
    let tempID: String?

    enum CodingKeys: String, CodingKey {
        case id
        case dbId = "db_id"
        case uid
        case message
        case timestamp
        case bangumiId = "bangumi_id"
        case nickname
        case avatar
        case color
        case isHTML = "is_html"
        case kind = "type"
        case replyToID = "reply_to_id"
        case isDeleted = "is_deleted"
        case editedAt = "edited_at"
        case originalContent = "original_content"
        case replyDetails = "reply_details"
        case tempID = "tempId"
    }
}

extension MessageDTO {
    /// 回复详情。正文形如 `[quote=<id>][/quote]正文`，被引用消息的元数据单独下发。
    struct ReplyDetails: Codable, Hashable, Sendable {
        let id: FlexInt64?
        let uid: FlexInt64?
        let nickname: String?
        let avatar: String?
        let message: String?
    }

    var sentAt: Date {
        Date(timeIntervalSince1970: TimeInterval(timestamp.value))
    }

    var avatarURL: URL? {
        AppConfig.avatarURL(avatar)
    }

    var isEdited: Bool {
        editedAt != nil
    }
}
