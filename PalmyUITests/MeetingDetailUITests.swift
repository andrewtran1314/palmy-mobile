import XCTest

/// Meeting detail redesign: three tabs (My thoughts / Transcript /
/// ✦ Summary), transcript bubbles, notes editor, Resume capsule.
/// `-PalmyDemoMeeting` seeds ready/failed/no-speech meetings.
final class MeetingDetailUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func shoot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func launch(appearance: String = "Light", extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-PalmyNoOnboarding", "-PalmyTempStore",
                               "-PalmyDemoMeeting", "-PalmyForce\(appearance)",
                               "-PalmyOpenSection", "notetaker",
                               "-PalmyNow", "2026-12-03T08:40:00+07:00"] + extra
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

        // Transcript tab: utterance bubbles.
        app.buttons["meetingTab-transcript"].tap()
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS 'budget review'"))
            .firstMatch.waitForExistence(timeout: 5))

        // My thoughts: placeholder + typing.
        app.buttons["meetingTab-thoughts"].tap()
        let editor = app.textViews["meetingNotesEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        let resume = app.buttons["meetingResume"]
        XCTAssertTrue(resume.isHittable)

        editor.tap()
        let done = app.buttons["meetingNotesDone"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        XCTAssertFalse(resume.exists)
        let thought = "Bring the pricing sheet next time\nAsk about launch dates"
        editor.typeText(thought)
        XCTAssertEqual(editor.value as? String, thought)
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        XCTAssertTrue(resume.isEnabled)

        app.buttons["meetingTab-transcript"].tap()
        app.buttons["meetingTab-thoughts"].tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, thought)
        XCTAssertFalse(done.exists)
    }

    func testSavedTranscriptShowsTheLiveUtteranceTimestamps() throws {
        let transcript = "Opening statement for this morning meeting about the next marketing budget. "
            + "Next we review the delivery schedule and look at unexpected staffing changes for Friday. "
            + "Finally we assign the follow up work before the team takes a break."
        let app = XCUIApplication()
        app.launchArguments = ["-PalmyNoOnboarding", "-PalmyTempStore", "-PalmyForceLight",
                               "-PalmyOpenSection", "notetaker", "-PalmyFakeTranscript", transcript]
        app.launch()
        let newMeeting = app.buttons["newMeeting"]
        XCTAssertTrue(newMeeting.waitForExistence(timeout: 15))
        newMeeting.tap()
        let start = app.buttons["startRecording"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        start.tap()

        let liveLines = app.staticTexts.matching(identifier: "meetingLiveSegment")
        XCTAssertTrue(liveLines.containing(NSPredicate(
            format: "label ENDSWITH %@", "takes a break.")).firstMatch.waitForExistence(timeout: 12))
        let liveSegments = liveLines.allElementsBoundByIndex.compactMap { element -> (String, String)? in
            let label = element.label
            guard let stampEnd = label.range(of: "] ") else { return nil }
            return (String(label[...stampEnd.lowerBound]),
                    String(label[stampEnd.upperBound...]))
        }
        XCTAssertGreaterThanOrEqual(Set(liveSegments.map(\.0)).count, 2)

        app.buttons["stopRecording"].tap()
        app.alerts.buttons.matching(NSPredicate(format: "label == %@", "Stop and save")).firstMatch.tap()
        let savedTab = app.buttons["meetingTab-transcript"]
        XCTAssertTrue(savedTab.waitForExistence(timeout: 15))
        savedTab.tap()
        for (stamp, text) in liveSegments {
            let savedStamp = app.staticTexts.matching(NSPredicate(format: "label == %@", stamp)).firstMatch
            XCTAssertTrue(savedStamp.waitForExistence(timeout: 5),
                          "Missing live timestamp \(stamp) in the saved transcript")
            XCTAssertTrue(app.staticTexts[text].exists, "Missing utterance: \(text)")
        }
        shoot("meeting-saved-timestamps")
    }

    func testThoughtsKeyboardReleasesWhenSwitchingTabs() throws {
        let app = launch(appearance: "Dark")
        let meeting = app.staticTexts["Q1 budget review"].firstMatch
        XCTAssertTrue(meeting.waitForExistence(timeout: 15))
        meeting.tap()
        let thoughts = app.buttons["meetingTab-thoughts"]
        XCTAssertTrue(thoughts.waitForExistence(timeout: 5))
        thoughts.tap()
        let editor = app.textViews["meetingNotesEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        let done = app.buttons["meetingNotesDone"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        editor.typeText("Bring the pricing sheet next time")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(done.frame.height, 44)
        XCTAssertLessThanOrEqual(done.frame.maxY, app.keyboards.firstMatch.frame.minY + 1)
        shoot("meeting-thoughts-editing-dark")

        app.buttons["meetingTab-transcript"].tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["meetingResume"].waitForExistence(timeout: 5))
    }

    func testRefinementPreviewsBeforeReplacingNotes() throws {
        let app = launch(extra: ["-PalmyFakeMeetingRefine"])
        let meeting = app.staticTexts["Q1 budget review"].firstMatch
        XCTAssertTrue(meeting.waitForExistence(timeout: 15))
        meeting.tap()
        let thoughts = app.buttons["meetingTab-thoughts"]
        XCTAssertTrue(thoughts.waitForExistence(timeout: 5))
        thoughts.tap()
        let menu = app.buttons["meetingRefineMenu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        XCTAssertFalse(menu.isEnabled)

        let editor = app.textViews["meetingNotesEditor"]
        editor.tap()
        editor.typeText("bring the pricing sheet next time")
        app.buttons["meetingNotesDone"].tap()
        XCTAssertTrue(menu.isEnabled)
        menu.tap()
        app.buttons["Fix grammar"].tap()
        let apply = app.buttons["meetingRefineApply"]
        XCTAssertTrue(apply.waitForExistence(timeout: 8))
        shoot("meeting-thoughts-refine-light")
        app.buttons["Close"].tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, "bring the pricing sheet next time")

        menu.tap()
        app.buttons["Fix grammar"].tap()
        XCTAssertTrue(apply.waitForExistence(timeout: 8))
        apply.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, "Bring the pricing sheet next time.")
    }
}
