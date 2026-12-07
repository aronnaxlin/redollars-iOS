import UIKit

/// Long-press menu in the manner of Messages: the bubble lifts over the blurred chat, reactions float in a
/// capsule above it and actions sit in a panel below. A press can slide onto an item and lift to choose it.
@MainActor
final class MessageMenuOverlay: UIView {

    private enum Target: Equatable {
        /// `content.reactions.count` is the "more" slot.
        case reaction(Int)
        case row(section: Int, row: Int)
    }

    private static let gap: CGFloat = 8

    private let content: MessageMenuContent
    private let source: MessageLiftSource
    private let alignsTrailing: Bool
    private let backdrop = UIVisualEffectView(effect: nil)
    private let dim = UIView()
    private let lifted = UIView()
    private let bar: ReactionBarView?
    private let panel: MenuPanelView
    private var highlighted: Target?
    private var touchBeganOnItem = false
    /// Where the opening press sits; the menu moves under it, so only a drag away from it may choose.
    private var pressOrigin: CGPoint?
    private static let dragThreshold: CGFloat = 10
    private var isClosing = false
    private let selection = UISelectionFeedbackGenerator()
    var onClosed: () -> Void = {}

    init(source: MessageLiftSource, alignsTrailing: Bool, content: MessageMenuContent) {
        self.source = source
        self.alignsTrailing = alignsTrailing
        self.content = content
        bar = content.reactions.isEmpty ? nil : ReactionBarView(codes: content.reactions, mine: content.myReactions)
        panel = MenuPanelView(sections: content.sections)
        super.init(frame: .zero)

        dim.backgroundColor = .black
        dim.alpha = 0
        backdrop.contentView.addSubview(dim)
        addSubview(backdrop)

        source.snapshot.frame = CGRect(origin: .zero, size: source.frame.size)
        lifted.addSubview(source.snapshot)
        lifted.layer.shadowPath = source.shape
        lifted.layer.shadowColor = UIColor.black.cgColor
        lifted.layer.shadowOpacity = 0
        lifted.layer.shadowRadius = 16
        lifted.layer.shadowOffset = CGSize(width: 0, height: 8)
        addSubview(lifted)

        if let bar { addSubview(bar) }
        addSubview(panel)
        [backdrop, lifted, panel].forEach { $0.isUserInteractionEnabled = false }
        bar?.isUserInteractionEnabled = false

        accessibilityViewIsModal = true
        bar?.onActivate = { [weak self] in self?.perform(.reaction($0)) }
        panel.onActivate = { [weak self] in self?.perform(.row(section: $0, row: $1)) }
        NotificationCenter.default.addObserver(
            self, selector: #selector(closeFromSystem), name: UIApplication.willResignActiveNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("unavailable") }

    // MARK: Presenting

    /// `bottomLimit`: the keyboard's top in window coordinates, which the menu stays above.
    func present(in window: UIWindow, pressedAt press: CGPoint, bottomLimit: CGFloat? = nil) {
        pressOrigin = press
        frame = window.bounds
        window.addSubview(self)
        backdrop.frame = bounds
        dim.frame = bounds

        let start = source.frame
        lifted.bounds = CGRect(origin: .zero, size: start.size)
        lifted.center = CGPoint(x: start.midX, y: start.midY)

        var safe = bounds.inset(by: window.safeAreaInsets).insetBy(dx: 12, dy: 4)
        if let bottomLimit { safe.size.height = min(safe.height, bottomLimit - 6 - safe.minY) }
        let target = liftedFrame(in: safe)
        layoutChrome(around: target, in: safe)

        bar?.alpha = 0
        bar?.transform = popTransform(for: bar, towardBottom: true)
        bar?.prepareEntrance()
        panel.alpha = 0
        panel.transform = popTransform(for: panel, towardBottom: false)

        let scale = target.width / max(start.width, 1)
        UIView.animate(withDuration: 0.5, delay: 0, usingSpringWithDamping: 0.82, initialSpringVelocity: 0) {
            self.lifted.center = CGPoint(x: target.midX, y: target.midY)
            self.lifted.transform = CGAffineTransform(scaleX: scale, y: scale)
        }
        animateShadow(to: 0.22)
        UIViewPropertyAnimator(duration: 0.35, curve: .easeOut) {
            self.backdrop.effect = UIBlurEffect(style: .systemUltraThinMaterial)
            self.dim.alpha = self.traitCollection.userInterfaceStyle == .dark ? 0.25 : 0.06
        }.startAnimation()
        UIView.animate(withDuration: 0.5, delay: 0.03, usingSpringWithDamping: 0.74, initialSpringVelocity: 0) {
            self.bar?.alpha = 1
            self.bar?.transform = .identity
        }
        bar?.animateEntrance()
        UIView.animate(withDuration: 0.5, delay: 0.05, usingSpringWithDamping: 0.8, initialSpringVelocity: 0) {
            self.panel.alpha = 1
            self.panel.transform = .identity
        }
        UIAccessibility.post(notification: .screenChanged, argument: bar ?? panel)
    }

    /// Where the bubble settles: in place when everything fits, else nudged and if need be shrunk.
    private func liftedFrame(in safe: CGRect) -> CGRect {
        let start = source.frame
        let barSpace = bar.map { $0.preferredSize.height + Self.gap } ?? 0
        let panelSpace = panel.preferredSize.height + Self.gap
        let room = max(safe.height - barSpace - panelSpace, 80)
        let scale = min(1, room / max(start.height, 1))
        let size = CGSize(width: start.width * scale, height: start.height * scale)
        let minTop = safe.minY + barSpace
        let maxTop = max(safe.maxY - panelSpace - size.height, minTop)
        let top = min(max(start.minY, minTop), maxTop)
        let originX = alignsTrailing ? start.maxX - size.width : start.minX
        return CGRect(origin: CGPoint(x: originX, y: top), size: size)
    }

    private func layoutChrome(around bubble: CGRect, in safe: CGRect) {
        func originX(width: CGFloat) -> CGFloat {
            let raw = alignsTrailing ? bubble.maxX - width : bubble.minX
            return min(max(raw, safe.minX), safe.maxX - width)
        }
        if let bar {
            let size = bar.preferredSize
            bar.frame = CGRect(x: originX(width: size.width), y: bubble.minY - Self.gap - size.height,
                               width: size.width, height: size.height)
        }
        let size = panel.preferredSize
        panel.frame = CGRect(x: originX(width: size.width), y: bubble.maxY + Self.gap,
                             width: size.width, height: size.height)
    }

    /// Grows out of the bubble's corner nearest to it.
    private func popTransform(for view: UIView?, towardBottom: Bool) -> CGAffineTransform {
        guard let view else { return .identity }
        let dx = (alignsTrailing ? 1 : -1) * view.bounds.width * 0.3
        let dy = (towardBottom ? 1 : -1) * view.bounds.height * 0.35
        return CGAffineTransform(translationX: dx, y: dy).scaledBy(x: 0.35, y: 0.35)
    }

    private func animateShadow(to opacity: Float) {
        let animation = CABasicAnimation(keyPath: "shadowOpacity")
        animation.fromValue = lifted.layer.presentation()?.shadowOpacity ?? lifted.layer.shadowOpacity
        animation.toValue = opacity
        animation.duration = 0.3
        lifted.layer.shadowOpacity = opacity
        lifted.layer.add(animation, forKey: "shadow")
    }

    // MARK: Closing

    func close(then action: (() -> Void)? = nil) {
        guard !isClosing else { return }
        isClosing = true
        action?()
        let start = source.frame
        UIView.animate(withDuration: 0.4, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0,
                       options: .beginFromCurrentState) {
            self.lifted.center = CGPoint(x: start.midX, y: start.midY)
            self.lifted.transform = .identity
            self.bar?.alpha = 0
            self.bar?.transform = CGAffineTransform(scaleX: 0.8, y: 0.8)
            self.panel.alpha = 0
            self.panel.transform = CGAffineTransform(scaleX: 0.8, y: 0.8)
        } completion: { _ in
            self.removeFromSuperview()
            self.onClosed()
        }
        animateShadow(to: 0)
        UIViewPropertyAnimator(duration: 0.3, curve: .easeOut) {
            self.backdrop.effect = nil
            self.dim.alpha = 0
        }.startAnimation()
    }

    @objc private func closeFromSystem() { close() }

    override func accessibilityPerformEscape() -> Bool {
        close()
        return true
    }

    // MARK: Choosing

    /// The long press that opened the menu keeps its touch; the list forwards it here (window coordinates).
    func track(_ point: CGPoint) {
        guard !isClosing, isDragging(at: point) else { return }
        setHighlight(target(at: point), haptic: true)
    }

    func release(at point: CGPoint) {
        guard !isClosing else { return }
        let chosen = isDragging(at: point) ? target(at: point) : nil
        pressOrigin = nil
        setHighlight(nil, haptic: false)
        if let chosen { perform(chosen) }
    }

    private func isDragging(at point: CGPoint) -> Bool {
        guard let origin = pressOrigin else { return true }
        guard hypot(point.x - origin.x, point.y - origin.y) > Self.dragThreshold else { return false }
        pressOrigin = nil
        return true
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        bounds.contains(point) ? self : nil
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let point = touches.first?.location(in: self) else { return }
        let hit = target(at: point)
        touchBeganOnItem = hit != nil
        setHighlight(hit, haptic: false)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let point = touches.first?.location(in: self), touchBeganOnItem else { return }
        setHighlight(target(at: point), haptic: true)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let point = touches.first?.location(in: self) else { return }
        let chosen = target(at: point)
        setHighlight(nil, haptic: false)
        if let chosen {
            perform(chosen)
        } else if !touchBeganOnItem {
            close()
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        setHighlight(nil, haptic: false)
    }

    private func target(at point: CGPoint) -> Target? {
        if let bar, let index = bar.slot(at: convert(point, to: bar)) { return .reaction(index) }
        if let (section, row) = panel.row(at: convert(point, to: panel)) { return .row(section: section, row: row) }
        return nil
    }

    private func setHighlight(_ target: Target?, haptic: Bool) {
        guard target != highlighted else { return }
        mark(highlighted, on: false)
        highlighted = target
        mark(target, on: true)
        if haptic, target != nil { selection.selectionChanged() }
    }

    private func mark(_ target: Target?, on: Bool) {
        switch target {
        case .reaction(let index): bar?.setHighlighted(index, on)
        case .row(let section, let row): panel.setHighlighted(section, row, on)
        case nil: break
        }
    }

    private func perform(_ target: Target) {
        switch target {
        case .reaction(let index) where index < content.reactions.count:
            let code = content.reactions[index]
            let react = content.react
            close { react(code) }
        case .reaction:
            close(then: content.moreReactions)
        case .row(let section, let row):
            close(then: content.sections[section][row].run)
        }
    }
}

// MARK: - Material

@MainActor
private enum MenuMaterial {
    /// Liquid Glass where the system has it; the thick blur menus used before it elsewhere.
    static func make() -> UIVisualEffectView {
        if #available(iOS 26.0, *) {
            return UIVisualEffectView(effect: UIGlassEffect(style: .regular))
        }
        let view = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
        view.clipsToBounds = true
        view.layer.cornerCurve = .continuous
        return view
    }

    /// `radius` nil makes a capsule.
    static func round(_ view: UIVisualEffectView, radius: CGFloat?) {
        if #available(iOS 26.0, *) {
            view.cornerConfiguration = radius.map { .corners(radius: .fixed($0)) } ?? .capsule()
        } else {
            view.layer.cornerRadius = radius ?? view.bounds.height / 2
        }
    }
}

// MARK: - Reaction bar

private final class ReactionBarView: UIView {

