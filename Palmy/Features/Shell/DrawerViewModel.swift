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
                var out: [AppSection: Int] = [:]
                let items = try Item
                    .filter(Column("deletedAt") == nil)
                    .fetchCount(d)
                if items > 0 { out[.library] = items }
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
