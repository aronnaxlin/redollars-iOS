import SwiftUI

/// iMessage 式气泡（蓝图 §2.3）。
///
/// **与 Dollars 固有形态的冲突，当前的临时取舍**：
/// Dollars 是公共群聊，每条消息带 `color`（每用户一色），而 iMessage 只有双色模型。
/// 当前做法：**他人气泡统一灰底，把 `color` 用在昵称上**，保证可读性与 iMessage 观感；
/// 彩色气泡方案留待 Phase 2 与富文本渲染一起评估。此决策记录在蓝图 §2.3。
struct MessageBubble: View {

    let item: MessageGrouping.Item
    let message: MessageDTO
    /// 非 nil 表示这是尚未落地的乐观气泡
    var outboxState: OutboxEntry.State?
    var onRetry: ((String) -> Void)?
    var onDiscard: ((String) -> Void)?
    /// 点击回复预览时跳到原消息（若已加载）。
    var onJumpToMessage: ((Int64) -> Void)?
    /// 切换消息反应（messageId, emoji）。
    var onToggleReaction: ((Int64, String) -> Void)?
    /// 当前登录用户 UID（用于反应高亮）。
    var currentUID: Int64?
    /// 长按气泡，上报消息项和气泡在窗口中的 frame（由 InvertedMessageList 统一触发）。
    var onLongPress: ((MessageGrouping.Item, CGRect) -> Void)?

    /// 快捷反应（对照 preact `CONTEXT_MENU_REACTIONS`）
    private static let quickReactions = ["(bgm67)", "(bgm63)", "(bgm38)", "(bgm124)", "(bgm46)", "(bgm106)"]

    private var isOutgoing: Bool { item.isOutgoing }

    /// 发送中（尚未收到回传）—— 气泡降低不透明度，轻量提示，不用 spinner
    private var isPendingDelivery: Bool {
        switch outboxState {
        case .sending, .awaitingEcho: true
        default: false
        }
    }

