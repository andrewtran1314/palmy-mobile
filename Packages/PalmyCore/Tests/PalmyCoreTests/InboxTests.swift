import XCTest
@testable import PalmyCore

final class InboxTests: XCTestCase {
    private func makeInbox() -> Inbox {
        Inbox(dir: FileManager.default.temporaryDirectory
            .appendingPathComponent("inbox-\(UUID().uuidString)"))
    }

    func testDropTextAppearsInPending() throws {
        let inbox = makeInbox()
        defer { inbox.clear() }
        let payload = try inbox.drop(text: "hello")
        XCTAssertEqual(payload.kind, .text)
        let pending = inbox.pending()
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending.first?.text, "hello")
    }

    func testDropImageWritesFileAndDataRoundTrips() throws {
        let inbox = makeInbox()
        defer { inbox.clear() }
        let bytes = Data([0x89, 0x50, 0x4E, 0x47])
        let payload = try inbox.drop(data: bytes, mime: "image/png")
        XCTAssertEqual(payload.kind, .image)
        XCTAssertEqual(inbox.data(for: payload), bytes)
        XCTAssertEqual(inbox.pending().count, 1)
    }

    func testRemoveConsumesPayloadAndClearsFiles() throws {
        let inbox = makeInbox()
        defer { inbox.clear() }
        let payload = try inbox.drop(data: Data([1, 2, 3]), mime: "application/pdf")
        XCTAssertEqual(payload.kind, .pdf)
        inbox.remove(payload)
        XCTAssertTrue(inbox.pending().isEmpty)
        XCTAssertNil(inbox.data(for: payload))
    }
}
