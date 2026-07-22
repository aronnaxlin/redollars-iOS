import Foundation

/// 服务端 → 客户端的 WS 帧。
///
/// 权威清单见后端 `http/openapi.ts` 的 `x-realtime` 段；
/// 帧形状经 Phase 0 实测（`SPIKE.md` §3）。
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
    case pong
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
    /// 不是裸数组，也不是 `messages`（`SPIKE.md` §3 实测）。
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

    private struct TypingFrame: Decodable {
        struct User: Decodable {
            let uid: String?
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
                uid: frame?.user?.uid,
                nickname: frame?.user?.nickname,
                avatar: frame?.user?.avatar
            )
            return type == "typing_start" ? .typingStart(user) : .typingStop(user)

        case "pong":
            return .pong

        // ── 已知但暂不处理（Phase 3 社交功能，届时再建模，不静默吞、保留 raw 可观测）──
        // reaction_add / reaction_remove   表情回应   payload:{message_id, reaction / emoji…}
        // read_state_update                已读回执   payload:{user_id, last_read_id}
        // presence_result / presence_update 在线名单   {users:[…]} / {user}
        //                                  iOS 目前只用 online_count_update 的人数，不渲染名单
        // notification                     用户通知/@提及推送（无通知中心；推送在 Phase 4）
        // 后端出站事件全集见 refs/backend `hub.broadcast`/`sendToUser` —— 已在此逐条对照。
        default:
            return .unhandled(type: type, raw: text)
        }
    }
}

/// 客户端 → 服务端的 WS 帧。
enum WsCommand: Sendable {
    /// ⚠️ **必须带 uid**。后端按 uid + 内容哈希登记 pending_message，
    /// 不带 uid 时 tempId 永不回传，闭环静默失败（`SPIKE.md` §2 坑 4）。
    case identify(uid: String)
    case ping
    /// 发送前登记乐观气泡。**必须先于发帖**，后端窗口 10 秒。
    case pendingMessage(tempID: String, content: String)
    case presence(open: Bool)
    case typingStart
    case typingStop

    var json: String {
        switch self {
        case .identify(let uid):
            return Self.encode(["type": "identify", "uid": uid])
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
        }
    }

    private static func encode(_ dict: [String: String]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let json = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return json
    }
}

// 注：`ack` 帧在后端是空实现（`case 'ack': break;`），Android 发的 ackId 无人读取 —— iOS 不实现。
