import ActivityKit
import Foundation

/// Live Activity for an in-progress meeting recording. The app pushes a new
/// ContentState every few seconds; the clock ticks on its own via
/// `Text(timerInterval:)` so it stays right between updates.
public struct MeetingActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        /// Recording start — feeds `Text(timerInterval: start...now)`.
        public var startedAt: Date
        /// Accumulated seconds before the current run segment (pause-aware).
        /// When `paused`, the UI shows this frozen value instead of the timer.
        public var elapsedBeforeStart: TimeInterval
        public var paused: Bool
        /// Latest transcript line, truncated head.
        public var lastLine: String
        /// "recording" | "ready" — "ready" shows briefly after Stop.
        public var phase: String
        /// "Meeting notes ready" extras for the finished state.
        public var durationSeconds: Int
        public var todoCount: Int

        public init(startedAt: Date, elapsedBeforeStart: TimeInterval = 0,
                    paused: Bool = false, lastLine: String = "",
                    phase: String = "recording",
                    durationSeconds: Int = 0, todoCount: Int = 0) {
            self.startedAt = startedAt
            self.elapsedBeforeStart = elapsedBeforeStart
            self.paused = paused
            self.lastLine = lastLine
            self.phase = phase
            self.durationSeconds = durationSeconds
            self.todoCount = todoCount
        }
    }

    /// Fixed at start — the meeting title.
    public var title: String

    public init(title: String) {
        self.title = title
    }
}
