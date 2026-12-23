import Foundation
import Observation
import OSLog
import UIKit
import WebKit

/// 常驻的 Bangumi WebView 引擎：承载登录会话，并为 Phase 1 的发帖 JS 桥预留入口。
///
/// 用 WKWebView 而非 iOS 26 的 `WebView`/`WebPage` 是**有意的例外**：
/// 需要 `httpCookieStore` 访问 + JS 桥 + `window.opener` shim，且要向下兼容 iOS 17。
@MainActor
@Observable
final class BangumiWebEngine: NSObject {

    private let logger = Logger(subsystem: "mk.ry.redollars", category: "webview")

    let webView: WKWebView

    /// WebView 的唯一长命宿主 —— 保证全程只被 addSubview 一次，不在宿主间搬迁。
    @ObservationIgnored
    private(set) lazy var hostController: WebHostController = WebHostController(webView: webView)

    private(set) var currentURL: URL?
    private(set) var isLoading = false

    /// Everyone waiting for the current navigation to end, successfully or not.
    @ObservationIgnored
    private var navigationWaiters: [NavigationWaiter] = []

    /// 从登录态 bgm 页面收割到的 `data_ignore_users`（混合 uid 与 username 的字符串数组）。
    /// 对照 android 的 `onIgnoreList` —— Bangumi 把绝交名单渲染进登录页的这个全局变量。
    @ObservationIgnored
    var onIgnoreListHarvested: (([String]) -> Void)?

    /// 发帖结果由 JS 桥异步送回，用 continuation 接住
    @ObservationIgnored
    private var postContinuation: CheckedContinuation<PostResult, Never>?
    /// One post at a time: the JS bridge answers without saying which post it answers.
    @ObservationIgnored
    private var postTail: Task<PostResult, Never>?
    @ObservationIgnored
    private var postSerial = 0

    struct PostResult: Sendable {
        let ok: Bool
        let httpStatus: Int
        let bodyHead: String
        let timedOut: Bool
        let outcome: PostBridge.Outcome
    }

    override init() {
        let config = WKWebViewConfiguration()
        // default data store 是持久化的 —— 会话跨 App 重启存活依赖它（Phase 0 已验证）
        config.websiteDataStore = .default()
        let controller = WKUserContentController()
        config.userContentController = controller
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        self.webView = WKWebView(frame: .zero, configuration: config)
        super.init()

        // ⚠️ 关掉滚动视图的「延迟触摸」簿记。
        // Phase 0 实测：不关的话，触摸 WebView 会稳定崩溃于
        //   -[__NSArrayM insertObject:atIndex:] object cannot be nil
        //   ← -[UIGestureRecognizer _delayTouchesForEvent:inPhase:]
        // 该规避在 iOS 26.3.1 模拟器与 iOS 27 真机上均验证有效。
        // **这是对症规避，根因未查明**。
        webView.scrollView.delaysContentTouches = false
        webView.scrollView.canCancelContentTouches = true

        webView.navigationDelegate = self
        controller.add(self, name: PostBridge.handlerName)
        controller.add(self, name: AuthBridge.handlerName)

        // ⚠️ **必须 atDocumentStart**。rymk-auth 回调页用 `window.opener && ...` 保护
        // 那次 postMessage，晚一步注入判空就已经短路，JWT 被静默丢弃。
        // `forMainFrameOnly: true` —— 回调页是主框架，子框架不需要也不该拿到这个 shim。
        //
        // 注：WKUserScript 无法按 host 限定，脚本自身用 `__rdAuthHook` 做幂等，
        // 且只有 auth.ry.mk 的回调页会去调 `window.opener.postMessage`，
        // 落到 bgm.tv 上是惰性的、不产生副作用。
        controller.addUserScript(
            WKUserScript(
                source: AuthBridge.openerShim,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            )
        )
    }

    /// rymk-auth 的 JWT 送达回调。由 `RymkAuth` 消费。
    @ObservationIgnored
    var onAuthMessage: ((AuthBridge.Message) -> Void)?

    // MARK: - 发帖

