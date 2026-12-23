import Testing
import UIKit
@testable import ReDollars

@Suite("Message layout clipping")
@MainActor
struct MessageLayoutClipTests {

    /// 用户截图里被裁切的 Blake娘 长回复（含引用头）。
    private static let clippedBody = [
        "[quote=12654307][/quote]《借金天国》是社团「ばとのや」2026年12月17日发售的 R18 同人 SLG 兼 ADV",
        "（bgm.tv/subject/739105，目前 6.42 分）\n\n",
        "主角入职巨大信息企业「纪岛文景」后，遇到背负亡母巨额债务、穷到连手机都卖掉的前台少女「傘葉ムジ」",
        "（CV：小花衣こっこ）。玩法上是靠拍八卦、种田畜牧、钓鱼、挖矿自动化之类的小游戏赚钱，",
        "再决定要不要拿钱去帮她还债——不想刷钱也可以直接开纯剧情模式\n\n",
        "核心主题是「救济还是支配」：给钱越多她越依赖你，还会用身体报答，后续她姐姐也会卷进来，",
        "结局随选择分歧。标签里挂着拔作、放置、3P 和重口/猎奇，口味偏极端，入坑前自己看清楚",
    ].joined()

    @Test func longReplyLastLineFitsInsideBubble() {
        let layout = Self.layout(for: Self.clippedBody, width: 393)
        var failures: [String] = []

        let bubble = layout.elements.first { if case .bubble = $0.kind { true } else { false } }
        for element in layout.elements {
            guard case .text(let text) = element.kind else { continue }
            let drawn = Self.drawnInkBottom(text)
            // 绘制余量 4pt 由 ChatMessageContentView 补给文本视图，见该处注释。
            if drawn > element.frame.height + 4.5 {
                failures.append("ink \(drawn) exceeds text frame \(element.frame.height)+4")
            }
            if element.frame.minY + drawn > layout.height + 0.5 {
                failures.append("ink bottom \(element.frame.minY + drawn) exceeds row \(layout.height)")
            }
            if let bubble, element.frame.minY + drawn > bubble.frame.maxY + 0.5 {
                failures.append("ink overflows bubble")
            }
        }

        #expect(failures.isEmpty, Comment(rawValue: failures.joined(separator: " | ")))
        #expect(layout.height > 200)
    }

    @Test func measureMatchesTextKitViewLineLayout() {
        let style = AttributedBuilder.paragraphStyle(metrics: LayoutMetrics(), spoilerRevealed: false)
        let blocks = BBCodeCache.shared.blocks(for: Self.clippedBody)
        guard case .paragraph(let nodes) = blocks.last else {
            Issue.record("expected trailing paragraph")
            return
        }
        let attr = AttributedBuilder.build(nodes, style: style)
        let measured = TextMeasure.size(attr, maxWidth: 242)
        let view = TextKitView(frame: CGRect(x: 0, y: 0, width: 242, height: 800))
        view.apply(TextBlockLayout(attributed: attr, containerWidth: 242, size: measured))
        let drawn = Self.drawnInkBottom(TextBlockLayout(attributed: attr, containerWidth: 242, size: measured))
        #expect(drawn <= measured.height + 4.5)
    }

    private static func layout(for body: String, width: CGFloat) -> MessageLayout {
        let message = MessageDTO(
            id: FlexInt64(12_654_362), dbId: FlexInt64(12_654_362), uid: FlexInt64(560_875),
            message: body,
            timestamp: FlexInt64(1_798_001_883, wasString: true),
            bangumiId: nil, nickname: "Blake娘", avatar: nil, color: "#5ac8fa", isHTML: nil, kind: "text",
            replyToID: FlexInt64(12_654_307), isDeleted: nil, editedAt: nil, originalContent: nil,
            replyDetails: MessageDTO.ReplyDetails(
                uid: FlexInt64(712_539), nickname: "人生导师封不觉",
                avatar: nil, content: "@Blake娘 借金天国是讲什么的", firstImage: nil),
            reactions: nil, tempID: nil, imageMeta: nil)
        let item = MessageGrouping.Item(
            id: "12654362", kind: .message(message),
            isGroupStart: true, isGroupEnd: true, isOutgoing: false)
        return MessageLayoutEngine.build(MessageLayoutInput(
            item: item, width: width, metrics: LayoutMetrics(),
            spoilerRevealed: false, outboxState: nil, currentUID: nil))
    }

    /// 把 TextKitView 画到位图，找出最底下的非透明像素。
    private static func drawnInkBottom(_ text: TextBlockLayout) -> CGFloat {
        let view = TextKitView(frame: CGRect(
            x: 0, y: 0, width: max(text.containerWidth, 1), height: text.size.height + 80))
        view.apply(text)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: view.bounds.size, format: format).image { ctx in
            view.layer.render(in: ctx.cgContext)
        }
        guard let cg = image.cgImage else { return 0 }
        let pixelWidth = cg.width
        let pixelHeight = cg.height
        var pixels = [UInt8](repeating: 0, count: pixelWidth * pixelHeight * 4)
        guard let ctx = CGContext(
            data: &pixels, width: pixelWidth, height: pixelHeight, bitsPerComponent: 8,
            bytesPerRow: pixelWidth * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return 0 }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        var last = 0
        for row in 0..<pixelHeight {
            for column in 0..<pixelWidth where pixels[(row * pixelWidth + column) * 4 + 3] > 8 {
                last = row
            }
        }
        return CGFloat(last + 1) / format.scale
    }
}
