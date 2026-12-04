import Foundation
import PalmyCore

@Observable
final class SettingsViewModel {
    private let repo: ItemRepository
    private let filesDir: URL
    private let notifications: NotificationAdapter

    /// Pending notification identifiers observed for the row's status text.
    private(set) var pendingNotifications = 0

    /// Signs out of Palmy Cloud locally after the wipe — cloud copy stays.
    var onDeleteAll: () -> Void = {}

    init(repo: ItemRepository, filesDir: URL, notifications: NotificationAdapter) {
        self.repo = repo
        self.filesDir = filesDir
        self.notifications = notifications
    }

    func refresh() async {
        pendingNotifications = await notifications.center.pendingRequests().count
    }

    /// Removes every item, file and pending notification from this iPhone.
    func deleteAll() async throws {
        let paths = try await repo.deleteAllData()
        let fm = FileManager.default
        for path in paths { try? fm.removeItem(atPath: path) }
        try? fm.removeItem(at: filesDir)
        try? fm.createDirectory(at: filesDir, withIntermediateDirectories: true)
        await notifications.cancelAllPending()
        Inbox().clear()
        onDeleteAll()
        await refresh()
    }
}
