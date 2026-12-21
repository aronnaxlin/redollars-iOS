import XCTest

final class ComposerKeyboardTests: XCTestCase {
    @MainActor
    func testSingleRowStaysAboveKeyboardWhenSelectingText() {
        let app = XCUIApplication()
        app.launchArguments += ["-ComposerPreview", "keyboard"]
        app.launch()

        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        let word = editor.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: 20, dy: 0))
        word.tap()

        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 10), "Software keyboard did not appear")
        let formatButton = app.buttons["添加链接"]
        XCTAssertFalse(formatButton.exists)

        let initialEditor = editor.frame
        let initialKeyboard = keyboard.frame
        addScreenshot(named: "single-row-before-selection")

        word.doubleTap()

        XCTAssertTrue(formatButton.waitForExistence(timeout: 5), "Selecting text did not open the formatting toolbar")
        XCTAssertTrue(keyboard.exists)
        let selectedEditor = editor.frame
        let selectedKeyboard = keyboard.frame
        addScreenshot(named: "single-row-after-selection")

        let initialGap = initialKeyboard.minY - initialEditor.maxY
        let selectedGap = selectedKeyboard.minY - selectedEditor.maxY
        print("Composer gap before/after selection: \(initialGap) pt / \(selectedGap) pt")
        print("Composer bottom before/after selection: \(initialEditor.maxY) pt / \(selectedEditor.maxY) pt")

        XCTAssertEqual(selectedEditor.minY, initialEditor.minY, accuracy: 1)
        XCTAssertEqual(selectedEditor.maxY, initialEditor.maxY, accuracy: 1)
        XCTAssertGreaterThanOrEqual(initialGap, 10)
        XCTAssertGreaterThanOrEqual(selectedGap, 10)
        XCTAssertLessThan(formatButton.frame.maxY, selectedEditor.minY)
    }

    @MainActor
    private func addScreenshot(named name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
