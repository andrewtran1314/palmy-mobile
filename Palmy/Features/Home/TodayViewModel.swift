import Foundation
import Observation
import GRDB
import PalmyCore

/// Drives the v3 Today screen: Palmy-says bubble, This week shelf, Just dropped in.
@Observable
final class TodayViewModel {
    private(set) var items: [Item] = []
    private(set) var fieldsByItem: [UUID: [ExtractedField]] = [:]
    private(set) var reminders: [Reminder] = []
    private(set) var tagsByItem: [UUID: [Tag]] = [:]
    private(set) var thumbnails: [UUID: Data] = [:]
    private var attachmentItemIds: Set<UUID> = []
    private(set) var failedItemIds: Set<UUID> = []
    /// Latest extract job per item — drives the honest pending-state copy.
    private(set) var jobsByItem: [UUID: AIJob] = [:]
    /// Item that should animate the orchestrated drop-in (set right after a save).
    var droppedInItemId: UUID?
    /// A capture session is listening right now — shows the optimistic
    /// "New note · Listening…" placeholder row (UI only, never in the DB).
    var sessionListening = false

    private let db: PalmyDatabase
    private let repo: ItemRepository
    private let filesDir: URL?
    private let queue: AIJobQueue
    private let now: () -> Date
    private let isOnline: () -> Bool

    var currentDate: Date { now() }
    private let calendar: Calendar
    private var cancellable: DatabaseCancellable?
    private(set) var hasLoadedSnapshot = false

    init(db: PalmyDatabase, repo: ItemRepository, queue: AIJobQueue,
         now: @escaping () -> Date = Date.init, calendar: Calendar = .current,
         isOnline: @escaping () -> Bool = { true }, filesDir: URL? = nil) {
        self.db = db
        self.repo = repo
        self.filesDir = filesDir
        self.queue = queue
        self.now = now
        self.calendar = calendar
        self.isOnline = isOnline
    }

    func start() {
        let observation = ValueObservation.tracking { d -> ([Item], [ExtractedField], [Reminder], [AIJob], [ItemTag], [Tag], [Attachment]) in
            let items = try Item.filter(Column("deletedAt") == nil
                                        && Column("duplicateOf") == nil)
                .order(Column("createdAt").desc).fetchAll(d)
            let fields = try ExtractedField.filter(Column("deletedAt") == nil).fetchAll(d)
            let reminders = try Reminder.filter(Column("deletedAt") == nil).fetchAll(d)
            let jobs = try AIJob.filter(
                Column("type") == AIJobType.extract.rawValue
                    || Column("type") == AIJobType.extractBackfill.rawValue).fetchAll(d)
            let itemTags = try ItemTag.filter(Column("deletedAt") == nil).fetchAll(d)
            let tags = try Tag.filter(Column("deletedAt") == nil).fetchAll(d)
            let attachments = try Attachment.filter(Column("deletedAt") == nil).fetchAll(d)
            return (items, fields, reminders, jobs, itemTags, tags, attachments)
        }
        cancellable = observation.start(
            in: db.queue,
            scheduling: .async(onQueue: .main),
            onError: { [weak self] _ in self?.hasLoadedSnapshot = true },
            onChange: { [weak self] snapshot in
                guard let self else { return }
                let (items, fields, reminders, jobs, itemTags, tags, attachments) = snapshot
                self.items = items
                self.attachmentItemIds = Set(attachments.map(\.itemId))
                self.reminders = reminders
                let tagById = Dictionary(uniqueKeysWithValues: tags.map { ($0.id, $0) })
                var tMap: [UUID: [Tag]] = [:]
                for it in itemTags {
                    if let t = tagById[it.tagId] { tMap[it.itemId, default: []].append(t) }
                }
                self.tagsByItem = tMap
                var thumbs: [UUID: Data] = [:]
                for a in attachments where a.pageIndex == 0 {
                    if thumbs[a.itemId] != nil { continue }
                    guard let filesDir else { continue }
                    if let thumbURL = a.thumbURL(filesDir: filesDir),
                       let data = try? Data(contentsOf: thumbURL) {
                        thumbs[a.itemId] = data
                    } else if let data = ImageCompressor.thumbnailData(
                        at: a.fileURL(filesDir: filesDir), maxPixel: 192) {
                        thumbs[a.itemId] = data
                    }
                }
                self.thumbnails = thumbs
                var map: [UUID: [ExtractedField]] = [:]
                for f in fields { map[f.itemId, default: []].append(f) }
                self.fieldsByItem = map
                var failed = Set<UUID>()
                var byItem: [UUID: AIJob] = [:]
                for job in jobs {
                    if job.state == .failed { failed.insert(job.itemId) }
                    byItem[job.itemId] = job
                }
                self.failedItemIds = failed
                self.jobsByItem = byItem
                if !self.hasLoadedSnapshot { self.hasLoadedSnapshot = true }
            })
    }

