import XCTest

/// v7 capture: session entry (mic tap, or -PalmyOpenType for typing); Save → toast; Undo removes.
final class CaptureUITests: XCTestCase {

    private func launchApp(extra: [String] = [], formattedTranscript: String? = nil,
                           formattedPhrase: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-PalmyNoOnboarding", "-PalmyTempStore",
                               "-PalmyNoPasteChip"] + extra
        if let formattedTranscript {
            app.launchEnvironment["PALMY_CAPTURE_FORMAT_FIXTURE"] = formattedTranscript
        }
        if let formattedPhrase {
            app.launchEnvironment["PALMY_CAPTURE_PHRASE_FIXTURE"] = formattedPhrase
        }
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

    func testMicAutomaticallyFormatsVietnameseInComposer() {
        let formatted = "Tôi sẽ gửi báo cáo sáng mai.\n\nReview sprint."
        let app = launchApp(extra: ["-PalmyFakeTranscript", "toi se gui bao cao sang mai review sprint",
                                    "-PalmyForceDark"], formattedTranscript: formatted)
        XCTAssertTrue(app.buttons["Capture"].waitForExistence(timeout: 10))
        app.buttons["Capture"].tap()
        XCTAssertTrue(app.buttons["Tap to talk"].waitForExistence(timeout: 8))
        app.buttons["Tap to talk"].tap()
        let composer = app.textFields["sessionComposer"]
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", formatted),
                                                 object: composer)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 10), .completed)
        XCTAssertFalse(app.staticTexts["captureTranscriptFormatting"].exists)
        XCTAssertFalse(app.buttons["Refine with AI"].exists)
        XCTAssertTrue(app.buttons["sessionSave"].isEnabled)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "capture-mic-auto-format"
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testMicKeepsRawTranscriptIfAutomaticFormattingFails() {
        let raw = "toi se gui bao cao"
        let app = launchApp(extra: ["-PalmyFakeTranscript", raw, "-PalmyFailCaptureFormat"])
        XCTAssertTrue(app.buttons["Capture"].waitForExistence(timeout: 10))
        app.buttons["Capture"].tap()
        XCTAssertTrue(app.buttons["Tap to talk"].waitForExistence(timeout: 8))
        app.buttons["Tap to talk"].tap()
        XCTAssertTrue(app.buttons["Dictate"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.textFields["sessionComposer"].value as? String, raw)
        XCTAssertTrue(app.buttons["sessionSave"].isEnabled)
    }

    func testMicSettlesAPhraseOnPauseAndKeepsListening() {
        let app = launchApp(extra: ["-PalmyFakeTranscript",
                                    "xin chao moi nguoi | chuc mot ngay tot lanh va hen gap lai vao ngay mai",
                                    "-PalmyForceDark"], formattedPhrase: "Xin chào mọi người!")
        XCTAssertTrue(app.buttons["Capture"].waitForExistence(timeout: 10))
        app.buttons["Capture"].tap()
        let talk = app.buttons["Tap to talk"]
        XCTAssertTrue(talk.waitForExistence(timeout: 8))
        talk.tap()

        let preview = app.buttons["captureLivePreview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        let previewShot = XCTAttachment(screenshot: app.screenshot())
        previewShot.name = "capture-muted-phrase"
        previewShot.lifetime = .keepAlways
        add(previewShot)

        let settled = app.buttons.matching(NSPredicate(
            format: "identifier == %@ AND label CONTAINS %@", "captureLiveSettled", "Xin chào mọi người!"
        )).firstMatch
        XCTAssertTrue(settled.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Stop listening"].isHittable)
        let settledShot = XCTAttachment(screenshot: app.screenshot())
        settledShot.name = "capture-settled-phrase"
        settledShot.lifetime = .keepAlways
        add(settledShot)

        XCTAssertTrue(preview.waitForExistence(timeout: 8), "new speech should open a new preview")
        XCTAssertTrue(preview.label.contains("Xin chào mọi người!"))
        preview.tap()
        let editor = app.textFields["sessionComposer"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertTrue((editor.value as? String)?.contains("Xin chào mọi người!") == true)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Stop listening"].exists)
        editor.typeText(" edited")
        XCTAssertTrue((editor.value as? String)?.contains("edited") == true)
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
