import XCTest

/// v9 screens: capture idle, editor, tags row, long-note collapse,
/// library swipe, home empty, tab bar close-up — shots.
final class V9UITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private var shotDir: URL {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PALMY_SHOT_DIR"]
            ?? "/Users/chiquang/Documents/workspace/palmy-app/docs/design/shots/v9")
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

    private var demoArgs: [String] { ["-PalmyDemoData"] }

    /// Capture tab → idle session: mascot prompt, big mic, composer.
    func testCaptureIdleLight() throws {
        let app = launch(extra: ["-PalmyOpenCapture"])
        XCTAssertTrue(app.buttons["Tap to talk"].waitForExistence(timeout: 15))
        sleep(1)
        shoot("capture-idle-light.png")
        app.terminate()
    }

    /// Item detail: tags row with AI suggested (dashed) chips.
    func testItemSuggestedTags() throws {
        let app = launch(extra: demoArgs + ["-PalmyOpenItem", "Water bill"])
        XCTAssertTrue(app.buttons["Keep tag water"].waitForExistence(timeout: 20))
        sleep(1)
        shoot("item-tags-suggested-light.png")
        app.terminate()
    }

    /// Item detail → pencil opens the note editor sheet.
    func testItemEditor() throws {
        let app = launch(extra: demoArgs)
        let row = app.buttons
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Mum's coffee order"))
            .firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        let edit = app.buttons["Edit note"]
        XCTAssertTrue(edit.waitForExistence(timeout: 20))
        edit.tap()
        XCTAssertTrue(app.buttons["Save"].waitForExistence(timeout: 8))
        sleep(1)
        shoot("editor-light.png")
        app.terminate()
    }

    /// Long note: collapsed to 8 lines → "Show more" → expanded.
    func testLongNoteCollapse() throws {
        let app = launch(extra: demoArgs + ["-PalmyOpenItem", "Weekend market list"])
        let showMore = app.buttons["Show more"]
        XCTAssertTrue(showMore.waitForExistence(timeout: 15))
        sleep(1)
        shoot("long-note-collapsed-light.png")
        showMore.tap()
        XCTAssertTrue(app.buttons["Show less"].waitForExistence(timeout: 5))
        sleep(1)
        shoot("long-note-expanded-light.png")
        app.terminate()
    }

    /// Library: swipe actions revealed on a row.
    func testLibrarySwipe() throws {
        let app = launch(extra: demoArgs + ["-PalmyOpenSection", "library"])
        XCTAssertTrue(app.staticTexts["Library"].waitForExistence(timeout: 15))
        // Swipe the first visible row's title text.
        let row = app.staticTexts["Highlands Coffee"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.swipeLeft()
        XCTAssertTrue(app.buttons["Delete"].waitForExistence(timeout: 5))
        sleep(1)
        shoot("library-swipe-light.png")
        app.terminate()
    }

    /// Empty home (no demo data): empty-state copy pointing at Capture.
    func testHomeEmpty() throws {
        let app = launch()
        XCTAssertTrue(app.staticTexts["Home"].waitForExistence(timeout: 15))
        sleep(2)
        shoot("home-empty-light.png")
        app.terminate()
    }

    /// Tab bar close-up (already covered at full width; tight crop check).
    func testTabBarCloseUp() throws {
        let app = launch(extra: demoArgs)
        XCTAssertTrue(app.buttons["Capture"].waitForExistence(timeout: 15))
        sleep(1)
        shoot("tabbar-light.png")
        app.terminate()
    }
}
