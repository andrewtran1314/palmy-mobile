import XCTest

final class AskQuotaUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testOpensMeetingResultFromLibrarySearch() {
        let app = launchForResultNavigation(["-PalmyOpenSection", "library"], appearance: "Light")
        let search = app.textFields["Search"]
        XCTAssertTrue(search.waitForExistence(timeout: 15))
        search.tap()
        search.typeText("Q1 budget review")
        app.buttons["libraryAskQuery"].tap()

        assertCanOpenMeetingResult(in: app, screenshot: "ask-library-meeting-detail")
    }

    func testOpensMeetingResultFromStandaloneAsk() {
        let app = launchForResultNavigation(["-PalmyOpenAsk"], appearance: "Dark")
        let composer = app.textFields["askComposer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 15))
        composer.tap()
        composer.typeText("Q1 budget review\n")

        assertCanOpenMeetingResult(in: app, screenshot: "ask-standalone-meeting-detail")
    }

    private func assertCanOpenMeetingResult(in app: XCUIApplication, screenshot: String) {
        let result = app.buttons["Open Q1 budget review"]
        XCTAssertTrue(result.waitForExistence(timeout: 8))
        result.tap()
        let title = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@",
                                                     "meetingEditTitle", "Q1 budget review")).firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = screenshot
        shot.lifetime = .keepAlways
        add(shot)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(result.waitForExistence(timeout: 5))
    }

    private func launchForResultNavigation(_ extra: [String], appearance: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-PalmyNoOnboarding", "-PalmyTempStore", "-PalmyNoPasteChip",
                               "-PalmyDemoMeeting", "-PalmyAskQuota", "-PalmyForce\(appearance)",
                               "-PalmyNow", "2026-12-03T08:40:00+07:00",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + extra
        app.launch()
        return app
    }

    func testQuotaKeepsKeywordResultsAndOffersPlansOncePerConversation() {
        for (appearance, language) in [("Light", "en"), ("Dark", "vi")] {
            let app = XCUIApplication()
            app.launchArguments = ["-PalmyNoOnboarding", "-PalmyTempStore", "-PalmyNoPasteChip",
                                   "-PalmyDemoData", "-PalmyForce\(appearance)", "-PalmyAskQuota",
                                   "-PalmyOpenSection", "library",
                                   "-PalmyNow", "2026-12-03T08:40:00+07:00",
                                   "-AppleLanguages", "(\(language))"]
            app.launch()
            let search = app.textFields.firstMatch
            XCTAssertTrue(search.waitForExistence(timeout: 15))
            search.tap()
            search.typeText("coffee")
            app.buttons["libraryAskQuery"].tap()

            let banner = app.staticTexts["askQuotaTitle"]
            let keywordText = language == "en" ? "Searched by keyword." : "Đã tìm theo từ khóa."
            let offlineText = language == "en" ? "Offline —" : "Ngoại tuyến —"
            XCTAssertTrue(banner.waitForExistence(timeout: 8))
            XCTAssertEqual(banner.label, language == "en"
                           ? "Weekly AI limit reached" : "Đã hết hạn mức AI tuần này")
            let match = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", keywordText))
            XCTAssertTrue(match.firstMatch.exists)
            XCTAssertFalse(app.staticTexts.containing(NSPredicate(
                format: "label BEGINSWITH %@", offlineText)).firstMatch.exists)
            XCTAssertTrue(app.buttons.containing(NSPredicate(
                format: "label CONTAINS[c] %@", "Highlands Coffee")).firstMatch.exists)

            let plans = app.buttons["askQuotaPlans"]
            let dismiss = app.buttons["askQuotaDismiss"]
            let composer = app.textFields["askComposer"]
            for button in [plans, dismiss] {
                XCTAssertTrue(button.isHittable)
                XCTAssertGreaterThanOrEqual(button.frame.height, 44)
                XCTAssertLessThan(button.frame.maxY, composer.frame.minY)
            }
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = "ask-quota-\(appearance.lowercased())"
            shot.lifetime = .keepAlways
            add(shot)

            if appearance == "Light" {
                dismiss.tap()
            } else {
                XCTAssertEqual(plans.label, "Xem gói")
                plans.tap()
                XCTAssertTrue(app.buttons["paywallAnnual"].waitForExistence(timeout: 8))
                app.navigationBars.buttons.firstMatch.tap()
                XCTAssertTrue(composer.waitForExistence(timeout: 5))
            }

            XCTAssertFalse(banner.exists)
            composer.tap()
            composer.typeText("Katinat\n")
            let followUp = app.descendants(matching: .any).matching(
                NSPredicate(format: "identifier == %@ AND label == %@", "askUserQuestion", "Katinat"))
            XCTAssertTrue(followUp.firstMatch.waitForExistence(timeout: 8))
            XCTAssertTrue(app.buttons.containing(NSPredicate(
                format: "label CONTAINS[c] %@", "Katinat")).firstMatch.waitForExistence(timeout: 5))
            XCTAssertFalse(banner.exists)
            app.terminate()
        }
    }
}
