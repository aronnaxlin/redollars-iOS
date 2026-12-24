import Combine
import GameController
import SwiftUI
import UIKit

/// Keyboard frame helpers that stay correct in Split View / Stage Manager.
///
/// `keyboardFrameEndUserInfoKey` is in **screen** coordinates. Comparing `minY` with
/// `screen.bounds.height` assumes the app window fills the screen — true on a full-screen
/// iPhone, false when the iPad window is a split pane or a floating Stage Manager window.
enum KeyboardGeometry {

    /// Top of the software keyboard in the given window, or `nil` when the keyboard
    /// does not overlap that window (hidden, hardware keyboard, or another scene).
    static func visibleTop(ofScreenKeyboard frame: CGRect, in window: UIWindow) -> CGFloat? {
        let converted = window.convert(frame, from: window.screen.coordinateSpace)
        let overlap = window.bounds.intersection(converted)
        guard overlap.height > 1, overlap.width > 1 else { return nil }
        return converted.minY
    }

    /// How far the software keyboard covers the bottom of `window`, in points.
    /// Zero when the keyboard is hidden or belongs to another scene.
    static func overlapHeight(ofScreenKeyboard frame: CGRect, in window: UIWindow) -> CGFloat {
        guard let top = visibleTop(ofScreenKeyboard: frame, in: window) else { return 0 }
        return max(0, window.bounds.maxY - top)
    }

    /// Bottom clearance for the composer: the larger of the keyboard overlap and the
    /// resting home-indicator inset. The two are alternatives, never added.
    static func bottomClearance(keyboardOverlap: CGFloat, restingBottomSafeArea: CGFloat) -> CGFloat {
        max(keyboardOverlap, restingBottomSafeArea)
    }

    /// Home-indicator inset of `window`, ignoring any keyboard contribution to the safe area.
    static func restingBottomSafeArea(of window: UIWindow) -> CGFloat {
        let safeBottom = window.safeAreaInsets.bottom
        // When the keyboard is up, some OS versions fold its height into the window safe area.
        // The home indicator is never that tall; keep the last resting value by returning 0
        // so the caller can retain the previous inset.
        if safeBottom > 100 { return 0 }
        return safeBottom
    }
}

/// Publishes keyboard overlap and the resting bottom safe area for the host window.
@MainActor
final class KeyboardOverlapModel: ObservableObject {
    @Published private(set) var overlap: CGFloat = 0
    @Published private(set) var restingBottomSafeArea: CGFloat = 0
    @Published private(set) var animationDuration: Double = 0

    var clearance: CGFloat {
        KeyboardGeometry.bottomClearance(
            keyboardOverlap: overlap,
            restingBottomSafeArea: restingBottomSafeArea
        )
    }

    private weak var window: UIWindow?
    private nonisolated(unsafe) var observers: [NSObjectProtocol] = []

    func attach(window: UIWindow?) {
        guard let window else { return }
        if self.window !== window {
            self.window = window
        }
        refreshRestingSafeArea()
        startObservingIfNeeded()
    }

    private func startObservingIfNeeded() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            UIResponder.keyboardWillChangeFrameNotification,
            UIResponder.keyboardWillHideNotification,
            UIResponder.keyboardDidChangeFrameNotification,
        ]
        for name in names {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let hiding = note.name == UIResponder.keyboardWillHideNotification
                let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue ?? .zero
                let duration = (
                    note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber
                )?.doubleValue ?? 0
                MainActor.assumeIsolated {
                    self?.handle(hiding: hiding, frame: frame, duration: duration)
                }
            }
            observers.append(token)
        }
    }

    private func handle(hiding: Bool, frame: CGRect, duration: Double) {
        guard let window else { return }
        if animationDuration != duration {
            animationDuration = duration
        }
        if hiding {
            if overlap != 0 { overlap = 0 }
            refreshRestingSafeArea()
            return
        }
        let nextOverlap = KeyboardGeometry.overlapHeight(ofScreenKeyboard: frame, in: window)
        if overlap != nextOverlap {
            overlap = nextOverlap
        }
        refreshRestingSafeArea()
    }

    private func refreshRestingSafeArea() {
        guard let window else { return }
        let measured = KeyboardGeometry.restingBottomSafeArea(of: window)
        if measured > 0 || overlap == 0 {
            if restingBottomSafeArea != measured {
                restingBottomSafeArea = measured
            }
        }
    }

    deinit {
        for token in observers {
            NotificationCenter.default.removeObserver(token)
        }
    }
}

