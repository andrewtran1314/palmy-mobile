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

    func testPausedMeetingAndDocumentDoNotShowReading() {
        let app = launch(["-PalmyOpenSection", "library", "-PalmyDemoMeeting", "-PalmyDemoSummaryQuota",
                          "-AppleLanguages", "(en)"])
        for title in ["Vietnamese Greetings and Introductions", "Project handout"] {
            let row = app.collectionViews.buttons.matching(
                NSPredicate(format: "label CONTAINS %@", title)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10))
            XCTAssertTrue(row.label.contains("AI limit reached"))
            XCTAssertFalse(row.label.contains("Reading…"))
        }
    }

    func testBulkDeleteAndUndoInGridAndList() {
        let app = launch(["-PalmyOpenSection", "library", "-PalmyDemoFilePreviews", "-AppleLanguages", "(en)"])
        let toggle = app.buttons["libraryViewToggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 15))
        let selection = app.buttons["librarySelectToggle"]
        XCTAssertGreaterThanOrEqual(toggle.frame.height, 44)
        XCTAssertGreaterThanOrEqual(selection.frame.height, 44)
        let header = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        header.name = "mobile-audit-library-header-light"
        header.lifetime = .keepAlways
        add(header)
        toggle.tap()
        for grid in [true, false] {
            selection.tap()
            let delete = app.buttons["libraryBulkDelete"]
            let tag = app.buttons["libraryBulkTag"]
            XCTAssertTrue(delete.waitForExistence(timeout: 5))
            XCTAssertFalse(delete.isEnabled)
            let cloudTitle = "Travel itinerary"
            let scanTitle = grid ? "Electricity bill" : "Highlands Coffee"
            let first = app.staticTexts[cloudTitle].firstMatch
            let second = app.staticTexts[scanTitle].firstMatch
            if grid {
                app.buttons[cloudTitle].tap()
                app.buttons[scanTitle].tap()
                let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                shot.name = "library-files-bulk"
                shot.lifetime = .keepAlways
                add(shot)
            } else {
                first.tap()
                second.tap()
            }
            XCTAssertTrue(app.staticTexts["2 selected"].exists)
            XCTAssertTrue(delete.isHittable)
            XCTAssertTrue(delete.isEnabled)
            XCTAssertTrue(tag.isHittable)
            delete.tap()
            let undo = app.buttons["Undo delete"]
            XCTAssertTrue(undo.waitForExistence(timeout: 5))
            XCTAssertFalse(first.exists)
            XCTAssertFalse(second.exists)
            undo.tap()
            XCTAssertTrue(first.waitForExistence(timeout: 5) || app.buttons[cloudTitle].exists)
            XCTAssertTrue(second.waitForExistence(timeout: 5) || app.buttons[scanTitle].exists)
            if grid { toggle.tap() }
        }
    }

    func testReminderMicRecordsAndFillsTheComposer() {
        let app = launch(["-PalmyOpenSection", "reminders", "-AppleLanguages", "(en)",
                          "-PalmyFakeTranscript", "Take medicine after dinner"])
        let newReminder = app.buttons["New reminder"].firstMatch
        XCTAssertTrue(newReminder.waitForExistence(timeout: 15))
        newReminder.tap()
        let mic = app.buttons["reminderMic"]
        XCTAssertTrue(mic.waitForExistence(timeout: 5))
        mic.tap()
        XCTAssertTrue(app.staticTexts["reminderListening"].waitForExistence(timeout: 5)
                      || (app.textFields["reminderText"].value as? String)?
                            .localizedCaseInsensitiveContains("Take medicine") == true)
        let field = app.textFields["reminderText"]
        let filled = XCTNSPredicateExpectation(predicate: NSPredicate(
            format: "value CONTAINS[c] %@", "Take medicine after dinner"), object: field)
        XCTAssertEqual(XCTWaiter.wait(for: [filled], timeout: 8), .completed)
    }

    func testNewNoteOpensTheKeyboardAndSavesFromLibrary() {
        for appearance in ["Light", "Dark"] {
            let app = launch(["-PalmyOpenSection", "library", "-AppleLanguages", "(en)",
                              "-AppleLocale", "en_US"], style: appearance)
            let newNote = app.buttons["libraryNewNote"]
            XCTAssertTrue(newNote.waitForExistence(timeout: 15))
            XCTAssertGreaterThanOrEqual(newNote.frame.height, 44)
            newNote.tap()
            let composer = app.textFields["sessionComposer"]
            XCTAssertTrue(composer.waitForExistence(timeout: 5))
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
            XCTAssertFalse(app.staticTexts["Tap to talk or type"].exists)
            let note = "Bring the picnic blanket for the family reunion."
            composer.typeText(note)
            let save = app.buttons["sessionSave"]
            XCTAssertTrue(save.isEnabled)
            save.tap()
            XCTAssertTrue(app.buttons["saveToast"].waitForExistence(timeout: 8))
            XCTAssertTrue(newNote.isHittable)
            let search = app.textFields["Search"]
            search.tap()
            search.typeText("picnic blanket")
            XCTAssertTrue(app.collectionViews.staticTexts.containing(NSPredicate(
                format: "label CONTAINS[c] %@ OR label CONTAINS[c] %@",
                "picnic blanket", "family reunion")).firstMatch.waitForExistence(timeout: 8))
            app.terminate()
        }
    }

    func testSearchOffersAskAboveResultsAndSendsTheCurrentQuery() {
        for appearance in ["Light", "Dark"] {
            let app = launch(["-PalmyOpenSection", "library", "-AppleLanguages", "(en)",
                              "-AppleLocale", "en_US"], style: appearance)
            let search = app.textFields["Search"]
            XCTAssertTrue(search.waitForExistence(timeout: 15))
            let ask = app.buttons["libraryAskQuery"]
            XCTAssertFalse(ask.exists)
            search.tap()
            search.typeText(" coffee ")
            let match = app.staticTexts["Highlands Coffee"].firstMatch
            XCTAssertTrue(match.waitForExistence(timeout: 5))
            XCTAssertTrue(ask.isHittable)
            XCTAssertLessThan(ask.frame.maxY, match.frame.minY)
            XCTAssertEqual(ask.label, "Ask Palmy: “coffee”")
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = "library-search-\(appearance.lowercased())"
            shot.lifetime = .keepAlways
            add(shot)

            ask.tap()
            let question = app.descendants(matching: .any)["askUserQuestion"].firstMatch
            XCTAssertTrue(question.waitForExistence(timeout: 8))
            XCTAssertEqual(question.label, "coffee")
            XCTAssertFalse(app.keyboards.firstMatch.exists)
            XCTAssertFalse(app.staticTexts["What are you looking for?"].exists)
            app.terminate()
        }
    }

    /// Typing "coffee" surfaces the demo coffee receipts and Ask without scrolling.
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
        XCTAssertTrue(app.buttons["libraryAskQuery"].isHittable)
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
