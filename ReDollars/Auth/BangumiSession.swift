import Foundation
import Observation
import OSLog

/// Bangumi 登录会话的事实源：判定登录态、提取并持久化 uid。
///
/// Phase 0 在这里踩过的两个坑都已编码为约束，改动前先读注释。
@MainActor
@Observable
final class BangumiSession {

    private let logger = Logger(subsystem: "mk.ry.redollars", category: "auth")
    private let defaults: UserDefaults

    let engine: BangumiWebEngine

    private(set) var state: State = .unknown

    enum State: Equatable {
        case unknown
        case signedOut
        case signedIn(uid: Int64)

        var uid: Int64? {
            if case .signedIn(let uid) = self { uid } else { nil }
        }

        var isSignedIn: Bool { uid != nil }
    }

    /// uid 不是机密，用 UserDefaults 即可（Keychain 留给 JWT）。
    private static let uidKey = "bangumi.chobits.uid"

    init(engine: BangumiWebEngine = BangumiWebEngine(), defaults: UserDefaults = .standard) {
        self.engine = engine
        self.defaults = defaults
    }

    // MARK: - 启动态判定

    /// 冷启动时确定登录态。
    ///
    /// ⚠️ 必须用**带重试**的 cookie 读取：cookie store 异步加载，
    /// 启动瞬间读会得到空集，直接判定会把已登录用户误判为未登录（`SPIKE.md` §1 坑 1）。
    func restore() async {
        let cookies = await engine.bangumiCookiesAtLaunch()
        let names = cookies.map(\.name).sorted().joined(separator: ", ")

        guard Self.isSignedIn(cookies) else {
            logger.info("冷启动：未登录（cookie: \(names, privacy: .public)）")
            state = .signedOut
            return
        }

        // uid 来自页面 JS，冷启动时没有页面 —— 所以必须持久化，不能每次现取
        // （`SPIKE.md` §1 坑 2）
        if let cached = cachedUID {
            logger.info("冷启动：已登录，uid=\(cached)（来自缓存）")
            state = .signedIn(uid: cached)
        } else {
            // 有会话但没缓存 uid：静默加载首页取一次
            logger.info("冷启动：已登录但缺 uid 缓存，静默取一次")
            state = .signedOut
            await refreshUIDFromHomepage()
        }
    }

    /// 登录流结束后调用：重新读 cookie 并提取 uid。
    func refreshAfterLogin() async {
        let cookies = await engine.bangumiCookies()
        guard Self.isSignedIn(cookies) else {
            state = .signedOut
            return
        }
        await refreshUIDFromHomepage()
    }

    /// 退出登录：清本地 uid 缓存 + 状态置未登录 + **清空 WebView 的 bgm 会话 cookie 并重置到登录页**。
    /// 只做前两步会残留 WebView 登录态，导致「重新登录」秒过原账号（见 `engine.clearBangumiSession`）。
    func signOut() async {
        defaults.removeObject(forKey: Self.uidKey)
        state = .signedOut
        await engine.clearBangumiSession()
    }

    // MARK: - 判定与提取

    /// ⚠️ **登录态的唯一判据是 `chii_auth` 存在且值非空。**
    ///
    /// Phase 0 踩过：判据写成「`chii_auth` 或 `chii_sec_id` 任一命中」，
    /// 而 `chii_sec_id` **匿名访客访问 bgm.tv 也会被种** —— 于是从未登录过却一直
    /// 报「已登录」，是个假阳性（`SPIKE.md` §1）。
    static func isSignedIn(_ cookies: [HTTPCookie]) -> Bool {
        cookies.contains { $0.name == AppConfig.authCookieName && !$0.value.isEmpty }
    }

    /// 从**首页**提取 uid 并缓存。
    /// ⚠️ `/dollars` 取不到 —— 那是极简壳页面，全局变量不存在。
    private func refreshUIDFromHomepage() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            var resumed = false
            engine.onNavigationFinished = { [weak self] _ in
                guard let self, !resumed else { return }
                resumed = true
                self.engine.onNavigationFinished = nil
                Task { @MainActor in
                    await self.captureUID()
                    cont.resume()
                }
            }
            engine.load(AppConfig.uidExtractionPath)
        }
    }

    private func captureUID() async {
        guard let raw = await engine.extractChobitsUID(), let uid = Int64(raw) else {
            logger.error("首页仍取不到 CHOBITS_UID")
            state = .signedOut
            return
        }
        defaults.set(uid, forKey: Self.uidKey)
        state = .signedIn(uid: uid)
        logger.info("uid 已获取并缓存：\(uid)")
    }

    private var cachedUID: Int64? {
        let value = defaults.object(forKey: Self.uidKey) as? Int64
        return (value ?? 0) > 0 ? value : nil
    }
}
