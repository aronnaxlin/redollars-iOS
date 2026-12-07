import UIKit

// MARK: - 布局产物（display list）

/// 一行消息的**完整几何**：总高 + 平铺的元素列表（每个元素一个 frame + 渲染载荷）。
///
/// ⚠️ 这是「刚体滚动」的根：`heightForRowAt` 返回 `height`，cell 按 `elements`
/// 逐个摆放 —— **测高与摆位出自同一次计算**，天然一致、不可能截断；
/// 行高显示前已定、滚动中永不重测 —— 对照 refs/telegram-ios 的 asyncLayout 两段式。
struct MessageLayout {
    let height: CGFloat
    let elements: [LayoutElement]
    /// 本行布局依赖但**尺寸尚未知**的媒体键（图片 URL / 表情路径的归一键）。
    /// `ImageNaturalSizeCache` 学到这些键的真实尺寸后，本行需要定点重排一次。
    let pendingMediaKeys: Set<String>
    /// 非 nil = 消息含 [mask] 剧透（文字或遮罩图），点击气泡任意处切换揭开。
    var spoilerRevealKey: String? = nil
}

/// 一个可渲染元素：frame（cell 内容坐标系）+ 类型载荷。
struct LayoutElement {
    var frame: CGRect
    let kind: Kind

    enum Kind {
        /// 气泡背景（`MessageBubbleShape` 路径）。`dimmed` = 乐观发送中降不透明度。
        case bubble(isOutgoing: Bool, hasTail: Bool, deleted: Bool, dimmed: Bool)
        /// TextKit 文本块（正文/引用内文/墓碑）。
        case text(TextBlockLayout)
        /// 头像（组末）。
        case avatar(url: URL?, uid: Int64)
        /// 昵称 / 已编辑 / 时间分隔 / 失败原因等纯标签。
        case label(NSAttributedString)
        /// 单图（含网格格子）。
        case image(ImageElement)
        /// 遮罩图的覆盖层（frame 同图片；`revealKey` = item.id，点击揭开）。
        case imageMask(revealKey: String)
        /// 视频卡片（16:9，自绘图标文案）。
        case video(urlString: String)
        /// 音频卡片（自持播放器）。
        case audio(urlString: String)
        /// 文件卡片。
        case fileCard(urlString: String, name: String)
        /// 代码块（横向滚动）。
        case code(CodeElement)
        /// 引用块背景 / 竖条。
        case quoteBackground
        case quoteBar
        /// 回复预览：竖条 / 缩略图 / 整块点击区。
        case replyBar(color: UIColor)
        case replyThumb(URL?)
        case replyTapArea(targetID: Int64?)
        /// 反应芯片。
        case reactionChip(ReactionChipElement)
        /// 失败行的两个按钮。
        case failureRetry(tempID: String, text: NSAttributedString)
        case failureDiscard(tempID: String, text: NSAttributedString)
        /// 未读分隔线的左右细线。
        case dividerLine
    }
}

/// 文本块：attributed + 测量时的容器宽（**视图必须用同一容器宽**，否则断行不同）。
struct TextBlockLayout {
    let attributed: NSAttributedString
    let containerWidth: CGFloat
    let size: CGSize
}

struct ImageElement {
    let urlString: String
    /// scaleAspectFill 裁进方格（网格）还是按比例（单图）。
    let square: Bool
    let cornerRadius: CGFloat
}

struct CodeElement {
    let attributed: NSAttributedString
    /// 不限宽排版的内容尺寸（横向滚动的 contentSize）。
    let contentSize: CGSize
}

struct ReactionChipElement {
    struct Reactor {
        let uid: Int64
        let name: String
    }

    let messageId: Int64
    let emoji: String
    /// bgm 表情图 URL（nil = Unicode emoji 直接文字显示）。
    let emojiURL: URL?
    let emojiWidth: CGFloat
    let avatarURLs: [URL?]
    /// Reactors beyond the avatars shown; empty when everyone has an avatar on the chip.
    let extraTitle: String
    let font: UIFont
    let reactors: [Reactor]
    let isMine: Bool
    let emojiSide: CGFloat
    let avatarSide: CGFloat
    let horizontalPadding: CGFloat
    let spacing: CGFloat

