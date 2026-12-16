import SwiftUI
import UIKit
import UserNotifications
import GRDB
import PalmyCore

/// App shell: tab bar (Home | Library | Notetaker) + floating mic + account drawer.
struct RootView: View {
    /// Screens pushed from the bell or the account drawer.
    enum PushedScreen: String, Hashable { case reminders, settings, account, subscriptions, paywall }

    @Environment(AppEnvironment.self) private var env
    @Environment(\.scenePhase) private var scenePhase
    /// Bottom tab selection, persisted across sessions.
    @SceneStorage("palmy.tab") private var tabRaw = PalmyTab.home.rawValue
    private var tab: PalmyTab {
        get { PalmyTab(rawValue: tabRaw) ?? .home }
        nonmutating set { tabRaw = newValue.rawValue }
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
    @State private var showAsk = false
    @State private var showDictate = false
    @State private var askContext: String?
    /// A question sent automatically once Ask opens (Library's last row).
    @State private var askQuestion: String?
    @State private var remindersVM: RemindersViewModel?
    @State private var libraryVM: LibraryViewModel?
    @State private var showShareSheet = false
    @State private var keyboardVisible = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("palmy.onboarded") private var onboarded = false
    @State private var showOnboarding = false
    @State private var onboardingStep = 0
    /// Post-sign-in success hold inside the gate overlay.
    @State private var gateSuccess = false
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

    var body: some View {
        ZStack(alignment: .leading) {
            // section content
            NavigationStack {
                ZStack(alignment: .bottom) {
                    PalmyTheme.bg.ignoresSafeArea()
                    tabContent
                    if tab != .notetaker { bottomChrome }

                    if meetingSession.active && !meetingSession.presented && !dockHidden {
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

                    if let toast = savedToast, !dockHidden {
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
                                          onOpenItem: { detailItemId = $0.id })
                        }
                    case .settings:
                        SettingsView(viewModel: settingsViewModel(),
                                     onBack: { pushedScreen = nil })
                    case .account:
                        AccountView(onBack: { pushedScreen = nil },
                                     onUpgrade: { pushedScreen = .paywall })
                    case .subscriptions:
                        SubscriptionsView(onBack: { pushedScreen = nil })
                    case .paywall:
                        PaywallView(onBack: { pushedScreen = nil })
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
            sessionEntry = .idle
        }
        .onReceive(NotificationCenter.default.publisher(
            for: .palmyOpenDictate)) { _ in
            DictateLaunchRequest.openDictate = false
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
            get: { meetingSession.presented },
            set: { meetingSession.presented = $0 })) {
            if let rec = meetingSession.recorder {
                RecordingView(recorder: rec, title: meetingSession.title) {
                    meetingSession.presented = false
                }
            }
        }
        // Onboarding + sign-in gate ride an overlay instead of covers so
        // both directions crossfade — no slide, and the shell rebuilds
        // underneath while the success state still covers it.
        .overlay {
            ZStack {
                if showOnboarding {
                    OnboardingView(step: onboardingStep) {
                        onboarded = true
                        showOnboarding = false
                    }
                    .transition(.opacity)
                    .zIndex(2)
                }
                if gateShown {
                    Group {
                        if gateSuccess { gateSuccessView } else { AccountGateView() }
                    }
                    .transition(reduceMotion
                                ? .opacity
                                : .opacity.combined(with: .scale(scale: 0.98)))
                    .zIndex(1)
                }
            }
            .animation(.easeOut(duration: 0.25), value: gateShown)
            .animation(.easeOut(duration: 0.25), value: showOnboarding)
        }
        .fullScreenCover(isPresented: $showAsk) {
            AskPalmyView(contextMessage: askContext,
                         initialQuestion: askQuestion,
                         fakeQuestion: Self.fakeAskQuestion())
        }
        .sheet(isPresented: Binding(
            get: { sessionEntry != nil },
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
        .sheet(isPresented: $showDictate) {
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
            MeetingActivity.discardAll()
            let vm = DrawerViewModel(queue: env.queue)
            viewModel = vm
            await vm.refresh()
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
            let rvm = RemindersViewModel(db: env.db, now: env.now)
            remindersVM = rvm
            rvm.start()
            let lvm = LibraryViewModel(db: env.db, now: env.now,
                                       filesDir: env.filesDir,
                                       semantic: env.semanticSearch)
            libraryVM = lvm
            lvm.start()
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
        .onChange(of: env.cloudUser == nil) { _, signedOut in
            if signedOut {
                gateSuccess = false
            } else if onboarded && !Self.authGateSkipped() {
                // The gate was up until this sign-in flipped cloudUser.
                // Sign-in finished while the gate was up: hold the success
                // state until the new store is bound (generation bumps →
                // VMs rebuild under the overlay), ~2s max.
                gateSuccess = true
                let gen = env.storeGeneration
                Task { @MainActor in
                    let deadline = Date().addingTimeInterval(2)
                    while env.storeGeneration == gen && Date() < deadline {
                        try? await Task.sleep(nanoseconds: 100_000_000)
                    }
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    withAnimation(.easeOut(duration: 0.3)) { gateSuccess = false }
                }
            }
        }
        .onChange(of: env.cloudUser?.id) { _, _ in
            // Account switch: close every surface and land on Home root —
            // nothing from the previous session stays on screen.
            drawerOpen = false
            pushedScreen = nil
            sessionEntry = nil
            showAsk = false
            showDictate = false
            detailItemId = nil
            askContext = nil
            askQuestion = nil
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
            NotificationDelegate.shared.onOpenItem = { id in detailItemId = id }
            NotificationDelegate.shared.onOpenSubscription = { pushedScreen = .subscriptions }
            NotificationDelegate.shared.onMeetingInactivity = { id, keepRecording in
                guard let rec = meetingSession.recorder, rec.recordingId == id,
                      rec.awaitingInactivityResponse else { return }
                if keepRecording {
                    rec.keepRecordingAfterInactivity()
                } else {
                    meetingSession.presented = true
                }
            }
            NotificationCenter.default.addObserver(
                forName: .palmyOpenNotetaker, object: nil, queue: .main) { _ in
                    tab = .notetaker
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
            if AppPrefs.openCaptureOnLaunch || CaptureLaunchRequest.openCapture {
                CaptureLaunchRequest.openCapture = false
                sessionEntry = .idle
            }
            if DictateLaunchRequest.openDictate {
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
    }

    /// Gate visibility: the form while signed out, the success hold while
    /// the store rebind lands underneath.
    private var gateVisible: Bool {
        onboarded && env.cloudUser == nil && !Self.authGateSkipped()
    }
    private var gateShown: Bool { gateVisible || gateSuccess }

    /// "You're in" — holds until the new store's VMs are mounted, then the
    /// whole overlay crossfades onto an already-rendered Home.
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
                         onAskContext: { text in
                             askContext = text
                             showAsk = true
                         },
                         onOpenItem: { detailItemId = $0.id },
                         onSeeAll: { tab = .library })
                    .opacity(tab == .home ? 1 : 0)
                    .allowsHitTesting(tab == .home)
                    .accessibilityHidden(tab != .home)
                LibraryView(viewModel: lvm,
                            overdue: rvm.overdue.count,
                            onMenu: { openDrawer() },
                            onBell: { pushedScreen = .reminders },
                            onOpenItem: { detailItemId = $0.id },
                            onAsk: { question in
                                askContext = nil
                                askQuestion = question.isEmpty ? nil : question
                                showAsk = true
                            },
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
            || args.contains("-PalmyAskListening") { showAsk = true }
        if let i = args.firstIndex(of: "-PalmyOpenSection"), args.indices.contains(i + 1) {
            switch args[i + 1] {
            case "library": tab = .library
            case "notetaker": tab = .notetaker
            case "reminders": pushedScreen = .reminders
            case "settings": pushedScreen = .settings
            case "account": pushedScreen = .account
            case "subscriptions": pushedScreen = .subscriptions
            default: tab = .home
            }
        }
        if args.contains("-PalmyOpenDrawer") { openDrawer() }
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
