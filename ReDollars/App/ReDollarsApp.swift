import SwiftData
import SwiftUI

@main
struct ReDollarsApp: App {

    /// ⚠️ WS、仓库与会话都挂在 App 级，**不随任何视图生命周期销毁**（`SPIKE.md` §3 坑 6）。
    @State private var store: ChatStore
    @State private var session = BangumiSession()
    /// 后端鉴权（与 Bangumi cookie 会话相互独立，见 `RymkAuth` 文件注释）
    @State private var rymkAuth = RymkAuth()

    private let container: ModelContainer?

    init() {
        // 缓存不可用时降级为纯网络模式，不阻断启动
        let container = try? ModelContainer(for: CachedMessage.self)
        self.container = container
        let messageStore = container.map { MessageStore(modelContainer: $0) }
        _store = State(initialValue: ChatStore(store: messageStore))
    }

    var body: some Scene {
        WindowGroup {
            ChatScreen(store: store, session: session, rymkAuth: rymkAuth)
                .task {
                    store.attach(engine: session.engine)
                    await session.restore()
                    // uid 决定气泡左右对齐，也决定 WS 的 identify 能否匹配 pending_message
                    await store.applySignedInUID(session.state.uid)
                    // 启动时把 Keychain 里恢复出来的 JWT 交给 REST 层，
                    // 否则要等下一次重新授权才生效。
                    await store.applyAuthToken(rymkAuth.token)
                    await store.start()
                }
                .onChange(of: rymkAuth.token) { _, newValue in
                    Task { await store.applyAuthToken(newValue) }
                }
                .onChange(of: session.state) { _, newValue in
                    Task { await store.applySignedInUID(newValue.uid) }
                }
        }
    }
}