    /// The emoji and avatars drawn as one image, so the chip stays a single system button.
    var badgeSize: CGSize {
        CGSize(width: emojiWidth + CGFloat(avatarURLs.count) * (spacing + avatarSide), height: emojiSide)
    }
}

// MARK: - 引擎输入

struct MessageLayoutInput {
    let item: MessageGrouping.Item
    let width: CGFloat
    let metrics: LayoutMetrics
    /// 本条消息的剧透/遮罩是否已揭开（消息级开关，含 [mask] 文字与遮罩图）。
    let spoilerRevealed: Bool
    let outboxState: OutboxEntry.State?
    let currentUID: Int64?
}

// MARK: - 引擎

/// 布局引擎：`(item, width, 环境) → MessageLayout`。纯计算、主线程（读 `ImageNaturalSizeCache`）。
@MainActor
enum MessageLayoutEngine {

    static func build(_ input: MessageLayoutInput) -> MessageLayout {
        switch input.item.kind {
        case .timeSeparator(let date):
            return buildTimeSeparator(date: date, input: input)
        case .unreadDivider:
            return buildUnreadDivider(input: input)
        case .message(let message):
            return buildMessage(message, input: input)
        }
    }

    // MARK: 分隔行

    private static func buildTimeSeparator(date: Date, input: MessageLayoutInput) -> MessageLayout {
        let m = input.metrics
        let attr = NSAttributedString(
            string: TimeSeparatorFormat.label(for: date),
            attributes: [.font: m.caption2, .foregroundColor: UIColor.secondaryLabel])
        let size = TextMeasure.size(attr, maxWidth: input.width - 40)
        let height = size.height + m.separatorVPad * 2
        let frame = CGRect(
            x: (input.width - size.width) / 2, y: m.separatorVPad,
            width: size.width, height: size.height)
        return MessageLayout(height: height, elements: [LayoutElement(frame: frame, kind: .label(attr))],
                             pendingMediaKeys: [])
    }

    private static func buildUnreadDivider(input: MessageLayoutInput) -> MessageLayout {
        let m = input.metrics
        let attr = NSAttributedString(
            string: "以下是新消息",
            attributes: [.font: m.caption2, .foregroundColor: UIColor.secondaryLabel])
        let size = TextMeasure.size(attr, maxWidth: input.width - m.dividerHPad * 2)
        let height = size.height + m.dividerVPad * 2
        let midY = height / 2
        let labelX = (input.width - size.width) / 2
        let lineY = midY - 0.5
        let leftLine = CGRect(x: m.dividerHPad, y: lineY,
                              width: labelX - m.dividerLineSpacing - m.dividerHPad, height: 1)
        let rightLine = CGRect(x: labelX + size.width + m.dividerLineSpacing, y: lineY,
                               width: input.width - m.dividerHPad - (labelX + size.width + m.dividerLineSpacing), height: 1)
        return MessageLayout(
            height: height,
            elements: [
                LayoutElement(frame: leftLine, kind: .dividerLine),
                LayoutElement(frame: rightLine, kind: .dividerLine),
                LayoutElement(frame: CGRect(x: labelX, y: (height - size.height) / 2,
                                            width: size.width, height: size.height), kind: .label(attr)),
            ],
            pendingMediaKeys: [])
    }

    // MARK: 消息行

    /// 竖排「片」：气泡列里的一段（昵称/气泡/反应条/已编辑/失败行）。
    /// `elements` 的 frame 以片自身左上角为原点，最后统一平移。
    private struct Piece {
        var size: CGSize
        var elements: [LayoutElement]
    }

