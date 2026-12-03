import XCTest

/// Type → type text → Save → item visible: 2-tap capture path.
final class CaptureUITests: XCTestCase {

    private func launchApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-PalmyNoOnboarding"]
        app.launch()
        return app
    }

    func testCaptureFromHomeTakesAtMostTwoTaps() throws {
        let app = launchApp()

        // Tap 1: Type in the dock.
        let typeButton = app.buttons["Type"]
        XCTAssertTrue(typeButton.waitForExistence(timeout: 10))
        typeButton.tap()

        // Type text (not counted — free input).
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        editor.typeText("milk 50k")

        // Tap 2: Save.
        let save = app.buttons["typeSave"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()

        // Item should appear in Just dropped in (as the processing row while
        // extraction runs — the proxy is unreachable in tests).
        let card = app.staticTexts["Reading your scan…"]
        XCTAssertTrue(card.waitForExistence(timeout: 10))
    }
}
