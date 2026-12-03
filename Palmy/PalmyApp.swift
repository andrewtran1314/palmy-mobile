import SwiftUI
import BackgroundTasks
import PalmyCore

@main
struct PalmyApp: App {
    @State private var env = AppEnvironment()

    init() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: "com.palmy.app.refresh",
                                        using: nil) { task in
            Task {
                let env = AppEnvironment()
                await env.rescheduleNotifications()
                task.setTaskCompleted(success: true)
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            root
                .environment(env)
                .onReceive(NotificationCenter.default.publisher(
                    for: UIScene.willEnterForegroundNotification)) { _ in
                    Task { await env.rescheduleNotifications() }
                    ingestInbox()
                }
                .onAppear { ingestInbox() }
        }
    }

    /// Consume payloads the share extension dropped into the App Group inbox.
    private func ingestInbox() {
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
                    if let data = inbox.data(for: payload) {
                        let tmp = FileManager.default.temporaryDirectory
                            .appendingPathComponent(payload.id.uuidString + ".pdf")
                        try? data.write(to: tmp)
                        _ = try? await env.capture.ingestPDF(tmp)
                        try? FileManager.default.removeItem(at: tmp)
                    }
                }
                inbox.remove(payload)
            }
            await env.queue.drain()
        }
    }

    @ViewBuilder private var root: some View {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-PalmyMascotGallery") {
            MascotGallery()
        } else {
            RootView().onAppear { DemoData.seedIfRequested(env: env) }
        }
        #else
        RootView()
        #endif
    }
}
