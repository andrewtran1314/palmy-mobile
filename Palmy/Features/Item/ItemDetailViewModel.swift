import Foundation
import Observation
import GRDB
import PalmyCore

@Observable
final class ItemDetailViewModel {
    private(set) var item: Item
    private(set) var fields: [ExtractedField] = []
    private(set) var attachments: [Attachment] = []
    private(set) var reminders: [Reminder] = []

    private let db: PalmyDatabase
    private let repo: ItemRepository
    private let filesDir: URL?
    private let now: () -> Date
    private var cancellable: DatabaseCancellable?

    static let reviewThreshold = ExtractionValidator().reviewThreshold

    init(item: Item, db: PalmyDatabase, repo: ItemRepository, filesDir: URL? = nil,
         now: @escaping () -> Date = Date.init) {
        self.item = item
        self.db = db
        self.repo = repo
        self.filesDir = filesDir
        self.now = now
    }

    func start() {
        let itemId = item.id
        let observation = ValueObservation.tracking { d -> (Item?, [ExtractedField], [Attachment], [Reminder]) in
            let item = try Item.fetchOne(d, key: itemId)
            let fields = try ExtractedField.filter(Column("itemId") == itemId && Column("deletedAt") == nil)
                .order(Column("createdAt")).fetchAll(d)
            let attachments = try Attachment.filter(Column("itemId") == itemId && Column("deletedAt") == nil).fetchAll(d)
            let reminders = try Reminder.filter(Column("itemId") == itemId && Column("deletedAt") == nil).fetchAll(d)
            return (item, fields, attachments, reminders)
        }
        cancellable = observation.start(in: db.queue, scheduling: .async(onQueue: .main),
                                        onError: { NSLog("ItemDetailViewModel observation error: \($0)") },
                                        onChange: { [weak self] snapshot in
            guard let self else { return }
            let (item, fields, attachments, reminders) = snapshot
            if let item { self.item = item }
            self.fields = fields
            self.attachments = attachments
            self.reminders = reminders
        })
    }

    var fieldRows: [(field: ExtractedField, needsCheck: Bool)] {
        fields.map { ($0, $0.confidence < Self.reviewThreshold) }
    }

    /// Rows shown in the card — the amount and vendor already appear in the header.
    var displayRows: [(field: ExtractedField, needsCheck: Bool)] {
        fieldRows.filter { $0.field.key != "amount" && $0.field.key != "vendor" }
    }

    func displayValue(for f: ExtractedField) -> String {
        var v = f.displayValue
        if f.key == "flightAt", let from = fields.value("from")?.value {
            v += " (\(from))"
        }
        return v
    }

    var amount: String? { fields.value("amount")?.value }

    /// Keys that carry the item's effective date.
    static let dateKeys = ["dueDate", "issuedAt", "flightAt"]

    var hasDateField: Bool { fields.contains { Self.dateKeys.contains($0.key) } }

    /// User-added date field; for dueDate also plants the suggested reminder.
    func addDateField(key: String, date: Date, calendar: Calendar = .current) async throws {
        let iso = DateFormatter()
        iso.locale = Locale(identifier: "en_US_POSIX")
        iso.dateFormat = "yyyy-MM-dd"
        var f = fields
        f.append(ExtractedField(id: UUID(), createdAt: now(), updatedAt: now(), deletedAt: nil,
                                deviceId: item.deviceId, itemId: item.id, key: key,
                                value: iso.string(from: date), valueType: .date,
                                confidence: 1, origin: .user))
        try repo.setFields(itemId: item.id, f)
        if key == "dueDate" {
            let newSuggestions = ReminderPlanner.suggestions(
                item: item, fields: f, now: now(), timeZone: calendar.timeZone)
            try await db.queue.write { d in
                for var s in newSuggestions where s.anchorFieldKey == "dueDate" {
                    try s.insert(d)
                }
            }
        }
    }

    var suggestedReminder: Reminder? { reminders.first { $0.state == .suggested } }
    var scheduledReminder: Reminder? { reminders.first { $0.state == .scheduled } }

    var firstImageData: Data? {
        guard let path = self.attachments.first?.localPath else { return nil }
        let stored = URL(fileURLWithPath: path)
        if let data = try? Data(contentsOf: stored) { return data }
        // Paths are absolute; containers move on reinstall/restore — retry by
        // file name under the current filesDir.
        guard let filesDir else { return nil }
        return try? Data(contentsOf: filesDir.appendingPathComponent(stored.lastPathComponent))
    }

    func saveField(_ field: ExtractedField, newValue: String) async throws {
        var updated = fields.map { f -> ExtractedField in
            guard f.id == field.id else { return f }
            var copy = f
            copy.value = newValue
            copy.origin = .user
            copy.confidence = 1
            copy.updatedAt = now()
            return copy
        }
        // Item leaves review once nothing is below threshold.
        let stillLow = updated.contains { $0.confidence < Self.reviewThreshold }
        try repo.setFields(itemId: item.id, updated)
        var patched = item
        patched.status = stillLow ? .needsReview : .ready
        try repo.update(patched)
        item = patched
    }

    func markPaid() async throws {
        let iso = DateFormatter()
        iso.locale = Locale(identifier: "en_US_POSIX")
        iso.dateFormat = "yyyy-MM-dd"
        var f = fields
        f.append(ExtractedField(id: UUID(), createdAt: now(), updatedAt: now(), deletedAt: nil,
                                deviceId: item.deviceId, itemId: item.id, key: "paidAt",
                                value: iso.string(from: now()), valueType: .date,
                                confidence: 1, origin: .user))
        try repo.setFields(itemId: item.id, f)
    }

    func confirmSuggestedReminder(fireAt: Date) async throws {
        guard var r = suggestedReminder else { return }
        try await db.queue.write { d in
            r.state = .scheduled
            r.fireAt = fireAt
            r.updatedAt = now()
            try r.update(d)
        }
    }

    /// Scheduled notification identifiers to cancel when the item is deleted.
    var scheduledNotificationIds: [String] {
        reminders.filter { $0.state == .scheduled }.map { $0.id.uuidString }
    }

    func delete() async throws {
        try repo.softDelete(id: item.id)
    }

    func retry() async throws { /* wired by caller to AIJobQueue */ }
}
