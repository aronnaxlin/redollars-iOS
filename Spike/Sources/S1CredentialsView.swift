import SwiftUI

/// S1 —— WKWebView 登录 + 凭证提取
///
/// ⚠️ 布局硬约束（真机实测得出，见 `TASKS.md` 崩溃 C）：
/// **WebView 与 cookie 列表绝不能同屏共存**，否则稳定崩溃于
/// `-[__NSArrayM insertObject:atIndex:] object cannot be nil`。
/// 因此这里用条件渲染做**整屏切换**，而不是 sheet / fullScreenCover ——
/// 后者呈现时被覆盖的那一屏仍留在视图树里，等于仍然共存。
struct S1CredentialsView: View {
    let engine: BangumiWebEngine
    let log: SpikeLog

    @State private var mode: Mode = .credentials

    enum Mode {
        case credentials   // 凭证列表（无 WebView）
        case web           // 全屏 WebView（无列表）
    }

    @State private var cookieSummary: [CookieRow] = []
    @State private var didCheckColdStart = false

    struct CookieRow: Identifiable {
        let id = UUID()
        let name: String
        let domain: String
        let expires: String
        let isSession: Bool
        let httpOnly: Bool
    }

    /// ⚠️ **登录态的唯一判据是 `chii_auth`**。
    /// `chii_sec_id` 匿名访客也会被种，用它判断登录会产生假阳性
    /// （已犯过：自动加载过 bgm.tv 后就误报"已登录"）。
    static let authCookie = "chii_auth"
    /// 高亮显示用（发帖相关），**不作登录判据**
    static let notableCookies = ["chii_auth", "chii_sec_id"]

    /// 真实登录判据：chii_auth 存在**且**值非空
    static func isLoggedIn(_ cookies: [HTTPCookie]) -> Bool {
        cookies.contains { $0.name == authCookie && !$0.value.isEmpty }
    }

    var body: some View {
        switch mode {
        case .web:        webScreen
        case .credentials: credentialsScreen
        }
    }

    // MARK: - 全屏 WebView（此屏没有任何 List）

    private var webScreen: some View {
        VStack(spacing: 0) {
            HStack {
                Button("← 返回凭证") {
                    mode = .credentials
                    Task { await extractAll() }      // 回来时自动提取一次
                }
                Spacer()
                // 首页是已实测能取到 CHOBITS_UID 的页面（/dollars 取不到）
                Button("首页") { engine.load("/") }
                Button("登录页") { engine.load("/login") }
                Button("/dollars") { engine.load("/dollars") }
            }
            .buttonStyle(.bordered)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)

            BangumiWebView(engine: engine)
        }
    }

    // MARK: - 凭证列表（此屏没有 WebView）

    private var credentialsScreen: some View {
        VStack(spacing: 0) {
            HStack {
                Button("打开 WebView 登录") { mode = .web }
                    .buttonStyle(.borderedProminent)
                Button("刷新凭证") { Task { await extractAll() } }
                    .buttonStyle(.bordered)
            }
            .padding(.vertical, 6)

            HStack {
                if let uid = engine.chobitsUID {
                    Text("CHOBITS_UID: \(uid)")
                        .font(.caption.monospaced()).foregroundStyle(.green)
                } else {
                    Text("CHOBITS_UID: 未取到（需在 WebView 屏内提取）")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.bottom, 4)

            List(cookieSummary) { row in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(row.name)
                            .font(.caption.monospaced().bold())
                            .foregroundStyle(Self.notableCookies.contains(row.name) ? Color.green : Color.primary)
                        if row.httpOnly {
                            Text("httpOnly").font(.caption2).foregroundStyle(.orange)
                        }
                        if row.isSession {
                            Text("session ⚠️").font(.caption2).foregroundStyle(.red)
                        }
                    }
                    Text("\(row.domain) · 过期 \(row.expires)")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            .listStyle(.plain)
        }
        .task {
            // 冷启动会话检查 —— S1 的核心验证点：上次登录的会话还在不在
            guard !didCheckColdStart else { return }
            didCheckColdStart = true
            // 冷启动必须用带重试的版本 —— cookie store 异步加载，瞬时读会得到空集
            let cookies = await engine.bangumiCookiesAtLaunch()
            let loggedIn = Self.isLoggedIn(cookies)
            let names = cookies.map(\.name).sorted().joined(separator: ", ")
            // 把 cookie 名字全打出来 —— 只报"有几个"无法区分匿名会话和真实登录
            log.log("S1", "冷启动会话检查：\(cookies.count) 个 [\(names)] → \(loggedIn ? "已登录" : "未登录（无 chii_auth）")",
                    ok: cookies.isEmpty ? nil : loggedIn)
            refresh(cookies)
        }
    }

    // MARK: - 提取

    private func extractAll() async {
        let cookies = await engine.bangumiCookies()
        refresh(cookies)

        let names = cookies.map(\.name).sorted().joined(separator: ", ")
        let loggedIn = Self.isLoggedIn(cookies)
        log.log("S1", "cookie(\(cookies.count)): \(names) → \(loggedIn ? "已登录" : "未登录")", ok: loggedIn)

        // 关键 cookie 是不是 session cookie（那样杀 App 就没了）
        for c in cookies where Self.notableCookies.contains(c.name) {
            let exp = c.expiresDate.map { "\($0)" } ?? "session（无过期时间 ⚠️）"
            log.log("S1", "\(c.name) httpOnly=\(c.isHTTPOnly) secure=\(c.isSecure) 过期=\(exp)")
        }

        if let uid = await engine.extractChobitsUID() {
            log.log("S1", "CHOBITS_UID = \(uid)", ok: true)
        } else {
            log.log("S1", "当前页取不到 CHOBITS_UID —— 回 WebView 屏导航到 /dollars 后再提取", ok: nil)
        }
    }

    private func refresh(_ cookies: [HTTPCookie]) {
        cookieSummary = cookies
            .sorted { a, b in
                let ai = Self.notableCookies.contains(a.name)
                let bi = Self.notableCookies.contains(b.name)
                return ai == bi ? a.name < b.name : ai
            }
            .map {
                CookieRow(
                    name: $0.name,
                    domain: $0.domain,
                    expires: $0.expiresDate.map { d in d.formatted(date: .abbreviated, time: .shortened) } ?? "—",
                    isSession: $0.expiresDate == nil,
                    httpOnly: $0.isHTTPOnly
                )
            }
    }
}
