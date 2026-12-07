import OSLog
import SwiftUI

/// rymk-auth 授权界面。
///
/// 复用**同一个** WebView 引擎 —— 授权链路要经过已登录的 bgm.tv 页面，
/// 换一个 WebView 就没有那份 cookie，OAuth 会退回登录页。
struct RymkAuthSheet: View {

    let auth: RymkAuth
    let engine: BangumiWebEngine

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            BangumiWebView(engine: engine)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("授权后端")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("取消") {
                            auth.reset()
                            dismiss()
                        }
                    }
                }
        }
        .task {
            engine.onAuthMessage = { message in
                guard auth.handle(message) else { return }
                Logger(subsystem: "mk.ry.redollars", category: "rymkauth")
                    .notice("⑤ 导航回 bgm.tv（同源发帖依赖 WebView 停在该域）")
                // ⚠️ 拿到 JWT 后**必须**把 WebView 导航回 bgm.tv。
                // 授权流程把它留在了 auth.ry.mk，不导航回去的话同源发帖会失效
                //（PostBridge 的 fetch 依赖 WebView 停在 bgm.tv 域下）。
                engine.load("/dollars")
                dismiss()
            }

            guard let url = auth.requestURL else { return }
            engine.load(url.absoluteString)
        }
        .onDisappear {
            engine.onAuthMessage = nil
            // 下滑关掉也算放弃；留着在途 nonce 会让下次「授权」按钮无响应。
            if auth.pendingNonce != nil { auth.reset() }
        }
    }
}