    private static func buildMessage(_ message: MessageDTO, input: MessageLayoutInput) -> MessageLayout {
        let m = input.metrics
        let item = input.item
        let isOut = item.isOutgoing
        let maxBubbleW = m.maxBubbleWidth(totalWidth: input.width, isOutgoing: isOut)
        var pending: Set<String> = []

        var pieces: [Piece] = []

        // ① 昵称（组首、非己方）
        if item.isGroupStart, !isOut {
            let color = message.color.flatMap { UIColor(hexRGB: $0) } ?? .secondaryLabel
            let attr = NSAttributedString(
                string: message.nickname ?? "匿名",
                attributes: [.font: m.caption2, .foregroundColor: color])
            let size = TextMeasure.size(attr, maxWidth: maxBubbleW - m.nicknameLeadPad)
            pieces.append(Piece(
                size: CGSize(width: size.width + m.nicknameLeadPad, height: size.height),
                elements: [LayoutElement(
                    frame: CGRect(x: m.nicknameLeadPad, y: 0, width: size.width, height: size.height),
                    kind: .label(attr))]))
        }

        // ② 气泡（或纯媒体）
        let dimmed: Bool = {
            switch input.outboxState {
            case .sending, .awaitingEcho: return true
            default: return false
            }
        }()
        pieces.append(bubblePiece(
            message, item: item, maxBubbleW: maxBubbleW, dimmed: dimmed,
            input: input, pending: &pending))

        // ③ 反应条
        if let reactions = message.reactions, !reactions.isEmpty {
            pieces.append(reactionsPiece(
                reactions, messageId: message.id.value, maxWidth: maxBubbleW,
                currentUID: input.currentUID, metrics: m))
        }

        // ④ 已编辑
        if message.isEdited, message.isDeleted != true {
            let attr = NSAttributedString(
                string: "已编辑",
                attributes: [.font: m.caption2, .foregroundColor: UIColor.secondaryLabel])
            let size = TextMeasure.size(attr, maxWidth: maxBubbleW)
            pieces.append(Piece(
                size: CGSize(width: size.width + 12, height: size.height),
                elements: [LayoutElement(frame: CGRect(x: 6, y: 0, width: size.width, height: size.height),
                                         kind: .label(attr))]))
        }

        // ⑤ 失败行
        if case .failed(let reason) = input.outboxState, let tempID = message.tempID {
            pieces.append(failurePiece(reason: reason, tempID: tempID, metrics: m))
        }

        // —— 组装列 ——
        let columnW = pieces.map(\.size.width).max() ?? 0
        var columnH: CGFloat = 0
        for (i, piece) in pieces.enumerated() {
            if i > 0 { columnH += m.columnSpacing }
            columnH += piece.size.height
        }

        let topPad = item.isGroupStart ? m.groupTopPad : m.innerTopPad
        let columnX = isOut
            ? input.width - m.rowHPad - columnW
            : m.rowHPad + m.avatarSize + m.avatarSpacing

        var elements: [LayoutElement] = []

        // 头像（组末、非己方；底对齐列底）
        if !isOut {
            if item.isGroupEnd {
                elements.append(LayoutElement(
                    frame: CGRect(x: m.rowHPad, y: topPad + columnH - m.avatarSize,
                                  width: m.avatarSize, height: m.avatarSize),
                    kind: .avatar(url: AppConfig.avatarURL(message.avatar), uid: message.uid.value)))
            }
        }

        var y = topPad
        for (i, piece) in pieces.enumerated() {
            if i > 0 { y += m.columnSpacing }
            // 列内水平对齐：己方贴右、他方贴左。
            let px = isOut ? columnX + columnW - piece.size.width : columnX
            for var element in piece.elements {
                element.frame.origin.x += px
                element.frame.origin.y += y
                elements.append(element)
            }
            y += piece.size.height
        }

        // 消息含 [mask]（文字剧透或遮罩图）→ 点击整条切换揭开。
        let blocks = message.isDeleted == true ? [] : BBCodeCache.shared.blocks(for: message.message)
        let hasMask = AttributedBuilder.containsMask(blocks)
            || blocks.contains { block in
                switch block {
                case .image(let img): return img.masked
                case .imageGrid(let imgs): return imgs.contains(where: \.masked)
                default: return false
                }
            }
        return MessageLayout(height: topPad + columnH, elements: elements, pendingMediaKeys: pending,
                             spoilerRevealKey: hasMask ? item.id : nil)
    }

    // MARK: 气泡片

