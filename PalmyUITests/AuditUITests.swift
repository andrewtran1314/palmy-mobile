import XCTest

/// Final-audit screenshot pass (Task 16 Step 3). Run once per simulator:
///   PALMY_SHOT_DIR=<dir> xcodebuild test -only-testing:PalmyUITests/AuditUITests
/// Every screen is shot in light and dark via -UIUserInterfaceStyle.
final class AuditUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private var shotDir: URL {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PALMY_SHOT_DIR"]
            ?? "/Users/chiquang/Documents/workspace/palmy-app/docs/design/shots/final")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func shoot(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        try? shot.pngRepresentation.write(to: shotDir.appendingPathComponent(name))
    }

    private let baseArgs = [
        "-PalmyDemoData", "-PalmyNow", "2026-12-03T08:40:00+07:00",
        "-PalmyNoOnboarding",
    ]

    private func launch(_ extra: [String], style: String) -> XCUIApplication {
        let app = XCUIApplication()
        // -UIUserInterfaceStyle isn't honoured by this app build; the DEBUG
        // arg applies .preferredColorScheme instead.
        app.launchArguments = baseArgs + extra + ["-PalmyForce\(style)"]
        app.launch()
        return app
    }

    func testAuditScreens() throws {
        for style in ["Light", "Dark"] {
            let tag = style.lowercased()

            var app = launch([], style: style)
            sleep(6)
            shoot("today-\(tag).png")
            XCTAssertTrue(app.staticTexts["Ask Palmy or search…"].waitForExistence(timeout: 15))
            app.terminate()

            app = launch(["-PalmyOpenItem", "Electricity bill"], style: style)
            XCTAssertTrue(app.staticTexts["EVN Hà Nội"].waitForExistence(timeout: 15))
            sleep(1)
            shoot("item-\(tag).png")
            app.terminate()

            app = launch(["-PalmyFakeAsk", "Coffee spending in November"], style: style)
            XCTAssertTrue(app.staticTexts
                .matching(NSPredicate(format: "label CONTAINS 'receipts'"))
                .firstMatch.waitForExistence(timeout: 15))
            sleep(1)
            shoot("ask-\(tag).png")
            app.terminate()

            app = launch(["-PalmyOpenSection", "reminders"], style: style)
            XCTAssertTrue(app.staticTexts["Reminders"].waitForExistence(timeout: 15))
            sleep(1)
            shoot("reminders-\(tag).png")
            app.terminate()

            app = launch(["-PalmyOpenSection", "notes"], style: style)
            XCTAssertTrue(app.staticTexts["Mum's coffee order"]
                .waitForExistence(timeout: 15))
            sleep(1)
            shoot("notes-\(tag).png")
            app.terminate()

            app = launch(["-PalmyOpenSection", "settings"], style: style)
            XCTAssertTrue(app.staticTexts["Language"].waitForExistence(timeout: 15))
            sleep(1)
            shoot("settings-\(tag).png")
            app.terminate()
        }
    }

    func testAuditOnboardingAndKeyboard() throws {
        var app = XCUIApplication()
        app.launchArguments = ["-PalmyDemoData", "-PalmyNow",
                               "2026-12-03T08:40:00+07:00", "-PalmyResetOnboarding"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Hi, I'm Palmy."].waitForExistence(timeout: 15))
        sleep(1)
        shoot("onboarding-1-light.png")
        app.buttons["Continue"].tap()
        XCTAssertTrue(app.staticTexts["Never miss a due date"].waitForExistence(timeout: 5))
        shoot("onboarding-2-light.png")
        app.buttons["Not now"].tap()
        XCTAssertTrue(app.staticTexts["How Palmy reads your things"].waitForExistence(timeout: 5))
        shoot("onboarding-3-light.png")
        app.terminate()

        // Ask composer with the keyboard up.
        app = launch(["-PalmyOpenAsk"], style: "Light")
        XCTAssertTrue(app.staticTexts["Ask Palmy"].waitForExistence(timeout: 15))
        let field = app.textFields.firstMatch
        if field.waitForExistence(timeout: 5) {
            field.tap()
            field.typeText("when is my flight")
            sleep(1)
        }
        shoot("ask-keyboard-light.png")
        app.terminate()

        // Type sheet with the keyboard up.
        app = launch(["-PalmyOpenType"], style: "Light")
        if app.textViews.firstMatch.waitForExistence(timeout: 10) {
            app.textViews.firstMatch.tap()
            app.textViews.firstMatch.typeText("milk 50k")
            sleep(1)
        }
        shoot("type-keyboard-light.png")
        app.terminate()
    }
}
