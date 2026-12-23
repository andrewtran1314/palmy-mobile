import XCTest

/// Live audio-file probe: drives Notetaker end-to-end with `-PalmyAudioFile`
/// against prod, dumping screenshots + transcript lines to /tmp/palmy-artifacts
/// so real STT output can be inspected. Skips when the clip is missing.
final class NotetakerProbeUITests: XCTestCase {
    private func shot(_ name: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation
            .write(to: URL(fileURLWithPath: "/tmp/palmy-artifacts/probe-\(name).png"))
    }
    private func dump(_ text: String, _ name: String) {
        try? text.write(toFile: "/tmp/palmy-artifacts/probe-\(name).txt",
                        atomically: true, encoding: .utf8)
    }

    func testProbe() throws {
        guard FileManager.default.fileExists(atPath: "/tmp/palmy-artifacts/meeting.wav") else {
            throw XCTSkip("missing /tmp/palmy-artifacts/meeting.wav")
        }
        let app = XCUIApplication()
        app.launchArguments = [
            "-PalmyNoOnboarding", "-PalmyNoPasteChip", "-PalmyForceLight",
            "-PalmyTestLogin", "-PalmyOpenSection", "notetaker",
            "-PalmyAudioFile", "/tmp/palmy-artifacts/meeting.wav",
        ]
        // Direct Soniox key bypasses stt-token quota — for probes on
        // rate-limited test accounts.
        if let key = try? String(contentsOfFile: "/tmp/palmy-artifacts/soniox.key",
                                 encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           !key.isEmpty {
            app.launchArguments += ["-PalmySonioxKey", key]
        }
        app.launch()
        // TestLogin signs in async and bounces the tab back to Home — wait
        // for it to settle before driving the tab bar.
        sleep(10)
        app.buttons["Notetaker"].firstMatch.tap()
        sleep(3)
        shot("notetaker")
        let nm = app.buttons["newMeeting"]
        XCTAssertTrue(nm.waitForExistence(timeout: 15))
        nm.tap()
        sleep(2)
        shot("setup")
        let start = app.buttons["startRecording"]
        var out = "startRecording exists: \(start.exists)\n"
        start.tap()
        sleep(5)
        shot("recording-early")
        for tick in [10, 20, 30] {
            sleep(UInt32(tick == 10 ? 10 : 10))
            shot("rec-\(tick)")
            let lines = app.staticTexts.matching(identifier: "meetingLiveSegment")
            var dumpText = "=== t+\(tick)s, \(lines.count) lines ===\n"
            for i in 0..<lines.count {
                dumpText += lines.element(boundBy: i).label + "\n"
            }
            // speaker labels too
            let spk = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Speaker'"))
            for i in 0..<spk.count { dumpText += "SPK: " + spk.element(boundBy: i).label + "\n" }
            dump(dumpText, "lines-\(tick)")
        }
        let stop = app.buttons["stopRecording"]
        if stop.waitForExistence(timeout: 5) {
            stop.tap()
            let save = app.buttons["Stop and save"]
            if save.waitForExistence(timeout: 8) { save.tap() }
        }
        sleep(4)
        shot("afterStop")
        let tab = app.buttons["meetingTab-transcript"]
        if tab.waitForExistence(timeout: 15) {
            tab.tap(); sleep(2)
            shot("saved")
            let texts = app.staticTexts.allElementsBoundByIndex
                .map(\.label).joined(separator: "\n")
            dump(texts, "saved-texts")
        }
        dump(out, "result")
    }

    /// Deferred path: force-offline recording saves with the pending marker,
    /// then the DeferredTranscriber must cloud-transcribe and clear the
    /// "Transcribing…" pill. Reproduces the stuck-pill bug.
    func testDeferredProbe() throws {
        guard FileManager.default.fileExists(atPath: "/tmp/palmy-artifacts/meeting.wav") else {
            throw XCTSkip("missing /tmp/palmy-artifacts/meeting.wav")
        }
        let app = XCUIApplication()
        app.launchArguments = [
            "-PalmyNoOnboarding", "-PalmyNoPasteChip", "-PalmyForceLight",
            "-PalmyTestLogin", "-PalmyOpenSection", "notetaker",
            "-PalmyAudioFile", "/tmp/palmy-artifacts/meeting.wav",
            "-PalmyDeferMeetingStream",
        ]
        app.launch()
        sleep(10)
        app.buttons["Notetaker"].firstMatch.tap()
        sleep(2)
        let nm = app.buttons["newMeeting"]
        XCTAssertTrue(nm.waitForExistence(timeout: 15))
        nm.tap()
        sleep(2)
        let start = app.buttons["startRecording"]
        XCTAssertTrue(start.waitForExistence(timeout: 8))
        start.tap()
        sleep(15)
        let stop = app.buttons["stopRecording"]
        XCTAssertTrue(stop.waitForExistence(timeout: 10))
        stop.tap()
        let save = app.buttons["Stop and save"]
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        save.tap()

        // Watch the pill: it should appear, then clear once deferred
        // transcription finishes. Log the state every 10s for 4 min.
        var log = ""
        var cleared = false
        for tick in stride(from: 0, through: 240, by: 10) {
            sleep(10)
            let pill = app.staticTexts["Transcribing…"].exists
                || app.staticTexts["Transcribing when you're back online…"].exists
            let summaryPill = app.staticTexts["Polishing your summary…"].exists
            log += "t+\(tick)s pill=\(pill) summary=\(summaryPill)\n"
            if tick % 30 == 0 { shot("def-\(tick)") }
            if !pill && tick > 20 { cleared = true; break }
        }
        shot("def-final")
        let texts = app.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: "\n")
        dump(texts, "def-saved-texts")
        dump(log, "def-log")
        XCTAssertTrue(cleared, "pending marker never cleared:\n\(log)")
    }
}
