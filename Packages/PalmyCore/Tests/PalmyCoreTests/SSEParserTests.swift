import XCTest
@testable import PalmyCore

final class SSEParserTests: XCTestCase {
    func testFramesAcrossChunkBoundaries() {
        var p = SSEParser()
        // Split mid-token and mid-line; frames only emit on blank lines.
        var out: [SSEFrame] = []
        for chunk in [
            "event: del",
            "ta\ndata: {\"t",
            "\":\"Hel",
            "lo\"}\n\nevent: done\ndata: ",
            "{\"answer\":\"x\"}\n\n",
        ] {
            out += p.feed(chunk)
        }
        XCTAssertEqual(out, [
            SSEFrame(event: "delta", data: "{\"t\":\"Hello\"}"),
            SSEFrame(event: "done", data: "{\"answer\":\"x\"}"),
        ])
    }

    func testMultiLineDataAndComments() {
        var p = SSEParser()
        let frames = p.feed(": keepalive\ndata: a\ndata: b\n\nevent: e\ndata: c\n\n")
        XCTAssertEqual(frames, [
            SSEFrame(event: "message", data: "a\nb"),
            SSEFrame(event: "e", data: "c"),
        ])
    }

    func testFinishFlushesUnterminatedTail() {
        var p = SSEParser()
        XCTAssertEqual(p.feed("event: done\ndata: {\"x\":1}"), [])
        XCTAssertEqual(p.finish(), SSEFrame(event: "done", data: "{\"x\":1}"))
    }

    func testDefaultEventNameAndReset() {
        var p = SSEParser()
        let frames = p.feed("data: one\n\ndata: two\n\n")
        XCTAssertEqual(frames.map(\.event), ["message", "message"])
    }
}
