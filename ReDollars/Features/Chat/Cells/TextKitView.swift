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
        kickOffAttachmentLoads()
    }

    func cancelLoads() {
        loadTasks.forEach { $0.cancel() }
        loadTasks.removeAll()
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
        guard storage.length > 0 else { return nil }
        let index = layoutManager.characterIndex(
            for: point, in: container, fractionOfDistanceBetweenInsertionPoints: nil)
        guard index < storage.length else { return nil }
        let glyphIndex = layoutManager.glyphIndexForCharacter(at: index)
        let glyphRect = layoutManager.boundingRect(
            forGlyphRange: NSRange(location: glyphIndex, length: 1), in: container)
        guard glyphRect.insetBy(dx: -4, dy: -4).contains(point) else { return nil }
        return storage.attribute(.chatLink, at: index, effectiveRange: nil) as? URL
    }

    // MARK: - 表情异步加载

    private func kickOffAttachmentLoads() {
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) {
            value, range, _ in
            guard let attachment = value as? SmileyAttachment, attachment.image == nil else { return }
            let task = Task { [weak self] in
                let image: UIImage?
                switch attachment.source {
                case .smiley(let path):
                    guard let url = AppConfig.mediaURL(path) else { return }
                    image = await ImageLoader.shared.image(for: url)
                    if let image {
                        // 学到真实宽高比 → 记缓存（发通知，宽高比不同的行会定点重排）。
                        ImageNaturalSizeCache.record(image.size, for: path)
                    }
                case .bmo(let code):
                    image = await BmoRenderer.shared.render(code)
                }
                guard !Task.isCancelled, let image else { return }
                // 动图取首帧静态显示（动画播放留后续；attachment 不支持逐帧动画）。
                attachment.image = image.images?.first ?? image
                self?.layoutManager.invalidateDisplay(forCharacterRange: range)
                self?.setNeedsDisplay()
            }
            loadTasks.append(task)
        }
    }
}
