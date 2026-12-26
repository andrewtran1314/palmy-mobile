import SwiftUI
import BackgroundTasks
import PalmyCore

@main
struct PalmyApp: App {
    @State private var env: AppEnvironment

    init() {
        NotiTrace.bootStart()
        AppPrefs.applyAppLanguage()
        let env = AppEnvironment()
        _env = State(initialValue: env)
        NotiTrace.mark("init:env")
        NotificationDelegate.shared.register()
        NotificationDelegate.shared.env = env
        NotiTrace.mark("init:deleg")
        BGTaskScheduler.shared.register(forTaskWithIdentifier: "com.palmy.app.refresh",
                                        using: nil) { task in
            Task {
                await env.rescheduleNotifications()
                task.setTaskCompleted(success: true)
            }
        }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: "com.palmy.app.transcribe",
                                        using: nil) { task in
            // Deferred meeting audio — binds the cached user's store like
            // the refresh task; expiry cancels the run cleanly.
            let env = AppEnvironment()
            let handle = Task { await env.deferredTranscriber.run() }
            task.expirationHandler = { handle.cancel() }
            Task {
                await handle.value
                env.scheduleTranscriptionTaskIfPending()
                task.setTaskCompleted(success: !handle.isCancelled)
            }
        }
        NotiTrace.mark("init:done")
    }

    var body: some Scene {
        WindowGroup {
            root
                .environment(env)
                #if DEBUG
                .preferredColorScheme(debugColorScheme)
                #endif
                .onReceive(NotificationCenter.default.publisher(
                    for: UIScene.willEnterForegroundNotification)) { _ in
                    Task { await env.rescheduleNotifications() }
                    ingestInbox()
                    Task { await env.sceneBecameActive() }
                }
                .onReceive(NotificationCenter.default.publisher(
                    for: UIScene.didEnterBackgroundNotification)) { _ in
                    NotiTrace.mark("bg")
                    env.scheduleTranscriptionTaskIfPending()
                }
                .onAppear {
                    NotificationDelegate.shared.env = env
                    ingestInbox()
                    NotiTrace.mark("setup:inbox")
                    env.reportNotiTraceIfNeeded()
                    env.configurePurchases()
                    NotiTrace.mark("setup:rc")
                    Task { await env.startCloud() }
                    env.backfillExtracts()
                    env.advanceSubscriptions()
                    NotiTrace.mark("setup:subs")
                    // One-time cleanup: the removed on-device Whisper model
                    // (was ~190 MB in Application Support/OfflineSpeech).
                    try? FileManager.default.removeItem(
                        at: URL.applicationSupportDirectory
                            .appending(path: "OfflineSpeech", directoryHint: .isDirectory))
                    NotiTrace.bootOK()
                }
                .onReceive(NotificationCenter.default.publisher(
                    for: .palmyIngestInbox)) { _ in
                    ingestInbox()
                }
                .onOpenURL { url in
                    // palmy://notetaker from the Live Activity.
                    if url.host == "notetaker" || url.path == "/notetaker" {
                        let route = MeetingActivityRoute(url: url)
                        MeetingActivity.dismissSaved(itemId: route.itemId)
                        NotificationCenter.default.post(name: .palmyOpenNotetaker, object: route)
                    } else if url.host == "dictate" || url.path == "/dictate" {
                        NotificationCenter.default.post(name: .palmyOpenDictate, object: nil)
                    }
                }
        }
    }

    /// Consume payloads the share extension dropped into the App Group inbox.
    private func ingestInbox() {
        #if DEBUG
        // Demo screenshots need a clean slate; stale extension payloads
        // survive reinstalls because the App Group container does.
        if ProcessInfo.processInfo.arguments.contains("-PalmyDemoData") {
            Inbox().clear()
            return
        }
        #endif
        // Signed out there is no account store to receive shares — leave
        // payloads pending; they're ingested after sign-in. DEBUG flows
        // that skip the auth gate (ShareUITests etc.) still ingest.
        #if DEBUG
        let skipGate = RootView.authGateSkipped()
        #else
        let skipGate = false
        #endif
        guard env.cloudUser != nil || skipGate else { return }
        Task {
            let inbox = Inbox()
            for payload in inbox.pending() {
                switch payload.kind {
                case .text, .url:
                    if let text = payload.text {
                        _ = try? await env.capture.capture(text: text, source: .share)
                    }
                case .image:
                    if let data = inbox.data(for: payload) {
                        _ = try? await env.capture.capture(images: [data], source: .share)
                    }
                case .pdf:
                    if let data = inbox.data(for: payload), data.count <= Limits.maxFileBytes {
                        let tmp = FileManager.default.temporaryDirectory
                            .appendingPathComponent(payload.id.uuidString + ".pdf")
                        try? data.write(to: tmp)
                        _ = try? await env.capture.ingestPDF(tmp)
                        try? FileManager.default.removeItem(at: tmp)
                    }
                case .audio:
                    // Voice Memos & friends shared straight in — becomes a
                    // meeting: pending take + batch transcription + summary.
                    if let data = inbox.data(for: payload), data.count <= Limits.maxFileBytes {
                        let tmp = FileManager.default.temporaryDirectory
                            .appendingPathComponent("\(payload.id.uuidString)-\(payload.originalName ?? "audio.m4a")")
                        try? data.write(to: tmp)
                        if (try? await env.importAudioMeeting(
                            src: tmp, language: AppPrefs.meetingSpeechLanguage)) != nil {
                            env.scheduleTranscriptionTaskIfPending()
                            if env.canRunDeferredTranscription {
                                await env.deferredTranscriber.run()
                            }
                        }
                    }
                }
                inbox.remove(payload)
            }
            await env.queue.drain()
        }
    }

    #if DEBUG
    /// Screenshot helper: `-PalmyForceDark` / `-PalmyForceLight`.
    private var debugColorScheme: ColorScheme? {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-PalmyForceDark") { return .dark }
        if args.contains("-PalmyForceLight") { return .light }
        return nil
    }
    #endif

    @ViewBuilder private var root: some View {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-PalmyMascotGallery") {
            MascotGallery()
        } else {
            RootView().onAppear {
                DemoData.seedIfRequested(env: env)
                DemoData.seedMeetingsIfRequested(env: env)
            }
        }
        #else
        RootView()
        #endif
    }
}
