import XCTest

/// Library screen: instant search, filter chips, Ask row + screenshots.
final class LibraryUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private var shotDir: URL {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PALMY_SHOT_DIR"]
            ?? "/Users/chiquang/Documents/workspace/palmy-app/docs/design/shots")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func shoot(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        try? shot.pngRepresentation.write(to: shotDir.appendingPathComponent(name))
    }

    private let baseArgs = [
        "-PalmyDemoData", "-PalmyNow", "2026-12-03T08:40:00+07:00",
        "-PalmyNoOnboarding", "-PalmyTempStore", "-PalmyNoPasteChip",
    ]

    private func launch(_ extra: [String] = [], style: String = "Light") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = baseArgs + extra + ["-PalmyForce\(style)"]
        app.launch()
        return app
    }

    /// Typing "coffee" surfaces the five demo coffee receipts in under 1s.
    func testLibrarySearchCoffee() throws {
        let app = launch(["-PalmyOpenSection", "library"])
        let field = app.textFields["Search"]
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        field.tap()
        field.typeText("coffee")
        // Results must be visible well within 1s (150ms debounce).
        let predicate = NSPredicate(format: "label CONTAINS[c] 'coffee' OR label CONTAINS[c] 'Katinat'")
        let results = app.staticTexts.matching(predicate)
        XCTAssertTrue(results.firstMatch.waitForExistence(timeout: 1))
        sleep(1)
        XCTAssertGreaterThanOrEqual(results.count, 5,
                                    "expected ≥5 coffee matches, got \(results.count)")
        // The Ask row appears as the last row.
        XCTAssertTrue(app.buttons.matching(
            NSPredicate(format: "label CONTAINS 'Ask Palmy'")).firstMatch.exists)
    }

    /// Screenshots: library, search-with-keyboard, date sheet, dark, drawer.
    func testLibraryScreenshots() throws {
        var app = launch(["-PalmyOpenSection", "library"])
        XCTAssertTrue(app.staticTexts["Library"].waitForExistence(timeout: 15))
        sleep(1)
        shoot("app-library-light.png")

        let field = app.textFields["Search"]
        if field.waitForExistence(timeout: 5) {
            field.tap()
            field.typeText("coffee")
            sleep(1)
            shoot("app-library-search-light.png")
        }
        app.terminate()

        app = launch(["-PalmyOpenSection", "library", "-PalmyOpenDateFilter"], style: "Light")
        XCTAssertTrue(app.staticTexts["When"].waitForExistence(timeout: 15))
        sleep(1)
        shoot("app-library-filters-light.png")
        app.terminate()

        app = launch(["-PalmyOpenSection", "library"], style: "Dark")
        XCTAssertTrue(app.staticTexts["Library"].waitForExistence(timeout: 15))
        sleep(1)
        shoot("app-library-dark.png")
        app.terminate()

        app = launch(["-PalmyOpenDrawer"], style: "Light")
        XCTAssertTrue(app.staticTexts["Library"].waitForExistence(timeout: 15))
        sleep(1)
        shoot("app-drawer-light.png")
        app.terminate()
    }
}
