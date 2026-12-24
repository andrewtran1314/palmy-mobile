import XCTest
import AVFoundation
import PalmyCore
@testable import Palmy

final class MeetingDeepgramTests: XCTestCase {
    @MainActor
    func testLiveAskAlwaysIncludesRecentSpeechAndStaysWithinTranscriptBudget() throws {
        let id = UUID()
        var segments = (0..<52).map { MeetingSegment(seconds: $0 * 3, text: "A general update from the team.") }
        segments[0].text = "The renewal decision was to stay with the current vendor."
        segments[51].text = String(repeating: "👋🏼 tiếng Việt. ", count: 115) + "Newest decision: ship on Friday."
        segments.append(.init(seconds: 2, text: "A late transcript segment from the beginning."))
        let windows = MeetingAskViewModel.liveWindows(segments, recordingId: id)
        let selected = MeetingAskViewModel.pickLiveWindows(windows, question: "What was the renewal decision?")

        XCTAssertEqual(selected.count, 10)
        XCTAssertTrue(selected.allSatisfy { $0.meetingId == id })
        XCTAssertLessThanOrEqual(selected.reduce(0) { $0 + $1.text.utf16.count }, 12_000)
        XCTAssertTrue(selected.contains { $0.text.contains("stay with the current vendor") })
        XCTAssertTrue(try XCTUnwrap(selected.last).text.contains("ship on Friday"))
        XCTAssertTrue(windows.contains { $0.text.contains("👋🏼 tiếng Việt") })
        XCTAssertTrue(MeetingAskViewModel.liveWindows([.init(seconds: 0, text: " \n ")], recordingId: id).isEmpty)
    }

    @MainActor
    func testLiveAskOnlyShowsCitationQuotesFromTheSentRecordingWindow() {
        let id = UUID().uuidString
        let context = [MeetingAskWindow(meetingId: id, start: 28, text: "[0:28] The beta ships Friday.")]
        let valid = MeetingAskResult.Citation(meetingId: id, start: 28, quote: "The beta ships Friday.")
        XCTAssertEqual(MeetingAskViewModel.liveCitations([
            .init(meetingId: UUID().uuidString, start: 28, quote: valid.quote),
            .init(meetingId: id, start: 5, quote: valid.quote),
            .init(meetingId: id, start: 28, quote: "The beta ships Monday."),
            valid,
        ], in: context), [valid])
    }

    func testActivityRoutesToSpecificRecordingOrSavedMeetingWithoutCrossingIDs() {
        let recording = UUID()
        let meeting = UUID()
        let active = MeetingActivityRoute(url: MeetingActivityRoute(recordingId: recording, itemId: nil).url)
        XCTAssertEqual(active.recordingId, recording)
        XCTAssertNil(active.itemId)
        let saved = MeetingActivityRoute(url: MeetingActivityRoute(recordingId: nil, itemId: meeting).url)
        XCTAssertEqual(saved.itemId, meeting)
        XCTAssertNil(saved.recordingId)
        XCTAssertFalse(MeetingActivityAttributes.ContentState(phase: "saving").canControl)
        XCTAssertFalse(MeetingActivityAttributes.ContentState(phase: "ready").canControl)
        XCTAssertTrue(MeetingActivityAttributes.ContentState(phase: "paused").canControl)
    }

    @MainActor
    func testActivityIntentsDispatchWithoutWaitingForATimerAndIgnorePreviousRecording() async throws {
        let id = UUID()
        var received: [String] = []
        MeetingCommands.register(recordingId: id) { received.append($0) }
        defer { MeetingCommands.clear(recordingId: id) }
        _ = try await PauseMeetingIntent(recordingId: UUID()).perform()
        _ = try await PauseMeetingIntent(recordingId: id).perform()
        _ = try await MuteMeetingIntent(recordingId: id, muted: true).perform()
        _ = try await ResumeMeetingIntent(recordingId: id).perform()
        _ = try await StopMeetingIntent(recordingId: id).perform()
        MeetingCommands.clear(recordingId: id)
        _ = try await ResumeMeetingIntent(recordingId: id).perform()
        XCTAssertEqual(received, ["pause", "mute", "resume", "stop"])
    }

