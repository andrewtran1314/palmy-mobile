import SwiftUI
import UIKit
import UserNotifications
import GRDB
import PalmyCore

/// App shell: tab bar (Home | Library | Notetaker) + floating mic + account drawer.
struct RootView: View {
    /// Screens pushed from the bell or the account drawer.
    enum PushedScreen: String, Hashable { case reminders, settings, account, subscriptions, paywall, referral }

    @Environment(AppEnvironment.self) private var env
    @Environment(\.scenePhase) private var scenePhase
    /// Bottom tab selection, persisted across sessions.
    @SceneStorage("palmy.tab") private var tabRaw = PalmyTab.home.rawValue
    private var tab: PalmyTab {
        get { PalmyTab(rawValue: tabRaw) ?? .home }
        nonmutating set {
            tabRaw = newValue.rawValue
            if newValue != .library { libraryVM?.resetSearch() }
        }
    }
    @State private var pushedScreen: PushedScreen?
    @State private var drawerOpen = false
    @State private var viewModel: DrawerViewModel?
    @State private var todayVM: TodayViewModel?
    @State private var coordinator: CaptureCoordinator?
    @State private var detailItemId: UUID?
    /// The open capture session (nil = sheet closed).
    @State private var sessionEntry: CaptureSessionView.Entry?
    /// Hold-to-talk: the live take owned here so the sheet can never kill it.
    /// Post-save toast state.
    @State private var savedToast: CaptureCoordinator.SavedResult?
    @State private var askRequest: AskRequest?
    @State private var showDictate = false
    @State private var remindersVM: RemindersViewModel?
    @State private var focusedReminder: Reminder?
    @State private var focusedSubscriptionId: UUID?
    @State private var notificationDestination: NotificationDelegate.Destination?
    @State private var libraryVM: LibraryViewModel?
    @State private var showShareSheet = false
    @State private var keyboardVisible = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("palmy.onboarded") private var onboarded = false
    @State private var showOnboarding = false
    @State private var onboardingStep = 0
    @State private var preparedStoreGeneration: Int?
    /// Debug args + AttachmentImageMigration run once per launch, not
    /// per store rebind.
    @State private var didRunLaunchTasks = false
    /// App-level meeting recording owner — the pill + cover live here so a
    /// minimized recording keeps running across tabs and pushed screens.
    @State private var meetingSession = MeetingSession()

    /// DEBUG: screenshot/UITest launches pass -PalmyNoOnboarding or
    /// -PalmyNoAuthGate; unit tests carry XCTestConfigurationFilePath.
    /// Release always gates.
    static func authGateSkipped() -> Bool {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        // UI tests run under XCTest but still need the real gate.
        if args.contains("-PalmyForceAuthGate") { return false }
        return args.contains("-PalmyNoAuthGate")
            || args.contains("-PalmyNoOnboarding")
            || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        #else
        return false
        #endif
    }

    private var shell: some View {
        ZStack(alignment: .leading) {
            // section content
            NavigationStack {
                ZStack(alignment: .bottom) {
                    PalmyTheme.bg.ignoresSafeArea()
                    tabContent
                    if tab != .notetaker && !librarySelecting { bottomChrome }

                    if meetingSession.active && !meetingSession.presented && !dockHidden && !librarySelecting {
                        if let rec = meetingSession.recorder {
                            RecordingPill(recorder: rec) {
                                meetingSession.presented = true
                            }
                            .padding(.bottom, overlayBottomPad)
                            .transition(reduceMotion
                                        ? .opacity
                                        : .opacity.combined(with: .move(edge: .bottom)))
                        }
                    }

                    if let toast = savedToast, !dockHidden && !librarySelecting {
                        SaveToast(result: toast,
                                  onEdit: {
                                      savedToast = nil
                                      detailItemId = toast.itemId
                                  },
                                  onUndo: {
                                      savedToast = nil
                                      Task { await coordinator?.undo(toast) }
                                  },
                                  onHide: { savedToast = nil })
                            .padding(.bottom, overlayBottomPad)
                            .transition(reduceMotion
                                        ? .opacity
                                        : .opacity.combined(with: .move(edge: .bottom)))
                    }

                }
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(item: $detailItemId) { id in
                    if let item = todayVM?.items.first(where: { $0.id == id })
                        ?? (try? env.repo.item(id: id)) ?? nil {
                        ItemRouter.destination(for: item, env: env)
                    }
                }
                .navigationDestination(item: $pushedScreen) { screen in
                    switch screen {
                    case .reminders:
                        if let vm = remindersVM {
                            RemindersView(viewModel: vm,
                                          onBack: { pushedScreen = nil },
                                          onOpenItem: { detailItemId = $0.id },
                                          focusedReminder: focusedReminder)
                        }
                    case .settings:
                        SettingsView(viewModel: settingsViewModel(),
                                     onBack: { pushedScreen = nil })
                    case .account:
                        AccountView(onBack: { pushedScreen = nil },
                                     onUpgrade: { pushedScreen = .paywall })
                    case .subscriptions:
                        SubscriptionsView(onBack: { pushedScreen = nil },
                                          focusId: focusedSubscriptionId)
                    case .paywall:
                        PaywallView(onBack: { pushedScreen = nil })
                    case .referral:
                        ReferralView(onBack: { pushedScreen = nil })
                    }
                }
            }
            // Store rebind: remount every tab against the new db — views
            // and their view models must never show another account.
            .id(env.storeGeneration)
            .offset(x: drawerOpen ? 24 : 0)

            if drawerOpen {
                PalmyTheme.fg.opacity(0.3).ignoresSafeArea()
                    .onTapGesture { closeDrawer() }
                    .transition(.opacity)
            }

            if drawerOpen {
                DrawerView(readsToday: viewModel?.readsToday ?? 0,
                           dailyCap: viewModel?.dailyCap ?? 50) { screen in
                    closeDrawer()
                    pushedScreen = screen
                }
                .transition(.move(edge: .leading))
                .gesture(
                    DragGesture().onEnded { v in
                        if v.translation.width < -40 { closeDrawer() }
                    }
                )
            }
        }
        .animation(PalmyTheme.spring, value: drawerOpen)
        .animation(.easeOut(duration: 0.2), value: dockHidden)
        .gesture(edgeDrag)
    }