    private static func bubblePiece(
        _ message: MessageDTO, item: MessageGrouping.Item, maxBubbleW: CGFloat,
        dimmed: Bool, input: MessageLayoutInput, pending: inout Set<String>
    ) -> Piece {
        let m = input.metrics
        let isOut = item.isOutgoing
        let hasTail = item.isGroupEnd

        // 撤回墓碑：灰底斜体，不解析正文。
        if message.isDeleted == true {
            let attr = NSAttributedString(
                string: "此消息已撤回",
                attributes: [
                    .font: m.footnote, .foregroundColor: UIColor.secondaryLabel,
                    .obliqueness: 0.2,
                ])
            let lead = m.bubbleLeadingPad(isOutgoing: isOut, hasTail: hasTail)
            let trail = m.bubbleTrailingPad(isOutgoing: isOut, hasTail: hasTail)
            let size = TextMeasure.size(attr, maxWidth: maxBubbleW - lead - trail)
            let bubbleSize = CGSize(width: lead + size.width + trail, height: size.height + m.bubbleVPad * 2)
            return Piece(size: bubbleSize, elements: [
                LayoutElement(frame: CGRect(origin: .zero, size: bubbleSize),
                              kind: .bubble(isOutgoing: isOut, hasTail: hasTail, deleted: true, dimmed: dimmed)),
                LayoutElement(frame: CGRect(x: lead, y: m.bubbleVPad, width: size.width, height: size.height),
                              kind: .text(TextBlockLayout(attributed: attr,
                                                          containerWidth: maxBubbleW - lead - trail,
                                                          size: size))),
            ])
        }

        let blocks = BBCodeCache.shared.blocks(for: message.message)
        let hasReply = message.replyToID != nil && message.replyDetails != nil
        let isMediaOnly = !hasReply && !blocks.isEmpty && blocks.allSatisfy { block in
            switch block {
            case .image, .imageGrid, .video, .audio, .file: return true
            case .paragraph, .code, .quote: return false
            }
        }

        let lead = isMediaOnly ? 0 : m.bubbleLeadingPad(isOutgoing: isOut, hasTail: hasTail)
        let trail = isMediaOnly ? 0 : m.bubbleTrailingPad(isOutgoing: isOut, hasTail: hasTail)
        let vPad = isMediaOnly ? 0 : m.bubbleVPad
        let contentMaxW = maxBubbleW - lead - trail

        // —— 气泡内容：回复预览 + 正文块 ——
        var innerPieces: [Piece] = []
        if hasReply, let reply = message.replyDetails {
            innerPieces.append(replyHeaderPiece(
                reply, targetID: message.replyToID?.value, maxWidth: contentMaxW, metrics: m))
        }
        var blockPieces: [Piece] = []
        for block in blocks {
            blockPieces.append(blockPiece(
                block, maxWidth: contentMaxW, input: input, pending: &pending))
        }
        // MessageContent 自身是一个整体（内部块按己方贴右/他方贴左对齐）。
        if !blockPieces.isEmpty {
            let contentW = blockPieces.map(\.size.width).max() ?? 0
            var contentH: CGFloat = 0
            var contentElements: [LayoutElement] = []
            for (i, piece) in blockPieces.enumerated() {
                if i > 0 { contentH += m.blockSpacing }
                let px = isOut ? contentW - piece.size.width : 0
                for var element in piece.elements {
                    element.frame.origin.x += px
                    element.frame.origin.y += contentH
                    contentElements.append(element)
                }
                contentH += piece.size.height
            }
            innerPieces.append(Piece(size: CGSize(width: contentW, height: contentH), elements: contentElements))
        }

        // 气泡内竖排（恒 leading 对齐 —— 回复框恒居左，对照 MessageBubble.contentBubble）。
        let innerW = innerPieces.map(\.size.width).max() ?? 0
        var innerH: CGFloat = 0
        var innerElements: [LayoutElement] = []
        for (i, piece) in innerPieces.enumerated() {
            if i > 0 { innerH += m.innerSpacing }
            for var element in piece.elements {
                element.frame.origin.y += innerH
                innerElements.append(element)
            }
            innerH += piece.size.height
        }

        let pieceSize = CGSize(width: lead + innerW + trail, height: innerH + vPad * 2)
        var elements: [LayoutElement] = []
        if !isMediaOnly {
            elements.append(LayoutElement(
                frame: CGRect(origin: .zero, size: pieceSize),
                kind: .bubble(isOutgoing: isOut, hasTail: hasTail, deleted: false, dimmed: dimmed)))
        }
        for var element in innerElements {
            element.frame.origin.x += lead
            element.frame.origin.y += vPad
            elements.append(element)
        }
        return Piece(size: pieceSize, elements: elements)
    }

