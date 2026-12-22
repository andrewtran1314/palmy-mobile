import XCTest
import Foundation
import GRDB
import PalmyCore
@testable import Palmy

private struct DraftProvider: ExtractionProvider {
    let draft: ReminderDraft
    func extract(text: String, locale: Locale, source: ItemSource?, knownTags: [String] = [], purpose: String? = nil, meetingDate: Date? = nil) async throws -> ExtractionResult {
        throw ProviderError.offline
    }
    func parseQuery(_ text: String, now: Date, timeZone: TimeZone) async throws -> SearchQuery {
        SearchQuery(keywords: text)
    }
    func parseReminder(_ text: String, now: Date, timeZone: TimeZone) async throws -> ReminderDraft {
        draft
    }
}

final class EditableDatesTests: XCTestCase {
    private let fixedNow = ISO8601DateFormatter().date(from: "2026-12-03T08:40:00+07:00")!

    /// The composer's date row is always bound to `editableDate`: it exists
    /// before parsing and is pre-filled by the parsed fireAt after.
    @MainActor
    func testComposerDateRowAlwaysEditable() async throws {
        let fire = fixedNow.addingTimeInterval(3 * 86400)
        let vm = ReminderComposerViewModel(
            provider: DraftProvider(draft: ReminderDraft(
                title: "Pay internet", anchorFieldKey: nil,
                offsetSeconds: nil, fireAt: fire)),
            now: { [fixedNow] in fixedNow })

        // Editable before any parse (defaults to ~1h out).
        XCTAssertGreaterThan(vm.editableDate, fixedNow)

        await vm.parse("remind me to pay internet")
        XCTAssertEqual(vm.editableDate, fire,
                       "online parse pre-fills the editable date row")

        // The user edits it — it stays editable and is what save() resolves.
        let picked = fixedNow.addingTimeInterval(5 * 86400)
        vm.setDate(picked)
        await vm.parse("Pay internet next Friday")
        XCTAssertEqual(vm.editableDate, picked)
    }

    @MainActor
    func testPastParsedTimeDoesNotReplaceFutureDefault() async {
        let vm = ReminderComposerViewModel(provider: DraftProvider(draft: .init(
            title: "Pay internet", anchorFieldKey: nil, offsetSeconds: nil, fireAt: fixedNow.addingTimeInterval(-10))),
            now: { [fixedNow] in fixedNow })
        let fallback = vm.editableDate
        await vm.parse("Pay internet yesterday")
        XCTAssertEqual(vm.editableDate, fallback)
    }

    /// "Add date" → Due date writes a user field and plants the suggested
    /// reminder anchored to it.
    @MainActor
    func testAddDueDateCreatesSuggestedReminder() async throws {
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        let item = Item(id: UUID(), createdAt: fixedNow, updatedAt: fixedNow,
                        deletedAt: nil, deviceId: "dev", source: .text, kind: .bill,
                        title: "Water bill", summary: "", rawText: "", language: nil,
                        status: .ready, contentHash: nil, duplicateOf: nil)
        try repo.insert(item, attachments: [])
        let vm = ItemDetailViewModel(item: item, db: db, repo: repo,
                                   now: { [fixedNow] in fixedNow })

        XCTAssertFalse(vm.hasDateField)
        let due = Calendar.current.date(byAdding: .day, value: 10, to: fixedNow)!
        try await vm.addDateField(key: "dueDate", date: due)

        let fields = try await db.queue.read { d in
            try ExtractedField.filter(Column("itemId") == item.id).fetchAll(d)
        }
        let dueField = try XCTUnwrap(fields.first { $0.key == "dueDate" })
        XCTAssertEqual(dueField.origin, .user)
        XCTAssertEqual(dueField.confidence, 1)

        let reminders = try await db.queue.read { d in
            try Reminder.filter(Column("itemId") == item.id).fetchAll(d)
        }
        let suggested = try XCTUnwrap(reminders.first { $0.state == .suggested })
        XCTAssertEqual(suggested.anchorFieldKey, "dueDate")
    }

