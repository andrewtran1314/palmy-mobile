import SwiftUI
import UIKit
import VisionKit
import UserNotifications
import GRDB
import PalmyCore

/// App shell: Home (Today | All tabs) + account drawer + bottom save bar.
struct RootView: View {
    /// Screens pushed from the bell or the account drawer.
    enum PushedScreen: String, Hashable { case reminders, settings, account }

    @Environment(AppEnvironment.self) private var env
    /// Home tab selection: 0 = Today, 1 = All (persisted across sessions).
    @SceneStorage("palmy.homeTab") private var homeTab = 0
    @State private var pushedScreen: PushedScreen?
    @State private var drawerOpen = false
    @State private var viewModel: DrawerViewModel?
    @State private var todayVM: TodayViewModel?
    @State private var coordinator: CaptureCoordinator?
    @State private var detailItemId: UUID?
    /// The open capture session (nil = sheet closed).
    @State private var sessionEntry: CaptureSessionView.Entry?
    /// Hold-to-talk: the live take owned here so the sheet can never kill it.
    @State private var sessionTranscriber: SpeechTranscriber?
    /// Post-save toast state.
    @State private var savedToast: CaptureCoordinator.SavedResult?
    @State private var showAsk = false
    @State private var askContext: String?
    /// A question sent automatically once Ask opens (Library's last row).
    @State private var askQuestion: String?
    @State private var remindersVM: RemindersViewModel?
    @State private var libraryVM: LibraryViewModel?
    @State private var showScanner = false
    @State private var scanUnsupported = false
    @State private var showShareSheet = false
    @State private var keyboardVisible = false
    /// Contextual paste chip.
    @State private var clipboardKind: PasteChipKind?
    @State private var clipboardChangeCount = 0
    @State private var dismissedClipboardCount = 0
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("palmy.onboarded") private var onboarded = false
    @State private var showOnboarding = false
    @State private var onboardingStep = 0

