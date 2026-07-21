import SwiftUI
import WebKit

/// 用 WKWebView 播放媒体 URL（全屏）。
///
/// ⚠️ 存在的唯一理由是 **Cloudflare 托管质询**：上传后的视频落在 `lsky.ry.mk/f/…`，
/// 该主机对裸 HTTP 客户端（AVPlayer / URLSession，无 `cf_clearance` cookie）一律 403 质询，
/// 只有**浏览器引擎**能跑 JS 解质询、拿到 clearance 再取到视频。我们的 bgm.tv WebView 也没有
/// lsky 的 clearance，所以只能让一个 WKWebView 顶层导航到视频 URL——WebKit 会渲染 media
/// document 内联播放（与 Safari 一致），Cloudflare 质询在顶层帧内自动过。
///
/// 属于 CLAUDE.md 已批准的 WKWebView 例外范畴（浏览器引擎），非新增其他 UIKit 依赖。
struct WebMediaPlayer: UIViewRepresentable {

    let url: URL

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.backgroundColor = .black
        webView.isOpaque = false
        webView.scrollView.backgroundColor = .black
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}
}

/// 全屏视频播放容器：WebView + 关闭按钮。
struct WebVideoSheet: View {

    let url: URL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            WebMediaPlayer(url: url).ignoresSafeArea()
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(.black.opacity(0.5), in: .circle)
            }
            .buttonStyle(.plain)
            .padding(.leading, 12)
            .padding(.top, 8)
        }
        .statusBarHidden()
    }
}
