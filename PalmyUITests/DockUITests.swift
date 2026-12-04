import XCTest

/// v8 bottom row: tab capsule + in-row mic action + account drawer — shots.
final class DockUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private var shotDir: URL {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PALMY_SHOT_DIR"]
            ?? "/Users/chiquang/Documents/workspace/palmy-app/docs/design/shots/v8-tabbar")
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

    /// Tab capsule: Home · Library · Notetaker; mic action at the row's right
    /// end; home header: avatar, date, bell.
    func testBarLightAndDark() throws {
        var app = launch(style: "Light")
        for tab in ["Home", "Library", "Notetaker"] {
            XCTAssertTrue(app.buttons[tab].waitForExistence(timeout: 15),
                          "missing tab \(tab)")
        }
        XCTAssertTrue(app.buttons["Talk to Palmy"].exists)
        XCTAssertTrue(app.buttons["homeBell"].exists)
        sleep(1)
        shoot("home-light.png")
        app.terminate()

        app = launch(style: "Dark")
        XCTAssertTrue(app.buttons["Talk to Palmy"].waitForExistence(timeout: 15))
        sleep(1)
        shoot("home-dark.png")
        app.terminate()
    }

    /// Tabs switch; the bell pushes Reminders from both Home and Library with
    /// the overdue count; the mic stays visible on every tab; Library keeps
    /// its own header.
    func testTabsAndBell() throws {
        let app = launch(style: "Light")
        XCTAssertTrue(app.buttons["homeBell"].firstMatch.waitForExistence(timeout: 15))

        // Overdue demo reminder → the a11y label carries the count.
        XCTAssertTrue(app.buttons["homeBell"].firstMatch.label.contains("overdue"),
                      "bell should announce the overdue count")

        // Home → Library: library header + search field appear, mic stays.
        app.buttons["Library"].tap()
        let search = app.textFields["Search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Library"].firstMatch.exists)
        XCTAssertTrue(app.buttons["Talk to Palmy"].exists)
        sleep(1)
        shoot("library-light.png")

        // Bell works from Library too.
        app.buttons["homeBell"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Reminders"].waitForExistence(timeout: 5))
        let back = app.buttons["Back"].firstMatch
        XCTAssertTrue(back.exists)
        back.tap()
        XCTAssertTrue(app.staticTexts["Library"].firstMatch.waitForExistence(timeout: 5))

        // Notetaker: placeholder copy, mic still present (opens a capture).
        app.buttons["Notetaker"].tap()
        XCTAssertTrue(app.staticTexts["Meeting notes are coming"]
            .waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Talk to Palmy"].exists)
        sleep(1)
        shoot("notetaker-light.png")

        // Back home.
        app.buttons["Home"].tap()
        XCTAssertTrue(app.staticTexts["Ask Palmy or search…"]
            .waitForExistence(timeout: 5))
        app.terminate()
    }

    /// Today's ask bar jumps to the Library tab with search focused.
    func testAskBarOpensLibrarySearch() throws {
        let app = launch(style: "Light")
        let ask = app.staticTexts["Ask Palmy or search…"]
        XCTAssertTrue(ask.waitForExistence(timeout: 15))
        ask.tap()
        let search = app.textFields["Search"]
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Library"].firstMatch.exists)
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

    /// Forced listening state (-PalmyMicListening): accentFoot fill + pressed
    /// scale, no session opens.
    func testMicPressedShot() throws {
        let app = launch(style: "Light", extra: ["-PalmyMicListening"])
        XCTAssertTrue(app.buttons["Talk to Palmy"].waitForExistence(timeout: 15))
        sleep(1)
        shoot("mic-pressed-light.png")
        app.terminate()
    }

    /// Floating mic tap → the capture session opens (listening, fake stream).
    func testMicOpensSession() throws {
        let app = launch(style: "Light", extra: [
            "-PalmyFakeTranscript", "Pay internet tomorrow",
        ])
        let mic = app.buttons["Talk to Palmy"]
        XCTAssertTrue(mic.waitForExistence(timeout: 15))
        mic.tap()
        XCTAssertTrue(app.buttons["Save"].waitForExistence(timeout: 8))
        sleep(2)
        shoot("session-from-mic-light.png")
        app.terminate()
    }

    /// Vietnamese Home shot.
    func testHomeVietnameseShot() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
            "-PalmyDemoData", "-PalmyNow", "2026-12-03T08:40:00+07:00",
            "-PalmyNoOnboarding", "-PalmyTempStore", "-PalmyNoPasteChip",
            "-PalmyForceLight",
        ]
        app.launch()
        XCTAssertTrue(app.buttons["homeBell"].firstMatch.waitForExistence(timeout: 15))
        sleep(1)
        shoot("home-vi-light.png")
        app.terminate()
    }

    /// Clipboard content → chip above the mic; tapping Paste opens a session.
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

extension DockUITests {
    /// Library search that stays focused after an interactive keyboard
    /// dismiss must not strand the user without the tab bar.
    func testLibrarySearchFocusKeepsTabBar() throws {
        let app = launch(style: "Light", extra: ["-PalmyOpenSection", "library"])
        let field = app.textFields["Search"]
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        // Interactive keyboard dismissal: pull down on the results list.
        let list = app.scrollViews.element(boundBy: 1)
        list.swipeDown(velocity: .slow)
        list.swipeDown(velocity: .slow)
        let home = app.buttons["Home"]
        XCTAssertTrue(home.waitForExistence(timeout: 5), "tab bar must stay visible")
        XCTAssertTrue(home.isHittable)
        home.tap()
        XCTAssertTrue(app.staticTexts["This week"].waitForExistence(timeout: 5))
        app.terminate()
    }
}
