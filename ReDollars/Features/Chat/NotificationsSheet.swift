import SwiftUI

/// 通知列表 —— 从底部弹出的通知中心。
///
/// 对照 Android `NotificationsSheet.kt`：显示未读通知，点击跳转到对应消息，
/// 支持全部标记已读。
struct NotificationsSheet: View {
    @Bindable var store: ChatStore
    /// 点击通知时跳转（messageId）。
    var onJumpToMessage: ((Int64) -> Void)?
    /// 侧栏嵌入时不显示「关闭」，点通知也不 dismiss sheet。
    var showsDismissButton = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if store.notifications.isEmpty {
                    ContentUnavailableView(
                        "没有未读通知",
                        systemImage: "bell.slash",
                        description: Text("新的 @ 提及和回复会出现在这里")
                    )
                } else {
                    List {
                        ForEach(store.notifications) { notification in
                            NotificationRow(notification: notification) {
                                // 标记已读 + 跳转 + 关闭
                                Task {
                                    await store.markNotificationRead(id: notification.id)
                                    if showsDismissButton { dismiss() }
                                    onJumpToMessage?(notification.messageId)
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("通知 (\(store.notifications.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if showsDismissButton {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("关闭") { dismiss() }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if !store.notifications.isEmpty {
                        Button("全部已读") {
                            Task { await store.markAllNotificationsRead() }
                        }
                        .font(.subheadline)
                    }
                }
            }
            .task { await store.loadNotifications() }
        }
    }
}

/// 单条通知行：头像 + 昵称 + 内容预览 + 时间。
private struct NotificationRow: View {
    let notification: AppNotification
    let onTap: () -> Void

    /// BBCode 剥离后的纯文本预览（对照 Android previewOf）。
    private var preview: String {
        let content = notification.message.content
        // [img]...[/img] → [图片]
        var text = content.replacingOccurrences(
            of: #"\[img\][\s\S]*?\[/img\]"#,
            with: "[图片]",
            options: .regularExpression
        )
        // [quote=...]...[/quote] → 保留内容
        text = text.replacingOccurrences(
            of: #"\[quote=?[^\]]*\]([\s\S]*?)\[/quote\]"#,
            with: "$1",
            options: .regularExpression
        )
        // 其他 BBCode 标签 → 移除
        text = text.replacingOccurrences(
            of: #"\[/?[a-zA-Z][^\]]*\]"#,
            with: "",
            options: .regularExpression
        )
        // 压缩空白
        text = text.replacingOccurrences(
            of: #"\s+"#,
            with: " ",
            options: .regularExpression
        )
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var typeLabel: String {
        switch notification.type {
        case "mention": "@ 提及"
        case "reply": "回复"
        default: notification.type
        }
    }

    private var timeLabel: String {
        let date = Date(timeIntervalSince1970: TimeInterval(notification.timestamp))
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    var body: some View {
        Button(action: onTap) {
            HStack(alignment: .top, spacing: 12) {
                AvatarView(url: AppConfig.avatarURL(notification.message.avatar))
                    .frame(width: 40, height: 40)
                    .clipShape(.circle)

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(notification.message.nickname)
                            .font(.subheadline.weight(.medium))
                        Text(typeLabel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(timeLabel)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }

                    Text(preview)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.vertical, 4)
    }
}

#Preview {
    NotificationsSheet(store: ChatStore(store: nil))
}
