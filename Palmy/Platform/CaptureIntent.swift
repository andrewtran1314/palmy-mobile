import AppIntents
import Foundation

/// "Capture with Palmy" — exposed to Shortcuts (and thereby the Action
/// Button). Opens the app straight into the capture session.
struct CaptureWithPalmyIntent: AppIntent {
    static let title: LocalizedStringResource = "Capture with Palmy"
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        CaptureLaunchRequest.openCapture = true
        NotificationCenter.default.post(name: .palmyOpenCapture, object: nil)
        return .result()
    }
}

/// Set by the intent before the app is fully up; consumed by RootView.
/// (The dictate intent lives in Shared/ so the widget extension can use it.)
enum CaptureLaunchRequest {
    static var openCapture = false
}

extension Notification.Name {
    static let palmyOpenCapture = Notification.Name("palmyOpenCapture")
    static let palmyOpenNotetaker = Notification.Name("palmyOpenNotetaker")
    static let palmyOpenPaywall = Notification.Name("palmyOpenPaywall")
    /// Posted when a user signs in so pending share-extension payloads
    /// are ingested into the right account's store.
    static let palmyIngestInbox = Notification.Name("palmyIngestInbox")
}

struct PalmyShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: CaptureWithPalmyIntent(),
            phrases: [
                "Capture with \(.applicationName)",
                "Take a note in \(.applicationName)",
            ],
            shortTitle: "Capture",
            systemImageName: "mic.fill")
        AppShortcut(
            intent: DictateWithPalmyIntent(),
            phrases: [
                "Dictate with \(.applicationName)",
                "Dictate anywhere with \(.applicationName)",
            ],
            shortTitle: "Dictate",
            systemImageName: "waveform")
    }
}
