import AVFoundation
import UIKit

/// 消息交互回调（cell → 列表 → ChatScreen）。cell 无 SwiftUI 环境，全部上抛。
@MainActor
struct MessageCallbacks {
    var onJumpToMessage: (Int64) -> Void = { _ in }
    var onToggleReaction: (Int64, String) -> Void = { _, _ in }
    var onRetry: (String) -> Void = { _ in }
    var onDiscard: (String) -> Void = { _ in }
    /// 点图看大图（urlString + 已解码图，可能为 nil）。
    var onImageTap: (String, UIImage?) -> Void = { _, _ in }
    var onVideoTap: (String) -> Void = { _ in }
    var onOpenURL: (URL) -> Void = { _ in }
    /// 剧透/遮罩揭开（revealKey = item.id）。
    var onToggleSpoiler: (String) -> Void = { _ in }
    /// 打开用户资料卡（点 @提及 或 点他人头像）。
    var onOpenProfile: (Int64) -> Void = { _ in }
}

/// UIKit 消息 cell：内容视图按 `MessageLayout` **frame 摆放**（无 Auto Layout、无自测高）。
final class ChatMessageCell: UITableViewCell {

    static let reuseID = "ChatMessageCell"

    private let content = ChatMessageContentView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        selectionStyle = .none
        contentView.addSubview(content)
        contentView.preservesSuperviewLayoutMargins = false
        contentView.layoutMargins = .zero
        preservesSuperviewLayoutMargins = false
        layoutMargins = .zero
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("unavailable") }

    override func layoutSubviews() {
        super.layoutSubviews()
        content.frame = contentView.bounds
    }

    func configure(layout: MessageLayout, callbacks: MessageCallbacks) {
        content.apply(layout: layout, callbacks: callbacks)
    }

    /// 跳转落位后的高亮（引用/搜索/通知/提及）。由列表按行 id 驱动，见 `MessageList`。
    func setJumpHighlight(_ on: Bool, animated: Bool) {
        content.setHighlight(on, animated: animated)
    }

    func liftSource() -> MessageLiftSource? { content.liftSource() }

    override func prepareForReuse() {
        super.prepareForReuse()
        content.tearDown()
    }
}

// MARK: - 内容视图

/// 按 display list 摆放子视图。v1 简单策略：每次 configure 重建子视图
///（视图都很轻、图片全走进程级缓存，滚动性能实测可接受；不够再池化）。
final class ChatMessageContentView: UIView {

