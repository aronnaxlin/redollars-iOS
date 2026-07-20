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
        .padding(.top, item.isGroupStart ? 6 : 1)
    }

    // MARK: - 组件

    @ViewBuilder
    private var avatarSlot: some View {
        // 仅组内首条显示头像；其余留同宽空位保持对齐
        if item.isGroupStart {
            AsyncImage(url: message.avatarURL) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Circle().fill(.quaternary)
            }
            .frame(width: 30, height: 30)
            .clipShape(.circle)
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
            .background(bubbleBackground)
            .clipShape(BubbleShape(isOutgoing: isOutgoing, hasTail: item.isGroupEnd))
            .textSelection(.enabled)
    }

    private var bubbleBackground: some ShapeStyle {
        isOutgoing ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.fill.tertiary)
    }

    /// 昵称用发送者的专属色；解析失败退回次要色
    private var nicknameColor: Color {
        guard let hex = message.color, let parsed = Color(hex: hex) else {
            return .secondary
        }
        return parsed
    }
}

/// 带尾巴的气泡形状。组内末条才有尾巴，与 iMessage 一致。
struct BubbleShape: Shape {

    let isOutgoing: Bool
    let hasTail: Bool

    private let radius: CGFloat = 17
    private let tailSize: CGFloat = 6

    func path(in rect: CGRect) -> Path {
        var path = Path(roundedRect: rect, cornerRadius: radius)
        guard hasTail else { return path }

        // 在贴边的下角补一个小三角，形成尾巴
        let tail = Path { builder in
            let baseY = rect.maxY
            if isOutgoing {
                builder.move(to: CGPoint(x: rect.maxX - radius, y: baseY))
                builder.addQuadCurve(
                    to: CGPoint(x: rect.maxX + tailSize, y: baseY),
                    control: CGPoint(x: rect.maxX, y: baseY)
                )
                builder.addQuadCurve(
                    to: CGPoint(x: rect.maxX - tailSize, y: baseY - tailSize * 1.6),
                    control: CGPoint(x: rect.maxX - tailSize * 0.4, y: baseY - tailSize * 0.6)
                )
            } else {
                builder.move(to: CGPoint(x: rect.minX + radius, y: baseY))
                builder.addQuadCurve(
                    to: CGPoint(x: rect.minX - tailSize, y: baseY),
                    control: CGPoint(x: rect.minX, y: baseY)
                )
                builder.addQuadCurve(
                    to: CGPoint(x: rect.minX + tailSize, y: baseY - tailSize * 1.6),
                    control: CGPoint(x: rect.minX + tailSize * 0.4, y: baseY - tailSize * 0.6)
                )
            }
            builder.closeSubpath()
        }
        path.addPath(tail)
        return path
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
