import XCTest

/// End-to-end pipeline timing on the sim: `-PalmyAudioFile` streams a real
/// ~24s vi clip through Soniox/prod, then we measure how long the post-save
/// pipeline takes to land a summary. Second test forces the deferred path
/// (offline recording → pending audio) and relaunches without the flag so
/// the DeferredTranscriber drains it against the real backend.
final class PipelineSpeedUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private static let audioPath = "/tmp/palmy-artifacts/meeting.wav"
    private var shotDir = URL(fileURLWithPath: "/tmp/palmy-artifacts")

    private var baseArgs: [String] {
        ["-PalmyNoOnboarding", "-PalmyNoPasteChip", "-PalmyForceLight",
         "-PalmyTestLogin", "-PalmyOpenSection", "notetaker"]
    }

    private func shoot(_ name: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation
            .write(to: shotDir.appendingPathComponent(name))
    }

    private func recordMeeting(_ app: XCUIApplication, seconds: UInt32) {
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
        sleep(seconds)
        app.buttons["stopRecording"].tap()
    }

    /// Polls the status pill until it's gone (settled) or timeout. Returns
    /// (elapsed, labelsSeen).
    @discardableResult
    private func waitForSettle(_ app: XCUIApplication, from t0: Date,
                               timeout: TimeInterval) -> (TimeInterval, [String]) {
        var labels: [String] = []
        var settledSince: Date?
        while Date().timeIntervalSince(t0) < timeout {
            let pill = app.staticTexts["meetingProcessingStatus"]
            if pill.exists {
                settledSince = nil
                if !labels.contains(pill.label) { labels.append(pill.label) }
            } else {
                if settledSince == nil { settledSince = Date() }
                // Two consecutive pill-free polls = settled.
                if Date().timeIntervalSince(settledSince!) > 2 { break }
            }
            usleep(500_000)
        }
        return (Date().timeIntervalSince(t0), labels)
    }

    private var summaryPill: XCUIElement {
        XCUIApplication().staticTexts["meetingProcessingStatus"]
    }

    // MARK: - Live meeting: healthy stream → stop → summary, no defer

    func testLiveMeetingPipelineIsFast() throws {
        guard FileManager.default.fileExists(atPath: Self.audioPath) else {
            throw XCTSkip("missing \(Self.audioPath)")
        }
        let app = XCUIApplication()
        app.launchArguments = baseArgs + ["-PalmyAudioFile", Self.audioPath]
        app.launch()
        recordMeeting(app, seconds: 32)

        let save = app.buttons["Stop and save"]
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        let t0 = Date()
        save.tap()

        let (elapsed, labels) = waitForSettle(app, from: t0, timeout: 120)
        shoot("pipeline-live-final.png")
        NSLog("PIPELINE live: %.1fs labels=%@", elapsed, labels)
        XCTAssertFalse(labels.contains { $0.contains("Transcribing") },
                       "healthy live meeting showed Transcribing… — stream got deferred: \(labels)")
        XCTAssertFalse(labels.contains { $0.contains("Couldn't summarize") },
                       "summary failed: \(labels)")
        XCTAssertLessThan(elapsed, 90,
                          "post-save pipeline took \(elapsed)s: \(labels)")
    }

    // MARK: - Deferred: offline recording → relaunch → full drain

    func testDeferredMeetingDrainsAfterRelaunch() throws {
        guard FileManager.default.fileExists(atPath: Self.audioPath) else {
            throw XCTSkip("missing \(Self.audioPath)")
        }
        let app = XCUIApplication()
        app.launchArguments = baseArgs
            + ["-PalmyAudioFile", Self.audioPath, "-PalmyForceOfflineMeeting"]
        app.launch()
        recordMeeting(app, seconds: 32)

        let save = app.buttons["Stop and save"]
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        save.tap()
        shoot("pipeline-deferred-saved.png")
        app.terminate()

        // Relaunch without the force flag — the deferred transcriber must
        // drain the pending audio and land a summary.
        app.launchArguments = baseArgs
        let t0 = Date()
        app.launch()
        app.buttons["Notetaker"].firstMatch.tap()
        let row = app.cells.firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        row.tap()
        let (elapsed, labels) = waitForSettle(app, from: t0, timeout: 300)
        shoot("pipeline-deferred-final.png")
        NSLog("PIPELINE deferred: %.1fs labels=%@", elapsed, labels)
        XCTAssertFalse(labels.contains { $0.contains("Couldn't summarize") },
                       "summary failed: \(labels)")
        XCTAssertLessThan(elapsed, 240,
                          "deferred pipeline took \(elapsed)s: \(labels)")
    }
}
