import Foundation
import Observation
import GRDB
import UIKit
import PDFKit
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

    /// Keys the app writes for its own bookkeeping — never rendered as rows.
    static let internalKeys: Set<String> = ["durationSeconds", "originalText"]

    /// Rows shown in the card — the amount and vendor already appear in the header.
    var displayRows: [(field: ExtractedField, needsCheck: Bool)] {
        fieldRows.filter {
            $0.field.key != "amount" && $0.field.key != "vendor"
                && !Self.internalKeys.contains($0.field.key)
        }
    }

    /// Body text inside the card for notes, and for typed/dictated items that
    /// produced no extracted money or date fields. The AI-tidied summary wins
    /// over the raw transcript.
    var bodyText: String? {
        let isNote = item.kind == .note ||
            ((item.source == .voice || item.source == .text) && !hasMoneyOrDateFields)
        guard isNote else { return nil }
        let text = item.summary.isEmpty ? item.rawText : item.summary
        return text.isEmpty ? nil : text
    }

    private var hasMoneyOrDateFields: Bool {
        fields.contains { $0.key == "amount" || Self.dateKeys.contains($0.key) }
    }

    /// Voice takes store their length as a `durationSeconds` field — "0:18".
    var voiceDuration: String? {
        guard item.source == .voice,
              let raw = fields.value("durationSeconds")?.value,
              let seconds = Int(raw) else { return nil }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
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

    var hasDueDate: Bool { fields.contains { $0.key == "dueDate" } }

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

    /// Image page attachments, ordered for the strip/viewer.
    var pageAttachments: [Attachment] {
        attachments.filter { $0.mime.hasPrefix("image/") }
            .sorted { $0.pageIndex < $1.pageIndex }
    }

    /// Original PDF kept by ingestPDF (one per item).
    var pdfAttachment: Attachment? {
        attachments.first { $0.mime == "application/pdf" }
    }

    /// Absolute file URL for an attachment, with filesDir fallback for stale
    /// absolute paths (containers move on reinstall/restore).
    func resolvedURL(_ a: Attachment) -> URL? {
        let stored = URL(fileURLWithPath: a.localPath)
        if FileManager.default.fileExists(atPath: stored.path) { return stored }
        guard let filesDir else { return nil }
        let nested = filesDir.appendingPathComponent(a.itemId.uuidString)
            .appendingPathComponent(stored.lastPathComponent)
        if FileManager.default.fileExists(atPath: nested.path) { return nested }
        let flat = filesDir.appendingPathComponent(stored.lastPathComponent)
        return FileManager.default.fileExists(atPath: flat.path) ? flat : nil
    }

    /// Downscaled preview, generated once and cached on disk; the path is
    /// persisted on the attachment row (`thumbnailPath`).
    func thumbnail(for a: Attachment) -> UIImage? {
        if let p = a.thumbnailPath, let img = UIImage(contentsOfFile: p) { return img }
        guard let url = resolvedURL(a) else { return nil }
        let thumbURL = url.deletingLastPathComponent()
            .appendingPathComponent("\(a.id.uuidString)-thumb.jpg")
        if let img = UIImage(contentsOfFile: thumbURL.path) {
            persistThumbnailPath(a, thumbURL)
            return img
        }
        guard let img = Self.makeThumbnail(attachment: a, url: url),
              let data = img.jpegData(compressionQuality: 0.85) else { return nil }
        try? data.write(to: thumbURL)
        persistThumbnailPath(a, thumbURL)
        return img
    }

    private func persistThumbnailPath(_ a: Attachment, _ url: URL) {
        guard a.thumbnailPath != url.path else { return }
        var copy = a
        copy.thumbnailPath = url.path
        copy.updatedAt = now()
        try? db.queue.write { d in try copy.update(d) }
    }

    static func makeThumbnail(attachment: Attachment, url: URL) -> UIImage? {
        if attachment.mime == "application/pdf" {
            guard let page = PDFDocument(url: url)?.page(at: 0) else { return nil }
            return page.thumbnail(of: CGSize(width: 168, height: 220), for: .mediaBox)
        }
        guard let img = UIImage(contentsOfFile: url.path) else { return nil }
        let maxDim: CGFloat = 220
        let scale = min(1, maxDim / max(img.size.width, img.size.height))
        guard scale < 1 else { return img }
        let size = CGSize(width: img.size.width * scale, height: img.size.height * scale)
        return UIGraphicsImageRenderer(size: size).image { _ in
            img.draw(in: CGRect(origin: .zero, size: size))
        }
    }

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

    /// "Remind me": schedule the suggested reminder, move the scheduled one,
    /// or create a fresh user reminder linked to this item.
    func setReminder(fireAt: Date, timeZone: TimeZone = .current) async throws {
        if suggestedReminder != nil {
            try await confirmSuggestedReminder(fireAt: fireAt)
            return
        }
        if var r = scheduledReminder {
            r.fireAt = fireAt
            r.updatedAt = now()
            try await db.queue.write { d in try r.update(d) }
            return
        }
        let r = Reminder(id: UUID(), createdAt: now(), updatedAt: now(), deletedAt: nil,
                         deviceId: item.deviceId, itemId: item.id, title: item.title,
                         anchorFieldKey: nil, offsetSeconds: nil, fireAt: fireAt,
                         timeZoneId: timeZone.identifier, origin: .user,
                         state: .scheduled, notificationId: nil)
        try await db.queue.write { d in try r.insert(d) }
    }

    func removeReminder() async throws {
        guard var r = scheduledReminder ?? suggestedReminder else { return }
        r.deletedAt = now()
        r.updatedAt = now()
        try await db.queue.write { d in try r.update(d) }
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
