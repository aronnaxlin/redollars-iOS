import Foundation
import OSLog

/// rymk-auth 统一登录（`auth.ry.mk`）。
///
/// 本项目有**两套互相独立的认证**，别混：
///
/// | | 用途 | 载体 |
/// |---|---|---|
/// | Bangumi 会话 | WebView 同源发帖 | cookie（`BangumiSession`） |
/// | **rymk-auth JWT** | 后端鉴权接口 + `up.ry.mk` 上传 | 本类 + Keychain |
///
/// 这个 JWT 同时被后端和上传服务器接受；旧的不透明 `dollars_auth` token 上传服务器不认。
///
/// ## 流程
///
/// 1. WebView 打开 popup 模式的 `/api/auth/bangumi/start`
/// 2. auth.ry.mk 重定向到 Bangumi OAuth 授权页（用户看到的「授权一个 Bangumi app」）
/// 3. 用户授权后，回调页 `window.opener.postMessage` 交出 JWT
/// 4. `AuthBridge` 的 opener shim 接住（真 WebView 没有 opener）
/// 5. **拿到 JWT 后必须把 WebView 导航回 bgm.tv**，否则同源发帖失效
@MainActor
@Observable
final class RymkAuth {

    private let logger = Logger(subsystem: "mk.ry.redollars", category: "rymkauth")

    private static let baseURL = "https://auth.ry.mk"
    private static let client = "re-dollars"
    /// 服务端按客户端白名单校验 `origin`，自定义 App scheme 会被拒；
    /// bgm.tv 是被允许的 https origin。我们从 opener shim 里拿 token，
    /// 而不是真的跨窗口 post，所以这个校验能过就够了。
    private static let origin = "https://bgm.tv"

    private static let keychainAccount = "rymk_auth_jwt"
    private static let backendTokenAccount = "rd_backend_token"

    private(set) var backendToken: String?
    private var isExchanging = false

    var backendBearer: String? { backendToken ?? token }

    /// 当前有效的 JWT。启动时从 Keychain 恢复。
    private(set) var token: String?

    /// 本次请求的 nonce。非 nil 即表示**授权正在进行中**。
    ///
    /// ⚠️ 这个字段同时承担「在途保护」：OAuth 重定向链会经过仍然暴露 `CHOBITS_UID`
    /// 的 bgm.tv 页面（`/oauth/authorize`），会**二次触发登录检测**。
    /// 若此时重新发起授权就会 mint 新 nonce，导致回来的 JWT 因 state 不匹配被拒。
    private(set) var pendingNonce: String?

    /// 需要 WebView 打开的授权 URL。非 nil 时登录界面应当可见 ——
    /// 用户要在里面完成 bgm.tv 登录与授权。
    private(set) var requestURL: URL?

    var isAuthorized: Bool { token != nil || backendToken != nil }

    init() {
        backendToken = KeychainStore.load(account: Self.backendTokenAccount)
        token = KeychainStore.load(account: Self.keychainAccount)
        if token != nil {
            logger.info("已从 Keychain 恢复 rymk-auth JWT")
        }
    }

    /// 发起授权。
    ///
    /// - Parameter force: 已有 token 时是否强制重授权。
    /// - Returns: 是否真的发起了新请求。已有 token、或已有请求在途时返回 `false`。
    @discardableResult
    func beginAuthorization(force: Bool = false) -> Bool {
        // 在途保护：让正在跑的那次跑完，不要重新 mint nonce
        guard pendingNonce == nil else {
            logger.info("已有授权在途，忽略重复发起")
            return false
        }
        guard force || token == nil else { return false }

        let nonce = UUID().uuidString
        pendingNonce = nonce
        requestURL = Self.startURL(state: nonce)
        // ⚠️ 埋点一律 .notice + privacy: .public：
        // .debug 不落盘也不参与流式输出，默认插值会被打码成 <private>。
        logger.notice("① 发起授权 nonce=\(Self.brief(nonce), privacy: .public) url=\(self.requestURL?.absoluteString ?? "nil", privacy: .public)")
        return true
    }

    /// 日志里只印前 8 位 —— 够对比是否同一个值，又不至于把整串 token/nonce 摊在日志里。
    private static func brief(_ value: String) -> String {
        String(value.prefix(8))
    }