    var body: some View {
        ZStack {
            PalmyTheme.bg.ignoresSafeArea()
            if showOnboarding {
                OnboardingView(step: onboardingStep) {
                    onboarded = true
                    showOnboarding = false
                }
                .transition(.opacity)
            } else if gateShown {
                if env.cloudUser == nil { AccountGateView() } else { gateSuccessView }
            } else if let updateURL = requiredUpdateURL {
                RequiredUpdateView(url: updateURL)
            } else if !shellBlocked {
                shell
            }
        }
        .animation(.easeOut(duration: 0.25), value: showOnboarding)
        .task(id: "\(scenePhase)-\(env.isOnline)") {
            guard scenePhase == .active else { return }
            await env.refreshAppConfiguration()
            guard env.isOnline else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(120)) } catch { break }
                await env.refreshAppConfiguration()
            }
        }
        .onReceive(NotificationCenter.default.publisher(
            for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(
            for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardVisible = false
        }
        .onReceive(NotificationCenter.default.publisher(
            for: .palmyOpenCapture)) { _ in
            CaptureLaunchRequest.openCapture = false
            guard requiredUpdateURL == nil else { return }
            sessionEntry = .idle
        }
        .onReceive(NotificationCenter.default.publisher(
            for: .palmyOpenDictate)) { _ in
            DictateLaunchRequest.openDictate = false
            guard requiredUpdateURL == nil else { return }
            showDictate = true
        }
        .animation(.easeOut(duration: 0.2), value: savedToast != nil)
        .environment(meetingSession)
        .meetingInactivityAlert(meetingSession.presented ? nil : meetingSession.recorder)
        .onChange(of: scenePhase) { _, phase in
            if phase == .background, let rec = meetingSession.recorder, rec.awaitingInactivityResponse {
                meetingSession.updateInactivityNotification(recordingId: rec.recordingId, pending: true)
            }
        }
        .onAppear { meetingSession.env = env }
        .fullScreenCover(isPresented: Binding(
            get: { !shellBlocked && meetingSession.presented && meetingSession.recorder != nil },
            set: { meetingSession.presented = $0 })) {
            if let rec = meetingSession.recorder {
                RecordingView(recorder: rec, title: meetingSession.title, meetingSession: meetingSession, onMinimize: {
                    meetingSession.presented = false
                }, onDiscard: { meetingSession.discard(rec) })
            }
        }
        .fullScreenCover(item: Binding(
            get: { shellBlocked ? nil : askRequest },
            set: { askRequest = $0 })) { request in
            AskPalmyView(contextMessage: request.context,
                         initialQuestion: request.question,
                         fakeQuestion: request.fakeQuestion)
                .environment(meetingSession)
        }
        .sheet(isPresented: Binding(
            get: { !shellBlocked && sessionEntry != nil },
            set: { if !$0 { sessionEntry = nil } })) {
            if let entry = sessionEntry {
                CaptureSessionView(
                    entry: entry,
                    coordinator: coordinator,
                    onSaved: { result in
                        savedToast = result
                        sessionEntry = nil
                    },
                    onDismiss: {})
                .presentationDetents([.medium, .large])
                .presentationBackground(PalmyTheme.bg)
                .presentationDragIndicator(.visible)
            }
        }
        .sheet(isPresented: Binding(
            get: { !shellBlocked && showDictate },
            set: { showDictate = $0 })) {
            DictateView(vm: DictateViewModel(env: env,
                                             coordinator: coordinator
                                                ?? CaptureCoordinator(env: env))) {
                showDictate = false
            }
            .presentationDetents([.medium, .large])
            .presentationBackground(PalmyTheme.bg)
            .presentationDragIndicator(.visible)
        }
        #if DEBUG
        .onChange(of: showShareSheet) { _, on in
            if on {
                Task { await ActivityPresenter.present(items: ["Test note for Palmy"]) }
                showShareSheet = false
            }
        }
        #endif
        // Re-runs on every store rebind (sign-in/out): all view models
        // are rebuilt against the new store, never reused across accounts.
        .task(id: env.storeGeneration) {
            let generation = env.storeGeneration
            #if DEBUG
            if env.cloudUser != nil && ProcessInfo.processInfo.arguments.contains("-PalmyStubSignIn") {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, generation == env.storeGeneration else { return }
            }
            #endif
            if !didRunLaunchTasks { MeetingActivity.discardAll() }
            let vm = DrawerViewModel(queue: env.queue)
            viewModel = vm
            let tvm = TodayViewModel(db: env.db, repo: env.repo, queue: env.queue,
                                     now: env.now, isOnline: { env.isOnline },
                                     filesDir: env.filesDir)
            let coord = CaptureCoordinator(env: env)
            coord.onDroppedIn = { id in
                withAnimation(PalmyTheme.spring) { tvm.droppedInItemId = id }
            }
            todayVM = tvm
            coordinator = coord
            tvm.start()
            let rvm = RemindersViewModel(db: env.db, deviceId: env.deviceId, now: env.now)
            remindersVM = rvm
            rvm.start()
            let lvm = LibraryViewModel(db: env.db, now: env.now,
                                       filesDir: env.filesDir,
                                       semantic: env.semanticSearch)
            libraryVM = lvm
            lvm.start()
            preparedStoreGeneration = generation
            await vm.refresh()
            guard !Task.isCancelled, generation == env.storeGeneration else { return }
            // Meetings orphaned by a killed app: re-read empty summaries,
            // then finalize any pending-audio left mid-recording.
            try? await env.queue.requeueOrphanedMeetingSummaries()
            await MeetingSession.recoverPendingMeetings(
                env: env, excluding: meetingSession.recorder?.meetingId)
            // Then anything still marked transcription.pending.
            await env.deferredTranscriber.run()
            env.scheduleTranscriptionTaskIfPending()
            await env.queue.drain()
            if !didRunLaunchTasks {
                didRunLaunchTasks = true
                #if DEBUG
                applyDebugArgs()
                #endif
                // Once per install, off the main actor: shrink old image
                // attachments in place and give them thumbnails.
                Task.detached { _ = await AttachmentImageMigration.run(db: env.db, filesDir: env.filesDir) }
            }
        }
        .onChange(of: env.cloudUser?.id) { _, _ in
            // Account switch: close every surface and land on Home root —
            // nothing from the previous session stays on screen.
            drawerOpen = false
            pushedScreen = nil
            sessionEntry = nil
            askRequest = nil
            showDictate = false
            detailItemId = nil
            savedToast = nil
            tabRaw = PalmyTab.home.rawValue
            if env.cloudUser != nil {
                // Shares dropped while signed out land in this account.
                NotificationCenter.default.post(name: .palmyIngestInbox, object: nil)
            }
        }
        .onAppear {
            env.prepareSignOut = { [meetingSession] in
                await meetingSession.stopAndSave()
            }
            // Notification taps deep-link into the pushed screen.
            NotificationDelegate.shared.onOpen = { destination in notificationDestination = destination }
            NotificationDelegate.shared.onMeetingInactivity = { id, keepRecording in
                guard let rec = meetingSession.recorder, rec.recordingId == id,
                      rec.awaitingInactivityResponse else { return }
                if keepRecording {
                    rec.keepRecordingAfterInactivity()
                } else {
                    meetingSession.presented = true
                }
            }
            _ = NotificationCenter.default.addObserver(
                forName: .palmyOpenPaywall, object: nil, queue: .main) { _ in
                    pushedScreen = .paywall
                }
            let args = ProcessInfo.processInfo.arguments
            #if DEBUG
            // `-PalmyMinimizeMeeting` hides the recording screen ~4 s after
            // it appears so the pill / list row can be screenshotted.
            if args.contains("-PalmyFrameAudit") {
                FrameGapMonitor.shared.start()
            }
            if args.contains("-PalmyMinimizeMeeting") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                    meetingSession.presented = false
                }
            }
            // `-PalmyMinimizeCycles` toggles the recording screen off/on
            // three times to exercise deferred↔live transcript continuity.
            if args.contains("-PalmyMinimizeCycles") {
                for (delay, show) in [(4.0,false),(12.0,true),(16.0,false),(24.0,true),(28.0,false),(36.0,true)] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                        meetingSession.presented = show
                    }
                }
            }
            #endif
            if args.contains("-PalmyOpenDrawer") {
                drawerOpen = true
            }
            if args.contains("-PalmyDictate") {
                showDictate = true
            }
            // "Open Capture on launch" setting + the Action Button intent.
            if requiredUpdateURL == nil, AppPrefs.openCaptureOnLaunch || CaptureLaunchRequest.openCapture {
                CaptureLaunchRequest.openCapture = false
                sessionEntry = .idle
            }
            if requiredUpdateURL == nil, DictateLaunchRequest.openDictate {
                DictateLaunchRequest.openDictate = false
                showDictate = true
            }
            #if DEBUG
            if args.contains("-PalmyForceAuthGate") { onboarded = true }
            if args.contains("-PalmyResetOnboarding") { onboarded = false }
            let obArg = args.first { $0.hasPrefix("-PalmyOnboardingStep") }
            let obStep = obArg.flatMap { Int($0.dropFirst("-PalmyOnboardingStep".count)) }
            if let obStep {
                onboardingStep = obStep
                showOnboarding = true
            } else if let step = palmyOnboardingArg(args) {
                onboardingStep = step
                showOnboarding = true
            } else if !onboarded, !args.contains("-PalmyNoOnboarding") {
                showOnboarding = true
            }
            #else
            if !onboarded { showOnboarding = true }
            #endif
        }
        .onChange(of: notificationDestination) { _, _ in openNotificationDestination() }
        .onChange(of: shellBlocked) { _, blocked in if !blocked { openNotificationDestination() } }
        .onChange(of: remindersVM != nil) { _, ready in
            if ready {
                openNotificationDestination()
                Task { await NotificationDelegate.shared.flushPendingAct() }
                #if DEBUG
                // `-PalmyNotiTap`: replay a notification tap against a plain
                // reminder (no linked item) — exercises the `.reminders`
                // deep-link that a real reminder tap produces.
                if ProcessInfo.processInfo.arguments.contains("-PalmyNotiTap") {
                    Task {
                        for _ in 0..<40 where remindersVM == nil {
                            try? await Task.sleep(nanoseconds: 100_000_000)
                        }
                        let now = env.now()
                        let r = Reminder(id: UUID(), createdAt: now, updatedAt: now,
                                         deletedAt: nil, deviceId: env.deviceId,
                                         itemId: nil, title: "Debug reminder",
                                         anchorFieldKey: nil, offsetSeconds: nil,
                                         fireAt: now.addingTimeInterval(3600),
                                         timeZoneId: TimeZone.current.identifier,
                                         origin: .user, state: .scheduled,
                                         notificationId: nil)
                        try? env.repo.saveReminder(r)
                        await NotificationDelegate.shared.act(
                            UNNotificationDefaultActionIdentifier,
                            reminderId: r.id, subId: nil, fireAt: r.fireAt,
                            category: "reminder")
                    }
                }
                #endif
            }
        }
        .onChange(of: pushedScreen) { _, screen in
            if screen != .reminders { focusedReminder = nil }
            if screen != .subscriptions { focusedSubscriptionId = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: .palmyOpenNotetaker)) { notice in
            tab = .notetaker
            if let target = notice.object as? MeetingActivityRoute {
                if let recordingId = target.recordingId,
                   recordingId == meetingSession.recorder?.recordingId {
                    meetingSession.presented = true
                } else if let id = target.itemId {
                    meetingSession.presented = false
                    notificationDestination = .item(id)
                }
            }
        }
    }

    private func openNotificationDestination() {
        guard !shellBlocked, remindersVM != nil, let notificationDestination else { return }
        NotiTrace.mark("open:\(notificationDestination)")
        self.notificationDestination = nil
        switch notificationDestination {
        case .item(let id):
            if let item = try? env.repo.item(id: id), item.deletedAt == nil { detailItemId = id }
        case .subscriptions:
            pushedScreen = .subscriptions
        case .reminders(let id):
            focusedReminder = try? env.repo.reminder(id: id)
            pushedScreen = .reminders
        }
        NotiTrace.mark("open:done")
        // The destination view presents after this — "settled" only lands
        // if SwiftUI finishes the presentation without killing the app.
        NotiTrace.markSettled()
    }

    private var gateShown: Bool {
        guard !Self.authGateSkipped(), onboarded else { return false }
        return env.cloudUser == nil || preparedStoreGeneration != env.storeGeneration
            || todayVM?.hasLoadedSnapshot != true
    }

    private var shellBlocked: Bool {
        gateShown || showOnboarding || (!onboarded && !Self.authGateSkipped()) || requiredUpdateURL != nil
    }

    private var requiredUpdateURL: URL? {
        guard !meetingSession.active, sessionEntry == nil, !showDictate, askRequest == nil else { return nil }
        return env.confirmedAppConfiguration?.requiredUpdate(
            current: env.appVersion, freshlyFetched: true, online: env.isOnline)
    }

    private var gateSuccessView: some View {
        VStack(spacing: 0) {
            Spacer()
            PalmyMascot(state: .happy, size: 96)
            Text("You're in")
                .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 26))
                .foregroundStyle(PalmyTheme.fg)
                .padding(.top, PalmyTheme.Spacing.lg)
            Text("Getting your things ready…")
                .font(PalmyFont.body)
                .foregroundStyle(PalmyTheme.fgMuted)
                .padding(.top, 6)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PalmyTheme.bg.ignoresSafeArea())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("authSuccess")
    }

    private func palmyOnboardingArg(_ args: [String]) -> Int? {
        guard let i = args.firstIndex(of: "-PalmyOnboarding"),
              args.indices.contains(i + 1) else { return nil }
        return Int(args[i + 1])
    }

    /// Bottom chrome: one row 8pt above the safe area — the tab capsule on
    /// the left, the round mic action button at its right end (visible on all
    /// tabs). The whole row animates out with the keyboard (dockHidden).
    private var bottomChrome: some View {
        PalmyTabBar(tab: Binding(get: { tab }, set: { tab = $0 })) {
            sessionEntry = .idle
        }
        .padding(.horizontal, PalmyTheme.Spacing.md)
        .padding(.bottom, 8)
        .opacity(dockHidden ? 0 : 1)
        .offset(y: dockHidden ? 20 : 0)
        .allowsHitTesting(!dockHidden)
    }

    /// The paste chip and the save toast sit centered 8pt above the row.
    private var overlayBottomPad: CGFloat {
        // 8 below the row + 60 row + 8 gap
        8 + 60 + 8
    }

    @ViewBuilder private var tabContent: some View {
        if let tvm = todayVM, let lvm = libraryVM, let rvm = remindersVM {
            // All three tabs stay mounted (state + sheets survive a switch);
            // the inactive ones are invisible and untappable.
            ZStack {
                HomeView(todayVM: tvm,
                         remindersVM: rvm,
                         onMenu: { openDrawer() },
                         onSearch: {
                             tab = .library
                             lvm.focusSearch = true
                         },
                         onBell: { pushedScreen = .reminders },
                         onAskContext: { askRequest = AskRequest(context: $0) },
                         onOpenItem: { detailItemId = $0.id },
                         onOpenReminder: {
                             focusedReminder = $0
                             pushedScreen = .reminders
                         },
                         onOpenSubscription: {
                             focusedSubscriptionId = $0
                             pushedScreen = .subscriptions
                         },
                         onSeeAll: { tab = .library })
                    .opacity(tab == .home ? 1 : 0)
                    .allowsHitTesting(tab == .home)
                    .accessibilityHidden(tab != .home)
                LibraryView(viewModel: lvm,
                            overdue: rvm.overdue.count,
                            onMenu: { openDrawer() },
                            onBell: { pushedScreen = .reminders },
                            onOpenItem: { detailItemId = $0.id },
                            onNewNote: { sessionEntry = .type },
                            onAsk: { askRequest = AskRequest(question: $0) },
                            onUpgrade: { pushedScreen = .paywall })
                    .opacity(tab == .library ? 1 : 0)
                    .allowsHitTesting(tab == .library)
                    .accessibilityHidden(tab != .library)
                NotetakerView(overdue: rvm.overdue.count,
                              showsMeetingAction: !dockHidden,
                              onMenu: { openDrawer() },
                              onBell: { pushedScreen = .reminders })
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        if tab == .notetaker && !dockHidden { bottomChrome }
                    }
                    .opacity(tab == .notetaker ? 1 : 0)
                    .allowsHitTesting(tab == .notetaker)
                    .accessibilityHidden(tab != .notetaker)
            }
        }
    }

    private struct AskRequest: Identifiable {
        let id = UUID()
        var context: String?
        var question: String?
        var fakeQuestion: String?
    }

    private static func fakeAskQuestion() -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-PalmyFakeAsk"), args.indices.contains(i + 1) else { return nil }
        return args[i + 1]
    }

    private var edgeDrag: some Gesture {
        DragGesture(minimumDistance: 16)
            .onEnded { v in
                if !drawerOpen, v.startLocation.x < 24, v.translation.width > 40 {
                    openDrawer()
                }
            }
    }

    /// Dock gets out of the way only while the keyboard is up — a search field
    /// that stays focused after the keyboard is dismissed must not strand the
    /// user without the tab bar.
    private var dockHidden: Bool {
        keyboardVisible
    }

    private var librarySelecting: Bool { tab == .library && libraryVM?.selecting == true }

    private func openDrawer() {
        drawerOpen = true
        Task { await viewModel?.refresh() }
    }

    private func closeDrawer() { drawerOpen = false }

    private func settingsViewModel() -> SettingsViewModel {
        let vm = SettingsViewModel(repo: env.repo, filesDir: env.filesDir,
                                   notifications: env.notifications)
        vm.onDeleteAll = { Task { await env.signOutLocally() } }
        return vm
    }

    #if DEBUG
    /// Screenshot/debug launch args: -PalmyOpenItem <title>, -PalmyOpenCapture, -PalmyOpenType, -PalmyOpenVoice.
    private func applyDebugArgs() {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-PalmyOpenCapture") { sessionEntry = .idle }
        if args.contains("-PalmyOpenType") { sessionEntry = .type }
        if args.contains("-PalmyShareTest") { showShareSheet = true }
        if args.contains("-PalmyOpenVoice") { sessionEntry = .listen }
        if args.contains("-PalmyOpenDictate") { showDictate = true }
        if let image = ProcessInfo.processInfo.environment["PALMY_GPS_PHOTO_FIXTURE"].flatMap({ Data(base64Encoded: $0) }) {
            sessionEntry = .attached(images: [image], pdfs: [], source: .photo)
        }
        if args.contains("-PalmySessionPhoto") || args.contains("-PalmySessionFiles") {
            let count = args.contains("-PalmySessionFiles") ? 2 : 1
            let colors: [UIColor] = [.systemOrange, .systemTeal]
            let images = (0..<count).compactMap { i in
                UIGraphicsImageRenderer(size: CGSize(width: 600, height: 400))
                    .image { ctx in
                        colors[i % colors.count].setFill()
                        ctx.fill(CGRect(x: 0, y: 0, width: 600, height: 400))
                    }.jpegData(compressionQuality: 0.9)
            }
            var pdfs: [URL] = []
            if args.contains("-PalmySessionFiles") {
                let pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 300, height: 300))
                    .pdfData { ctx in
                        ctx.beginPage()
                        "Test document".draw(at: CGPoint(x: 20, y: 20),
                            withAttributes: [.font: UIFont.systemFont(ofSize: 18)])
                    }
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent("Test document.pdf")
                try? pdf.write(to: url)
                pdfs = [url]
            }
            sessionEntry = .attached(images: images, pdfs: pdfs, source: .photo)
        }
        if args.contains("-PalmyFakeAsk") || args.contains("-PalmyOpenAsk")
            || args.contains("-PalmyAskListening") {
            askRequest = AskRequest(fakeQuestion: Self.fakeAskQuestion())
        }
        // `-PalmyAsk <question>` — open Ask and send a real question through
        // the production pipeline (archive digest + /v1/ask).
        if let i = args.firstIndex(of: "-PalmyAsk"), args.indices.contains(i + 1) {
            askRequest = AskRequest(question: args[i + 1])
        }
        if let i = args.firstIndex(of: "-PalmyOpenSection"), args.indices.contains(i + 1) {
            switch args[i + 1] {
            case "library": tab = .library
            case "notetaker": tab = .notetaker
            case "reminders": pushedScreen = .reminders
            case "settings": pushedScreen = .settings
            case "account": pushedScreen = .account
            case "referral": pushedScreen = .referral
            case "subscriptions": pushedScreen = .subscriptions
            case "paywall": pushedScreen = .paywall
            default: tab = .home
            }
        }
        if args.contains("-PalmyOpenDrawer") { openDrawer() }
        if args.contains("-PalmyAuditReminderDelivery") {
            Task {
                let center = UNUserNotificationCenter.current()
                guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
                let reminder = Reminder(id: UUID(), createdAt: env.now(), updatedAt: env.now(), deletedAt: nil,
                                        deviceId: env.deviceId, itemId: nil, title: "Call Linh after lunch",
                                        anchorFieldKey: nil, offsetSeconds: nil, fireAt: env.now().addingTimeInterval(8),
                                        timeZoneId: TimeZone.current.identifier, origin: .user, state: .scheduled, notificationId: nil)
                try? env.repo.saveReminder(reminder)
                await env.rescheduleNotifications()
            }
        }
        if let i = args.firstIndex(of: "-PalmyIngestPDF"), args.indices.contains(i + 1) {
            Task { _ = try? await env.capture.ingestPDF(URL(fileURLWithPath: args[i + 1])) }
        }
        // `-PalmyPerfSync <n>` — run n back-to-back syncs and write timing
        // marks to Documents/palmy-perf.log (read via simctl container).
        if let pi = args.firstIndex(of: "-PalmyPerfSync"),
           args.indices.contains(pi + 1), let n = Int(args[pi + 1]) {
            PerfLog.enableFileSink()
            Task {
                for i in 0..<n {
                    PerfLog.mark("syncNow #\(i + 1)")
                    await env.syncNow()
                }
                PerfLog.mark("perf run done")
            }
        }
        // `-PalmyPerfAsk <question>` — drive one real cross-meeting ask and
        // log candidates/embed/TTFB/done marks to the perf file.
        if let pi = args.firstIndex(of: "-PalmyPerfAsk"),
           args.indices.contains(pi + 1) {
            PerfLog.enableFileSink()
            let q = args[pi + 1]
            Task {
                for _ in 0..<100 where env.repo == nil {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
                let vm = MeetingAskViewModel(env: env, scope: .allMeetings)
                vm.ask(q)
                for _ in 0..<900 {
                    if vm.phase == .answered || vm.phase == .failed
                        || vm.phase == .quotaExceeded { break }
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
                PerfLog.mark("perf ask done phase=\(vm.phase)")
            }
        }
        // `-PalmyAudioFile` feeds a file through the STT pipeline — enable
        // the perf file sink so the run can be read back from the sim.
        if args.contains("-PalmyAudioFile") { PerfLog.enableFileSink() }
        if args.contains("-PalmyTestNotif") { scheduleAuditNotification() }
        if args.contains("-PalmyNotifDemo") { scheduleNotifDemo() }
        if let idx = args.firstIndex(of: "-PalmyOpenItem"), args.indices.contains(idx + 1) {
            let title = args[idx + 1]
            Task {
                for _ in 0..<120 {
                    var found = todayVM?.items.first(where: { $0.title == title })?.id
                    if found == nil,
                       let byTitle = try? await env.db.queue.read({ d in
                           try Item
                               .filter(Column("title") == title && Column("deletedAt") == nil)
                               .fetchOne(d)
                       }) {
                        found = byTitle.id
                    }
                    if let found {
                        await MainActor.run { detailItemId = found }
                        return
                    }
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
            }
        }
    }

    /// Audit hook: schedule a real local notification ~75s out so delivery can
    /// be verified after the app is terminated (Task 16 Step 3b).
    private func scheduleAuditNotification() {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            if settings.authorizationStatus == .notDetermined {
                center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                    if granted { Self.addAuditRequest(center) }
                }
            } else if settings.authorizationStatus == .authorized {
                Self.addAuditRequest(center)
            }
        }
    }

    private static func addAuditRequest(_ center: UNUserNotificationCenter) {
        let content = UNMutableNotificationContent()
        content.title = "Palmy"
        content.body = "Audit test notification"
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "palmy.audit.test",
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 75, repeats: false))
        center.add(request) { _ in }
    }

    /// Screenshot hook: one of each notification kind, ~3s apart, rendered by
    /// the real NotificationCopy builder in the process locale. Delivered
    /// notifications are cleared first so shots only show this batch.
    private func scheduleNotifDemo() {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            center.removeAllDeliveredNotifications()
            let now = Date()
            let loc = Locale.current
            let vi = loc.identifier.hasPrefix("vi")
            func reminder(_ title: String, itemId: UUID? = nil,
                          anchor: String? = nil) -> Reminder {
                Reminder(id: UUID(), createdAt: now, updatedAt: now,
                         deletedAt: nil, deviceId: "demo", itemId: itemId,
                         title: title, anchorFieldKey: anchor,
                         offsetSeconds: nil,
                         fireAt: now.addingTimeInterval(3600),
                         timeZoneId: TimeZone.current.identifier,
                         origin: .user, state: .scheduled, notificationId: nil)
            }
            func field(_ itemId: UUID, _ key: String, _ value: String) -> ExtractedField {
                ExtractedField(id: UUID(), createdAt: now, updatedAt: now,
                               deletedAt: nil, deviceId: "demo", itemId: itemId,
                               key: key, value: value, valueType: .text,
                               confidence: 1, origin: .ai)
            }
            func billItem(_ title: String) -> Item {
                Item(id: UUID(), createdAt: now, updatedAt: now,
                     deletedAt: nil, deviceId: "demo", source: .camera,
                     kind: .bill, title: title, summary: "", rawText: "",
                     language: vi ? "vi" : "en", status: .ready,
                     contentHash: nil, duplicateOf: nil)
            }
            func dayField(_ itemId: UUID, _ days: Int) -> ExtractedField {
                let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
                let d = Calendar.current.date(byAdding: .day, value: days, to: now)!
                return field(itemId, "dueDate", f.string(from: d))
            }
            // A real thumbnail: plain accent-tinted square JPEG on disk.
            var thumb: URL? {
                let size = CGSize(width: 120, height: 120)
                let img = UIGraphicsImageRenderer(size: size).image { ctx in
                    UIColor.systemOrange.setFill()
                    ctx.fill(CGRect(origin: .zero, size: size))
                }
                guard let data = img.jpegData(compressionQuality: 0.8) else { return nil }
                let url = URL(fileURLWithPath: NSTemporaryDirectory())
                    .appendingPathComponent("palmy-notif-thumb.jpg")
                try? data.write(to: url)
                return url
            }

            var cases: [(Reminder, ReminderContext)] = []

            // Bill due today: amount + date in the body, vendor subtitle, thumb.
            let billToday = billItem(vi ? "Hóa đơn nước" : "Water bill")
            cases.append((reminder(billToday.title, itemId: billToday.id),
                          .init(item: billToday, fields: [
                              dayField(billToday.id, 0),
                              field(billToday.id, "amount", "186000"),
                              field(billToday.id, "currency", "VND"),
                              field(billToday.id, "vendor", "EVN")],
                                thumbURL: thumb)))
            // Overdue bill, no vendor.
            let billLate = billItem(vi ? "Hóa đơn điện" : "Electricity bill")
            cases.append((reminder(billLate.title, itemId: billLate.id),
                          .init(item: billLate, fields: [
                              dayField(billLate.id, -2),
                              field(billLate.id, "amount", "452000"),
                              field(billLate.id, "currency", "VND")])))
            // Subscription renewal in 3 days.
            let sub = Subscription(id: UUID(), createdAt: now, updatedAt: now,
                                   deletedAt: nil, deviceId: "demo",
                                   name: "Netflix", amount: "260000",
                                   currency: "VND", cycle: .month, anchorDay: 5,
                                   nextRenewal: now.addingTimeInterval(3 * 86400),
                                   trialEndsAt: nil, remindDaysBefore: 3,
                                   remindHour: 9, notes: "", status: .active,
                                   itemId: nil)
            cases.append((reminder("", anchor: "sub:" + sub.id.uuidString),
                          .init(subscription: sub)))
            // Trial ends tomorrow.
            let trial = Subscription(id: UUID(), createdAt: now, updatedAt: now,
                                     deletedAt: nil, deviceId: "demo",
                                     name: "FPT Play", amount: "89000",
                                     currency: "VND", cycle: .month, anchorDay: 10,
                                     nextRenewal: now.addingTimeInterval(30 * 86400),
                                     trialEndsAt: now.addingTimeInterval(86400),
                                     remindDaysBefore: 1, remindHour: 9,
                                     notes: "", status: .active, itemId: nil)
            cases.append((reminder("", anchor: "sub:" + trial.id.uuidString),
                          .init(subscription: trial)))
            // Plain reminder with a linked note: body = the note's first line.
            var note = billItem(vi ? "Chìa khóa dự phòng" : "Spare keys note")
            note.kind = .note
            note.rawText = vi ? "Mang chìa khóa cho mẹ\nDòng hai"
                              : "Bring the spare keys\nSecond line"
            cases.append((reminder(vi ? "Mang chìa khóa" : "Bring keys",
                                   itemId: note.id),
                          .init(item: note)))
            // Plain reminder with no item: body falls back to the due time.
            cases.append((reminder(vi ? "Gọi mẹ" : "Call mom"), .init()))

            for (i, c) in cases.enumerated() {
                let p = NotificationCopy.payload(for: c.0, context: c.1,
                                               now: now, locale: loc)
                let content = UNMutableNotificationContent()
                content.title = p.title; content.subtitle = p.subtitle
                content.body = p.body
                content.threadIdentifier = p.threadId
                content.categoryIdentifier = p.categoryId
                content.interruptionLevel = p.timeSensitive ? .timeSensitive : .active
                content.relevanceScore = p.relevanceScore
                content.userInfo = ["reminderId": p.reminderId.uuidString]
                if let thumb = p.thumbPath,
                   let att = try? UNNotificationAttachment(
                       identifier: "thumb", url: thumb) {
                    content.attachments = [att]
                }
                content.sound = .default
                center.add(UNNotificationRequest(
                    identifier: "palmy.demo.\(i)", content: content,
                    trigger: UNTimeIntervalNotificationTrigger(
                        timeInterval: TimeInterval(3 + i * 3), repeats: false))) { _ in }
            }
        }
    }
    #endif
}

#if DEBUG
/// DEBUG-only: presents the system share sheet so tests/screenshots can
/// exercise the Palmy share extension in-process.
enum ActivityPresenter {
    /// Retries briefly — at launch the key window may not be up yet.
    @MainActor
    static func present(items: [Any]) async {
        for _ in 0..<50 {
            if let scene = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene }).first,
               let window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first,
               var top = window.rootViewController {
                while let presented = top.presentedViewController { top = presented }
                let vc = UIActivityViewController(activityItems: items,
                                                applicationActivities: nil)
                top.present(vc, animated: true)
                return
            }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
    }
}
#endif
