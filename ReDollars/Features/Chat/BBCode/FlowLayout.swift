import SwiftUI

/// 简单的自动换行流式布局：子视图从左到右排，放不下就换行。
///
/// 用于把「文字片段 + 动图表情」混排 —— 表情是真正的视图（可播放 GIF、可精确定尺寸），
/// 不再塞进 `Text`。纯文字消息仍走单个 `Text`（保留整段选择），只有含表情时才用本布局。
struct FlowLayout: Layout {

    /// ⚠️ 默认 **0**：文字被切成 token（CJK 逐字、拉丁按词且 token 自带尾空格），
    /// 若给非零间距，逐字 token 之间会平白多出空隙 —— 表现为「有表情时字间距变宽」。
    /// 表情/BMO 自己带水平内边距与文字留白，不靠这里。
    var spacing: CGFloat = 0
    /// 行内垂直对齐：表情比文字高时，让文字底部与表情底部大致对齐。
    var lineSpacing: CGFloat = 3

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var rows = layoutRows(subviews: subviews, maxWidth: maxWidth)
        let height = rows.reduce(0) { $0 + $1.height } + CGFloat(max(rows.count - 1, 0)) * lineSpacing
        let width = rows.map(\.width).max() ?? 0
        rows.removeAll()
        return CGSize(width: min(width, maxWidth), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        let rows = layoutRows(subviews: subviews, maxWidth: bounds.width)
        var y = bounds.minY
        for row in rows {
            var x = bounds.minX
            for item in row.items {
                let size = subviews[item.index].sizeThatFits(.unspecified)
                // 行内底部对齐
                let itemY = y + (row.height - size.height)
                subviews[item.index].place(
                    at: CGPoint(x: x, y: itemY),
                    proposal: ProposedViewSize(size)
                )
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    // MARK: 内部

    private struct Row {
        var items: [(index: Int, width: CGFloat)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func layoutRows(subviews: Subviews, maxWidth: CGFloat) -> [Row] {
        var rows: [Row] = []
        var current = Row()

        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = current.items.isEmpty ? size.width : current.width + spacing + size.width
            if needed > maxWidth, !current.items.isEmpty {
                rows.append(current)
                current = Row()
                current.items.append((index, size.width))
                current.width = size.width
                current.height = size.height
            } else {
                if !current.items.isEmpty { current.width += spacing }
                current.items.append((index, size.width))
                current.width += size.width
                current.height = max(current.height, size.height)
            }
        }
        if !current.items.isEmpty { rows.append(current) }
        return rows
    }
}
