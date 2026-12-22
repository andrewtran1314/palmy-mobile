import XCTest

final class EmailDraftUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testDictateRevisesTheLatestEmailAndKeepsMailActionAvailable() {
        let app = launch(["-PalmyDictate", "-PalmyDictateStyle", "email", "-PalmyForceLight",
                          "-PalmyFakeTranscript", "Tell the team the report is ready"])
        let done = app.buttons["dictateDone"]
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND enabled == true"),
                                                object: done)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 12), .completed)
        done.tap()
        let edit = app.buttons["dictateEditEmail"]
        XCTAssertTrue(edit.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["dictateOpenMail"].exists)
        edit.tap()

        XCTAssertEqual(app.textFields["emailDraftSubject"].value as? String, "Report update")
        revise(app, "Add the appendix", expecting: "The appendix is also ready for review.")
        revise(app, "Make it more professional", expecting: "Please share any feedback at your convenience.")
        let emailBody = element(app, "emailDraftBody")
        XCTAssertTrue((emailBody.value as? String)?.contains("The appendix is also ready for review.") == true)
        XCTAssertTrue(app.buttons["emailDraftOpenMail"].isEnabled)
        attach(app, "dictate-email-draft")
        app.navigationBars.buttons["Done"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.tap()
        XCTAssertTrue(emailBody.waitForExistence(timeout: 4))
        XCTAssertTrue((emailBody.value as? String)?.contains("Please share any feedback at your convenience.") == true)
    }

    func testMeetingRecapEmailUsesTheSubjectAndAllowsRevision() {
        let app = launch(["-PalmyOpenSection", "notetaker", "-PalmyForceDark",
                          "-PalmyDemoMeeting", "-PalmyFakeMeetingSummary"])
        let meeting = app.staticTexts["Q1 budget review"].firstMatch
        XCTAssertTrue(meeting.waitForExistence(timeout: 15))
        meeting.tap()
        let summary = app.buttons["meetingTab-summary"]
        XCTAssertTrue(summary.waitForExistence(timeout: 8))
        if !summary.isSelected { summary.tap() }
        let style = app.buttons["summaryStylePicker"]
        XCTAssertTrue(style.waitForExistence(timeout: 8))
        style.tap()
        app.buttons["Email recap"].tap()
        let send = app.buttons["meetingRecapEmail"]
        XCTAssertTrue(send.waitForExistence(timeout: 12))
        send.tap()
        XCTAssertEqual(app.textFields["emailDraftSubject"].value as? String, "Beta launch recap")
        let emailBody = element(app, "emailDraftBody")
        XCTAssertEqual(emailBody.value as? String,
                       "Hi team,\n\nThe beta will ship on Friday.\n\nNext steps\n\n- Linh will send the onboarding plan.\n\nBest regards,")
        revise(app, "Confirm the Friday deadline", expecting: "Please confirm whether Friday still works.")
        attach(app, "notetaker-email-draft")
    }

    func testMeetingAskEmailOpensAnEditorOverTheAnswer() {
        let app = launch(["-PalmyOpenSection", "notetaker", "-PalmyDemoMeeting", "-PalmyFakeMeetingAsk"])
        let bar = app.textFields["Ask about your meetings…"]
        XCTAssertTrue(bar.waitForExistence(timeout: 12))
        bar.tap()
        bar.typeText("Draft a launch recap email\n")
        let send = app.buttons["Send as email"]
        XCTAssertTrue(send.waitForExistence(timeout: 12))
        send.tap()
        XCTAssertTrue(app.textFields["emailDraftSubject"].waitForExistence(timeout: 5))
        revise(app, "Add the final review", expecting: "We’ll include a final review before sending.")
        app.navigationBars.buttons["Done"].tap()
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        send.tap()
        let emailBody = element(app, "emailDraftBody")
        XCTAssertTrue(emailBody.waitForExistence(timeout: 5))
        XCTAssertTrue((emailBody.value as? String)?.contains("We’ll include a final review before sending.") == true)
    }

    private func launch(_ args: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-PalmyNoOnboarding", "-PalmyTempStore", "-PalmyFakeEmailDraft",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + args
        app.launch()
        return app
    }

    private func revise(_ app: XCUIApplication, _ change: String, expecting expected: String) {
        let input = element(app, "emailDraftInstruction")
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        if !input.isHittable { app.scrollViews.firstMatch.swipeUp() }
        input.tap()
        input.typeText(change)
        let revise = app.buttons["emailDraftRevise"]
        if !revise.isHittable { app.scrollViews.firstMatch.swipeUp() }
        revise.tap()
        let emailBody = element(app, "emailDraftBody")
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", expected),
                                                object: emailBody)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 7), .completed)
        if !emailBody.isHittable { app.scrollViews.firstMatch.swipeDown() }
    }

    private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
