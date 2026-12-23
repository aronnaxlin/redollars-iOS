import UIKit

/// `[BBInline]` → `NSAttributedString`（TextKit 渲染路径）。
///
/// 替代原 SwiftUI `InlineText` 的两条路径（单 Text / FlowLayout 逐 token）：
/// **整段编译成一个 attributed string**，换行/CJK 断字交给 TextKit 原生处理，
/// 行内表情用 `NSTextAttachment`（尺寸定死 → 异步加载不改行高）。
///
/// ⚠️ 测高与渲染的一致性由 `TextMeasure` 保证：二者用**完全相同**的
/// NSTextStorage/NSLayoutManager/NSTextContainer 配置（lineFragmentPadding=0）。
extension NSAttributedString.Key {
    /// 点击目标（URL）。**不用系统 `.link`** —— TextKit 对 .link 有默认外观干预
    ///（蓝色），在己方蓝气泡上犯冲且不受 foregroundColor 控制；自定义 key 只承载
    /// 命中目标，颜色完全由构建时的属性决定。TextKitView.url(at:) 按此 key 命中。
    static let chatLink = NSAttributedString.Key("chatLink")
    /// 提及命中目标（uid，`NSNumber`）。点它开资料卡，不再跳 bgm 网页。
    static let chatMention = NSAttributedString.Key("chatMention")
}

enum AttributedBuilder {

    struct Style {
        let font: UIFont
        let textColor: UIColor
        let linkColor: UIColor
        let metrics: LayoutMetrics
        /// 剧透遮罩是否已揭开（只影响颜色，不影响字形/尺寸）。
        let spoilerRevealed: Bool
    }

    /// 消息正文段落样式。
    static func paragraphStyle(metrics: LayoutMetrics, spoilerRevealed: Bool) -> Style {
        Style(
            font: metrics.body,
            textColor: .label,
            linkColor: .tintColor,
            metrics: metrics,
            spoilerRevealed: spoilerRevealed
        )
    }

    /// 引用块内段落样式（subheadline + secondary，对照 `QuoteBlock.inner`）。
    static func quoteStyle(metrics: LayoutMetrics) -> Style {
        Style(
            font: metrics.subheadline,
            textColor: .secondaryLabel,
            linkColor: .tintColor,
            metrics: metrics,
            spoilerRevealed: true
        )
    }

    static func build(_ nodes: [BBInline], style: Style) -> NSAttributedString {
        let result = NSMutableAttributedString()
        append(nodes, to: result, style: style, inherited: [:])
        return result
    }

    // MARK: - 递归拼接

    private typealias Attrs = [NSAttributedString.Key: Any]

