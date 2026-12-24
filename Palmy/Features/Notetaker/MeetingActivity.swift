import ActivityKit
import Foundation
import UserNotifications

/// Owns the ActivityKit activity for a running MeetingRecorder. Updates are
/// cheap (a few seconds apart — the clock ticks by itself).
@MainActor
final class MeetingActivity {
    private var activity: Activity<MeetingActivityAttributes>?

    private var phaseTask: Task<Void, Never>?

    func start(title: String, recorder: MeetingRecorder) {
        guard activity == nil, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let attrs = MeetingActivityAttributes(title: title, recordingId: recorder.recordingId, itemId: recorder.meetingId)
        let state = state(for: recorder)
        activity = try? Activity.request(attributes: attrs, content: .init(state: state, staleDate: staleDate(for: state)))
    }

    func update(recorder: MeetingRecorder) {
        guard let activity else { return }
        publish(state(for: recorder), to: activity)
    }

    func waitForUpdate() async {
        await phaseTask?.value
    }

    private func state(for recorder: MeetingRecorder) -> MeetingActivityAttributes.ContentState {
        MeetingActivityAttributes.ContentState(
            phase: recorder.phase == .paused ? "paused" : "recording",
            startedAt: recorder.startedAt ?? Date(),
            pausedElapsed: recorder.accumulatedSeconds,
            lastLine: recorder.muted ? "" : String(recorder.lastLine.suffix(80)),
            muted: recorder.muted)
    }

    func saving(durationSeconds: Int) {
        guard let activity else { return }
        publish(.init(phase: "saving", durationSeconds: durationSeconds), to: activity)
    }

    private func publish(_ state: MeetingActivityAttributes.ContentState, to activity: Activity<MeetingActivityAttributes>) {
        let previous = phaseTask
        phaseTask = Task {
            await previous?.value
            await activity.update(.init(state: state, staleDate: staleDate(for: state)))
        }
    }

    private func staleDate(for state: MeetingActivityAttributes.ContentState) -> Date? {
        state.phase == "paused" ? nil : .now.addingTimeInterval(90)
    }

    func finish(durationSeconds: Int, transcriptionPending: Bool) {
        guard let activity else { return }
        let state = MeetingActivityAttributes.ContentState(
            phase: "ready", durationSeconds: durationSeconds, transcriptionPending: transcriptionPending)
        let previous = phaseTask
        Task {
            await previous?.value
            await activity.end(.init(state: state, staleDate: nil),
                               dismissalPolicy: .after(Date().addingTimeInterval(8 * 60)))
        }
        phaseTask = nil
        self.activity = nil
    }

    func cancel() {
        guard let activity else { return }
        let previous = phaseTask
        Task {
            await previous?.value
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        phaseTask = nil
        self.activity = nil
    }

    /// The user tapped the parked "Meeting saved" banner — it deep-linked
    /// into the app, so its reminder job is done. Re-ending an ended
    /// activity collapses the scheduled dismissal window to now.
    static func dismissSaved(itemId: UUID? = nil) {
        for activity in Activity<MeetingActivityAttributes>.activities {
            guard activity.content.state.phase == "ready",
                  itemId == nil || activity.attributes.itemId == itemId else { continue }
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }

    /// End any activity left running when the app was killed mid-recording —
    /// the recorder is gone, so there's nothing to resume.
    static func discardAll() {
        for activity in Activity<MeetingActivityAttributes>.activities {
            if activity.content.state.phase != "ready" {
                Task { await activity.end(nil, dismissalPolicy: .immediate) }
            }
        }
        Task {
            let center = UNUserNotificationCenter.current()
            let prefix = "meeting-inactivity-"
            let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(prefix) }
            let delivered = await center.deliveredNotifications().map(\.request.identifier).filter { $0.hasPrefix(prefix) }
            center.removePendingNotificationRequests(withIdentifiers: pending)
            center.removeDeliveredNotifications(withIdentifiers: delivered)
        }
    }
}
