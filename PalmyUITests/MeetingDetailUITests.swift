import XCTest

/// Meeting detail redesign: three tabs (My thoughts / Transcript /
/// ✦ Summary), transcript bubbles, notes editor, Resume capsule.
/// `-PalmyDemoMeeting` seeds ready/failed/no-speech meetings.
final class MeetingDetailUITests: XCTestCase {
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

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-PalmyNoOnboarding", "-PalmyTempStore",
                               "-PalmyDemoMeeting", "-PalmyForceLight",
                               "-PalmyOpenSection", "notetaker",
                               "-PalmyNow", "2026-12-03T08:40:00+07:00"]
        app.launch()
        return app
    }

    func testTabsNotesAndResume() throws {
        let app = launch()
        XCTAssertTrue(app.buttons["newMeeting"].waitForExistence(timeout: 15))
        app.staticTexts["Q1 budget review"].firstMatch.tap()

        // Summary-ready meeting lands on the Summary tab.
        XCTAssertTrue(app.buttons["meetingTab-summary"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["meetingTab-thoughts"].exists)
        XCTAssertTrue(app.buttons["meetingTab-transcript"].exists)
        shoot("v11/meeting-detail-light.png")

        // Transcript tab: utterance bubbles.
        app.buttons["meetingTab-transcript"].tap()
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS 'budget review'"))
            .firstMatch.waitForExistence(timeout: 5))
        shoot("v11/meeting-detail-transcript-light.png")

        // My thoughts: placeholder + typing.
        app.buttons["meetingTab-thoughts"].tap()
        let editor = app.textViews["meetingNotesEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        editor.typeText("Bring the pricing sheet next time")
        shoot("v11/meeting-detail-notes-light.png")

        // Resume capsule is present and enabled.
        let resume = app.buttons["meetingResume"]
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        XCTAssertTrue(resume.isEnabled)
    }
}
