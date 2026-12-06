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

        public init(phase: String = "recording", startedAt: Date = Date(),
                    pausedElapsed: TimeInterval = 0, lastLine: String = "",
                    durationSeconds: Int = 0, todoCount: Int = 0) {
            self.phase = phase
            self.startedAt = startedAt
            self.pausedElapsed = pausedElapsed
            self.lastLine = lastLine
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