    var body: some View {
        ZStack(alignment: .leading) {
            // section content
            NavigationStack {
                ZStack(alignment: .bottom) {
                    PalmyTheme.bg.ignoresSafeArea()
                    homeContent
                    saveBar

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
                            .padding(.bottom, 88)
                            .transition(reduceMotion
                                        ? .opacity
                                        : .opacity.combined(with: .move(edge: .bottom)))
                    }

                    if let kind = clipboardKind, !dockHidden, sessionEntry == nil {
                        PasteChip(kind: kind,
                                  onSave: { payload in
                                      sessionEntry = .pasted(payload)
                                      dismissPasteChip()
                                  },
                                  onClose: dismissPasteChip)
                            .padding(.bottom, 88)
                            .transition(reduceMotion
                                        ? .opacity
                                        : .opacity.combined(with: .move(edge: .bottom)))
                    }
                }
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(item: $detailItemId) { id in
                    if let item = todayVM?.items.first(where: { $0.id == id })
                        ?? (try? env.repo.item(id: id)) ?? nil {
                        ItemDetailView(viewModel: ItemDetailViewModel(item: item, db: env.db,
                                                                      repo: env.repo,
                                                                      filesDir: env.filesDir,
                                                                      now: env.now))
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
                        SettingsView(viewModel: SettingsViewModel(repo: env.repo,
                                                                filesDir: env.filesDir,
                                                                notifications: env.notifications),
                                     onBack: { pushedScreen = nil })
                    case .account:
                        AccountView(onBack: { pushedScreen = nil })
                    }
                }
            }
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
            for: UIPasteboard.changedNotification)) { _ in
            refreshClipboard()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refreshClipboard() }
        }
        .animation(.easeOut(duration: 0.2), value: clipboardKind != nil)
        .animation(.easeOut(duration: 0.2), value: savedToast != nil)
        .fullScreenCover(isPresented: $showOnboarding) {
            OnboardingView(step: onboardingStep) {
                onboarded = true
                showOnboarding = false
            }
        }
        .fullScreenCover(isPresented: $showAsk) {
            AskPalmyView(contextMessage: askContext,
                         initialQuestion: askQuestion,
                         fakeQuestion: Self.fakeAskQuestion())
        }
        .fullScreenCover(isPresented: $showScanner) {
            DocumentScanner(
                onSave: { images in
                    showScanner = false
                    sessionEntry = .scanned(images)
                },
                onCancel: { showScanner = false })
            .ignoresSafeArea()
        }
        .sheet(isPresented: Binding(
            get: { sessionEntry != nil },
            set: { if !$0 { sessionEntry = nil; sessionTranscriber = nil } })) {
            if let entry = sessionEntry {
                CaptureSessionView(
                    entry: entry,
                    coordinator: coordinator,
                    sharedTranscriber: sessionTranscriber,
                    onSaved: { result in
                        savedToast = result
                        sessionEntry = nil
                    },
                    onDismiss: { sessionTranscriber = nil })
                .presentationDetents([.medium, .large])
                .presentationBackground(PalmyTheme.bg)
                .presentationDragIndicator(.visible)
            }
        }
        #if DEBUG
        .onChange(of: showShareSheet) { _, on in
            if on {
                Task { await ActivityPresenter.present(items: ["Test note for Palmy"]) }
                showShareSheet = false
            }
        }
        #endif
        .alert("Scanning needs a camera. Try Photos instead.", isPresented: $scanUnsupported) {
            Button("OK", role: .cancel) {}
        }
        .task {
            if viewModel == nil {
                let vm = DrawerViewModel(queue: env.queue)
                viewModel = vm
                await vm.refresh()
            }
            if todayVM == nil {
                let tvm = TodayViewModel(db: env.db, repo: env.repo, queue: env.queue,
                                         now: env.now, isOnline: { env.isOnline })
                let coord = CaptureCoordinator(env: env)
                coord.onDroppedIn = { id in
                    withAnimation(PalmyTheme.spring) { tvm.droppedInItemId = id }
                }
                todayVM = tvm
                coordinator = coord
                tvm.start()
            }
            if remindersVM == nil {
                let rvm = RemindersViewModel(db: env.db, now: env.now)
                remindersVM = rvm
                rvm.start()
            }
            if libraryVM == nil {
                let lvm = LibraryViewModel(db: env.db, now: env.now)
                libraryVM = lvm
                lvm.start()
            }
            #if DEBUG
            applyDebugArgs()
            #endif
        }
        .onAppear {
            refreshClipboard()
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-PalmyOpenDrawer") {
                drawerOpen = true
            }
            #if DEBUG
            if args.contains("-PalmyResetOnboarding") { onboarded = false }
            let obArg = args.first { $0.hasPrefix("-PalmyOnboardingStep") }
            if let obArg, let n = Int(obArg.dropFirst("-PalmyOnboardingStep".count)) {
                onboardingStep = n
                showOnboarding = true
            } else if let i = args.firstIndex(of: "-PalmyOnboarding"),
                      args.indices.contains(i + 1), let n = Int(args[i + 1]) {
                onboardingStep = n
                showOnboarding = true
            } else if !onboarded, !args.contains("-PalmyNoOnboarding") {
                showOnboarding = true
            }
            #else
            if !onboarded { showOnboarding = true }
            #endif
        }
    }

    /// Bottom save bar (extracted so the body's type-check stays cheap).
    private var saveBar: some View {
        CaptureDock(
            onScan: {
                if VNDocumentCameraViewController.isSupported { showScanner = true }
                else { scanUnsupported = true }
            },
            onField: { sessionEntry = .type },
            onMic: { sessionEntry = .listen },
            onVoiceHoldStart: {
                let t = SpeechTranscriber()
                if env.speechPermissionsGranted || t.isFake { t.start() }
                sessionTranscriber = t
                todayVM?.sessionListening = true
                sessionEntry = .hold
            },
            onVoiceHoldMove: { _ in },
            onVoiceHoldEnd: { cancelled in
                // Presenting the sheet cancels the touch, so this fires on
                // release *or* on the modal covering it — either way the take
                // ends and the sheet stays open.
                let t = sessionTranscriber
                sessionTranscriber = nil
                todayVM?.sessionListening = false
                t?.stop()
                if cancelled {
                    // Slid left: discard the take and the session.
                    sessionEntry = nil
                }
            }
        )
        .padding(.horizontal, PalmyTheme.Spacing.md)
        .padding(.bottom, 12)
        // Solid band: stops list content peeking under/behind the bar.
        .background(alignment: .top) {
            PalmyTheme.bg
                .padding(.top, -8)
                .ignoresSafeArea(edges: .bottom)
        }
        .opacity(dockHidden ? 0 : 1)
        .offset(y: dockHidden ? 20 : 0)
        .allowsHitTesting(!dockHidden)
    }

    @ViewBuilder private var homeContent: some View {
        if let tvm = todayVM, let lvm = libraryVM, let rvm = remindersVM {
            HomeView(todayVM: tvm,
                     libraryVM: lvm,
                     remindersVM: rvm,
                     tab: $homeTab,
                     onMenu: { openDrawer() },
                     onSearch: {
                         homeTab = 1
                         libraryVM?.focusSearch = true
                     },
                     onBell: { pushedScreen = .reminders },
                     onAskContext: { text in
                         askContext = text
                         showAsk = true
                     },
                     onAskQuestion: { question in
                         askContext = nil
                         askQuestion = question.isEmpty ? nil : question
                         showAsk = true
                     },
                     onOpenItem: { detailItemId = $0.id })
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

    /// Dock gets out of the way while the keyboard is up or the All tab's
    /// search field is focused.
    private var dockHidden: Bool {
        keyboardVisible || (homeTab == 1 && libraryVM?.searchFocused == true)
    }

    /// Clipboard sniffing (has* flags only) — the chip reappears whenever the
    /// changeCount moves past the one the user dismissed.
    private func refreshClipboard() {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-PalmyNoPasteChip") {
            clipboardKind = nil
            return
        }
        #endif
        let pb = UIPasteboard.general
        let kind: PasteChipKind? = pb.hasURLs ? .link
            : pb.hasStrings ? .text
            : pb.hasImages ? .image : nil
        if let kind, pb.changeCount != dismissedClipboardCount {
            clipboardKind = kind
            clipboardChangeCount = pb.changeCount
        } else {
            clipboardKind = nil
        }
    }

    private func dismissPasteChip() {
        dismissedClipboardCount = clipboardChangeCount
        clipboardKind = nil
    }

    private func openDrawer() {
        drawerOpen = true
        Task { await viewModel?.refresh() }
    }

    private func closeDrawer() { drawerOpen = false }

    #if DEBUG
    /// Screenshot/debug launch args: -PalmyOpenItem <title>, -PalmyOpenType, -PalmyOpenVoice.
    private func applyDebugArgs() {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-PalmyOpenType") { sessionEntry = .type }
        if args.contains("-PalmyShareTest") { showShareSheet = true }
        if args.contains("-PalmyOpenVoice") { sessionEntry = .listen }
        if args.contains("-PalmySessionPhoto") {
            let img = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 400))
                .image { ctx in
                    UIColor.systemOrange.setFill()
                    ctx.fill(CGRect(x: 0, y: 0, width: 600, height: 400))
                }
            if let data = img.jpegData(compressionQuality: 0.9) {
                sessionEntry = .attached(images: [data], pdfs: [], source: .photo)
            }
        }
        if args.contains("-PalmyFakeAsk") || args.contains("-PalmyOpenAsk")
            || args.contains("-PalmyAskListening") { showAsk = true }
        if let i = args.firstIndex(of: "-PalmyOpenSection"), args.indices.contains(i + 1) {
            switch args[i + 1] {
            case "library": homeTab = 1
            case "reminders": pushedScreen = .reminders
            case "settings": pushedScreen = .settings
            case "account": pushedScreen = .account
            default: homeTab = 0
            }
        }
        if args.contains("-PalmyTestNotif") { scheduleAuditNotification() }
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