    private static let slotSide: CGFloat = 46
    private static let emojiSide: CGFloat = 34
    private static let inset: CGFloat = 6

    private let material = MenuMaterial.make()
    private var slots: [UIView] = []
    var onActivate: (Int) -> Void = { _ in }

    var preferredSize: CGSize {
        CGSize(width: Self.inset * 2 + Self.slotSide * CGFloat(slots.count), height: Self.slotSide + Self.inset * 2)
    }

    init(codes: [String], mine: Set<String>) {
        super.init(frame: .zero)
        addSubview(material)
        for (index, code) in codes.enumerated() {
            let slot = makeSlot(label: "贴 \(code)", index: index)
            if mine.contains(code) {
                let ring = UIView(frame: CGRect(x: 3, y: 3, width: Self.slotSide - 6, height: Self.slotSide - 6))
                ring.backgroundColor = tintColor.withAlphaComponent(0.22)
                ring.layer.cornerRadius = (Self.slotSide - 6) / 2
                slot.addSubview(ring)
                slot.accessibilityTraits.insert(.selected)
            }
            let image = UIImageView(image: QuickEmoji.image(for: code))
            image.contentMode = .scaleAspectFit
            let offset = (Self.slotSide - Self.emojiSide) / 2
            image.frame = CGRect(x: offset, y: offset, width: Self.emojiSide, height: Self.emojiSide)
            slot.addSubview(image)
        }
        let more = makeSlot(label: "更多表情", index: codes.count)
        let symbol = UIImageView(image: UIImage(
            systemName: "face.smiling", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .medium)))
        symbol.tintColor = .secondaryLabel
        symbol.contentMode = .center
        symbol.frame = more.bounds
        more.addSubview(symbol)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("unavailable") }

