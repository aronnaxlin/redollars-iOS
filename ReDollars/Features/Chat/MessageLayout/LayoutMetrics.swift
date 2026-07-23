import UIKit

/// 消息行布局的**全部常量与字体**，单一事实源。
///
/// 数值逐项照抄原 SwiftUI 渲染（`MessageBubble.swift` / `MessageContent.swift` /
/// `InlineText.swift`），保证 UIKit 化后观感不变。改动排版先改这里，不要在
/// 布局引擎里散落魔数。
///
/// 字体取 `preferredFont` 的**当前**度量 —— 动态字体变化时上层清空布局缓存
/// 重建 `LayoutMetrics`（见 InvertedMessageList 的 trait 监听）。
struct LayoutMetrics {

    // MARK: 行级

    /// 行水平内边距（`.padding(.horizontal, 12)`）。
    let rowHPad: CGFloat = 12
    /// 组首上留白 / 组内上留白（`.padding(.top, isGroupStart ? 8 : 3)`）。
    let groupTopPad: CGFloat = 8
    let innerTopPad: CGFloat = 3
    /// 头像尺寸与头像↔气泡列间距（HStack spacing 8）。
    let avatarSize: CGFloat = 30
    let avatarSpacing: CGFloat = 8
    /// 对侧最小留白（`Spacer(minLength: 60)`）。
    let minTrailingSpace: CGFloat = 60

    // MARK: 气泡列（昵称/气泡/反应/已编辑/失败 的竖排）

    /// 列内竖排间距（VStack spacing 2）。
    let columnSpacing: CGFloat = 2
    /// 昵称相对气泡的左缩进（`.padding(.leading, 11)`）。
    let nicknameLeadPad: CGFloat = 11

    // MARK: 气泡

    /// 气泡竖直内边距（`.padding(.vertical, 7)`）。
    let bubbleVPad: CGFloat = 7
    /// 气泡水平内边距：有尾时尾侧多留 5（形状内缩补偿），无尾对称 14。
    /// 照抄 `MessageBubble.leadingPad/trailingPad`。
    func bubbleLeadingPad(isOutgoing: Bool, hasTail: Bool) -> CGFloat {
        guard hasTail else { return 14 }
        return isOutgoing ? 12 : 17
    }
    func bubbleTrailingPad(isOutgoing: Bool, hasTail: Bool) -> CGFloat {
        guard hasTail else { return 14 }
        return isOutgoing ? 17 : 12
    }

    // MARK: 内容块

    /// 气泡内「回复预览 ↔ 正文」间距（VStack spacing 5）。
    let innerSpacing: CGFloat = 5
    /// 正文各块之间的间距（MessageContent VStack spacing 6）。
    let blockSpacing: CGFloat = 6
    /// 单图上限（`MessageImage` maxWidth 260 / maxHeight 320）与圆角。
    let imageMaxWidth: CGFloat = 260
    let imageMaxHeight: CGFloat = 320
    let imageCorner: CGFloat = 14
    /// 未知尺寸时的占位（`MessageImage.displaySize` 占位分支）。
    let imagePlaceholder = CGSize(width: 200, height: 150)
    /// 网格：2 张两列 118，≥3 张三列 78，间距 4（`MediaGrid`）。
    let gridSpacing: CGFloat = 4
    func gridCell(count: Int) -> (columns: Int, side: CGFloat) {
        count == 2 ? (2, 118) : (3, 78)
    }

    // MARK: 表情（InlineText small/large）

    let smileySmallHeight: CGFloat = 22
    let smileyLargeHeight: CGFloat = 58
    /// 表情与相邻文字的呼吸位（原 `.padding(.horizontal, 1.5)`）。
    let smileyHPad: CGFloat = 1.5

    // MARK: 反应条（ReactionBar / ReactionChip）

