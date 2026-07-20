import Foundation
import Observation
import OSLog
import WebKit

/// 常驻的 Bangumi WebView 引擎：承载登录会话，并为 Phase 1 的发帖 JS 桥预留入口。
///
/// 用 WKWebView 而非 iOS 26 的 `WebView`/`WebPage` 是**蓝图 §2 论证过的例外**：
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

    /// 页面加载完成回调。用于登录流里探测「登录是否已完成」。
    @ObservationIgnored
    var onNavigationFinished: ((URL?) -> Void)?

    override init() {
        let config = WKWebViewConfiguration()
        // default data store 是持久化的 —— 会话跨 App 重启存活依赖它（Phase 0 已验证）
        config.websiteDataStore = .default()
        config.userContentController = WKUserContentController()
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        self.webView = WKWebView(frame: .zero, configuration: config)
        super.init()

        // ⚠️ 关掉滚动视图的「延迟触摸」簿记。
        // Phase 0 实测：不关的话，触摸 WebView 会稳定崩溃于
        //   -[__NSArrayM insertObject:atIndex:] object cannot be nil
        //   ← -[UIGestureRecognizer _delayTouchesForEvent:inPhase:]
        // 该规避在 iOS 26.3.1 模拟器与 iOS 27 真机上均验证有效。
        // **这是对症规避，根因未查明**（`SPIKE.md` §5），改动前先读那一节。
        webView.scrollView.delaysContentTouches = false
        webView.scrollView.canCancelContentTouches = true

        webView.navigationDelegate = self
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
    /// `<script>`），取不到（`SPIKE.md` §1 坑 2 —— 与蓝图原文所述相反）。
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

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        currentURL = webView.url
        logger.debug("导航完成：\(webView.url?.absoluteString ?? "?", privacy: .public)")
        onNavigationFinished?(webView.url)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        isLoading = false
        logger.error("导航失败：\(error.localizedDescription, privacy: .public)")
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: any Error
    ) {
        isLoading = false
        logger.error("导航失败(provisional)：\(error.localizedDescription, privacy: .public)")
    }
}
