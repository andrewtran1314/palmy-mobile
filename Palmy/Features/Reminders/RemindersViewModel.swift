import Foundation
import Observation
import GRDB
import PalmyCore

/// Drives the Reminders section: Overdue / Suggested / Upcoming (by day) / Done.
@Observable
final class RemindersViewModel {
    private(set) var reminders: [Reminder] = []
    private(set) var itemsById: [UUID: Item] = [:]
    private(set) var fieldsByItem: [UUID: [ExtractedField]] = [:]

    private let db: PalmyDatabase
    private let now: () -> Date
    private let calendar: Calendar
    private var cancellable: DatabaseCancellable?

    init(db: PalmyDatabase, now: @escaping () -> Date = Date.init,
         calendar: Calendar = .current) {
        self.db = db
        self.now = now
        self.calendar = calendar
    }

    func start() {
        let observation = ValueObservation.tracking { d -> ([Reminder], [Item], [ExtractedField]) in
            let reminders = try Reminder.filter(Column("deletedAt") == nil)
                .order(Column("fireAt")).fetchAll(d)
            let items = try Item.filter(Column("deletedAt") == nil).fetchAll(d)
            let fields = try ExtractedField.filter(Column("deletedAt") == nil).fetchAll(d)
            return (reminders, items, fields)
        }
        cancellable = observation.start(
            in: db.queue,
            scheduling: .async(onQueue: .main),
            onError: { _ in },
            onChange: { [weak self] snapshot in
                guard let self else { return }
                let (reminders, items, fields) = snapshot
                self.reminders = reminders
                self.itemsById = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
                var map: [UUID: [ExtractedField]] = [:]
                for f in fields { map[f.itemId, default: []].append(f) }
                self.fieldsByItem = map
            })
    }

    // MARK: derived

    /// Resolved fire date — anchored reminders read their item's field.
    func fireDate(_ r: Reminder) -> Date? {
        if let f = r.fireAt { return f }
        guard let itemId = r.itemId, let fields = fieldsByItem[itemId] else { return nil }
        return ReminderPlanner.resolveFireDate(r, fields: fields)
    }

    var overdue: [Reminder] {
        reminders.filter {
            ($0.state == .scheduled || $0.state == .fired)
                && (fireDate($0) ?? .distantFuture) < now()
        }
    }

    var suggested: [Reminder] {
        reminders.filter { $0.state == .suggested }
    }

    var upcomingGroups: [(day: Date, reminders: [Reminder])] {
        let start = calendar.startOfDay(for: now())
        var groups: [Date: [Reminder]] = [:]
        for r in reminders where r.state == .scheduled || r.state == .fired {
            guard let fire = fireDate(r), fire >= now() else { continue }
            groups[calendar.startOfDay(for: fire), default: []].append(r)
        }
        _ = start
        return groups.keys.sorted().map { (day: $0, reminders: groups[$0]!.sorted {
            (fireDate($0) ?? .distantPast) < (fireDate($1) ?? .distantPast) }) }
    }

    var doneReminders: [Reminder] {
        reminders.filter { $0.state == .done || $0.state == .dismissed }
    }

    var isEmpty: Bool { reminders.isEmpty }

    func dayLabel(_ day: Date) -> String {
        let today = calendar.startOfDay(for: now())
        let diff = calendar.dateComponents([.day], from: today, to: day).day ?? 0
        if diff == 0 { return String(localized: "Today") }
        if diff == 1 { return String(localized: "Tomorrow") }
        return day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }

    // MARK: actions

    private func write(_ mutate: (inout Reminder, GRDB.Database) throws -> Void,
                       on reminder: Reminder) async throws {
        try await db.queue.write { d in
            var r = reminder
            try mutate(&r, d)
            r.updatedAt = self.now()
            try r.update(d)
        }
    }

    func markDone(_ r: Reminder) async throws {
        try await write({ r, _ in r.state = .done }, on: r)
    }

    func snooze(_ r: Reminder) async throws {
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: now())!
        let fire = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow)!
        try await write({ r, _ in
            r.state = .scheduled
            r.fireAt = fire
        }, on: r)
    }

    func acceptSuggested(_ r: Reminder) async throws {
        try await write({ r, _ in r.state = .scheduled }, on: r)
    }

    /// Edit sheet save: new title + fire date keep the reminder scheduled.
    func updateReminder(_ r: Reminder, title: String, fireAt: Date) async throws {
        try await write({ r, _ in
            r.title = title
            r.fireAt = fireAt
            if r.state != .done { r.state = .scheduled }
        }, on: r)
    }

    func deleteReminder(_ r: Reminder) async throws {
        try await db.queue.write { d in
            var x = r
            x.deletedAt = now()
            try x.update(d)
        }
    }

    func addReminder(title: String, fireAt: Date) async throws {
        let r = Reminder(id: UUID(), createdAt: now(), updatedAt: now(), deletedAt: nil,
                         deviceId: "", itemId: nil, title: title,
                         anchorFieldKey: nil, offsetSeconds: nil, fireAt: fireAt,
                         timeZoneId: calendar.timeZone.identifier, origin: .user,
                         state: .scheduled, notificationId: nil)
        try await db.queue.write { d in try r.insert(d) }
    }
}