    // MARK: 内容块

    private static func blockPiece(
        _ block: BBBlock, maxWidth: CGFloat,
        input: MessageLayoutInput, pending: inout Set<String>
    ) -> Piece {
        let m = input.metrics
        switch block {
        case .paragraph(let nodes):
            let style = AttributedBuilder.paragraphStyle(metrics: m, spoilerRevealed: input.spoilerRevealed)
            let attr = AttributedBuilder.build(nodes, style: style)
            let size = TextMeasure.size(attr, maxWidth: maxWidth)
            collectPendingSmilies(nodes, into: &pending)
            return Piece(size: size, elements: [LayoutElement(
                frame: CGRect(origin: .zero, size: size),
                kind: .text(TextBlockLayout(attributed: attr, containerWidth: maxWidth, size: size)))])

        case .image(let image):
            let size = displaySize(for: image.url, metrics: m, maxWidth: min(m.imageMaxWidth, maxWidth),
                                   pending: &pending)
            var elements = [LayoutElement(
                frame: CGRect(origin: .zero, size: size),
                kind: .image(ImageElement(urlString: image.url, square: false, cornerRadius: m.imageCorner)))]
            if image.masked, !input.spoilerRevealed {
                elements.append(LayoutElement(frame: CGRect(origin: .zero, size: size),
                                              kind: .imageMask(revealKey: input.item.id)))
            }
            return Piece(size: size, elements: elements)

        case .imageGrid(let images):
            let (columns, side) = m.gridCell(count: images.count)
            let rows = Int(ceil(Double(images.count) / Double(columns)))
            let w = CGFloat(columns) * side + CGFloat(columns - 1) * m.gridSpacing
            let h = CGFloat(rows) * side + CGFloat(rows - 1) * m.gridSpacing
            var elements: [LayoutElement] = []
            for (i, image) in images.enumerated() {
                let col = i % columns, row = i / columns
                let frame = CGRect(
                    x: CGFloat(col) * (side + m.gridSpacing),
                    y: CGFloat(row) * (side + m.gridSpacing),
                    width: side, height: side)
                elements.append(LayoutElement(
                    frame: frame,
                    kind: .image(ImageElement(urlString: image.url, square: true, cornerRadius: m.imageCorner))))
                if image.masked, !input.spoilerRevealed {
                    elements.append(LayoutElement(frame: frame, kind: .imageMask(revealKey: input.item.id)))
                }
            }
            return Piece(size: CGSize(width: w, height: h), elements: elements)

        case .video(let url):
            let w = min(m.imageMaxWidth, maxWidth)
            let size = CGSize(width: w, height: (w / m.videoAspect).rounded())
            return Piece(size: size, elements: [LayoutElement(
                frame: CGRect(origin: .zero, size: size), kind: .video(urlString: url))])

        case .audio(let url):
            let label = NSAttributedString(string: "音频", attributes: [.font: m.subheadline])
            let textSize = TextMeasure.size(label, maxWidth: maxWidth)
            let h = max(m.audioIconSide, textSize.height) + m.cardVPad * 2
            let w = m.cardHPad * 2 + m.audioIconSide + m.cardInnerSpacing + textSize.width
            return Piece(size: CGSize(width: w, height: h), elements: [LayoutElement(
                frame: CGRect(x: 0, y: 0, width: w, height: h), kind: .audio(urlString: url))])

        case .file(let url, let name):
            let label = NSAttributedString(string: name, attributes: [.font: m.body])
            let maxTextW = maxWidth - m.cardHPad * 2 - m.fileIconSide - m.cardInnerSpacing
            let textSize = TextMeasure.size(label, maxWidth: .greatestFiniteMagnitude)
            let textW = min(textSize.width, maxTextW)
            let h = max(m.fileIconSide, textSize.height) + m.cardVPad * 2
            let w = m.cardHPad * 2 + m.fileIconSide + m.cardInnerSpacing + textW
            return Piece(size: CGSize(width: w, height: h), elements: [LayoutElement(
                frame: CGRect(x: 0, y: 0, width: w, height: h), kind: .fileCard(urlString: url, name: name))])

        case .code(let code):
            let attr = NSAttributedString(
                string: code,
                attributes: [.font: m.codeMono, .foregroundColor: UIColor.label])
            let contentSize = TextMeasure.unboundedSize(attr)
            let w = min(contentSize.width + m.codePad * 2, maxWidth)
            let h = contentSize.height + m.codePad * 2
            return Piece(size: CGSize(width: w, height: h), elements: [LayoutElement(
                frame: CGRect(x: 0, y: 0, width: w, height: h),
                kind: .code(CodeElement(attributed: attr, contentSize: contentSize)))])

        case .quote(_, let blocks):
            return quotePiece(blocks, maxWidth: maxWidth, input: input, pending: &pending)
        }
    }