    /// Bookkeeping fields (durationSeconds, originalText) never render as
    /// card rows; a voice note surfaces its body text instead.
    func testDisplayRowsHidesInternalKeys() async throws {
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        let item = Item(id: UUID(), createdAt: fixedNow, updatedAt: fixedNow,
                        deletedAt: nil, deviceId: "dev", source: .voice, kind: .note,
                        title: "Voice note", summary: "",
                        rawText: "Ideas for the weekend market list",
                        language: nil, status: .ready, contentHash: nil, duplicateOf: nil)
        try repo.insert(item, attachments: [])
        func mkField(_ key: String, _ value: String) -> ExtractedField {
            ExtractedField(id: UUID(), createdAt: fixedNow, updatedAt: fixedNow,
                           deletedAt: nil, deviceId: "dev", itemId: item.id,
                           key: key, value: value, valueType: .text,
                           confidence: 1, origin: .user)
        }
        try repo.setFields(itemId: item.id, [
            mkField("durationSeconds", "18"),
            mkField("originalText", "raw transcript"),
            mkField("city", "Dalat"),
        ])
        let vm = ItemDetailViewModel(item: item, db: db, repo: repo,
                                   now: { [fixedNow] in fixedNow })
        vm.start()
        let deadline = Date().addingTimeInterval(5)
        while vm.fieldRows.isEmpty && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertEqual(vm.displayRows.map(\.field.key), ["city"])
        XCTAssertEqual(vm.bodyText, "Ideas for the weekend market list")
        XCTAssertEqual(vm.voiceDuration, "0:18")
    }

    /// Meeting items carry generated summary blobs (summary.default,
    /// summary.email, …), meeting/actionItem/decision fields and other
    /// bookkeeping — none may leak into the Details card.
    func testMeetingItemDisplayRowsHideInternalKeys() async throws {
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        let item = Item(id: UUID(), createdAt: fixedNow, updatedAt: fixedNow,
                        deletedAt: nil, deviceId: "dev", source: .meeting, kind: .meeting,
                        title: "Standup", summary: "Quick sync",
                        rawText: "[0:00] Hello",
                        language: "en", status: .ready, contentHash: nil, duplicateOf: nil)
        try repo.insert(item, attachments: [])
        func mkField(_ key: String, _ value: String) -> ExtractedField {
            ExtractedField(id: UUID(), createdAt: fixedNow, updatedAt: fixedNow,
                           deletedAt: nil, deviceId: "dev", itemId: item.id,
                           key: key, value: value, valueType: .text,
                           confidence: 1, origin: .user)
        }
        try repo.setFields(itemId: item.id, [
            mkField("summary.default", "{\"sections\":[]}"),
            mkField("summary.email", "{\"sections\":[]}"),
            mkField("summary.todo", "{\"actionItems\":[]}"),
            mkField("summary.style", "default"),
            mkField("actionItem", "{\"title\":\"Send deck\"}"),
            mkField("decision", "Ship in January"),
            mkField("meeting", "1"),
            mkField("durationSeconds", "12"),
            mkField("originalText", "[0:00] Hello"),
            mkField("vendor", "Acme"),
        ])
        let vm = ItemDetailViewModel(item: item, db: db, repo: repo,
                                   now: { [fixedNow] in fixedNow })
        vm.start()
        let deadline = Date().addingTimeInterval(5)
        while vm.fieldRows.isEmpty && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertTrue(vm.displayRows.isEmpty)
    }

    /// Editing a reminder's date writes the new fireAt and keeps it scheduled,
    /// so the next reschedule picks it up.
    @MainActor
    func testEditingReminderDateReschedules() async throws {
        let db = try PalmyDatabase(path: nil)
        let vm = RemindersViewModel(db: db, now: { [fixedNow] in fixedNow })

        let first = fixedNow.addingTimeInterval(86400)
        try await vm.addReminder(title: "Pay water", fireAt: first)
        var stored = try await db.queue.read { d in try Reminder.fetchAll(d) }
        let reminder = try XCTUnwrap(stored.first)

        let moved = fixedNow.addingTimeInterval(3 * 86400)
        try await vm.updateReminder(reminder, title: "Pay water bill", fireAt: moved)

        stored = try await db.queue.read { d in try Reminder.fetchAll(d) }
        let updated = try XCTUnwrap(stored.first)
        XCTAssertEqual(updated.title, "Pay water bill")
        XCTAssertEqual(updated.fireAt, moved)
        XCTAssertEqual(updated.state, .scheduled,
                       "edited reminders stay scheduled → next reschedule notifies at the new time")
    }
}