    private func makeSlot(label: String, index: Int) -> UIView {
        let slot = MenuActivatableView(frame: CGRect(x: 0, y: 0, width: Self.slotSide, height: Self.slotSide))
        slot.accessibilityLabel = label
        slot.activate = { [weak self] in self?.onActivate(index) }
        addSubview(slot)
        slots.append(slot)
        return slot
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        material.frame = bounds
        MenuMaterial.round(material, radius: nil)
        for (index, slot) in slots.enumerated() {
            slot.center = CGPoint(x: Self.inset + Self.slotSide * (CGFloat(index) + 0.5), y: bounds.midY)
        }
    }

    func slot(at point: CGPoint) -> Int? {
        guard bounds.insetBy(dx: 0, dy: -10).contains(point), !slots.isEmpty else { return nil }
        let index = Int((point.x - Self.inset) / Self.slotSide)
        return min(max(index, 0), slots.count - 1)
    }

    func setHighlighted(_ index: Int, _ on: Bool) {
        guard slots.indices.contains(index) else { return }
        UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.6, initialSpringVelocity: 0) {
            self.slots[index].transform = on
                ? CGAffineTransform(translationX: 0, y: -8).scaledBy(x: 1.3, y: 1.3)
                : .identity
        }
    }

    func prepareEntrance() {
        slots.forEach {
            $0.alpha = 0
            $0.transform = CGAffineTransform(scaleX: 0.3, y: 0.3)
        }
    }

    func animateEntrance() {
        for (index, slot) in slots.enumerated() {
            UIView.animate(withDuration: 0.45, delay: 0.06 + 0.025 * Double(index),
                           usingSpringWithDamping: 0.6, initialSpringVelocity: 0) {
                slot.alpha = 1
                slot.transform = .identity
            }
        }
    }
}

