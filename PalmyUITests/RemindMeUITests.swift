import XCTest

/// "Remind me" on item detail + the session chip — flows and screenshots.
final class RemindMeUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private var shotDir: URL {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PALMY_SHOT_DIR"]
            ?? "/Users/chiquang/Documents/workspace/palmy-app/docs/design/shots/remind-me")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func shoot(_ name: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation
            .write(to: shotDir.appendingPathComponent(name))
    }

    private let baseArgs = [
        "-PalmyDemoData", "-PalmyNow", "2026-12-03T08:40:00+07:00",
        "-PalmyNoOnboarding", "-PalmyTempStore", "-PalmyNoPasteChip",
    ]

    private func launch(style: String = "Light", extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = baseArgs + ["-PalmyForce\(style)"] + extra
        app.launch()
        return app
    }

    func testHomeLateNightReminderDismissesTheOverdueBubble() throws {
        let app = XCUIApplication()
        var calendar = Calendar.current
        calendar.locale = Locale(identifier: "en_US_POSIX")
        let late = try XCTUnwrap(calendar.date(
            from: DateComponents(year: 2026, month: 12, day: 3, hour: 23, minute: 26)))
        app.launchArguments = ["-PalmyDemoData", "-PalmyNow", ISO8601DateFormatter().string(from: late),
                               "-PalmyNoOnboarding", "-PalmyTempStore", "-PalmyNoPasteChip",
                               "-PalmyForceLight", "-PalmyOpenSection", "home"]
        app.launch()
        let prompt = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Paid it already?")).firstMatch
        XCTAssertTrue(prompt.waitForExistence(timeout: 15))
        let overdue = app.staticTexts[prompt.label]
        let remind = app.buttons["homeOverdueReminder"]
        XCTAssertTrue(remind.isHittable)
        XCTAssertEqual(remind.label, "Remind tomorrow")
        XCTAssertGreaterThanOrEqual(remind.frame.height, 44)
        let before = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        before.name = "home-remind-tomorrow"
        before.lifetime = .keepAlways
        add(before)
        remind.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap()
        XCTAssertTrue(overdue.waitForNonExistence(timeout: 6))
        let feedback = app.staticTexts["homeReminderFeedback"]
        XCTAssertTrue(feedback.exists)
        XCTAssertTrue(feedback.label.hasPrefix("Reminder saved for "))
        let after = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        after.name = "home-reminder-saved"
        after.lifetime = .keepAlways
        add(after)
    }

    /// Note detail: "Added …" meta line, no "Add date", and a Remind me pill.
    /// Full flow: Remind me → Tomorrow morning → row shows the reminder →
    /// tap → Remove reminder → pill returns.
    func testNoteRemindMeFlow() throws {
        let app = launch(extra: ["-PalmyOpenItem", "Voice note"])
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH 'Added '")).firstMatch
            .waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["Add date"].exists)
        XCTAssertFalse(app.buttons["Add due date"].exists)
        shoot("detail-none-light.png")

        let remind = app.buttons["Remind me"].firstMatch
        XCTAssertTrue(remind.waitForExistence(timeout: 5))
        remind.tap()
        let tomorrow = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Tomorrow morning'")).firstMatch
        XCTAssertTrue(tomorrow.waitForExistence(timeout: 10))
        shoot("sheet-light.png")
        tomorrow.tap()

        let row = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Reminder '")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        shoot("detail-scheduled-light.png")

        row.tap()
        let remove = app.buttons["Remove reminder"]
        XCTAssertTrue(remove.waitForExistence(timeout: 10))
        remove.tap()
        XCTAssertTrue(app.buttons["Remind me"].waitForExistence(timeout: 10))
        app.terminate()
    }

    /// Voice note detail: the transcript renders as body text, the take
    /// length appears in the meta line, and no durationSeconds row leaks.
    func testVoiceNoteBodyAndDuration() throws {
        let app = launch(extra: ["-PalmyOpenItem", "Voice note"])
        XCTAssertTrue(app.staticTexts["Ideas for the weekend market list"]
            .waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS '0:18'")).firstMatch.exists)
        XCTAssertFalse(app.staticTexts["durationSeconds"].exists)
        XCTAssertFalse(app.buttons["field-durationSeconds"].exists)
        app.terminate()
    }

    /// A receipt without a due date shows "Add due date", opening the
    /// simplified sheet (no Type picker).
    func testBillAddDueDate() throws {
        let app = launch(extra: ["-PalmyOpenItem", "Highlands Coffee"])
        XCTAssertTrue(app.buttons["Add due date"].waitForExistence(timeout: 15))
        app.buttons["Add due date"].tap()
        XCTAssertTrue(app.navigationBars["Add due date"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Due date"].exists) // no segmented picker
        app.terminate()
    }

    /// Session: a plain note gets the "Remind me" chip; picking a time turns
    /// the bubble into "I'll remind you …".
    func testSessionRemindMeChip() throws {
        let app = launch(extra: ["-PalmyOpenType"])
        let field = app.textFields["sessionComposer"]
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        // The composer appears while the sheet is still animating in; tap
        // until the field really holds keyboard focus (same pattern as
        // CaptureUITests.focusComposer).
        for _ in 0..<10 {
            if (field.value(forKey: "hasKeyboardFocus") as? Bool) == true { break }
            field.tap()
            usleep(300_000)
        }
        field.typeText("mum's coffee order")
        let chip = app.buttons["Remind me"].firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 10))
        chip.tap()
        let tomorrow = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Tomorrow morning'")).firstMatch
        XCTAssertTrue(tomorrow.waitForExistence(timeout: 10))
        tomorrow.tap()
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH %@", "I'll remind you")).firstMatch
            .waitForExistence(timeout: 10))
        app.terminate()
    }

    /// Detail shots: light + dark, sheet in Vietnamese.
    func testShots() throws {
        var app = launch(style: "Dark", extra: ["-PalmyOpenItem", "Voice note"])
        XCTAssertTrue(app.buttons["Remind me"].waitForExistence(timeout: 15))
        sleep(1)
        shoot("detail-none-dark.png")
        app.terminate()

        app = launch(extra: ["-PalmyOpenItem", "Voice note", "-PalmyOpenRemind",
                             "-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN"])
        XCTAssertTrue(app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Sáng mai'")).firstMatch
            .waitForExistence(timeout: 15))
        sleep(1)
        shoot("sheet-vi-light.png")
        app.terminate()
    }
}
