import Foundation

// MARK: - FlexInt64

/// 后端 BIGINT 字段在 JSON 里 string/number 混用（VERIFICATION.md §1 实锤）：
/// `timestamp` / `bangumi_id` / `reply_to_id` 是字符串，`id` / `uid` / `db_id` 是数字。
/// 这个 spike 就是要用真实数据打穿它。
struct FlexInt64: Codable, Hashable, Sendable, CustomStringConvertible {
    let value: Int64
    /// 记录原始形态，spike 阶段用来统计"到底哪些字段是字符串"
    let wasString: Bool

    init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let i = try? c.decode(Int64.self) {
            value = i
            wasString = false
        } else if let s = try? c.decode(String.self) {
            guard let i = Int64(s) else {
                throw DecodingError.dataCorruptedError(
                    in: c, debugDescription: "FlexInt64: 字符串 \"\(s)\" 不是合法整数")
            }
            value = i
            wasString = true
        } else {
            throw DecodingError.dataCorruptedError(
                in: c, debugDescription: "FlexInt64: 既不是数字也不是字符串")
        }
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        // 回写按原形态，避免把后端认字符串的字段写成数字
        if wasString { try c.encode(String(value)) } else { try c.encode(value) }
    }

    var description: String { "\(value)\(wasString ? "(str)" : "")" }
}

// MARK: - DTO

/// 只建 spike 需要的子集。注意 VERIFICATION.md M2：`db_id` 必须建模，
/// 它与 `id` 在样本里同值但分页语义不同（`since_db_id` vs `before_id`），不能混用。
struct MessageDTO: Codable, Identifiable, Sendable {
    let id: FlexInt64
    let dbId: FlexInt64?
    let uid: FlexInt64?
    let bangumiId: FlexInt64?
    let nickname: String?
    let avatar: String?
    /// ⚠️ 后端字段名是 **`message`**，不是 `content`。
    /// 早期把它写成 `content: String?` —— **可选类型让解码"成功"但正文恒为 nil**，
    /// 界面显示空字符串，未被察觉。REST 与 WS 两侧字段名一致，都是 `message`。
    /// → 教训：必填字段不要一律写成可选，否则 schema 不匹配会被静默吞掉。
    let message: String?
    let timestamp: FlexInt64?
    let replyToId: FlexInt64?
    let isHtml: Bool?
    let editedAt: FlexInt64?
    let originalContent: String?
    let color: String?
    /// 消息种类（实测 "text"），与信封的 `type` 同名但语义不同，勿混
    let type: String?
    let isDeleted: Bool?

    enum CodingKeys: String, CodingKey {
        case id
        case dbId = "db_id"
        case uid
        case bangumiId = "bangumi_id"
        case nickname
        case avatar
        case message
        case timestamp
        case replyToId = "reply_to_id"
        case isHtml = "is_html"
        case editedAt = "edited_at"
        case originalContent = "original_content"
        case color
        case type
        case isDeleted = "is_deleted"
    }
}

/// WS `new_messages` 帧的信封 —— ⚠️ 消息数组挂在 **`payload`** 键下
struct NewMessagesFrame: Decodable, Sendable {
    let type: String
    let payload: [MessageDTO]
}

// MARK: - REST

enum SpikeREST {
    static let base = URL(string: "https://rd.ry.mk/api/v1")!

    /// ⚠️ VERIFICATION.md M1：`/messages` 返回**裸数组**，不是信封。
    /// 其他端点（/search、/gallery、/notifications…）才是 `{status:true, ...}`。
    static func recentMessages(limit: Int = 20) async throws -> [MessageDTO] {
        var comps = URLComponents(url: base.appendingPathComponent("messages"),
                                  resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "limit", value: String(limit))]
        let (data, resp) = try await URLSession.shared.data(from: comps.url!)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
        guard status == 200 else {
            throw NSError(domain: "SpikeREST", code: status,
                          userInfo: [NSLocalizedDescriptionKey: "HTTP \(status)"])
        }
        return try JSONDecoder().decode([MessageDTO].self, from: data)
    }
}

// MARK: - WebSocket

