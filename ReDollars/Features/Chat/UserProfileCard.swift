import SwiftUI

/// 用户资料卡（点 @提及 或 点他人头像弹出）。
///
/// 对照 android `UserProfileSheet.kt` / preact `UserProfilePanel.tsx`：头像 + 昵称 + @username
/// + 签名 + 聊天活跃度 stats + 「在 Bangumi 查看」+「RD 屏蔽」。
///
/// **形式是从底部滑上来、占屏幕下半的浮动玻璃面板**（不用 `.sheet`）：`.sheet` 的系统材质是
/// 不透明挡板，拿不到聊天背景做 Liquid Glass 采样；这里照 `MessageActionMenu` 的路子，在 App
/// 自身窗口内铺一层暗色蒙层 + 底部玻璃面板，**是覆盖在原页面之上的新一层，不挤占原内容**。
struct UserProfileCard: View {

    let uid: Int64
    /// 加载前 / 查不到时的占位名（消息里已知的昵称）。
    let fallbackName: String
    let isBlocked: Bool
    /// 能否屏蔽（本人不显示屏蔽按钮）。
    let canBlock: Bool
    let load: (Int64) async -> UserProfile?
    let onToggleBlock: () -> Void
    let onOpenBangumi: (URL) -> Void
    let onDismiss: () -> Void

    @State private var profile: UserProfile?
    @State private var isLoading = true
    @State private var appeared = false
    /// 下拖位移（跟手；松手超阈值则关闭）。
    @State private var dragOffset: CGFloat = 0

    private static let dismissDuration = 0.28

    var body: some View {
        GeometryReader { geo in
            let sheetHeight = max(geo.size.height * 0.5, 380)
            ZStack(alignment: .bottom) {
                // 暗色蒙层：点击关闭。
                Color.black.opacity(appeared ? 0.4 : 0)
                    .ignoresSafeArea()
                    .contentShape(.rect)
                    .onTapGesture { dismiss() }

                panel
                    .frame(maxWidth: .infinity)
                    .frame(height: sheetHeight, alignment: .top)
                    // 隐藏态整块落到屏幕外；出现后叠加跟手的下拖位移。
                    .offset(y: appeared ? dragOffset : sheetHeight + geo.safeAreaInsets.bottom)
                    .gesture(dragToDismiss(screenHeight: geo.size.height))
            }
        }
        .ignoresSafeArea()
        .task(id: uid) {
            isLoading = true
            profile = await load(uid)
            isLoading = false
        }
        .onAppear {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) { appeared = true }
        }
    }

    // MARK: - 面板

    private var panel: some View {
        VStack(spacing: 14) {
            // 顶部抓手。
            Capsule()
                .fill(.secondary.opacity(0.5))
                .frame(width: 40, height: 5)
                .padding(.top, 8)

            if isLoading && profile == nil {
                Spacer()
                ProgressView()
                Spacer()
            } else {
                identity
                if let sign = profile?.sign, !sign.trimmingCharacters(in: .whitespaces).isEmpty {
                    Text(sign)
                        .font(.subheadline)
                        .italic()
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 24)
                }
                if let stats = profile?.stats, stats.messageCount > 0 {
                    statsRow(stats)
                }
                Spacer(minLength: 8)
                buttons
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 40)   // 让开 Home 指示条
        .frame(maxWidth: .infinity)
        // 只圆上边两角，贴住屏幕底缘。
        .floatingSurface(in: UnevenRoundedRectangle(
            topLeadingRadius: 28, bottomLeadingRadius: 0, bottomTrailingRadius: 0, topTrailingRadius: 28,
            style: .continuous))
    }

    private var identity: some View {
        VStack(spacing: 6) {
            AvatarView(url: profile?.avatarURL, size: 84)
                .overlay(Circle().strokeBorder(.white.opacity(0.12), lineWidth: 1))
            Text(profile?.nickname.isEmpty == false ? profile!.nickname : fallbackName)
                .font(.title3.bold())
                .multilineTextAlignment(.center)
            Text("@\(profile?.username.isEmpty == false ? profile!.username : String(uid))")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 4)
    }

    private func statsRow(_ stats: UserProfile.Stats) -> some View {
        HStack(alignment: .top, spacing: 0) {
            statCell("消息", "\(stats.messageCount)")
            statCell("日均", String(format: "%.1f", stats.averagePerDay))
            statCell("最近活跃", Self.relative(stats.lastMessageTime))
        }
        .padding(.top, 4)
    }

    private func statCell(_ label: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.callout.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private var buttons: some View {
        VStack(spacing: 8) {
            Button {
                onOpenBangumi(bangumiURL)
            } label: {
                Label("在 Bangumi 查看", systemImage: "safari")
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.roundedRectangle(radius: 14))

            if canBlock {
                Button(role: isBlocked ? nil : .destructive) {
                    onToggleBlock()
                    dismiss()
                } label: {
                    Text(isBlocked ? "取消 RD 屏蔽" : "RD 屏蔽")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: 14))
                .tint(isBlocked ? .accentColor : .red)
            }
        }
    }

    // MARK: - 交互

    /// 下拖关闭：跟手下移，松手超 120pt（或快速下甩）则关闭，否则弹回。
    private func dragToDismiss(screenHeight: CGFloat) -> some Gesture {
        DragGesture()
            .onChanged { value in
                dragOffset = max(0, value.translation.height)
            }
            .onEnded { value in
                if value.translation.height > 120 || value.predictedEndTranslation.height > 260 {
                    dismiss()
                } else {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) { dragOffset = 0 }
                }
            }
    }

    /// 滑出关闭：面板落回屏外 + 蒙层淡出，动画走完再移除本层。
    private func dismiss() {
        withAnimation(.easeIn(duration: Self.dismissDuration)) {
            appeared = false
            dragOffset = 0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.dismissDuration) { onDismiss() }
    }

    /// 资料里带 `url`（形如 `/user/<slug>`）就用它，否则回退 `/user/<username|uid>`。
    private var bangumiURL: URL {
        let path = profile?.url?.isEmpty == false
            ? profile!.url!
            : "/user/\(profile?.username.isEmpty == false ? profile!.username : String(uid))"
        return AppConfig.bgmHost.appendingPathComponent(path.hasPrefix("/") ? String(path.dropFirst()) : path)
    }

    /// ISO-8601 → 相对时间（"3 小时前"）；缺失/解析失败显示「—」。
    private static func relative(_ iso: String?) -> String {
        guard let iso, let date = isoFormatter.date(from: iso) ?? isoFormatterNoFraction.date(from: iso) else {
            return "—"
        }
        let fmt = RelativeDateTimeFormatter()
        fmt.locale = Locale(identifier: "zh_Hans")
        fmt.unitsStyle = .short
        return fmt.localizedString(for: date, relativeTo: Date())
    }

    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoFormatterNoFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
}