    private var failureReason: String? {
        if case .failed(let reason) = outboxState { reason } else { nil }
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if isOutgoing {
                Spacer(minLength: 60)
            } else {
                avatarSlot
            }

            VStack(alignment: isOutgoing ? .trailing : .leading, spacing: 2) {
                if item.isGroupStart, !isOutgoing {
                    Text(message.nickname ?? "匿名")
                        .font(.caption2)
                        .foregroundStyle(nicknameColor)
                        // 取「贴气泡左边(4)」与「对齐正文左缘(18)」的折中，用户实测偏好中间值。
                        .padding(.leading, 11)
                }

                bubble
                    .opacity(isPendingDelivery ? 0.6 : 1)

                // 反应条（有反应才显示）
                if let reactions = message.reactions, !reactions.isEmpty {
                    ReactionBar(
                        reactions: reactions,
                        currentUID: currentUID,
                        onToggle: { emoji in onToggleReaction?(message.id.value, emoji) }
                    )
                }

                // 编辑提示（撤回态不显示 —— 撤回也会写 edited_at）
                if message.isEdited, message.isDeleted != true {
                    Text("已编辑")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                }

                if let reason = failureReason, let tempID = message.tempID {
                    HStack(spacing: 8) {
                        Text(reason)
                            .font(.caption2)
                            .foregroundStyle(.red)
                        Button("重试") { onRetry?(tempID) }
                            .font(.caption2)
                        Button("删除") { onDiscard?(tempID) }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, 4)
                }
            }

            if !isOutgoing {
                Spacer(minLength: 60)
            }
        }
        .padding(.horizontal, 12)
        // 组间留白明显大于组内；组内也不要贴死，留一点呼吸感
        .padding(.top, item.isGroupStart ? 8 : 3)
        // 长按 + 左滑回复手势都由 InvertedMessageList 的 UIKit 识别器统一处理，
        // ⚠️ **这里不挂任何 SwiftUI 手势** —— 每个 cell 一个 DragGesture 会与列表的 pan
        // 竞争仲裁，滚动起手一顿一顿的（用户实测「进 Phase3 后上下滑不跟手」的根因）。
    }

    // MARK: - 组件

    @ViewBuilder
    private var avatarSlot: some View {
        // ⚠️ 头像贴在**组内最后一条**旁边（底部对齐），这是 iMessage 的做法；
        // 昵称则在组内第一条**上方**。两者位置不同，别搞反。
        if item.isGroupEnd {
            AvatarView(url: message.avatarURL)
        } else {
            Color.clear.frame(width: 30, height: 1)
        }
    }

    @ViewBuilder
    private var bubble: some View {
        // 已撤回：不解析正文（后端已清空），显示灰底斜体墓碑，与 preact `.text-content.deleted` 一致。
        if message.isDeleted == true {
            Text("此消息已撤回")
                .font(.footnote)
                .italic()
                .foregroundStyle(.secondary)
                .padding(.leading, leadingPad)
                .padding(.trailing, trailingPad)
                .padding(.vertical, 7)
                .background(.fill.quaternary, in: MessageBubbleShape(isOutgoing: isOutgoing, hasTail: item.isGroupEnd))
        } else {
            contentBubble
        }
    }

    @ViewBuilder
    private var contentBubble: some View {
        // 解析结果走缓存（同串记忆化），并**一次取用** —— 之前 blocks/isMediaOnly/bubble
        // 各算一遍，等于每次 body 重算解析 3 遍。
        let blocks = BBCodeCache.shared.blocks(for: message.message)
        // 回复消息（有 reply_details）始终套气泡，把回复预览也框进去。
        let hasReply = message.replyToID != nil && message.replyDetails != nil
        let isMediaOnly = !hasReply && !blocks.isEmpty && blocks.allSatisfy(MessageContent.isMediaBlock)

        // ⚠️ 始终 `.leading`：回复引用框恒居左（竖线在左、内容顺读），不能跟着己方气泡右对齐。
        // 正文本身的左右对齐由 `MessageContent` 内部按 isOutgoing 处理，不受此影响。
        let inner = VStack(alignment: .leading, spacing: 5) {
            if hasReply, let reply = message.replyDetails {
                ReplyHeader(reply: reply, isOutgoing: isOutgoing) {
                    if let target = message.replyToID?.value { onJumpToMessage?(target) }
                }
            }
            MessageContent(blocks: blocks, isOutgoing: isOutgoing)
        }

        if isMediaOnly {
            inner   // 无气泡底
        } else {
            inner
                .foregroundStyle(isOutgoing ? .white : .primary)
                .padding(.leading, leadingPad)
                .padding(.trailing, trailingPad)
                .padding(.vertical, 7)
                .background(bubbleBackground, in: MessageBubbleShape(isOutgoing: isOutgoing, hasTail: item.isGroupEnd))
        }
    }

    /// 气泡水平内边距。
    /// - **有尾**（组末）：尾侧多留（`MessageBubbleShape` 在尾侧把主体内缩了 5pt，多留正好补回，
    ///   视觉上左右一致约 12pt）。
    /// - **无尾**：形状左右对称内缩 2.5pt，故 padding 也必须**左右对称** —— 否则短消息 / 无尾气泡
    ///   会明显一边宽一边窄（用户实测）。
    private var leadingPad: CGFloat {
        guard item.isGroupEnd else { return 14 }
        return isOutgoing ? 12 : 17
    }
    private var trailingPad: CGFloat {
        guard item.isGroupEnd else { return 14 }
        return isOutgoing ? 17 : 12
    }

    /// 用语义样式，不写死颜色 —— 自己的气泡跟随 tint，他人气泡用系统填充层级。
    /// 这样深浅色、强调色、以及 iOS 26 的 Liquid Glass 都能自动适配。
    private var bubbleBackground: some ShapeStyle {
        isOutgoing ? AnyShapeStyle(.tint) : AnyShapeStyle(.fill.tertiary)
    }

    /// 昵称用发送者的专属色；解析失败退回次要色
    private var nicknameColor: Color {
        guard let hex = message.color, let parsed = Color(hex: hex) else {
            return .secondary
        }
        return parsed
    }
}

/// 消息气泡形状：**圆角与尾巴是同一条连续路径**。
///
/// ⚠️ 不要再拆成「圆角矩形 + 独立尾巴」去拼：
/// 那样要么两个 subpath 缠绕方向相反、重叠区互相抵消挖出白洞，
/// 要么左右两套坐标写反方向 —— 两个坑都实际踩过（见 git 历史）。
/// 单一连续路径没有这两种失败模式。
///
/// 几何取自广泛验证过的 Messages 复刻实现：
/// https://gist.github.com/navsing/21373a82146747e06eef87b5645d8663
/// 气泡主体在尾巴侧内缩 5pt，尾尖伸出到 -1 / width+1，
/// 因此使用方需在尾巴一侧多留约 5pt 内边距。
struct MessageBubbleShape: Shape {

