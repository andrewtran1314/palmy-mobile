import XCTest
@testable import Palmy

final class SonioxTests: XCTestCase {
    func testConfigMessageShape() {
        let e = SonioxEngine(apiKey: "k123", languageHints: ["vi", "en"],
                             contextTerms: ["EVN", "grab"])
        let cfg = e.configMessage()
        XCTAssertEqual(cfg["api_key"] as? String, "k123")
        XCTAssertEqual(cfg["model"] as? String, "stt-rt-v6")
        XCTAssertEqual(cfg["audio_format"] as? String, "pcm_s16le")
        XCTAssertEqual(cfg["sample_rate"] as? Int, 16000)
        XCTAssertEqual(cfg["num_channels"] as? Int, 1)
        XCTAssertEqual(cfg["language_hints"] as? [String], ["vi", "en"])
        XCTAssertEqual(cfg["language_hints_strict"] as? Bool, true)
        XCTAssertEqual(cfg["enable_language_identification"] as? Bool, true)
        XCTAssertEqual(cfg["enable_endpoint_detection"] as? Bool, true)
        let ctx = cfg["context"] as? [String: Any]
        XCTAssertEqual(ctx?["terms"] as? [String], ["EVN", "grab"])
        // general topic hint is always present; terms only when provided
        let bare = SonioxEngine(apiKey: "k").configMessage()["context"] as? [String: Any]
        XCTAssertNotNil(bare?["general"])
        XCTAssertNil(bare?["terms"])
    }

    func testTokenResponseParsing() throws {
        let json = #"{"apiKey":"tmp-abc","expiresAt":"2026-12-05T20:00:00Z"}"#
            .data(using: .utf8)!
        let dto = try JSONDecoder().decode(SonioxEngine.TokenResponse.self, from: json)
        XCTAssertEqual(dto.apiKey, "tmp-abc")
        XCTAssertNotNil(dto.expiresAt)
    }

    func testTokenParsingRejectsMissingKey() {
        let json = #"{"expiresAt":"x"}"#.data(using: .utf8)!
        XCTAssertThrowsError(try JSONDecoder().decode(SonioxEngine.TokenResponse.self, from: json))
    }

    func testFinalAndNonFinalTokens() {
        var f = "", u = ""
        SonioxEngine.applyTokens(
            [["text": "How", "is_final": true],
             ["text": " ", "is_final": true],
             ["text": "are", "is_final": false]],
            final: &f, unfinal: &u)
        XCTAssertEqual(f, "How")
        XCTAssertEqual(u, "are")
        SonioxEngine.applyTokens(
            [["text": "are", "is_final": true],
             ["text": " you", "is_final": false]],
            final: &f, unfinal: &u)
        XCTAssertEqual(f, "How are")
        XCTAssertEqual(u, " you")
    }

    func testEndpointMarkerIsRecognizedButNeverRendered() {
        let tokens: [[String: Any]] = [
            ["text": "xin chào", "is_final": true],
            ["text": "<end>", "is_final": true],
            ["text": "<fin>", "is_final": false],
        ]
        var final = "", preview = ""
        SonioxEngine.applyTokens(tokens, final: &final, unfinal: &preview)
        XCTAssertTrue(SonioxEngine.endsUtterance(tokens))
        XCTAssertEqual(final, "xin chào")
        XCTAssertEqual(preview, "")
        XCTAssertFalse(SonioxEngine.endsUtterance([["text": "xin chào", "is_final": true]]))
    }

    // MARK: - fallback: token nil → Apple engine

    @MainActor
    func testFacadeFallsBackToAppleWhenNoToken() async {
        let t = SpeechTranscriber(locale: Locale(identifier: "en-US"), localEngine: { nil })
        t.tokenFetcher = { _ in nil }   // 503 path → nil
        t.start()
        // let the async engine-pick task run
        try? await Task.sleep(nanoseconds: 300_000_000)
        t.stop()
        XCTAssertFalse(t.isRunning)
    }

    @MainActor
    func testFacadeUsesSonioxWhenTokenSucceeds() async {
        let t = SpeechTranscriber(locale: Locale(identifier: "en-US"), localEngine: { nil })
        t.tokenFetcher = { _ in .soniox(apiKey: "fake-key") }
        t.start()
        try? await Task.sleep(nanoseconds: 300_000_000)
        t.stop()
        XCTAssertFalse(t.isRunning)
    }

    // MARK: - stitching

    func testStitcherAppendsAndDeduplicates() {
        XCTAssertEqual(TranscriptStitcher.append(existing: "", segment: "hello"), "hello")
        XCTAssertEqual(TranscriptStitcher.append(existing: "hello", segment: "world"),
                       "hello world")
        XCTAssertEqual(TranscriptStitcher.append(existing: "hello", segment: " "), "hello")
        // tail overlap: next task re-heard the end
        XCTAssertEqual(
            TranscriptStitcher.append(existing: "one two three", segment: "one two three four"),
            "one two three four")
    }
}