    /// 在 WebView 内以同源 fetch 发帖。
    ///
    /// 前置：WebView 必须停在 **bgm.tv 域**下（同源只看域，不看路径）。
    /// 调用方负责保证，见 `ensureOnBangumiOrigin()`。
    func postToDollars(_ message: String) async -> PostResult {
        let previous = postTail
        let post = Task { [weak self] () -> PostResult in
            _ = await previous?.value
            guard let self else {
                return PostResult(ok: false, httpStatus: -1, bodyHead: "引擎已释放", timedOut: false, outcome: .unknown)
            }
            return await self.performPost(message)
        }
        postTail = post
        return await post.value
    }

    private func performPost(_ message: String) async -> PostResult {
        postSerial += 1
        let serial = postSerial
        return await withCheckedContinuation { continuation in
            postContinuation = continuation

            // 同源 fetch 的前置条件就是「WebView 停在 bgm.tv 域」，
            // 发帖失败时第一件要确认的就是它 —— 直接记下来，省得靠猜。
            logger.notice("发帖前 WebView 位置：\(self.currentURL?.absoluteString ?? "nil", privacy: .public)")

            // ⚠️ 这里的错误回调**不代表发帖失败** —— async IIFE 返回 Promise，
            // WebKit 序列化不了，会立即回一个 "unsupported type" 错误。
            // 早期版本在此分支 resume(ok:false)，导致界面报失败而消息其实已发出
            // （假阴性，用户会重试并发出重复消息）。结果唯一来源是 JS 桥回调。
            webView.evaluateJavaScript(PostBridge.script(message: message, serial: serial)) { [weak self] _, error in
                if let error {
                    self?.logger.debug("evaluateJavaScript 回调错误（async IIFE 属预期）：\(error.localizedDescription, privacy: .public)")
                }
            }

            // 兜底超时：JS 桥若始终不回（页面不在 bgm.tv 域、脚本被拦等），避免永久挂起
            Task { [weak self] in
                try? await Task.sleep(for: AppConfig.postBridgeTimeout)
                guard let self, self.postSerial == serial, let pending = self.postContinuation else { return }
                self.postContinuation = nil
                // 作废这一号，迟到的上一帖回调不得结束下一帖。
                self.postSerial += 1
                self.logger.error("JS 桥超时未回调")
                pending.resume(returning: PostResult(
                    ok: false, httpStatus: -1, bodyHead: "JS 桥超时", timedOut: true, outcome: .unknown
                ))
            }
        }
    }

    /// 确保 WebView **已落定**在 bgm.tv 域下，否则同源 fetch 会失败。
    ///
    /// ⚠️ 不能只看 `currentURL` 早退 —— 它**只在 `didFinish` 赋值**，导航在途期间仍是
    /// 上一页的值。若据此放行，会在 `/dollars` 尚未加载完时就发帖，`fetch` 被进行中的
    /// 导航打断、抛异常 → `PostBridge` 回 `status:-1`（实测：授权成功紧接着发帖失败）。
    /// 因此：在途就先等落定；落定后仍不在 bgm.tv 才主动导航。上限几轮，防异常重定向死循环。
    @discardableResult
    func ensureOnBangumiOrigin() async -> Bool {
        for _ in 0..<5 {
            if isLoading {
                _ = await waitForNavigation()
                continue
            }
            if isOnBangumiOrigin { return true }
            load("/dollars")
            _ = await waitForNavigation()
        }
        return isOnBangumiOrigin && !isLoading
    }

    private var isOnBangumiOrigin: Bool {
        guard let host = currentURL?.host()?.lowercased() else { return false }
        return host == "bgm.tv" || host.hasSuffix(".bgm.tv")
    }

