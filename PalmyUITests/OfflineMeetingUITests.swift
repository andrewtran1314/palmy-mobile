import XCTest

/// Offline meetings: `-PalmyForceOfflineMeeting` forces the deferred
/// writer-only path — calm hint while recording, then the saved row says
/// the transcript is still coming instead of pretending to read.
final class OfflineMeetingUITests: XCTestCase {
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
         "-PalmyForceOfflineMeeting"]
    }

    func testSilencePromptsThenSavesWhenThereIsNoResponse() throws {
        let app = XCUIApplication()
        app.launchArguments = baseArgs + ["-PalmyOpenSection", "notetaker",
                                          "-PalmyFastMeetingInactivity"]
        app.launch()
        let newMeeting = app.buttons["newMeeting"]
        XCTAssertTrue(newMeeting.waitForExistence(timeout: 15))
        newMeeting.tap()
        let language = app.buttons["meetingSpeechLanguage"]
        XCTAssertTrue(language.waitForExistence(timeout: 5))
        language.tap()
        app.buttons["Vietnamese"].tap()
        app.buttons["startRecording"].tap()

        let warning = app.alerts["Still recording?"]
        XCTAssertTrue(warning.waitForExistence(timeout: 10))
        warning.buttons.matching(identifier: "meetingInactivityKeep").firstMatch.tap()
        XCTAssertTrue(warning.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.buttons["stopRecording"].isHittable)
        XCTAssertTrue(warning.waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["meetingTab-transcript"].waitForExistence(timeout: 15))
        XCTAssertFalse(warning.exists)
    }

    func testOfflineRecordingShowsHintThenPendingRow() throws {
        let transcript = "Quick sync about the launch we ship the beta on Friday Linh owns onboarding"
        let app = XCUIApplication()
        app.launchArguments = baseArgs + ["-PalmyForceLight", "-PalmyOpenSection",
                                          "notetaker", "-PalmyFakeTranscript", transcript]
        app.launch()

        XCTAssertTrue(app.buttons["newMeeting"].waitForExistence(timeout: 15))
        let start = app.buttons["startRecording"]
        for _ in 0..<5 where !start.exists {
            // Coordinate tap: plain .tap() sometimes computes {-1,-1} when
            // the second pane's header briefly obscures the "+" button.
            app.buttons["newMeeting"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            _ = start.waitForExistence(timeout: 2)
        }
        XCTAssertTrue(start.waitForExistence(timeout: 8))
        start.tap()

        XCTAssertTrue(app.buttons["stopRecording"].waitForExistence(timeout: 10))
        let hint = app.staticTexts["offlineTranscribeHint"]
        XCTAssertTrue(hint.waitForExistence(timeout: 8),
                      "offline meetings get the calm deferred hint")
        shoot("meeting-offline-recording-light.png")
        sleep(3)

        app.buttons["stopRecording"].tap()
        let confirm = app.buttons["Stop and save"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        // The new row lands above the current scroll offset — scroll the
        // lists back to the top (notetaker + library panes both mounted).
        for _ in 0..<10 {
            if app.staticTexts["Transcribing when you're back online…"].exists { break }
            for i in 0..<app.collectionViews.count {
                app.collectionViews.element(boundBy: i).swipeDown()
            }
        }
        let pending = app.staticTexts["Transcribing when you're back online…"]
        XCTAssertTrue(pending.waitForExistence(timeout: 15),
                      "the saved meeting waits for the deferred transcript")
        sleep(1)
        shoot("meeting-offline-row-light.png")
        app.terminate()
    }
}