    private var elements: [LayoutElement] = []
    private var elementViews: [UIView] = []
    private var callbacks = MessageCallbacks()
    /// 非 nil = 本消息含 [mask]，点击空白处切换揭开。
    private var spoilerRevealKey: String?
    /// 高亮覆盖层的目标区域与形状（气泡形 or 纯媒体的圆角矩形），随布局算好。
    private var highlightFrame: CGRect = .zero
    private var highlightBubble: (isOutgoing: Bool, hasTail: Bool)?
    private var highlightView: MessageHighlightView?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        addGestureRecognizer(tap)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("unavailable") }

    func tearDown() {
        for view in elementViews {
            (view as? TextKitView)?.cancelLoads()
            (view as? ContentImageView)?.cancel()
            (view as? AudioCardView)?.stop()
        }
        elementViews.forEach { $0.removeFromSuperview() }
        elementViews.removeAll()
        elements.removeAll()
        highlightView?.removeFromSuperview()   // 高亮由列表在 configure 后按行 id 续上
        highlightView = nil
    }

    func apply(layout: MessageLayout, callbacks: MessageCallbacks) {
        tearDown()
        self.callbacks = callbacks
        self.elements = layout.elements
        self.spoilerRevealKey = layout.spoilerRevealKey
        computeHighlightTarget(layout.elements)

        for element in layout.elements {
            let view = makeView(for: element.kind)
            var frame = element.frame
            // ⚠️ 文本视图靠 `draw(_:)` 手绘，UIKit 会把绘制裁到视图 bounds。CJK 字形（病/房）
            // 的**墨迹**能比排版下缘再低 1–2px → 正好被 bounds 切掉一点。给文本视图**只在
            // 绘制上**向下多留 4pt（顶端不动、行高不变；这 4pt 落在气泡 7pt 下内边距/引用
            // 8pt 内边距里，透明不可见）→ 墨迹有余量、不再被裁。
            if case .text = element.kind { frame.size.height += 4 }
            view.frame = frame
            addSubview(view)
            elementViews.append(view)
        }
    }

    /// The bubble alone (or the media, for messages without one), for the long-press menu to lift.
    func liftSource() -> MessageLiftSource? {
        guard window != nil, highlightFrame.width > 1, highlightFrame.height > 1,
              let snapshot = resizableSnapshotView(
                from: highlightFrame, afterScreenUpdates: false, withCapInsets: .zero)
        else { return nil }
        let local = CGRect(origin: .zero, size: highlightFrame.size)
        let shape = highlightBubble.map {
            MessageBubbleShape(isOutgoing: $0.isOutgoing, hasTail: $0.hasTail).path(in: local).cgPath
        } ?? UIBezierPath(roundedRect: local, cornerRadius: 14).cgPath
        return MessageLiftSource(snapshot: snapshot, frame: convert(highlightFrame, to: nil), shape: shape)
    }

    // MARK: 落位高亮

    /// 高亮罩哪块：优先气泡（用同一条 `MessageBubbleShape` 路径，严丝合缝）；
    /// 纯媒体消息没有气泡 → 取内容元素并集外扩 6pt 的圆角矩形。
    private func computeHighlightTarget(_ elements: [LayoutElement]) {
        for element in elements {
            if case .bubble(let isOutgoing, let hasTail, _, _) = element.kind {
                highlightFrame = element.frame
                highlightBubble = (isOutgoing, hasTail)
                return
            }
        }
        var union = CGRect.null
        for element in elements {
            switch element.kind {
            case .image, .imageMask, .video, .audio, .fileCard, .code, .text:
                union = union.union(element.frame)
            default:
                continue
            }
        }
        highlightFrame = union.isNull ? .zero : union.insetBy(dx: -6, dy: -6)
        highlightBubble = nil
    }

    /// 高亮开/关。开：轻微放大 + 淡入（"ping" 一下引导视线）；关：慢淡出。
    func setHighlight(_ on: Bool, animated: Bool) {
        if on {
            guard highlightFrame.width > 1, highlightFrame.height > 1 else { return }
            if highlightView == nil {
                let view = MessageHighlightView(bubble: highlightBubble)
                view.frame = highlightFrame
                addSubview(view)
                highlightView = view
                view.alpha = 0
            }
            guard let view = highlightView else { return }
            guard animated else {
                view.transform = .identity
                view.alpha = 1
                return
            }
            view.transform = CGAffineTransform(scaleX: 0.94, y: 0.94)
            UIView.animate(withDuration: 0.24, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
                view.alpha = 1
                view.transform = .identity
            }
        } else {
            guard let view = highlightView else { return }
            highlightView = nil
            guard animated else {
                view.removeFromSuperview()
                return
            }
            UIView.animate(withDuration: 0.45, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState]) {
                view.alpha = 0
            } completion: { _ in
                view.removeFromSuperview()
            }
        }
    }

    private func makeView(for kind: LayoutElement.Kind) -> UIView {
        switch kind {
        case .bubble(let isOutgoing, let hasTail, let deleted, let dimmed):
            let view = BubbleBackgroundView(isOutgoing: isOutgoing, hasTail: hasTail, deleted: deleted)
            view.alpha = dimmed ? 0.6 : 1
            return view

        case .text(let text):
            let view = TextKitView()
            view.apply(text)
            return view

        case .avatar(let url, _):
            return RemoteImageView(url: url, cornerRadius: 15, circular: true)

        case .label(let attributed):
            let label = UILabel()
            label.numberOfLines = 0
            label.attributedText = attributed
            return label

        case .image(let element):
            let view = ContentImageView(element: element)
            return view

        case .imageMask:
            return ImageMaskOverlayView()

        case .video:
            return VideoCardView()

        case .audio:
            return AudioCardView()

        case .fileCard(_, let name):
            return FileCardView(name: name)

        case .code(let element):
            return CodeCardView(element: element)

        case .quoteBackground:
            let view = UIView()
            view.backgroundColor = .quaternarySystemFill
            view.layer.cornerRadius = 8
            view.layer.cornerCurve = .continuous
            return view

        case .quoteBar:
            let view = UIView()
            view.backgroundColor = .secondaryLabel
            view.layer.cornerRadius = 1.5
            return view

        case .replyBar(let color):
            let view = UIView()
            view.backgroundColor = color
            view.layer.cornerRadius = 1
            return view

        case .replyThumb(let url):
            return RemoteImageView(url: url, cornerRadius: 4, circular: false)

        case .replyTapArea:
            let view = UIView()   // 纯命中区
            view.backgroundColor = .clear
            return view

        case .reactionChip(let element):
            return ReactionChipView(element: element, callbacks: callbacks)

        case .failureRetry(_, let text), .failureDiscard(_, let text):
            let label = UILabel()
            label.attributedText = text
            return label

        case .dividerLine:
            let view = UIView()
            view.backgroundColor = UIColor.secondaryLabel.withAlphaComponent(0.3)
            return view
        }
    }

    // MARK: 点击路由（单手势统一分发；命中顺序 = 交互优先级）

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: self)

        // 第一轮：控件类（反应芯片 / 失败按钮 / 音频 / 遮罩 / 图片 / 视频 / 文件 / 回复区）
        for (i, element) in elements.enumerated().reversed() {
            let frame = element.frame.insetBy(dx: -4, dy: -4)
            guard frame.contains(point) else { continue }
            switch element.kind {
            case .reactionChip:
                return
            case .failureRetry(let tempID, _):
                callbacks.onRetry(tempID)
                return
            case .failureDiscard(let tempID, _):
                callbacks.onDiscard(tempID)
                return
            case .imageMask(let revealKey):
                callbacks.onToggleSpoiler(revealKey)
                return
            case .audio(let urlString):
                (elementViews[i] as? AudioCardView)?.toggle(urlString: urlString)
                return
            case .video(let urlString):
                callbacks.onVideoTap(urlString)
                return
            case .fileCard(let urlString, _):
                if let url = AppConfig.mediaURL(urlString) { callbacks.onOpenURL(url) }
                return
            case .image(let element):
                let loaded = (elementViews[i] as? ContentImageView)?.currentImage
                callbacks.onImageTap(element.urlString, loaded)
                return
            case .replyTapArea(let targetID):
                if let targetID { callbacks.onJumpToMessage(targetID) }
                return
            case .avatar(_, let uid):
                callbacks.onOpenProfile(uid)   // 点他人头像开资料卡
                return
            default:
                continue
            }
        }

        // 第二轮：文本（提及命中 → 开资料卡；链接命中 → 打开；否则含遮罩时点击整条揭开）
        for (i, element) in elements.enumerated().reversed() {
            guard case .text = element.kind, element.frame.contains(point),
                  let textView = elementViews[i] as? TextKitView else { continue }
            let local = gesture.location(in: textView)
            if let uid = textView.mentionUID(at: local) {
                callbacks.onOpenProfile(uid)
                return
            }
            if let url = textView.url(at: gesture.location(in: textView)) {
                callbacks.onOpenURL(url)
                return
            }
        }
        // 消息含 [mask]：点击气泡任意处切换揭开（对照原 SpoilerReveal 整条手势）。
        if let key = spoilerRevealKey {
            callbacks.onToggleSpoiler(key)
        }
    }
}

