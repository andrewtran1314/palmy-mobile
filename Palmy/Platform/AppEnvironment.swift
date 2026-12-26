import AVFoundation
import BackgroundTasks
import Foundation
import Network
import PalmyCore
import GRDB
import RevenueCat

/// Builds and owns the app's services. App Group container first,
/// Application Support as a simulator fallback when the group is unavailable.
@Observable
public final class AppEnvironment {
    // IUO: bindStore (called from init and rebindStore) fills these;
    // they are never nil by the time the app touches them.
    public private(set) var db: PalmyDatabase!
    public private(set) var repo: ItemRepository!
    public private(set) var queue: AIJobQueue!
    /// Deferred meeting-segment transcription; rebound with the store.
    private(set) var deferredTranscriber: DeferredTranscriber!
    public private(set) var capture: CaptureService!
    public let extraction: ProxyExtractionProvider
    public let ocr: OCRRouter
    /// Latest FX table for Renewals currency conversion — starts from the
    /// cached/bundled snapshot; `refreshFxIfNeeded` swaps it when stale.
    public private(set) var fxRates: ExchangeRates
    private let fxStore = ExchangeRateStore()
    public private(set) var notifications: NotificationAdapter!
    public let deviceId: String
    public private(set) var filesDir: URL!
    /// App Group (or test) container root; stores live under `accounts/`.
    public let base: URL
    /// Bumped on every store rebind — views re-create their VMs on it.
    public private(set) var storeGeneration = 0
    /// The account id the store services are bound to (`_unclaimed` or a user id).
    private(set) var storeAccountId = AccountStore.unclaimedId
    /// Copies Palmy.sqlite + files/ from Application Support into `base`
    /// when they exist there but not in `base`. No-op when base IS
    /// Application Support (sim builds without the group entitlement).
    private static func migrateLegacyBase(into base: URL) {
        guard base.path.contains("AppGroup") else { return }
        guard let legacy = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: base, withIntermediateDirectories: true)
        // On a group-entitled build, `urls(for:)` can resolve inside the
        // group container — also check the app's private container via
        // NSHomeDirectory so the pre-entitlement store is found either way.
        var legacies = [legacy]
        let homeSupport = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        if homeSupport != legacy { legacies.append(homeSupport) }
        for name in ["Palmy.sqlite", "Palmy.sqlite-wal", "Palmy.sqlite-shm", "files"] {
            let dst = base.appendingPathComponent(name)
            guard let src = legacies.map({ $0.appendingPathComponent(name) })
                .first(where: { fm.fileExists(atPath: $0.path) }) else { continue }
            if fm.fileExists(atPath: dst.path) {
                // A fresh run may already have created an empty store at dst;
                // replace it only when it holds no items and the legacy one
                // does — never clobber real data.
                guard name == "Palmy.sqlite", Self.isEmptyStore(dst),
                      !Self.isEmptyStore(src) else { continue }
                try? fm.removeItem(at: dst)
            }
            if name == "files" {
                try? fm.copyItem(at: src, to: dst)
            } else {
                try? fm.moveItem(at: src, to: dst)
            }
        }
    }

    /// True when the sqlite file at `url` has an `item` table with zero rows —
    /// i.e. a store GRDB just migrated but the user never wrote to.
    private static func isEmptyStore(_ url: URL) -> Bool {
        guard let q = try? DatabaseQueue(path: url.path) else { return true }
        let count = try? q.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM item")
        }
        return (count ?? 0) == 0
    }

    /// App Group ID — from Info.plist so PALMY_BUNDLE_PREFIX drives it.
    public static var appGroupId: String {
        Bundle.main.object(forInfoDictionaryKey: "PalmyAppGroup") as? String
            ?? "group.com.palmy.app"
    }

    /// App clock — fixed when `-PalmyNow <ISO8601>` is passed (DEBUG/demo).
    public let now: @Sendable () -> Date
    /// Brief window where the header mascot plays `happy` after a capture.
    public var mascotCelebrating = false
    /// Mic + speech permission already granted.
    public var speechPermissionsGranted = false
    /// NWPathMonitor reachability — pending rows show "waiting for a connection".
    public private(set) var isOnline = true
    private(set) var appConfiguration: AppConfiguration?
    private(set) var confirmedAppConfiguration: AppConfiguration?
    let appVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        .flatMap(AppVersion.init)
    private static let appConfigCacheKey = "palmy.publicAppConfig"
    private static let appConfigSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 4
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()
    private struct CachedAppConfiguration: Codable {
        let savedAt: Date
        let data: Data
    }

    @MainActor
    func refreshAppConfiguration() async {
        #if DEBUG
        if let data = ProcessInfo.processInfo.environment["PALMY_APP_CONFIG_FIXTURE"]?.data(using: .utf8) {
            let decoded = try? JSONDecoder().decode(AppConfiguration.self, from: data)
            appConfiguration = decoded
            confirmedAppConfiguration = decoded
            return
        }
        if ProcessInfo.processInfo.arguments.contains("-PalmyTempStore") { return }
        #endif
        let defaults = UserDefaults.standard
        let decoder = JSONDecoder()
        var cached: AppConfiguration?
        if let blob = defaults.data(forKey: Self.appConfigCacheKey),
           let snapshot = try? decoder.decode(CachedAppConfiguration.self, from: blob) {
            let age = Date().timeIntervalSince(snapshot.savedAt)
            if (0..<86_400).contains(age) { cached = try? decoder.decode(AppConfiguration.self, from: snapshot.data) }
        }
        if appConfiguration == nil { appConfiguration = cached }
        guard isOnline else {
            confirmedAppConfiguration = nil
            appConfiguration = cached
            return
        }
        var request = URLRequest(url: proxyBase.appendingPathComponent("/v1/app/config"),
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await Self.appConfigSession.data(for: request)
            guard !Task.isCancelled else { return }
            guard isOnline, (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let config = try decoder.decode(AppConfiguration.self, from: data)
            appConfiguration = config
            confirmedAppConfiguration = config
            defaults.set(try? JSONEncoder().encode(CachedAppConfiguration(savedAt: Date(), data: data)),
                         forKey: Self.appConfigCacheKey)
        } catch {
            guard !Task.isCancelled else { return }
            confirmedAppConfiguration = nil
            appConfiguration = cached
        }
    }
    private(set) var meetingConnectionConstrained = false
    private var pathMonitor: NWPathMonitor?

    // MARK: - Palmy Cloud

    public struct CloudUser: Equatable, Codable {
        public let id: String
        public let email: String
        public let name: String?
    }

    private static let lastUserIdKey = "palmy.lastUserId"
    private static let lastUserKey = "palmy.lastUser"

    /// Last signed-in user, cached so an offline launch restores the
    /// session (and picks the right store) without a /v1/me round-trip.
    private static func cachedUser() -> CloudUser? {
        guard let data = UserDefaults.standard.data(forKey: lastUserKey),
              let u = try? JSONDecoder().decode(CloudUser.self, from: data)
        else { return nil }
        return u
    }

    private static func cacheUser(_ u: CloudUser) {
        UserDefaults.standard.set(u.id, forKey: lastUserIdKey)
        UserDefaults.standard.set(try? JSONEncoder().encode(u), forKey: lastUserKey)
    }

    private static func clearCachedUser() {
        UserDefaults.standard.removeObject(forKey: lastUserIdKey)
        UserDefaults.standard.removeObject(forKey: lastUserKey)
    }

    public private(set) var cloudUser: CloudUser?
    public private(set) var syncing = false
    public private(set) var lastSyncAt: Date?
    private(set) var syncEngine: SyncEngine?
    private let proxyBase: URL

    /// Public legal page on the Worker (Palmy has no domain yet).
    func legalURL(_ doc: String) -> URL {
        let lang = Locale.current.language.languageCode?.identifier == "vi" ? "vi" : "en"
        var c = URLComponents(url: proxyBase.appendingPathComponent(doc),
                              resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "lang", value: lang)]
        return c.url!
    }
    private let clientKey: String?
    private var syncTask: Task<Void, Never>?
    private var dirtyObserver: TransactionObserver?

    public convenience init() {
        var base = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: AppEnvironment.appGroupId)
            ?? FileManager.default
                .urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        // Move legacy data into the App Group on first launch after the
        // entitlement resolves (unsigned sim builds used App Support).
        Self.migrateLegacyBase(into: base)
        #if DEBUG
        // UI tests get a throwaway store so they never touch the real one.
        if ProcessInfo.processInfo.arguments.contains("-PalmyTempStore") {
            base = FileManager.default.temporaryDirectory
                .appendingPathComponent("palmy-test-\(UUID().uuidString)", isDirectory: true)
        }
        #endif
        self.init(baseDirectory: base)
    }

    #if DEBUG
    /// Tests: point the whole stack at a scratch directory.
    public convenience init(testBaseDirectory: URL) {
        self.init(baseDirectory: testBaseDirectory)
    }
    #endif

    private init(baseDirectory base: URL) {
        now = Self.parseClock()
        let token = Keychain.deviceToken()
        deviceId = token
        self.base = base

        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        // Store bookkeeping before anything opens a db: retire a claimed
        // unclaimed dir, then fold the pre-per-account root store into
        // accounts/<lastUserId> or accounts/_unclaimed.
        AccountStore.retireClaimedUnclaimed(base: base)
        AccountStore.migrateLegacy(
            base: base,
            ownerId: UserDefaults.standard.string(forKey: Self.lastUserIdKey))

        let proxyBase = URL(string: Bundle.main.object(forInfoDictionaryKey: "PalmyProxyURL") as? String
                            ?? "http://localhost:8787")!
        let clientKey = Bundle.main.object(forInfoDictionaryKey: "PalmyClientKey") as? String
        self.proxyBase = proxyBase
        self.clientKey = clientKey
        extraction = ProxyExtractionProvider(baseURL: proxyBase,
                                             deviceToken: { token },
                                             session: .shared,
                                             clientKey: clientKey,
                                             sessionToken: { Keychain.sessionToken })
        ocr = OCRRouter(onDevice: VisionOCRProvider(),
                        cloud: CloudOCRProvider(baseURL: proxyBase,
                                                deviceToken: { token },
                                                clientKey: clientKey))
        fxRates = fxStore.rates

        // Bind to the cached user's store when a session exists, else the
        // unclaimed store — the signed-in user's data is never bound for
        // anyone else.
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-PalmySignOut") {
            Keychain.setSessionToken(nil)
            Self.clearCachedUser()
        }
        #endif
        let initialAccountId: String
        if Keychain.sessionToken != nil, let cached = Self.cachedUser() {
            cloudUser = cached
            initialAccountId = cached.id
        } else {
            initialAccountId = AccountStore.unclaimedId
        }
        bindStore(accountId: initialAccountId)

        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            let constrained = path.isConstrained
            Task { @MainActor in
                self?.isOnline = online
                self?.meetingConnectionConstrained = constrained
                // Connectivity restored — finish deferred meeting audio.
                if online && !constrained { self?.runDeferredTranscription() }
            }
        }
        monitor.start(queue: DispatchQueue(label: "palmy.net"))
        pathMonitor = monitor

        // Last known server usage — shown offline with an "as of …" stamp.
        if let data = UserDefaults.standard.data(forKey: Self.usageCacheKey),
           let cached = try? JSONDecoder().decode(UsageStatus.self, from: data) {
            usageStatus = cached
            usageFetchedAt = UserDefaults.standard
                .object(forKey: Self.usageFetchedAtKey) as? Date
        }
    }

    /// (Re)build every store-bound service against `accounts/<id>/`:
    /// db, repo, job queue, files dir, capture, notifications, vector
    /// index + semantic search. Shared services (extraction/ocr/proxy)
    /// are untouched.
    private func bindStore(accountId: String) {
        let dir = AccountStore.storeDir(base: base, accountId: accountId)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let db = try! PalmyDatabase(path: dir.appendingPathComponent("Palmy.sqlite").path)
        self.db = db
        let repo = ItemRepository(db: db)
        self.repo = repo
        queue = AIJobQueue(repo: repo, provider: extraction,
                           validator: ExtractionValidator(), now: Date.init)

        let files = dir.appendingPathComponent("files", isDirectory: true)
        try? FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        filesDir = files

        var geocode: (@Sendable (PhotoLocation) async -> String?)?
        #if DEBUG
        if let address = ProcessInfo.processInfo.environment["PALMY_GPS_ADDRESS_FIXTURE"] {
            geocode = { _ in address }
        }
        #endif
        capture = CaptureService(repo: repo, ocr: ocr, queue: queue,
                                 deviceId: deviceId, filesDir: files, geocode: geocode)
        let repoRef = repo
        notifications = NotificationAdapter(
            center: SystemNotificationCenter(), now: now,
            context: { r in
                // Renewal reminders anchor on "sub:<uuid>"; bills/plain
                // reminders may carry a linked item.
                if let key = r.anchorFieldKey, key.hasPrefix("sub:"),
                   let subId = UUID(uuidString: String(key.dropFirst(4))),
                   let sub = (try? repoRef.subscriptions())?
                       .first(where: { $0.id == subId }) {
                    return ReminderContext(subscription: sub)
                }
                if let itemId = r.itemId, let item = try? repoRef.item(id: itemId), item.deletedAt == nil {
                    let fields = (try? repoRef.fields(itemId: itemId)) ?? []
                    let thumb = (try? repoRef.attachments(itemId: itemId))?
                        .first { $0.deletedAt == nil && $0.mime.hasPrefix("image/") }
                        .flatMap { $0.thumbURL(filesDir: files) ?? $0.fileURL(filesDir: files) }
                        .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
                    return ReminderContext(item: item, fields: fields, thumbURL: thumb)
                }
                return ReminderContext()
            })

        let index = VectorIndex()
        vectorIndex = index
        let extractionProvider = extraction
        semanticSearch = SemanticSearch(
            index: index,
            cache: QueryVectorCache(db: db),
            embed: { texts in try await extractionProvider.embed(texts, purpose: "query") },
            isOnline: { [weak self] in self?.isOnline ?? false },
            reloadIndex: { [index] in
                guard await index.isStale else { return }
                try? await index.reload(repo: repo)
            })

        deferredTranscriber = DeferredTranscriber(
            db: db, repo: repo, queue: queue, extraction: extraction,
            store: dir, deviceId: deviceId, localeId: { AppPrefs.dictationLocale },
            canUseCloud: { [weak self] in self?.isOnline == true },
            polishLine: { [weak self] text in
                (try? await self?.polishSpeech(text, deepseek: true)) ?? nil })

        AccountStore.current = dir
        storeAccountId = accountId
    }

    /// Swap to another account's store: detach the old store's sync
    /// plumbing, rebuild store services, drop per-account caches, and
    /// bump the generation so the shell remounts.
    private func rebindStore(accountId: String) {
        if let observer = dirtyObserver {
            db.queue.remove(transactionObserver: observer)
            dirtyObserver = nil
        }
        syncTask?.cancel()
        syncTask = nil
        syncEngine = nil
        bindStore(accountId: accountId)
        usageStatus = nil
        usageFetchedAt = nil
        storeGeneration += 1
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

    /// Pulls a fresh FX table when the cached one is over a month old —
    /// cheap to call on view appear; a no-op while still fresh.
    public func refreshFxIfNeeded() async {
        let r = await fxStore.refreshIfStale()
        if r != fxRates { fxRates = r }
    }

    /// All live reminders, for NotificationAdapter.apply.
    public func reminders() async -> [Reminder] {
        (try? await db.queue.read { d in
            let reminders = try Reminder.filter(Column("deletedAt") == nil).fetchAll(d)
            return try reminders.compactMap { reminder in
                guard let itemId = reminder.itemId, reminder.anchorFieldKey?.hasPrefix("sub:") != true else { return reminder }
                guard let item = try Item.fetchOne(d, key: itemId), item.deletedAt == nil else { return nil }
                let fields = try ExtractedField.filter(Column("itemId") == itemId && Column("deletedAt") == nil).fetchAll(d)
                if reminder.anchorFieldKey == "dueDate", fields.contains(where: { $0.key == "paidAt" }) { return nil }
                if reminder.origin == .suggested, let key = reminder.anchorFieldKey,
                   !fields.contains(where: { $0.key == key && ($0.origin == .user
                    || DocumentFieldPolicy.allowsAutomaticField($0.key, type: $0.valueType, kind: item.kind)) }) { return nil }
                var resolved = reminder
                resolved.fireAt = ReminderPlanner.resolveFireDate(reminder, fields: fields)
                return resolved
            }
        }) ?? []
    }

    @ObservationIgnored private var notificationRefreshPending = false
    @ObservationIgnored private var notificationRefreshRunning = false

    @MainActor
    public func rescheduleNotifications() async {
        notificationRefreshPending = true
        guard !notificationRefreshRunning else { return }
        notificationRefreshRunning = true
        defer { notificationRefreshRunning = false }
        while notificationRefreshPending {
            notificationRefreshPending = false
            NotiTrace.mark("resched:begin")
            let generation = storeGeneration
            let snapshot = await reminders()
            guard generation == storeGeneration else { notificationRefreshPending = true; continue }
            await notifications.apply(reminders: snapshot)
            NotiTrace.mark("resched:done")
            let future = snapshot.filter { $0.state == .scheduled }.compactMap(\.fireAt).filter { $0 > now() }
            if future.count > 63, let next = future.min() {
                let request = BGAppRefreshTaskRequest(identifier: "com.palmy.app.refresh")
                request.earliestBeginDate = next.addingTimeInterval(60)
                try? BGTaskScheduler.shared.submit(request)
            } else {
                BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: "com.palmy.app.refresh")
            }
        }
    }

    /// If the previous run died inside the notification-action path its
    /// breadcrumb file never reached a terminal marker — upload it once.
    /// The file stays on a failed upload and is retried next launch.
    public func reportNotiTraceIfNeeded() {
        guard let trace = NotiTrace.pendingReport() else { return }
        var req = URLRequest(url: proxyBase.appendingPathComponent("v1/diag"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let key = clientKey, !key.isEmpty { req.setValue(key, forHTTPHeaderField: "X-Palmy-Key") }
        if let token = Keychain.sessionToken { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        struct Payload: Encodable { let kind: String; let trace: String; let appVersion: String }
        let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
            + "+" + (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "")
        req.httpBody = try? JSONEncoder().encode(Payload(kind: "noti-trace", trace: trace, appVersion: version))
        Task {
            guard let (_, res) = try? await URLSession.shared.data(for: req),
                  (res as? HTTPURLResponse)?.statusCode == 200 else { return }
            NotiTrace.clear()
        }
    }

    // MARK: - Palmy Cloud sign-in + sync

    private var cloudTransport: PalmyCloudTransport {
        PalmyCloudTransport(baseURL: proxyBase, clientKey: clientKey,
                            sessionTokenProvider: { Keychain.sessionToken })
    }

    private func makeEngine() -> SyncEngine {
        SyncEngine(db: db, repo: repo, transport: cloudTransport,
                   filesDir: filesDir, deviceId: deviceId, now: now,
                   onRemindersChanged: { [weak self] in
                       await self?.rescheduleNotifications()
                   },
                   onSessionInvalid: { [weak self] in
                       await self?.signOutLocally()
                   },
                   ownerId: AccountStore.owner(of: AccountStore.current),
                   sessionUserId: {
                       UserDefaults.standard.string(forKey: Self.lastUserIdKey)
                   })
    }

    /// Bind the store belonging to `userId`. On the device's first
    /// sign-in (no account dirs yet, unclaimed data present, no store for
    /// this user) the unclaimed store is claimed into the account;
    /// otherwise the account dir is created/stamped. A dir owned by a
    /// DIFFERENT user is a bug — fail safe: never stamp, never bind.
    @MainActor
    public func activateStore(for userId: String) {
        let dir = AccountStore.storeDir(base: base, accountId: userId)
        if storeAccountId == userId, AccountStore.owner(of: dir) == userId {
            return
        }
        if AccountStore.accountIds(base: base).isEmpty,
           AccountStore.unclaimedHasData(base: base),
           !AccountStore.hasStore(at: dir) {
            // The unclaimed db may still be open as the active store —
            // checkpoint before its files are copied.
            if storeAccountId == AccountStore.unclaimedId {
                try? db.queue.writeWithoutTransaction {
                    try $0.checkpoint(.truncate)
                }
            }
            try? AccountStore.claimUnclaimed(base: base, userId: userId)
        } else {
            try? FileManager.default.createDirectory(
                at: dir, withIntermediateDirectories: true)
            let owner = AccountStore.owner(of: dir)
            if owner == nil {
                AccountStore.stampOwner(dir, userId)
            } else if owner != userId {
                return  // fail safe — never bind another user's store
            }
        }
        rebindStore(accountId: userId)
    }

    /// Called after the app is up: restores a stored session and kicks sync.
    @MainActor
    public func startCloud() async {
        #if DEBUG
        // E2E hook: -PalmyTestSession <token> injects a minted session.
        if let idx = ProcessInfo.processInfo.arguments.firstIndex(of: "-PalmyTestSession"),
           ProcessInfo.processInfo.arguments.indices.contains(idx + 1) {
            Keychain.setSessionToken(ProcessInfo.processInfo.arguments[idx + 1])
        }
        // -PalmyTestLogin: auto sign-in with the Local.xcconfig test account
        // (App Review demo account). Compiled out of Release.
        if ProcessInfo.processInfo.arguments.contains("-PalmyTestLogin"),
           Keychain.sessionToken == nil {
            let email = Bundle.main.object(forInfoDictionaryKey: "PalmyTestEmail") as? String ?? ""
            let password = Bundle.main.object(forInfoDictionaryKey: "PalmyTestPassword") as? String ?? ""
            if !email.isEmpty, !password.isEmpty {
                try? await signInWithPassword(email: email, password: password)
            }
        }
        #endif
        guard let token = Keychain.sessionToken else { return }
        // Refresh the profile first; offline keeps the cached user.
        struct MeReply: Decodable {
            struct User: Decodable { let id: String; let email: String; let name: String? }
            let user: User
        }
        var req = URLRequest(url: proxyBase.appendingPathComponent("/v1/me"))
        if let key = clientKey, !key.isEmpty {
            req.setValue(key, forHTTPHeaderField: "X-Palmy-Key")
        }
        req.setValue(TimeZone.current.identifier, forHTTPHeaderField: "X-Time-Zone")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let reply = try? await URLSession.shared.data(for: req)
        guard Keychain.sessionToken == token else { return }
        if let (data, res) = reply,
           (res as? HTTPURLResponse)?.statusCode == 200,
           let me = try? JSONDecoder().decode(MeReply.self, from: data) {
            let user = CloudUser(id: me.user.id, email: me.user.email,
                                 name: me.user.name)
            guard bindCloudUser(user) else { return }
            Self.cacheUser(user)
            if revenueCatAvailable {
                _ = try? await Purchases.shared.logIn(me.user.id)
            }
        }
        if cloudUser == nil, let cached = Self.cachedUser() {
            guard bindCloudUser(cached) else { return }
        }
        if let user = cloudUser {
            // Engine only runs on a store owned by the session user —
            // never on _unclaimed or a store owned by someone else.
            if AccountStore.owner(of: AccountStore.current) == user.id {
                if syncEngine == nil { syncEngine = makeEngine() }
                startDirtyObserver()
                scheduleSync(after: 0)
            }
        }
        await checkAppleCredential()
    }

    @MainActor
    public func signInWithGoogle() async throws {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-PalmyStubSignIn") {
            let user = CloudUser(id: "auth-ui-test", email: "auth@example.test", name: nil)
            guard bindCloudUser(user) else { throw SignInError.server("store_unavailable") }
            return
        }
        #endif
        let clientID = Bundle.main.object(forInfoDictionaryKey: "PalmyGoogleClientID") as? String ?? ""
        let result = try await GoogleSignIn.signIn(clientID: clientID,
                                                   proxyURL: proxyBase,
                                                   clientKey: clientKey,
                                                   deviceID: deviceId)
        try await acceptSession(token: result.sessionToken, userId: result.userId,
                                email: result.email, name: result.name)
    }

    @MainActor
    private func bindCloudUser(_ user: CloudUser) -> Bool {
        activateStore(for: user.id)
        guard storeAccountId == user.id, AccountStore.owner(of: AccountStore.current) == user.id else {
            return false
        }
        cloudUser = user
        return true
    }

    /// Shared session finish for every provider.
    @MainActor
    private func acceptSession(token: String, userId: String,
                               email: String, name: String?) async throws {
        let user = CloudUser(id: userId, email: email, name: name)
        guard bindCloudUser(user) else { throw SignInError.server("store_unavailable") }
        Keychain.setSessionToken(token)
        Self.cacheUser(user)
        if revenueCatAvailable {
            _ = try? await Purchases.shared.logIn(userId)
        }
        guard AccountStore.owner(of: AccountStore.current) == userId else {
            return  // fail safe: don't sync a store owned by another user
        }
        syncEngine = makeEngine()
        startDirtyObserver()
        scheduleSync(after: 0)
    }

    public enum SignInError: LocalizedError {
        case appleCancelled
        case rateLimited(Int?)
        case server(String)
        public var errorDescription: String? {
            switch self {
            case .appleCancelled: return nil
            case .rateLimited: return String(localized: "Too many attempts — try again a bit later.")
            case .server(let code):
                switch code {
                case "invalid_credentials": return String(localized: "Wrong email or password.")
                case "invalid_email": return String(localized: "That doesn't look like an email address.")
                case "invalid_code": return String(localized: "That code doesn’t match. Try the latest code from your email.")
                case "code_expired": return String(localized: "This code can’t be used anymore. Request a new one.")
                case "email_unavailable": return String(localized: "We couldn’t send a code right now. Try again shortly.")
                default: return String(localized: "Sign-in failed — try again.")
                }
            }
        }
    }

    @MainActor
    public func signInWithApple(credential: AppleSignIn.Credential) async throws {
        let (token, userId, email, name) = try await AppleSignIn.exchange(
            credential: credential, proxyURL: proxyBase, clientKey: clientKey,
            deviceID: deviceId, timeZone: TimeZone.current.identifier)
        try await acceptSession(token: token, userId: userId, email: email, name: name)
        UserDefaults.standard.set(userId, forKey: "palmy.appleUserId")
    }

    private struct SessionReply: Decodable {
        struct User: Decodable { let id: String; let email: String?; let name: String? }
        let sessionToken: String
        let user: User
    }

    @MainActor
    private func authRequest<Reply: Decodable>(_ path: String, body: [String: String]) async throws -> Reply {
        var req = URLRequest(url: proxyBase.appendingPathComponent(path))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(TimeZone.current.identifier, forHTTPHeaderField: "X-Time-Zone")
        if let key = clientKey, !key.isEmpty {
            req.setValue(key, forHTTPHeaderField: "X-Palmy-Key")
        }
        req.httpBody = try JSONEncoder().encode(body)
        let (data, res) = try await URLSession.shared.data(for: req)
        guard let http = res as? HTTPURLResponse else { throw SignInError.server("bad_auth_response") }
        if http.statusCode == 429 {
            throw SignInError.rateLimited(http.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init))
        }
        guard http.statusCode == 200 else {
            let code = ((try? JSONDecoder().decode([String: String].self, from: data))?["error"]) ?? "bad_auth_response"
            throw SignInError.server(code)
        }
        return try JSONDecoder().decode(Reply.self, from: data)
    }

    struct EmailChallenge: Decodable, Hashable {
        let challengeId: String
        let resendAfter: Int
    }

    @MainActor
    func requestEmailCode(email: String) async throws -> EmailChallenge {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-PalmyStubEmailCode") {
            return EmailChallenge(challengeId: UUID().uuidString, resendAfter: 60)
        }
        #endif
        let language = Locale.current.language.languageCode?.identifier ?? "en"
        return try await authRequest("/v1/auth/email/code", body: ["email": email, "language": language])
    }

    @MainActor
    func verifyEmailCode(email: String, challenge: EmailChallenge, code: String) async throws {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-PalmyStubEmailCode") {
            guard code == "012345" else { throw SignInError.server("invalid_code") }
            let user = CloudUser(id: "email-code-ui-test", email: email, name: nil)
            guard bindCloudUser(user) else { throw SignInError.server("store_unavailable") }
            return
        }
        #endif
        let auth: SessionReply = try await authRequest("/v1/auth/email/verify", body: [
            "email": email, "challengeId": challenge.challengeId, "code": code, "deviceId": deviceId,
        ])
        try await acceptSession(token: auth.sessionToken, userId: auth.user.id,
                                email: auth.user.email ?? email, name: auth.user.name)
    }

    @MainActor
    public func signInWithPassword(email: String, password: String) async throws {
        let auth: SessionReply = try await authRequest("/v1/auth/password/login", body: [
            "email": email, "password": password, "deviceId": deviceId,
        ])
        try await acceptSession(token: auth.sessionToken, userId: auth.user.id,
                                email: auth.user.email ?? email, name: auth.user.name)
    }

    /// Apple credential revocation check — sign out if the user revoked Palmy
    /// in Settings › Sign in with Apple. `.notFound` is also what a failed
    /// lookup returns (offline, Simulator), so only `.revoked` signs out.
    @MainActor
    private func checkAppleCredential() async {
        guard let appleSub = UserDefaults.standard.string(forKey: "palmy.appleUserId"),
              cloudUser != nil else { return }
        let state = await AppleSignIn.credentialState(userId: appleSub)
        if state == .revoked {
            await signOutLocally()
        }
    }

    /// Runs before sign-out so a live recording is saved into the OLD
    /// account's store (set by RootView → MeetingSession.stopAndSave).
    @ObservationIgnored public var prepareSignOut: (@MainActor () async -> Void)?

    /// Local-only sign-out — keeps data, stops syncing. Called on session_invalid too.
    /// Saves any in-flight recording to the old store, then rebinds to
    /// `_unclaimed` so nothing of the old account is shown or pushed.
    @MainActor
    public func signOutLocally() async {
        await prepareSignOut?()
        if revenueCatAvailable {
            _ = try? await Purchases.shared.logOut()
        }
        Keychain.setSessionToken(nil)
        UserDefaults.standard.removeObject(forKey: "palmy.appleUserId")
        Self.clearCachedUser()
        cloudUser = nil
        syncEngine = nil
        localPro = false
        usageStatus = nil
        usageFetchedAt = nil
        UserDefaults.standard.removeObject(forKey: Self.usageCacheKey)
        UserDefaults.standard.removeObject(forKey: Self.usageFetchedAtKey)
        rebindStore(accountId: AccountStore.unclaimedId)
        await rescheduleNotifications()
    }

    /// Tells the cloud to drop the session, then signs out locally.
    @MainActor
    public func signOut() async {
        var req = URLRequest(url: proxyBase.appendingPathComponent("/v1/auth/logout"))
        req.httpMethod = "POST"
        if let key = clientKey, !key.isEmpty {
            req.setValue(key, forHTTPHeaderField: "X-Palmy-Key")
        }
        req.setValue(TimeZone.current.identifier, forHTTPHeaderField: "X-Time-Zone")
        if let token = Keychain.sessionToken {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        _ = try? await URLSession.shared.data(for: req)
        await signOutLocally()
    }

    /// Deletes the account and all cloud data, signs out, then removes
    /// that account's local store dir (other accounts' stores stay).
    @MainActor
    public func deleteAccount() async throws {
        var req = URLRequest(url: proxyBase.appendingPathComponent("/v1/account"))
        req.httpMethod = "DELETE"
        if let key = clientKey, !key.isEmpty {
            req.setValue(key, forHTTPHeaderField: "X-Palmy-Key")
        }
        req.setValue(TimeZone.current.identifier, forHTTPHeaderField: "X-Time-Zone")
        if let token = Keychain.sessionToken {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let (_, res) = try await URLSession.shared.data(for: req)
        guard (res as? HTTPURLResponse)?.statusCode == 200 else {
            throw SyncError.http((res as? HTTPURLResponse)?.statusCode ?? 0)
        }
        let userId = cloudUser?.id
        await signOutLocally()
        if let userId {
            try? FileManager.default.removeItem(
                at: AccountStore.storeDir(base: base, accountId: userId))
        }
    }

    /// Foreground trigger — syncs after a short settle delay.
    @MainActor
    public func sceneBecameActive() {
        advanceSubscriptions()
        if syncEngine != nil { scheduleSync(after: 0.5) }
        runDeferredTranscription()
        let store = AccountStore.current
        let date = now()
        Task.detached { MeetingAudioTake.prune(in: store, now: date) }
    }

    #if DEBUG
    /// `-PalmyForceOfflineMeeting` — meeting rows/hints show the offline
    /// pending copy and deferred transcription stays parked (deterministic
    /// UI tests + screenshots).
    public var meetingsForcedOffline: Bool {
        ProcessInfo.processInfo.arguments.contains("-PalmyForceOfflineMeeting")
    }
    #else
    public let meetingsForcedOffline = false
    #endif

    /// Transcribes segments left in pending-audio/ (offline meetings),
    /// then re-arms the BG task while work remains. Called on launch after
    /// recovery, on connectivity restore, and on foreground.
    var canRunDeferredTranscription: Bool {
        !meetingsForcedOffline && isOnline && !meetingConnectionConstrained
    }

    @MainActor
    public func runDeferredTranscription() {
        guard canRunDeferredTranscription else { return }
        Task {
            await deferredTranscriber.run()
            scheduleTranscriptionTaskIfPending()
        }
    }

    /// An imported audio file becomes a finished meeting: the file is
    /// transcoded into a pending take marked `transcription.pending`, and
    /// the deferred transcriber picks it up exactly like an offline
    /// recording — batch STT, merge, then the summary pipeline. Shared by
    /// the setup sheet's file pick and the share extension's inbox drop.
    /// Returns the new item id.
    public func importAudioMeeting(src: URL, language: MeetingSpeechLanguage,
                                   now: Date? = nil) async throws -> UUID {
        defer {
            // The importer hands us a staged copy — never the user's file.
            if src.path.hasPrefix(FileManager.default.temporaryDirectory.path) {
                try? FileManager.default.removeItem(at: src)
            }
        }
        let now = now ?? self.now()
        let itemId = UUID()
        var take = MeetingAudioTake(id: UUID(), title: "",
                                    language: language.cloudLanguage ?? "",
                                    start: 0, end: 0, state: .pending)
        let dir = take.directory(for: itemId, in: AccountStore.current)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Transcode to the take format — the deferred path only scans .m4a,
        // and Soniox gets a clean AAC stream whatever the source was.
        let dst = dir.appendingPathComponent("0-1.m4a")
        let asset = AVURLAsset(url: src)
        guard let exporter = AVAssetExportSession(asset: asset,
                                                  presetName: AVAssetExportPresetAppleM4A)
        else { throw ProviderError.invalidResponse }
        try await exporter.export(to: dst, as: .m4a)
        // Over the 25 MB cloud cap the transcription upload would be refused
        // anyway — reject the import up front instead.
        let dstSize = (try? FileManager.default
            .attributesOfItem(atPath: dst.path)[.size] as? Int) ?? nil
        if (dstSize ?? 0) > Limits.maxFileBytes {
            try? FileManager.default.removeItem(at: dir)
            throw CaptureService.CaptureError.fileTooLarge
        }
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else {
            try? FileManager.default.removeItem(at: dir)
            throw ProviderError.invalidResponse
        }
        take.end = Int(duration.rounded(.up)) + 2
        try take.save(in: dir)

        let fileName = src.deletingPathExtension().lastPathComponent
        let item = Item(id: itemId, createdAt: now, updatedAt: now, deletedAt: nil,
                        deviceId: deviceId, source: .meeting, kind: .meeting,
                        title: fileName.isEmpty
                            ? String(localized: "Imported audio") : fileName,
                        summary: "", rawText: "", language: nil,
                        status: .captured, contentHash: nil, duplicateOf: nil)
        guard (try? repo.insert(item, attachments: [])) != nil else {
            try? FileManager.default.removeItem(at: dir)
            throw ProviderError.invalidResponse
        }
        try? repo.setFields(itemId: itemId, [
            ExtractedField(
                id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                deviceId: deviceId, itemId: itemId,
                key: "durationSeconds",
                value: String(Int(duration.rounded(.up))),
                valueType: .text, confidence: 1, origin: .user),
            ExtractedField(
                id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                deviceId: deviceId, itemId: itemId,
                key: MeetingItem.transcriptionPendingKey, value: "1:import",
                valueType: .text, confidence: 1, origin: .user),
            // The file name stands in for a title with origin .ai, so the
            // extract's real title replaces it once transcription lands.
            ExtractedField(
                id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                deviceId: deviceId, itemId: itemId,
                key: MeetingItem.editedTitleKey, value: item.title,
                valueType: .text, confidence: 1, origin: .ai),
            ExtractedField(
                id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                deviceId: deviceId, itemId: itemId,
                key: MeetingItem.speechLanguageKey, value: language.rawValue,
                valueType: .text, confidence: 1, origin: .user),
        ])
        return itemId
    }

    @MainActor
    var sampleEmailDraft: EmailDraft? {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-PalmyFakeEmailDraft") {
            return EmailDraft(subject: "Report update",
                              body: "Hi team,\n\nThe report is ready for review.\n\nBest regards,")
        }
        #endif
        return nil
    }

    @MainActor
    func reviseEmail(_ draft: EmailDraft, instruction: String, tone: EmailTone) async throws -> EmailDraft {
        #if DEBUG
        if sampleEmailDraft != nil {
            let amendment: String
            switch instruction {
            case "Add the appendix": amendment = "The appendix is also ready for review."
            case "Make it more professional": amendment = "Please share any feedback at your convenience."
            case "Confirm the Friday deadline": amendment = "Please confirm whether Friday still works."
            case "Add the final review": amendment = "We’ll include a final review before sending."
            default: amendment = instruction
            }
            let body = draft.body.hasSuffix("\n\nBest regards,")
                ? String(draft.body.dropLast("\n\nBest regards,".count)) + "\n\n" + amendment + "\n\nBest regards,"
                : draft.body + "\n\n" + amendment
            return EmailDraft(subject: draft.subject, body: body)
        }
        #endif
        return try await extraction.reviseEmail(draft, instruction: instruction, tone: tone.rawValue)
    }

    @MainActor
    func polishSpeech(_ text: String, forCapture: Bool = false,
                      deepseek: Bool = false) async throws -> String? {
        guard isOnline, !meetingConnectionConstrained else { return nil }
        return try await extraction.polishSpeech(text, forCapture: forCapture,
                                                 deepseek: deepseek)
    }

    @MainActor
    func stitchSpeech(_ window: LiveMeetingTranscript.Window) async throws -> SpeechStitchResult? {
        guard isOnline, !meetingConnectionConstrained else { return nil }
        return try await extraction.stitchSpeech(window)
    }

    /// Arm `com.palmy.app.transcribe` while pending markers exist.
    public func scheduleTranscriptionTaskIfPending() {
        let pending = (try? db.queue.read { d in
            try ExtractedField
                .filter((Column("key") == MeetingItem.transcriptionPendingKey
                         || Column("key") == MeetingItem.transcriptionGapfillKey)
                        && Column("deletedAt") == nil && Column("deviceId") == deviceId)
                .fetchCount(d)
        }) ?? 0
        guard pending > 0 else { return }
        let req = BGProcessingTaskRequest(identifier: "com.palmy.app.transcribe")
        req.requiresNetworkConnectivity = true
        try? BGTaskScheduler.shared.submit(req)
    }

    /// Auto-advance renewals + rebuild subscription reminder rows. Cheap;
    /// called on launch and foreground.
    public func advanceSubscriptions() {
        Task {
            _ = try? repo.advanceSubscriptions(now: now())
            try? repo.syncSubscriptionReminders(now: now(), deviceId: deviceId)
            await rescheduleNotifications()
        }
    }

    /// Pull-to-refresh / explicit sync: kicks a round-trip and awaits it.
    @MainActor
    public func syncNow() async {
        scheduleSync(after: 0)
        await syncTask?.value
    }

    /// Debounced sync: coalesces bursts of local saves into one round-trip.
    @MainActor
    public func scheduleSync(after delay: TimeInterval) {
        guard let engine = syncEngine else { return }
        syncTask?.cancel()
        syncTask = Task { [weak self, engine] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard !Task.isCancelled else { return }
            await MainActor.run { self?.syncing = true }
            defer { Task { await MainActor.run { self?.syncing = false } } }
            do {
                try await engine.sync()
                await MainActor.run { self?.lastSyncAt = Date() }
            } catch {
                // 429: the engine itself gates every trigger until the
                // server's Retry-After — no retry timer would help.
                // Other transient failures back off and retry once later.
                if case .rateLimited = error as? SyncError {
                    // no-op
                } else if (error as? SyncError) != .sessionInvalid {
                    let delay = await engine.retryDelay
                    Task { [weak self] in
                        try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                        await self?.scheduleSync(after: 0)
                    }
                }
            }
        }
    }

    /// Fires a debounced sync 2 s after local writes land on syncable tables.
    /// Local vector index + query cache for "Related by meaning" search.
    public private(set) var vectorIndex: VectorIndex!
    private(set) var semanticSearch: SemanticSearch? = nil

    /// Re-extract items that predate the summary/vector format — at most 20
    /// per calendar day, always in the background. The counter lives in
    /// UserDefaults so reinstalls reset it (cheap for a cap).
    public func backfillExtracts() {
        let dayKey = "palmy.backfill.day"
        let countKey = "palmy.backfill.count"
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        let today = fmt.string(from: Date())
        let defaults = UserDefaults.standard
        if defaults.string(forKey: dayKey) != today {
            defaults.set(today, forKey: dayKey)
            defaults.set(0, forKey: countKey)
        }
        let done = defaults.integer(forKey: countKey)
        let remaining = 20 - done
        guard remaining > 0 else { return }
        guard let repo, let queue else { return }
        Task { [repo, queue] in
            guard let items = try? repo.itemsNeedingBackfill(limit: remaining),
                  !items.isEmpty else { return }
            for item in items {
                try? await queue.enqueueExtract(itemId: item.id, backfill: true)
            }
            defaults.set(done + items.count, forKey: countKey)
            await queue.drain()
        }
    }

    private func startDirtyObserver() {
        guard dirtyObserver == nil else { return }
        let engine = syncEngine
        let observer = SyncDirtyObserver(
            engineApplying: { engine?.applyingWrites.isOn ?? false }) {
            [weak self] in
            Task { @MainActor in self?.scheduleSync(after: 2) }
        }
        db.queue.add(transactionObserver: observer)
        dirtyObserver = observer
    }

    // MARK: - usage + plan

    /// Server-side weekly usage (`GET /v1/usage`). Refreshed on appear,
    /// after saves and on foreground; the last value is cached for offline.
    public private(set) var usageStatus: UsageStatus?
    public private(set) var usageFetchedAt: Date?
    /// Purchase verified locally but not yet on the server (signed out).
    public private(set) var localPro = false
    /// Semantic search paused when the server 402s a query embed.
    public private(set) var semanticQuotaPaused = false

    public var isPro: Bool {
        (usageStatus?.isPro == true) || localPro
    }

    private static let usageCacheKey = "palmy.usage.cache"
    private static let usageFetchedAtKey = "palmy.usage.fetchedAt"

    /// Refer-a-friend state (`GET /v1/referral`) — needs a session.
    public private(set) var referralStatus: ReferralStatus?

    public func refreshReferral() async {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-PalmyDemoReferral") {
            referralStatus = ReferralStatus(
                code: "PALMY42X", joined: 3,
                bonus: .init(ai: 75, voiceWords: 0, voiceSeconds: 0),
                perFriend: .init(ai: 25, voiceWords: 0, voiceSeconds: 0),
                maxFriends: 10)
            return
        }
        #endif
        guard isOnline, cloudUser != nil else {
            referralStatus = nil
            return
        }
        referralStatus = try? await extraction.referral()
    }

    /// Redeems a friend's code, then refreshes referral + usage so the new
    /// bonus shows immediately. Throws ProviderError on failure.
    public func redeemReferral(code: String) async throws {
        try await extraction.redeemReferral(code: code)
        await refreshReferral()
        await refreshUsage()
    }

    public func refreshUsage() async {
        guard isOnline else { return }
        guard let status = try? await extraction.usage() else { return }
        usageStatus = status
        usageFetchedAt = Date()
        if let data = try? JSONEncoder().encode(status) {
            UserDefaults.standard.set(data, forKey: Self.usageCacheKey)
            UserDefaults.standard.set(usageFetchedAt, forKey: Self.usageFetchedAtKey)
        }
        if status.isPro {
            localPro = false
            await reconcileProFiles()
        } else if let uid = reconcileUserId {
            // Lapsed/cancelled — the next upgrade reconciles again.
            UserDefaults.standard.removeObject(forKey: Self.reconciledKey(uid))
        }
    }

    /// Re-uploads cloud-expired attachments after an upgrade to Pro. Runs
    /// once per Pro period (UserDefaults flag keyed by user id); the flag
    /// clears when a fetched plan is no longer Pro so a lapse + re-upgrade
    /// reconciles again.
    @MainActor
    private func reconcileProFiles() async {
        guard let uid = reconcileUserId, let engine = syncEngine else { return }
        let key = Self.reconciledKey(uid)
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        if (try? await engine.reuploadExpiredFiles()) != nil {
            UserDefaults.standard.set(true, forKey: key)
        }
    }

    private var reconcileUserId: String? {
        if let id = cloudUser?.id { return id }
        return storeAccountId == AccountStore.unclaimedId ? nil : storeAccountId
    }

    private static func reconciledKey(_ userId: String) -> String {
        "palmy.filesReconciled.\(userId)"
    }

    /// Voice meters are reported by the app after each dictation take.
    public func reportVoiceUsage(words: Int, seconds: Int) {
        let userID = cloudUser?.id
        Task {
            var remaining = seconds
            var first = true
            repeat {
                guard cloudUser?.id == userID else { return }
                let batch = min(600, max(0, remaining))
                await extraction.reportVoice(words: first ? words : 0, seconds: batch)
                first = false
                remaining -= batch
            } while remaining > 0
            await refreshUsage()
        }
    }

    /// After a RevenueCat purchase/restore or an entitlement update: ask
    /// the Worker to pull the subscriber (POST /v1/plan/refresh), then
    /// refresh the meters and retry anything parked on the quota.
    @MainActor
    public func planUpdated() async {
        if cloudUser != nil {
            _ = try? await extraction.refreshPlan()
        }
        // The entitlement is verified by RevenueCat locally — reflect Pro
        // even before (or without) server-side confirmation.
        localPro = true
        await refreshUsage()
        await reconcileProFiles()
        try? await queue.retryQuotaJobs()
        await queue.drain()
    }

    /// Public RevenueCat iOS SDK key from Config/Base.xcconfig →
    /// Info.plist. Empty means purchases are off for this build.
    public var revenueCatAvailable: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-PalmyDisablePurchases") { return false }
        #endif
        return !revenueCatKey.isEmpty
    }
    /// RevenueCat entitlement id ("Pro" in the wizard — matched
    /// case-insensitively when reading customerInfo).
    @ObservationIgnored public var rcEntitlement: String {
        (Bundle.main.object(forInfoDictionaryKey: "PalmyRcEntitlement") as? String ?? "pro")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    @ObservationIgnored private var revenueCatKey: String {
        (Bundle.main.object(forInfoDictionaryKey: "PalmyRevenueCatKey") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var purchasesConfigured = false
    /// Configure the SDK once at launch when a key exists.
    public func configurePurchases() {
        guard revenueCatAvailable, !purchasesConfigured else { return }
        Purchases.configure(withAPIKey: revenueCatKey)
        purchasesConfigured = true
        // A purchase that already completed shows up in customerInfo —
        // reflect it locally even before the server confirms.
        Task { [weak self] in
            guard let self,
                  let info = try? await Purchases.shared.customerInfo(),
                  info.entitlements.all.first(where: {
                      $0.key.lowercased() == self.rcEntitlement.lowercased()
                  })?.value.isActive == true else { return }
            await MainActor.run { self.localPro = true }
            await self.refreshUsage()
        }
    }

    /// Resolves an attachment to a local file URL, downloading lazily when
    /// the binary only exists in the cloud. Used by the viewers. Throws when
    /// the file can't be fetched (signed out, offline, missing remotely).
    public func attachmentFileURL(_ a: Attachment,
                                  progress: (@Sendable (Int64) -> Void)? = nil) async throws -> URL {
        let url = a.fileURL(filesDir: filesDir)
        if FileManager.default.fileExists(atPath: url.path) { return url }
        guard let engine = syncEngine else { throw SyncError.sessionInvalid }
        return try await engine.downloadFile(for: a, progress: progress)
    }

    /// Earliest cloud-expiry date across attachments, when the Free plan's
    /// 7-day retention applies. Nil when Pro, signed out, or nothing expires.
    public func cloudExpiryDate(for attachments: [Attachment]) async -> Date? {
        guard !isPro, syncEngine != nil else { return nil }
        let keys = attachments.map { $0.remoteKey ?? $0.id.uuidString }
        guard !keys.isEmpty else { return nil }
        let statuses = try? await cloudTransport.fileStatuses(ids: keys)
        let fmt = ISO8601DateFormatter()
        return statuses?.values
            .filter { $0.state == "expiring" }
            .compactMap { $0.expiresAt.flatMap(fmt.date(from:)) }
            .min()
    }
}

/// Watches the syncable tables; the engine's own pulled writes also touch
/// them, so the engine stamps syncMeta there to avoid echo storms.
private final class SyncDirtyObserver: TransactionObserver {
    let onChange: @Sendable () -> Void
    /// True while the engine commits pull-apply/purge writes — those are
    /// the cloud's own data, not fresh local dirt, so they don't retrigger.
    let engineApplying: @Sendable () -> Bool
    init(engineApplying: @escaping @Sendable () -> Bool,
         onChange: @escaping @Sendable () -> Void) {
        self.engineApplying = engineApplying
        self.onChange = onChange
    }
    private var touched = false

    func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool {
        SyncEngine.syncableTables.contains(eventKind.tableName)
    }
    func databaseDidChange(with event: DatabaseEvent) { touched = true }
    func databaseDidCommit(_ db: GRDB.Database) {
        if touched { touched = false; if !engineApplying() { onChange() } }
    }
    func databaseDidRollback(_ db: GRDB.Database) { touched = false }
}