    let reactionTopPad: CGFloat = 4
    let reactionFlowSpacing: CGFloat = 6
    let reactionChipHPad: CGFloat = 8
    let reactionChipVPad: CGFloat = 4
    let reactionChipCorner: CGFloat = 12
    let reactionEmojiSide: CGFloat = 18
    let reactionAvatarSide: CGFloat = 16
    let reactionInnerSpacing: CGFloat = 4
    let reactionMaxAvatars = 3

    // MARK: 回复预览（ReplyHeader）

    let replyBarWidth: CGFloat = 2
    let replySpacing: CGFloat = 7
    let replyThumbSide: CGFloat = 30
    let replyThumbCorner: CGFloat = 4
    let replyTextSpacing: CGFloat = 1

    // MARK: 引用块（QuoteBlock）

    let quoteBarWidth: CGFloat = 3
    let quoteBarSpacing: CGFloat = 8
    let quotePad: CGFloat = 8
    let quoteCorner: CGFloat = 8
    let quoteInnerSpacing: CGFloat = 4

    // MARK: 音频 / 文件 / 代码 卡片

    let cardHPad: CGFloat = 14
    let cardVPad: CGFloat = 8
    let audioIconSide: CGFloat = 24
    let cardInnerSpacing: CGFloat = 8
    let fileIconSide: CGFloat = 20
    let fileCorner: CGFloat = 10
    let codePad: CGFloat = 10
    let codeCorner: CGFloat = 10

    // MARK: 视频卡片

    let videoAspect: CGFloat = 16.0 / 9.0

    // MARK: 分隔行

    /// 时间分隔条竖直留白（`.padding(.vertical, 10)`）。
    let separatorVPad: CGFloat = 10
    /// 未读分隔线竖直/水平留白（`.padding(.vertical, 8)` / `.padding(.horizontal, 20)`）。
    let dividerVPad: CGFloat = 8
    let dividerHPad: CGFloat = 20
    let dividerLineSpacing: CGFloat = 8

    // MARK: 字体（取当前动态字体度量；变化时重建本结构）

    let body = UIFont.preferredFont(forTextStyle: .body)
    let bodyBold: UIFont = {
        let base = UIFont.preferredFont(forTextStyle: .body)
        return UIFont.systemFont(ofSize: base.pointSize, weight: .bold)
    }()
    let subheadline = UIFont.preferredFont(forTextStyle: .subheadline)
    let footnote = UIFont.preferredFont(forTextStyle: .footnote)
    let caption = UIFont.preferredFont(forTextStyle: .caption1)
    let caption2 = UIFont.preferredFont(forTextStyle: .caption2)
    let caption2Semibold: UIFont = {
        let base = UIFont.preferredFont(forTextStyle: .caption2)
        return UIFont.systemFont(ofSize: base.pointSize, weight: .semibold)
    }()
    let caption2Bold: UIFont = {
        let base = UIFont.preferredFont(forTextStyle: .caption2)
        return UIFont.systemFont(ofSize: base.pointSize, weight: .bold)
    }()
    let codeMono: UIFont = {
        let base = UIFont.preferredFont(forTextStyle: .footnote)
        return UIFont.monospacedSystemFont(ofSize: base.pointSize, weight: .regular)
    }()

    /// 气泡列的最大宽（正文/媒体都受限于它）。
    func maxBubbleWidth(totalWidth: CGFloat, isOutgoing: Bool) -> CGFloat {
        var w = totalWidth - rowHPad * 2 - minTrailingSpace
        if !isOutgoing { w -= avatarSize + avatarSpacing }
        return max(60, w)
    }
}

extension UIColor {
    /// 解析后端下发的 `#rrggbb`（与 SwiftUI `Color(hex:)` 同口径）。
    convenience init?(hexRGB: String) {
        var trimmed = hexRGB.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("#") { trimmed.removeFirst() }
        guard trimmed.count == 6, let value = UInt32(trimmed, radix: 16) else { return nil }
        self.init(
            red: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }
}
