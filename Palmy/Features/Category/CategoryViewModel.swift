import Foundation
import Observation
import GRDB
import PalmyCore

/// Drives Bills / Travel / Docs / Notes: items of the section's kinds + fields.
@Observable
final class CategoryViewModel {
    let section: AppSection
    private(set) var items: [Item] = []
    private(set) var fieldsByItem: [UUID: [ExtractedField]] = [:]
    private(set) var thumbnails: [UUID: Data] = [:]

    private let db: PalmyDatabase
    private let now: () -> Date
    private let calendar: Calendar
    private var cancellable: DatabaseCancellable?

    init(section: AppSection, db: PalmyDatabase,
         now: @escaping () -> Date = Date.init, calendar: Calendar = .current) {
        self.section = section
        self.db = db
        self.now = now
        self.calendar = calendar
    }

    var kinds: [ItemKind] {
        switch section {
        case .bills: return [.bill]
        case .travel: return [.travel]
        case .docs: return [.document]
        case .notes: return [.note]
        default: return []
        }
    }

    func start() {
        let kinds = self.kinds.map(\.rawValue)
        let observation = ValueObservation.tracking { d -> ([Item], [ExtractedField], [Attachment]) in
            let items = try Item
                .filter(Column("deletedAt") == nil && kinds.contains(Column("kind")))
                .order(Column("createdAt").desc).fetchAll(d)
            let fields = try ExtractedField.filter(Column("deletedAt") == nil).fetchAll(d)
            let attachments = try Attachment
                .filter(Column("deletedAt") == nil && Column("pageIndex") == 0).fetchAll(d)
            return (items, fields, attachments)
        }
        cancellable = observation.start(
            in: db.queue,
            scheduling: .async(onQueue: .main),
            onError: { _ in },
            onChange: { [weak self] snapshot in
                guard let self else { return }
                let (items, fields, attachments) = snapshot
                self.items = items
                var map: [UUID: [ExtractedField]] = [:]
                for f in fields { map[f.itemId, default: []].append(f) }
                self.fieldsByItem = map
                var thumbs: [UUID: Data] = [:]
                for a in attachments {
                    if thumbs[a.itemId] == nil,
                       let data = try? Data(contentsOf: URL(fileURLWithPath: a.localPath)) {
                        thumbs[a.itemId] = data
                    }
                }
                self.thumbnails = thumbs
            })
    }

    var filtered: [Item] { items }

    var isEmpty: Bool { items.isEmpty }

    /// Bill status line: "Paid", "Overdue · N days", "Due Mon, 7 Dec", or "".
    func billStatus(_ item: Item) -> (text: String, overdue: Bool)? {
        let fields = fieldsByItem[item.id] ?? []
        if fields.has("paidAt") { return (String(localized: "Paid"), false) }
        guard let due = fields.value("dueDate")?.parsedDate else { return nil }
        let diff = calendar.dateComponents([.day],
                                           from: calendar.startOfDay(for: now()),
                                           to: calendar.startOfDay(for: due)).day ?? 0
        if diff < 0 {
            let d = -diff
            return (d == 1
                    ? String(localized: "Overdue · \(d) day")
                    : String(localized: "Overdue · \(d) days"), true)
        }
        if diff == 0 { return (String(localized: "Due today"), false) }
        if diff == 1 { return (String(localized: "Due tomorrow"), false) }
        return (String(localized: "Due \(due.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))"), false)
    }

    /// Travel route "HAN → SGN" and departure time "Tue 8 · 07:30".
    func route(_ item: Item) -> String {
        let fields = fieldsByItem[item.id] ?? []
        if let from = fields.value("from")?.value, let to = fields.value("to")?.value {
            return "\(from) → \(to)"
        }
        return item.title
    }

    func flightTime(_ item: Item) -> String? {
        let fields = fieldsByItem[item.id] ?? []
        guard let at = fields.value("flightAt")?.parsedDate else { return nil }
        return at.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)
            .hour().minute())
    }
}
