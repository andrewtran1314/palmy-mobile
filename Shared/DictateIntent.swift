import AppIntents
import Foundation

/// "Dictate with Palmy" — shared between the app (Shortcuts / Action
/// Button / Siri phrase) and the widget extension (Control Center, Lock
/// Screen). `openAppWhenRun` performs in the app process, so the
/// notification and launch flag reach RootView.
public struct DictateWithPalmyIntent: AppIntent {
    public static let title: LocalizedStringResource = "Dictate with Palmy"
    public static let openAppWhenRun = true
    public init() {}

    public func perform() async throws -> some IntentResult {
        DictateLaunchRequest.openDictate = true
        NotificationCenter.default.post(name: .palmyOpenDictate, object: nil)
        return .result()
    }
}

/// Set by the intent before the app is fully up; consumed by RootView.
public enum DictateLaunchRequest {
    public static var openDictate = false
}

public extension Notification.Name {
    static let palmyOpenDictate = Notification.Name("palmyOpenDictate")
}
