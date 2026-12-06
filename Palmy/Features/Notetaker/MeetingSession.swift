import Foundation
import Observation
import PalmyCore
import SwiftUI

/// App-level owner of an in-progress meeting recording. The recorder, the
/// Live Activity and the finish→save flow live here, so minimizing the
/// recording screen never tears anything down. RootView holds the session
/// and injects it into the environment.
@Observable
@MainActor
final class MeetingSession {
    /// Live recorder for the current meeting; nil when idle.
    private(set) var recorder: MeetingRecorder?
    var title = ""
    /// The full-screen recording cover is up.
    var presented = false

    @ObservationIgnored weak var env: AppEnvironment?
    @ObservationIgnored private var activity = MeetingActivity()
    @ObservationIgnored private var monitor: Timer?
    @ObservationIgnored private var lastPhase: MeetingRecorder.Phase = .idle

    var active: Bool {
        recorder?.phase == .recording || recorder?.phase == .paused
    }

    /// Setup sheet confirmed: create the recorder and present the screen.
    /// RecordingView.onAppear starts it once the cover is up.
    func begin(title: String, locale: Locale) {
        self.title = title
        recorder = MeetingRecorder(locale: locale)
        lastPhase = .idle
        presented = true
        activity.start(title: title, startedAt: Date())
        monitor?.invalidate()
        monitor = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    /// Last time the Live Activity got a transcript-line refresh — lines
    /// repost at most every 10 s, phase changes always push.
    @ObservationIgnored private var lastActivityLinePush = Date.distantPast

    /// Poll the recorder: keep the Live Activity in sync and run the
    /// finish→save flow as soon as the meeting stops — works even when the
    /// recording screen is minimized or stopped from the pill.
    private func tick() {
        guard let rec = recorder else { monitor?.invalidate(); monitor = nil; return }
        if rec.phase != lastPhase {
            lastPhase = rec.phase
            lastActivityLinePush = Date()
            switch rec.phase {
            case .stopped:
                activity.saving()
                finish(rec)
                return
            default:
                activity.update(recorder: rec)
            }
        } else if rec.phase == .recording || rec.phase == .paused,
                  Date().timeIntervalSince(lastActivityLinePush) >= 10 {
            lastActivityLinePush = Date()
            activity.update(recorder: rec)
        }
    }

    /// Stop → meeting item with the timestamped transcript + AI read.
    /// Deferred segments flush first so nothing spoken while minimized is lost.
    private func finish(_ rec: MeetingRecorder) {
        Task { await finishAsync(rec) }
    }

    /// Sign-out hook: stop an active recording and await its save so the
    /// meeting lands in the OLD account's store before the rebind.
    func stopAndSave() async {
        guard let rec = recorder, active else { return }
        // Mark stopped + kill the monitor first so tick can't race a
        // second finish().
        lastPhase = .stopped
        monitor?.invalidate(); monitor = nil
        rec.stop()
        await finishAsync(rec)
    }

    /// Launch recovery: pending-audio dirs left by a killed recording are
    /// batch-transcribed and finalized into meeting items, then removed.
    /// Runs per store bind — recovered dirs are deleted so it never
    /// double-creates; a dir where nothing transcribes stays for the next
    /// launch.
    static func recoverPendingMeetings(env: AppEnvironment) async {
        let ids = PendingAudioWriter.strandedMeetingIds()
        guard !ids.isEmpty else { return }
        let id = AppPrefs.dictationLocale
        let tr = MeetingBatchTranscriber(
            locale: id.isEmpty ? .current : Locale(identifier: id))
        for meetingId in ids {
            var segs: [MeetingSegment] = []
            for f in PendingAudioWriter.strandedSegments(meetingId: meetingId) {
                if let s = await tr.transcribe(f) { segs.append(contentsOf: s) }
            }
            // All failed → keep the audio for the next launch.
            guard !segs.isEmpty else { continue }
            segs.sort { $0.seconds < $1.seconds }
            let now = env.now()
            let item = Item(id: meetingId, createdAt: now, updatedAt: now,
                            deletedAt: nil, deviceId: env.deviceId,
                            source: .meeting, kind: .meeting, title: "",
                            summary: "",
                            rawText: MeetingTranscript.render(segs),
                            language: nil, status: .captured,
                            contentHash: nil, duplicateOf: nil)
            try? env.repo.insert(item, attachments: [])
            if let last = segs.last {
                try? env.repo.setFields(itemId: item.id, [
                    ExtractedField(id: UUID(), createdAt: now, updatedAt: now,
                                   deletedAt: nil, deviceId: env.deviceId,
                                   itemId: item.id, key: "durationSeconds",
                                   value: String(last.seconds),
                                   valueType: .text, confidence: 1, origin: .user),
                ])
            }
            try? FileManager.default.removeItem(
                at: PendingAudioWriter.pendingDirectory(meetingId: meetingId))
            try? await env.queue.enqueueExtract(itemId: item.id)
        }
    }

    private func finishAsync(_ rec: MeetingRecorder) async {
        guard let env else { return }
        await rec.drainPendingForStop()
        activity.finish(durationSeconds: Int(rec.elapsed), todoCount: 0)
        let now = env.now()
        let item = Item(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                        deviceId: env.deviceId, source: .meeting, kind: .meeting,
                        title: title, summary: "", rawText: rec.transcript,
                        language: nil, status: .captured,
                        contentHash: nil, duplicateOf: nil)
        try? env.repo.insert(item, attachments: [])
        try? env.repo.setFields(itemId: item.id, [
            ExtractedField(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                           deviceId: env.deviceId, itemId: item.id,
                           key: "durationSeconds", value: String(Int(rec.elapsed)),
                           valueType: .text, confidence: 1, origin: .user),
        ])
        Task {
            try? await env.queue.enqueueExtract(itemId: item.id)
            await env.queue.drain()
            await env.refreshUsage()
        }
        monitor?.invalidate(); monitor = nil
        recorder = nil
        presented = false
    }
}

/// Persistent pill above the tab bar while a minimized recording runs:
/// accent dot, "Recording · m:ss" / "Paused · m:ss", compact stop button.
/// Tap reopens the recording screen.
struct RecordingPill: View {
    let recorder: MeetingRecorder
    let onTap: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(recorder.phase == .paused ? PalmyTheme.fgMuted : PalmyTheme.danger)
                .frame(width: 8, height: 8)
            clock
                .font(PalmyFont.footnote.monospacedDigit())
                .foregroundStyle(PalmyTheme.fg)
            Button { recorder.stop() } label: {
                Image(systemName: "stop.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(PalmyTheme.onAccent)
                    .frame(width: 24, height: 24)
                    .background(PalmyTheme.danger, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("pillStop")
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .frame(height: 40)
        .background(PalmyTheme.surface, in: Capsule())
        .overlay(Capsule().strokeBorder(PalmyTheme.border, lineWidth: 1))
        .shadow(color: PalmyTheme.fg.opacity(0.08), radius: 6, y: 2)
        .contentShape(Capsule())
        .onTapGesture(perform: onTap)
        .accessibilityIdentifier("recordingPill")
    }

    /// Ticking "Recording · m:ss" from a timerInterval Text (no state ticks
    /// needed) or a frozen "Paused · m:ss" from the banked elapsed.
    @ViewBuilder private var clock: some View {
        if recorder.phase == .paused {
            let s = Int(recorder.elapsed)
            Text("Paused · \(String(format: "%d:%02d", s / 60, s % 60))")
        } else if let started = recorder.startedAt {
            Text("Recording · ") + Text(timerInterval: started...Date.distantFuture,
                                       countsDown: false)
        } else {
            Text("Recording · 0:00")
        }
    }
}
