import XCTest

/// v5 dock: 3-point capsule, + menu, contextual paste chip — screenshots.
final class DockUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private var shotDir: URL {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PALMY_SHOT_DIR"]
            ?? "/Users/chiquang/Documents/workspace/palmy-app/docs/design/shots/dock-v5")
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

    func testDockLightAndDark() throws {
        var app = launch(style: "Light")
        XCTAssertTrue(app.buttons["Camera"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["Add"].exists)
        XCTAssertTrue(app.buttons["Voice capture"].exists)
        sleep(1)
        shoot("dock-today-light.png")
        app.terminate()

        app = launch(style: "Dark")
        XCTAssertTrue(app.buttons["Camera"].waitForExistence(timeout: 15))
        sleep(1)
        shoot("dock-today-dark.png")
        app.terminate()
    }

    /// The + menu shows all four import actions.
    func testAddMenuShowsFourItems() throws {
        let app = launch(style: "Light")
        app.buttons["Add"].tap()
        for item in ["Type a note", "Choose photos", "Import file", "Paste"] {
            XCTAssertTrue(app.buttons[item].waitForExistence(timeout: 5),
                          "missing menu item \(item)")
        }
        shoot("dock-menu-light.png")
        app.terminate()
    }

    /// Hold the mic ~2 s → release → sheet shows the transcript and Save.
    /// Tapping Save drops the item back into Today (no auto-save).
    func testHoldToTalkReleaseThenSave() throws {
        let app = launch(style: "Light", extra: [
            "-PalmyFakeTranscript", "Pay internet tomorrow",
        ])
        let mic = app.buttons["Voice capture"]
        XCTAssertTrue(mic.waitForExistence(timeout: 15))
        mic.press(forDuration: 2.0)
        let save = app.buttons["Save"]
        XCTAssertTrue(save.waitForExistence(timeout: 8),
                      "release should leave the sheet with preview + Save")
        shoot("dock-hold-release-light.png")
        save.tap()
        XCTAssertTrue(app.staticTexts["Just dropped in"]
            .waitForExistence(timeout: 8))
        app.terminate()
    }

    /// Inline listening panel while the mic is held (debug-forced for the shot).
    func testHoldListeningPanel() throws {
        let app = launch(style: "Light", extra: [
            "-PalmyHoldPreview", "-PalmyFakeTranscript", "Pay internet tomorrow",
        ])
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format:
            "label CONTAINS 'slide left to cancel'")).firstMatch
            .waitForExistence(timeout: 15))
        sleep(2)
        shoot("dock-hold-listening-light.png")
        app.terminate()
    }

    /// Clipboard content → chip above the dock. Requires pbcopy before launch.
    func testPasteChipVisible() throws {
        var app = XCUIApplication()
        app.launchArguments = [
            "-PalmyDemoData", "-PalmyNow", "2026-12-03T08:40:00+07:00",
            "-PalmyNoOnboarding", "-PalmyTempStore", "-PalmyForceLight",
        ]
        app.launch()
        XCTAssertTrue(app.staticTexts["Text on your clipboard"]
            .waitForExistence(timeout: 15))
        sleep(1)
        shoot("dock-pastechip-light.png")
        app.terminate()

        app = XCUIApplication()
        app.launchArguments = [
            "-PalmyDemoData", "-PalmyNow", "2026-12-03T08:40:00+07:00",
            "-PalmyNoOnboarding", "-PalmyTempStore", "-PalmyForceDark",
        ]
        app.launch()
        XCTAssertTrue(app.staticTexts["Text on your clipboard"]
            .waitForExistence(timeout: 15))
        sleep(1)
        shoot("dock-pastechip-dark.png")
        app.terminate()
    }
}
