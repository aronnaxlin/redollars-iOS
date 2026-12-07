import SwiftData
import SwiftUI

@main
struct ReDollarsApp: App {

    /// ⚠️ WS、仓库与会话都挂在 App 级，**不随任何视图生命周期销毁**。
    @State private var store: ChatStore
    @State private var session = BangumiSession()
    /// 后端鉴权（与 Bangumi cookie 会话相互独立，见 `RymkAuth` 文件注释）
    @State private var rymkAuth = RymkAuth()

    /// 回到前台要重连 WS + 重拉最近窗口对账（后台错过的贴贴/编辑/撤回补不回来，见
    /// `ChatStore.handleForeground`）。
    @Environment(\.scenePhase) private var scenePhase

    private let container: ModelContainer?

    init() {
        URLCache.shared = URLCache(memoryCapacity: 32 * 1024 * 1024, diskCapacity: 300 * 1024 * 1024)
        // 缓存不可用时降级为纯网络模式，不阻断启动
        let container = try? ModelContainer(for: CachedMessage.self)
        self.container = container
        let messageStore = container.map { MessageStore(modelContainer: $0) }
        _store = State(initialValue: ChatStore(store: messageStore))
    }

    @MainActor
    private func applyBackendAuth() async {
        let bearer = rymkAuth.backendBearer
        let accepted = await store.applyAuthToken(bearer)
        if accepted == false, bearer != nil, bearer == rymkAuth.backendToken {
            rymkAuth.invalidateBackendToken()
        }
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
                    await rymkAuth.upgradeToBackendTokenIfNeeded()
                    await applyBackendAuth()
                    await store.start()
                }
                .onChange(of: rymkAuth.token) { _, _ in
                    Task { await rymkAuth.upgradeToBackendTokenIfNeeded() }
                }
                .onChange(of: rymkAuth.backendBearer) { _, _ in
                    Task { await applyBackendAuth() }
                }
                .onChange(of: session.state) { _, newValue in
                    Task { await store.applySignedInUID(newValue.uid) }
                }
                .onChange(of: scenePhase) { previous, phase in
                    // 后台→前台才对账；启动首次进入（previous 非 .background）不重复劳动，
                    // 交给 `.task` 里的 start() 正常首屏流程。
                    guard phase == .active, previous == .background else { return }
                    Task { await store.handleForeground() }
                }
        }
    }
}
