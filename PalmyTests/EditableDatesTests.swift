import XCTest
import Foundation
import GRDB
import PalmyCore
@testable import Palmy

private struct DraftProvider: ExtractionProvider {
    let draft: ReminderDraft
    func extract(text: String, locale: Locale, source: ItemSource?) async throws -> ExtractionResult {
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
        vm.editableDate = picked
        XCTAssertEqual(vm.editableDate, picked)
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
