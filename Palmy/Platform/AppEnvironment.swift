import Foundation
import PalmyCore
import GRDB

/// Builds and owns the app's services. App Group container first,
/// Application Support as a simulator fallback when the group is unavailable.
@Observable
public final class AppEnvironment {
    public let db: PalmyDatabase
    public let repo: ItemRepository
    public let queue: AIJobQueue
    public let capture: CaptureService
    public let extraction: ProxyExtractionProvider
    public let ocr: OCRRouter
    public let notifications: NotificationAdapter
    public let deviceId: String
    public let filesDir: URL
    /// App clock — fixed when `-PalmyNow <ISO8601>` is passed (DEBUG/demo).
    public let now: @Sendable () -> Date
    /// Brief window where the header mascot plays `happy` after a capture.
    public var mascotCelebrating = false
    /// Mic + speech permission already granted.
    public var speechPermissionsGranted = false

    public init() {
        now = Self.parseClock()
        let token = Keychain.deviceToken()
        deviceId = token

        let groupURL = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: "group.com.palmy.app")
        let base = groupURL ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        db = try! PalmyDatabase(path: base.appendingPathComponent("Palmy.sqlite").path)
        repo = ItemRepository(db: db)

        let proxyBase = URL(string: Bundle.main.object(forInfoDictionaryKey: "PalmyProxyURL") as? String
                            ?? "http://localhost:8787")!
        extraction = ProxyExtractionProvider(baseURL: proxyBase,
                                             deviceToken: { token },
                                             session: .shared)
        queue = AIJobQueue(repo: repo, provider: extraction,
                           validator: ExtractionValidator(), now: Date.init)

        let files = base.appendingPathComponent("files", isDirectory: true)
        try? FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        filesDir = files

        ocr = OCRRouter(onDevice: VisionOCRProvider(),
                        cloud: CloudOCRProvider(baseURL: proxyBase, deviceToken: { token }))
        capture = CaptureService(repo: repo, ocr: ocr, queue: queue,
                                 deviceId: token, filesDir: files)
        notifications = NotificationAdapter(center: SystemNotificationCenter())
    }

    private static func parseClock() -> @Sendable () -> Date {
        let args = ProcessInfo.processInfo.arguments
        guard let idx = args.firstIndex(of: "-PalmyNow"),
              args.indices.contains(idx + 1),
              let fixed = ISO8601DateFormatter().date(from: args[idx + 1]) else {
            return { Date() }
        }
        let offset = fixed.timeIntervalSinceNow
        return { Date().addingTimeInterval(offset) }
    }

    public func celebrate() {
        mascotCelebrating = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
            self?.mascotCelebrating = false
        }
    }

    /// All live reminders, for NotificationAdapter.apply.
    public func reminders() async -> [Reminder] {
        (try? await db.queue.read { d in
            try Reminder.filter(Column("deletedAt") == nil).fetchAll(d)
        }) ?? []
    }

    public func rescheduleNotifications() async {
        await notifications.apply(reminders: await reminders())
    }
}