// MARK: - Action panel

private final class MenuPanelView: UIView {

    private static let rowHeight: CGFloat = 44
    private static let sectionGap: CGFloat = 9
    private static let inset: CGFloat = 6

    private let material = MenuMaterial.make()
    private var rows: [[MenuRowView]] = []
    private var separators: [UIView] = []
    var onActivate: (Int, Int) -> Void = { _, _ in }

    var preferredSize: CGSize {
        let titles = rows.joined().map(\.titleWidth).max() ?? 0
        let width = min(max(titles + MenuRowView.titleLeading + 28, 200), 280)
        let count = CGFloat(rows.joined().count)
        let gaps = CGFloat(max(rows.count - 1, 0)) * Self.sectionGap
        return CGSize(width: width, height: Self.inset * 2 + count * Self.rowHeight + gaps)
    }

    init(sections: [[MessageMenuItem]]) {
        super.init(frame: .zero)
        addSubview(material)
        for (sectionIndex, section) in sections.enumerated() {
            if sectionIndex > 0 {
                let line = UIView()
                line.backgroundColor = .separator
                addSubview(line)
                separators.append(line)
            }
            rows.append(section.enumerated().map { rowIndex, item in
                let row = MenuRowView(item: item)
                row.activate = { [weak self] in self?.onActivate(sectionIndex, rowIndex) }
                addSubview(row)
                return row
            })
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("unavailable") }

    override func layoutSubviews() {
        super.layoutSubviews()
        material.frame = bounds
        MenuMaterial.round(material, radius: 26)
        var top = Self.inset
        for (index, section) in rows.enumerated() {
            if index > 0 {
                separators[index - 1].frame = CGRect(
                    x: 20, y: top + Self.sectionGap / 2, width: bounds.width - 40,
                    height: 1 / max(traitCollection.displayScale, 1))
                top += Self.sectionGap
            }
            for row in section {
                row.frame = CGRect(x: Self.inset, y: top, width: bounds.width - Self.inset * 2, height: Self.rowHeight)
                top += Self.rowHeight
            }
        }
    }

    func row(at point: CGPoint) -> (Int, Int)? {
        for (section, views) in rows.enumerated() {
            if let row = views.firstIndex(where: { $0.frame.contains(point) }) { return (section, row) }
        }
        return nil
    }

    func setHighlighted(_ section: Int, _ row: Int, _ on: Bool) {
        guard rows.indices.contains(section), rows[section].indices.contains(row) else { return }
        rows[section][row].setHighlighted(on)
    }
}

private class MenuActivatableView: UIView {
    var activate: () -> Void = {}

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("unavailable") }

