import UIKit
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
        XCTAssertTrue(app.buttons["粘贴"].exists)
        XCTAssertTrue(app.buttons["拷贝"].exists)
        XCTAssertTrue(app.buttons["剪切"].exists)
        XCTAssertTrue(app.buttons["全选"].exists)
        XCTAssertFalse(app.menuItems["Copy"].exists)
        XCTAssertFalse(app.menuItems["Paste"].exists)
        XCTAssertFalse(app.buttons["Copy"].exists)
        XCTAssertFalse(app.buttons["Paste"].exists)
    }

    @MainActor
    func testCollapsedCaretShowsSystemPasteMenu() {
        UIPasteboard.general.string = "paste-from-ui-test"
        let app = XCUIApplication()
        app.launchArguments += ["-ComposerPreview", "keyboard"]
        app.launch()

        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        editor.tap()

        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 10), "Software keyboard did not appear")
        XCTAssertFalse(app.buttons["添加链接"].exists)

        editor.tap()
        let pasteVisible =
            app.staticTexts["Paste"].waitForExistence(timeout: 5)
            || app.staticTexts["粘贴"].waitForExistence(timeout: 2)
            || app.menuItems["Paste"].waitForExistence(timeout: 1)
            || app.menuItems["粘贴"].waitForExistence(timeout: 1)
        XCTAssertTrue(pasteVisible, "Collapsed caret did not offer system paste")
        XCTAssertFalse(app.buttons["添加链接"].exists)
        XCTAssertFalse(app.buttons["拷贝"].exists)
        addScreenshot(named: "single-row-caret-paste-menu")
    }

    @MainActor
    private func addScreenshot(named name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
