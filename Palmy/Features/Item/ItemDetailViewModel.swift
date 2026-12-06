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
    /// Live tag links with their tag — AI-origin ones render as suggestions.
    private(set) var tagLinks: [(link: ItemTag, tag: Tag)] = []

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
        let observation = ValueObservation.tracking { d -> (Item?, [ExtractedField], [Attachment], [Reminder], [(ItemTag, Tag)]) in
            let item = try Item.fetchOne(d, key: itemId)
            let fields = try ExtractedField.filter(Column("itemId") == itemId && Column("deletedAt") == nil)
                .order(Column("createdAt")).fetchAll(d)
            let attachments = try Attachment.filter(Column("itemId") == itemId && Column("deletedAt") == nil).fetchAll(d)
            let reminders = try Reminder.filter(Column("itemId") == itemId && Column("deletedAt") == nil).fetchAll(d)
            let links = try ItemTag
                .filter(Column("itemId") == itemId && Column("deletedAt") == nil)
                .fetchAll(d)
            var tagLinks: [(ItemTag, Tag)] = []
            for link in links {
                if let tag = try Tag.fetchOne(d, key: link.tagId), tag.deletedAt == nil {
                    tagLinks.append((link, tag))
                }
            }
            return (item, fields, attachments, reminders,
                    tagLinks.sorted { $0.1.name < $1.1.name })
        }
        cancellable = observation.start(in: db.queue, scheduling: .async(onQueue: .main),
                                        onError: { NSLog("ItemDetailViewModel observation error: \($0)") },
                                        onChange: { [weak self] snapshot in
            guard let self else { return }
            let (item, fields, attachments, reminders, tagLinks) = snapshot
            if let item { self.item = item }
            self.fields = fields
            self.attachments = attachments
            self.reminders = reminders
            self.tagLinks = tagLinks
        })
    }

    var fieldRows: [(field: ExtractedField, needsCheck: Bool)] {
        fields.map { ($0, $0.confidence < Self.reviewThreshold) }
    }

    /// Keys the app writes for its own bookkeeping — never rendered as rows.
    static let internalKeys: Set<String> = ["durationSeconds", "originalText",
                                           "userEdited", "dismissedTags", "recurring",
                                           "actionItem", "decision", "meeting"]

    /// Prefix-based rule: generated blobs ("summary.default", "summary.todo"…)
    /// are data caches, not display fields.
    static func isInternalKey(_ key: String) -> Bool {
        key.hasPrefix("summary.") || internalKeys.contains(key)
    }

    /// Rows shown in the card — the amount and vendor already appear in the header.
    var displayRows: [(field: ExtractedField, needsCheck: Bool)] {
        fieldRows.filter {
            $0.field.key != "amount" && $0.field.key != "vendor"
                && !Self.isInternalKey($0.field.key)
        }
    }

    /// Body inside the Content card: the AI summary (overview + bullets) for
    /// scanned/file/long items, the cleaned text for short notes. Falls back
    /// to rawText before extraction has run. userEdited items carry their own
    /// body in summary, so they show the user's text unchanged.
    var bodyText: String? {
        let text = item.summary.isEmpty ? item.rawText : item.summary
        return text.isEmpty ? nil : text
    }

    /// The original OCR/PDF/transcript text behind "Full text" — only when it
    /// differs meaningfully from what's shown. Tidied notes already expose
    /// their draft through the "Show original" field.
    var fullText: String? {
        let raw = item.rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = (bodyText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, raw != shown else { return nil }
        if fields.value("originalText")?.value == raw { return nil }
        // Short near-identical text isn't worth a section.
        guard raw.count > 280 || raw.count > shown.count + 120
              || item.source == .camera || item.source == .photo
              || item.source == .share || item.source == .email else { return nil }
        return raw
    }

    private var hasMoneyOrDateFields: Bool {
        fields.contains { $0.key == "amount" || Self.dateKeys.contains($0.key) }
    }

    /// Voice takes store their length as a `durationSeconds` field — "0:18".
    var voiceDuration: String? {
        guard item.source == .voice || item.source == .meeting,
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

    /// The extractor's recurring-charge hint, stored as "cycle|vendor|amount|cur".
    var recurringHint: RecurringInfo? {
        guard let raw = fields.value("recurring")?.value else { return nil }
        let p = raw.split(separator: "|").map(String.init)
        guard p.count == 4 else { return nil }
        return RecurringInfo(cycle: p[0], vendor: p[1], amount: p[2], currency: p[3])
    }

    /// "Track as renewal" — prefilled from vendor/amount fields or the
    /// recurring hint; links the item.
    func makeSubscription() -> Subscription {
        let hint = recurringHint
        let cycle: SubscriptionCycle =
            hint?.cycle == "week" ? .week : hint?.cycle == "year" ? .year : .month
        let amount = hint?.amount ?? fields.value("amount")?.value ?? ""
        let currency = hint?.currency ?? fields.value("currency")?.value
            ?? (Locale.current.currency?.identifier ?? "USD")
        let name = hint?.vendor ?? fields.value("vendor")?.value ?? item.title
        return Subscription(id: UUID(), createdAt: now(), updatedAt: now(),
                            deletedAt: nil, deviceId: item.deviceId, name: name,
                            amount: amount, currency: currency, cycle: cycle,
                            intervalCount: 1,
                            anchorDay: Calendar.current.component(.day, from: now()),
                            nextRenewal: now().addingTimeInterval(30 * 86400),
                            status: .active, itemId: item.id)
    }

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

    /// File URL for an attachment — stored paths are relative to filesDir;
    /// legacy absolute rows re-anchor under it.
    func resolvedURL(_ a: Attachment) -> URL? {
        guard let filesDir else { return nil }
        return a.fileURL(filesDir: filesDir)
    }

    /// Downscaled preview, generated once and cached on disk; the path is
    /// persisted on the attachment row (`thumbnailPath`), relative to filesDir.
    func thumbnail(for a: Attachment) -> UIImage? {
        if let filesDir, let thumbURL = a.thumbURL(filesDir: filesDir),
           let img = UIImage(contentsOfFile: thumbURL.path) { return img }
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
        let rel = filesDir.map { Attachment.relativize(url, filesDir: $0) } ?? url.path
        guard a.thumbnailPath != rel else { return }
        var copy = a
        copy.thumbnailPath = rel
        copy.updatedAt = now()
        try? db.queue.write { d in try copy.update(d) }
    }

    static func makeThumbnail(attachment: Attachment, url: URL) -> UIImage? {
        if attachment.mime == "application/pdf" {
            guard let page = PDFDocument(url: url)?.page(at: 0) else { return nil }
            return page.thumbnail(of: CGSize(width: 168, height: 220), for: .mediaBox)
        }
        guard let data = ImageCompressor.thumbnailData(at: url, maxPixel: 220),
              let img = UIImage(data: data) else { return nil }
        return img
    }

    var firstImageData: Data? {
        guard let a = attachments.first, let filesDir else { return nil }
        return try? Data(contentsOf: a.fileURL(filesDir: filesDir))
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
        try repo.softDeleteCascade(id: item.id)
    }

    // MARK: - editing

    var userEdited: Bool { fields.contains { $0.key == "userEdited" } }

    /// Save the editor sheet: title + body become the item's content, and the
    /// `userEdited` flag stops the AI queue from overwriting them.
    func saveEditedContent(title: String, body: String) async throws {
        var patched = item
        patched.title = NoteFormatter.title(title)
        patched.rawText = body
        patched.summary = body
        patched.updatedAt = now()
        var f = fields.filter { $0.key != "userEdited" }
        f.append(ExtractedField(id: UUID(), createdAt: now(), updatedAt: now(),
                                deletedAt: nil, deviceId: item.deviceId,
                                itemId: item.id, key: "userEdited", value: "1",
                                valueType: .text, confidence: 1, origin: .user))
        try repo.setFields(itemId: item.id, f)
        try repo.update(patched)
        try await repo.reindex(itemId: item.id)
        item = patched
    }

    // MARK: - tags

    func addTag(name: String) async throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard trimmed.count >= 1, trimmed.count <= 24 else { return }
        try repo.addTag(itemId: item.id, name: trimmed, origin: .user,
                        deviceId: item.deviceId, now: now())
    }

    func removeTag(tagId: UUID) async throws {
        try repo.removeTag(itemId: item.id, tagId: tagId, now: now())
    }

    /// ✓ on a suggested (AI) tag — it becomes a user tag.
    func keepTag(tagId: UUID) async throws {
        try repo.keepTag(itemId: item.id, tagId: tagId, now: now())
    }

    /// × on a suggested tag — soft-delete the link and remember the name.
    func dismissTag(_ link: ItemTag, name: String) async throws {
        try repo.dismissTag(itemId: item.id, tagId: link.tagId, name: name,
                            deviceId: item.deviceId, now: now())
    }

    func retry() async throws { /* wired by caller to AIJobQueue */ }
}