    // MARK: derived

    var palmySays: [PalmySay] {
        let now = currentDate
        let start = calendar.startOfDay(for: now)
        let snoozedBills = Set(reminders.compactMap { reminder -> UUID? in
            guard reminder.state == .scheduled, reminder.origin == .user,
                  let fireAt = reminder.fireAt, fireAt > now else { return nil }
            return reminder.itemId
        })
        var out: [PalmySay] = []
        for item in items where item.kind == .bill && !usesNoteLayout(item) {
            let fields = fieldsByItem[item.id] ?? []
            guard !snoozedBills.contains(item.id), !fields.has("paidAt"),
                  let due = fields.value("dueDate")?.parsedDate,
                  calendar.startOfDay(for: due) < start else { continue }
            out.append(.overdue(item: item, dueDate: due))
        }
        for r in reminders where r.state == .suggested {
            let item = items.first { $0.id == r.itemId }
            let fields = item.map { effectiveFields($0) } ?? []
            guard ReminderPlanner.canOffer(r, item: item, fields: fields, now: now),
                  let fire = ReminderPlanner.resolveFireDate(r, fields: fields) else { continue }
            let title = item?.title ?? r.title
            var dueWd = String(localized: "soon")
            if let itemId = r.itemId,
               let fields = fieldsByItem[itemId],
               let key = r.anchorFieldKey, let due = fields.value(key)?.parsedDate {
                dueWd = PalmySay.weekday(due)
            }
            let remindWd = PalmySay.weekday(fire)
            out.append(.suggested(reminder: r, itemTitle: title, dueWeekday: dueWd, remindWeekday: remindWd))
        }
        return out
    }

    var thisWeek: [WeekEntry] {
        let start = calendar.startOfDay(for: now())
        var overdue: [WeekEntry] = []
        var upcoming: [WeekEntry] = []
        for item in items {
            let fields = effectiveFields(item)
            var date: Date? = nil
            var isBillDue = false
            if let due = fields.value("dueDate")?.parsedDate {
                date = due
                isBillDue = item.kind == .bill && !usesNoteLayout(item)
            }
            if date == nil, let flight = fields.value("flightAt")?.parsedDate { date = flight }
            guard let date else { continue }
            let dayDiff = calendar.dateComponents([.day], from: start, to: calendar.startOfDay(for: date)).day ?? 0
            let amount = fields.value("amount")?.value
            if isBillDue && dayDiff < 0 && !fields.has("paidAt") {
                overdue.append(WeekEntry(item: item, date: date, overdueDays: -dayDiff,
                                         countdownDays: dayDiff, amount: amount))
            } else if dayDiff >= 0 && dayDiff <= 7 {
                upcoming.append(WeekEntry(item: item, date: date, overdueDays: 0,
                                          countdownDays: dayDiff, amount: amount))
            }
        }
        return overdue.sorted { $0.date < $1.date } + upcoming.sorted { $0.date < $1.date }
    }

    /// Just dropped in: last 48h by the injected clock, minus This-week items,
    /// newest first, max 4. Processing items go to the full-width row instead.
    var dropIns: [Item] {
        let cutoff = now().addingTimeInterval(-48 * 3600)
        let shelfIds = Set(thisWeek.map { $0.item.id })
        return items.filter { $0.createdAt >= cutoff }
            .filter { !shelfIds.contains($0.id) }
            .filter { dropState($0) != .processing }
            .prefix(4).map { $0 }
    }

    var processingItems: [Item] {
        let cutoff = now().addingTimeInterval(-48 * 3600)
        return items.filter { $0.createdAt >= cutoff && dropState($0) == .processing }
    }

    /// Real state of a pending item: a queued job whose last attempt failed
    /// offline (or a missing network) is waiting, not reading.
    func pendingKind(_ item: Item) -> PendingKind {
        if let job = jobsByItem[item.id], job.state == .queued {
            if let last = job.lastError, last.hasPrefix("quotaExceeded") {
                return .waitingQuota(job.nextAttemptAt)
            }
            if job.lastError == "rateLimited" { return .rateLimited }
            if job.lastError == "offline" || !isOnline() { return .waitingConnection }
            // Deferred well past now (daily cap / long backoff) — say when
            // it resumes instead of pretending to read.
            if job.nextAttemptAt.timeIntervalSince(now()) > 3600 {
                return .waitingQuota(job.nextAttemptAt)
            }
        }
        return .reading
    }

    /// Collapsed row copy when several items are pending: all waiting →
    /// "N items waiting for a connection", all rate-limited → tomorrow line,
    /// anything else → "Reading N items…".
    var pendingSummary: PendingSummary? {
        let kinds = processingItems.map(pendingKind)
        guard !kinds.isEmpty else { return nil }
        if kinds.allSatisfy({ $0 == .waitingConnection }) { return .waiting(kinds.count) }
        if kinds.allSatisfy({ $0 == .rateLimited }) { return .rateLimited(kinds.count) }
        return .reading(kinds.count)
    }

