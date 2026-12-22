import AppIntents
import Foundation

@MainActor
enum MeetingCommands {
    private static var target: UUID?
    private static var handle: ((String) async -> Void)?

    static func register(recordingId: UUID, handle: @escaping (String) async -> Void) {
        target = recordingId
        self.handle = handle
    }

    static func send(_ command: String, recordingId: String) async {
        guard let id = UUID(uuidString: recordingId), id == target else { return }
        await handle?(command)
    }

    static func clear(recordingId: UUID) {
        guard target == recordingId else { return }
        target = nil
        handle = nil
    }
}

public struct PauseMeetingIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Pause recording"
    public static let openAppWhenRun = false
    @Parameter(title: "Recording ID") var recordingId: String
    public init() {}
    init(recordingId: UUID) { self.recordingId = recordingId.uuidString }
    public func perform() async throws -> some IntentResult {
        await MeetingCommands.send("pause", recordingId: recordingId)
        return .result()
    }
}

public struct ResumeMeetingIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Resume recording"
    public static let openAppWhenRun = false
    @Parameter(title: "Recording ID") var recordingId: String
    public init() {}
    init(recordingId: UUID) { self.recordingId = recordingId.uuidString }
    public func perform() async throws -> some IntentResult {
        await MeetingCommands.send("resume", recordingId: recordingId)
        return .result()
    }
}

public struct MuteMeetingIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Change microphone state"
    public static let openAppWhenRun = false
    @Parameter(title: "Recording ID") var recordingId: String
    @Parameter(title: "Muted") var muted: Bool
    public init() {}
    init(recordingId: UUID, muted: Bool) {
        self.recordingId = recordingId.uuidString
        self.muted = muted
    }
    public func perform() async throws -> some IntentResult {
        await MeetingCommands.send(muted ? "mute" : "unmute", recordingId: recordingId)
        return .result()
    }
}

public struct StopMeetingIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Stop and save"
    public static let openAppWhenRun = false
    @Parameter(title: "Recording ID") var recordingId: String
    public init() {}
    init(recordingId: UUID) { self.recordingId = recordingId.uuidString }
    public func perform() async throws -> some IntentResult {
        await MeetingCommands.send("stop", recordingId: recordingId)
        return .result()
    }
}
