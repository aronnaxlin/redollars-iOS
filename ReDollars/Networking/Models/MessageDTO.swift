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
    /// ⚠️ **ISO 8601 字符串**（如 `"2026-07-20T08:11:24.214Z"`），不是时间戳。
    /// `VERIFICATION.md` 当时的样本里恰好全为 null，据此误建模成 `FlexInt64?`，
    /// 导致任何一条被编辑过的消息都会让整批解码抛错。
    let editedAt: String?
    let originalContent: String?
    let replyDetails: ReplyDetails?
    /// 消息反应。后端 `messageService` 按 `message_id` 聚合 `message_reactions` 表。
    let reactions: [Reaction]?

    /// 客户端发送时登记的 tempId，后端在广播时回填。
    /// ⚠️ 挂在**消息对象内**，不是帧级 —— 乐观气泡按此替换（`SPIKE.md` §3）。
    let tempID: String?

    /// 图片元数据：`url → {width,height}`（后端 `messageService` 从 `image_metadata` 表附带）。
    /// ⚠️ 用途：让图片 cell **加载前就知道真实尺寸**、行高稳定，消除「占位→真图」重排的果冻屏。
    /// 首次 WS 广播可能没有（scraper 稍后补），REST 历史消息有 —— 滚动看历史正好命中。
    let imageMeta: [String: ImageMeta]?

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
        case reactions
        case tempID = "tempId"
        case imageMeta = "image_meta"
    }
}

/// 单张图片的尺寸元数据。width/height 用可选 `Double` —— DB 列可空，缺失时不因它拖垮整条消息解码。
struct ImageMeta: Codable, Hashable, Sendable {
    let width: Double?
    let height: Double?
}

/// 消息反应（表情回应）。
struct Reaction: Codable, Hashable, Sendable {
    let emoji: String
    let userId: Int
    let nickname: String
    let avatar: String?

    enum CodingKeys: String, CodingKey {
        case emoji
        case userId = "user_id"
        case nickname
        case avatar
    }
}

extension MessageDTO {
    /// 回复详情。正文形如 `[quote=<id>][/quote]正文`，被引用消息的元数据单独下发。
    ///
    /// ⚠️ 字段名与 `MessageDTO` **不一致**：这里正文叫 `content`（不是 `message`），
    /// 且没有 `id`；另有消息本体没有的 `firstImage`。实测形状：
    /// `{"uid":712539,"nickname":"…","avatar":"…","content":"","firstImage":"https://…"}`
    struct ReplyDetails: Codable, Hashable, Sendable {
        let uid: FlexInt64?
        let nickname: String?
        let avatar: String?
        let content: String?
        let firstImage: String?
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

    /// 被撤回：正文清空、`isDeleted` 置真（其余字段原样）。
    /// 后端 `message_delete` 只带 id、不重发消息体，故本地照此规则就地改。
    func markingDeleted() -> MessageDTO {
        MessageDTO(
            id: id, dbId: dbId, uid: uid, message: "", timestamp: timestamp,
            bangumiId: bangumiId, nickname: nickname, avatar: avatar, color: color,
            isHTML: isHTML, kind: kind, replyToID: replyToID, isDeleted: true,
            editedAt: editedAt, originalContent: originalContent,
            replyDetails: replyDetails, reactions: reactions, tempID: tempID, imageMeta: imageMeta
        )
    }

    /// 更新反应数组（其余字段原样）。
    func withReactions(_ newReactions: [Reaction]) -> MessageDTO {
        MessageDTO(
            id: id, dbId: dbId, uid: uid, message: message, timestamp: timestamp,
            bangumiId: bangumiId, nickname: nickname, avatar: avatar, color: color,
            isHTML: isHTML, kind: kind, replyToID: replyToID, isDeleted: isDeleted,
            editedAt: editedAt, originalContent: originalContent,
            replyDetails: replyDetails, reactions: newReactions, tempID: tempID, imageMeta: imageMeta
        )
    }
}

/// 逐条解码的数组包装。
///
/// ⚠️ **为什么需要它**：`MessageDTO` 的必填字段用非可选类型，好处是字段名不匹配会立刻抛错
/// （防住"解码成功但内容全空"的静默失败）；代价是**一条坏数据会让整批 40 条全废**。
///
/// 实际踩过：`edited_at` 被误建模成 `FlexInt64?`，而它其实是 ISO 日期字符串 ——
/// 40 条里只要有 1 条被编辑过，首屏就整个空白。
///
/// 解法是两者兼得：**单条严格、整批容错**。坏条目被跳过并记录，不连累其余。
struct LenientArray<Element: Decodable & Sendable>: Decodable, Sendable {

    let elements: [Element]
    /// 被跳过的条目及其原因 —— 必须暴露出来，不能静默吞掉
    let failures: [(index: Int, error: any Error)]

    init(from decoder: any Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var elements: [Element] = []
        var failures: [(index: Int, error: any Error)] = []

        while !container.isAtEnd {
            let index = container.currentIndex
            do {
                elements.append(try container.decode(Element.self))
            } catch {
                // 必须消费掉这个位置，否则 container 不前进会死循环
                _ = try? container.decode(AnyDecodableSkip.self)
                failures.append((index, error))
            }
        }

        self.elements = elements
        self.failures = failures
    }
}

/// 占位类型：吃掉任意 JSON 值，仅用于让 unkeyedContainer 前进
private struct AnyDecodableSkip: Decodable {
    init(from decoder: any Decoder) throws {
        _ = try? decoder.singleValueContainer()
    }
}
