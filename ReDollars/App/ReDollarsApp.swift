import SwiftData
import SwiftUI

@main
struct ReDollarsApp: App {

    /// ⚠️ WS、仓库与会话都挂在 App 级，**不随任何视图生命周期销毁**。
    @State private var store: ChatStore?
    @State private var session: BangumiSession?
    /// 后端鉴权（与 Bangumi cookie 会话相互独立，见 `RymkAuth` 文件注释）
    @State private var rymkAuth: RymkAuth?

    /// 回到前台要重连 WS + 重拉最近窗口对账（后台错过的贴贴/编辑/撤回补不回来，见
    /// `ChatStore.handleForeground`）。
    @Environment(\.scenePhase) private var scenePhase
    @State private var wasInBackground = false
    @State private var authUpdate: Task<Void, Never>?

    private let container: ModelContainer?
    #if DEBUG && targetEnvironment(simulator)
    private let previewMode: ComposerPreviewMode?
    #endif

    init() {
        #if DEBUG && targetEnvironment(simulator)
        let launchPreview = ComposerPreviewLaunch.currentMode()
        self.previewMode = launchPreview
        if launchPreview != nil {
            self.container = nil
            return
        }
        #endif

        URLCache.shared = URLCache(memoryCapacity: 32 * 1024 * 1024, diskCapacity: 300 * 1024 * 1024)
        // 缓存不可用时降级为纯网络模式，不阻断启动
        let container = try? ModelContainer(for: CachedMessage.self)
        self.container = container
        let messageStore = container.map { MessageStore(modelContainer: $0) }
        _store = State(initialValue: ChatStore(store: messageStore))
        _session = State(initialValue: BangumiSession())
        _rymkAuth = State(initialValue: RymkAuth())
    }

    /// Token changes apply in order, so a slow older check never writes its token over a newer one.
    @MainActor
    private func queueBackendAuth(store: ChatStore, rymkAuth: RymkAuth) async {
        let previous = authUpdate
        let update = Task { @MainActor in
            await previous?.value
            await applyBackendAuth(store: store, rymkAuth: rymkAuth)
        }
        authUpdate = update
        await update.value
    }

    @MainActor
    private func applyBackendAuth(store: ChatStore, rymkAuth: RymkAuth) async {
        let bearer = rymkAuth.backendBearer
        let accepted = await store.applyAuthToken(bearer)
        if accepted == false, bearer != nil, bearer == rymkAuth.backendToken {
            rymkAuth.invalidateBackendToken()
        }
    }

    var body: some Scene {
        WindowGroup {
            #if DEBUG && targetEnvironment(simulator)
            if let previewMode {
                ComposerPreviewScreen(mode: previewMode)
            } else if let store, let session, let rymkAuth {
                mainScene(store: store, session: session, rymkAuth: rymkAuth)
            }
            #else
            if let store, let session, let rymkAuth {
                mainScene(store: store, session: session, rymkAuth: rymkAuth)
            }
            #endif
        }
    }

    private func mainScene(
        store: ChatStore,
        session: BangumiSession,
        rymkAuth: RymkAuth
    ) -> some View {
        ChatScreen(store: store, session: session, rymkAuth: rymkAuth)
            .task {
                store.attach(engine: session.engine)
                // 缓存先上屏，不等登录态与鉴权的网络请求。
                async let chat: Void = store.start()
                await session.restore()
                // uid 决定气泡左右对齐，也决定 WS 的 identify 能否匹配 pending_message
                await store.applySignedInUID(session.state.uid)
                // 启动时把 Keychain 里恢复出来的 JWT 交给 REST 层，
                // 否则要等下一次重新授权才生效。
                await rymkAuth.upgradeToBackendTokenIfNeeded()
                await queueBackendAuth(store: store, rymkAuth: rymkAuth)
                await chat
            }
            .onChange(of: rymkAuth.token) { _, _ in
                Task { await rymkAuth.upgradeToBackendTokenIfNeeded() }
            }
            .onChange(of: rymkAuth.backendBearer) { _, _ in
                Task { await queueBackendAuth(store: store, rymkAuth: rymkAuth) }
            }
            .onChange(of: session.state) { _, newValue in
                Task { await store.applySignedInUID(newValue.uid) }
            }
            .onChange(of: scenePhase) { _, phase in
                // iOS returns via .background → .inactive → .active; launch never sets the flag.
                if phase == .background { wasInBackground = true }
                guard phase == .active, wasInBackground else { return }
                wasInBackground = false
                Task { await store.handleForeground() }
            }
    }
}
