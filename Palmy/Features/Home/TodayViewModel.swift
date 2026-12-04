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
    private let queue: AIJobQueue
    private let now: () -> Date
    private let isOnline: () -> Bool

    var currentDate: Date { now() }
    private let calendar: Calendar
    private var cancellable: DatabaseCancellable?

    init(db: PalmyDatabase, repo: ItemRepository, queue: AIJobQueue,
         now: @escaping () -> Date = Date.init, calendar: Calendar = .current,
         isOnline: @escaping () -> Bool = { true }) {
        self.db = db
        self.repo = repo
        self.queue = queue
        self.now = now
        self.calendar = calendar
        self.isOnline = isOnline
    }

    func start() {
        let observation = ValueObservation.tracking { d -> ([Item], [ExtractedField], [Reminder], [AIJob]) in
            let items = try Item.filter(Column("deletedAt") == nil)
                .order(Column("createdAt").desc).fetchAll(d)
            let fields = try ExtractedField.filter(Column("deletedAt") == nil).fetchAll(d)
            let reminders = try Reminder.filter(Column("deletedAt") == nil).fetchAll(d)
            let jobs = try AIJob.filter(Column("type") == AIJobType.extract.rawValue).fetchAll(d)
            return (items, fields, reminders, jobs)
        }
        cancellable = observation.start(
            in: db.queue,
            scheduling: .async(onQueue: .main),
            onError: { _ in },
            onChange: { [weak self] snapshot in
                guard let self else { return }
                let (items, fields, reminders, jobs) = snapshot
                self.items = items
                self.reminders = reminders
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
            })
    }

    // MARK: derived

    var palmySays: [PalmySay] {
        let start = calendar.startOfDay(for: now())
        var out: [PalmySay] = []
        for item in items where item.kind == .bill {
            let fields = fieldsByItem[item.id] ?? []
            guard !fields.has("paidAt"),
                  let due = fields.value("dueDate")?.parsedDate,
                  calendar.startOfDay(for: due) < start else { continue }
            out.append(.overdue(item: item, dueDate: due))
        }
        for r in reminders where r.state == .suggested {
            let title = r.itemId.flatMap { id in items.first { $0.id == id } }?.title ?? r.title
            var dueWd = String(localized: "soon")
            if let itemId = r.itemId,
               let fields = fieldsByItem[itemId],
               let key = r.anchorFieldKey, let due = fields.value(key)?.parsedDate {
                dueWd = PalmySay.weekday(due)
            }
            let fire = r.fireAt ?? (r.itemId.flatMap { fieldsByItem[$0] }.flatMap {
                ReminderPlanner.resolveFireDate(r, fields: $0)
            })
            let remindWd = fire.map { PalmySay.weekday($0) } ?? String(localized: "Saturday")
            out.append(.suggested(reminder: r, itemTitle: title, dueWeekday: dueWd, remindWeekday: remindWd))
        }
        return out
    }

    var thisWeek: [WeekEntry] {
        let start = calendar.startOfDay(for: now())
        var overdue: [WeekEntry] = []
        var upcoming: [WeekEntry] = []
        for item in items {
            let fields = fieldsByItem[item.id] ?? []
            var date: Date? = nil
            var isBillDue = false
            if let due = fields.value("dueDate")?.parsedDate { date = due; isBillDue = item.kind == .bill }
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
            if job.lastError == "rateLimited" { return .rateLimited }
            if job.lastError == "offline" || !isOnline() { return .waitingConnection }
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
            default:
                return String(localized: "Reading your note…")
            }
        case .waitingConnection:
            return String(localized: "Waiting for a connection · saved")
        case .rateLimited:
            return String(localized: "Palmy will read this tomorrow · saved")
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
        if failedItemIds.contains(item.id) || item.status == .failed { return .failed }
        switch item.status {
        case .processing, .captured: return .processing
        case .needsReview: return .needsReview
        case .ready, .failed: return .ready
        }
    }

    // MARK: actions

    func markPaid(_ item: Item) async throws {
        let iso = DateFormatter()
        iso.locale = Locale(identifier: "en_US_POSIX")
        iso.dateFormat = "yyyy-MM-dd"
        var fields = fieldsByItem[item.id] ?? []
        fields.append(ExtractedField(id: UUID(), createdAt: now(), updatedAt: now(),
                                     deletedAt: nil, deviceId: item.deviceId, itemId: item.id,
                                     key: "paidAt", value: iso.string(from: now()),
                                     valueType: .date, confidence: 1, origin: .user))
        try repo.setFields(itemId: item.id, fields)
    }

    func remindTonight(_ item: Item) async throws {
        let fire = calendar.date(bySettingHour: 20, minute: 0, second: 0, of: now()) ?? now()
        let reminder = Reminder(id: UUID(), createdAt: now(), updatedAt: now(), deletedAt: nil,
                                deviceId: item.deviceId, itemId: item.id,
                                title: item.title, anchorFieldKey: nil, offsetSeconds: nil,
                                fireAt: fire, timeZoneId: calendar.timeZone.identifier,
                                origin: .user, state: .scheduled, notificationId: nil)
        try await db.queue.write { d in try reminder.insert(d) }
    }

    func acceptSuggested(_ reminder: Reminder) async throws {
        try await db.queue.write { d in
            var r = reminder
            r.state = .scheduled
            r.updatedAt = self.now()
            try r.update(d)
        }
    }

    /// "Change" chip: user picks a new fire time, then the suggestion is scheduled.
    func scheduleSuggested(_ reminder: Reminder, fireAt: Date) async throws {
        try await db.queue.write { d in
            var r = reminder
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