/// 极简 WS 客户端 —— 只为 S3 观测帧类型，不含重连/补洞（那是 Phase 1 的 DollarsSocket）。
actor SpikeSocket {
    private var task: URLSessionWebSocketTask?
    private var heartbeat: Task<Void, Never>?
    private let log: SpikeLog

    /// 正在等待回传的 tempId（`pending_message` 闭环用）
    private var watchedTempId: String?
    private var watchStartedAt: Date?

    init(log: SpikeLog) {
        self.log = log
    }

    var isConnected: Bool { task != nil }

    // MARK: - pending_message 闭环（VERIFICATION.md F1）

    /// 发帖**之前**先登记乐观气泡。后端按 uid + 内容哈希登记，窗口 10 秒；
    /// scraper 摄入该消息时会把 tempId 附在广播上回传。
    /// 补发 identify —— 冷启动时 `CHOBITS_UID` 尚未提取（它来自页面 JS），
    /// 连接时只能发不带 uid 的 identify。后端按 **uid + 内容哈希**登记 pending，
    /// 没有 uid 就匹配不上 tempId，闭环必然失败。拿到 uid 后必须补发。
    func reidentify(uid: String) async {
        await send(#"{"type":"identify","uid":"\#(uid)"}"#)
        await log.log("S3", "已补发带 uid 的 identify（uid=\(uid)）")
    }

    func registerPending(tempId: String, content: String) async {
        watchedTempId = tempId
        watchStartedAt = Date()
        let payload: [String: String] = ["type": "pending_message", "tempId": tempId, "content": content]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        await send(json)
        await log.log("S2", "已登记 pending_message tempId=\(tempId)")
    }

    func connect(uid: String?) async {
        let url = URL(string: "wss://rd.ry.mk/ws")!
        let t = URLSession.shared.webSocketTask(with: url)
        task = t
        t.resume()
        await log.log("S3", "WS 连接中 \(url.absoluteString)")

        // identify 必须在连接建立后立即发
        let identify = uid.map { #"{"type":"identify","uid":"\#($0)"}"# }
            ?? #"{"type":"identify"}"#
        await send(identify)

        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(25))
                guard !Task.isCancelled else { break }
                await self?.send(#"{"type":"ping"}"#)
            }
        }

        await receiveLoop()
    }

    func send(_ text: String) async {
        guard let task else { return }
        do {
            try await task.send(.string(text))
            await log.log("S3→", text)
        } catch {
            await log.log("S3", "发送失败 \(error.localizedDescription)", ok: false)
        }
    }

    private func receiveLoop() async {
        guard let task else { return }
        while !Task.isCancelled {
            do {
                let msg = try await task.receive()
                switch msg {
                case .string(let s):
                    await handle(s)
                case .data(let d):
                    await log.log("S3←", "二进制帧 \(d.count) bytes")
                @unknown default:
                    break
                }
            } catch {
                await log.log("S3", "接收中断 \(error.localizedDescription)", ok: false)
                return
            }
        }
    }

    private func handle(_ text: String) async {
        // 只提 type，正文太长会把日志刷爆（尤其 online_count_update ~0.7 帧/秒）
        struct Envelope: Decodable { let type: String }
        let type = (try? JSONDecoder().decode(Envelope.self, from: Data(text.utf8)))?.type ?? "?"

        // ★ pending_message 闭环命中判定：带 tempId 的 new_messages 回传
        if let tempId = watchedTempId, text.contains(tempId) {
            let elapsed = watchStartedAt.map { Date().timeIntervalSince($0) } ?? -1
            watchedTempId = nil
            watchStartedAt = nil
            await log.log("S2", String(format: "★ tempId 回传命中！帧=%@ 耗时=%.2fs — pending_message 闭环成立", type, elapsed), ok: true)
            await log.log("S2", "命中帧全文：\(text)")
            return
        }

        // online_count_update 频率高（~0.7 帧/秒），单独降噪
        if type == "online_count_update" {
            await log.log("S3←", text)
            return
        }
        let head = text.count > 400 ? String(text.prefix(400)) + "…" : text
        await log.log("S3←", "\(type)  \(head)")
    }

    func disconnect() async {
        heartbeat?.cancel()
        heartbeat = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        await log.log("S3", "WS 已断开")
    }
}