    /// 引用块：竖条 + 内部段落（降级样式）。解析层已把引用内媒体降级成占位文字，
    /// 这里只需处理段落；其余块兜底转纯文本。
    private static func quotePiece(
        _ blocks: [BBBlock], maxWidth: CGFloat,
        input: MessageLayoutInput, pending: inout Set<String>
    ) -> Piece {
        let m = input.metrics
        let innerMaxW = maxWidth - m.quotePad * 2 - m.quoteBarWidth - m.quoteBarSpacing
        let style = AttributedBuilder.quoteStyle(metrics: m)

        var texts: [TextBlockLayout] = []
        for block in blocks {
            let nodes: [BBInline]
            switch block {
            case .paragraph(let n): nodes = n
            case .code(let code): nodes = [.text(code)]
            default: continue   // 媒体已降级；其余罕见块跳过
            }
            let attr = AttributedBuilder.build(nodes, style: style)
            guard attr.length > 0 else { continue }
            let size = TextMeasure.size(attr, maxWidth: innerMaxW)
            texts.append(TextBlockLayout(attributed: attr, containerWidth: innerMaxW, size: size))
            collectPendingSmilies(nodes, into: &pending)
        }

        var innerH: CGFloat = 0
        let innerW = texts.map(\.size.width).max() ?? 0
        var elements: [LayoutElement] = []
        let textX = m.quotePad + m.quoteBarWidth + m.quoteBarSpacing
        for (i, text) in texts.enumerated() {
            if i > 0 { innerH += m.quoteInnerSpacing }
            elements.append(LayoutElement(
                frame: CGRect(x: textX, y: m.quotePad + innerH, width: text.size.width, height: text.size.height),
                kind: .text(text)))
            innerH += text.size.height
        }
        let size = CGSize(
            width: textX + innerW + m.quotePad,
            height: innerH + m.quotePad * 2)
        var all: [LayoutElement] = [
            LayoutElement(frame: CGRect(origin: .zero, size: size), kind: .quoteBackground),
            LayoutElement(frame: CGRect(x: m.quotePad, y: m.quotePad,
                                        width: m.quoteBarWidth, height: innerH), kind: .quoteBar),
        ]
        all.append(contentsOf: elements)
        return Piece(size: size, elements: all)
    }

    // MARK: 回复预览

