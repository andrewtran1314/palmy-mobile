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

        // Bind to the cached user's store when a session exists, else the
        // unclaimed store — the signed-in user's data is never bound for
        // anyone else.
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

        capture = CaptureService(repo: repo, ocr: ocr, queue: queue,
                                 deviceId: deviceId, filesDir: files)
        let repoRef = repo
        notifications = NotificationAdapter(
            center: SystemNotificationCenter(),
            context: { r in
                // Renewal reminders anchor on "sub:<uuid>"; bills/plain
                // reminders may carry a linked item.
                if let key = r.anchorFieldKey, key.hasPrefix("sub:"),
                   let subId = UUID(uuidString: String(key.dropFirst(4))),
                   let sub = (try? repoRef.subscriptions())?
                       .first(where: { $0.id == subId }) {
                    return ReminderContext(subscription: sub)
                }
                if let itemId = r.itemId, let item = try? repoRef.item(id: itemId) {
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
            store: dir, deviceId: deviceId, localeId: { AppPrefs.dictationLocale })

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

    /// All live reminders, for NotificationAdapter.apply.
    public func reminders() async -> [Reminder] {
        (try? await db.queue.read { d in
            try Reminder.filter(Column("deletedAt") == nil).fetchAll(d)
        }) ?? []
    }

    public func rescheduleNotifications() async {
        await notifications.apply(reminders: await reminders())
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
        // -PalmySignOut: drop any cached session so the gate shows —
        // a previous launch may have left a token + cached user behind.
        if ProcessInfo.processInfo.arguments.contains("-PalmySignOut") {
            Keychain.setSessionToken(nil)
            Self.clearCachedUser()
            cloudUser = nil
        }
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
        guard Keychain.sessionToken != nil else { return }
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
        if let token = Keychain.sessionToken {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let (data, res) = try? await URLSession.shared.data(for: req),
           (res as? HTTPURLResponse)?.statusCode == 200,
           let me = try? JSONDecoder().decode(MeReply.self, from: data) {
            let user = CloudUser(id: me.user.id, email: me.user.email,
                                 name: me.user.name)
            cloudUser = user
            Self.cacheUser(user)
            if revenueCatAvailable {
                _ = try? await Purchases.shared.logIn(me.user.id)
            }
        }
        if cloudUser == nil { cloudUser = Self.cachedUser() }
        if let user = cloudUser {
            activateStore(for: user.id)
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
        let clientID = Bundle.main.object(forInfoDictionaryKey: "PalmyGoogleClientID") as? String ?? ""
        let result = try await GoogleSignIn.signIn(clientID: clientID,
                                                   proxyURL: proxyBase,
                                                   clientKey: clientKey,
                                                   deviceID: deviceId)
        await acceptSession(token: result.sessionToken, userId: result.userId,
                            email: result.email, name: result.name)
    }

    /// Shared session finish for every provider.
    @MainActor
    private func acceptSession(token: String, userId: String,
                               email: String, name: String?) async {
        Keychain.setSessionToken(token)
        let user = CloudUser(id: userId, email: email, name: name)
        Self.cacheUser(user)
        cloudUser = user
        activateStore(for: userId)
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
        case server(String)
        public var errorDescription: String? {
            switch self {
            case .appleCancelled: return nil
            case .server(let code):
                switch code {
                case "invalid_credentials": return String(localized: "Wrong email or password.")
                case "email_in_use": return String(localized: "An account already uses this email — sign in instead.")
                case "invalid_email": return String(localized: "That doesn't look like an email address.")
                case "password_too_short": return String(localized: "Password needs at least 8 characters.")
                case "password_too_common": return String(localized: "That password is too common — pick something less guessable.")
                case "rate_limited": return String(localized: "Too many attempts — try again a bit later.")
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
        UserDefaults.standard.set(userId, forKey: "palmy.appleUserId")
        await acceptSession(token: token, userId: userId, email: email, name: name)
    }

    private struct PasswordReply: Decodable {
        struct User: Decodable { let id: String; let email: String; let name: String? }
        let sessionToken: String
        let user: User
    }

    /// POST /v1/auth/password/{signup,login} — same session shape as OAuth.
    @MainActor
    private func passwordCall(_ path: String, email: String,
                              password: String, name: String?) async throws {
        var req = URLRequest(url: proxyBase.appendingPathComponent(path))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(TimeZone.current.identifier, forHTTPHeaderField: "X-Time-Zone")
        if let key = clientKey, !key.isEmpty {
            req.setValue(key, forHTTPHeaderField: "X-Palmy-Key")
        }
        var body: [String: String] = ["email": email, "password": password, "deviceId": deviceId]
        if let name { body["name"] = name }
        req.httpBody = try JSONEncoder().encode(body)
        let (data, res) = try await URLSession.shared.data(for: req)
        guard let http = res as? HTTPURLResponse, http.statusCode == 200,
              let auth = try? JSONDecoder().decode(PasswordReply.self, from: data)
        else {
            let code = ((try? JSONDecoder().decode([String: String].self, from: data))?["error"]) ?? "bad_auth_response"
            throw SignInError.server(code)
        }
        await acceptSession(token: auth.sessionToken, userId: auth.user.id,
                      email: auth.user.email, name: auth.user.name)
    }

    public struct EmailCheck: Sendable, Hashable {
        public var exists: Bool
        public var hasPassword: Bool
        public var providers: [String]
    }

    /// POST /v1/auth/email/check — identifier-first step: does this email
    /// already have an account, and how does it sign in.
    @MainActor
    public func checkEmail(_ email: String) async throws -> EmailCheck {
        var req = URLRequest(url: proxyBase.appendingPathComponent("/v1/auth/email/check"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let key = clientKey, !key.isEmpty {
            req.setValue(key, forHTTPHeaderField: "X-Palmy-Key")
        }
        req.httpBody = try JSONEncoder().encode(["email": email])
        let (data, res) = try await URLSession.shared.data(for: req)
        struct Reply: Decodable {
            let exists: Bool
            let hasPassword: Bool
            let providers: [String]
        }
        guard let http = res as? HTTPURLResponse, http.statusCode == 200,
              let r = try? JSONDecoder().decode(Reply.self, from: data)
        else {
            let code = ((try? JSONDecoder().decode([String: String].self, from: data))?["error"]) ?? "bad_auth_response"
            throw SignInError.server(code)
        }
        return EmailCheck(exists: r.exists, hasPassword: r.hasPassword,
                          providers: r.providers)
    }

    @MainActor
    public func signInWithPassword(email: String, password: String) async throws {
        try await passwordCall("/v1/auth/password/login", email: email,
                               password: password, name: nil)
    }

    @MainActor
    public func signUpWithPassword(email: String, password: String,
                                   name: String?) async throws {
        try await passwordCall("/v1/auth/password/signup", email: email,
                               password: password, name: name)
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
    @MainActor
    public func runDeferredTranscription() {
        guard isOnline, !meetingConnectionConstrained, !meetingsForcedOffline else { return }
        Task {
            await deferredTranscriber.run()
            scheduleTranscriptionTaskIfPending()
        }
    }

    @MainActor
    func polishSpeech(_ text: String, forCapture: Bool = false) async throws -> String? {
        guard isOnline, !meetingConnectionConstrained else { return nil }
        return try await extraction.polishSpeech(text, forCapture: forCapture)
    }

    /// Arm `com.palmy.app.transcribe` while pending markers exist — the
    /// BG request needs the network, so offline meetings get finished
    /// without burning battery on retries.
    public func scheduleTranscriptionTaskIfPending() {
        let pending = (try? db.queue.read { d in
            try ExtractedField
                .filter(Column("key") == MeetingItem.transcriptionPendingKey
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
            let changed = (try? repo.advanceSubscriptions(now: now())) ?? false
            try? repo.syncSubscriptionReminders(now: now(), deviceId: deviceId)
            if changed { await rescheduleNotifications() }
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
        Task {
            await extraction.reportVoice(words: words, seconds: seconds)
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
    public var revenueCatAvailable: Bool { !revenueCatKey.isEmpty }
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