// MARK: - 落位高亮覆盖层

/// 跳转落位后盖在气泡上的一层水洗色。
/// 己方气泡本身就是 tint 蓝，再刷 tint 等于看不见 → 己方用白、他方/媒体用 tint。
private final class MessageHighlightView: UIView {

    private let shape = CAShapeLayer()
    private let bubble: (isOutgoing: Bool, hasTail: Bool)?

    init(bubble: (isOutgoing: Bool, hasTail: Bool)?) {
        self.bubble = bubble
        super.init(frame: .zero)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        layer.addSublayer(shape)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("unavailable") }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shape.frame = bounds
        if let bubble {
            shape.path = MessageBubbleShape(isOutgoing: bubble.isOutgoing, hasTail: bubble.hasTail)
                .path(in: bounds).cgPath
        } else {
            shape.path = UIBezierPath(roundedRect: bounds, cornerRadius: 14).cgPath
        }
        shape.fillColor = tintColor.withAlphaComponent(0.32).cgColor
        CATransaction.commit()
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        setNeedsLayout()
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        setNeedsLayout()
    }
}

// MARK: - 气泡背景

/// `MessageBubbleShape` 的 UIKit 承载（CAShapeLayer，路径复用 SwiftUI Shape 的 cgPath）。
private final class BubbleBackgroundView: UIView {