    /// 等下一次导航结束（成功、失败或超时都会唤醒）。
    @discardableResult
    func waitForNavigation(timeout: Duration = AppConfig.navigationTimeout) async -> URL? {
        await withCheckedContinuation { continuation in
            let waiter = NavigationWaiter(continuation)
            navigationWaiters.append(waiter)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: timeout)
                guard let self else {
                    waiter.resume(nil)
                    return
                }
                if waiter.resume(nil) {
                    self.navigationWaiters.removeAll { $0 === waiter }
                    self.logger.error("导航等待超时")
                }
            }
        }
    }

    private func finishNavigation(_ url: URL?) {
        let waiters = navigationWaiters
        navigationWaiters.removeAll()
        waiters.forEach { $0.resume(url) }
    }

    // MARK: - 导航

    func load(_ path: String) {
        // 不能用 appendingPathComponent —— 传 "/login" 会拼成 "//login"，且会转义查询串
        guard let url = path.hasPrefix("http")
            ? URL(string: path)
            : URL(string: path, relativeTo: AppConfig.bgmHost)?.absoluteURL
        else {
            logger.error("非法 URL：\(path, privacy: .public)")
            return
        }
        webView.load(URLRequest(url: url))
    }

    // MARK: - 退出登录

    /// 清空 WebView 登录态。
    ///
    /// ⚠️ 只清本地 uid 缓存**不够** —— WebView 里 bgm 的 `chii_auth` 会话 cookie 还在，
    /// `/login` 会被 bgm 自动重定向回已登录页，用户「重新登录」点个完成就又是原账号
    /// （用户实测）。这里把 bgm 站点 cookie（含会话）连同 auth.ry.mk 的一并删掉，再把页面
    /// 重置到干净的 `/login`，确保下次登录是真正的重新登录、可换账号。
    func clearBangumiSession() async {
        let store = WKWebsiteDataStore.default().httpCookieStore
        let cookies = await withCheckedContinuation { (cont: CheckedContinuation<[HTTPCookie], Never>) in
            store.getAllCookies { cont.resume(returning: $0) }
        }
        var removed = 0
        for cookie in cookies where Self.isBangumiCookie(cookie) {
            await store.deleteCookie(cookie)
            removed += 1
        }
        currentURL = nil
        load("/login")
        logger.info("已清空 WebView 登录态（删除 \(removed) 个 bgm cookie）")
    }

    /// bgm 三镜像域的 cookie（含 `chii_auth` 会话）。
    /// ⚠️ **只清 bgm，不碰 `ry.mk`** —— 那里有媒体走 Cloudflare 挑战拿到的 `cf_clearance`，
    /// 清掉会害得图片/视频要重新解挑战。rymk-auth 的 JWT 在 Keychain，由 `RymkAuth.signOut` 单独清。
    private static func isBangumiCookie(_ cookie: HTTPCookie) -> Bool {
        let d = cookie.domain
        return d.contains("bgm.tv") || d.contains("bangumi.tv") || d.contains("chii.in")
    }

    // MARK: - 凭证

    /// 读 bgm.tv 域下的 cookie。
    func bangumiCookies() async -> [HTTPCookie] {
        let all = await withCheckedContinuation { (cont: CheckedContinuation<[HTTPCookie], Never>) in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cont.resume(returning: $0) }
        }
        return all.filter { $0.domain.contains("bgm.tv") || $0.domain.contains("bangumi.tv") }
    }

    /// 冷启动专用：带重试地读 cookie。
    ///
    /// ⚠️ **实测坑**：`WKWebsiteDataStore` 从磁盘加载 cookie 是异步的，
    /// App 启动瞬间调 `getAllCookies` 会返回**空集**，稍后再读则完整（实测第 2 次就绪）。
    /// 不重试会把已登录用户误判为未登录并踢去重登，且只在冷启动偶发，极难排查。
    func bangumiCookiesAtLaunch() async -> [HTTPCookie] {
        for attempt in 1...AppConfig.cookieLoadRetries {
            let cookies = await bangumiCookies()
            if !cookies.isEmpty {
                if attempt > 1 {
                    logger.info("cookie store 第 \(attempt) 次尝试才就绪（异步加载）")
                }
                return cookies
            }
            try? await Task.sleep(for: AppConfig.cookieLoadRetryDelay)
        }
        return []
    }

    /// 从当前页面提取 `CHOBITS_UID`。
    ///
    /// ⚠️ 该全局变量**只在首页 `bgm.tv/` 有**；`/dollars` 是极简壳页面（整页仅 1 个
    /// `<script>`），取不到。
    func extractChobitsUID() async -> String? {
        let js = """
        (function () {
          try { if (typeof CHOBITS_UID !== 'undefined' && CHOBITS_UID && String(CHOBITS_UID) !== '0') {
            return String(CHOBITS_UID);
          } } catch (e) {}
          try { if (window.CHOBITS_UID) { return String(window.CHOBITS_UID); } } catch (e) {}
          return '';
        })();
        """
        let raw = await evaluateString(js)
        guard let uid = raw, !uid.isEmpty, uid != "0", !uid.hasPrefix("JS error:") else {
            return nil
        }
        return uid
    }

    /// 只返回字符串结果。`evaluateJavaScript` 回调给的是 `Any?`（非 Sendable），
    /// 必须在回调里就地收敛成 Sendable 类型，否则 Swift 6 会拦下。
    private func evaluateString(_ js: String) async -> String? {
        await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
            webView.evaluateJavaScript(js) { value, error in
                if let error {
                    cont.resume(returning: "JS error: \(error.localizedDescription)")
                    return
                }
                switch value {
                case let text as String: cont.resume(returning: text)
                case let number as NSNumber: cont.resume(returning: number.stringValue)
                default: cont.resume(returning: nil)
                }
            }
        }
    }
}

