import AppIntents
import Foundation

/// Pause/resume/stop commands from the Live Activity buttons. The widget
/// process can't reach the recorder directly, so intents drop a command in
/// the shared App Group defaults and the recorder polls it once a second.
public enum MeetingCommands {
    public static let key = "palmy.meeting.command"

    private static var defaults: UserDefaults? {
        UserDefaults(suiteName: Bundle.main
            .object(forInfoDictionaryKey: "PalmyAppGroup") as? String
            ?? "group.com.palmy.app")
    }

    public static func send(_ command: String) {
        defaults?.set(command, forKey: key)
    }

    /// Recorder side: read once, then clear.
    public static func take() -> String? {
        guard let v = defaults?.string(forKey: key) else { return nil }
        defaults?.removeObject(forKey: key)
        return v
    }
}

public struct PauseMeetingIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Pause recording"
    public static let openAppWhenRun = false
    public init() {}
    public func perform() async throws -> some IntentResult {
        MeetingCommands.send("pause")
        return .result()
    }
}

public struct ResumeMeetingIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Resume recording"
    public static let openAppWhenRun = false
    public init() {}
    public func perform() async throws -> some IntentResult {
        MeetingCommands.send("resume")
        return .result()
    }
}

public struct StopMeetingIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Stop and save"
    public static let openAppWhenRun = false
    public init() {}
    public func perform() async throws -> some IntentResult {
        MeetingCommands.send("stop")
        return .result()
    }
}
