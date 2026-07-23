import SwiftUI

/// 消息反应条 —— 气泡下方显示分组表情芯片。
///
/// 对照 Android `ReactionChips.kt`：按 emoji 分组，显示表情 + 反应者头像行（最多 3 个）+ 计数。
/// 点击切换自己的反应；长按显示反应者列表。
struct ReactionBar: View {
    let reactions: [Reaction]
    let currentUID: Int64?
    let onToggle: (String) -> Void

    /// 按 emoji 分组，保持首现顺序。
    private var groups: [(emoji: String, users: [Reaction], mine: Bool)] {
        var seen: [String: Int] = [:]
        var result: [(emoji: String, users: [Reaction], mine: Bool)] = []
        for r in reactions {
            if let idx = seen[r.emoji] {
                result[idx].users.append(r)
                if currentUID != nil && r.userId == Int(currentUID!) {
                    result[idx].mine = true
                }
            } else {
                seen[r.emoji] = result.count
                let mine = currentUID != nil && r.userId == Int(currentUID!)
                result.append((emoji: r.emoji, users: [r], mine: mine))
            }
        }
        return result
    }

    var body: some View {
        if !reactions.isEmpty {
            FlowLayout(spacing: 6) {
                ForEach(groups, id: \.emoji) { group in
                    ReactionChip(
                        emoji: group.emoji,
                        users: group.users,
                        isMine: group.mine
                    ) {
                        onToggle(group.emoji)
                    }
                    .transition(.scale.combined(with: .opacity))
                }
            }
            .padding(.top, 4)
            .animation(.snappy(duration: 0.22), value: reactions.count)
        }
    }
}

/// 单个反应芯片：表情 + 最多 3 个头像 + 计数。
private struct ReactionChip: View {
    let emoji: String
    let users: [Reaction]
    let isMine: Bool
    let onTap: () -> Void

    private static let maxAvatars = 3

    /// 表情图片 URL（bgm 表情）或 nil（Unicode emoji 直接显示）。
    private var emojiImageURL: URL? {
        // 只有括号包裹的代码才走 Smilies 解析
        guard emoji.hasPrefix("("), emoji.hasSuffix(")") else { return nil }
        return Smilies.urlFor(emoji)
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 4) {
                if let url = emojiImageURL {
                    AsyncImage(url: url) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().scaledToFit()
                        default:
                            Text(emoji).font(.caption)
                        }
                    }
                    .frame(width: 18, height: 18)
                } else {
                    Text(emoji).font(.caption)
                }

                // 反应者头像（最多 3 个，之后显示计数）
                let withAvatar = users.filter { $0.avatar != nil }
                let toShow = withAvatar.prefix(Self.maxAvatars)
                ForEach(toShow, id: \.userId) { user in
                    AvatarView(url: AppConfig.avatarURL(user.avatar))
                        .frame(width: 16, height: 16)
                        .clipShape(.circle)
                }

                let extra = users.count - toShow.count
                if extra > 0 {
                    Text("\(extra)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                isMine ? Color.accentColor.opacity(0.2) : Color(.secondarySystemFill),
                in: .rect(cornerRadius: 12)
            )
        }
        .buttonStyle(PressableButtonStyle())
    }
}

#Preview {
    VStack(alignment: .leading, spacing: 12) {
        ReactionBar(
            reactions: [
                Reaction(emoji: "(bgm67)", userId: 1, nickname: "Alice", avatar: nil),
                Reaction(emoji: "(bgm67)", userId: 2, nickname: "Bob", avatar: nil),
                Reaction(emoji: "👍", userId: 3, nickname: "Carol", avatar: nil),
            ],
            currentUID: 1,
            onToggle: { _ in }
        )

        ReactionBar(
            reactions: [
                Reaction(emoji: "(musume_07)", userId: 1, nickname: "A", avatar: nil),
                Reaction(emoji: "(musume_07)", userId: 2, nickname: "B", avatar: nil),
                Reaction(emoji: "(musume_07)", userId: 3, nickname: "C", avatar: nil),
                Reaction(emoji: "(musume_07)", userId: 4, nickname: "D", avatar: nil),
            ],
            currentUID: nil,
            onToggle: { _ in }
        )
    }
    .padding()
}
