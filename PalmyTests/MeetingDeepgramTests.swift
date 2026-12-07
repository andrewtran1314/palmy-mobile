import XCTest
import PalmyCore
@testable import Palmy

final class MeetingDeepgramTests: XCTestCase {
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
}