    private static func replyHeaderPiece(
        _ reply: MessageDTO.ReplyDetails, targetID: Int64?,
        maxWidth: CGFloat, metrics m: LayoutMetrics
    ) -> Piece {
        let accent: UIColor = .tintColor
        let previewColor: UIColor = .secondaryLabel

        let cleaned = ReplyHeader.previewText(reply.content ?? "")
        let thumbURL: URL? = {
            guard let img = reply.firstImage, !img.isEmpty else { return nil }
            return AppConfig.mediaURL(img)
        }()
        let hideText = thumbURL != nil && ReplyHeader.mediaPlaceholders.contains(cleaned)

        let textMaxW = maxWidth - m.replyBarWidth - m.replySpacing
            - (thumbURL != nil ? m.replyThumbSide + m.replySpacing : 0)

        let nickAttr = NSAttributedString(
            string: reply.nickname ?? "匿名",
            attributes: [.font: m.caption2Semibold,
                         .foregroundColor: accent])
        let nickSize = TextMeasure.size(nickAttr, maxWidth: textMaxW)

        var previewLayout: TextBlockLayout?
        if !hideText {
            let previewAttr = NSAttributedString(
                string: cleaned.isEmpty ? "[图片]" : cleaned,
                attributes: [.font: m.caption2, .foregroundColor: previewColor])
            let size = TextMeasure.size(previewAttr, maxWidth: textMaxW)
            previewLayout = TextBlockLayout(attributed: previewAttr, containerWidth: textMaxW, size: size)
        }

        let textColH = nickSize.height + (previewLayout.map { m.replyTextSpacing + $0.size.height } ?? 0)
        let textColW = max(nickSize.width, previewLayout?.size.width ?? 0)
        let height = max(textColH, thumbURL != nil ? m.replyThumbSide : 0)

        var x: CGFloat = 0
        var elements: [LayoutElement] = [
            LayoutElement(frame: CGRect(x: 0, y: 0, width: m.replyBarWidth, height: height),
                          kind: .replyBar(color: accent)),
        ]
        x += m.replyBarWidth + m.replySpacing
        if let thumbURL {
            elements.append(LayoutElement(
                frame: CGRect(x: x, y: (height - m.replyThumbSide) / 2,
                              width: m.replyThumbSide, height: m.replyThumbSide),
                kind: .replyThumb(thumbURL)))
            x += m.replyThumbSide + m.replySpacing
        }
        let textTop = (height - textColH) / 2
        elements.append(LayoutElement(
            frame: CGRect(x: x, y: textTop, width: nickSize.width, height: nickSize.height),
            kind: .label(nickAttr)))
        if let preview = previewLayout {
            elements.append(LayoutElement(
                frame: CGRect(x: x, y: textTop + nickSize.height + m.replyTextSpacing,
                              width: preview.size.width, height: preview.size.height),
                kind: .text(preview)))
        }
        let width = x + textColW
        elements.append(LayoutElement(
            frame: CGRect(x: 0, y: 0, width: width, height: height),
            kind: .replyTapArea(targetID: targetID)))
        return Piece(size: CGSize(width: width, height: height), elements: elements)
    }

    // MARK: 反应条

    private static func reactionsPiece(
        _ reactions: [Reaction], messageId: Int64, maxWidth: CGFloat,
        currentUID: Int64?, metrics m: LayoutMetrics
    ) -> Piece {
        // 按 emoji 分组，保持首现顺序（照抄 ReactionBar.groups）。
        var seen: [String: Int] = [:]
        var groups: [(emoji: String, users: [Reaction], mine: Bool)] = []
        for r in reactions {
            let mine = currentUID != nil && r.userId == Int(currentUID!)
            if let idx = seen[r.emoji] {
                groups[idx].users.append(r)
                if mine { groups[idx].mine = true }
            } else {
                seen[r.emoji] = groups.count
                groups.append((r.emoji, [r], mine))
            }
        }

        let chipH = m.reactionEmojiSide + m.reactionChipVPad * 2
        var elements: [LayoutElement] = []
        var x: CGFloat = 0
        var y: CGFloat = m.reactionTopPad
        var rowMaxW: CGFloat = 0

        for group in groups {
            let emojiURL: URL? = group.emoji.hasPrefix("(") && group.emoji.hasSuffix(")")
                ? Smilies.urlFor(group.emoji) : nil
            let withAvatar = group.users.filter { $0.avatar != nil }.prefix(m.reactionMaxAvatars)
            let extra = group.users.count - withAvatar.count
            let extraTitle = extra > 0 ? "\(extra)" : ""
            let emojiWidth = emojiURL != nil ? m.reactionEmojiSide : TextMeasure.unboundedSize(
                NSAttributedString(string: group.emoji, attributes: [.font: m.caption])).width.rounded(.up)
            let extraWidth = extraTitle.isEmpty ? 0 : m.reactionInnerSpacing + TextMeasure.unboundedSize(
                NSAttributedString(string: extraTitle, attributes: [.font: m.caption])).width.rounded(.up)
            let width = m.reactionChipHPad * 2 + emojiWidth
                + CGFloat(withAvatar.count) * (m.reactionInnerSpacing + m.reactionAvatarSide) + extraWidth

            if x > 0, x + width > maxWidth {   // 换行
                y += chipH + m.reactionFlowSpacing
                x = 0
            }
            elements.append(LayoutElement(
                frame: CGRect(x: x, y: y, width: width, height: chipH),
                kind: .reactionChip(ReactionChipElement(
                    messageId: messageId, emoji: group.emoji, emojiURL: emojiURL,
                    emojiWidth: emojiWidth, avatarURLs: withAvatar.map { AppConfig.avatarURL($0.avatar) },
                    extraTitle: extraTitle, font: m.caption,
                    reactors: group.users.map { .init(uid: Int64($0.userId), name: $0.nickname) },
                    isMine: group.mine, emojiSide: m.reactionEmojiSide, avatarSide: m.reactionAvatarSide,
                    horizontalPadding: m.reactionChipHPad, spacing: m.reactionInnerSpacing))))
            x += width + m.reactionFlowSpacing
            rowMaxW = max(rowMaxW, x - m.reactionFlowSpacing)
        }
        return Piece(size: CGSize(width: rowMaxW, height: y + chipH), elements: elements)
    }

