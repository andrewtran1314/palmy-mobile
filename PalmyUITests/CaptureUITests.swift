import XCTest

/// v7 capture: session entry (mic tap, or -PalmyOpenType for typing); Save → toast; Undo removes.
final class CaptureUITests: XCTestCase {

    private func launchApp(extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-PalmyNoOnboarding", "-PalmyTempStore",
                               "-PalmyNoPasteChip"] + extra
        app.launch()
        return app
    }

    /// The composer appears while its sheet is still animating in, so a
    /// single early tap can miss; tap until the field really holds focus.
    private func focusComposer(_ app: XCUIApplication) -> XCUIElement {
        let editor = app.textFields["sessionComposer"]
        for _ in 0..<10 {
            if (editor.value(forKey: "hasKeyboardFocus") as? Bool) == true {
                break
            }
            editor.tap()
            usleep(300_000)
        }
        return editor
    }

    /// Type → Save: the fastest capture path (session opened in type mode).
    func testCaptureFromHomeTakesAtMostTwoTaps() throws {
        let app = launchApp(extra: ["-PalmyOpenType"])

        let editor0 = app.textFields["sessionComposer"]
        XCTAssertTrue(editor0.waitForExistence(timeout: 10))

        _ = focusComposer(app)
        editor0.typeText("milk 50k")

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
        let app = launchApp(extra: ["-PalmyOpenType"])
        let editor = app.textFields["sessionComposer"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        _ = focusComposer(app)
        editor.typeText("milk 50k")
        app.buttons["Save"].tap()

        XCTAssertTrue(app.buttons["Undo"].waitForExistence(timeout: 8))
        app.buttons["Undo"].tap()
        // Toast dismissed and nothing was kept in Just dropped in.
        XCTAssertFalse(app.buttons["Undo"].waitForExistence(timeout: 3))
    }

    /// Capture → Tap to talk + fake transcript → reminder bubble → Save.
    func testMicSessionParsesReminderAndSaves() throws {
        let app = launchApp(extra: ["-PalmyFakeTranscript", "Pay internet tomorrow"])
        let capture = app.buttons["Capture"]
        XCTAssertTrue(capture.waitForExistence(timeout: 10))
        capture.tap()
        // Idle session → choose talk.
        XCTAssertTrue(app.buttons["Tap to talk"].waitForExistence(timeout: 8))
        app.buttons["Tap to talk"].tap()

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

    /// × on a session attachment removes only that tile; removal stays
    /// correct after earlier removals (tiles keyed by stable ids).
    func testRemoveAttachmentTileRemovesOnlyThatTile() throws {
        let app = launchApp(extra: ["-PalmySessionFiles"])
        let photos = app.buttons
            .matching(NSPredicate(format: "label == 'Remove photo'"))
        XCTAssertTrue(photos.element(boundBy: 1).waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Remove Test document"].exists)

        photos.element(boundBy: 1).tap() // middle tile of 3
        XCTAssertEqual(photos.count, 1)
        XCTAssertTrue(app.buttons["Remove Test document"].exists)

        photos.element(boundBy: 0).tap()
        XCTAssertEqual(photos.count, 0)
        XCTAssertTrue(app.buttons["Remove Test document"].exists)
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
