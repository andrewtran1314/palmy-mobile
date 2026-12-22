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

    private func liveRecorder(style: String, language: String, transcript: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-PalmyNoOnboarding", "-PalmyTempStore", "-PalmyNoPasteChip",
                               "-PalmyFakeMeetingAsk", "-PalmyOpenSection", "notetaker",
                               "-PalmyForce\(style)", "-AppleLanguages", "(\(language))",
                               "-AppleLocale", language == "vi" ? "vi_VN" : "en_US"] + transcript
        app.launch()
        let new = app.buttons["newMeeting"]
        XCTAssertTrue(new.waitForExistence(timeout: 15))
        new.tap()
        let start = app.buttons["startRecording"]
        XCTAssertTrue(start.waitForExistence(timeout: 8))
        start.tap()
        return app
    }

    private func attachLiveShot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func openSummary(style: String = "Light", language: String = "en",
                             extra: [String] = []) -> XCUIApplication {
        let app = launch(style: style, extra: ["-PalmyOpenSection", "notetaker",
                                             "-PalmyFakeMeetingSummary",
                                             "-AppleLanguages", "(\(language))",
                                             "-AppleLocale", language == "vi" ? "vi_VN" : "en_US"] + extra)
        let meeting = app.staticTexts["Q1 budget review"].firstMatch
        XCTAssertTrue(meeting.waitForExistence(timeout: 15))
        meeting.tap()
        XCTAssertTrue(app.buttons["summaryStylePicker"].waitForExistence(timeout: 8))
        return app
    }

    func testDailySummaryStreamsFormattedSectionsAndSettles() {
        let app = openSummary(extra: ["-palmy.summaryStyle", "daily"])
        let preferred = app.buttons["preferredMeetingSummary"]
        XCTAssertTrue(preferred.waitForExistence(timeout: 6))
        XCTAssertEqual(preferred.label, "Use Daily standup")
        preferred.tap()
        let partial = app.descendants(matching: .any)["streamingMeetingSummary"].firstMatch
        XCTAssertTrue(partial.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Outcomes"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '##' OR label CONTAINS '<<<META>>>'")).allElementsBoundByIndex.isEmpty)
        XCTAssertFalse(app.buttons["summaryStylePicker"].isEnabled)
        attachLiveShot("meeting-daily-summary-streaming-light")
        let final = NSPredicate(format: "enabled == true")
        expectation(for: final, evaluatedWith: app.buttons["summaryStylePicker"])
        waitForExpectations(timeout: 12)
        for heading in ["Outcomes", "Progress", "Blockers", "Action items"] {
            XCTAssertTrue(app.staticTexts[heading].firstMatch.exists, "\(heading) should be in the settled summary")
        }
        XCTAssertTrue(app.staticTexts["Linh owns the onboarding flow."].exists)
        attachLiveShot("meeting-daily-summary-light")
        XCTAssertFalse(partial.exists)
        app.buttons["Task checklist"].tap()
        XCTAssertTrue(app.staticTexts["Linh"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Remind me"].firstMatch.exists)
        app.navigationBars.buttons.firstMatch.tap()
        let savedMeeting = app.staticTexts["Q1 budget review"].firstMatch
        XCTAssertTrue(savedMeeting.waitForExistence(timeout: 8))
        savedMeeting.tap()
        XCTAssertTrue(app.staticTexts["Outcomes"].waitForExistence(timeout: 8))
        XCTAssertFalse(partial.exists)
    }

    func testCustomSummaryCanBeEditedAndRemembersTheFormat() {
        let app = openSummary(style: "Dark", language: "vi")
        let picker = app.buttons["summaryStylePicker"]
        picker.tap()
        app.buttons["Tùy chỉnh…"].tap()
        let apply = app.buttons["applyMeetingCustomFormat"]
        XCTAssertTrue(apply.waitForExistence(timeout: 8))
        let editor = app.descendants(matching: .any)["meetingCustomFormatInput"].firstMatch
        XCTAssertTrue(editor.exists)
        let example = "Rủi ro và người phụ trách"
        app.buttons[example].tap()
        XCTAssertTrue((editor.value as? String ?? "").contains(example))
        attachLiveShot("meeting-custom-format-dark-vi")
        apply.tap()
        let final = NSPredicate(format: "enabled == true AND label CONTAINS %@", "Định dạng tùy chỉnh")
        expectation(for: final, evaluatedWith: picker)
        waitForExpectations(timeout: 12)
        let cachedHeading = app.staticTexts["Who owns what"]
        XCTAssertTrue(cachedHeading.exists)

        picker.tap()
        app.buttons["Họp hằng ngày"].tap()
        let daily = NSPredicate(format: "enabled == true AND label CONTAINS %@", "Họp hằng ngày")
        expectation(for: daily, evaluatedWith: picker)
        waitForExpectations(timeout: 12)
        XCTAssertTrue(app.staticTexts["Outcomes"].exists)
        XCTAssertFalse(cachedHeading.exists)
        picker.tap()
        app.buttons["customMeetingSummaryStyle"].tap()
        XCTAssertTrue(cachedHeading.waitForExistence(timeout: 4))
        XCTAssertTrue(picker.isEnabled)
        XCTAssertTrue(picker.label.contains("Định dạng tùy chỉnh"))
        XCTAssertFalse(editor.exists)
        XCTAssertFalse(app.descendants(matching: .any)["streamingMeetingSummary"].firstMatch.exists)

        picker.tap()
        app.buttons["Sửa định dạng tùy chỉnh…"].tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        XCTAssertTrue((editor.value as? String ?? "").contains(example))
        XCTAssertTrue(apply.isEnabled)
    }

    func testInterruptedSummaryRestoresTheLastSavedVersion() {
        let app = openSummary(extra: ["-PalmyFailMeetingSummaryStream"])
        let original = app.staticTexts["Keep the Tet campaign, freeze new marketing spend until February"]
        XCTAssertTrue(original.exists)
        app.buttons["summaryStylePicker"].tap()
        app.buttons["Daily standup"].tap()
        XCTAssertTrue(app.staticTexts["Couldn’t finish this summary."].waitForExistence(timeout: 8))
        XCTAssertTrue(original.exists)
        XCTAssertTrue(app.buttons["Try again"].exists)
        XCTAssertFalse(app.staticTexts["Outcomes"].exists)
    }

    func testLiveAskUsesTheCurrentTranscriptWithoutStoppingRecording() {
        let app = liveRecorder(style: "Light", language: "en", transcript: [
            "-PalmyFakeTranscript", "Linh will share the beta checklist.",
        ])
        let ask = app.buttons["openLiveMeetingAsk"]
        XCTAssertTrue(ask.waitForExistence(timeout: 8))
        let segment = app.staticTexts["meetingLiveSegment"].firstMatch
        XCTAssertTrue(segment.waitForExistence(timeout: 8))
        let elapsed = app.staticTexts["recordingElapsed"].label
        attachLiveShot("notetaker-live-ask-entry-light")
        ask.tap()
        let question = app.textFields["liveMeetingQuestion"]
        XCTAssertTrue(question.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Still recording'")).firstMatch.exists
                      || app.descendants(matching: .any)["liveMeetingAskStatus"].firstMatch.exists)
        question.tap()
        question.typeText("Who will share the checklist?")
        XCTAssertTrue(app.buttons["sendLiveMeetingQuestion"].isHittable)
        attachLiveShot("notetaker-live-ask-keyboard-light")
        app.buttons["sendLiveMeetingQuestion"].tap()
        let answer = app.staticTexts["Linh will share the beta checklist."]
        XCTAssertTrue(answer.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Copy"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["Save to notes"].exists)
        attachLiveShot("notetaker-live-ask-answer-light")
        app.buttons["closeLiveMeetingAsk"].tap()
        XCTAssertTrue(ask.waitForExistence(timeout: 8))
        XCTAssertEqual(app.buttons["pauseResume"].label, "Pause")
        XCTAssertNotEqual(app.staticTexts["recordingElapsed"].label, elapsed)
        ask.tap()
        XCTAssertTrue(answer.waitForExistence(timeout: 8), "The current recording should keep its temporary chat.")
        app.buttons["closeLiveMeetingAsk"].tap()
        app.buttons["pauseResume"].tap()
        ask.tap()
        let status = app.descendants(matching: .any)["liveMeetingAskStatus"].firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 8))
        XCTAssertTrue(status.label.contains("Recording paused"))
        app.buttons["closeLiveMeetingAsk"].tap()
        app.buttons["stopRecording"].tap()
        let discard = app.alerts.buttons["Discard recording"]
        XCTAssertTrue(discard.waitForExistence(timeout: 8))
        discard.tap()
        let new = app.buttons["newMeeting"]
        XCTAssertTrue(new.waitForExistence(timeout: 8))
        new.tap()
        app.buttons["startRecording"].tap()
        XCTAssertTrue(ask.waitForExistence(timeout: 8))
        ask.tap()
        XCTAssertTrue(question.waitForExistence(timeout: 8))
        XCTAssertFalse(answer.exists, "A different take must not inherit the old live conversation.")
    }

    func testLiveAskShowsDeferredTranscriptionInVietnameseDarkMode() {
        let app = liveRecorder(style: "Dark", language: "vi", transcript: ["-PalmyForceOfflineMeeting"])
        let ask = app.buttons["openLiveMeetingAsk"]
        XCTAssertTrue(ask.waitForExistence(timeout: 8))
        ask.tap()
        let unavailable = app.staticTexts["liveAskUnavailable"]
        XCTAssertTrue(unavailable.waitForExistence(timeout: 8))
        XCTAssertEqual(unavailable.label, "Palmy sẽ chép lời bản ghi này sau khi bạn dừng ghi và kết nối mạng trở lại.")
        XCTAssertFalse(app.buttons["sendLiveMeetingQuestion"].isEnabled)
        XCTAssertFalse(app.buttons["Hold to talk"].exists)
        attachLiveShot("notetaker-live-ask-offline-dark-vi")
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
