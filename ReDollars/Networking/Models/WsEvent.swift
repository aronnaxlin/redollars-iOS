import Foundation

/// 服务端 → 客户端的 WS 帧。
///
/// 权威清单见后端 `http/openapi.ts` 的 `x-realtime` 段；
/// 帧形状经 Phase 0 实测。
enum WsEvent: Sendable {
    case newMessages([MessageDTO])
    case onlineCount(Int)
    case typingStart(TypingUser)
    case typingStop(TypingUser)
    /// 消息被撤回。后端 `deleteMessage` 把该行置 `is_deleted=TRUE`、正文清空，
    /// 并广播 `{type:"message_delete", payload:{id}}`（只带 id，不重发消息体）。
    case messageDeleted(id: Int64)
    /// 消息被编辑。后端 `editMessage` 广播 `{type:"message_edit", payload:<完整消息>}`
    /// （payload 与 `new_messages` 的条目同构，含新正文与 `edited_at`）。
    case messageEdited(MessageDTO)
    /// 消息被添加反应。`{type:"reaction_add", payload:{message_id, reaction}}`。
    case reactionAdd(messageId: Int64, reaction: Reaction)
    /// 消息被移除反应。`{type:"reaction_remove", payload:{message_id, user_id, emoji}}`。
    case reactionRemove(messageId: Int64, userId: Int64, emoji: String)
    case listenState(ListenPlayback, ListenEvent?)
    case listenListeners(ListenListeners)
    case pong
    /// The user has a new notification; the frame's own shape differs from REST, so callers refetch.
    case notification
    /// Handshake sent on a fresh socket: whatever happened while it was down must be fetched again.
    case connected
    case connectionLost
    /// 尚未建模的帧 —— 保留原始 JSON 以便观测，不做静默丢弃
    case unhandled(type: String, raw: String)

    struct TypingUser: Sendable, Hashable {
        let uid: String?
        let nickname: String?
        /// ⚠️ typing 帧里的头像是**绝对 URL**，而消息里是相对路径 ——
        /// 统一走 `AppConfig.avatarURL(_:)` 归一化
        let avatar: String?
    }
}

/// 帧解码器。只认信封的 `type`，再按类型解各自 payload。
enum WsEventDecoder {

    private struct Envelope: Decodable {
        let type: String
    }

    /// ⚠️ `new_messages` 的消息数组挂在 **`payload`** 键下 ——
    /// 不是裸数组，也不是 `messages`。
    private struct NewMessagesFrame: Decodable {
        /// 同样用 LenientArray —— 一条坏数据不应让整帧新消息全丢
        let payload: LenientArray<MessageDTO>
    }

    private struct OnlineCountFrame: Decodable {
        let count: Int
    }

    /// ⚠️ id 挂在 `payload` 下（与 `new_messages` 同构）。用 `FlexInt64` 容错数字/字符串两种形态。
    private struct MessageDeleteFrame: Decodable {
        struct Payload: Decodable { let id: FlexInt64 }
        let payload: Payload
    }

    /// `message_edit` 的 payload 是完整消息对象（与 new_messages 条目同构）。
    private struct MessageEditFrame: Decodable {
        let payload: MessageDTO
    }

    /// ⚠️ typing 帧的用户挂在 `user` 下，字段是 **`id` / `name` / `nickname`**，
    /// **不是** `uid` / 只有 `nickname`（后端 `publicUser`：`{id, name, nickname, avatar?}`，
    /// preact `presenceHandlers.handleTypingStart` 读 `user.id` 与 `name || nickname`）。
    /// 早期写成 `uid` → 永远解不出用户 → 打字指示器从不显示。
    private struct TypingFrame: Decodable {
        struct User: Decodable {
            let id: String?
            let name: String?
            let nickname: String?
            let avatar: String?
        }
        let user: User?
    }

