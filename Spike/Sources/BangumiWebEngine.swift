import Foundation
import Observation
import WebKit

/// 常驻的 Bangumi WebView 引擎 —— S1（凭证提取）和 S2（同源发帖）共用同一个实例，
/// 因为 S2 依赖 S1 建立的登录会话。
///
/// 用 WKWebView 而非 iOS 26 的 WebView/WebPage 是**蓝图 §2 论证过的例外**：
/// 需要 httpCookieStore 访问 + JS 桥 + window.opener shim，且要向下兼容 iOS 17。
@MainActor
@Observable
final class BangumiWebEngine: NSObject {
    static let bgmHost = URL(string: "https://bgm.tv")!
    static let dollarsPost = "https://bgm.tv/dollars?ajax=1"

    private(set) var currentURL: URL?
    private(set) var isLoading = false
    private(set) var chobitsUID: String?

    /// 诊断用：静默模式下 navigation delegate 不碰任何 @Observable 状态、不写日志，
    /// 用来判定"在 didFinish 里改 SwiftUI 观察状态"是不是崩溃元凶。
    var silentMode = false

    let log: SpikeLog
    let webView: WKWebView

    /// WebView 的唯一长命宿主。由 engine 持有而非 SwiftUI 每次新建 ——
    /// 保证 WKWebView 全程只被 addSubview 一次，永不在宿主间搬迁。
    /// `@ObservationIgnored`：宿主不是 UI 状态，且 @Observable 会把存储属性改写成计算属性，
    /// 导致 lazy 不可用。
    @ObservationIgnored
    private(set) lazy var hostController: WebHostController = WebHostController(webView: webView)

    /// S2 的发帖结果通过 JS 桥异步回来，用 continuation 接住
    private var postContinuation: CheckedContinuation<PostResult, Never>?

    struct PostResult {
        let ok: Bool
        let httpStatus: Int
        let bodyHead: String
    }