    // MARK: 失败行

    private static func failurePiece(reason: String, tempID: String, metrics m: LayoutMetrics) -> Piece {
        let reasonAttr = NSAttributedString(
            string: reason, attributes: [.font: m.caption2, .foregroundColor: UIColor.systemRed])
        let retryAttr = NSAttributedString(
            string: "重试", attributes: [.font: m.caption2, .foregroundColor: UIColor.tintColor])
        let discardAttr = NSAttributedString(
            string: "删除", attributes: [.font: m.caption2, .foregroundColor: UIColor.secondaryLabel])
        let sizes = [reasonAttr, retryAttr, discardAttr].map { TextMeasure.unboundedSize($0) }
        let h = sizes.map(\.height).max() ?? 0
        var x: CGFloat = 0
        var elements: [LayoutElement] = []
        elements.append(LayoutElement(frame: CGRect(origin: CGPoint(x: x, y: 0), size: sizes[0]),
                                      kind: .label(reasonAttr)))
        x += sizes[0].width + 8
        elements.append(LayoutElement(frame: CGRect(origin: CGPoint(x: x, y: 0), size: sizes[1]),
                                      kind: .failureRetry(tempID: tempID, text: retryAttr)))
        x += sizes[1].width + 8
        elements.append(LayoutElement(frame: CGRect(origin: CGPoint(x: x, y: 0), size: sizes[2]),
                                      kind: .failureDiscard(tempID: tempID, text: discardAttr)))
        x += sizes[2].width + 4   // trailing pad 4
        return Piece(size: CGSize(width: x, height: h), elements: elements)
    }

    // MARK: 工具

    /// 单图显示尺寸（照抄 `MessageImage.displaySize`）：装进 maxW×maxH，未知尺寸用占位并登记 pending。
    private static func displaySize(
        for url: String, metrics m: LayoutMetrics, maxWidth: CGFloat, pending: inout Set<String>
    ) -> CGSize {
        guard let natural = ImageNaturalSizeCache.size(for: url), natural.width > 0, natural.height > 0 else {
            pending.insert(ImageNaturalSizeCache.normalizedKey(url))
            return m.imagePlaceholder
        }
        var width = min(natural.width, maxWidth)
        var height = width * natural.height / natural.width
        if height > m.imageMaxHeight {
            height = m.imageMaxHeight
            width = height * natural.width / natural.height
        }
        return CGSize(width: width.rounded(), height: height.rounded())
    }

    /// 收集宽高比未知的表情（加载后学到 → 该行定点重排）。
    private static func collectPendingSmilies(_ nodes: [BBInline], into pending: inout Set<String>) {
        for node in nodes {
            switch node {
            case .smiley(let path, _):
                if ImageNaturalSizeCache.size(for: path) == nil {
                    pending.insert(ImageNaturalSizeCache.normalizedKey(path))
                }
            case .styled(_, let children), .mask(let children), .link(_, let children):
                collectPendingSmilies(children, into: &pending)
            default:
                break
            }
        }
    }
}
