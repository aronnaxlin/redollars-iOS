import UIKit

/// TextKit1 自绘文本视图。
///
/// ⚠️ **配置必须与 `TextMeasure.size` 逐项一致**（lineFragmentPadding=0、
/// usesFontLeading=false、byWordWrapping、容器宽 = 测量时的 containerWidth）——
/// 这是「测高 == 渲染」的另一半。任何一边改配置都要同步另一边。
///
/// 行内表情（`SmileyAttachment`）在这里异步加载：**只换图、不改 bounds** →
/// 行高恒定；宽高比首次学到经 `ImageNaturalSizeCache.record` 发通知，
/// 由列表对该行定点重排（见 InvertedMessageList）。
final class TextKitView: UIView {

    private let storage = NSTextStorage()
    private let layoutManager = NSLayoutManager()
    private let container = NSTextContainer()

    private var loadTasks: [Task<Void, Never>] = []
    /// 行内表情的**叠加视图**：NSTextAttachment 只占位（不画图），真正的动图由这些
    /// UIImageView 在字形处播放（TextKit1 手绘不支持 view-provider，叠加视图是最稳的动图方案）。
    private var attachmentViews: [UIImageView] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        layoutManager.usesFontLeading = false
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = 0
        container.lineBreakMode = .byWordWrapping
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("unavailable") }

    /// 套用布局产物。`containerWidth` 必须是测量时的约束宽（不是 frame 宽）。
    func apply(_ text: TextBlockLayout) {
        cancelLoads()
        container.size = CGSize(width: text.containerWidth, height: .greatestFiniteMagnitude)
        storage.setAttributedString(text.attributed)
        setNeedsDisplay()
        placeAttachmentViews()
    }

    func cancelLoads() {
        loadTasks.forEach { $0.cancel() }
        loadTasks.removeAll()
        attachmentViews.forEach { $0.removeFromSuperview() }
        attachmentViews.removeAll()
    }

    override func draw(_ rect: CGRect) {
        let range = layoutManager.glyphRange(for: container)
        layoutManager.drawBackground(forGlyphRange: range, at: .zero)
        layoutManager.drawGlyphs(forGlyphRange: range, at: .zero)
    }

    // MARK: - 链接命中

    /// 点击处的链接（严格命中字形矩形，避免行尾空白误触）。
    /// 读自定义 `.chatLink`（不用系统 .link —— 会被 TextKit 强制默认蓝，见 AttributedBuilder）。
    func url(at point: CGPoint) -> URL? {
        attribute(.chatLink, at: point) as? URL
    }

    /// 点击处的提及 uid（`.chatMention`，同样严格命中字形矩形）。开资料卡用。
    func mentionUID(at point: CGPoint) -> Int64? {
        (attribute(.chatMention, at: point) as? NSNumber)?.int64Value
    }

    /// 命中点所在字形上的某个属性（命中失败返回 nil）。
    private func attribute(_ key: NSAttributedString.Key, at point: CGPoint) -> Any? {
        guard storage.length > 0 else { return nil }
        let index = layoutManager.characterIndex(
            for: point, in: container, fractionOfDistanceBetweenInsertionPoints: nil)
        guard index < storage.length else { return nil }
        let glyphIndex = layoutManager.glyphIndexForCharacter(at: index)
        let glyphRect = layoutManager.boundingRect(
            forGlyphRange: NSRange(location: glyphIndex, length: 1), in: container)
        guard glyphRect.insetBy(dx: -4, dy: -4).contains(point) else { return nil }
        return storage.attribute(key, at: index, effectiveRange: nil)
    }

    // MARK: - 表情：叠加视图（动图真播放）

    /// 在每个表情 attachment 的字形处放一个 UIImageView，异步加载后播放动图。
    private func placeAttachmentViews() {
        layoutManager.ensureLayout(for: container)
        let full = NSRange(location: 0, length: storage.length)
        storage.enumerateAttribute(.attachment, in: full) { [weak self] value, range, _ in
            guard let self, let attachment = value as? SmileyAttachment else { return }
            let glyphRange = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            // attachment 的字形矩形（含它自己的 bounds 尺寸）。
            var rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: container)
            // 行片段矩形可能比 attachment 高：用 attachment 自身 bounds 高度、底对齐字形框。
            let h = attachment.displaySize.height
            rect = CGRect(x: rect.minX, y: rect.maxY - h - 1, width: attachment.displaySize.width, height: h)

            let iv = UIImageView(frame: rect)
            iv.contentMode = .scaleAspectFit
            iv.clipsToBounds = true
            addSubview(iv)
            attachmentViews.append(iv)

            let task = Task { [weak self, weak iv] in
                let image: UIImage?
                switch attachment.source {
                case .smiley(let path):
                    guard let url = AppConfig.mediaURL(path) else { return }
                    image = await ImageLoader.shared.image(for: url)
                    if let image {
                        // 学到真实宽高比 → 记缓存（宽高比不同的行会定点重排到正确宽度）。
                        ImageNaturalSizeCache.record(image.naturalPixelSize, for: path)
                    }
                case .bmo(let code):
                    image = await BmoRenderer.shared.render(code)
                }
                guard !Task.isCancelled, let iv, let image else { return }
                iv.image = image
                // 多帧 → 播放动图（GIF/动图 WebP，ImageLoader 已解成 animatedImage）。
                if image.images != nil { iv.startAnimating() }
                _ = self
            }
            loadTasks.append(task)
        }
    }
}