    func testStartupPCMFlushesInOrderOnlyAfterOpenThenStreamsNewFrames() throws {
        let mic = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let encoder = MeetingPCM16Encoder()
        let queue = MeetingStartupAudio()
        func audio(_ level: Float) throws -> Data {
            let input = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: mic, frameCapacity: 4_800))
            input.frameLength = 4_800
            input.floatChannelData?[0].update(repeating: level, count: 4_800)
            return encoder.encode(input)
        }
        let first = try audio(0.3)
        let second = try audio(0.0)
        let afterOpen = try audio(-0.3)
        XCTAssertFalse(first.isEmpty)
        XCTAssertFalse(queue.append(first))
        XCTAssertFalse(queue.append(second))
        XCTAssertEqual(queue.drain(), [])
        XCTAssertEqual(queue.drain(opened: true), [first, second])
        XCTAssertTrue(queue.append(afterOpen))
        XCTAssertEqual(queue.drain(), [afterOpen])
        XCTAssertEqual(queue.drain(), [])
        XCTAssertEqual(queue.seconds, 0.3, accuracy: 0.025)
    }

    func testStartupOverflowRequestsCompleteLocalFallbackRatherThanSendingTruncatedAudio() {
        let queue = MeetingStartupAudio(capacity: 8)
        XCTAssertFalse(queue.append(Data(repeating: 1, count: 8)))
        XCTAssertTrue(queue.append(Data(repeating: 2, count: 2)))
        XCTAssertFalse(queue.append(Data(repeating: 3, count: 2)))
        XCTAssertNil(queue.drain(opened: true))
    }

    @MainActor
    func testSilentCloudTakeReportsPCMTimeOnceOnStopWithOrWithoutCompletion() {
        for completes in [false, true] {
            let engine = SilentCloudEngine()
            let transcriber = SpeechTranscriber()
            transcriber.engineOverride = engine
            var reports: [(Int, Int)] = []
            transcriber.onCloudUsage = { reports.append(($0, $1)) }
            transcriber.start()
            engine.sent.recordPCM16(Data(repeating: 0, count: 40_000))
            transcriber.stop(allowPolishCompletion: completes)
            transcriber.stop()
            XCTAssertEqual(reports.count, 1)
            XCTAssertEqual(reports.first?.0, 0)
            XCTAssertEqual(reports.first?.1, 2)
        }
    }

    func testVoiceDisplayUsesMinutesEvenForVeryShortTakes() {
        XCTAssertEqual(DrawerView.voiceMeterText(seconds: 0, limit: 1800), "0/30 min")
        XCTAssertEqual(DrawerView.voiceMeterText(seconds: 1, limit: 1800), "<1/30 min")
        XCTAssertEqual(DrawerView.voiceMeterText(seconds: 59, limit: 1800), "<1/30 min")
        XCTAssertEqual(DrawerView.voiceMeterText(seconds: 60, limit: 1800), "1/30 min")
        XCTAssertEqual(DrawerView.voiceMeterText(seconds: 132, limit: 1800), "2/30 min")
    }

    private func msg(_ json: String) -> [String: Any] {
        (try! JSONSerialization.jsonObject(with: json.data(using: .utf8)!)
            as? [String: Any])!
    }

    // MARK: DeepgramTimeMap

    func testTimeMapBeforeAnyAnchorMapsLinearly() {
        let m = DeepgramTimeMap()
        XCTAssertEqual(m.meetingSeconds(for: 0), 0)
        XCTAssertEqual(m.meetingSeconds(for: 12.5), 12.5)
    }

    func testTimeMapPauseGapShiftsLaterSegments() {
        var m = DeepgramTimeMap()
        // Sent 10 s of audio by meeting-second 10, paused 5 s, resumed at 15.
        m.anchor(sent: 10, meeting: 15)
        // Result at sent=12 (2 s into the resumed audio) → meeting 17.
        XCTAssertEqual(m.meetingSeconds(for: 12), 17)
        // Results before the pause still map 1:1.
        XCTAssertEqual(m.meetingSeconds(for: 5), 5)
    }

    func testTimeMapReconnectFreshMapAnchoredAtMeetingTime() {
        // Reconnects reset the map (the sent clock restarts at 0 on the new
        // socket), anchored at the reconnect moment's meeting time.
        var m = DeepgramTimeMap()
        m.anchor(sent: 0, meeting: 62)
        XCTAssertEqual(m.meetingSeconds(for: 3.5), 65.5)
    }

    func testTimeMapLateFinalBeforeResumeAnchorKeepsOldMapping() {
        // A final for pre-pause audio can land AFTER the resume anchor was
        // added — its `start` must still map through the earlier anchor.
        var m = DeepgramTimeMap()
        m.anchor(sent: 10, meeting: 15)   // resume at meeting 15
        XCTAssertEqual(m.meetingSeconds(for: 8), 8)    // pre-pause audio
        XCTAssertEqual(m.meetingSeconds(for: 11), 16)  // post-resume audio
    }

    func testLateFinalHasNoStitchRangeAcrossResumeAnchor() {
        var m = DeepgramTimeMap()
        m.anchor(sent: 10, meeting: 10)
        XCTAssertNil(m.stitchRange(start: 9.8, end: 10.1))
        XCTAssertNil(m.stitchRange(start: 9, end: 9.5))
        XCTAssertEqual(m.stitchRange(start: 10.2, end: 10.8), 10.2...10.8)
    }

    func testTimeMapAnchorsApplyFromTheirSentPoint() {
        var m = DeepgramTimeMap()
        m.anchor(sent: 5, meeting: 10)   // pause
        m.anchor(sent: 8, meeting: 20)   // second pause
        XCTAssertEqual(m.meetingSeconds(for: 6), 11)
        XCTAssertEqual(m.meetingSeconds(for: 8), 20)
        XCTAssertEqual(m.meetingSeconds(for: 10), 22)
    }

    // MARK: Results → Parsed

    func testParseFinalWithStart() {
        let p = DeepgramMeetingStream.parse(
            msg(#"{"type":"Results","start":12.4,"is_final":true,"channel":{"alternatives":[{"transcript":"Xin chào."}]}}"#))!
        XCTAssertEqual(p.transcript, "Xin chào.")
        XCTAssertTrue(p.isFinal)
        XCTAssertEqual(p.start, 12.4)
        XCTAssertNil(p.speechEnd, "do not assume a speech end when word timings are absent")
    }

    func testMeetingStreamRequestsSpeakersAndKeepsPreciseWordTimings() throws {
        let url = DeepgramMeetingStream.listenURL(language: .automatic).absoluteString
        XCTAssertTrue(url.contains("diarize=true"))
        XCTAssertFalse(DeepgramEngine.listenURL().absoluteString.contains("diarize"))
        let p = try XCTUnwrap(DeepgramMeetingStream.parse(msg(
            #"{"type":"Results","is_final":true,"start":2,"channel":{"alternatives":[{"transcript":"xin chào","words":[{"speaker":0,"start":2.25,"end":2.65},{"speaker":0,"start":2.75,"end":3.15}]}]}}"#
        )))
        XCTAssertEqual(p.start, 2, "visible and saved stamps still use the stream segment start")
        XCTAssertEqual(p.speechStart, 2.25)
        XCTAssertEqual(p.speechEnd, 3.15)
        XCTAssertEqual(p.speaker, 0)
        XCTAssertFalse(p.mixedSpeakers)

        let mixed = try XCTUnwrap(DeepgramMeetingStream.parse(msg(
            #"{"type":"Results","is_final":true,"start":0,"channel":{"alternatives":[{"transcript":"yes no","words":[{"speaker":0,"start":0.3,"end":0.5},{"speaker":1,"start":0.6,"end":0.9}]}]}}"#
        )))
        XCTAssertNil(mixed.speaker)
        XCTAssertTrue(mixed.mixedSpeakers)
    }

    func testParseInterim() {
        let p = DeepgramMeetingStream.parse(
            msg(#"{"type":"Results","start":0.8,"is_final":false,"channel":{"alternatives":[{"transcript":"hello the"}]}}"#))!
        XCTAssertEqual(p.transcript, "hello the")
        XCTAssertFalse(p.isFinal)
        XCTAssertEqual(p.start, 0.8)
    }

    func testParseEmptyTranscriptAndNonResultsIgnored() {
        XCTAssertNil(DeepgramMeetingStream.parse(
            msg(#"{"type":"Results","is_final":true,"channel":{"alternatives":[{"transcript":"  "}]}}"#)))
        XCTAssertNil(DeepgramMeetingStream.parse(
            msg(#"{"type":"Metadata"}"#)))
        XCTAssertNil(DeepgramMeetingStream.parse(
            msg(#"{"type":"Results","is_final":true,"channel":{"alternatives":[]}}"#)))
    }

    func testParseMissingStartDefaultsZero() {
        let p = DeepgramMeetingStream.parse(
            msg(#"{"type":"Results","is_final":true,"channel":{"alternatives":[{"transcript":"hi"}]}}"#))!
        XCTAssertEqual(p.start, 0)
    }

    // MARK: Results → segment (via the map, as the recorder does)

    func testSegmentSecondsAfterPause() {
        var m = DeepgramTimeMap()
        m.anchor(sent: 0, meeting: 3)      // socket adopted 3 s in
        m.anchor(sent: 10, meeting: 18)    // pause at 13 → resume at 18
        let p = DeepgramMeetingStream.parse(
            msg(#"{"type":"Results","start":11.2,"is_final":true,"channel":{"alternatives":[{"transcript":"after pause"}]}}"#))!
        let seg = MeetingSegment(seconds: Int(m.meetingSeconds(for: p.start)),
                                 text: p.transcript)
        XCTAssertEqual(seg.seconds, 19)
        XCTAssertEqual(seg.text, "after pause")
    }

    // MARK: SonioxMeetingStream

    func testSonioxConfigRestrictsLanguageHintsAndDiarizes() {
        let cfg = SonioxMeetingStream.config(language: .automatic, diarize: true)
        XCTAssertEqual(cfg["language_hints"] as? [String], ["vi", "en"])
        XCTAssertEqual(cfg["language_hints_strict"] as? Bool, true)
        XCTAssertEqual(cfg["enable_speaker_diarization"] as? Bool, true)
        XCTAssertEqual(cfg["enable_endpoint_detection"] as? Bool, true)
        XCTAssertEqual(cfg["model"] as? String, "stt-rt-v6")
    }

    func testSonioxParseSplitsFinalsFromNonFinals() {
        let out = SonioxMeetingStream.parse(tokens: [
            ["text": "Xin", "is_final": true, "start_ms": 1200.0, "end_ms": 1400.0, "speaker": 1],
            ["text": " chào.", "is_final": true, "start_ms": 1400.0, "end_ms": 1800.0, "speaker": 1],
            ["text": " hôm", "is_final": false, "start_ms": 2000.0, "end_ms": 2200.0, "speaker": 1],
            ["text": " nay", "is_final": false, "start_ms": 2200.0, "end_ms": 2500.0, "speaker": 1],
        ])
        XCTAssertEqual(out.count, 2)
        XCTAssertEqual(out[0].transcript, "Xin chào.")
        XCTAssertTrue(out[0].isFinal)
        XCTAssertEqual(out[0].speechStart, 1.2)
        XCTAssertEqual(out[0].speechEnd, 1.8)
        XCTAssertEqual(out[0].speaker, 1)
        XCTAssertEqual(out[1].transcript, "hôm nay")
        XCTAssertFalse(out[1].isFinal)
    }

    func testSonioxEndsUtteranceOnEndToken() {
        XCTAssertTrue(SonioxMeetingStream.endsUtterance([
            ["text": "<end>", "is_final": true],
        ]))
        XCTAssertFalse(SonioxMeetingStream.endsUtterance([
            ["text": "<end>", "is_final": false],
            ["text": "hello", "is_final": true],
        ]))
        XCTAssertFalse(SonioxMeetingStream.endsUtterance([]))
    }
}

private final class SilentCloudEngine: TranscriptionEngine {
    let sent = CloudAudioMeter()
    let finalText = ""
    let unfinalText = ""
    let level: Float = 0
    let recordedSeconds: Double = 50
    var cloudAudioSeconds: Double { sent.seconds }
    private(set) var isRunning = false
    var onEvent: (@Sendable (TranscriptionEvent) -> Void)?

    func start() { isRunning = true }
    func stop() { isRunning = false }
}
