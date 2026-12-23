import GameController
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
