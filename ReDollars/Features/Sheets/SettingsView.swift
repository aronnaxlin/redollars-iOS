import SwiftUI

/// 设置页：本人资料卡 + 账号与授权 + 屏蔽管理。
struct SettingsView: View {

    let session: BangumiSession
    let store: ChatStore
    let rymkAuth: RymkAuth

    @State private var showLogin = false
    @State private var showRymkAuth = false
    @State private var showAuthHelp = false
    @State private var selfProfile: UserProfile?
    @AppStorage(ChatBackgroundMode.storageKey) private var backgroundMode = ChatBackgroundMode.defaultMode
    @AppStorage(ComposerLayoutMode.storageKey) private var composerLayoutRaw =
        ComposerLayoutMode.defaultMode.rawValue

    var body: some View {
        List {
            selfSection
            authSection
            appearanceSection
            rdBlockSection
            siteBlockSection
            logoutSection
        }
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showLogin) {
            LoginSheet(session: session)
        }
        .sheet(isPresented: $showRymkAuth) {
            RymkAuthSheet(auth: rymkAuth, engine: session.engine)
        }
        .sheet(isPresented: $showAuthHelp) {
            authHelpSheet
        }
        .task(id: session.state.uid) {
            guard let uid = session.state.uid else { selfProfile = nil; return }
            selfProfile = await store.userProfile(uid: uid)
        }
    }

    // MARK: - 本人资料卡

    @ViewBuilder
    private var selfSection: some View {
        Section {
            if let uid = session.state.uid {
                selfCard(uid: uid)
                    .listRowInsets(EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16))
            } else {
                HStack(spacing: 12) {
                    Image(systemName: "person.crop.circle.badge.questionmark")
                        .font(.system(size: 34))
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("未登录").font(.headline)
                        Text("登录 Bangumi 后显示你的资料").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 6)
            }
        }
    }

    private func selfCard(uid: Int64) -> some View {
        VStack(spacing: 8) {
            AvatarView(url: selfProfile?.avatarURL, size: 76)
                .overlay(Circle().strokeBorder(.white.opacity(0.12), lineWidth: 1))
            Text(selfProfile?.nickname.isEmpty == false ? selfProfile!.nickname : "uid \(String(uid))")
                .font(.title3.bold())
            Text("@\(selfProfile?.username.isEmpty == false ? selfProfile!.username : String(uid))")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if let sign = selfProfile?.sign, !sign.trimmingCharacters(in: .whitespaces).isEmpty {
                Text(sign)
                    .font(.subheadline).italic()
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            if let stats = selfProfile?.stats, stats.messageCount > 0 {
                HStack(spacing: 0) {
                    statCell("消息", "\(stats.messageCount)")
                    statCell("日均", String(format: "%.1f", stats.averagePerDay))
                    statCell("最近活跃", Self.relative(stats.lastMessageTime))
                }
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func statCell(_ label: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.callout.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 账号与授权

    @ViewBuilder
    private var authSection: some View {
        Section {
            // 第一层：Bangumi 身份（退出登录挪到页面最底部）。
            if let uid = session.state.uid {
                LabeledContent("Bangumi 账号") {
                    Text("已登录 · uid \(String(uid))").foregroundStyle(.secondary)
                }
            } else {
                LabeledContent("Bangumi 账号") {
                    Text("未登录").foregroundStyle(.secondary)
                }
                Button("登录 Bangumi") { showLogin = true }
            }

            // 第二层：Re:Dollars 后端授权（前置是 Bangumi 已登录）。
            LabeledContent("Re:Dollars 授权") {
                Text(rymkAuth.isAuthorized ? "已授权" : "未授权")
                    .foregroundStyle(rymkAuth.isAuthorized ? .green : .secondary)
            }
            if session.state.isSignedIn {
                Button(rymkAuth.isAuthorized ? "重新授权" : "授权 Re:Dollars") {
                    guard rymkAuth.beginAuthorization(force: rymkAuth.isAuthorized) else { return }
                    showRymkAuth = true
                }
            }
        } header: {
            HStack {
                Text("账号与授权")
                Spacer()
                Button {
                    showAuthHelp = true
                } label: {
                    Image(systemName: "questionmark.circle")
                        .font(.body)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("登录与授权说明")
            }
        }
    }

    /// 登录与授权说明（(?) 按钮弹出）。把两者职权范围讲清，从设置正文里移出去避免过长。
    private var authHelpSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    helpBlock(
                        icon: "person.crop.circle",
                        title: "Bangumi 登录 · 你的身份",
                        body: "以 bgm 账号的名义参与聊天——发消息、贴贴、标记已读都靠它。未登录只能匿名浏览，不能发言。"
                    )
                    helpBlock(
                        icon: "key",
                        title: "Re:Dollars 授权 · 后端令牌",
                        body: """
                        在登录之上，向 RD 后端换一张签名令牌，只用于需要后端核验「确实是你本人」的敏感操作：

                        · 编辑 / 撤回自己发的消息
                        · 发送图片

                        这类操作后端不认请求里自报的身份，必须出示令牌防冒充。不授权照样能收发和贴贴，只是改不了 / 撤不了自己的消息、也发不了图（发语音、视频、文件走免鉴权通道，不受影响）。
                        """
                    )
                }
                .padding(20)
            }
            .navigationTitle("登录与授权")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { showAuthHelp = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var composerLayoutBinding: Binding<ComposerLayoutMode> {
        Binding(
            get: { ComposerLayoutMode.resolve(composerLayoutRaw) },
            set: { composerLayoutRaw = $0.rawValue }
        )
    }

    private var appearanceSection: some View {
        Section {
            Picker("主题背景", selection: $backgroundMode) {
                ForEach(ChatBackgroundMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            Picker("输入栏布局", selection: composerLayoutBinding) {
                ForEach(ComposerLayoutMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
        } header: {
            Text("外观")
        } footer: {
            Text("仅保存在本设备，不同步到云端。")
        }
    }

    private func helpBlock(icon: String, title: String, body: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon)
                .font(.headline)
            Text(body)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 退出登录：单独放在页面最底部（iOS 惯例，破坏性动作与其余设置隔开）。
    @ViewBuilder
    private var logoutSection: some View {
        if session.state.isSignedIn {
            Section {
                Button("退出登录", role: .destructive) {
                    // Bangumi 会话（含清 WebView cookie）与 RD 授权一并退掉。
                    rymkAuth.signOut()
                    Task { await session.signOut() }
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    /// ISO-8601 → 相对时间；缺失/解析失败显示「—」。
    private static func relative(_ iso: String?) -> String {
        let f1 = ISO8601DateFormatter(); f1.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let f2 = ISO8601DateFormatter(); f2.formatOptions = [.withInternetDateTime]
        guard let iso, let date = f1.date(from: iso) ?? f2.date(from: iso) else { return "—" }
        let fmt = RelativeDateTimeFormatter()
        fmt.locale = Locale(identifier: "zh_Hans")
        fmt.unitsStyle = .short
        return fmt.localizedString(for: date, relativeTo: Date())
    }

    /// RD 本地屏蔽：纯 App 侧、仅本机，可随时彻底解除。
    @ViewBuilder
    private var rdBlockSection: some View {
        let entries = store.rdBlockedEntries()
        Section {
            if entries.isEmpty {
                Text("没有屏蔽任何人").foregroundStyle(.secondary)
            } else {
                ForEach(entries) { item in
                    blockedRow(item) {
                        Button("解除") { store.setBlocked(item.uid, false) }
                            .buttonStyle(.borderless)
                            .tint(.accentColor)
                    }
                }
            }
        } header: {
            Text("RD 屏蔽 (\(store.rdBlockedEntries().count))")
        } footer: {
            Text("本应用内的屏蔽，仅本设备生效，可随时解除。")
        }
    }

    /// Bangumi 站内绝交：来自 bgm 账号，App 只读；这里的解除仅在本机生效，不改 Bangumi 设置。
    @ViewBuilder
    private var siteBlockSection: some View {
        let entries = store.siteBlockedEntries()
        Section {
            if entries.isEmpty {
                Text("暂无").foregroundStyle(.secondary)
            } else {
                ForEach(entries) { item in
                    let lifted = store.isSiteUnblocked(item.uid)
                    blockedRow(item, dimmed: lifted) {
                        if lifted {
                            Button("恢复屏蔽") { store.setSiteUnblocked(item.uid, false) }
                                .buttonStyle(.borderless)
                                .tint(.red)
                        } else {
                            Button("临时解除") { store.setSiteUnblocked(item.uid, true) }
                                .buttonStyle(.borderless)
                                .tint(.accentColor)
                        }
                    }
                }
            }
        } header: {
            Text("Bangumi 屏蔽 (\(store.siteBlockedEntries().count))")
        } footer: {
            Text("来自 Bangumi 的绝交名单，登录后自动同步。在这里解除仅本应用生效，不影响 Bangumi 上的设置。")
        }
    }

    private func blockedRow(
        _ item: ChatStore.BlockEntry, dimmed: Bool = false, @ViewBuilder action: () -> some View
    ) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name)
                    .foregroundStyle(dimmed ? .secondary : .primary)
                Text("uid \(String(item.uid))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            action()
        }
    }
}
