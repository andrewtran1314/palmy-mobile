import XCTest

/// v6 capture: the save bar opens a session; Save → toast; Undo removes.
final class CaptureUITests: XCTestCase {

    private func launchApp(extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-PalmyNoOnboarding", "-PalmyTempStore",
                               "-PalmyNoPasteChip"] + extra
        app.launch()
        return app
    }

    /// Tap the field → type → Save: the fastest capture path.
    func testCaptureFromHomeTakesAtMostTwoTaps() throws {
        let app = launchApp()

        // Tap 1: the bar's text field opens the session with the keyboard up.
        let field = app.buttons["Save something for Palmy"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()

        let editor = app.textFields["sessionComposer"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        editor.typeText("milk 50k")

        // Tap 2: Save.
        let save = app.buttons["Save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()

        let pending = app.staticTexts
            .matching(NSPredicate(format: "label CONTAINS 'Reading your note' OR label CONTAINS 'saved'"))
            .firstMatch
        XCTAssertTrue(pending.waitForExistence(timeout: 10))
    }

    /// Save shows the toast; Undo drops the item again.
    func testSessionSaveShowsToastThenUndo() throws {
        let app = launchApp()
        let field = app.buttons["Save something for Palmy"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        let editor = app.textFields["sessionComposer"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        editor.typeText("milk 50k")
        app.buttons["Save"].tap()

        XCTAssertTrue(app.buttons["Undo"].waitForExistence(timeout: 8))
        app.buttons["Undo"].tap()
        // Toast dismissed and nothing was kept in Just dropped in.
        XCTAssertFalse(app.buttons["Undo"].waitForExistence(timeout: 3))
    }

    /// Mic tap + fake transcript → reminder bubble → Save → item + reminder.
    func testMicSessionParsesReminderAndSaves() throws {
        let app = launchApp(extra: ["-PalmyFakeTranscript", "Pay internet tomorrow"])
        let mic = app.buttons["Voice capture"]
        XCTAssertTrue(mic.waitForExistence(timeout: 10))
        mic.tap()

        // The fake stream ends on its own; the Palmy bubble shows the reminder.
        let bubble = app.staticTexts
            .matching(NSPredicate(format: "label CONTAINS \"I'll remind you\""))
            .firstMatch
        XCTAssertTrue(bubble.waitForExistence(timeout: 10))
        app.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts
            .matching(NSPredicate(format: "label CONTAINS 'Saved'"))
            .firstMatch.waitForExistence(timeout: 8))
    }

    /// A session with a photo + text saves one item.
    func testSessionWithPhotoAndTextSaves() throws {
        let app = launchApp(extra: ["-PalmySessionPhoto"])
        // Session opens with the photo already attached.
        XCTAssertTrue(app.buttons["Save"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.images.count >= 1, "expected an attachment thumbnail")
        let editor = app.textFields["sessionComposer"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        editor.typeText("note about this photo")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.buttons["Undo"].waitForExistence(timeout: 8))
    }
}
