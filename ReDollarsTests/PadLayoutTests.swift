import CoreGraphics
import Testing
@testable import ReDollars

@Suite("Pad layout helpers")
struct PadLayoutTests {

    @Test func hardwareReturnSends() {
        #expect(ComposerReturnKey.shouldSend(
            replacement: "\n", hasMarkedText: false, hardwareKeyboard: true, shiftHeld: false))
    }

    @Test func softwareReturnDoesNotSend() {
        #expect(!ComposerReturnKey.shouldSend(
            replacement: "\n", hasMarkedText: false, hardwareKeyboard: false, shiftHeld: false))
    }

    @Test func markedTextReturnDoesNotSend() {
        #expect(!ComposerReturnKey.shouldSend(
            replacement: "\n", hasMarkedText: true, hardwareKeyboard: true, shiftHeld: false))
    }

    @Test func shiftReturnDoesNotSend() {
        #expect(!ComposerReturnKey.shouldSend(
            replacement: "\n", hasMarkedText: false, hardwareKeyboard: true, shiftHeld: true))
    }

    @Test func sidebarListsExistingDestinationsOnly() {
        #expect(PadDestination.allCases.map(\.rawValue) == [
            "chat", "notifications", "search", "gallery", "listen", "settings",
        ])
    }

    @Test func padColumnCapsComposerAndChatAtReadableWidth() {
        #expect(PadChatColumn.width(available: 1056, padLayout: true) == 720)
        #expect(PadChatColumn.width(available: 600, padLayout: true) == 600)
        #expect(PadChatColumn.width(available: 1056, padLayout: false) == 1056)
    }

    @Test func composerClearanceUsesTheLargerBottomInset() {
        #expect(KeyboardGeometry.bottomClearance(keyboardOverlap: 0, restingBottomSafeArea: 34) == 34)
        #expect(KeyboardGeometry.bottomClearance(keyboardOverlap: 336, restingBottomSafeArea: 34) == 336)
        #expect(KeyboardGeometry.bottomClearance(keyboardOverlap: 20, restingBottomSafeArea: 34) == 34)
    }
}