// MARK: - WKNavigationDelegate

extension BangumiWebEngine: WKNavigationDelegate {

    /// 导航 host 白名单：只有 Bangumi 镜像与 rymk-auth 能带着登录 cookie 与 JS 桥加载，
    /// 其余外域一律交给系统浏览器（对齐安卓 `ALLOWED_NAV_HOSTS`）。
    /// 否则任意页面都能拿到 `iosPost`/`rymkAuth` 桥与登录态，是真实的安全缺口。
    private static let allowedNavHosts: Set<String> = ["bgm.tv", "bangumi.tv", "chii.in", "auth.ry.mk"]

    private static func isAllowedNavigation(_ url: URL) -> Bool {
        // 无 host（about:/data:/blob:）放行 —— 那是 WebKit 内部机制，不涉及外域登录态。
        guard let host = url.host()?.lowercased() else { return true }
        return allowedNavHosts.contains(host) || allowedNavHosts.contains { host.hasSuffix(".\($0)") }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        // 只拦**主框架 / 新窗口**导航；子框架（iframe，如登录/OAuth 页里的验证码、分析）放行 ——
        // 否则整页嵌入的第三方 iframe 会被踢去 Safari，可能弄坏登录流。
        // `targetFrame == nil` 视为新窗口（target=_blank / window.open），一并拦。
        let isTopLevel = navigationAction.targetFrame?.isMainFrame ?? true
        guard let url = navigationAction.request.url,
              isTopLevel,
              !Self.isAllowedNavigation(url)
        else {
            decisionHandler(.allow)
            return
        }
        // 外域 http(s) 交给系统浏览器；其他 scheme（intent:/tel: 等）直接丢弃（对齐安卓）。
        if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            UIApplication.shared.open(url)
        }
        logger.notice("拦截外域导航：\(url.absoluteString, privacy: .public)")
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        currentURL = webView.url
        logger.debug("导航完成：\(webView.url?.absoluteString ?? "?", privacy: .public)")
        finishNavigation(webView.url)
        harvestIgnoreListIfPossible(webView.url)
    }

    /// 主动收割一次站内绝交名单。
    /// 已在 bgm 页就地取；否则先导航到首页（`didFinish` 会自动收割）。
    /// **冷启动已登录（uid 有缓存）时不会加载任何 bgm 页 → 收割永不触发**，故需要这个主动入口。
    func refreshIgnoreList() {
        if let host = currentURL?.host(), host.contains("bgm.tv") {
            harvestIgnoreListIfPossible(currentURL)
        } else if !isLoading {
            load(AppConfig.uidExtractionPath)   // 首页是完整登录页，含 data_ignore_users
        }
    }

    /// 任意登录态 bgm 页面（排除 oauth 中转）加载完就收割一次绝交名单。
    /// 对照 android `onPageFinished` 里的 IGNORE_JS。
    private func harvestIgnoreListIfPossible(_ url: URL?) {
        guard onIgnoreListHarvested != nil,
              let host = url?.host(), host.contains("bgm.tv"),
              url?.path().contains("/oauth/") != true else { return }
        let js = """
        (function () {
          try {
            if (typeof data_ignore_users === 'undefined' || !data_ignore_users) return null;
            return JSON.stringify(Array.prototype.map.call(data_ignore_users, String));
          } catch (e) { return null; }
        })();
        """
        webView.evaluateJavaScript(js) { [weak self] value, _ in
            guard let self else { return }
            guard let json = value as? String,
                  let data = json.data(using: .utf8),
                  let list = try? JSONDecoder().decode([String].self, from: data) else {
                self.logger.info("收割绝交名单：页面无 data_ignore_users（\(url?.path() ?? "?", privacy: .public)）")
                return
            }
            self.logger.info("收割绝交名单：\(list.count) 条")
            self.onIgnoreListHarvested?(list)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        isLoading = false
        logger.error("导航失败：\(error.localizedDescription, privacy: .public)")
        // ⚠️ 失败也要唤醒等待者，否则 `ensureOnBangumiOrigin` 的 waiter 会永久挂起。
        finishNavigation(webView.url)
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: any Error
    ) {
        isLoading = false
        logger.error("导航失败(provisional)：\(error.localizedDescription, privacy: .public)")
        finishNavigation(webView.url)
    }
}

