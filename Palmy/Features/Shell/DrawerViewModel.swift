import Foundation
import Observation
import PalmyCore
import GRDB

/// Counts shown trailing in the drawer rows (hidden when 0).
@Observable
final class DrawerViewModel {
    private(set) var counts: [AppSection: Int] = [:]
    private let db: PalmyDatabase

    init(db: PalmyDatabase) {
        self.db = db
    }

    @MainActor
    func refresh() async {
        let db = self.db
        do {
            counts = try await db.queue.read { d in
                let kinds: [AppSection: ItemKind] = [
                    .bills: .bill, .travel: .travel, .docs: .document, .notes: .note,
                ]
                var out: [AppSection: Int] = [:]
                for (section, kind) in kinds {
                    let n = try Item
                        .filter(Column("kind") == kind.rawValue && Column("deletedAt") == nil)
                        .fetchCount(d)
                    if n > 0 { out[section] = n }
                }
                let reminders = try Reminder
                    .filter(Column("state") == ReminderState.scheduled.rawValue && Column("deletedAt") == nil)
                    .fetchCount(d)
                if reminders > 0 { out[.reminders] = reminders }
                return out
            }
        } catch {
            counts = [:]
        }
    }
}