    private static func append(
        _ nodes: [BBInline],
        to out: NSMutableAttributedString,
        style: Style,
        inherited: Attrs
    ) {
        for node in nodes {
            switch node {
            case .text(let string):
                out.append(NSAttributedString(string: string, attributes: base(style).merging(inherited) { _, new in new }))

            case .lineBreak:
                out.append(NSAttributedString(string: "\n", attributes: base(style)))

            case .styled(let bbStyle, let children):
                var attrs = inherited
                switch bbStyle {
                case .bold:
                    attrs[.font] = style.metrics.bodyBold
                case .italic:
                    // CJK 无斜体变体：obliqueness 伪斜体（替代原几何 shear，TextKit 原生支持）。
                    attrs[.obliqueness] = 0.2
                case .underline:
                    attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                case .strikethrough:
                    attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                }
                append(children, to: out, style: style, inherited: attrs)

            case .mask(let children):
                // 遮盖态与揭开态用**同一串真实文字**，只改前景/背景色 —— 字形不变，
                // 点击揭开不重排（照抄原 `InlineText.attributed(for: .mask)`）。
                var attrs = base(style).merging(inherited) { _, new in new }
                if style.spoilerRevealed {
                    attrs[.backgroundColor] = UIColor.secondaryLabel.withAlphaComponent(0.22)
                } else {
                    attrs[.foregroundColor] = UIColor.clear
                    attrs[.backgroundColor] = UIColor.secondaryLabel
                }
                out.append(NSAttributedString(string: plain(children), attributes: attrs))

            case .mention(let id, let name):
                var attrs = base(style)
                attrs[.font] = style.metrics.bodyBold
                attrs[.foregroundColor] = style.linkColor
                // 点提及开资料卡（uid 承载在 .chatMention），不再跳 bgm 网页。
                if let uid = Int64(id) {
                    attrs[.chatMention] = NSNumber(value: uid)
                }
                out.append(NSAttributedString(string: "@\(name)", attributes: attrs))

            case .link(let url, let label):
                var attrs = base(style)
                attrs[.foregroundColor] = style.linkColor
                attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                if let resolved = AppConfig.mediaURL(url) { attrs[.chatLink] = resolved }
                out.append(NSAttributedString(string: plain(label), attributes: attrs))

            case .hashtag(let tag):
                var attrs = base(style)
                attrs[.foregroundColor] = style.linkColor
                out.append(NSAttributedString(string: "#\(tag)", attributes: attrs))

            case .mediaPlaceholder(let label, let url):
                var attrs = base(style)
                attrs[.foregroundColor] = style.linkColor
                if let resolved = AppConfig.mediaURL(url) { attrs[.chatLink] = resolved }
                out.append(NSAttributedString(string: label, attributes: attrs))

            case .smiley(let path, let isLarge):
                out.append(attachment(
                    source: .smiley(path: path),
                    height: isLarge ? style.metrics.smileyLargeHeight : style.metrics.smileySmallHeight,
                    style: style))

            case .bmo(let code):
                out.append(attachment(
                    source: .bmo(code: code),
                    height: style.metrics.smileySmallHeight,
                    style: style))
            }
        }
    }

    private static func base(_ style: Style) -> Attrs {
        [.font: style.font, .foregroundColor: style.textColor]
    }

    /// 表情 attachment：**尺寸在构建时定死**（宽 = 高 × 已知宽高比，未知按 1:1）。
    /// 加载完只换图不改 bounds → 行高恒定。宽高比首次学到会经
    /// `ImageNaturalSizeCache.record` 发通知 → 该行定点重排一次。
    private static func attachment(source: SmileyAttachment.Source, height: CGFloat, style: Style) -> NSAttributedString {
        let aspect: CGFloat
        switch source {
        case .smiley(let path):
            if let size = MainActor.assumeIsolated({ ImageNaturalSizeCache.size(for: path) }),
               size.height > 0 {
                aspect = size.width / size.height
            } else {
                aspect = 1
            }
        case .bmo:
            aspect = 1   // BMO 恒 63×63 方图
        }
        let att = SmileyAttachment(source: source, displaySize: CGSize(width: height * aspect, height: height))
        // ⚠️ 必须塞一张**透明占位图**：空 image 的 NSTextAttachment 会被 TextKit 画成
        // 「缺失附件」占位符（一个 📄 灰框），露在动图叠加视图的透明边缘后面（真机实测）。
        // 透明图只占 bounds、什么都不画；真正的动图由 TextKitView 的叠加 UIImageView 播放。
        att.image = SmileyAttachment.clearPlaceholder
        // 底部与文字基线下缘对齐（descender），行高由 TextKit 自动撑到容纳 attachment。
        att.bounds = CGRect(x: 0, y: style.font.descender, width: att.displaySize.width, height: att.displaySize.height)
        let piece = NSMutableAttributedString()
        // 左右呼吸位：细空格 + kern 代替原 padding(.horizontal, 1.5)。
        piece.append(NSAttributedString(attachment: att))
        piece.addAttributes([.font: style.font], range: NSRange(location: 0, length: piece.length))
        return piece
    }

    /// 纯文字化（mask/链接标签用）。
    static func plain(_ nodes: [BBInline]) -> String {
        nodes.map { node in
            switch node {
            case .text(let s): return s
            case .lineBreak: return "\n"
            case .styled(_, let c), .mask(let c), .link(_, let c): return plain(c)
            case .mention(_, let name): return "@\(name)"
            case .hashtag(let tag): return "#\(tag)"
            case .mediaPlaceholder(let label, _): return label
            case .smiley, .bmo: return ""
            }
        }.joined()
    }

