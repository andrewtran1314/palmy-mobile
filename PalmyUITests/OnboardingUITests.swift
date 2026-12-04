import XCTest

/// First launch → 3-step onboarding incl. the AI disclosure; after "Got it"
/// it never shows again.
final class OnboardingUITests: XCTestCase {

    private var shotDir: URL {
        URL(fileURLWithPath: ProcessInfo.processInfo.environment["PALMY_SHOT_DIR"]
            ?? "/Users/chiquang/Documents/workspace/palmy-app/docs/design/shots")
    }

    private func shoot(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        try? shot.pngRepresentation.write(to: shotDir.appendingPathComponent(name))
    }

    func testOnboardingShowsAIDisclosureOnce() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-PalmyTempStore", "-PalmyNoPasteChip",
                               "-PalmyResetOnboarding"]
        app.launch()

        // Step 1.
        XCTAssertTrue(app.staticTexts["Hi, I'm Palmy."].waitForExistence(timeout: 10))
        shoot("app-onboarding-1-light.png")
        app.buttons["Continue"].tap()

        // Step 2 — skip the notification prompt.
        XCTAssertTrue(app.staticTexts["Never miss a due date"].waitForExistence(timeout: 5))
        shoot("app-onboarding-2-light.png")
        app.buttons["Not now"].tap()

        // Step 3 — AI disclosure copy.
        XCTAssertTrue(app.staticTexts["How Palmy reads your things"]
            .waitForExistence(timeout: 5))
        shoot("app-onboarding-3-light.png")
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS[c] 'sent to an AI service'"))
            .firstMatch.exists)
        app.buttons["Got it"].tap()

        // Onboarding is gone.
        XCTAssertTrue(app.staticTexts["How Palmy reads your things"]
            .waitForNonExistence(timeout: 5))

        // Relaunch without the reset flag — onboarding must not reappear.
        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-PalmyTempStore", "-PalmyNoPasteChip"]
        app.launch()
        XCTAssertFalse(app.staticTexts["Hi, I'm Palmy."].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Ask Palmy or search"].waitForExistence(timeout: 10))
    }
}
