import XCTest

/// Meeting ask: per-meeting composer (chips → answer sheet → citation
/// deep-link into the transcript) and the fixed summary states; plus the
/// cross-meeting bar. `-PalmyFakeMeetingAsk` stubs the answer so no
/// network is needed; `-PalmyDemoMeeting` seeds three meetings
/// (ready / failed / no-speech).
final class MeetingAskUITests: XCTestCase {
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
        try? XCUIScreen.main.screenshot().pngRepresentation
            .write(to: shotDir.appendingPathComponent(name))
    }

    private var baseArgs: [String] {
        ["-PalmyNoOnboarding", "-PalmyTempStore", "-PalmyNoPasteChip",
         "-PalmyDemoMeeting", "-PalmyFakeMeetingAsk",
         "-PalmyNow", "2026-12-03T08:40:00+07:00"]
    }

    private func launch(style: String = "Light", extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = baseArgs + ["-PalmyForce\(style)"] + extra
        app.launch()
        return app
    }

    /// The populated tab keeps Ask, the meeting states, and the bottom action.
    func testNotetakerHeaderAndStates() throws {
        let app = launch(extra: ["-PalmyOpenSection", "notetaker"])
        let newMeeting = app.buttons["newMeeting"]
        XCTAssertTrue(newMeeting.waitForExistence(timeout: 15))
        XCTAssertTrue(newMeeting.isHittable)
        XCTAssertGreaterThan(newMeeting.frame.midY, app.frame.midY)
        XCTAssertTrue(app.textFields["Ask about your meetings…"].exists
                      || app.otherElements["meetingAskBar"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.staticTexts["Couldn't summarize"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["No speech recorded"].exists)
        shoot("notetaker-ask-header-light.png")
        app.terminate()
    }

    /// Detail: chips above the composer → answer sheet with citation →
    /// citation tap expands the transcript and lands on the utterance.
    func testPerMeetingAskFlow() throws {
        let app = launch(extra: ["-PalmyOpenSection", "notetaker"])
        XCTAssertTrue(app.buttons["newMeeting"].waitForExistence(timeout: 15))
        app.staticTexts["Q1 budget review"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Q1 budget review"]
            .waitForExistence(timeout: 8))
        // Suggestion chips above the composer.
        let chip = app.buttons["What did we decide about marketing spend?"]
        XCTAssertTrue(chip.waitForExistence(timeout: 8))
        shoot("meeting-ask-composer-light.png")
        chip.tap()
        sleep(2)
        // Answer sheet reveals the (fake) answer with a citation chip.
        let citation = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Open citation at'"))
            .firstMatch
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS 'ship the beta on Friday'"))
            .firstMatch.waitForExistence(timeout: 10),
            "fake answer should reveal in the sheet")
        XCTAssertTrue(citation.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Copy"].exists)
        XCTAssertTrue(app.buttons["Save to notes"].exists)
        shoot("meeting-ask-sheet-light.png")
        // Citation → transcript expands and highlights the utterance.
        citation.tap()
        sleep(1)
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS 'the numbers'"))
            .firstMatch.waitForExistence(timeout: 5),
            "citation should expand the transcript")
        shoot("meeting-ask-citation-light.png")
        app.terminate()
    }

    /// Cross-meeting bar: question → sheet with cited answer; the citation
    /// deep-links into that meeting's detail.
    func testCrossMeetingAsk() throws {
        let app = launch(extra: ["-PalmyOpenSection", "notetaker"])
        let bar = app.textFields["Ask about your meetings…"]
        XCTAssertTrue(bar.waitForExistence(timeout: 15))
        bar.tap()
        bar.typeText("When does the beta ship?\n")
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS 'ship the beta on Friday'"))
            .firstMatch.waitForExistence(timeout: 10))
        shoot("notetaker-ask-answer-light.png")
        let citation = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Open citation at'")).firstMatch
        XCTAssertTrue(citation.waitForExistence(timeout: 8))
        citation.tap()
        // Detail pushed: the tab bar exists regardless of that meeting's
        // summary state (a failed meeting shows a status pill, not the
        // composer).
        XCTAssertTrue(app.buttons["meetingTab-transcript"]
            .waitForExistence(timeout: 8),
            "citation should push the meeting detail")
        app.terminate()
    }
}