    /// 段落序列是否含 `[mask]`（决定整条消息挂不挂「点击揭开」，照抄 `MessageContent.containsMask`）。
    static func containsMask(_ blocks: [BBBlock]) -> Bool {
        blocks.contains { block in
            if case .paragraph(let nodes) = block { return nodesHaveMask(nodes) }
            return false
        }
    }

    private static func nodesHaveMask(_ nodes: [BBInline]) -> Bool {
        nodes.contains { node in
            switch node {
            case .mask: return true
            case .styled(_, let children), .link(_, let children): return nodesHaveMask(children)
            default: return false
            }
        }
    }
}

/// 行内表情 attachment：持来源（表情路径 / BMO 代码）与定死的显示尺寸。
/// 图片由 `TextKitView` 异步加载后填入（只换图不换 bounds）。
final class SmileyAttachment: NSTextAttachment {

    enum Source {
        case smiley(path: String)
        case bmo(code: String)
    }

    let source: Source
    let displaySize: CGSize

    /// 1×1 透明占位图：让空 attachment 不画「缺失附件」的 📄 占位符（真实动图走叠加视图）。
    static let clearPlaceholder: UIImage = {
        UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }
            .withRenderingMode(.alwaysOriginal)
    }()

    init(source: Source, displaySize: CGSize) {
        self.source = source
        self.displaySize = displaySize
        super.init(data: nil, ofType: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("unavailable") }
}

/// 文本测量：与 `TextKitView` **完全同配置**的 TextKit1 栈。
/// 「测高 == 渲染」的唯一保证就是这里和视图侧共用 `makeStack()`，改动必须走这一处。
enum TextMeasure {

    struct Stack {
        let storage: NSTextStorage
        let layoutManager: NSLayoutManager
        let container: NSTextContainer
    }

    /// 与 `TextKitView` 共用的 TextKit1 栈。
    ///
    /// ⚠️ 必须先建空 `NSTextStorage`、挂上 layout manager，再写入 attributed string。
    /// 若先 `NSTextStorage(attributedString:)` 再挂 manager，CJK 正文会按更矮的行高测出来，
    /// 而 `TextKitView` 仍按较高行高绘制 —— 长消息末行会被气泡裁掉。
    static func makeStack() -> Stack {
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        layoutManager.usesFontLeading = false
        let container = NSTextContainer()
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = 0
        container.lineBreakMode = .byWordWrapping
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        return Stack(storage: storage, layoutManager: layoutManager, container: container)
    }

    /// 在 `maxWidth` 约束下排版，返回实际使用尺寸（向上取整）。
    static func size(_ attributed: NSAttributedString, maxWidth: CGFloat) -> CGSize {
        let stack = makeStack()
        stack.container.size = CGSize(width: maxWidth, height: .greatestFiniteMagnitude)
        stack.storage.setAttributedString(attributed)
        stack.layoutManager.ensureLayout(for: stack.container)
        let used = stack.layoutManager.usedRect(for: stack.container)
        // ⚠️ 高度取 `usedRect`、字形实包围盒、以及逐行片段底的较大者：
        // `usedRect` 是行片段的并集，某些字体最后一行的**下伸部（descender）会溢出行片段**，
        // 只按 usedRect 高会把最后一行裁掉一点点（真机实测）。boundingRect 含真实字形范围。
        let glyphRange = stack.layoutManager.glyphRange(for: stack.container)
        let bounds = stack.layoutManager.boundingRect(forGlyphRange: glyphRange, in: stack.container)
        var fragmentBottom: CGFloat = 0
        stack.layoutManager.enumerateLineFragments(forGlyphRange: glyphRange) { lineRect, usedRect, _, _, _ in
            fragmentBottom = max(fragmentBottom, lineRect.maxY, usedRect.maxY)
        }
        let height = max(used.maxY, bounds.maxY, fragmentBottom)
        return CGSize(width: ceil(max(used.width, bounds.maxX)), height: ceil(height))
    }

    /// 单行/不限宽测量（代码块横向滚动内容）。
    static func unboundedSize(_ attributed: NSAttributedString) -> CGSize {
        size(attributed, maxWidth: .greatestFiniteMagnitude)
    }
}
