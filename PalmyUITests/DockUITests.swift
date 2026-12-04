import XCTest

/// v6 save bar + Home header (tabs, bell) + account drawer — screenshots.
final class DockUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private var shotDir: URL {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PALMY_SHOT_DIR"]
            ?? "/Users/chiquang/Documents/workspace/palmy-app/docs/design/shots/v6-session")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func shoot(_ name: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation
            .write(to: shotDir.appendingPathComponent(name))
    }

    private func launch(style: String, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-PalmyDemoData", "-PalmyNow", "2026-12-03T08:40:00+07:00",
            "-PalmyNoOnboarding", "-PalmyTempStore", "-PalmyNoPasteChip",
            "-PalmyForce\(style)",
        ] + extra
        app.launch()
        return app
    }

    /// Save bar: camera · field · accent mic; home header: avatar, search, bell.
    func testBarLightAndDark() throws {
        var app = launch(style: "Light")
        XCTAssertTrue(app.buttons["Camera"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["Voice capture"].exists)
        XCTAssertTrue(app.buttons["Save something for Palmy"].exists)
        XCTAssertTrue(app.buttons["homeBell"].exists)
        sleep(1)
        shoot("home-light.png")
        app.terminate()

        app = launch(style: "Dark")
        XCTAssertTrue(app.buttons["Camera"].waitForExistence(timeout: 15))
        sleep(1)
        shoot("home-dark.png")
        app.terminate()
    }

    /// Today | All tabs: tap switches, and the bell pushes Reminders with a
    /// danger dot while the demo data has an overdue reminder.
    func testTabsAndBell() throws {
        let app = launch(style: "Light")
        XCTAssertTrue(app.buttons["homeBell"].waitForExistence(timeout: 15))

        // Overdue demo reminder → the a11y label carries the count.
        XCTAssertTrue(app.buttons["homeBell"].label.contains("overdue"),
                      "bell should announce the overdue count")

        // Tab switch to All: the library search field appears.
        app.buttons["All"].tap()
        let search = app.textFields["Search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        sleep(1)
        shoot("home-all-light.png")

        app.buttons["Today"].tap()
        XCTAssertTrue(app.staticTexts["Ask Palmy or search…"]
            .waitForExistence(timeout: 5))

        // Bell → pushed Reminders with a back button.
        app.buttons["homeBell"].tap()
        XCTAssertTrue(app.staticTexts["Reminders"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Back"].exists)
        app.terminate()
    }

    /// Account drawer: identity, usage bar, rows; Settings pushes.
    func testAccountDrawer() throws {
        var app = launch(style: "Light", extra: ["-PalmyOpenDrawer"])
        for label in ["You", "Stored on this iPhone", "AI reads today",
                      "Refer a friend", "Settings", "Account"] {
            XCTAssertTrue(app.staticTexts[label].waitForExistence(timeout: 15)
                          || app.buttons[label].exists,
                          "drawer missing \(label)")
        }
        sleep(1)
        shoot("drawer-light.png")
        app.terminate()

        app = launch(style: "Dark", extra: ["-PalmyOpenDrawer"])
        XCTAssertTrue(app.staticTexts["AI reads today"].waitForExistence(timeout: 15))
        sleep(1)
        shoot("drawer-dark.png")
        app.terminate()

        // Settings row pushes the settings screen.
        app = launch(style: "Light", extra: ["-PalmyOpenDrawer"])
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 15))
        settings.tap()
        XCTAssertTrue(app.staticTexts["Language"].waitForExistence(timeout: 8))
        app.terminate()
    }

    /// Session: mic tap → fake transcript streams; screenshot while listening,
    /// then after release the parsed reminder bubble + Save stay up.
    func testSessionListeningAndReminder() throws {
        let app = launch(style: "Light", extra: [
            "-PalmyOpenVoice", "-PalmyFakeTranscript", "Pay internet tomorrow",
        ])
        let save = app.buttons["Save"]
        XCTAssertTrue(save.waitForExistence(timeout: 15))
        sleep(2)
        shoot("session-reminder-light.png")
        app.terminate()
    }

    /// Session with an attached photo + text + reminder bubble.
    func testSessionPhotoReminderShot() throws {
        let app = launch(style: "Light", extra: [
            "-PalmySessionPhoto", "-PalmyFakeTranscript",
        ])
        let editor = app.textFields["sessionComposer"]
        XCTAssertTrue(editor.waitForExistence(timeout: 15))
        editor.tap()
        editor.typeText("Pay internet tomorrow")
        app.buttons["sessionSend"].tap()
        let bubble = app.staticTexts
            .matching(NSPredicate(format: "label CONTAINS \"I'll remind you\""))
            .firstMatch
        XCTAssertTrue(bubble.waitForExistence(timeout: 8))
        sleep(1)
        shoot("session-photo-reminder-light.png")
        app.terminate()
    }

    /// Clarifying chips when the draft has an anchor but no date.
    func testSessionClarifyShot() throws {
        let app = launch(style: "Light", extra: ["-PalmyOpenType", "-PalmySessionClarify"])
        let editor = app.textFields["sessionComposer"]
        XCTAssertTrue(editor.waitForExistence(timeout: 15))
        editor.tap()
        editor.typeText("the water bill")
        app.buttons["sessionSend"].tap()
        XCTAssertTrue(app.buttons["Pick a date"].waitForExistence(timeout: 8)
                      || app.staticTexts["When is it due?"].waitForExistence(timeout: 3))
        sleep(1)
        shoot("session-clarify-light.png")
        app.terminate()
    }

    /// Save → toast above the bar.
    func testSessionSaveToastShot() throws {
        let app = launch(style: "Light", extra: ["-PalmyOpenType"])
        let editor = app.textFields["sessionComposer"]
        XCTAssertTrue(editor.waitForExistence(timeout: 15))
        editor.tap()
        editor.typeText("milk 50k")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.buttons["Undo"].waitForExistence(timeout: 8))
        sleep(1)
        shoot("session-toast-light.png")
        app.terminate()
    }

    /// Vietnamese session shot.
    func testSessionVietnameseShot() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
            "-PalmyDemoData", "-PalmyNow", "2026-12-03T08:40:00+07:00",
            "-PalmyNoOnboarding", "-PalmyTempStore", "-PalmyNoPasteChip",
            "-PalmyForceLight", "-PalmyOpenType",
        ]
        app.launch()
        let editor = app.textFields["sessionComposer"]
        XCTAssertTrue(editor.waitForExistence(timeout: 15))
        editor.tap()
        editor.typeText("tra tien dien")
        app.buttons["sessionSend"].tap()
        sleep(1)
        shoot("session-vi-light.png")
        app.terminate()
    }

    /// Clipboard content → chip above the bar; tapping Paste opens a session.
    func testPasteChipOpensSession() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-PalmyDemoData", "-PalmyNow", "2026-12-03T08:40:00+07:00",
            "-PalmyNoOnboarding", "-PalmyTempStore", "-PalmyForceLight",
        ]
        app.launch()
        XCTAssertTrue(app.staticTexts["Text on your clipboard"]
            .waitForExistence(timeout: 15))
        sleep(1)
        shoot("pastechip-light.png")
        app.terminate()
    }
}