// MARK: - WKScriptMessageHandler（发帖 JS 桥）

extension BangumiWebEngine: WKScriptMessageHandler {

    // WKScriptMessageHandler 本身是 MainActor 隔离的（`message.body` 是 MainActor 属性），
    // 不能标 nonisolated。
    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        if message.name == AuthBridge.handlerName {
            guard let raw = message.body as? String else { return }

            // shim 的自我诊断：它装没装上、有没有被调用，只能靠它自己报
            if raw.hasPrefix(AuthBridge.diagPrefix) {
                let text = String(raw.dropFirst(AuthBridge.diagPrefix.count))
                logger.notice("② [shim] \(text, privacy: .public)")
                return
            }

            guard let parsed = AuthBridge.parse(raw) else {
                // 收到了消息但不是本流程的 —— 页面上什么都可能往 opener 上发。
                // 印出来便于区分「没收到」和「收到了但形状不对」。
                logger.notice("② 收到非 rymk_auth 消息，已忽略（前 80 字）：\(String(raw.prefix(80)), privacy: .public)")
                return
            }
            onAuthMessage?(parsed)
            return
        }

        guard let dict = message.body as? [String: Any],
              dict["kind"] as? String == "postResult" else { return }

        let serial = (dict["serial"] as? NSNumber)?.intValue ?? -1
        let status = (dict["status"] as? NSNumber)?.intValue ?? -1
        let body = dict["body"] as? String ?? ""
        let outcome = PostBridge.outcome(status: status, body: body)
        let ok = outcome == .sent

        // ⚠️ body 必须打出来。status=-1 是 JS 的 catch 分支（fetch 抛异常），
        // 真正原因只在 body 的 "JS error: ..." 里 —— 只看 status 等于什么都不知道。
        logger.notice("发帖结果 HTTP \(status, privacy: .public) ok=\(ok, privacy: .public) body=\(String(body.prefix(200)), privacy: .public)")

        guard serial == postSerial, let pending = postContinuation else { return }
        postContinuation = nil
        pending.resume(returning: PostResult(
            ok: ok, httpStatus: status, bodyHead: body, timedOut: false, outcome: outcome
        ))
    }
}

@MainActor
private final class NavigationWaiter {
    private var continuation: CheckedContinuation<URL?, Never>?

    init(_ continuation: CheckedContinuation<URL?, Never>) {
        self.continuation = continuation
    }

    /// Returns true if this call actually resumed the waiter.
    @discardableResult
    func resume(_ url: URL?) -> Bool {
        guard let continuation else { return false }
        self.continuation = nil
        continuation.resume(returning: url)
        return true
    }
}