    private let shape = CAShapeLayer()
    private let isOutgoing: Bool
    private let hasTail: Bool
    private let deleted: Bool

    init(isOutgoing: Bool, hasTail: Bool, deleted: Bool) {
        self.isOutgoing = isOutgoing
        self.hasTail = hasTail
        self.deleted = deleted
        super.init(frame: .zero)
        backgroundColor = .clear
        layer.addSublayer(shape)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("unavailable") }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shape.frame = bounds
        let path = MessageBubbleShape(isOutgoing: isOutgoing, hasTail: hasTail).path(in: bounds).cgPath
        shape.path = path
        let fill = isOutgoing ? ChatBubblePalette.outgoing : ChatBubblePalette.incoming
        shape.fillColor = fill.resolvedColor(with: traitCollection)
            .withAlphaComponent(deleted ? 0.6 : 1).cgColor
        shape.shadowPath = deleted ? nil : path
        shape.shadowColor = ChatBubblePalette.shadow.cgColor
        shape.shadowOpacity = deleted ? 0 : ChatBubblePalette.shadowOpacity
        shape.shadowOffset = CGSize(width: 0, height: 1)
        shape.shadowRadius = 1
        CATransaction.commit()
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        setNeedsLayout()
    }
}

// MARK: - 图片

/// 消息图片（含网格格子）：`ImageLoader` 异步加载，动图自动播放，
/// 解码后把自然尺寸记入 `ImageNaturalSizeCache`（触发未知尺寸行的定点重排）。
private final class ContentImageView: UIView {

    private let imageView = UIImageView()
    private let element: ImageElement
    private var task: Task<Void, Never>?
    private(set) var currentImage: UIImage?

