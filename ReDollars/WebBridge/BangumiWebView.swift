import SwiftUI
import WebKit

/// WKWebView 的 SwiftUI 宿主。
///
/// ⚠️ **用 `UIViewControllerRepresentable` 而非 `UIViewRepresentable`**：
/// WKWebView 需要完整的响应链与 view controller 容器（密码 AutoFill、输入辅助等依赖它）。
/// 宿主由 `BangumiWebEngine` 持有并复用，**WebView 全程只挂载一次、不在宿主间搬迁**。
struct BangumiWebView: UIViewControllerRepresentable {

    let engine: BangumiWebEngine

    func makeUIViewController(context: Context) -> WebHostController {
        engine.hostController
    }

    func updateUIViewController(_ uiViewController: WebHostController, context: Context) {
        // 有意留空：engine 直接驱动 webView
    }
}

final class WebHostController: UIViewController {

    private let webView: WKWebView

    init(webView: WKWebView) {
        self.webView = webView
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) 未实现 —— 本类只以代码方式创建")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        webView.translatesAutoresizingMaskIntoConstraints = true
        webView.frame = view.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(webView)
    }
}