    func pendingTitle(_ item: Item) -> String {
        switch pendingKind(item) {
        case .reading:
            switch item.source {
            case .camera, .photo, .share:
                return String(localized: "Reading your scan…")
            case .meeting:
                return String(localized: "Reading the transcript…")
            default:
                return String(localized: "Reading your note…")
            }
        case .waitingConnection:
            return String(localized: "Waiting for a connection · saved")
        case .rateLimited:
            return String(localized: "Palmy will read this tomorrow · saved")
        case .waitingQuota(let resetsAt):
            let day = resetsAt.formatted(.dateTime.weekday(.wide))
            return String(localized: "Palmy will read this after \(day) · saved")
        }
    }

    var pendingSummaryTitle: String {
        switch pendingSummary {
        case .reading(let n):
            return String(localized: "Reading \(n) items…")
        case .waiting(let n):
            return String(localized: "\(n) items waiting for a connection")
        case .rateLimited(let n):
            return String(localized: "Palmy will read \(n) items tomorrow · saved")
        case nil:
            return ""
        }
    }

    var recent: [Item] { Array(items.prefix(6)) }

    /// "Good morning/afternoon/evening" by the injected clock.
    var greeting: String {
        let h = calendar.component(.hour, from: now())
        switch h {
        case 5..<12: return String(localized: "Good morning")
        case 12..<18: return String(localized: "Good afternoon")
        default: return String(localized: "Good evening")
        }
    }

    /// One honest line under the greeting: "2 things due this week · 1 overdue",
    /// "Nothing due this week" when Up next only holds later items, or
    /// "You're all caught up" when nothing is scheduled at all.
    var summaryLine: String {
        let entries = thisWeek
        let overdue = entries.filter { $0.isOverdue }.count
        if entries.isEmpty {
            return upNext.isEmpty
                ? String(localized: "You're all caught up")
                : String(localized: "Nothing due this week")
        }
        let due = entries.count - overdue
        if overdue == 0 {
            return due == 1
                ? String(localized: "1 thing due this week")
                : String(localized: "\(due) things due this week")
        }
        if due == 0 {
            return overdue == 1
                ? String(localized: "1 overdue")
                : String(localized: "\(overdue) overdue")
        }
        let dueText = due == 1
            ? String(localized: "1 thing due this week")
            : String(localized: "\(due) things due this week")
        let odText = overdue == 1
            ? String(localized: "1 overdue")
            : String(localized: "\(overdue) overdue")
        return "\(dueText) · \(odText)"
    }

    /// "Up next": overdue bills first, then the soonest scheduled reminders
    /// and upcoming dues — 3 compact rows, tappable into the item.
    var upNext: [UpNextEntry] {
        var out: [UpNextEntry] = []
        for e in thisWeek where e.isOverdue {
            out.append(UpNextEntry(id: e.item.id, title: e.item.title,
                                   date: e.date, overdue: true, item: e.item))
        }
        let futureReminders = reminders
            .filter { $0.state == .scheduled && ($0.fireAt ?? .distantPast) >= now() }
            .sorted { ($0.fireAt ?? .distantPast) < ($1.fireAt ?? .distantPast) }
        for r in futureReminders {
            let item = r.itemId.flatMap { id in items.first { $0.id == id } }
            out.append(UpNextEntry(id: r.id, title: item?.title ?? r.title,
                                   date: r.fireAt ?? now(), overdue: false,
                                   item: item, reminder: r))
        }
        for e in thisWeek where !e.isOverdue {
            if out.contains(where: { $0.item?.id == e.item.id }) { continue }
            out.append(UpNextEntry(id: e.item.id, title: e.item.title,
                                   date: e.date, overdue: false, item: e.item))
        }
        return Array(out.prefix(3))
    }

    /// 2-line plain preview for Recent rows.
    func preview(_ item: Item) -> String? {
        if usesNoteLayout(item) {
            let text = NoteFormatter.notePreview(from: item.rawText)
            return text.isEmpty ? nil : text
        }
        let text = item.summary.isEmpty ? item.rawText : item.summary
        guard !text.isEmpty else { return nil }
        let p = NoteFormatter.previewWithMarkers(from: text)
        return p.isEmpty ? nil : p
    }

    private func usesNoteLayout(_ item: Item) -> Bool {
        item.usesNoteLayout(hasAttachments: attachmentItemIds.contains(item.id))
    }

    private func effectiveFields(_ item: Item) -> [ExtractedField] {
        let fields = fieldsByItem[item.id] ?? []
        return usesNoteLayout(item) ? fields.filter { $0.origin == .user } : fields
    }

