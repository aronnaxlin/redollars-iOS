import SwiftUI

/// Bangumi 登录。整屏 WebView，登录成功后自动关闭并回写会话。
///
/// ⚠️ 用整屏而非内嵌小窗：WebView 与列表类视图同屏时曾出现过难以定位的 UIKit 崩溃
/// （`SPIKE.md` §5，根因未查明，规避方案已内置在 `BangumiWebEngine`）。
/// 整屏呈现同时也更符合登录这件事本身的形态。
struct LoginSheet: View {

    let session: BangumiSession
    @Environment(\.dismiss) private var dismiss

    @State private var isChecking = false

    var body: some View {
        NavigationStack {
            BangumiWebView(engine: session.engine)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("登录 Bangumi")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("取消") { dismiss() }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            Task { await finish() }
                        } label: {
                            if isChecking {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("完成").bold()
                            }
                        }
                        .disabled(isChecking)
                    }
                }
        }
        .task {
            session.engine.load("/login")
        }
    }

    private func finish() async {
        isChecking = true
        defer { isChecking = false }
        await session.refreshAfterLogin()
        if session.state.isSignedIn {
            dismiss()
        }
    }
}
