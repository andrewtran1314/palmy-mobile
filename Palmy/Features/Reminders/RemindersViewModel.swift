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
    private let deviceId: String
    private var cancellable: DatabaseCancellable?

    init(db: PalmyDatabase, deviceId: String = "", now: @escaping () -> Date = Date.init,
         calendar: Calendar = .current) {
        self.db = db
        self.deviceId = deviceId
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
                self.itemsById = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
                var map: [UUID: [ExtractedField]] = [:]
                for f in fields { map[f.itemId, default: []].append(f) }
                self.fieldsByItem = map
                self.reminders = reminders.filter { reminder in
                    guard let id = reminder.itemId, reminder.anchorFieldKey?.hasPrefix("sub:") != true else { return true }
                    return self.itemsById[id] != nil
                }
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
        reminders.filter {
            ReminderPlanner.canOffer($0, item: $0.itemId.flatMap { itemsById[$0] },
                                     fields: $0.itemId.flatMap { fieldsByItem[$0] } ?? [], now: now())
        }
    }

    var upcomingGroups: [(day: Date, reminders: [Reminder])] {
        let current = now()
        var groups: [Date: [Reminder]] = [:]
        for r in reminders where r.state == .scheduled || r.state == .fired {
            guard let fire = fireDate(r), fire >= current else { continue }
            groups[calendar.startOfDay(for: fire), default: []].append(r)
        }
        return groups.keys.sorted().map { (day: $0, reminders: groups[$0]!.sorted {
            (fireDate($0) ?? .distantPast) < (fireDate($1) ?? .distantPast) }) }
    }

    var doneReminders: [Reminder] {
        reminders.filter { $0.state == .done }.sorted { $0.updatedAt > $1.updatedAt }
    }

    var isEmpty: Bool { overdue.isEmpty && suggested.isEmpty && upcomingGroups.isEmpty && doneReminders.isEmpty }

    func isOverdue(_ r: Reminder) -> Bool {
        (r.state == .scheduled || r.state == .fired) && (fireDate(r) ?? .distantFuture) < now()
    }

    /// Short humanized due text for list rows and the action sheet.
    /// "Overdue · 14:30", "Today · 14:30", "Tomorrow · 9:00", else "Fri, 26 Dec · 14:30".
    func dueLabel(_ r: Reminder) -> String {
        guard let fire = fireDate(r) else { return "" }
        let time = fire.formatted(.dateTime.hour().minute())
        if isOverdue(r) { return String(localized: "Overdue") + " · " + time }
        let today = calendar.startOfDay(for: now())
        let day = calendar.startOfDay(for: fire)
        let diff = calendar.dateComponents([.day], from: today, to: day).day ?? 0
        if diff == 0 { return String(localized: "Today") + " · " + time }
        if diff == 1 { return String(localized: "Tomorrow") + " · " + time }
        return fire.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) + " · " + time
    }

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
            guard var r = try Reminder.fetchOne(d, key: reminder.id), r.deletedAt == nil else { return }
            try mutate(&r, d)
            r.updatedAt = self.now()
            try r.update(d)
        }
    }

    func markDone(_ r: Reminder) async throws {
        try await write({ r, _ in r.state = .done }, on: r)
    }

    func snooze(_ r: Reminder) async throws {
        try await snooze(r, to: now().addingTimeInterval(3600))
    }

    /// Snooze to an explicit future date (e.g. "tomorrow morning").
    func snooze(_ r: Reminder, to date: Date) async throws {
        guard date > now() else { return }
        try await write({ r, _ in
            guard r.state == .scheduled || r.state == .fired else { return }
            r.state = .scheduled
            r.fireAt = date
            r.timeZoneId = calendar.timeZone.identifier
        }, on: r)
    }

    func acceptSuggested(_ r: Reminder) async throws {
        guard suggested.contains(where: { $0.id == r.id }), let date = fireDate(r), date > now() else { return }
        try await write({ r, _ in
            guard r.state == .suggested else { return }
            r.fireAt = date
            r.state = .scheduled
        }, on: r)
    }

    func dismissSuggested(_ r: Reminder) async throws {
        try await write({ r, _ in if r.state == .suggested { r.state = .dismissed } }, on: r)
    }

    /// Edit sheet save: new title + fire date keep the reminder scheduled.
    func updateReminder(_ r: Reminder, title: String, fireAt: Date) async throws {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, r.state == .done || fireAt > now() else { throw ReminderEditError.invalid }
        try await write({ r, _ in
            r.title = title
            r.fireAt = fireAt
            r.timeZoneId = calendar.timeZone.identifier
            if r.state != .done { r.state = .scheduled }
        }, on: r)
    }

    func deleteReminder(_ r: Reminder) async throws {
        try await write({ r, _ in r.deletedAt = now() }, on: r)
    }

    func addReminder(title: String, fireAt: Date) async throws {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, fireAt > now() else { throw ReminderEditError.invalid }
        let r = Reminder(id: UUID(), createdAt: now(), updatedAt: now(), deletedAt: nil,
                         deviceId: deviceId, itemId: nil, title: title,
                         anchorFieldKey: nil, offsetSeconds: nil, fireAt: fireAt,
                         timeZoneId: calendar.timeZone.identifier, origin: .user,
                         state: .scheduled, notificationId: nil)
        try await db.queue.write { d in try r.insert(d) }
    }
}

enum ReminderEditError: Error { case invalid }
