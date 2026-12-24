import XCTest

/// v11 screens: renewal editing, drawer usage block, notification banners,
/// Notetaker (empty, setup, recording, live activity, meeting detail).
final class V11UITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private var shotDir: URL {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PALMY_SHOT_DIR"]
            ?? "/tmp/palmy-artifacts")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func shoot(_ name: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation
            .write(to: shotDir.appendingPathComponent(name))
    }

    private var baseArgs: [String] {
        ["-PalmyNoOnboarding", "-PalmyTempStore", "-PalmyNoPasteChip",
         "-PalmyNow", "2026-12-03T08:40:00+07:00"]
    }

    private func launch(style: String = "Light", extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = baseArgs + ["-PalmyForce\(style)"] + extra
        app.launch()
        return app
    }

    private var demo: [String] { ["-PalmyDemoData"] }

    // MARK: - 1. editable renewals

    func testRenewalRowTapOpensEdit() throws {
        let app = launch(extra: demo + ["-PalmyOpenSection", "subscriptions"])
        XCTAssertTrue(app.staticTexts["Renewals"].waitForExistence(timeout: 15))
        sleep(1)
        let row = app.staticTexts["Netflix"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.tap()
        sleep(1)
        XCTAssertTrue(app.navigationBars["Edit renewal"].waitForExistence(timeout: 8)
                      || app.staticTexts["Delete renewal"].waitForExistence(timeout: 8))
        app.swipeUp()
        sleep(1)
        shoot("renewals-edit-light.png")
        app.terminate()
    }

    func testRenewalContextMenu() throws {
        let app = launch(extra: demo + ["-PalmyOpenSection", "subscriptions"])
        XCTAssertTrue(app.staticTexts["Renewals"].waitForExistence(timeout: 15))
        sleep(1)
        let row = app.staticTexts["Netflix"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.press(forDuration: 1.5)
        sleep(1)
        shoot("renewals-contextmenu-light.png")
        app.terminate()
    }

    /// Natural-language add: type a one-liner → AI parses → prefilled
    /// editable card → Save lands the subscription in the list.
    func testRenewalNaturalLanguageAdd() throws {
        let app = launch(extra: demo + ["-PalmyOpenSection", "subscriptions"])
        XCTAssertTrue(app.staticTexts["Renewals"].waitForExistence(timeout: 15))
        app.buttons["Add renewal"].tap()
        let field = app.textFields.matching(NSPredicate(
            format: "placeholderValue CONTAINS 'month on the 15th' OR placeholderValue CONTAINS 'tháng ngày 15'")).firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText("Gym membership 500k/tháng ngày 5")
        let go = app.descendants(matching: .any)["subscriptionParseGo"].firstMatch
        if go.waitForExistence(timeout: 3) { go.tap() } else { app.typeText("\n") }
        // Parsed card: name + amount prefilled, save button appears.
        XCTAssertTrue(app.buttons["subscriptionSave"].waitForExistence(timeout: 20))
        let save = app.buttons["subscriptionSave"]
        shoot("renewals-add-parsed-light.png")
        save.tap()
        XCTAssertTrue(app.staticTexts["Gym membership"].waitForExistence(timeout: 10))
        shoot("renewals-list-after-add-light.png")
        app.terminate()
    }

    /// Up-next renewal rows have no backing item — tapping one opens the
    /// subscription's editor instead of being a dead button.
    func testUpNextRenewalRowOpensEditor() throws {
        let app = launch(extra: demo)
        XCTAssertTrue(app.staticTexts["Up next"].waitForExistence(timeout: 15))
        sleep(1)
        let row = app.staticTexts["Netflix"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.tap()
        XCTAssertTrue(app.navigationBars["Edit renewal"].waitForExistence(timeout: 8)
                      || app.staticTexts["Delete renewal"].waitForExistence(timeout: 8))
        app.terminate()
    }

    // MARK: - 2. drawer usage + upgrade

    func testDrawerUsageFree() throws {
        let app = launch(extra: demo + ["-PalmyOpenDrawer"])
        XCTAssertTrue(app.staticTexts["This week"].waitForExistence(timeout: 15))
        sleep(2)
        shoot("drawer-usage-light.png")
        app.terminate()
    }

    // MARK: - 3. notification banners

    func testNotificationBanners() throws {
        let app = launch(extra: ["-PalmyNotifDemo"])
        sleep(5)
        XCUIDevice.shared.press(.home)
        sleep(5)
        shoot("notif-banner-light.png")
        sleep(4)
        shoot("notif-banner-2-light.png")
        app.terminate()
    }

    // MARK: - 4. Notetaker

    func testNotetakerEmpty() throws {
        let app = launch(extra: demo + ["-PalmyOpenSection", "notetaker"])
        let newMeeting = app.buttons["newMeeting"]
        XCTAssertTrue(newMeeting.waitForExistence(timeout: 15))
        XCTAssertTrue(newMeeting.isHittable)
        XCTAssertGreaterThanOrEqual(newMeeting.frame.height, 44)
        XCTAssertGreaterThan(newMeeting.frame.midY, app.frame.midY)
        XCTAssertEqual(app.buttons.matching(identifier: "newMeeting").count, 1)
        sleep(1)
        shoot("notetaker-empty-light.png")
        app.terminate()
    }

    func testMeetingSetup() throws {
        for appearance in ["Light", "Dark"] {
            XCTContext.runActivity(named: appearance) { activity in
                let app = launch(style: appearance, extra: demo + ["-PalmyOpenSection", "notetaker"])
                let newMeeting = app.buttons["newMeeting"]
                XCTAssertTrue(newMeeting.waitForExistence(timeout: 15))
                newMeeting.tap()
                XCTAssertTrue(app.textFields["meetingTitleField"].waitForExistence(timeout: 5))
                XCTAssertTrue(app.buttons["meetingSpeechLanguage"].isHittable)
                XCTAssertTrue(app.staticTexts["Microphone"].isHittable)
                XCTAssertTrue(app.staticTexts["Ask everyone before you record."].isHittable)
                XCTAssertFalse(app.staticTexts.matching(NSPredicate(
                    format: "label CONTAINS[c] %@", "This phone's audio")).firstMatch.exists)
                let start = app.buttons["startRecording"]
                XCTAssertTrue(start.isHittable)
                XCTAssertGreaterThanOrEqual(start.frame.height, 44)

                let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                shot.name = "notetaker-setup-\(appearance.lowercased())"
                shot.lifetime = .keepAlways
                activity.add(shot)
                if appearance == "Light" { shoot("notetaker-setup-light.png") }
                app.terminate()
            }
        }
    }

    func testRecordingAndLiveActivity() throws {
        let transcript = "Let us start with the Q1 budget review Mai will send the deck by Friday we agreed to ship the first version in January"
        let app = launch(extra: ["-PalmyOpenSection", "notetaker",
                                 "-PalmyFakeTranscript", transcript])
        XCTAssertTrue(app.buttons["newMeeting"].waitForExistence(timeout: 15))
        let start = app.buttons["startRecording"]
        for _ in 0..<5 where !start.exists {
            // Coordinate tap: plain .tap() sometimes computes {-1,-1} when
            // the second pane's header briefly obscures the "+" button.
            app.buttons["newMeeting"]
                .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .tap()
            _ = start.waitForExistence(timeout: 2)
        }
        XCTAssertTrue(start.waitForExistence(timeout: 8))
        start.tap()
        XCTAssertTrue(app.buttons["stopRecording"].waitForExistence(timeout: 10))
        sleep(10)
        shoot("notetaker-recording-light.png")
        // Dynamic Island compact on the home screen while recording.
        XCUIDevice.shared.press(.home)
        sleep(4)
        shoot("liveactivity-island-light.png")
        app.terminate()
    }

    /// Live Activity phases: recording → paused (frozen + pause glyph) →
    /// ready, driven by DEBUG-injected intent commands.
    /// Launch args are unreliable here (a lingering Live Activity can spawn
    /// the app before XCUIApplication.launch(), which then only reactivates
    /// it — argv stays empty), so drive pause/stop through the real buttons.
    func testLiveActivityPhases() throws {
        let app = launch(extra: ["-PalmyOpenSection", "notetaker"])
        XCTAssertTrue(app.buttons["newMeeting"].waitForExistence(timeout: 15))
        let start = app.buttons["startRecording"]
        for _ in 0..<5 where !start.exists {
            // Coordinate tap: plain .tap() sometimes computes {-1,-1} when
            // the second pane's header briefly obscures the "+" button.
            app.buttons["newMeeting"]
                .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .tap()
            _ = start.waitForExistence(timeout: 2)
        }
        XCTAssertTrue(start.waitForExistence(timeout: 8))
        start.tap()
        XCTAssertTrue(app.buttons["pauseResume"].waitForExistence(timeout: 10))
        sleep(4)
        app.buttons["pauseResume"].tap()
        sleep(2)
        XCUIDevice.shared.press(.home)
        sleep(2)
        shoot("liveactivity-paused-light.png")
        XCUIApplication().activate()
        sleep(1)
        let stop = app.buttons["stopRecording"]
        XCTAssertTrue(stop.waitForExistence(timeout: 8))
        stop.tap()
        let stopSave = app.buttons["Stop and save"].firstMatch
        XCTAssertTrue(stopSave.waitForExistence(timeout: 5))
        stopSave.tap()
        sleep(3) // saving → "Notes ready"
        XCUIDevice.shared.press(.home)
        sleep(2)
        shoot("liveactivity-ready-light.png")
        app.terminate()
    }

    /// Tap-outside dismisses the keyboard without swallowing real controls:
    /// Library search → Ask Palmy → focus field → tap empty area → keyboard
    /// gone → a suggestion-chip tap still sends the question.
    func testTapOutsideDismissesKeyboard() throws {
        let app = launch(extra: demo)
        app.buttons["Library"].firstMatch.tap()
        let field = app.textFields["Search"]
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        field.tap()
        field.typeText("wifi")
        // The "Ask Palmy" row sits at the very bottom of the results list.
        app.swipeUp()
        sleep(1)
        let askRow = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Ask Palmy' OR label BEGINSWITH 'Hỏi Palmy'")).firstMatch
        if !askRow.waitForExistence(timeout: 8) { shoot("kb-askrow-missing.png") }
        XCTAssertTrue(askRow.exists)
        askRow.tap()
        // Ask Palmy sheet: focus the composer, keyboard shows.
        let composer = app.textFields.matching(
            NSPredicate(format: "placeholderValue CONTAINS 'Ask Palmy'")).firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        composer.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        // Tap a non-interactive area → keyboard dismisses.
        app.staticTexts["What are you looking for?"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5),
                      "tap outside should dismiss the keyboard")
        // Interactive controls still work: suggestion chip sends.
        let chip = app.buttons["What's due this week?"].firstMatch
        if chip.waitForExistence(timeout: 5) {
            chip.tap()
            XCTAssertTrue(app.staticTexts.matching(
                NSPredicate(format: "label CONTAINS 'due this week'"))
                .firstMatch.waitForExistence(timeout: 8),
                "chip tap should still send the question")
        }
        // A source card tap opens its item when an answer arrives.
        let card = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Open '")).firstMatch
        if card.waitForExistence(timeout: 20) {
            card.tap()
            sleep(1)
            shoot("keyboard-source-item-light.png")
        }
        app.terminate()
    }

    func testMeetingDetail() throws {
        let transcript = "Budget review Mai will send the deck by Friday we agreed to ship the first version in January"
        let app = launch(extra: ["-PalmyOpenSection", "notetaker",
                                 "-PalmyFakeTranscript", transcript])
        XCTAssertTrue(app.buttons["newMeeting"].waitForExistence(timeout: 15))
        let start = app.buttons["startRecording"]
        for _ in 0..<5 where !start.exists {
            // Coordinate tap: plain .tap() sometimes computes {-1,-1} when
            // the second pane's header briefly obscures the "+" button.
            app.buttons["newMeeting"]
                .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .tap()
            _ = start.waitForExistence(timeout: 2)
        }
        XCTAssertTrue(start.waitForExistence(timeout: 8))
        start.tap()
        XCTAssertTrue(app.buttons["stopRecording"].waitForExistence(timeout: 10))
        sleep(6)
        app.buttons["stopRecording"].tap()
        sleep(1)
        let stopSave = app.buttons["Stop and save"].firstMatch
        if stopSave.waitForExistence(timeout: 5) { stopSave.tap() }
        sleep(2)
        // The meeting row appears in the list; open it.
        let row = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Meeting'")).firstMatch
        if row.waitForExistence(timeout: 8) {
            row.tap()
            sleep(1)
            shoot("meeting-detail-light.png")
        } else {
            shoot("meeting-list-after-stop.png")
        }
        app.terminate()
    }
}
