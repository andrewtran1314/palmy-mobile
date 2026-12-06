import XCTest

/// v11 screens: renewal editing, drawer usage block, notification banners,
/// Notetaker (empty, setup, recording, live activity, meeting detail).
final class V11UITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private var shotDir: URL {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PALMY_SHOT_DIR"]
            ?? "/Users/chiquang/Documents/workspace/palmy-app/docs/design/shots/v11")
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
        XCTAssertTrue(app.buttons["newMeeting"].waitForExistence(timeout: 15))
        sleep(1)
        shoot("notetaker-empty-light.png")
        app.terminate()
    }

    func testMeetingSetup() throws {
        let app = launch(extra: demo + ["-PalmyOpenSection", "notetaker"])
        XCTAssertTrue(app.buttons["newMeeting"].waitForExistence(timeout: 15))
        app.buttons["newMeeting"].tap()
        sleep(1)
        shoot("notetaker-setup-light.png")
        app.terminate()
    }

    func testRecordingAndLiveActivity() throws {
        let transcript = "Let us start with the Q1 budget review Mai will send the deck by Friday we agreed to ship the first version in January"
        let app = launch(extra: ["-PalmyOpenSection", "notetaker",
                                 "-PalmyFakeTranscript", transcript])
        XCTAssertTrue(app.buttons["newMeeting"].waitForExistence(timeout: 15))
        app.buttons["newMeeting"].tap()
        let start = app.buttons["startRecording"]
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
        let app = launch()
        if !app.buttons["newMeeting"].waitForExistence(timeout: 5) {
            app.buttons["Notetaker"].firstMatch.tap()
            XCTAssertTrue(app.buttons["newMeeting"].waitForExistence(timeout: 15))
        }
        app.buttons["newMeeting"].tap()
        let start = app.buttons["startRecording"]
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

    func testMeetingDetail() throws {
        let transcript = "Budget review Mai will send the deck by Friday we agreed to ship the first version in January"
        let app = launch(extra: ["-PalmyOpenSection", "notetaker",
                                 "-PalmyFakeTranscript", transcript])
        XCTAssertTrue(app.buttons["newMeeting"].waitForExistence(timeout: 15))
        app.buttons["newMeeting"].tap()
        let start = app.buttons["startRecording"]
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
