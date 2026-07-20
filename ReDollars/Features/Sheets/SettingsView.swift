import SwiftUI

/// 设置页。Phase 1 只放账号信息，后续功能逐步填进来。
struct SettingsView: View {

    let session: BangumiSession

    var body: some View {
        List {
            Section("账号") {
                switch session.state {
                case .signedIn(let uid):
                    LabeledContent("Bangumi", value: "已登录")
                    LabeledContent("UID", value: String(uid))
                    Button("重新提取身份") {
                        Task { await session.refreshAfterLogin() }
                    }
                case .signedOut, .unknown:
                    LabeledContent("Bangumi", value: "未登录")
                }
            }
        }
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
    }
}
