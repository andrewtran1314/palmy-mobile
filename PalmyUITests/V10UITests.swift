import XCTest

/// v10 screens: library list/grid/select, search + suggestions, capture
/// language chip, subscriptions, item detail Full text — shots.
final class V10UITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private var shotDir: URL {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PALMY_SHOT_DIR"]
            ?? "/Users/chiquang/Documents/workspace/palmy-app/docs/design/shots/v10")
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

    private var demo: [String] { ["-PalmyDemoData"] }

    private func openLibrary(_ app: XCUIApplication) {
        XCTAssertTrue(app.staticTexts["Library"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Highlands Coffee"].waitForExistence(timeout: 10))
        sleep(1)
    }

    func testLibraryListLight() throws {
        let app = launch(extra: demo + ["-PalmyOpenSection", "library"])
        openLibrary(app)
        shoot("library-list-light.png")
        app.terminate()
    }

    func testLibraryListDark() throws {
        let app = launch(style: "Dark", extra: demo + ["-PalmyOpenSection", "library"])
        openLibrary(app)
        shoot("library-list-dark.png")
        app.terminate()
    }

    func testLibraryGridLight() throws {
        let app = launch(extra: demo + ["-PalmyOpenSection", "library"])
        openLibrary(app)
        let toggle = app.buttons["libraryViewToggle"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.tap()
        sleep(1)
        shoot("library-grid-light.png")
        app.terminate()
    }

    func testLibraryGridDark() throws {
        let app = launch(style: "Dark", extra: demo + ["-PalmyOpenSection", "library"])
        openLibrary(app)
        let toggle = app.buttons["libraryViewToggle"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.tap()
        sleep(1)
        shoot("library-grid-dark.png")
        app.terminate()
    }

    func testLibrarySelect() throws {
        let app = launch(extra: demo + ["-PalmyOpenSection", "library"])
        openLibrary(app)
        let sel = app.buttons["librarySelectToggle"].firstMatch
        XCTAssertTrue(sel.waitForExistence(timeout: 5))
        sel.tap()
        sleep(1)
        shoot("library-select-light.png")
        app.terminate()
    }

    /// Focused empty search field → suggestions panel (recent, tags, types).
    func testSearchSuggestions() throws {
        let app = launch(extra: demo + ["-PalmyOpenSection", "library"])
        openLibrary(app)
        let field = app.textFields["Search"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        sleep(1)
        shoot("search-suggestions-light.png")
        app.terminate()
    }

    /// Keyword results render instantly; semantic section needs the live
    /// /v1/embed endpoint so it cannot appear in the simulator — shot covers
    /// the keyword section only.
    func testSearchSections() throws {
        let app = launch(extra: demo + ["-PalmyOpenSection", "library"])
        openLibrary(app)
        let field = app.textFields["Search"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("coffee")
        sleep(2)
        shoot("search-results-light.png")
        app.terminate()
    }

    /// Capture session idle showing the dictation language chip.
    func testCaptureLanguageChip() throws {
        let app = launch(extra: ["-PalmyOpenCapture"])
        XCTAssertTrue(app.buttons["Tap to talk"].waitForExistence(timeout: 15))
        sleep(1)
        shoot("capture-lang-chip-light.png")
        app.terminate()
    }

    func testSubscriptionsList() throws {
        let app = launch(extra: demo + ["-PalmyOpenSection", "subscriptions"])
        XCTAssertTrue(app.staticTexts["Netflix"].waitForExistence(timeout: 15))
        sleep(1)
        shoot("subscriptions-list-light.png")
        app.terminate()
    }

    func testSubscriptionsForm() throws {
        let app = launch(extra: demo + ["-PalmyOpenSection", "subscriptions"])
        let add = app.buttons["Add renewal"]
        XCTAssertTrue(add.waitForExistence(timeout: 15))
        add.tap()
        sleep(1)
        shoot("subscriptions-form-light.png")
        app.terminate()
    }

    func testSubscriptionsEmpty() throws {
        let app = launch(extra: ["-PalmyOpenSection", "subscriptions"])
        sleep(2)
        shoot("subscriptions-empty-light.png")
        app.terminate()
    }

    /// Item detail → expand the collapsed "Full text" section.
    func testItemFullText() throws {
        let app = launch(extra: demo + ["-PalmyOpenItem", "Weekend market list"])
        let full = app.buttons["Full text"].firstMatch
        for _ in 0..<3 where !full.waitForExistence(timeout: 5) {
            app.swipeUp()
        }
        XCTAssertTrue(full.waitForExistence(timeout: 5))
        full.tap()
        sleep(1)
        shoot("item-fulltext-light.png")
        app.terminate()
    }

    /// Capture idle: big mic + "Tap to talk or type", no mascot.
    func testCaptureIdle() throws {
        let app = launch(extra: ["-PalmyOpenCapture"])
        XCTAssertTrue(app.staticTexts["Tap to talk or type"].waitForExistence(timeout: 15))
        sleep(1)
        shoot("capture-idle-light.png")
        app.terminate()
    }

    /// Drawer: Renewals row directly under the usage block.
    func testDrawer() throws {
        let app = launch(extra: demo + ["-PalmyOpenDrawer"])
        XCTAssertTrue(app.staticTexts["Renewals"].waitForExistence(timeout: 15))
        sleep(1)
        shoot("drawer-light.png")
        app.terminate()
    }

    /// Renewals screen: title, subtitle, sections.
    func testRenewalsList() throws {
        let app = launch(extra: demo + ["-PalmyOpenSection", "subscriptions"])
        XCTAssertTrue(app.staticTexts["Services you pay for"].waitForExistence(timeout: 15))
        sleep(1)
        shoot("renewals-list-light.png")
        app.terminate()
    }

    /// Server quota paths: a saved note whose extract 402s shows the
    /// "waiting for quota" caption, and a paused semantic search shows the
    /// upgrade row. Needs the device subject forced to the free cap in D1;
    /// screenshot-only (no assertions) so it passes either way.
    func testQuotaPaths() throws {
        let app = launch(extra: ["-PalmyOpenCapture"])
        let field = app.textViews["sessionComposer"].exists
            ? app.textViews["sessionComposer"] : app.textFields["sessionComposer"]
        if field.waitForExistence(timeout: 10) {
            field.tap()
            field.typeText("EVN electricity bill for November")
            let save = app.buttons["sessionSave"]
            if save.waitForExistence(timeout: 5) {
                save.tap()
                sleep(6)
                shoot("quota-waiting-light.png")
            }
        }
        app.terminate()

        let lib = launch(extra: demo + ["-PalmyOpenSection", "library"])
        openLibrary(lib)
        let search = lib.textFields["Search"].firstMatch
        if search.waitForExistence(timeout: 5) {
            search.tap()
            search.typeText("coffee receipt november")
            sleep(3)
            shoot("quota-semantic-paused-light.png")
        }
        lib.terminate()
    }

    /// Live Test Store check: minted session → paywall → purchase → Pro.
    /// Needs PALMY_REVENUECAT_KEY_DEBUG (test_…) in Local.xcconfig and a
    /// token minted into remote D1 at /tmp/rc_token.
    func testPaywallTestStore() throws {
        guard let token = try? String(contentsOfFile: "/tmp/rc_token", encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty else { return }
        let app = launch(extra: ["-PalmyTestSession", token, "-PalmyOpenDrawer"])
        sleep(3)
        // Usage block → paywall.
        if app.staticTexts["This week"].waitForExistence(timeout: 8) {
            app.staticTexts["This week"].tap()
        }
        let cont = app.buttons["paywallContinue"]
        guard cont.waitForExistence(timeout: 10) else {
            // Already Pro → paywall stays closed; still shoot Account.
            app.terminate()
            let acc0 = launch(extra: ["-PalmyTestSession", token, "-PalmyOpenDrawer"])
            sleep(3)
            if acc0.staticTexts["Account"].waitForExistence(timeout: 8) {
                acc0.staticTexts["Account"].tap()
            }
            sleep(3)
            shoot("account-after-purchase.png")
            acc0.terminate()
            return
        }
        sleep(1)
        shoot("paywall-teststore-light.png")
        if cont.isEnabled { cont.tap() }
        // RevenueCat Test Store confirms via an alert/sheet — accept it.
        sleep(3)
        shoot("paywall-teststore-sheet.png")
        for _ in 0..<10 {
            let valid = app.buttons["Test valid purchase"].firstMatch
            let confirm = app.buttons["Purchase"].firstMatch
            let buy = app.buttons["Buy"].firstMatch
            let subscribe = app.buttons["Subscribe"].firstMatch
            let ok = app.buttons["OK"].firstMatch
            if valid.exists { valid.tap(); sleep(3); continue }
            if confirm.exists { confirm.tap(); sleep(2); continue }
            if buy.exists { buy.tap(); sleep(2); continue }
            if subscribe.exists { subscribe.tap(); sleep(2); continue }
            if ok.exists { ok.tap(); sleep(1); continue }
            break
        }
        sleep(3)
        shoot("paywall-teststore-after.png")
        app.terminate()

        // Account → badge should read Pro after the refresh.
        let acc = launch(extra: ["-PalmyTestSession", token, "-PalmyOpenDrawer"])
        sleep(3)
        if acc.staticTexts["Account"].waitForExistence(timeout: 8) {
            acc.staticTexts["Account"].tap()
        }
        sleep(3)
        shoot("account-after-purchase.png")
        acc.terminate()
    }
}
