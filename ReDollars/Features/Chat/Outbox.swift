import Foundation

/// 发送中的消息（乐观气泡）。
///
/// 发送闭环（`IOS_APP_SPEC.md` §4.4，Phase 0 已端到端验证，真机回传 0.35s）：
/// 1. 本地插入乐观气泡，生成 `tempID`
/// 2. WS 发 `pending_message(tempID, content)` —— **必须先于发帖**，后端窗口 10 秒
/// 3. WebView JS 桥同源发帖
/// 4. 收到**带该 tempID** 的 `new_messages` → 用真实消息替换乐观气泡
/// 5. 兜底：窗口过期仍未回传 → `POST /messages/confirm`
struct OutboxEntry: Identifiable, Sendable, Hashable {

    let id: String            // tempID
    let content: String
    let createdAt: Date
    var state: State

    enum State: Sendable, Hashable {
        /// 已插入气泡，正在走登记 + 发帖
        case sending
        /// 发帖已返回 `{"status":"ok"}`，等待 tempId 回传
        case awaitingEcho
        /// 失败，可重试
        case failed(reason: String)
    }

    /// The newest message id loaded when the bubble went up; its echo must be newer.
    let newestKnownID: Int64
    /// 发帖可能已经到达 Bangumi（成功、超时、或结果不明）。重试时不得直接再 POST。
    var mayHaveLanded = false

    init(content: String, after newestKnownID: Int64 = 0) {
        self.id = UUID().uuidString
        self.content = content
        self.createdAt = Date()
        self.state = .sending
        self.newestKnownID = newestKnownID
    }

    /// Message text as the server may echo it back: entities decoded, runs of whitespace collapsed.
    static func normalized(_ text: String) -> String {
        decodedEntities(text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// HTML entities only. Confirm 与 pending 回声都用这一套，避免 `&amp;` 对不上。
    static func decodedEntities(_ text: String) -> String {
        let entities = [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&#039;", "'"), ("&amp;", "&")]
        return entities.reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }

    static func matches(_ lhs: String, _ rhs: String) -> Bool {
        normalized(lhs) == normalized(rhs)
    }

    var isFailed: Bool {
        if case .failed = state { true } else { false }
    }

    var failureReason: String? {
        if case .failed(let reason) = state { reason } else { nil }
    }
}

extension OutboxEntry {

    /// 渲染成消息列表里的一条。
    ///
    /// ⚠️ `id` 用一个**极大的哨兵值**，保证乐观气泡永远排在真实消息之后（列表按 id 升序）。
    /// 真实消息回传后该条会被移除，哨兵不会进入持久化。
    func asDisplayMessage(uid: Int64, nickname: String?, avatar: String?) -> MessageDTO {
        let sentinel = Int64.max - Int64(abs(id.hashValue % 100_000))
        return MessageDTO(
            id: FlexInt64(sentinel),
            dbId: FlexInt64(sentinel),
            uid: FlexInt64(uid),
            message: content,
            timestamp: FlexInt64(Int64(createdAt.timeIntervalSince1970), wasString: true),
            bangumiId: nil,
            nickname: nickname,
            avatar: avatar,
            color: nil,
            isHTML: false,
            kind: "text",
            replyToID: nil,
            isDeleted: false,
            editedAt: nil,
            originalContent: nil,
            replyDetails: nil,
            reactions: nil,
            tempID: id,
            imageMeta: nil
        )
    }
}
