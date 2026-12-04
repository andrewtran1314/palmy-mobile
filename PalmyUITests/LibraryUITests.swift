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
        // The Ask row appears as the last row (scroll it into view first —
        // the results list is lazy).
        app.swipeUp()
        app.swipeUp()
        XCTAssertTrue(app.buttons.matching(
            NSPredicate(format: "label CONTAINS 'Ask Palmy'")).firstMatch
            .waitForExistence(timeout: 5))
    }

    /// The date chip's inline clear resets the filter without opening the sheet.
    func testDateChipClearResetsFilter() throws {
        let app = launch(["-PalmyOpenSection", "library"])
        XCTAssertTrue(app.buttons["Filter by date"].waitForExistence(timeout: 15))
        sleep(1)
        app.buttons["Filter by date"].tap()
        XCTAssertTrue(app.buttons["This month"].waitForExistence(timeout: 5))
        app.buttons["This month"].tap()
        XCTAssertTrue(app.buttons["Clear date filter"].waitForExistence(timeout: 5),
                      "active chip gains its clear button")
        XCTAssertTrue(app.buttons["Clear filters"].waitForExistence(timeout: 5),
                      "summary row appears while filtered")
        app.buttons["Clear date filter"].tap()
        XCTAssertFalse(app.buttons["Clear date filter"].waitForExistence(timeout: 3),
                       "chip reset to Any time drops the clear button")
        XCTAssertFalse(app.buttons["Clear filters"].exists,
                       "summary row hides once no filter is active")
        app.terminate()
    }

    /// "Clear filters" resets date + type + tags in one tap.
    func testClearFiltersResetsEverything() throws {
        let app = launch(["-PalmyOpenSection", "library", "-PalmyFilteredLibrary"])
        XCTAssertTrue(app.buttons["Clear date filter"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["Clear type filter"].exists)
        XCTAssertTrue(app.buttons["Clear filters"].exists)
        app.buttons["Clear filters"].tap()
        XCTAssertTrue(app.staticTexts["Any time"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Type"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Clear date filter"].exists)
        XCTAssertFalse(app.buttons["Clear type filter"].exists)
        app.terminate()
    }

    /// The Type menu lists All types + only kinds that exist in the library.
    func testTypeMenuShowsOnlyExistingTypes() throws {
        let app = launch(["-PalmyOpenSection", "library"])
        app.buttons["Filter by type"].tap()
        // Demo data covers every option.
        for option in ["All types", "Bills & receipts", "Trips",
                       "Documents", "Notes", "Photos"] {
            XCTAssertTrue(app.buttons.matching(NSPredicate(
                format: "label BEGINSWITH '\(option)'")).firstMatch
                .waitForExistence(timeout: 5), "missing option \(option)")
        }
        XCTAssertFalse(app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH 'Meetings'")).firstMatch.exists)
        app.terminate()
    }

    /// v2 screenshots: active chips light/dark, Type menu, Custom sheet,
    /// All tags sheet, no-results + Clear filters, vi localized dates.
    func testLibraryV2Screenshots() throws {
        var app = launch(["-PalmyOpenSection", "library", "-PalmyFilteredLibrary"])
        XCTAssertTrue(app.buttons["Clear filters"].waitForExistence(timeout: 15))
        sleep(1)
        shoot("library-v2/chips-active-light.png")

        app.buttons["Filter by type"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH 'Bills & receipts'")).firstMatch
            .waitForExistence(timeout: 5))
        sleep(1)
        shoot("library-v2/type-menu-light.png")
        app.terminate()

        app = launch(["-PalmyOpenSection", "library", "-PalmyFilteredLibrary"],
                     style: "Dark")
        XCTAssertTrue(app.buttons["Clear filters"].waitForExistence(timeout: 15))
        sleep(1)
        shoot("library-v2/chips-active-dark.png")
        app.terminate()

        app = launch(["-PalmyOpenSection", "library", "-PalmyOpenDateFilter"])
        XCTAssertTrue(app.staticTexts["From"].waitForExistence(timeout: 15))
        sleep(1)
        shoot("library-v2/date-custom-light.png")
        app.terminate()

        app = launch(["-PalmyOpenSection", "library", "-PalmyOpenTagsFilter"])
        XCTAssertTrue(app.staticTexts["All tags"].waitForExistence(timeout: 15))
        sleep(1)
        shoot("library-v2/all-tags-light.png")
        app.terminate()

        app = launch(["-PalmyOpenSection", "library", "-PalmyFilteredLibrary"])
        let field = app.textFields["Search"]
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        field.tap()
        field.typeText("zzzznope")
        XCTAssertTrue(app.staticTexts["Nothing matches."]
            .waitForExistence(timeout: 8))
        sleep(1)
        shoot("library-v2/no-results-light.png")
        app.terminate()

        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN"]
            + baseArgs + ["-PalmyOpenSection", "library", "-PalmyForceLight"]
        app.launch()
        XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout: 15))
        sleep(1)
        shoot("library-v2/library-vi-light.png")
        app.terminate()
    }

    /// Screenshots: library, search-with-keyboard, date sheet, dark, drawer.
    func testLibraryScreenshots() throws {
        var app = launch(["-PalmyOpenSection", "library"])
        XCTAssertTrue(app.textFields["Search"].waitForExistence(timeout: 15))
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
        XCTAssertTrue(app.textFields["Search"].waitForExistence(timeout: 15))
        sleep(1)
        shoot("app-library-dark.png")
        app.terminate()

        app = launch(["-PalmyOpenDrawer"], style: "Light")
        XCTAssertTrue(app.staticTexts["AI reads today"].waitForExistence(timeout: 15))
        sleep(1)
        shoot("app-drawer-light.png")
        app.terminate()
    }
}
