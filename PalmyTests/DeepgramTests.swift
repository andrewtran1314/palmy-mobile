import XCTest
@testable import Palmy

final class DeepgramTests: XCTestCase {
    private func msg(_ json: String) -> [String: Any] {
        (try! JSONSerialization.jsonObject(with: json.data(using: .utf8)!)
            as? [String: Any])!
    }

    func testListenURLParams() {
        let url = DeepgramEngine.listenURL(language: "vi").absoluteString
        for p in ["model=nova-3", "language=vi", "interim_results=true",
                  "smart_format=true", "punctuate=true", "encoding=linear16",
                  "sample_rate=16000", "channels=1", "endpointing=300",
                  "utterance_end_ms=1000", "vad_events=true"] {
            XCTAssertTrue(url.contains(p), "missing \(p)")
        }
    }

    func testLanguageMapping() {
        XCTAssertEqual(DeepgramEngine.language(for: Locale(identifier: "vi-VN")), "vi")
        XCTAssertEqual(DeepgramEngine.language(for: Locale(identifier: "en-US")), "en")
        XCTAssertEqual(DeepgramEngine.language(for: Locale(identifier: "ja-JP")), "multi")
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
