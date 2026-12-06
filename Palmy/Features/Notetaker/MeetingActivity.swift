import ActivityKit
import Foundation

/// Owns the ActivityKit activity for a running MeetingRecorder. Updates are
/// cheap (a few seconds apart — the clock ticks by itself).
@MainActor
final class MeetingActivity {
    private var activity: Activity<MeetingActivityAttributes>?

    func start(title: String, startedAt: Date) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let attrs = MeetingActivityAttributes(title: title)
        let state = MeetingActivityAttributes.ContentState(startedAt: startedAt)
        activity = try? Activity.request(attributes: attrs, content: .init(state: state, staleDate: nil))
    }

    func update(recorder: MeetingRecorder) {
        guard let activity else { return }
        let state = MeetingActivityAttributes.ContentState(
            phase: recorder.phase == .paused ? "paused" : "recording",
            startedAt: recorder.startedAt ?? Date(),
            pausedElapsed: recorder.accumulatedSeconds,
            lastLine: String(recorder.lastLine.suffix(80)))
        Task { await activity.update(.init(state: state, staleDate: nil)) }
    }

    /// "Saving…" while the meeting item is written, then "Notes ready".
    func saving() {
        guard let activity else { return }
        var state = activity.content.state
        state.phase = "saving"
        Task { await activity.update(.init(state: state, staleDate: nil)) }
    }

    /// "Notes ready" lingers briefly, then the activity ends.
    func finish(durationSeconds: Int, todoCount: Int) {
        guard let activity else { return }
        let state = MeetingActivityAttributes.ContentState(
            phase: "ready", durationSeconds: durationSeconds, todoCount: todoCount)
        Task {
            await activity.update(.init(state: state, staleDate: nil))
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            await activity.end(.init(state: state, staleDate: nil),
                               dismissalPolicy: .after(Date().addingTimeInterval(8 * 60)))
        }
        self.activity = nil
    }

    func cancel() {
        guard let activity else { return }
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
        self.activity = nil
    }

    /// End any activity left running when the app was killed mid-recording —
    /// the recorder is gone, so there's nothing to resume.
    static func discardAll() {
        for activity in Activity<MeetingActivityAttributes>.activities {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }
}
