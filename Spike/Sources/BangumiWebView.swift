import SwiftUI
import WebKit

/// WKWebView 的宿主。
///
/// ⚠️ 用 `UIViewControllerRepresentable` 而非 `UIViewRepresentable` 是**实测得出的必需**，
/// 不是风格偏好：裸 UIView 形态下加载带密码框的页面（bgm.tv/login）会稳定崩溃于
/// `-[__NSArrayM insertObject:atIndex:] object cannot be nil`，堆栈全在 UIKit 更新回合内。
/// 推断是密码 AutoFill 初始化需要完整的响应链 / input assistant，
/// 而没有 view controller 容器时拿到了 nil。
///
/// WKWebView 的生命周期归 `BangumiWebEngine` 所有，这里只做容器。
struct BangumiWebView: UIViewControllerRepresentable {
    let engine: BangumiWebEngine

    /// ⚠️ 返回 engine 持有的**同一个** controller，而不是每次新建。
    /// 新建会导致同一个 WKWebView 在宿主之间反复搬迁（removeFromSuperview + addSubview），
    /// 而 WKWebView 自带的手势识别器在搬迁后会在"延迟触摸"簿记里留下失效响应者，
    /// 下一次触摸即崩：
    ///   -[__NSArrayM insertObject:atIndex:] object cannot be nil
    ///   ← -[UIGestureRecognizer _delayTouchesForEvent:inPhase:]
    ///   ← -[UIWindow sendEvent:]
    /// 宿主唯一且长命，WebView 就永不搬家。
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
        // 只挂一次，此后永不摘下 —— 见 BangumiWebView 上的注释。
        webView.translatesAutoresizingMaskIntoConstraints = true
        webView.frame = view.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(webView)
    }
}
