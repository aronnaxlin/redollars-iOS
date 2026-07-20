import SwiftUI

@main
struct SpikeApp: App {
    @State private var log = SpikeLog()
    @State private var engine: BangumiWebEngine
    /// S2 的 pending_message 闭环与 S3 的帧观测共用同一条 WS
    @State private var socket: SpikeSocket

    init() {
        // spike 阶段专用：把未捕获的 ObjC 异常连同符号化堆栈打到控制台。
        // 崩溃报告不一定能同步到 Mac，这是最省事的取证手段。
        NSSetUncaughtExceptionHandler { exception in
            print("💥 未捕获异常: \(exception.name.rawValue)")
            print("💥 reason: \(exception.reason ?? "nil")")
            for (i, frame) in exception.callStackSymbols.enumerated() {
                print("💥 #\(i)  \(frame)")
            }
        }

        let l = SpikeLog()
        _log = State(initialValue: l)
        _engine = State(initialValue: BangumiWebEngine(log: l))
        _socket = State(initialValue: SpikeSocket(log: l))
    }

    var body: some Scene {
        WindowGroup {
            switch DiagnosticMode.current {
            case .off:            RootView(log: log, engine: engine, socket: socket)
            case .bareWebView:    MinimalReproView(engine: engine)
            case .s1Alone:        S1CredentialsView(engine: engine, log: log)
            case .s1ListOnly:     CookieListOnlyView(engine: engine)
            case .s1WebViewOnly:
                // WebView 单独跑，但套上 S1 里那套限高 + 边框修饰。
                // 崩 → 问题在受限高度本身；活 → 问题在与 List 等兄弟视图共存。
                VStack {
                    BangumiWebView(engine: engine)
                        .frame(height: 320)
                        .border(.secondary)
                    Spacer()
                }
                .task {
                    // 已验证：限高 320 的 WebView 单独存在无问题。
                    // 本轮新增唯一变量：WebView 在视图树里的同时读 httpCookieStore。
                    print("🔬 WebView+CookieFetch：已上屏，即将读 cookie")
                    let cookies = await engine.bangumiCookies()
                    print("🔬 WebView+CookieFetch：读到 \(cookies.count) 个 cookie")
                    try? await Task.sleep(for: .seconds(8))
                    print("🔬 WebView+CookieFetch：存活 8 秒 —— 读 cookie 无问题，元凶是与 List 共存")
                }
            // showWebView 开关已随 S1 改为整屏切换而移除；此模式暂等同于 s1Alone
            case .s1NoWebView:    S1CredentialsView(engine: engine, log: log)
            }
        }
    }
}

/// 崩溃二分定位用。`.off` = 正常四标签页；其余为逐步拆解的隔离场景。
enum DiagnosticMode: Int {
    case off = 0
    /// 只有 WebView，自动加载登录页，delegate 不写日志
    case bareWebView = 1
    /// 单独跑 S1（无 TabView / NavigationStack），完整内容
    case s1Alone = 3
    /// 单独跑 S1，**只有 cookie List**，无 WebView
    case s1ListOnly = 4
    /// 单独跑 S1，**只有 WebView**，无 List
    case s1WebViewOnly = 5
    /// S1 完整布局，但**摘掉 WebView** —— 验证 WebView 是否为组合崩溃的必要条件
    case s1NoWebView = 6

    static let current: DiagnosticMode = .off
}

/// S1 的完整布局，但 WebView 位置换成等高占位方块。
/// 若此变体存活，则证明 WebView 是组合崩溃的必要条件。
struct S1NoWebViewVariant: View {
    let engine: BangumiWebEngine
    @State private var rows: [S1CredentialsView.CookieRow] = []

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("打开 bgm.tv") {}
                Button("登录页") {}
                Button("/dollars") {}
            }
            .buttonStyle(.bordered)
            .padding(.horizontal)

            Color.gray.opacity(0.3)      // ← WebView 的等高替身
                .frame(height: 320)
                .border(.secondary)

            HStack {
                Button("提取凭证") {}.buttonStyle(.borderedProminent)
                Text("UID: 未取到").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.vertical, 6)

            List(rows) { row in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(row.name).font(.caption.monospaced().bold())
                        if row.httpOnly { Text("httpOnly").font(.caption2) }
                        if row.isSession { Text("session").font(.caption2) }
                    }
                    Text("\(row.domain) · 过期 \(row.expires)").font(.caption2)
                }
            }
            .listStyle(.plain)
        }
        .task {
            let cookies = await engine.bangumiCookies()
            rows = cookies.map {
                .init(name: $0.name, domain: $0.domain,
                      expires: $0.expiresDate.map { d in d.formatted(date: .abbreviated, time: .shortened) } ?? "—",
                      isSession: $0.expiresDate == nil, httpOnly: $0.isHTTPOnly)
            }
            print("🔬 NoWebView：List 已填充 \(rows.count) 行")
            try? await Task.sleep(for: .seconds(6))
            print("🔬 NoWebView：存活 6 秒 —— WebView 是崩溃的必要条件")
        }
    }
}

