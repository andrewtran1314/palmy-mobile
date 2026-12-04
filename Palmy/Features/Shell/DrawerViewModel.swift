import Foundation
import Observation
import PalmyCore

/// Backs the account drawer's "AI reads today" usage row.
@Observable
final class DrawerViewModel {
    private(set) var readsToday = 0
    let dailyCap: Int
    private let queue: AIJobQueue

    init(queue: AIJobQueue) {
        self.queue = queue
        self.dailyCap = queue.dailyCap
    }

    func refresh() async {
        readsToday = (try? await queue.todayRunCount()) ?? 0
    }
}
