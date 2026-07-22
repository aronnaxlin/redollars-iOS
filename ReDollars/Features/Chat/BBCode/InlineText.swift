import SwiftUI

/// 一段行内内容的渲染。
///
/// 两条路径：
/// - **不含表情** → 单个 `Text`（整段可选择、按 `Text` 规则换行）。
/// - **含表情** → 逐行 `FlowLayout`：文字切成 token、表情是独立动图视图，二者混排。
///   这样 GIF 表情能真正播放、尺寸可控；代价是这类消息不支持整段文字选择（可接受）。
struct InlineText: View {

    let nodes: [BBInline]
    let isOutgoing: Bool
    /// 剧透是否已揭开（由所在气泡统一控制）。
    let revealSpoilers: Bool

    /// 表情行内高度。musume/blake 大表情比普通表情明显大。
    static let smallHeight: CGFloat = 22
    static let largeHeight: CGFloat = 58

    private var linkColor: Color { isOutgoing ? .white : .accentColor }

    /// 顶层是否含行内媒体（表情 / BMO）—— 决定走哪条渲染路径。
    private var hasInlineMedia: Bool {
        nodes.contains {
            switch $0 {
            case .smiley, .bmo: true
            default: false
            }
        }
    }

    var body: some View {
        if hasInlineMedia {
            VStack(alignment: isOutgoing ? .trailing : .leading, spacing: 3) {
                ForEach(Array(splitLines(nodes).enumerated()), id: \.offset) { _, line in
                    FlowLayout {
                        ForEach(Array(flowItems(line).enumerated()), id: \.offset) { _, item in
                            itemView(item)
                        }
                    }
                }
            }
        } else {
            build(nodes)
                .textSelection(.enabled)
        }
    }

    // MARK: 流式路径

    private enum FlowItem {
        case text(Text)
        case smiley(path: String, isLarge: Bool)
        case bmo(code: String)
    }

    @ViewBuilder
    private func itemView(_ item: FlowItem) -> some View {
        switch item {
        case .text(let text): text
        case .smiley(let path, let isLarge): InlineSmiley(path: path, isLarge: isLarge)
        case .bmo(let code): BmoImage(code: code)
        }
    }

    /// 顶层按换行切成多行。
    private func splitLines(_ nodes: [BBInline]) -> [[BBInline]] {
        var lines: [[BBInline]] = [[]]
        for node in nodes {
            if case .lineBreak = node {
                lines.append([])
            } else {
                lines[lines.count - 1].append(node)
            }
        }
        return lines
    }

    /// 一行内容 → 流式项：文字切 token（利于换行）、表情单列。
    private func flowItems(_ nodes: [BBInline]) -> [FlowItem] {
        var items: [FlowItem] = []
        for node in nodes {
            switch node {
            case .smiley(let path, let isLarge):
                items.append(.smiley(path: path, isLarge: isLarge))
            case .bmo(let code):
                items.append(.bmo(code: code))
            case .text(let string):
                for token in Self.tokenize(string) {
                    items.append(.text(Text(token)))
                }
            default:
                // 样式/提及/链接等一般较短，整体作一个 token（内部不再细分换行）
                items.append(.text(text(for: node)))
            }
        }
        return items
    }

    /// 切词：CJK 逐字成 token（无空格也能换行），拉丁按空白成词。
    private static func tokenize(_ string: String) -> [String] {
        var tokens: [String] = []
        var buffer = ""
        for char in string {
            if isCJK(char) {
                if !buffer.isEmpty { tokens.append(buffer); buffer = "" }
                tokens.append(String(char))
            } else {
                buffer.append(char)
                if char == " " { tokens.append(buffer); buffer = "" }
            }
        }
        if !buffer.isEmpty { tokens.append(buffer) }
        return tokens
    }

    private static func isCJK(_ char: Character) -> Bool {
        char.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value)      // 汉字
                || (0x3040...0x30FF).contains(scalar.value)   // 假名
                || (0xFF00...0xFFEF).contains(scalar.value)   // 全角
        }
    }

    // MARK: 纯文本路径（单 Text）

    private func build(_ nodes: [BBInline]) -> Text {
        nodes.reduce(Text("")) { $0 + text(for: $1) }
    }

    private func text(for node: BBInline) -> Text {
        switch node {
        case .text(let string):
            return Text(string)

        case .lineBreak:
            return Text("\n")

        case .styled(let style, let children):
            let inner = build(children)
            switch style {
            case .bold: return inner.bold()
            case .italic: return inner.italic()
            case .underline: return inner.underline()
            case .strikethrough: return inner.strikethrough()
            }

        case .mask(let children):
            // ⚠️ 遮盖态与揭开态用**同一串真实文字**，只改前景/背景色 —— 字形不变，
            // 因此点击揭开/收起**不会重排**（旧版用块字符替换，宽度不同会重排）。
            var attr = AttributedString(plain(children))
            if revealSpoilers {
                // 揭开态：淡背景暗示「这曾是剧透」，前景恢复正常
                attr.backgroundColor = .secondary.opacity(0.22)
            } else {
                // 遮盖态：前景透明藏字，深色块盖住；宽度=真实文字，不动排版
                attr.foregroundColor = .clear
                attr.backgroundColor = .secondary
            }
            return Text(attr)

        case .mention(let id, let name):
            var attr = AttributedString("@\(name)")
            attr.link = URL(string: "\(AppConfig.bgmHost.absoluteString)/user/\(id)")
            attr.foregroundColor = linkColor
            attr.font = .body.bold()
            return Text(attr)

        case .link(let url, let label):
            var attr = AttributedString(plain(label))
            attr.link = AppConfig.mediaURL(url)
            attr.foregroundColor = linkColor
            attr.underlineStyle = .single
            return Text(attr)

        case .hashtag(let tag):
            return Text("#\(tag)").foregroundColor(linkColor)

        case .mediaPlaceholder(let label, let url):
            var attr = AttributedString(label)
            attr.link = AppConfig.mediaURL(url)
            attr.foregroundColor = linkColor
            return Text(attr)

        case .smiley, .bmo:
            // 纯文本路径不含行内媒体（含则走流式路径）；兜底占空。
            return Text("")
        }
    }

    private func plain(_ nodes: [BBInline]) -> String {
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
}

/// 行内表情（动图）。加载完成前占等宽空位，避免行高跳动。
struct InlineSmiley: View {

    let path: String
    let isLarge: Bool

    @State private var image: UIImage?

    private var height: CGFloat { isLarge ? InlineText.largeHeight : InlineText.smallHeight }
    private var aspect: CGFloat {
        guard let image, image.size.height > 0 else { return 1 }
        return image.size.width / image.size.height
    }

    var body: some View {
        Group {
            if let image {
                AnimatedImageView(image: image, contentMode: .scaleAspectFit)
                    .frame(width: height * aspect, height: height)
            } else {
                Color.clear.frame(width: height, height: height)
            }
        }
        // 表情与相邻文字之间的留白（FlowLayout 间距已归 0，靠这里给表情呼吸位）。
        .padding(.horizontal, 1.5)
        .task(id: path) {
            guard let url = AppConfig.mediaURL(path) else { return }
            image = await ImageLoader.shared.image(for: url)
        }
    }
}