/// Host view that binds `KeyboardOverlapModel` to the window that contains the composer.
struct KeyboardOverlapReader: UIViewRepresentable {
    @ObservedObject var model: KeyboardOverlapModel

    func makeUIView(context: Context) -> WindowAttachView {
        let view = WindowAttachView()
        view.onWindow = { [weak model] window in
            // Defer so window attachment does not publish during a SwiftUI update.
            DispatchQueue.main.async {
                model?.attach(window: window)
            }
        }
        return view
    }

    func updateUIView(_ uiView: WindowAttachView, context: Context) {
        uiView.onWindow = { [weak model] window in
            DispatchQueue.main.async {
                model?.attach(window: window)
            }
        }
    }

    final class WindowAttachView: UIView {
        var onWindow: ((UIWindow?) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onWindow?(window)
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            onWindow?(window)
        }
    }
}

/// Pins the composer stack to `windowBottom - clearance`.
///
/// SwiftUI may still shorten the chat for the keyboard. This host places the
/// stack from the window bottom, so that lift is not added on top of the
/// clearance. The stack grows upward; its bottom edge stays on the clearance.
struct ComposerWindowPin<Content: View>: UIViewRepresentable {
    var clearance: CGFloat
    var columnWidth: CGFloat?
    var animationDuration: Double
    var content: Content
    var onTopChange: (CGFloat) -> Void = { _ in }
    var onBottomChange: (CGFloat) -> Void = { _ in }

    func makeUIView(context: Context) -> ComposerPinView {
        let view = ComposerPinView()
        view.onTopChange = onTopChange
        view.onBottomChange = onBottomChange
        view.update(
            content: AnyView(content),
            clearance: clearance,
            columnWidth: columnWidth,
            animationDuration: 0
        )
        return view
    }

    func updateUIView(_ view: ComposerPinView, context: Context) {
        view.onTopChange = onTopChange
        view.onBottomChange = onBottomChange
        view.update(
            content: AnyView(content),
            clearance: clearance,
            columnWidth: columnWidth,
            animationDuration: animationDuration
        )
    }

    final class ComposerPinView: UIView {
        var onTopChange: ((CGFloat) -> Void)?
        var onBottomChange: ((CGFloat) -> Void)?

