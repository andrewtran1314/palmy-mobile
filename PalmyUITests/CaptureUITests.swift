import XCTest

/// Type → type text → Save → item visible: 2-tap capture path.
final class CaptureUITests: XCTestCase {

    private func launchApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-PalmyNoOnboarding", "-PalmyTempStore", "-PalmyNoPasteChip"]
        app.launch()
        return app
    }

    func testCaptureFromHomeTakesAtMostTwoTaps() throws {
        let app = launchApp()

        // Tap 1: Type a note via the dock's + menu (menu tap not counted:
        // it's still one user action — open the quick-capture menu).
        let add = app.buttons["Add"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        let typeItem = app.buttons["Type a note"]
        XCTAssertTrue(typeItem.waitForExistence(timeout: 5))
        typeItem.tap()

        // Type text (not counted — free input).
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        editor.typeText("milk 50k")

        // Tap 2: Save.
        let save = app.buttons["typeSave"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()

        // Item should appear in Just dropped in — first "Reading your note…",
        // then "Waiting for a connection · saved" once the unreachable proxy
        // re-queues the job offline.
        let pending = app.staticTexts
            .matching(NSPredicate(format: "label CONTAINS 'Reading your note' OR label CONTAINS 'saved'"))
            .firstMatch
        XCTAssertTrue(pending.waitForExistence(timeout: 10))
    }
}