    static func decode(_ text: String) throws -> WsEvent {
        let data = Data(text.utf8)
        let decoder = JSONDecoder()
        let type = try decoder.decode(Envelope.self, from: data).type

        switch type {
        case "new_messages":
            let frame = try decoder.decode(NewMessagesFrame.self, from: data)
            return .newMessages(frame.payload.elements)

        case "online_count_update":
            let frame = try decoder.decode(OnlineCountFrame.self, from: data)
            return .onlineCount(frame.count)

        case "message_delete":
            let frame = try decoder.decode(MessageDeleteFrame.self, from: data)
            return .messageDeleted(id: frame.payload.id.value)

        // `message_updated` 是后端 bot 流对 `message_edit` 的别名，等同处理。
        case "message_edit", "message_updated":
            let frame = try decoder.decode(MessageEditFrame.self, from: data)
            return .messageEdited(frame.payload)

        case "typing_start", "typing_stop":
            let frame = try? decoder.decode(TypingFrame.self, from: data)
            let user = WsEvent.TypingUser(
                uid: frame?.user?.id,
                // 与 preact 一致：优先 name，回退 nickname。
                nickname: frame?.user?.name ?? frame?.user?.nickname,
                avatar: frame?.user?.avatar
            )
            return type == "typing_start" ? .typingStart(user) : .typingStop(user)

        case "reaction_add":
            let frame = try decoder.decode(ReactionAddFrame.self, from: data)
            return .reactionAdd(messageId: frame.payload.messageId, reaction: frame.payload.reaction)

        case "reaction_remove":
            let frame = try decoder.decode(ReactionRemoveFrame.self, from: data)
            return .reactionRemove(
                messageId: frame.payload.messageId,
                userId: frame.payload.userId,
                emoji: frame.payload.emoji
            )

        case "listen_state":
            let frame = try decoder.decode(ListenStateFrame.self, from: data)
            let state = try frame.state ?? frame.payload ?? decoder.decode(ListenPlayback.self, from: data)
            return .listenState(state, frame.event)

        case "listen_listeners":
            return .listenListeners(try decoder.decode(ListenListeners.self, from: data))

        case "pong":
            return .pong

        case "notification":
            return .notification

        // ── 已知但暂不处理（Phase 3 社交功能，届时再建模，不静默吞、保留 raw 可观测）──
        // read_state_update                已读回执   payload:{user_id, last_read_id}
        // presence_result / presence_update 在线名单   {users:[…]} / {user}
        //                                  iOS 目前只用 online_count_update 的人数，不渲染名单
        // 后端出站事件全集见 refs/backend `hub.broadcast`/`sendToUser` —— 已在此逐条对照。
        default:
            return .unhandled(type: type, raw: text)
        }
    }
}

private struct ListenStateFrame: Decodable {
    let state: ListenPlayback?
    let payload: ListenPlayback?
    let event: ListenEvent?
}

/// `reaction_add` 帧形状。
private struct ReactionAddFrame: Decodable {
    struct Payload: Decodable {
        let messageId: Int64
        let reaction: Reaction
        enum CodingKeys: String, CodingKey {
            case messageId = "message_id"
            case reaction
        }
    }
    let payload: Payload
}

/// `reaction_remove` 帧形状。
private struct ReactionRemoveFrame: Decodable {
    struct Payload: Decodable {
        let messageId: Int64
        let userId: Int64
        let emoji: String
        enum CodingKeys: String, CodingKey {
            case messageId = "message_id"
            case userId = "user_id"
            case emoji
        }
    }
    let payload: Payload
}

/// 客户端 → 服务端的 WS 帧。
enum WsCommand: Sendable {
    /// ⚠️ **必须带 uid**。后端按 uid + 内容哈希登记 pending_message，
    /// 不带 uid 时 tempId 永不回传，闭环静默失败。
    case identify(uid: String)
    /// **加入（开启 presence 分享）**。后端 `hub.join` 会 `identify(uid)` 并置 `sharePresence=true`，
    /// 之后本连接的 typing/presence 帧才会被广播并归属到本人（`hub.sendTyping` 前置：
    /// `ws.data.uid && ws.data.sharePresence`）。只发 identify 的连接**收不到也发不出**打字状态。
    /// name/avatar 供他人显示「XX 正在输入…」，缺省时后端回退成 uid。
    case join(uid: String, name: String?, avatar: String?)
    case ping
    /// 发送前登记乐观气泡。**必须先于发帖**，后端窗口 10 秒。
    case pendingMessage(tempID: String, content: String)
    case presence(open: Bool)
    case typingStart
    case typingStop
    case listenJoin
    case listenLeave

    var json: String {
        switch self {
        case .identify(let uid):
            return Self.encode(["type": "identify", "uid": uid])
        case .join(let uid, let name, let avatar):
            var user: [String: String] = ["id": uid]
            if let name, !name.isEmpty { user["name"] = name }
            if let avatar, !avatar.isEmpty { user["avatar"] = avatar }
            return Self.encodeObject(["type": "join", "user": user])
        case .ping:
            return #"{"type":"ping"}"#
        case .pendingMessage(let tempID, let content):
            return Self.encode(["type": "pending_message", "tempId": tempID, "content": content])
        case .presence(let open):
            return #"{"type":"presence","open":\#(open)}"#
        case .typingStart:
            return #"{"type":"typing_start"}"#
        case .typingStop:
            return #"{"type":"typing_stop"}"#
        case .listenJoin:
            return #"{"type":"listen_join"}"#
        case .listenLeave:
            return #"{"type":"listen_leave"}"#
        }
    }

    private static func encode(_ dict: [String: String]) -> String {
        encodeObject(dict)
    }

    /// 允许嵌套对象（join 的 `user` 是嵌套 dict）。
    private static func encodeObject(_ dict: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let json = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return json
    }
}

// 注：`ack` 帧在后端是空实现（`case 'ack': break;`），Android 发的 ackId 无人读取 —— iOS 不实现。
