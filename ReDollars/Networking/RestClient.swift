import Foundation
import OSLog

/// 后端 REST 客户端（对标 Android 的 `RestApi.kt`）。
///
/// ⚠️ **端点响应形状不统一**（`VERIFICATION.md` M1，Phase 0 实测确认）：
/// - `GET /messages` 返回**裸数组**
/// - `/search`、`/gallery`、`/notifications`、`/users/*`、`/favorites` 返回**信封** `{status:true, ...}`
///
/// 解码层不能统一处理，故此处按端点分别建模。
actor RestClient {

    private let logger = Logger(subsystem: "mk.ry.redollars", category: "rest")
    private let session: URLSession
    private let decoder = JSONDecoder()

    /// rymk-auth 的 JWT。为 nil 时请求匿名发出 —— 读接口本就允许匿名，
    /// 所以**不能**因为没有 token 就拒绝发请求。
    private var authToken: String?

    init(session: URLSession = .shared) {
        self.session = session
    }

    /// 更新后端鉴权 token。授权完成、或启动时从 Keychain 恢复后调用。
    func setAuthToken(_ token: String?) {
        authToken = token
        logger.notice("Bearer token \(token == nil ? "已清除" : "已设置", privacy: .public)")
    }

    /// 给请求挂上 `Authorization`。没有 token 就原样返回 —— 匿名读依然要能跑。
    private func authorized(_ request: URLRequest) -> URLRequest {
        guard let authToken else { return request }
        var authorized = request
        authorized.setValue("Bearer \(authToken)", forHTTPHeaderField: "Authorization")
        return authorized
    }

    // MARK: - 错误

    enum RestError: LocalizedError {
        case httpStatus(Int)
        case notAuthenticated
        case decoding(any Error)

        var errorDescription: String? {
            switch self {
            case .httpStatus(let code): "HTTP \(code)"
            case .notAuthenticated: "未登录"
            case .decoding(let error): "解码失败：\(error)"
            }
        }
    }

    // MARK: - 消息

    /// 最近消息。**裸数组，非信封。**
    func recentMessages(limit: Int = 40) async throws -> [MessageDTO] {
        try await getBareArray("messages", query: ["limit": String(limit)])
    }

    /// 历史回溯。用 `id`（不是 `dbId`）作游标。
    func messages(before id: FlexInt64, limit: Int = 40) async throws -> [MessageDTO] {
        try await getBareArray("messages", query: ["before_id": id.description, "limit": String(limit)])
    }

    /// 补洞：断线重连后拿本地最大 db id 拉增量。
    /// ⚠️ 用 `dbId` 而非 `id` —— 两者同值但分页语义不同（`VERIFICATION.md` M2）。
    func messages(sinceDbID id: FlexInt64, limit: Int = 200) async throws -> [MessageDTO] {
        try await getBareArray("messages", query: ["since_db_id": id.description, "limit": String(limit)])
    }

    /// 单条消息的上下文 —— 通知点击深链跳转用（`VERIFICATION.md` F4）。
    func context(of id: FlexInt64) async throws -> [MessageDTO] {
        try await getBareArray("messages/context/\(id.description)", query: [:])
    }

    /// 搜索消息。后端返回 `{"status":true,"results":[...],"hasMore":bool}`。
    /// 支持 `user:xxx` / `from:xxx` 前缀按用户过滤。
    func searchMessages(query: String, limit: Int = 50, offset: Int = 0) async throws -> (results: [MessageDTO], hasMore: Bool) {
        struct SearchEnvelope: Decodable {
            let status: Bool
            let results: LenientArray<MessageDTO>
            let hasMore: Bool
        }
        let (data, response) = try await request("search", query: [
            "q": query,
            "limit": String(limit),
            "offset": String(offset),
        ])
        try Self.ensureHTTPOK(response)
        do {
            let envelope = try decoder.decode(SearchEnvelope.self, from: data)
            return (envelope.results.elements, envelope.hasMore)
        } catch {
            throw RestError.decoding(error)
        }
    }

    /// 发帖兜底确认。
    ///
    /// `pending_message` 的 tempId 回传是主路径；本端点是它失效时的补救
    /// （WS 断开、10 秒窗口过期等）。
    ///
    /// ⚠️ **服务端只回溯 20 秒**（`messagesApi.ts`：`cutoff = now - 20`），
    /// 且按 uid + **空白折叠后的正文**精确匹配。所以兜底必须在发送后很快发起，
    /// 拖久了即使消息已入库也查不到。
    ///
    /// 返回 nil 表示未找到（不代表发送失败，可能只是超出回溯窗口）。
    func confirmMessage(uid: Int64, message: String) async throws -> MessageDTO? {
        struct ConfirmEnvelope: Decodable {
            let status: Bool
            let found: Bool
            let message: MessageDTO?
        }

        var request = URLRequest(url: AppConfig.backendAPI.appendingPathComponent("messages/confirm"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["uid": uid, "message": message])

        let (data, response) = try await session.data(for: authorized(request))
        try Self.ensureHTTPOK(response)
        do {
            let envelope = try decoder.decode(ConfirmEnvelope.self, from: data)
            return envelope.found ? envelope.message : nil
        } catch {
            throw RestError.decoding(error)
        }
    }

    // MARK: - 反应

    /// 切换消息反应。后端 `messagesApi.ts` toggleReaction：
    /// 同用户同 emoji → 删除；同用户不同 emoji → 替换；无记录 → 新增。
    /// 返回 `{"status":true,"action":"added|replaced|removed","data":<reaction>}`。
    func toggleReaction(messageId: Int64, emoji: String, userId: Int64, nickname: String) async throws -> String {
        struct ToggleEnvelope: Decodable {
            let status: Bool
            let action: String
            let data: Reaction?
        }

        var request = URLRequest(url: AppConfig.backendAPI.appendingPathComponent("messages/\(messageId)/reactions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "user_id": userId,
            "nickname": nickname,
            "emoji": emoji,
        ])

        let (data, response) = try await session.data(for: authorized(request))
        try Self.ensureHTTPOK(response)
        do {
            return try decoder.decode(ToggleEnvelope.self, from: data).action
        } catch {
            throw RestError.decoding(error)
        }
    }

    // MARK: - 撤回 / 编辑自己的消息

    /// 撤回自己的消息。`DELETE /messages/{id}`，**需 Bearer**（后端校验 uid 归属，
    /// 置 `is_deleted=TRUE`、清空正文并广播 `message_delete`）。非本人发的会 403。
    func deleteMessage(id: Int64) async throws {
        var request = URLRequest(url: AppConfig.backendAPI.appendingPathComponent("messages/\(id)"))
        request.httpMethod = "DELETE"
        let (_, response) = try await session.data(for: authorized(request))
        try Self.ensureHTTPOK(response)
    }

    /// 编辑自己的消息。`PUT /messages/{id}`，body `{content}`，**需 Bearer**。
    /// 成功后端广播 `message_edit`（完整新消息），本地由 WS 就地替换。
    func editMessage(id: Int64, content: String) async throws {
        var request = URLRequest(url: AppConfig.backendAPI.appendingPathComponent("messages/\(id)"))
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["content": content])
        let (_, response) = try await session.data(for: authorized(request))
        try Self.ensureHTTPOK(response)
    }

    // MARK: - 已读状态

    /// 拉取当前已读位置。`{"status":true,"last_read_id":N}`。
    func getReadState(userId: Int64) async throws -> Int64 {
        struct ReadStateEnvelope: Decodable {
            let status: Bool
            let lastReadId: Int64
            enum CodingKeys: String, CodingKey {
                case status
                case lastReadId = "last_read_id"
            }
        }
        let (data, response) = try await request("messages/read", query: ["user_id": String(userId)])
        try Self.ensureHTTPOK(response)
        do {
            return try decoder.decode(ReadStateEnvelope.self, from: data).lastReadId
        } catch {
            throw RestError.decoding(error)
        }
    }

    /// 上报已读位置（只增不减）。
    func updateReadState(userId: Int64, lastReadId: Int64) async throws {
        var request = URLRequest(url: AppConfig.backendAPI.appendingPathComponent("messages/read"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "user_id": userId,
            "last_read_id": lastReadId,
        ])
        let (_, response) = try await session.data(for: authorized(request))
        try Self.ensureHTTPOK(response)
    }

    // MARK: - 通知

    /// 拉取未读通知列表。`{"status":true,"notifications":[...]}`。
    func notifications(userId: Int64) async throws -> [AppNotification] {
        struct NotificationsEnvelope: Decodable {
            let status: Bool
            let notifications: [AppNotification]
        }
        let (data, response) = try await request("notifications", query: ["uid": String(userId)])
        try Self.ensureHTTPOK(response)
        do {
            return try decoder.decode(NotificationsEnvelope.self, from: data).notifications
        } catch {
            throw RestError.decoding(error)
        }
    }

    /// 标记单条通知已读。
    func markNotificationRead(id: Int64, userId: Int64) async throws {
        var request = URLRequest(url: AppConfig.backendAPI.appendingPathComponent("notifications/\(id)/read"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["uid": userId])
        let (_, response) = try await session.data(for: authorized(request))
        try Self.ensureHTTPOK(response)
    }

    /// 全部标记已读。
    func markAllNotificationsRead(userId: Int64) async throws {
        var request = URLRequest(url: AppConfig.backendAPI.appendingPathComponent("notifications/read-all"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["uid": userId])
        let (_, response) = try await session.data(for: authorized(request))
        try Self.ensureHTTPOK(response)
    }

    // MARK: - 用户

    /// 用户资料卡：`GET /users/:id` → `{status, data}`。
    /// 后端会现算聊天活跃度 stats。查不到返回 nil（HTTP 200 + status:false 或 404 都算查不到）。
    func userProfile(uid: Int64) async throws -> UserProfile? {
        struct Envelope: Decodable {
            let status: Bool
            let data: UserProfile?
        }
        let (data, response) = try await request("users/\(uid)", query: [:])
        // 404 = 用户不存在，按「查不到」处理而非抛错。
        if let http = response as? HTTPURLResponse, http.statusCode == 404 { return nil }
        try Self.ensureHTTPOK(response)
        do {
            let env = try decoder.decode(Envelope.self, from: data)
            return env.status ? env.data : nil
        } catch {
            throw RestError.decoding(error)
        }
    }

    /// @ 提及自动补全：`GET /users/search?q=&exact=true&limit=` → `{status, data:[...]}`。
    /// 匹配昵称/username 子串（同网页版 completer）。失败/空返回空数组，不抛（补全不该打断输入）。
    func searchUsers(query: String, limit: Int = 8) async -> [UserSearchResult] {
        struct Envelope: Decodable {
            let status: Bool
            let data: [UserSearchResult]
        }
        do {
            let (data, response) = try await request("users/search", query: [
                "q": query, "exact": "true", "limit": String(limit),
            ])
            try Self.ensureHTTPOK(response)
            let env = try decoder.decode(Envelope.self, from: data)
            return env.status ? env.data : []
        } catch {
            logger.error("用户搜索失败：\(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    /// `POST /users/lookup-by-name {usernames}` → `{status, data:{name:{id,nickname}|null}}`。
    /// Bangumi 站内绝交名单存的是 username，消息里带的是 uid —— 据此把 username 解析成 uid。
    /// 解不出的名字后端回 null，这里直接丢弃。失败返回空，不抛（屏蔽解析不该打断主流程）。
    func lookupUsersByName(_ usernames: [String]) async -> [String: Int64] {
        guard !usernames.isEmpty else { return [:] }
        struct Envelope: Decodable {
            let status: Bool
            let data: [String: Entry?]
            struct Entry: Decodable { let id: FlexInt64 }
        }
        do {
            var request = URLRequest(url: AppConfig.backendAPI.appendingPathComponent("users/lookup-by-name"))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["usernames": usernames])
            let (data, response) = try await session.data(for: authorized(request))
            try Self.ensureHTTPOK(response)
            let env = try decoder.decode(Envelope.self, from: data)
            guard env.status else { return [:] }
            return env.data.reduce(into: [String: Int64]()) { acc, pair in
                if let entry = pair.value { acc[pair.key] = entry.id.value }
            }
        } catch {
            logger.error("username→uid 解析失败：\(error.localizedDescription, privacy: .public)")
            return [:]
        }
    }

    // MARK: - 认证

    /// ⚠️ **未认证时返回 HTTP 200 + `{"status":false}`，不是 401。**
    /// 判定必须看 `status` 字段而非 HTTP 状态码，否则会把未登录误判为已登录
    /// （`VERIFICATION.md` M3）。
    func isAuthenticated() async throws -> Bool {
        struct AuthMeEnvelope: Decodable {
            let status: Bool
        }
        let (data, response) = try await request("auth/me", query: [:])
        try Self.ensureHTTPOK(response)
        do {
            return try decoder.decode(AuthMeEnvelope.self, from: data).status
        } catch {
            throw RestError.decoding(error)
        }
    }

    // MARK: - 内部

    /// ⚠️ 用 `LenientArray` 而非 `[MessageDTO]`：单条严格、整批容错。
    /// 直接解 `[MessageDTO]` 时一条坏数据会让整批 40 条全废（已踩过，见 `LenientArray` 注释）。
    private func getBareArray(_ path: String, query: [String: String]) async throws -> [MessageDTO] {
        let (data, response) = try await request(path, query: query)
        try Self.ensureHTTPOK(response)
        do {
            let batch = try decoder.decode(LenientArray<MessageDTO>.self, from: data)
            for failure in batch.failures {
                logger.error("第 \(failure.index) 条解码失败已跳过：\(String(describing: failure.error), privacy: .public)")
            }
            return batch.elements
        } catch {
            throw RestError.decoding(error)
        }
    }

    private func request(_ path: String, query: [String: String]) async throws -> (Data, URLResponse) {
        var components = URLComponents(
            url: AppConfig.backendAPI.appendingPathComponent(path),
            resolvingAgainstBaseURL: false
        )
        if !query.isEmpty {
            components?.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = components?.url else {
            throw RestError.httpStatus(-1)
        }
        // ⚠️ 从 `session.data(from: url)` 改成走 URLRequest —— 前者没有挂 header 的地方，
        // Bearer 会被静默丢掉。
        return try await session.data(for: authorized(URLRequest(url: url)))
    }

    private static func ensureHTTPOK(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            throw RestError.httpStatus(http.statusCode)
        }
    }
}
