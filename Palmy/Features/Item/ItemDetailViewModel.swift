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

    var usesNoteLayout: Bool { item.usesNoteLayout(hasAttachments: !attachments.isEmpty) }
    var displayKind: ItemKind { usesNoteLayout ? .note : item.kind }

    var effectiveFields: [ExtractedField] {
        fields.filter {
            $0.origin == .user || DocumentFieldPolicy.allowsAutomaticField($0.key, type: $0.valueType, kind: displayKind)
        }
    }

    var fieldRows: [(field: ExtractedField, needsCheck: Bool)] {
        effectiveFields.map { ($0, $0.confidence < Self.reviewThreshold) }
    }

    /// Keys the app writes for its own bookkeeping — never rendered as rows.
    static let internalKeys: Set<String> = ["durationSeconds", "originalText",
                                           "userEdited", "dismissedTags", "recurring",
                                           "actionItem", "decision", "meeting"]

    /// Prefix-based rule: generated blobs ("summary.default", "summary.todo"…)
    /// are data caches, not display fields.
    static func isInternalKey(_ key: String) -> Bool {
        key.hasPrefix("summary.") || internalKeys.contains(key) || PhotoLocation.isLocationKey(key)
    }

    /// Rows shown in the card — the amount and vendor already appear in the header.
    var displayRows: [(field: ExtractedField, needsCheck: Bool)] {
        fieldRows.filter {
            $0.field.key != "amount" && $0.field.key != "vendor"
                && !Self.isInternalKey($0.field.key)
        }
    }

    var photoLocations: [PhotoLocation] {
        var locations: [PhotoLocation] = []
        for location in fields.compactMap(PhotoLocation.init(field:)) where !locations.contains(location) {
            locations.append(location)
        }
        return locations
    }

    /// Notes are read and edited from the saved text, not an AI rewrite.
    var bodyText: String? {
        let text = usesNoteLayout || item.summary.isEmpty ? item.rawText : item.summary
        return text.isEmpty ? nil : text
    }

    var noteReadingText: String? {
        guard let body = bodyText else { return nil }
        let text = body.replacingOccurrences(of: "\r\n", with: "\n")
        guard let gap = text.range(of: "\n\n"),
              text[..<gap.lowerBound] == displayTitle else { return body }
        let remainder = text[gap.upperBound...].trimmingCharacters(in: .newlines)
        return remainder.isEmpty ? body : remainder
    }

    var noteSummary: String? {
        guard usesNoteLayout, fields.value("userEdited") != nil else { return nil }
        let value = item.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty || value == item.rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            ? nil : value
    }

    var displayTitle: String {
        if usesNoteLayout && item.kind != .note && fields.value("userEdited") == nil {
            return NoteFormatter.noteTitle(from: item.rawText)
        }
        return usesNoteLayout ? item.title : NoteFormatter.title(item.title)
    }

    /// The original OCR/PDF/transcript text behind "Full text" — only when it
    /// differs meaningfully from what's shown. Tidied notes already expose
    /// their draft through the "Show original" field.
    var fullText: String? {
        guard !usesNoteLayout else { return nil }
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

    var amount: String? { effectiveFields.value("amount")?.value }

    /// The extractor's recurring-charge hint, stored as "cycle|vendor|amount|cur".
    var recurringHint: RecurringInfo? {
        guard DocumentFieldPolicy.isFinancial(displayKind), let raw = fields.value("recurring")?.value else { return nil }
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
        let amount = hint?.amount ?? effectiveFields.value("amount")?.value ?? ""
        let currency = hint?.currency ?? effectiveFields.value("currency")?.value
            ?? (Locale.current.currency?.identifier ?? "USD")
        let name = hint?.vendor ?? effectiveFields.value("vendor")?.value ?? item.title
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

    var hasDateField: Bool { effectiveFields.contains { Self.dateKeys.contains($0.key) } }

    var hasDueDate: Bool { effectiveFields.contains { $0.key == "dueDate" } }

    /// User-added date field; for dueDate also plants the suggested reminder.
    func addDateField(key: String, date: Date, calendar: Calendar = .current) async throws {
        let iso = DateFormatter()
        iso.locale = Locale(identifier: "en_US_POSIX")
        iso.dateFormat = "yyyy-MM-dd"
        var f = fields.filter { $0.key != key }
        f.append(ExtractedField(id: UUID(), createdAt: now(), updatedAt: now(), deletedAt: nil,
                                deviceId: item.deviceId, itemId: item.id, key: key,
                                value: iso.string(from: date), valueType: .date,
                                confidence: 1, origin: .user))
        try repo.setFields(itemId: item.id, f)
        if key == "dueDate" {
            let newSuggestions = ReminderPlanner.suggestions(
                item: item, fields: f.filter { $0.origin == .user }, now: now(), timeZone: calendar.timeZone)
            try await db.queue.write { d in
                for var s in newSuggestions where s.anchorFieldKey == "dueDate" {
                    if var existing = try Reminder.filter(Column("itemId") == item.id
                        && Column("anchorFieldKey") == "dueDate" && Column("state") == ReminderState.suggested.rawValue
                        && Column("deletedAt") == nil).fetchOne(d) {
                        existing.fireAt = s.fireAt
                        existing.updatedAt = now()
                        try existing.update(d)
                    } else { try s.insert(d) }
                }
            }
        }
    }

    var suggestedReminder: Reminder? {
        reminders.first { ReminderPlanner.canOffer($0, item: item, fields: effectiveFields, now: now()) }
    }
    var scheduledReminder: Reminder? { reminders.first { ($0.state == .scheduled || $0.state == .fired) && $0.anchorFieldKey?.hasPrefix("sub:") != true } }

    var suggestedFireDate: Date? {
        suggestedReminder.flatMap { ReminderPlanner.resolveFireDate($0, fields: effectiveFields) }
    }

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
        try repo.markBillPaid(id: item.id, now: now())
    }

    func confirmSuggestedReminder(fireAt: Date) async throws {
        guard fireAt > now(), let suggested = suggestedReminder else { return }
        try await db.queue.write { d in
            guard var r = try Reminder.fetchOne(d, key: suggested.id), r.deletedAt == nil, r.state == .suggested else { return }
            r.state = .scheduled
            r.fireAt = fireAt
            r.updatedAt = now()
            try r.update(d)
        }
    }

    /// "Remind me": schedule the suggested reminder, move the scheduled one,
    /// or create a fresh user reminder linked to this item.
    func setReminder(fireAt: Date, timeZone: TimeZone = .current) async throws {
        guard fireAt > now() else { throw ReminderEditError.invalid }
        if var r = scheduledReminder {
            r.fireAt = fireAt
            r.state = .scheduled
            r.timeZoneId = timeZone.identifier
            r.updatedAt = now()
            try await db.queue.write { d in try r.update(d) }
            return
        }
        if suggestedReminder != nil {
            try await confirmSuggestedReminder(fireAt: fireAt)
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
    func saveEditedContent(title: String, body: String, noteSummary: String? = nil) async throws {
        guard var patched = try await repo.item(id: item.id) else { return }
        if noteSummary != nil {
            patched.kind = .note
            patched.status = .ready
        }
        patched.title = noteSummary != nil ? title.trimmingCharacters(in: .whitespacesAndNewlines)
            : NoteFormatter.title(title)
        if patched.title.isEmpty { patched.title = NoteFormatter.noteTitle(from: body) }
        patched.rawText = body
        patched.summary = noteSummary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? body
        patched.updatedAt = now()
        var f = try repo.fields(itemId: item.id).filter { $0.key != "userEdited" }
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