    /// Voice take length, "0:18".
    func voiceDuration(_ item: Item) -> String? {
        guard item.source == .voice,
              let raw = fieldsByItem[item.id]?.value("durationSeconds")?.value,
              let seconds = Int(raw) else { return nil }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// Mockup-style recency line: today → "Today, 08:12", yesterday → "Yesterday",
    /// else "Tue, 1 Dec".
    func recencyLine(_ item: Item) -> String {
        let start = calendar.startOfDay(for: now())
        let created = calendar.startOfDay(for: item.createdAt)
        let days = calendar.dateComponents([.day], from: created, to: start).day ?? 0
        if days == 0 {
            let f = DateFormatter()
            f.dateFormat = "HH:mm"
            return String(localized: "Today, \(f.string(from: item.createdAt))")
        }
        if days == 1 { return String(localized: "Yesterday") }
        return item.createdAt.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }

    var isEmpty: Bool { items.isEmpty }

    func dropState(_ item: Item) -> DropInState {
        if usesNoteLayout(item), !item.rawText.isEmpty { return .ready }
        if failedItemIds.contains(item.id) || item.status == .failed { return .failed }
        switch item.status {
        case .processing, .captured:
            let hasSummary = !item.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let job = jobsByItem[item.id]
            // A `.running` job older than the stale threshold is dead — the
            // queue requeues it on the next drain; don't keep "reading" meanwhile.
            var runningLive = false
            if let job, job.state == .running {
                runningLive = job.updatedAt > now().addingTimeInterval(-AIJobQueue.runningStaleAfter)
            }
            let jobLive = job?.state == .queued || runningLive
            if hasSummary && !jobLive { return .ready }
            return .processing
        case .needsReview: return .needsReview
        case .ready, .failed: return .ready
        }
    }

    // MARK: actions

    func markPaid(_ item: Item) async throws {
        try repo.markBillPaid(id: item.id, now: now(), timeZone: calendar.timeZone)
    }

    var canRemindTonight: Bool { tonight(after: now()) != nil }

    private func tonight(after now: Date) -> Date? {
        guard let evening = calendar.date(bySettingHour: 20, minute: 0, second: 0, of: now),
              evening > now else { return nil }
        return evening
    }

    func remindAboutOverdueBill(_ item: Item, defaultMinutes: Int = AppPrefs.reminderMinutes) async throws -> Date {
        let now = currentDate
        let fire: Date
        if let evening = tonight(after: now) {
            fire = evening
        } else {
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
                ?? now.addingTimeInterval(24 * 60 * 60)
            fire = calendar.date(bySettingHour: defaultMinutes / 60, minute: defaultMinutes % 60,
                                 second: 0, of: tomorrow) ?? tomorrow
        }
        let reminder = Reminder(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                                deviceId: item.deviceId, itemId: item.id,
                                title: item.title, anchorFieldKey: "dueDate", offsetSeconds: nil,
                                fireAt: fire, timeZoneId: calendar.timeZone.identifier,
                                origin: .user, state: .scheduled, notificationId: nil)
        try await db.queue.write { d in try reminder.insert(d) }
        return fire
    }

    func acceptSuggested(_ reminder: Reminder) async throws {
        let fields = reminder.itemId.flatMap { fieldsByItem[$0] } ?? []
        guard let date = ReminderPlanner.resolveFireDate(reminder, fields: fields) else { return }
        try await scheduleSuggested(reminder, fireAt: date)
    }

    /// "Change" chip: user picks a new fire time, then the suggestion is scheduled.
    func scheduleSuggested(_ reminder: Reminder, fireAt: Date) async throws {
        guard fireAt > now() else { throw ReminderEditError.invalid }
        try await db.queue.write { d in
            guard var r = try Reminder.fetchOne(d, key: reminder.id), r.deletedAt == nil, r.state == .suggested else { return }
            r.state = .scheduled
            r.fireAt = fireAt
            r.updatedAt = self.now()
            try r.update(d)
        }
    }

    func retry(_ item: Item) async throws {
        try await queue.enqueueExtract(itemId: item.id)
        await queue.drain()
    }
}

/// One "Up next" row: a scheduled reminder or an overdue/upcoming due date.
struct UpNextEntry: Identifiable {
    let id: UUID
    let title: String
    let date: Date
    let overdue: Bool
    let item: Item?
    /// Source reminder when the row isn't backed by an item — taps open
    /// the Reminders screen focused on it instead of doing nothing.
    var reminder: Reminder? = nil
    /// `sub:<uuid>` anchors point at the renewal — taps open its editor.
    var subscriptionId: UUID? {
        guard let anchor = reminder?.anchorFieldKey,
              anchor.hasPrefix("sub:") else { return nil }
        return UUID(uuidString: String(anchor.dropFirst(4)))
    }
}
