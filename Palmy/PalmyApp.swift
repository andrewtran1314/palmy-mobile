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
                }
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
