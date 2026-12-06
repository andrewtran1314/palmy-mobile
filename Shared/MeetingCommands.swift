import ActivityKit
import AppIntents
import Foundation

/// Pause/resume/stop commands from the Live Activity buttons. As
/// `LiveActivityIntent`s these run in the app process, so `perform()` updates
/// the activity immediately for instant feedback and then hands the command
/// to the recorder through the shared App Group defaults (it polls once a
/// second — a stale write is cleared at recording start).
public enum MeetingCommands {
    public static let key = "palmy.meeting.command"

    /// Cached — constructing the suite defaults each poll was per-tick I/O.
    private static let defaults: UserDefaults? = {
        UserDefaults(suiteName: Bundle.main
            .object(forInfoDictionaryKey: "PalmyAppGroup") as? String
            ?? "group.com.palmy.app")
    }()

    public static func send(_ command: String) {
        defaults?.set(command, forKey: key)
    }

    /// Recorder side: read once, then clear.
    public static func take() -> String? {
        guard let v = defaults?.string(forKey: key) else { return nil }
        defaults?.removeObject(forKey: key)
        return v
    }

    /// Instant UI feedback: patch the activity's phase before the recorder's
    /// own (authoritative) update lands ~1 s later.
    static func applyImmediate(_ phase: String) async {
        for activity in Activity<MeetingActivityAttributes>.activities {
            var state = activity.content.state
            switch phase {
            case "paused":
                // Freeze the clock where the timer had got to.
                state.pausedElapsed += max(0, Date().timeIntervalSince(state.startedAt))
            case "recording":
                // Resume the timer from the frozen elapsed.
                state.startedAt = Date()
            default:
                break
            }
            state.phase = phase
            await activity.update(.init(state: state, staleDate: nil))
        }
    }
}

public struct PauseMeetingIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Pause recording"
    public static let openAppWhenRun = false
    public init() {}
    public func perform() async throws -> some IntentResult {
        await MeetingCommands.applyImmediate("paused")
        MeetingCommands.send("pause")
        return .result()
    }
}

public struct ResumeMeetingIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Resume recording"
    public static let openAppWhenRun = false
    public init() {}
    public func perform() async throws -> some IntentResult {
        await MeetingCommands.applyImmediate("recording")
        MeetingCommands.send("resume")
        return .result()
    }
}

public struct StopMeetingIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Stop and save"
    public static let openAppWhenRun = false
    public init() {}
    public func perform() async throws -> some IntentResult {
        await MeetingCommands.applyImmediate("saving")
        MeetingCommands.send("stop")
        return .result()
    }
}
