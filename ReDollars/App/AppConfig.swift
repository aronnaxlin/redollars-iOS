import Foundation

/// 端点与协议常量（对标 Android 的 `Config.kt`）。
///
enum AppConfig {

    // MARK: - 端点

    static let backendAPI = URL(string: "https://rd.ry.mk/api/v1")!
    static let websocket = URL(string: "wss://rd.ry.mk/ws")!
    static let embedOrigin = URL(string: "https://rd.ry.mk/")!

    /// 登录与发帖统一用这个域。**发帖必须在此域内同源发出**，
    /// 原生 HTTP 栈携带 cookie 会被 Bangumi 静默忽略。
    static let bgmHost = URL(string: "https://bgm.tv")!
    static let dollarsPost = "https://bgm.tv/dollars?ajax=1"

    /// 消息里的 `avatar` 是相对路径，需拼此前缀；
    /// 但 `typing_*` 帧与 `/users/*` 返回的是绝对 URL —— 统一走 `avatarURL(_:)` 归一化。
    static let avatarBase = "https://lain.bgm.tv/pic/user/l/"

    static let authBase = URL(string: "https://auth.ry.mk")!
    static let uploadImage = "https://up.ry.mk/api/upload"
    static let uploadFile = "https://up.ry.mk/api/upload/file"
    static let bmoManifest = "https://bgm.tv/js/lib/bmo/assets/manifest.local.json"
    /// BMO 部件图与 manifest 都挂在 bgm.tv 本站；bgm.tv 在 Cloudflare 后，非浏览器 UA 会被拒，
    /// 故抓取时带桌面浏览器 UA（对照 Android `Config.BROWSER_UA`）。
    static let bmoBase = "https://bgm.tv"
    static let browserUA = "Mozilla/5.0 (X11; Linux x86_64; rv:140.0) Gecko/20100101 Firefox/140.0"

    // MARK: - 时序

    static let heartbeatInterval: Duration = .seconds(25)
    static let reconnectDelay: Duration = .seconds(2)

    /// 后端 `MESSAGE_CONFIRM_WINDOW_MS`。`pending_message` 登记后超过此窗口
    /// 未收到带 tempId 的回传，则退回 `POST /messages/confirm` 兜底。
    static let pendingMessageWindow: Duration = .seconds(10)

    /// 发帖 JS 桥的兜底超时。`evaluateJavaScript` 对 async IIFE 会立即返回
    /// "unsupported type" 错误（**那不是失败**），真正结果只由 JS 桥回调给出，
    /// 因此必须有独立超时防永久挂起。
    static let postBridgeTimeout: Duration = .seconds(20)

    /// WebView 导航等待上限。超时后发送必须失败可见，不能把发送键一直卡住。
    static let navigationTimeout: Duration = .seconds(15)

    /// `pending_message` 必须真正写出后再发帖。socket 断开时排队等重连，超过此时长则失败。
    static let pendingTransmitTimeout: Duration = .seconds(12)

    /// 对照官方 Android `confirmLoop`：回声未到时轮询 confirm，而不是只查一次。
    static let confirmAttempts = 12

    /// `online_count_update` 实测约 0.7 帧/秒，UI 更新必须节流。
    static let onlineCountDebounce: Duration = .seconds(1)

    /// `WKWebsiteDataStore` 的 cookie 从磁盘异步加载，冷启动瞬时读会得到空集。
    /// 启动态判定必须重试至非空。
    static let cookieLoadRetries = 8
    static let cookieLoadRetryDelay: Duration = .milliseconds(150)

    // MARK: - 凭证

    /// **登录态的唯一判据**。`chii_sec_id` 匿名访客也会被种，
    /// 用它判断登录会产生假阳性。
    static let authCookieName = "chii_auth"

    /// `CHOBITS_UID` 只在**首页**的全局 JS 变量里有；
    /// `/dollars` 是极简壳页面（整页仅 1 个 `<script>`），取不到。
    static let uidExtractionPath = "/"

    // MARK: - 工具

    /// 头像路径归一化 —— 相对路径与绝对 URL 混用，统一在此收敛。
    static func avatarURL(_ raw: String?) -> URL? {
        guard let raw, !raw.isEmpty else { return nil }
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") {
            return URL(string: raw)
        }
        return URL(string: avatarBase + raw)
    }

    /// 媒体/表情路径归一化。表情是 bgm 相对路径（`/img/smiles/...`），
    /// 自定义表情与消息图片是完整 URL。
    static func mediaURL(_ raw: String) -> URL? {
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") {
            return URL(string: raw)
        }
        return URL(string: bgmHost.absoluteString + raw)
    }
}
