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

    private var isOutgoing: Bool { item.isOutgoing }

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
                        .padding(.leading, 4)
                }

                bubble
            }

            if !isOutgoing {
                Spacer(minLength: 60)
            }
        }
        .padding(.horizontal, 12)
        // 组间留白明显大于组内；组内也不要贴死，留一点呼吸感
        .padding(.top, item.isGroupStart ? 8 : 3)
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

    private var bubble: some View {
        // Phase 1 只渲染纯文本；BBCode 富文本管线是 Phase 2 的范围
        Text(message.message)
            .font(.body)
            .foregroundStyle(isOutgoing ? .white : .primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background { bubbleSurface }
            .textSelection(.enabled)
    }

    /// 气泡底：圆角矩形 + 独立的尾巴形状，**两者填同一种样式**。
    ///
    /// ⚠️ 不要把尾巴并进圆角矩形的同一条 `Path`：两个 subpath 的缠绕方向相反时，
    /// 非零填充规则会让重叠区互相抵消，在气泡角上挖出一个白色三角缺口（已踩过）。
    /// 拆成两个 Shape 各自填充，重叠处只是画两遍，不会抵消。
    @ViewBuilder
    private var bubbleSurface: some View {
        ZStack(alignment: isOutgoing ? .bottomTrailing : .bottomLeading) {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(bubbleBackground)

            // 仅组内末条带尾巴，与 iMessage 一致
            if item.isGroupEnd {
                BubbleTail(isOutgoing: isOutgoing)
                    .fill(bubbleBackground)
                    .frame(width: 9, height: 16)
                    .offset(x: isOutgoing ? 5 : -5)
            }
        }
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

/// 气泡尾巴。只画伸出气泡主体的那一小块，不含主体本身。
struct BubbleTail: Shape {

    let isOutgoing: Bool

    func path(in rect: CGRect) -> Path {
        Path { path in
            if isOutgoing {
                // 自左上起，向右下兜一个弧，再收回左下
                path.move(to: CGPoint(x: rect.minX, y: rect.minY))
                path.addQuadCurve(
                    to: CGPoint(x: rect.maxX, y: rect.maxY),
                    control: CGPoint(x: rect.minX, y: rect.maxY * 0.72)
                )
                path.addQuadCurve(
                    to: CGPoint(x: rect.minX, y: rect.maxY),
                    control: CGPoint(x: rect.midX, y: rect.maxY)
                )
            } else {
                path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
                path.addQuadCurve(
                    to: CGPoint(x: rect.minX, y: rect.maxY),
                    control: CGPoint(x: rect.maxX, y: rect.maxY * 0.72)
                )
                path.addQuadCurve(
                    to: CGPoint(x: rect.maxX, y: rect.maxY),
                    control: CGPoint(x: rect.midX, y: rect.maxY)
                )
            }
            path.closeSubpath()
        }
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
