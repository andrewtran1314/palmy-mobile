import ActivityKit
import Foundation

/// Live Activity for an in-progress meeting recording. The app pushes a new
/// ContentState every few seconds; the clock ticks on its own via
/// `Text(timerInterval:)` so it stays right between updates.
public struct MeetingActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        /// "recording" | "paused" | "saving" | "ready".
        public var phase: String
        /// Recording start of the current run — feeds
        /// `Text(timerInterval:)` while `phase == "recording"`.
        public var startedAt: Date
        /// Frozen elapsed seconds shown while `phase == "paused"`.
        public var pausedElapsed: TimeInterval
        /// Latest transcript line, truncated head.
        public var lastLine: String
        /// "Notes ready" extras for the finished state.
        public var durationSeconds: Int
        public var todoCount: Int
        public var muted: Bool?
        public var transcriptionPending: Bool?

        public var canControl: Bool { phase == "recording" || phase == "paused" }

        public init(phase: String = "recording", startedAt: Date = Date(),
                    pausedElapsed: TimeInterval = 0, lastLine: String = "",
                    durationSeconds: Int = 0, todoCount: Int = 0, muted: Bool? = nil,
                    transcriptionPending: Bool? = nil) {
            self.phase = phase
            self.startedAt = startedAt
            self.pausedElapsed = pausedElapsed
            self.lastLine = lastLine
            self.durationSeconds = durationSeconds
            self.todoCount = todoCount
            self.muted = muted
            self.transcriptionPending = transcriptionPending
        }
    }

    /// Fixed at start — the meeting title.
    public var title: String
    public var recordingId: UUID?
    public var itemId: UUID?

    public init(title: String, recordingId: UUID? = nil, itemId: UUID? = nil) {
        self.title = title
        self.recordingId = recordingId
        self.itemId = itemId
    }
}

struct MeetingActivityRoute {
    let recordingId: UUID?
    let itemId: UUID?

    init(recordingId: UUID?, itemId: UUID?) {
        self.recordingId = recordingId
        self.itemId = itemId
    }

    init(url: URL) {
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        recordingId = query?.first(where: { $0.name == "recording" })?.value.flatMap(UUID.init(uuidString:))
        itemId = query?.first(where: { $0.name == "item" })?.value.flatMap(UUID.init(uuidString:))
    }

    var url: URL {
        var components = URLComponents()
        components.scheme = "palmy"
        components.host = "notetaker"
        components.queryItems = [
            recordingId.map { URLQueryItem(name: "recording", value: $0.uuidString) },
            itemId.map { URLQueryItem(name: "item", value: $0.uuidString) },
        ].compactMap { $0 }
        return components.url!
    }
}
