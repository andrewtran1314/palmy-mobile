import XCTest

/// Landing-page demo reel: one scripted pass recorded with
/// `xcrun simctl io <sim> recordVideo` while this test drives the app.
/// Beats: Home → Notetaker → record (fake live transcript) → save →
/// Daily summary streams → Email recap streams → EmailDraftSheet → send.
/// Everything is faked on-device, so no backend/network is needed.
final class DemoReelUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func beat(_ seconds: UInt32) { sleep(seconds) }

    func testDemoReel() throws {
        let transcript = "Alright everyone, quick sync on the beta launch. | " +
            "The onboarding flow is ready and Linh owns the final polish. | " +
            "We ship Friday morning, and the recap email goes out right after."
        let app = XCUIApplication()
        app.launchArguments = [
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
            "-PalmyNoOnboarding", "-PalmyTempStore", "-PalmyNoPasteChip",
            "-PalmyForceLight", "-PalmyNow", "2026-12-03T08:40:00+07:00",
            "-PalmyDemoData", "-PalmyDemoMeeting",
            "-PalmyFakeMeetingSummary", "-PalmyFakeEmailDraft",
            "-PalmyFakeTranscript", transcript,
        ]
        app.launch()

        // Beat 1 — Home with the demo library settles into view.
        XCTAssertTrue(app.buttons["Open menu"].waitForExistence(timeout: 20))
        beat(4)

        // Beat 2 — Notetaker tab: seeded meetings list.
        app.buttons["Notetaker"].firstMatch.tap()
        XCTAssertTrue(app.buttons["newMeeting"].waitForExistence(timeout: 10))
        beat(2)

        // Beat 3 — New meeting: title + start.
        app.buttons["newMeeting"].tap()
        let titleField = app.textFields["meetingTitleField"]
        XCTAssertTrue(titleField.waitForExistence(timeout: 8))
        beat(1)
        titleField.tap()
        let prefilled = (titleField.value as? String ?? "")
            .trimmingCharacters(in: .whitespaces)
        if !prefilled.isEmpty, prefilled != "Meeting title" {
            titleField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue,
                                       count: prefilled.count))
        }
        titleField.typeText("Q1 launch sync")
        beat(1)
        app.buttons["startRecording"].tap()

        // Beat 4 — live transcript streams (~11s of words + two pauses).
        XCTAssertTrue(app.staticTexts.matching(identifier: "meetingLiveSegment")
            .firstMatch.waitForExistence(timeout: 10))
        sleep(14)

        // Beat 5 — stop & save → meeting detail.
        app.buttons["stopRecording"].tap()
        let stop = app.buttons.matching(
            NSPredicate(format: "label == %@", "Stop and save")).firstMatch
        XCTAssertTrue(stop.waitForExistence(timeout: 8))
        beat(1)
        stop.tap()
        XCTAssertTrue(app.buttons["meetingTab-summary"].waitForExistence(timeout: 15))
        beat(2)

        // Beat 6 — Summary tab → Daily standup streams in.
        app.buttons["meetingTab-summary"].tap()
        beat(1)
        app.buttons["summaryStylePicker"].tap()
        let daily = app.buttons["Daily standup"]
        XCTAssertTrue(daily.waitForExistence(timeout: 5))
        daily.tap()
        sleep(9)

        // Beat 7 — same meeting → Email recap style.
        app.buttons["summaryStylePicker"].tap()
        let emailStyle = app.buttons["Email recap"]
        XCTAssertTrue(emailStyle.waitForExistence(timeout: 5))
        emailStyle.tap()
        sleep(8)

        // Beat 8 — Send as email → draft sheet → hand to a mail app.
        let send = app.buttons["meetingRecapEmail"]
        XCTAssertTrue(send.waitForExistence(timeout: 8))
        send.tap()
        XCTAssertTrue(app.buttons["emailDraftOpenMail"].waitForExistence(timeout: 8))
        beat(3)
        app.buttons["emailDraftOpenMail"].tap()
        beat(4)
    }
}