    init(log: SpikeLog) {
        self.log = log

        let controller = WKUserContentController()
        let config = WKWebViewConfiguration()
        // 关键：default data store 是持久化的，S1 要验的就是它跨 App 重启还在不在
        config.websiteDataStore = .default()
        config.userContentController = controller
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        self.webView = WKWebView(frame: .zero, configuration: config)
        super.init()

        // ⚠️ 关掉滚动视图的"延迟触摸"。崩溃堆栈直指这条路径：
        //   -[__NSArrayM insertObject:atIndex:] object cannot be nil
        //   ← -[UIGestureRecognizer _delayTouchesForEvent:inPhase:]
        //   ← -[UIGestureRecognizer _delayTouchesForEventIfNeeded:]
        //   ← -[UIWindow sendEvent:]
        // delaysContentTouches 关闭后不再走延迟簿记，代价是按钮高亮略微提前，
        // 对 WebView 内容而言无感知。
        webView.scrollView.delaysContentTouches = false
        webView.scrollView.canCancelContentTouches = true

        // window.opener shim —— rymk-auth 的 callback 页会 postMessage 给 opener，
        // WKWebView 里 window.open 出来的页面没有真 opener，这里补一个。
        // documentStart 注入，抢在页面脚本之前。
        let shim = """
        (function () {
          if (!window.opener) {
            window.opener = {
              postMessage: function (msg, origin) {
                window.webkit.messageHandlers.iosPost.postMessage({
                  kind: 'openerMessage',
                  payload: typeof msg === 'string' ? msg : JSON.stringify(msg),
                  origin: String(origin)
                });
              }
            };
          }
        })();
        """
        controller.addUserScript(
            WKUserScript(source: shim, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        )

        controller.add(self, name: "iosPost")
        webView.navigationDelegate = self
    }

    // MARK: - 导航

    func load(_ path: String) {
        // 注意：不能用 appendingPathComponent —— 传 "/login" 会拼成 "https://bgm.tv//login"，
        // 且它会对查询串做转义。用 relativeTo 构造才对。
        guard let url = path.hasPrefix("http")
            ? URL(string: path)
            : URL(string: path, relativeTo: Self.bgmHost)?.absoluteURL
        else {
            log.log("nav", "非法 URL: \(path)", ok: false)
            return
        }
        log.log("nav", "load \(url.absoluteString)")
        webView.load(URLRequest(url: url))
    }

    // MARK: - S1：凭证提取

    /// 读 default data store 里 bgm.tv 域下的 cookie。
    ///
    /// ⚠️ 走 `WKWebsiteDataStore.default()` 而**不是** `webView.configuration.websiteDataStore`：
    /// 实测在 iOS 26.3.1 真机上，当 WKWebView 挂在视图树里时，经 `webView.configuration`
    /// 取 httpCookieStore 并 getAllCookies 会稳定崩溃于
    /// `-[__NSArrayM insertObject:atIndex:] object cannot be nil`（崩在 UIKit 更新回合，无应用帧）。
    /// 两条路径指向同一份存储，但对象访问路径不同。
    func bangumiCookies() async -> [HTTPCookie] {
        let all = await rawCookies()
        return all.filter { $0.domain.contains("bgm.tv") || $0.domain.contains("bangumi.tv") }
    }

    /// 冷启动专用：带重试地读 cookie。
    ///
    /// ⚠️ **实测坑**：`WKWebsiteDataStore` 从磁盘加载 cookie 是异步的，
    /// App 启动瞬间调 `getAllCookies` 会返回**空集**，稍后再读则完整。
    /// 若不重试会误判"未登录"，把已登录用户踢去重新登录 —— 且只在冷启动偶发，极难排查。
    func bangumiCookiesAtLaunch(maxAttempts: Int = 8) async -> [HTTPCookie] {
        for attempt in 1...maxAttempts {
            let cookies = await bangumiCookies()
            if !cookies.isEmpty {
                if attempt > 1 {
                    log.log("S1", "cookie store 第 \(attempt) 次尝试才就绪（异步加载）")
                }
                return cookies
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
        return []
    }

    private func rawCookies() async -> [HTTPCookie] {
        await withCheckedContinuation { (cont: CheckedContinuation<[HTTPCookie], Never>) in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cont.resume(returning: $0) }
        }
    }

    /// 提取 CHOBITS_UID —— **多路探测**。
    ///
    /// ⚠️ 实测：`CHOBITS_UID` 全局变量在**首页 `bgm.tv/` 有，在 `/dollars` 页取不到**。
    /// 蓝图 §4.4 把 `/dollars` 写成提取 uid 的兜底路径，实测正好相反。
    /// 因此这里同时探测多个来源，并返回命中的是哪一路，便于定型 Phase 1 的策略。
    func extractChobitsUID() async -> String? {
        let js = """
        (function () {
          function ok(v) { return v && String(v) !== '0' ? String(v) : null; }

          // ① 全局变量（首页可用）
          try { if (typeof CHOBITS_UID !== 'undefined') { var a = ok(CHOBITS_UID); if (a) return 'global:' + a; } } catch (e) {}
          try { var b = ok(window.CHOBITS_UID); if (b) return 'window:' + b; } catch (e) {}

          // ② 从任意 <script> 正文里正则捞
          try {
            var scripts = document.getElementsByTagName('script');
            for (var i = 0; i < scripts.length; i++) {
              var m = (scripts[i].textContent || '').match(/CHOBITS_UID\\s*=\\s*['"]?(\\d+)/);
              if (m && ok(m[1])) return 'script:' + m[1];
            }
          } catch (e) {}

          // ③ 从 DOM 里的用户链接捞（/user/<username> 拿不到数字 uid，但 avatar 图片路径常含 uid）
          try {
            var img = document.querySelector('.idBadgerNeue .avatar img, #headerNeue2 .avatar img, .avatarNeue');
            if (img) {
              var src = img.getAttribute('src') || img.style.backgroundImage || '';
              var m2 = src.match(/\\/(\\d+)\\.jpg/);
              if (m2 && ok(m2[1])) return 'avatar:' + m2[1];
            }
          } catch (e) {}

          // ④ 什么都没有 —— 回报页面特征便于诊断
          var probe = 'none|url=' + location.pathname
                    + '|hasGlobal=' + (typeof CHOBITS_UID !== 'undefined')
                    + '|scripts=' + document.getElementsByTagName('script').length;
          return probe;
        })();
        """
        let raw = await evaluateString(js)
        guard let result = raw, !result.hasPrefix("JS error:") else { return nil }

        guard !result.hasPrefix("none") else {
            log.log("S1", "UID 多路探测全部落空 → \(result)", ok: false)
            return nil
        }

        let parts = result.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        log.log("S1", "CHOBITS_UID 命中来源：\(parts[0])", ok: true)
        chobitsUID = parts[1]
        return parts[1]
    }

    // MARK: - S2：同源发帖（★最高风险 R1）

    /// 在 WebView 内以同源 fetch 发帖。必须走 JS 桥 —— 原生 HTTP 栈复制 cookie 会被 Bangumi 静默忽略。
    func postToDollars(_ message: String) async -> PostResult {
        let js = """
        (async function () {
          try {
            const res = await fetch('\(Self.dollarsPost)', {
              method: 'POST',
              credentials: 'include',
              headers: {
                'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8',
                'X-Requested-With': 'XMLHttpRequest'
              },
              body: 'message=' + encodeURIComponent(\(jsStringLiteral(message)))
            });
            const text = await res.text();
            window.webkit.messageHandlers.iosPost.postMessage({
              kind: 'postResult',
              status: res.status,
              body: text.slice(0, 400)
            });
          } catch (e) {
            window.webkit.messageHandlers.iosPost.postMessage({
              kind: 'postResult', status: -1, body: 'JS error: ' + String(e)
            });
          }
        })();
        """

        return await withCheckedContinuation { cont in
            postContinuation = cont

            // ⚠️ 这里执行的是 async IIFE，返回值是 Promise。WebKit 无法把 Promise
            // 序列化回原生，会**立即**回调一个"unsupported type"错误 —— 那**不是发帖失败**。
            // 早期版本在这个错误分支里 resume(ok:false)，导致界面报失败而实际发帖成功
            // （日志 {"status":"ok"}，聊天室也确实收到了消息）。
            // 真正的结果只由 JS 桥的 postResult 消息给出，这里只记录、不结束等待。
            webView.evaluateJavaScript(js) { [weak self] _, error in
                if let error {
                    self?.log.log("S2", "evaluateJavaScript 回调错误（async IIFE 返回 Promise 时属预期，忽略）：\(error.localizedDescription)")
                }
            }

            // 兜底超时：JS 桥若始终不回（页面不在 bgm.tv 域、脚本被拦等），避免永久挂起
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(20))
                guard let self, let c = self.postContinuation else { return }
                self.postContinuation = nil
                self.log.log("S2", "JS 桥 20 秒无响应，判定超时", ok: false)
                c.resume(returning: PostResult(ok: false, httpStatus: -1, bodyHead: "JS 桥超时未回调"))
            }
        }
    }