    let isOutgoing: Bool
    let hasTail: Bool

    func path(in rect: CGRect) -> Path {
        guard hasTail else {
            // 组内非末条：纯圆角，无尾
            return Path(roundedRect: rect.insetBy(dx: 2.5, dy: 0), cornerRadius: 17, style: .continuous)
        }

        let width = rect.width
        let height = rect.height
        let bezier = UIBezierPath()

        if isOutgoing {
            bezier.move(to: CGPoint(x: width - 20, y: height))
            bezier.addLine(to: CGPoint(x: 15, y: height))
            bezier.addCurve(to: CGPoint(x: 0, y: height - 15),
                            controlPoint1: CGPoint(x: 8, y: height),
                            controlPoint2: CGPoint(x: 0, y: height - 8))
            bezier.addLine(to: CGPoint(x: 0, y: 15))
            bezier.addCurve(to: CGPoint(x: 15, y: 0),
                            controlPoint1: CGPoint(x: 0, y: 8),
                            controlPoint2: CGPoint(x: 8, y: 0))
            bezier.addLine(to: CGPoint(x: width - 20, y: 0))
            bezier.addCurve(to: CGPoint(x: width - 5, y: 15),
                            controlPoint1: CGPoint(x: width - 12, y: 0),
                            controlPoint2: CGPoint(x: width - 5, y: 8))
            bezier.addLine(to: CGPoint(x: width - 5, y: height - 12))
            bezier.addCurve(to: CGPoint(x: width, y: height),
                            controlPoint1: CGPoint(x: width - 5, y: height - 1),
                            controlPoint2: CGPoint(x: width, y: height))
            bezier.addLine(to: CGPoint(x: width + 1, y: height))
            bezier.addCurve(to: CGPoint(x: width - 12, y: height - 4),
                            controlPoint1: CGPoint(x: width - 4, y: height + 1),
                            controlPoint2: CGPoint(x: width - 8, y: height - 1))
            bezier.addCurve(to: CGPoint(x: width - 20, y: height),
                            controlPoint1: CGPoint(x: width - 15, y: height),
                            controlPoint2: CGPoint(x: width - 20, y: height))
        } else {
            bezier.move(to: CGPoint(x: 20, y: height))
            bezier.addLine(to: CGPoint(x: width - 15, y: height))
            bezier.addCurve(to: CGPoint(x: width, y: height - 15),
                            controlPoint1: CGPoint(x: width - 8, y: height),
                            controlPoint2: CGPoint(x: width, y: height - 8))
            bezier.addLine(to: CGPoint(x: width, y: 15))
            bezier.addCurve(to: CGPoint(x: width - 15, y: 0),
                            controlPoint1: CGPoint(x: width, y: 8),
                            controlPoint2: CGPoint(x: width - 8, y: 0))
            bezier.addLine(to: CGPoint(x: 20, y: 0))
            bezier.addCurve(to: CGPoint(x: 5, y: 15),
                            controlPoint1: CGPoint(x: 12, y: 0),
                            controlPoint2: CGPoint(x: 5, y: 8))
            bezier.addLine(to: CGPoint(x: 5, y: height - 10))
            bezier.addCurve(to: CGPoint(x: 0, y: height),
                            controlPoint1: CGPoint(x: 5, y: height - 1),
                            controlPoint2: CGPoint(x: 0, y: height))
            bezier.addLine(to: CGPoint(x: -1, y: height))
            bezier.addCurve(to: CGPoint(x: 12, y: height - 4),
                            controlPoint1: CGPoint(x: 4, y: height + 1),
                            controlPoint2: CGPoint(x: 8, y: height - 1))
            bezier.addCurve(to: CGPoint(x: 20, y: height),
                            controlPoint1: CGPoint(x: 15, y: height),
                            controlPoint2: CGPoint(x: 20, y: height))
        }

        bezier.close()
        return Path(bezier.cgPath)
    }
}

extension Color {
    /// 解析后端下发的 `#rrggbb`
    init?(hex: String) {
        var trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("#") { trimmed.removeFirst() }
        guard trimmed.count == 6, let value = UInt32(trimmed, radix: 16) else { return nil }
        self.init(
            .sRGB,
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }
}
