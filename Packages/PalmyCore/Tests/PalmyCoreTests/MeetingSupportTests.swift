import XCTest
@testable import PalmyCore

final class MeetingSupportTests: XCTestCase {

    func testTranscriptStampsAndRender() {
        let segs = [MeetingSegment(seconds: 0, text: "Hello everyone"),
                    MeetingSegment(seconds: 65, text: "Budget next"),
                    MeetingSegment(seconds: 3725, text: "Wrap up")]
        XCTAssertEqual(MeetingTranscript.stamp(65), "[1:05]")
        XCTAssertEqual(MeetingTranscript.stamp(3725), "[62:05]")
        XCTAssertEqual(MeetingTranscript.render(segs),
            "[0:00] Hello everyone\n[1:05] Budget next\n[62:05] Wrap up")
    }

    func testAutoStopAfterSilence() {
        let now = Date()
        let old = now.addingTimeInterval(-16 * 60)
        XCTAssertTrue(MeetingAutoStop.shouldStop(
            now: now, lastTextChangeAt: old, silenceLimit: 15 * 60,
            elapsed: 100, maxLength: 7200))
        XCTAssertFalse(MeetingAutoStop.shouldStop(
            now: now, lastTextChangeAt: now.addingTimeInterval(-60),
            silenceLimit: 15 * 60, elapsed: 100, maxLength: 7200))
    }

    func testAutoStopAtMaxLength() {
        let now = Date()
        XCTAssertTrue(MeetingAutoStop.shouldStop(
            now: now, lastTextChangeAt: now, silenceLimit: 15 * 60,
            elapsed: 7200, maxLength: 7200))
    }

    private func field(_ key: String, _ value: String) -> ExtractedField {
        ExtractedField(id: UUID(), createdAt: Date(), updatedAt: Date(),
                       deletedAt: nil, deviceId: "d", itemId: UUID(),
                       key: key, value: value, valueType: .text,
                       confidence: 1, origin: .ai)
    }

    func testMeetingNotesParsesFields() {
        let json = #"{"title":"Send deck","owner":"Mai","dueDate":"2026-12-08"}"#
        let notes = MeetingNotes(fields: [
            field("keyPoint", "Q1 budget approved"),
            field("keyPoint", "Hiring freeze"),
            field("decision", "Ship v1 in January"),
            field("actionItem", json),
        ])
        XCTAssertEqual(notes.keyPoints, ["Q1 budget approved", "Hiring freeze"])
        XCTAssertEqual(notes.decisions, ["Ship v1 in January"])
        XCTAssertEqual(notes.actionItems.count, 1)
        XCTAssertEqual(notes.actionItems[0].owner, "Mai")
        XCTAssertEqual(notes.actionItems[0].dueDate, "2026-12-08")
        XCTAssertFalse(notes.isEmpty)
    }

    func testActionItemReminderScheduling() {
        let itemId = UUID()
        let a = MeetingActionItem(title: "Send deck", owner: "Mai",
                                  dueDate: "2099-12-08")
        let r = a.reminder(itemId: itemId, deviceId: "d", now: Date(),
                           timeZoneId: "Asia/Ho_Chi_Minh", hour: 9)
        XCTAssertEqual(r.title, "Send deck")
        XCTAssertEqual(r.itemId, itemId)
        XCTAssertEqual(r.state, .scheduled)
        XCTAssertNotNil(r.fireAt)
        let comps = Calendar.current.dateComponents(
            in: TimeZone(identifier: "Asia/Ho_Chi_Minh")!, from: r.fireAt!)
        XCTAssertEqual(comps.hour, 9)
        XCTAssertEqual(comps.day, 8)
    }

    func testActionItemWithoutDateStaysSuggested() {
        let a = MeetingActionItem(title: "Think about pricing")
        let r = a.reminder(itemId: UUID(), deviceId: "d", now: Date(),
                           timeZoneId: "UTC")
        XCTAssertEqual(r.state, .suggested)
        XCTAssertNil(r.fireAt)
    }
}
