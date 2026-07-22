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
        // 含表情或含斜体时，都走流式路径：每个 token 独立渲染，斜体 token 单独倾斜。
        // 纯文字且无斜体时，走单 Text 路径（保留整段选择）。
        if hasInlineMedia || hasItalic {
            VStack(alignment: isOutgoing ? .trailing : .leading, spacing: 3) {
                ForEach(Array(splitLines(nodes).enumerated()), id: \.offset) { _, line in
                    FlowLayout {
                        ForEach(Array(flowItems(line).enumerated()), id: \.offset) { _, item in
                            itemView(item)
                        }
                    }
                }
            }
            .textSelection(.enabled)
        } else {
            build(nodes)
                .textSelection(.enabled)
        }
    }

    // MARK: 流式路径

    private enum FlowItem {
        case text(Text)
        case italicText(Text)
        case smiley(path: String, isLarge: Bool)
        case bmo(code: String)
    }

    @ViewBuilder
    private func itemView(_ item: FlowItem) -> some View {
        switch item {
        case .text(let text): text
        case .italicText(let text):
            text.transformEffect(CGAffineTransform(a: 1, b: 0, c: -0.25, d: 1, tx: 0, ty: 0))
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
            case .styled(.italic, let children):
                // 斜体子树：递归展开，文字部分逐 token 倾斜，其他样式正常
                items.append(contentsOf: italicFlowItems(children))
            default:
                // 其他样式/提及/链接等一般较短，整体作一个 token（内部不再细分换行）
                items.append(.text(Text(attributed(for: node))))
            }
        }
        return items
    }

    /// 斜体子树的流式项：文字逐 token 倾斜，嵌套样式递归处理。
    private func italicFlowItems(_ nodes: [BBInline]) -> [FlowItem] {
        var items: [FlowItem] = []
        for node in nodes {
            switch node {
            case .text(let string):
                for token in Self.tokenize(string) {
                    items.append(.italicText(Text(token)))
                }
            case .styled(.italic, let children):
                // 嵌套斜体：继续递归
                items.append(contentsOf: italicFlowItems(children))
            case .styled(let style, let children):
                // 斜体 + 其他样式（如 [i][b]文字[/b][/i]）：倾斜 + 保留样式
                var attr = attributed(children)
                switch style {
                case .bold: attr.inlinePresentationIntent = .stronglyEmphasized
                case .underline: attr.underlineStyle = .single
                case .strikethrough: attr.strikethroughStyle = .single
                case .italic: break  // 已在斜体上下文
                }
                items.append(.italicText(Text(attr)))
            case .smiley, .bmo, .lineBreak, .mask, .mention, .link, .hashtag, .mediaPlaceholder:
                // 非文字节点：正常渲染，不倾斜（或按业务需要倾斜链接等）
                items.append(.text(Text(attributed(for: node))))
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
        // ⚠️ **必须用 AttributedString 拼接**：`Text` 的 `+` 会创建 `ConcatenatedTextStorage`，
        // 丢弃每个子 `Text` 的修饰符（italic/bold 全部丢失）。`AttributedString` 的 `+` 保留所有属性。
        Text(attributed(nodes))
    }

    /// 递归构建 AttributedString，保留所有样式（粗体/斜体/下划线/删除线/链接/提及）。
    private func attributed(_ nodes: [BBInline]) -> AttributedString {
        nodes.reduce(into: AttributedString()) { $0.append(attributed(for: $1)) }
    }

    private func attributed(for node: BBInline) -> AttributedString {
        switch node {
        case .text(let string):
            return AttributedString(string)

        case .lineBreak:
            return AttributedString("\n")

        case .styled(let style, let children):
            var attr = attributed(children)
            // ⚠️ 粗体/下划线/删除线用 inlinePresentationIntent 或 AttributedString 属性。
            // 但 **italic 不用** —— 中文字体没有 italic 变体，系统渲染无效。
            // italic 的视觉效果改由 `ItalicShear` 修饰符在视图层做几何倾斜（见 body）。
            switch style {
            case .bold:
                attr.inlinePresentationIntent = .stronglyEmphasized
            case .underline:
                attr.underlineStyle = .single
            case .strikethrough:
                attr.strikethroughStyle = .single
            case .italic:
                break  // 由视图层 transformEffect 处理
            }
            return attr

        case .mask(let children):
            // ⚠️ 遮盖态与揭开态用**同一串真实文字**，只改前景/背景色 —— 字形不变，
            // 因此点击揭开/收起**不会重排**（旧版用块字符替换，宽度不同会重排）。
            var attr = AttributedString(plain(children))
            if revealSpoilers {
                attr.backgroundColor = .secondary.opacity(0.22)
            } else {
                attr.foregroundColor = .clear
                attr.backgroundColor = .secondary
            }
            return attr

        case .mention(let id, let name):
            var attr = AttributedString("@\(name)")
            attr.link = URL(string: "\(AppConfig.bgmHost.absoluteString)/user/\(id)")
            attr.foregroundColor = linkColor
            attr.font = .body.bold()
            return attr

        case .link(let url, let label):
            var attr = attributed(label)
            attr.link = AppConfig.mediaURL(url)
            attr.foregroundColor = linkColor
            attr.underlineStyle = .single
            return attr

        case .hashtag(let tag):
            var attr = AttributedString("#\(tag)")
            attr.foregroundColor = linkColor
            return attr

        case .mediaPlaceholder(let label, let url):
            var attr = AttributedString(label)
            attr.link = AppConfig.mediaURL(url)
            attr.foregroundColor = linkColor
            return attr

        case .smiley, .bmo:
            // 纯文本路径不含行内媒体（含则走流式路径）；兜底占空。
            return AttributedString("")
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

    /// 是否含斜体样式（决定是否需要应用倾斜变换）。
    private var hasItalic: Bool {
        func scan(_ nodes: [BBInline]) -> Bool {
            nodes.contains { node in
                switch node {
                case .styled(.italic, _): true
                case .styled(_, let c), .mask(let c), .link(_, let c): scan(c)
                default: false
                }
            }
        }
        return scan(nodes)
    }

    /// 含斜体时的逐节点渲染：非斜体走 AttributedString，斜体单独 Text + shear。
    private func italicAwareText(_ nodes: [BBInline]) -> some View {
        // 把节点切成「连续非斜体段」和「斜体段」，非斜体段合并成一个 Text，
        // 斜体段各自一个 Text 并应用 shear 变换。
        let segments = segmentByItalic(nodes)

        // 渲染：HStack 排列各段，斜体段加 shear
        return HStack(spacing: 0) {
            ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                if segment.isItalic {
                    Text(attributed(segment.nodes))
                        .transformEffect(CGAffineTransform(a: 1, b: 0, c: -0.25, d: 1, tx: 0, ty: 0))
                } else {
                    Text(attributed(segment.nodes))
                }
            }
        }
    }

    /// 按斜体边界切分段。
    private func segmentByItalic(_ nodes: [BBInline]) -> [(isItalic: Bool, nodes: [BBInline])] {
        var segments: [(isItalic: Bool, nodes: [BBInline])] = []
        var current: [BBInline] = []
        var currentItalic = false

        for node in nodes {
            let isItalic = if case .styled(.italic, _) = node { true } else { false }
            if isItalic == currentItalic {
                current.append(node)
            } else {
                if !current.isEmpty { segments.append((currentItalic, current)) }
                current = [node]
                currentItalic = isItalic
            }
        }
        if !current.isEmpty { segments.append((currentItalic, current)) }
        return segments
    }
}

/// 中文斜体：几何倾斜变换。
/// 中文字体没有 italic 变体，系统 `.italic()` 对 CJK 无效。
/// 用 shear 变换（c = -0.25 ≈ 14°）强制向右倾斜，这是中文排版中标准的「伪斜体」。
/// 通过 `italicShearEnabled` 环境值控制是否启用 —— 只当内容确实含 [i] 标签时才倾斜。
struct ItalicShear: ViewModifier {
    @Environment(\.italicShearEnabled) private var enabled

    func body(content: Content) -> some View {
        if enabled {
            content.transformEffect(CGAffineTransform(a: 1, b: 0, c: -0.25, d: 1, tx: 0, ty: 0))
        } else {
            content
        }
    }
}

private struct ItalicShearEnabledKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var italicShearEnabled: Bool {
        get { self[ItalicShearEnabledKey.self] }
        set { self[ItalicShearEnabledKey.self] = newValue }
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
