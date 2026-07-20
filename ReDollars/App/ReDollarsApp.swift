import SwiftUI

@main
struct ReDollarsApp: App {

    /// ⚠️ WS、仓库与会话都挂在 App 级，**不随任何视图生命周期销毁**（`SPIKE.md` §3 坑 6）。
    @State private var store = ChatStore()
    @State private var session = BangumiSession()

    var body: some Scene {
        WindowGroup {
            ChatScreen(store: store, session: session)
                .task {
                    store.attach(engine: session.engine)
                    await session.restore()
                    // uid 决定气泡左右对齐，也决定 WS 的 identify 能否匹配 pending_message
                    await store.applySignedInUID(session.state.uid)
                    await store.start()
                }
                .onChange(of: session.state) { _, newValue in
                    Task { await store.applySignedInUID(newValue.uid) }
                }
        }
    }
}