    init(element: ImageElement) {
        self.element = element
        super.init(frame: .zero)
        backgroundColor = .quaternarySystemFill
        layer.cornerRadius = element.cornerRadius
        layer.cornerCurve = .continuous
        clipsToBounds = true
        imageView.contentMode = element.square ? .scaleAspectFill : .scaleAspectFill
        imageView.clipsToBounds = true
        addSubview(imageView)
        load()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("unavailable") }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = bounds
    }

    private func load() {
        guard let url = AppConfig.mediaURL(element.urlString) else { return }
        task = Task { [weak self, element] in
            let image = await ImageLoader.shared.image(for: url)
            guard !Task.isCancelled, let self, let image else { return }
            self.currentImage = image
            // 淡入：从占位灰底到图片渐显，配合行高动画消除「硬跳」的割裂感。
            self.imageView.alpha = 0
            self.imageView.image = image
            if image.images != nil { self.imageView.startAnimating() }
            UIView.animate(withDuration: 0.22) { self.imageView.alpha = 1 }
            // 学到真实尺寸（EXIF 已应用）→ 未知尺寸的行定点重排（通知驱动）。
            ImageNaturalSizeCache.record(image.naturalPixelSize, for: element.urlString)
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}

/// 遮罩图覆盖层（`.ultraThinMaterial` + 「显示图片」）。
private final class ImageMaskOverlayView: UIView {

    init() {
        super.init(frame: .zero)
        let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
        blur.translatesAutoresizingMaskIntoConstraints = false
        addSubview(blur)

        let label = UILabel()
        label.text = "显示图片"
        label.font = .preferredFont(forTextStyle: .footnote)
        label.textColor = .secondaryLabel
        let icon = UIImageView(image: UIImage(systemName: "eye.slash"))
        icon.tintColor = .secondaryLabel
        let stack = UIStackView(arrangedSubviews: [icon, label])
        stack.axis = .horizontal
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        layer.cornerRadius = 14
        layer.cornerCurve = .continuous
        clipsToBounds = true

        NSLayoutConstraint.activate([
            blur.topAnchor.constraint(equalTo: topAnchor),
            blur.bottomAnchor.constraint(equalTo: bottomAnchor),
            blur.leadingAnchor.constraint(equalTo: leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("unavailable") }
}

// MARK: - 头像 / 缩略图

/// 简单异步图（头像走 `AvatarCache`，缩略图走 `ImageLoader`）。
private final class RemoteImageView: UIView {

    private let imageView = UIImageView()
    private var task: Task<Void, Never>?

    init(url: URL?, cornerRadius: CGFloat, circular: Bool) {
        super.init(frame: .zero)
        backgroundColor = .quaternarySystemFill
        layer.cornerRadius = cornerRadius
        clipsToBounds = true
        imageView.contentMode = .scaleAspectFill
        addSubview(imageView)
        guard let url else { return }
        task = Task { [weak self] in
            // 头像与缩略图共用 ImageLoader（进程级缓存，UA 兜 Cloudflare）。
            let image = await ImageLoader.shared.image(for: url)
            guard !Task.isCancelled, let self, let image else { return }
            self.imageView.image = image
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("unavailable") }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = bounds
        if layer.cornerRadius == 15 { layer.cornerRadius = bounds.width / 2 }   // circular
    }

    deinit { task?.cancel() }
}

// MARK: - 视频卡片

private final class VideoCardView: UIView {

    init() {
        super.init(frame: .zero)
        backgroundColor = .black
        layer.cornerRadius = 14
        layer.cornerCurve = .continuous
        clipsToBounds = true

        let icon = UIImageView(image: UIImage(
            systemName: "play.circle.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 46)))
        icon.tintColor = UIColor.white.withAlphaComponent(0.9)
        icon.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)

        let label = UILabel()
        label.text = "视频"
        label.font = .preferredFont(forTextStyle: .caption2)
        label.textColor = UIColor.white.withAlphaComponent(0.7)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("unavailable") }
}

// MARK: - 音频卡片（自持播放器）

private final class AudioCardView: UIView {

    private let icon = UIImageView()
    private var player: AVPlayer?
    private var isPlaying = false

    init() {
        super.init(frame: .zero)
        backgroundColor = .tertiarySystemFill
        clipsToBounds = true

        icon.image = UIImage(systemName: "play.circle.fill",
                             withConfiguration: UIImage.SymbolConfiguration(pointSize: 22))
        icon.tintColor = .label
        icon.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)

        let label = UILabel()
        label.text = "音频"
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.textColor = .label
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 24),
            icon.heightAnchor.constraint(equalToConstant: 24),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("unavailable") }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2   // capsule
    }

    func toggle(urlString: String) {
        if player == nil, let url = AppConfig.mediaURL(urlString) {
            player = AVPlayer(playerItem: VideoBlock.mediaItem(url))
        }
        guard let player else { return }
        if isPlaying { player.pause() } else { player.play() }
        isPlaying.toggle()
        icon.image = UIImage(systemName: isPlaying ? "pause.circle.fill" : "play.circle.fill",
                             withConfiguration: UIImage.SymbolConfiguration(pointSize: 22))
    }

    func stop() {
        player?.pause()
        player = nil
        isPlaying = false
    }
}

// MARK: - 文件卡片

private final class FileCardView: UIView {

    init(name: String) {
        super.init(frame: .zero)
        backgroundColor = .tertiarySystemFill
        layer.cornerRadius = 10
        layer.cornerCurve = .continuous
        clipsToBounds = true

        let icon = UIImageView(image: UIImage(systemName: "doc.fill"))
        icon.tintColor = .secondaryLabel
        icon.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)

        let label = UILabel()
        label.text = name
        label.font = .preferredFont(forTextStyle: .body)
        label.textColor = .label
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 20),
            icon.heightAnchor.constraint(equalToConstant: 20),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -14),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("unavailable") }
}

// MARK: - 代码块（横向滚动）

private final class CodeCardView: UIView {

