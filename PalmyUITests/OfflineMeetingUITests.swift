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

    func testStopDialogOffersDiscardAndLeavesNoMeeting() {
        let app = XCUIApplication()
        app.launchArguments = baseArgs + ["-PalmyForceLight", "-PalmyOpenSection", "notetaker",
                                          "-AppleLanguages", "(en)"]
        app.launch()
        let newMeeting = app.buttons["newMeeting"]
        XCTAssertTrue(newMeeting.waitForExistence(timeout: 15))
        newMeeting.tap()
        let start = app.buttons["startRecording"]
        XCTAssertTrue(start.waitForExistence(timeout: 8))
        start.tap()
        let stop = app.buttons["stopRecording"]
        XCTAssertTrue(stop.waitForExistence(timeout: 10))
        stop.tap()
        let dialog = app.alerts["Stop this recording?"]
        XCTAssertTrue(dialog.waitForExistence(timeout: 5))
        XCTAssertTrue(dialog.buttons["Stop and save"].exists)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "meeting-discard-dialog"
        shot.lifetime = .keepAlways
        add(shot)
        dialog.buttons["Keep recording"].tap()
        XCTAssertTrue(stop.isHittable)
        stop.tap()
        dialog.buttons["Discard recording"].tap()
        XCTAssertTrue(newMeeting.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["meetingTab-transcript"].exists)
        XCTAssertFalse(app.staticTexts["Transcribing when you're back online…"].exists)
    }

    func testLiveActivityLockScreenControlsAndSavedLink() {
        let app = XCUIApplication()
        app.launchArguments = baseArgs + ["-PalmyOpenSection", "notetaker", "-AppleLanguages", "(en)"]
        app.launch()
        let newMeeting = app.buttons["newMeeting"]
        XCTAssertTrue(newMeeting.waitForExistence(timeout: 15))
        newMeeting.tap()
        let start = app.buttons["startRecording"]
        XCTAssertTrue(start.waitForExistence(timeout: 8))
        start.tap()
        XCTAssertTrue(app.buttons["stopRecording"].waitForExistence(timeout: 8))
        XCUIDevice.shared.press(.home)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        XCTAssertTrue(springboard.icons["Palmy"].waitForExistence(timeout: 8))
        let compactShot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        compactShot.name = "meeting-live-activity-compact"
        compactShot.lifetime = .keepAlways
        add(compactShot)
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.034)).press(forDuration: 1)
        if springboard.buttons["Stop and save"].waitForExistence(timeout: 3) {
            let expandedShot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            expandedShot.name = "meeting-live-activity-expanded"
            expandedShot.lifetime = .keepAlways
            add(expandedShot)
            springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.72)).tap()
        }
        let top = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.0))
        let middle = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.7))
        top.press(forDuration: 0.05, thenDragTo: middle)
        let pause = springboard.buttons["Pause"]
        XCTAssertTrue(pause.waitForExistence(timeout: 8))
        let allow = springboard.buttons["Allow"]
        if allow.exists { allow.tap() }
        let recordingShot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        recordingShot.name = "meeting-live-activity-lockscreen"
        recordingShot.lifetime = .keepAlways
        add(recordingShot)
        springboard.buttons["Mute"].tap()
        XCTAssertTrue(springboard.staticTexts["Microphone muted"].waitForExistence(timeout: 8))
        springboard.buttons["Unmute"].tap()
        XCTAssertTrue(springboard.staticTexts["Palmy · Recording"].waitForExistence(timeout: 8))
        pause.tap()
        let resume = springboard.buttons["Resume"]
        XCTAssertTrue(resume.waitForExistence(timeout: 8))
        resume.tap()
        XCTAssertTrue(pause.waitForExistence(timeout: 8))
        let stop = springboard.buttons["Stop and save"]
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        stop.tap()
        let saved = springboard.staticTexts["Meeting saved"]
        XCTAssertTrue(saved.waitForExistence(timeout: 12))
        saved.tap()
        XCTAssertTrue(app.buttons["meetingTab-transcript"].waitForExistence(timeout: 8))
        // The banner did its job — reopening Notification Center must not
        // show it again for the rest of the dismissal window.
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(springboard.icons["Palmy"].waitForExistence(timeout: 8))
        top.press(forDuration: 0.05, thenDragTo: middle)
        XCTAssertTrue(saved.waitForNonExistence(timeout: 8),
                      "tapped 'Meeting saved' banner must be dismissed, not linger")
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

    /// Offline from the start: the transcript slot shows the offline
    /// recording state instead of an empty live view — and no small hint.
    func testOfflineFromStartShowsRecordingState() throws {
        let app = XCUIApplication()
        app.launchArguments = baseArgs + ["-PalmyForceLight", "-PalmyOpenSection", "notetaker"]
        app.launch()

        XCTAssertTrue(app.buttons["newMeeting"].waitForExistence(timeout: 15))
        let start = app.buttons["startRecording"]
        for _ in 0..<5 where !start.exists {
            app.buttons["newMeeting"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            _ = start.waitForExistence(timeout: 2)
        }
        XCTAssertTrue(start.waitForExistence(timeout: 8))
        start.tap()

        XCTAssertTrue(app.staticTexts["recordingOfflineState"].waitForExistence(timeout: 8),
                      "offline-from-start shows the dedicated recording state")
        XCTAssertFalse(app.staticTexts["offlineTranscribeHint"].exists,
                       "the small hint only covers mid-meeting drops")
        XCTAssertFalse(app.buttons["openLiveMeetingAsk"].exists,
                       "nothing to ask while there is no transcript")
        shoot("meeting-offline-state-light.png")
        app.terminate()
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
        let hint = app.staticTexts["recordingOfflineState"]
        XCTAssertTrue(hint.waitForExistence(timeout: 8),
                      "offline meetings get the dedicated recording state")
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
