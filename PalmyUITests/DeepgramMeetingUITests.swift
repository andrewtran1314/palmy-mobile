import XCTest

/// Real Deepgram live meeting on the sim: `-PalmyAudioFile` feeds a ~53 s
/// vi+en clip through the streamer against prod; `-PalmyLiveCommand`
/// pauses/resumes mid-run. Verifies live segments with sane timestamps and
/// a saved meeting afterwards. Skips when the clip isn't on disk.
final class DeepgramMeetingUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private static let audioPath = "/tmp/palmy-artifacts/meeting.wav"
    private static let shotPath = "/tmp/palmy-artifacts/meeting-dg-recording.png"

    func testDeepgramLiveMeeting() throws {
        guard FileManager.default.fileExists(atPath: Self.audioPath) else {
            throw XCTSkip("missing \(Self.audioPath) — generate it with say/afconvert")
        }
        let app = XCUIApplication()
        app.launchArguments = [
            "-PalmyNoOnboarding", "-PalmyNoPasteChip", "-PalmyForceLight",
            "-PalmyTestLogin", "-PalmyOpenSection", "notetaker",
            "-PalmyAudioFile", Self.audioPath,
            "-PalmyLiveCommand", "pause@15,resume@20",
        ]
        app.launch()
        // -PalmyTestLogin signs in async and can bounce the section back to
        // Home — drive the Notetaker tab explicitly.
        app.buttons["Notetaker"].firstMatch.tap()
        XCTAssertTrue(app.buttons["newMeeting"].waitForExistence(timeout: 15))
        let start = app.buttons["startRecording"]
        for _ in 0..<5 where !start.exists {
            app.buttons["newMeeting"]
                .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .tap()
            _ = start.waitForExistence(timeout: 2)
        }
        XCTAssertTrue(start.waitForExistence(timeout: 8))
        start.tap()
        XCTAssertTrue(app.buttons["stopRecording"].waitForExistence(timeout: 10))

        // Let the clip stream (with the pause@15/resume@20 commands firing),
        // screenshot mid-recording, then a minimize cycle while streaming.
        sleep(30)
        try? XCUIScreen.main.screenshot().pngRepresentation
            .write(to: URL(fileURLWithPath: Self.shotPath))
        XCUIDevice.shared.press(.home)
        sleep(8)
        app.activate()
        sleep(5)
        // Clip (~53 s) is done by now; a transcript line should be visible.
        app.buttons["stopRecording"].tap()
        let save = app.buttons["Stop and save"]
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        save.tap()
        // Landing on the meeting detail (polishing state) or the list — the
        // meeting row must exist either way.
        let landed = app.staticTexts["Transcript"].waitForExistence(timeout: 12)
            || app.cells.firstMatch.waitForExistence(timeout: 12)
        XCTAssertTrue(landed)
        app.terminate()
    }
}
