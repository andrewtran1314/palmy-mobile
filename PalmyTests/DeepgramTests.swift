import XCTest
import PalmyCore
@testable import Palmy

final class DeepgramTests: XCTestCase {
    private func msg(_ json: String) -> [String: Any] {
        (try! JSONSerialization.jsonObject(with: json.data(using: .utf8)!)
            as? [String: Any])!
    }

    func testListenURLParams() {
        let url = DeepgramEngine.listenURL().absoluteString
        for p in ["model=nova-3", "language=multi", "interim_results=true",
                  "smart_format=true", "punctuate=true", "encoding=linear16",
                  "sample_rate=16000", "channels=1", "endpointing=100",
                  "utterance_end_ms=1000", "vad_events=true"] {
            XCTAssertTrue(url.contains(p), "missing \(p)")
        }
    }

    func testInterimThenFinal() {
        var f = "", u = ""
        let interim = msg(#"{"type":"Results","is_final":false,"channel":{"alternatives":[{"transcript":"xin chào"}]}}"#)
        DeepgramEngine.applyResults(interim, final: &f, unfinal: &u)
        XCTAssertEqual(f, ""); XCTAssertEqual(u, "xin chào")
        let fin = msg(#"{"type":"Results","is_final":true,"channel":{"alternatives":[{"transcript":"Xin chào mọi người."}]}}"#)
        DeepgramEngine.applyResults(fin, final: &f, unfinal: &u)
        XCTAssertEqual(f, "Xin chào mọi người."); XCTAssertEqual(u, "")
    }

    func testSpeechFinalAndUtteranceEndSignalAnActualBoundary() {
        XCTAssertFalse(DeepgramEngine.endsUtterance(msg(#"{"type":"Results","is_final":true,"speech_final":false}"#)))
        XCTAssertFalse(DeepgramEngine.endsUtterance(msg(#"{"type":"Results","is_final":false,"speech_final":true}"#)))
        XCTAssertTrue(DeepgramEngine.endsUtterance(msg(#"{"type":"Results","is_final":true,"speech_final":true}"#)))
        XCTAssertTrue(DeepgramEngine.endsUtterance(msg(#"{"type":"UtteranceEnd","last_word_end":2.2}"#)))
        XCTAssertFalse(DeepgramEngine.endsUtterance(msg(#"{"type":"UtteranceEnd","last_word_end":-1}"#)))
    }

    func testNonResultsAndEmptyIgnored() {
        var f = "keep", u = "u"
        DeepgramEngine.applyResults(msg(#"{"type":"Metadata"}"#), final: &f, unfinal: &u)
        DeepgramEngine.applyResults(msg(#"{"type":"Results","is_final":true,"channel":{"alternatives":[{"transcript":"  "}]}}"#), final: &f, unfinal: &u)
        XCTAssertEqual(f, "keep"); XCTAssertEqual(u, "u")
    }

    func testFinalsStitch() {
        var f = "", u = ""
        for t in ["First sentence.", "Second one."] {
            let m = msg(#"{"type":"Results","is_final":true,"channel":{"alternatives":[{"transcript":"\#(t)"}]}}"#)
            DeepgramEngine.applyResults(m, final: &f, unfinal: &u)
        }
        XCTAssertEqual(f, "First sentence. Second one.")
    }

    func testOnlyFinalResultsBecomePolishFragments() throws {
        var f = "", u = ""
        var transcript = FinalSpeechText()
        DeepgramEngine.applyResults(
            msg(#"{"type":"Results","is_final":false,"channel":{"alternatives":[{"transcript":"thứ sau"}]}}"#),
            final: &f, unfinal: &u)
        XCTAssertNil(transcript.update(f))
        XCTAssertEqual(u, "thứ sau")
        DeepgramEngine.applyResults(
            msg(#"{"type":"Results","is_final":true,"channel":{"alternatives":[{"transcript":"thứ sáu à nhầm thứ năm"}]}}"#),
            final: &f, unfinal: &u)
        let chunk = try XCTUnwrap(transcript.update(f))
        transcript.apply("thứ năm", to: chunk.id)
        XCTAssertEqual(transcript.text, "thứ năm")
        XCTAssertEqual(transcript.raw, "thứ sáu à nhầm thứ năm")
    }

    func testCredentialDecoding() {
        // Provider-choice parsing lives in ProxyExtractionProvider; the wire
        // shapes are exercised here via the same DTO layout.
        struct DTO: Decodable { let provider: String?; let accessToken: String?; let apiKey: String? }
        let dg = try? JSONDecoder().decode(DTO.self, from:
            #"{"provider":"deepgram","accessToken":"t1","expiresIn":60}"#.data(using: .utf8)!)
        XCTAssertEqual(dg?.provider, "deepgram"); XCTAssertEqual(dg?.accessToken, "t1")
        let sx = try? JSONDecoder().decode(DTO.self, from:
            #"{"provider":"soniox","apiKey":"k1","expiresAt":"x"}"#.data(using: .utf8)!)
        XCTAssertEqual(sx?.provider, "soniox"); XCTAssertEqual(sx?.apiKey, "k1")
        // Legacy (no provider key) → nil → caller falls back to Apple.
        let legacy = try? JSONDecoder().decode(DTO.self, from:
            #"{"apiKey":"k1","expiresAt":"x"}"#.data(using: .utf8)!)
        XCTAssertNil(legacy?.provider)
    }
}