    /// 收到 opener shim 转发的消息。
    ///
    /// - Returns: 授权是否就此完成（`true` 时调用方需要把 WebView 导航回 bgm.tv）。
    @discardableResult
    func handle(_ message: AuthBridge.Message) -> Bool {
        logger.notice("③ 收到消息 ok=\(message.ok, privacy: .public) state=\(Self.brief(message.state ?? "nil"), privacy: .public) 期望=\(Self.brief(self.pendingNonce ?? "nil"), privacy: .public) token长度=\(message.token?.count ?? 0, privacy: .public)")

        // state 必须与本次 mint 的 nonce 一致，否则是过期或外来的 popup 消息
        guard let nonce = pendingNonce, message.state == nonce else {
            logger.error("✗ state 不匹配，已忽略该 token（若 state=nil 说明回调页没回传 state；若两值不同说明 nonce 被重 mint 过 —— 检查在途保护）")
            return false
        }
        guard message.ok, let token = message.token, !token.isEmpty else {
            logger.error("✗ 授权失败或 token 为空 ok=\(message.ok, privacy: .public)")
            reset()
            return false
        }

        self.token = token
        KeychainStore.save(token, account: Self.keychainAccount)
        clearBackendToken()
        pendingNonce = nil
        requestURL = nil

        // 回读一次，确认真的写进去了 —— 只看内存里的变量证明不了持久化成功
        let persisted = KeychainStore.load(account: Self.keychainAccount) != nil
        logger.notice("④ JWT 入库 Keychain回读=\(persisted ? "成功" : "失败", privacy: .public) \(Self.describe(token), privacy: .public)")
        return true
    }

    /// 解出 JWT 载荷里的关键字段。
    ///
    /// 这是**真正的验证**：拿到一个非空字符串不代表鉴权成功，
    /// 得看它确实是三段式 JWT、能解出 uid、且没过期。
    private static func describe(_ token: String) -> String {
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { return "⚠️ 不是三段式 JWT（段数=\(parts.count)）" }

        // JWT 用 base64url，且省略了尾部填充，要补回来才能解
        var payload = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)

        guard let data = Data(base64Encoded: payload),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return "⚠️ 载荷解不开" }

        var fields: [String] = []
        for key in ["sub", "uid", "user_id", "client", "iss"] {
            if let value = object[key] { fields.append("\(key)=\(value)") }
        }
        if let exp = object["exp"] as? TimeInterval {
            let expiry = Date(timeIntervalSince1970: exp)
            let valid = expiry > Date()
            fields.append("exp=\(expiry.formatted(date: .abbreviated, time: .shortened))(\(valid ? "有效" : "已过期"))")
        }
        return fields.isEmpty ? "载荷无可识别字段" : fields.joined(separator: " ")
    }

    /// 放弃当前在途请求（用户关掉了登录界面等）。
    func reset() {
        pendingNonce = nil
        requestURL = nil
    }

    func signOut() {
        if let backendToken { Self.revoke(backendToken) }
        token = nil
        KeychainStore.delete(account: Self.keychainAccount)
        clearBackendToken()
        reset()
        logger.info("rymk-auth JWT 已清除")
    }

    func upgradeToBackendTokenIfNeeded() async {
        guard backendToken == nil, let jwt = token, !isExchanging else { return }
        isExchanging = true
        defer { isExchanging = false }
        do {
            guard let exchanged = try await Self.tokenLogin(jwt) else {
                logger.notice("token-login 未通过（JWT 可能已过期），继续用 JWT")
                return
            }
            guard token == jwt else { return }
            backendToken = exchanged
            KeychainStore.save(exchanged, account: Self.backendTokenAccount)
            logger.notice("已换取长效后端 token")
        } catch {
            logger.error("token-login 请求失败：\(error.localizedDescription, privacy: .public)")
        }
    }

    func invalidateBackendToken() {
        guard backendToken != nil else { return }
        logger.notice("长效后端 token 已失效，丢弃")
        clearBackendToken()
    }

    private func clearBackendToken() {
        backendToken = nil
        KeychainStore.delete(account: Self.backendTokenAccount)
    }

    private static func tokenLogin(_ jwt: String) async throws -> String? {
        var req = URLRequest(url: AppConfig.backendAPI.appendingPathComponent("auth/token-login"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["token": jwt])
        req.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
        return try parseTokenLogin(data)
    }

    nonisolated static func parseTokenLogin(_ data: Data) throws -> String? {
        struct Envelope: Decodable { let status: Bool; let token: String? }
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        guard envelope.status, let token = envelope.token, !token.isEmpty else { return nil }
        return token
    }

    private static func revoke(_ token: String) {
        var req = URLRequest(url: AppConfig.backendAPI.appendingPathComponent("auth/logout"))
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        Task.detached { _ = try? await URLSession.shared.data(for: req) }
    }

    // MARK: - URL 构造

    /// popup 模式的 `/start`。`state` 是本次请求的 nonce，会原样回传在 postMessage 里。
    static func startURL(state: String) -> URL? {
        var components = URLComponents(string: "\(baseURL)/api/auth/bangumi/start")
        components?.queryItems = [
            URLQueryItem(name: "mode", value: "popup"),
            URLQueryItem(name: "client", value: client),
            URLQueryItem(name: "origin", value: origin),
            URLQueryItem(name: "state", value: state),
        ]
        return components?.url
    }
}