    init(element: CodeElement) {
        super.init(frame: .zero)
        backgroundColor = .quaternarySystemFill
        layer.cornerRadius = 10
        layer.cornerCurve = .continuous
        clipsToBounds = true

        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)

        let label = UILabel()
        label.numberOfLines = 0
        label.attributedText = element.attributed
        label.frame = CGRect(origin: CGPoint(x: 10, y: 10), size: element.contentSize)
        scroll.addSubview(label)
        scroll.contentSize = CGSize(width: element.contentSize.width + 20,
                                    height: element.contentSize.height + 20)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("unavailable") }
}

// MARK: - 反应芯片

/// A system capsule button: tap toggles your reaction, long-press lists who reacted.
private final class ReactionChipView: UIButton {

    private var task: Task<Void, Never>?

    init(element: ReactionChipElement, callbacks: MessageCallbacks) {
        super.init(frame: .zero)
        var config: UIButton.Configuration = element.isMine ? .tinted() : .gray()
        config.cornerStyle = .capsule
        config.contentInsets = NSDirectionalEdgeInsets(
            top: 0, leading: element.horizontalPadding, bottom: 0, trailing: element.horizontalPadding)
        config.imagePadding = element.extraTitle.isEmpty ? 0 : element.spacing
        config.titleLineBreakMode = .byClipping
        var title = AttributedString(element.extraTitle)
        title.font = element.font
        config.attributedTitle = title
        config.image = Self.badge(element, emoji: nil, avatars: [])
        configuration = config

        addAction(UIAction { _ in callbacks.onToggleReaction(element.messageId, element.emoji) },
                  for: .primaryActionTriggered)
        menu = UIMenu(title: "\(element.reactors.count) 人贴了", children: element.reactors.map { reactor in
            UIAction(title: reactor.name, image: UIImage(systemName: "person.crop.circle")) { _ in
                callbacks.onOpenProfile(reactor.uid)
            }
        })
        accessibilityLabel = "表情 \(element.emoji)，\(element.reactors.count) 人"
        if element.isMine { accessibilityTraits.insert(.selected) }

        task = Task { [weak self] in
            async let emoji = Self.load(element.emojiURL)
            var avatars: [UIImage?] = []
            for url in element.avatarURLs { avatars.append(await Self.load(url)) }
            let image = Self.badge(element, emoji: await emoji, avatars: avatars)
            guard !Task.isCancelled else { return }
            self?.configuration?.image = image
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("unavailable") }

    deinit { task?.cancel() }

    private static func load(_ url: URL?) async -> UIImage? {
        guard let url, let image = await ImageLoader.shared.image(for: url) else { return nil }
        return image.images?.first ?? image
    }

    private static func badge(_ element: ReactionChipElement, emoji: UIImage?, avatars: [UIImage?]) -> UIImage {
        UIGraphicsImageRenderer(size: element.badgeSize).image { context in
            let side = element.emojiSide
            if element.emojiURL == nil {
                let text = NSAttributedString(string: element.emoji, attributes: [.font: element.font])
                let height = text.size().height
                text.draw(at: CGPoint(x: 0, y: (side - height) / 2))
            } else if let emoji {
                let scale = min(side / max(emoji.size.width, 1), side / max(emoji.size.height, 1))
                let size = CGSize(width: emoji.size.width * scale, height: emoji.size.height * scale)
                emoji.draw(in: CGRect(origin: CGPoint(x: (side - size.width) / 2, y: (side - size.height) / 2),
                                      size: size))
            }
            var cursor = element.emojiWidth
            for index in element.avatarURLs.indices {
                cursor += element.spacing
                let rect = CGRect(x: cursor, y: (side - element.avatarSide) / 2,
                                  width: element.avatarSide, height: element.avatarSide)
                let circle = UIBezierPath(ovalIn: rect)
                if index < avatars.count, let avatar = avatars[index] {
                    context.cgContext.saveGState()
                    circle.addClip()
                    avatar.draw(in: rect)
                    context.cgContext.restoreGState()
                } else {
                    UIColor.tertiarySystemFill.setFill()
                    circle.fill()
                }
                cursor += element.avatarSide
            }
        }.withRenderingMode(.alwaysOriginal)
    }
}
