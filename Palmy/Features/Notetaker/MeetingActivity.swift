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
            startedAt: recorder.startedAt ?? Date(),
            elapsedBeforeStart: recorder.startedAt == nil ? recorder.elapsed : 0,
            paused: recorder.phase == .paused,
            lastLine: String(recorder.lastLine.suffix(80)),
            phase: "recording")
        Task { await activity.update(.init(state: state, staleDate: nil)) }
    }

    /// "Notes ready" lingers briefly, then the activity ends.
    func finish(durationSeconds: Int, todoCount: Int) {
        guard let activity else { return }
        let state = MeetingActivityAttributes.ContentState(
            startedAt: Date(), phase: "ready",
            durationSeconds: durationSeconds, todoCount: todoCount)
        Task {
            await activity.update(.init(state: state, staleDate: nil))
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            await activity.end(.init(state: state, staleDate: nil),
                               dismissalPolicy: .default)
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