    override func accessibilityActivate() -> Bool {
        activate()
        return true
    }
}

private final class MenuRowView: MenuActivatableView {

    static let titleLeading: CGFloat = 50

    private let highlight = UIView()
    private let icon = UIImageView()
    private let title = UILabel()

    var titleWidth: CGFloat { title.intrinsicContentSize.width }

    init(item: MessageMenuItem) {
        super.init(frame: .zero)
        let color: UIColor = item.isDestructive ? .systemRed : .label
        highlight.backgroundColor = UIColor.label.withAlphaComponent(0.1)
        highlight.layer.cornerRadius = 16
        highlight.layer.cornerCurve = .continuous
        highlight.alpha = 0
        addSubview(highlight)
        icon.image = UIImage(systemName: item.symbol,
                             withConfiguration: UIImage.SymbolConfiguration(textStyle: .body, scale: .medium))
        icon.tintColor = color
        icon.contentMode = .center
        addSubview(icon)
        title.text = item.title
        title.font = .preferredFont(forTextStyle: .body)
        title.adjustsFontForContentSizeCategory = true
        title.textColor = color
        addSubview(title)
        accessibilityLabel = item.title
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("unavailable") }

    override func layoutSubviews() {
        super.layoutSubviews()
        highlight.frame = bounds
        icon.frame = CGRect(x: 10, y: 0, width: 30, height: bounds.height)
        title.frame = CGRect(
            x: Self.titleLeading, y: 0, width: bounds.width - Self.titleLeading - 12, height: bounds.height)
    }

    func setHighlighted(_ on: Bool) {
        UIView.animate(withDuration: on ? 0.08 : 0.25) { self.highlight.alpha = on ? 1 : 0 }
    }
}
