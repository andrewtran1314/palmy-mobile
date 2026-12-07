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
    /// Bumped after a meeting lands in the store — lists reload on it
    /// (`active`/`presented` already flipped before the async save runs).
    var savedCount = 0

    @ObservationIgnored weak var env: AppEnvironment?
    @ObservationIgnored private var activity = MeetingActivity()
    @ObservationIgnored private var monitor: Timer?
    @ObservationIgnored private var lastPhase: MeetingRecorder.Phase = .idle

    var active: Bool {
        recorder?.phase == .recording || recorder?.phase == .paused
    }

    /// Meeting id the finished recording should merge into (Resume) —
    /// nil creates a fresh item.
    private(set) var resumingItemId: UUID?
    /// Id of the last meeting saved — views push its detail after Stop.
    private(set) var lastSavedId: UUID?

    /// Setup sheet confirmed: create the recorder and present the screen.
    /// RecordingView.onAppear starts it once the cover is up.
    func begin(title: String, locale: Locale) {
        resumingItemId = nil
        begin(title: title, locale: locale, resuming: nil, baseSeconds: 0)
    }

    /// Resume recording INTO an existing meeting: the recorder's time base
    /// continues from the stored duration, and finish() merges the new
    /// segments into the same item.
    func begin(title: String, locale: Locale,
               resuming itemId: UUID?, baseSeconds: TimeInterval) {
        resumingItemId = itemId
        self.title = title
        let rec = MeetingRecorder(locale: locale, resuming: itemId,
                                  baseSeconds: baseSeconds)
        rec.isOnline = { [weak self] in self?.env?.isOnline ?? true }
        rec.sttTokenFetcher = { [weak self] in
            guard let cred = try? await self?.env?.extraction
                .sttCredential(providers: ["deepgram"]),
                  case .deepgram(let token) = cred else { return nil }
            return token
        }
        recorder = rec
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
        rec.updateConnectivity()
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

    /// Set or clear the hidden `transcription.pending` marker, preserving
    /// the item's other fields (setFields replaces them wholesale).
    static func setTranscriptionPending(env: AppEnvironment, itemId: UUID,
                                        pending: Bool) {
        var fields = (try? env.repo.fields(itemId: itemId)) ?? []
        fields.removeAll { $0.key == MeetingItem.transcriptionPendingKey }
        if pending {
            let now = env.now()
            fields.append(ExtractedField(
                id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                deviceId: env.deviceId, itemId: itemId,
                key: MeetingItem.transcriptionPendingKey, value: "1",
                valueType: .text, confidence: 1, origin: .user))
        }
        try? env.repo.setFields(itemId: itemId, fields)
    }

    /// Launch recovery: pending-audio dirs left by a killed recording are
    /// batch-transcribed and merged into the meeting item — which already
    /// exists (id == meetingId) when the recording was stopped normally.
    /// The dir is deleted only after the DB write succeeds; segment files
    /// that fail transcription keep the audio + the `transcription.pending`
    /// marker for the DeferredTranscriber. `excluding` skips the meetingId
    /// of a recording still in flight.
    static func recoverPendingMeetings(
        env: AppEnvironment, excluding activeId: UUID? = nil,
        transcribe: ((PendingAudioWriter.SegmentFile) async -> [MeetingSegment]?)? = nil
    ) async {
        let ids = PendingAudioWriter.strandedMeetingIds()
            .filter { $0 != activeId }
        guard !ids.isEmpty else { return }
        let id = AppPrefs.dictationLocale
        let tr = MeetingBatchTranscriber(
            locale: id.isEmpty ? .current : Locale(identifier: id))
        let transcribe = transcribe ?? { await tr.transcribe($0) }
        for meetingId in ids {
            // Marked items belong to the DeferredTranscriber (cloud first).
            if ((try? env.repo.fields(itemId: meetingId)) ?? [])
                .contains(where: { $0.key == MeetingItem.transcriptionPendingKey }) {
                continue
            }
            var segs: [MeetingSegment] = []
            var filesLeft = 0
            for f in PendingAudioWriter.strandedSegments(meetingId: meetingId) {
                if let s = await transcribe(f) { segs.append(contentsOf: s) }
                else { filesLeft += 1 }
            }
            let now = env.now()
            if var existing = try? env.repo.item(id: meetingId), existing.deletedAt == nil {
                // Normal stop already wrote the item — merge the new lines
                // and refresh the pending marker. Files that still fail
                // keep their audio + claim for the DeferredTranscriber.
                if !segs.isEmpty {
                    existing.rawText = MeetingTranscript.render(
                        MeetingTranscript.merged(rawText: existing.rawText, with: segs))
                    existing.updatedAt = now
                    try? env.repo.update(existing)
                }
                Self.setTranscriptionPending(env: env, itemId: meetingId,
                                             pending: filesLeft > 0)
                if filesLeft == 0 {
                    try? FileManager.default.removeItem(
                        at: PendingAudioWriter.pendingDirectory(meetingId: meetingId))
                    try? await env.queue.enqueueExtract(itemId: meetingId)
                }
                continue
            }
            // No item (killed mid-recording): if nothing transcribed yet,
            // keep the audio for the next launch.
            guard !segs.isEmpty else { continue }
            segs.sort { $0.seconds < $1.seconds }
            let item = Item(id: meetingId, createdAt: now, updatedAt: now,
                            deletedAt: nil, deviceId: env.deviceId,
                            source: .meeting, kind: .meeting, title: "",
                            summary: "",
                            rawText: MeetingTranscript.render(segs),
                            language: nil, status: .captured,
                            contentHash: nil, duplicateOf: nil)
            guard (try? env.repo.insert(item, attachments: [])) != nil else { continue }
            var fields = [ExtractedField(id: UUID(), createdAt: now, updatedAt: now,
                                         deletedAt: nil, deviceId: env.deviceId,
                                         itemId: item.id, key: "durationSeconds",
                                         value: String(segs.last!.seconds),
                                         valueType: .text, confidence: 1,
                                         origin: .user)]
            if filesLeft > 0 {
                fields.append(ExtractedField(
                    id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                    deviceId: env.deviceId, itemId: item.id,
                    key: MeetingItem.transcriptionPendingKey, value: "1",
                    valueType: .text, confidence: 1, origin: .user))
            }
            try? env.repo.setFields(itemId: item.id, fields)
            if filesLeft == 0 {
                try? FileManager.default.removeItem(
                    at: PendingAudioWriter.pendingDirectory(meetingId: meetingId))
                try? await env.queue.enqueueExtract(itemId: item.id)
            }
        }
    }

    private func finishAsync(_ rec: MeetingRecorder) async {
        guard let env else { return }
        await rec.drainPendingForStop()
        activity.finish(durationSeconds: Int(rec.elapsed), todoCount: 0)
        let now = env.now()
        // Untranscribed segment files stay in pending-audio/<meetingId>;
        // the item carries the marker so nothing settles it early, and the
        // DeferredTranscriber finishes the transcript + extract later.
        let pendingAudio = rec.hasPendingAudio
        if resumingItemId == rec.meetingId,
           var existing = try? env.repo.item(id: rec.meetingId),
           existing.deletedAt == nil {
            // Resume: merge the new utterances into the same meeting and
            // regenerate the summary/extract from the fuller transcript.
            let newSegs = MeetingTranscript.segments(from: rec.transcript)
            existing.rawText = MeetingTranscript.render(
                MeetingTranscript.merged(rawText: existing.rawText,
                                         with: newSegs))
            existing.updatedAt = now
            try? env.repo.update(existing)
            var fields = (try? env.repo.fields(itemId: existing.id)) ?? []
            fields.removeAll { $0.key == "durationSeconds" }
            fields.append(ExtractedField(
                id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                deviceId: env.deviceId, itemId: existing.id,
                key: "durationSeconds", value: String(Int(rec.elapsed)),
                valueType: .text, confidence: 1, origin: .user))
            if pendingAudio {
                fields.append(ExtractedField(
                    id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                    deviceId: env.deviceId, itemId: existing.id,
                    key: MeetingItem.transcriptionPendingKey, value: "1",
                    valueType: .text, confidence: 1, origin: .user))
            }
            try? env.repo.setFields(itemId: existing.id, fields)
            Task {
                if pendingAudio {
                    env.scheduleTranscriptionTaskIfPending()
                    await env.runDeferredTranscription()
                } else {
                    try? await env.queue.enqueueExtract(itemId: existing.id)
                    await env.queue.drain()
                }
                await env.refreshUsage()
            }
            monitor?.invalidate(); monitor = nil
            recorder = nil
            presented = false
            resumingItemId = nil
            lastSavedId = existing.id
            savedCount += 1
            return
        }
        let item = Item(id: rec.meetingId, createdAt: now, updatedAt: now,
                        deletedAt: nil,
                        deviceId: env.deviceId, source: .meeting, kind: .meeting,
                        title: title, summary: "", rawText: rec.transcript,
                        language: nil, status: .captured,
                        contentHash: nil, duplicateOf: nil)
        try? env.repo.insert(item, attachments: [])
        var fields = [ExtractedField(
            id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
            deviceId: env.deviceId, itemId: item.id,
            key: "durationSeconds", value: String(Int(rec.elapsed)),
            valueType: .text, confidence: 1, origin: .user)]
        if pendingAudio {
            fields.append(ExtractedField(
                id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                deviceId: env.deviceId, itemId: item.id,
                key: MeetingItem.transcriptionPendingKey, value: "1",
                valueType: .text, confidence: 1, origin: .user))
        }
        try? env.repo.setFields(itemId: item.id, fields)
        Task {
            if pendingAudio {
                env.scheduleTranscriptionTaskIfPending()
                await env.runDeferredTranscription()
            } else {
                try? await env.queue.enqueueExtract(itemId: item.id)
                await env.queue.drain()
            }
            await env.refreshUsage()
        }
        monitor?.invalidate(); monitor = nil
        recorder = nil
        presented = false
        resumingItemId = nil
        lastSavedId = item.id
        savedCount += 1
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