/// 只渲染 cookie 列表 —— 验证"6 行 cookie 的 List"是不是崩溃源
struct CookieListOnlyView: View {
    let engine: BangumiWebEngine
    @State private var rows: [S1CredentialsView.CookieRow] = []

    var body: some View {
        List(rows) { row in
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(row.name).font(.caption.monospaced().bold())
                    if row.httpOnly { Text("httpOnly").font(.caption2) }
                    if row.isSession { Text("session").font(.caption2) }
                }
                Text("\(row.domain) · 过期 \(row.expires)").font(.caption2)
            }
        }
        .task {
            let cookies = await engine.bangumiCookies()
            print("🔬 ListOnly：取到 \(cookies.count) 个 cookie，即将填进 List")
            rows = cookies.map {
                .init(name: $0.name, domain: $0.domain,
                      expires: $0.expiresDate.map { d in d.formatted(date: .abbreviated, time: .shortened) } ?? "—",
                      isSession: $0.expiresDate == nil, httpOnly: $0.isHTTPOnly)
            }
            print("🔬 ListOnly：List 已填充 \(rows.count) 行")
            try? await Task.sleep(for: .seconds(6))
            print("🔬 ListOnly：存活 6 秒，List 无问题")
        }
    }
}

/// 最小复现：只挂一个 WebView，onAppear 自动跳登录页 —— 不需要人工点击即可复现崩溃
struct MinimalReproView: View {
    let engine: BangumiWebEngine

    var body: some View {
        BangumiWebView(engine: engine)
            .ignoresSafeArea()
            .task {
                // ⚠️ 保持 false —— 之前这里设 true，导致"VC 容器修好了崩溃 A"的结论无效
                //（那次同时改了两个变量：VC 容器 + delegate 不写状态）。
                // 现在 delegate 会真实写日志改状态，才是与真实使用等价的测试。
                engine.silentMode = false
                // 依次加载三个页面，每个停 6 秒。崩在哪个 URL 上，就知道是页面特性还是 WebView 本身。
                let urls = [
                    "https://example.com",       // 极简静态页：验证 WKWebView+SwiftUI 本身
                    "https://bgm.tv/",           // bgm 首页：有 JS 但无密码框
                    "https://bgm.tv/login",      // 登录页：有密码框 → AutoFill
                ]
                for u in urls {
                    print("🔬 === 即将加载 \(u) ===")
                    engine.load(u)
                    try? await Task.sleep(for: .seconds(6))
                    print("🔬 === \(u) 存活 6 秒，未崩溃 ===")
                }
                print("🔬 === 三个页面全部存活，WebView 本身无问题 ===")
            }
    }
}

struct RootView: View {
    let log: SpikeLog
    let engine: BangumiWebEngine
    let socket: SpikeSocket

    var body: some View {
        TabView {
            NavigationStack {
                S1CredentialsView(engine: engine, log: log)
                    .navigationTitle("S1 凭证")
                    .navigationBarTitleDisplayMode(.inline)
            }
            .tabItem { Label("S1", systemImage: "key") }

            NavigationStack {
                S2PostView(engine: engine, log: log, socket: socket)
                    .navigationTitle("S2 发帖")
                    .navigationBarTitleDisplayMode(.inline)
            }
            .tabItem { Label("S2", systemImage: "paperplane") }

            NavigationStack {
                S3NetworkView(engine: engine, log: log, socket: socket)
                    .navigationTitle("S3 网络")
                    .navigationBarTitleDisplayMode(.inline)
            }
            .tabItem { Label("S3", systemImage: "network") }

            NavigationStack {
                LogView(log: log)
                    .navigationTitle("日志")
                    .navigationBarTitleDisplayMode(.inline)
            }
            .tabItem { Label("日志", systemImage: "list.bullet.rectangle") }
        }
    }
}

struct LogView: View {
    let log: SpikeLog

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("清空") { log.clear() }
                ShareLink(item: log.exportText) {
                    Label("导出", systemImage: "square.and.arrow.up")
                }
                Spacer()
                Text("\(log.entries.count) 条").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal)

            // ⚠️ 曾经这里包了一层 ScrollViewReader，在 entries 变化时 scrollTo 到最后一条。
            // 但日志会在**本标签页不可见时**被后台写入（S1 的冷启动检查、WS 帧回调等），
            // 对未materialize 的 List 调 scrollTo 是崩溃嫌疑源 —— 二分验证中，暂时移除。
            Group {
                List(log.entries) { e in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            if let ok = e.ok {
                                Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .foregroundStyle(ok ? .green : .red)
                                    .font(.caption2)
                            }
                            Text(e.tag)
                                .font(.caption2.bold())
                                .padding(.horizontal, 4)
                                .background(.quaternary, in: .rect(cornerRadius: 3))
                            Text(e.at.formatted(date: .omitted, time: .standard))
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        Text(e.text)
                            .font(.caption2.monospaced())
                            .textSelection(.enabled)
                    }
                    .id(e.id)
                }
                .listStyle(.plain)
            }
        }
    }
}