        private let host = ComposerHostController(rootView: AnyView(EmptyView()))
        private var clearance: CGFloat = 0
        private var columnWidth: CGFloat?
        private var animationDuration: Double = 0
        private var laidOutClearance: CGFloat = -1
        private var laidOutHeight: CGFloat = -1
        private var positioning = false
        private var pendingAnimation = false
        private var lastReportedTop: CGFloat = -1
        private var lastReportedBottom: CGFloat = -1

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            clipsToBounds = false
            isOpaque = false
            host.view.backgroundColor = .clear
            host.safeAreaRegions = .container
            host.sizingOptions = .intrinsicContentSize
            host.onContentLayout = { [weak self] in
                guard let self else { return }
                let height = self.host.view.intrinsicContentSize.height
                if height > 1, abs(height - self.laidOutHeight) > 0.5 {
                    self.setNeedsLayout()
                }
            }
            addSubview(host.view)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            attachHostIfNeeded()
            allowOverflow()
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            attachHostIfNeeded()
            allowOverflow()
            let animated = pendingAnimation
            pendingAnimation = false
            positionComposer(animated: animated)
        }

        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            host.view.frame.contains(point)
        }

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            guard host.view.frame.contains(point) else { return nil }
            let local = convert(point, to: host.view)
            return host.view.hitTest(local, with: event) ?? host.view
        }

        func update(
            content: AnyView,
            clearance: CGFloat,
            columnWidth: CGFloat?,
            animationDuration: Double
        ) {
            host.rootView = content
            let clearanceChanged = abs(clearance - self.clearance) > 0.5
            self.clearance = clearance
            self.columnWidth = columnWidth
            self.animationDuration = animationDuration
            attachHostIfNeeded()
            pendingAnimation = clearanceChanged && animationDuration > 0
            setNeedsLayout()
        }

        private func attachHostIfNeeded() {
            guard host.parent == nil, let controller = nearestViewController() else { return }
            controller.addChild(host)
            host.didMove(toParent: controller)
        }

        private func nearestViewController() -> UIViewController? {
            var responder: UIResponder? = self
            while let current = responder {
                if let controller = current as? UIViewController, controller !== host {
                    return controller
                }
                responder = current.next
            }
            return nil
        }

        /// Let the composer draw to the window bottom when an ancestor is shorter.
        /// Do not change this view's frame here; SwiftUI owns that frame, and
        /// rewriting it during layout spins the main thread.
        private func allowOverflow() {
            var current: UIView? = self
            while let view = current {
                view.clipsToBounds = false
                if view is UIWindow { break }
                current = view.superview
            }
        }

        private func positionComposer(animated: Bool) {
            guard !positioning, let window, bounds.width > 1 else { return }
            positioning = true
            defer { positioning = false }

            let width = min(columnWidth ?? bounds.width, bounds.width)
            // Read the height SwiftUI already laid out. Calling sizeThatFits here
            // re-enters the view graph and spins updateUIView.
            var height = host.view.intrinsicContentSize.height
            if height < 1 || height > 2000 {
                height = host.view.bounds.height
            }
            height = max(height, 1)
            let windowBottom = convert(CGPoint(x: 0, y: window.bounds.maxY), from: window).y
            let frame = CGRect(
                x: (bounds.width - width) / 2,
                y: windowBottom - clearance - height,
                width: width,
                height: height
            )
            let heightChanged = abs(height - laidOutHeight) > 0.5
            let frameChanged = abs(host.view.frame.minY - frame.minY) > 0.5
                || abs(host.view.frame.height - frame.height) > 0.5
                || abs(host.view.frame.width - frame.width) > 0.5
            if !frameChanged, !animated {
                laidOutClearance = clearance
                laidOutHeight = height
                reportGeometry()
                return
            }
            let apply = {
                self.host.view.frame = frame
                self.laidOutClearance = self.clearance
                self.laidOutHeight = height
                self.reportGeometry()
            }
            if animated, laidOutClearance >= 0, !heightChanged {
                UIView.animate(
                    withDuration: animationDuration,
                    delay: 0,
                    options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction],
                    animations: apply
                )
            } else {
                apply()
            }
        }

        private func reportGeometry() {
            let frame = host.view.convert(host.view.bounds, to: nil)
            let top = frame.minY
            let bottom = frame.maxY
            guard abs(top - lastReportedTop) > 0.5 || abs(bottom - lastReportedBottom) > 0.5 else { return }
            lastReportedTop = top
            lastReportedBottom = bottom
            // Defer so layout does not publish SwiftUI state during a view update.
            DispatchQueue.main.async { [weak self] in
                self?.onTopChange?(top)
                self?.onBottomChange?(bottom)
            }
        }
    }

    final class ComposerHostController: UIHostingController<AnyView> {
        var onContentLayout: (() -> Void)?

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            onContentLayout?()
        }
    }
}

/// Readable chat column on iPad. The composer must use this same width when the
/// software keyboard is up; otherwise the input bar stretches across the detail pane.
enum PadChatColumn {
    static let maxWidth: CGFloat = 720

    static func width(available: CGFloat, padLayout: Bool) -> CGFloat {
        guard padLayout else { return available }
        return min(maxWidth, max(available, 0))
    }
}

/// Whether a hardware keyboard is attached. Used so Return sends, while the
/// software keyboard still inserts a newline (the send button remains the touch path).
enum HardwareKeyboard {
    static var isAttached: Bool { GCKeyboard.coalesced != nil }
}

/// Return-to-send decision, kept free of UIKit so tests can cover IME and Shift.
enum ComposerReturnKey {
    /// Hardware Return sends. Shift-Return inserts a newline. Marked text means the
    /// IME is still composing, so Return must reach the text view.
    static func shouldSend(
        replacement: String,
        hasMarkedText: Bool,
        hardwareKeyboard: Bool,
        shiftHeld: Bool
    ) -> Bool {
        replacement == "\n" && !hasMarkedText && hardwareKeyboard && !shiftHeld
    }
}