    // MARK: - 工具

    /// 只返回字符串结果。`evaluateJavaScript` 回调给的是 `Any?`（非 Sendable），
    /// 直接跨隔离域传会被 Swift 6 拦下 —— 必须在回调里就地收敛成 Sendable 类型。
    private func evaluateString(_ js: String) async -> String? {
        await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
            webView.evaluateJavaScript(js) { value, error in
                if let error {
                    cont.resume(returning: "JS error: \(error.localizedDescription)")
                    return
                }
                switch value {
                case let s as String: cont.resume(returning: s)
                case let n as NSNumber: cont.resume(returning: n.stringValue)
                case .none, is NSNull: cont.resume(returning: nil)
                default: cont.resume(returning: String(describing: value!))
                }
            }
        }
    }

    /// 把 Swift 字符串安全地嵌进 JS 源码
    private func jsStringLiteral(_ s: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [s])
        guard let data,
              let arr = String(data: data, encoding: .utf8) else { return "\"\"" }
        // arr 形如 ["..."]，去掉方括号得到带引号的字面量
        return String(arr.dropFirst().dropLast())
    }
}

// MARK: - WKNavigationDelegate

extension BangumiWebEngine: WKNavigationDelegate {
    // ⚠️ 所有 navigation delegate 回调里的状态改动都必须**推迟一个 runloop 回合**。
    // WebKit 是在 UIKit 更新回合内部调这些回调的，就地改 @Observable 状态会触发
    // SwiftUI 重入更新，稳定崩溃于 `-[__NSArrayM insertObject:atIndex:] object cannot be nil`。
    // `Task { @MainActor in }` 让改动落在下一个回合，避开重入。
    private func deferOnMain(_ work: @escaping @MainActor () -> Void) {
        Task { @MainActor in work() }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard !silentMode else { return }
        let url = webView.url
        deferOnMain { [weak self] in
            self?.isLoading = true
            self?.currentURL = url
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let urlString = webView.url?.absoluteString ?? "?"
        guard !silentMode else {
            print("🔬 didFinish（静默）\(urlString)")
            return
        }
        let url = webView.url
        deferOnMain { [weak self] in
            guard let self else { return }
            self.isLoading = false
            self.currentURL = url
            self.log.log("nav", "finish \(urlString)")
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        let desc = error.localizedDescription
        deferOnMain { [weak self] in
            self?.isLoading = false
            self?.log.log("nav", "fail \(desc)", ok: false)
        }
    }

    func webView(_ webView: WKWebView,
                 didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: any Error) {
        let desc = error.localizedDescription
        deferOnMain { [weak self] in
            self?.isLoading = false
            self?.log.log("nav", "fail(provisional) \(desc)", ok: false)
        }
    }
}

// MARK: - WKScriptMessageHandler（JS 桥）

extension BangumiWebEngine: WKScriptMessageHandler {
    // WKScriptMessageHandler 本身就是 MainActor 隔离的（`message.body` 是 MainActor 属性），
    // 所以这里不能标 nonisolated —— 直接同步处理即可。
    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard let dict = message.body as? [String: Any] else { return }
        let kind = dict["kind"] as? String ?? "?"
        let status = (dict["status"] as? NSNumber)?.intValue ?? 0
        let body = dict["body"] as? String ?? ""

        // 同样推迟一个回合 —— JS 桥回调也是在 WebKit/UIKit 的回合内被调用的
        switch kind {
        case "postResult":
            // Bangumi 成功时返回 {"status":"ok"}；失败时常见是 200 + 整页 HTML
            let ok = status == 200 && body.contains("\"status\"") && body.contains("ok")
            deferOnMain { [weak self] in
                guard let self else { return }
                self.log.log("S2", "HTTP \(status) ok=\(ok) body[0..<400]=\(body)", ok: ok)
                if let c = self.postContinuation {
                    self.postContinuation = nil
                    c.resume(returning: PostResult(ok: ok, httpStatus: status, bodyHead: body))
                }
            }
        case "openerMessage":
            let payload = dict["payload"] as? String ?? ""
            let origin = dict["origin"] as? String ?? ""
            deferOnMain { [weak self] in
                self?.log.log("bridge", "window.opener.postMessage origin=\(origin) payload=\(payload)")
            }
        default:
            deferOnMain { [weak self] in
                self?.log.log("bridge", "未知消息 kind=\(kind)")
            }
        }
    }
}
