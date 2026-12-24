import AVFoundation
import Foundation
import Observation
import PalmyCore
import SwiftUI
import UIKit
import UserNotifications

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
    @ObservationIgnored var voiceReporter: ((Int) -> Void)?
    @ObservationIgnored private var activity = MeetingActivity()
    @ObservationIgnored private var liveAsk: MeetingAskViewModel?
    @ObservationIgnored private var monitor: Timer?
    @ObservationIgnored private var lastPhase: MeetingRecorder.Phase = .idle
    @ObservationIgnored private var backgroundSaveTask: UIBackgroundTaskIdentifier = .invalid

    var active: Bool {
        recorder?.phase == .recording || recorder?.phase == .paused
    }

    func askWhileRecording() -> MeetingAskViewModel? {
        guard let recorder, let env, active else { return nil }
        if let liveAsk { return liveAsk }
        let model = MeetingAskViewModel(env: env, recorder: recorder, title: title)
        liveAsk = model
        return model
    }

    private func closeLiveAsk() {
        liveAsk?.closeLiveSession()
        liveAsk = nil
    }

    /// Meeting id the finished recording should merge into (Resume) —
    /// nil creates a fresh item.
    private(set) var resumingItemId: UUID?
    /// Id of the last meeting saved — views push its detail after Stop.
    private(set) var lastSavedId: UUID?

    /// Resume recording INTO an existing meeting: the recorder's time base
    /// continues from the stored duration, and finish() merges the new
    /// segments into the same item.
    func begin(title: String, language: MeetingSpeechLanguage,
               resuming itemId: UUID? = nil, baseSeconds: TimeInterval = 0) {
        guard recorder == nil else { return }
        resumingItemId = itemId
        self.title = title
        let rec = MeetingRecorder(language: language, title: title, resuming: itemId,
                                  baseSeconds: baseSeconds)
        rec.unreliableConnection = { [weak self] in
            // Only a real drop defers the whole take: `isConstrained` blips
            // (Low Data Mode, VPN handoffs) must not kill a healthy stream
            // — deferred mode is sticky and would re-transcribe everything.
            guard let env = self?.env else { return false }
            return !env.isOnline
        }
        rec.sttTokenFetcher = { [weak self] in
            // Soniox first: its strict language hints can't flip into an
            // unrelated language like Deepgram's bias-only hints can.
            #if DEBUG
            if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-PalmySonioxKey"),
               ProcessInfo.processInfo.arguments.indices.contains(i + 1) {
                return .soniox(apiKey: ProcessInfo.processInfo.arguments[i + 1])
            }
            #endif
            return try? await self?.env?.extraction
                .sttCredential(providers: ["soniox", "deepgram"])
        }
        rec.polishOperation = { [weak self] text in try await self?.env?.polishSpeech(text) }
        rec.stitchOperation = { [weak self] window in try await self?.env?.stitchSpeech(window) }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-PalmyFakeMeetingStitch") {
            rec.unreliableConnection = { false }
            rec.polishOperation = nil
            rec.stitchOperation = { window in
                try await Task.sleep(for: .milliseconds(300))
                switch window.text {
                case "by Friday.":
                    return .init(action: .merge, text: "We need the report by Friday.")
                case "The budget is approved":
                    return .init(action: .keep, text: "The budget is approved.")
                default:
                    return .init(action: .merge, text: window.previous + " " + window.text)
                }
            }
        }
        #endif
        rec.onInactivityChange = { [weak self, weak rec] pending in
            guard let rec else { return }
            self?.updateInactivityNotification(recordingId: rec.recordingId, pending: pending)
        }
        rec.onStopped = { [weak self, weak rec] in
            if let rec { self?.finish(rec) }
        }
        rec.onStarted = { [weak self, weak rec] in
            guard let self, let rec else { return }
            self.activity.start(title: title, recorder: rec)
            MeetingCommands.register(recordingId: rec.recordingId) { [weak self, weak rec] command in
                guard let self, let rec else { return }
                rec.handleCommand(command)
                if rec.phase != .stopped {
                    self.lastPhase = rec.phase
                    self.lastActivityMuted = rec.muted
                    self.activity.update(recorder: rec)
                }
                await self.activity.waitForUpdate()
            }
        }
        recorder = rec
        lastPhase = .idle
        presented = true
        monitor?.invalidate()
        monitor = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func updateInactivityNotification(recordingId: UUID, pending: Bool) {
        let center = UNUserNotificationCenter.current()
        let key = "meeting-inactivity-\(recordingId)"
        if !pending {
            center.removePendingNotificationRequests(withIdentifiers: [key])
            center.removeDeliveredNotifications(withIdentifiers: [key])
            return
        }
        guard UIApplication.shared.applicationState != .active else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Still recording?")
        content.body = String(localized: "If there’s no response or speech, Palmy will stop and save this meeting.")
        content.categoryIdentifier = "meeting-inactivity"
        content.sound = .default
        content.userInfo = ["meetingRecordingId": recordingId.uuidString]
        Task {
            try? await center.add(UNNotificationRequest(identifier: key, content: content, trigger: nil))
            if recorder?.recordingId != recordingId || recorder?.awaitingInactivityResponse != true {
                center.removeDeliveredNotifications(withIdentifiers: [key])
            }
        }
    }

    /// Last time the Live Activity got a transcript-line refresh — lines
    /// repost at most every 10 s, phase changes always push.
    @ObservationIgnored private var lastActivityLinePush = Date.distantPast
    @ObservationIgnored private var lastActivityMuted = false

    /// Poll the recorder: keep the Live Activity in sync and run the
    /// finish→save flow as soon as the meeting stops — works even when the
    /// recording screen is minimized or stopped from the pill.
    private func tick() {
        guard let rec = recorder else { monitor?.invalidate(); monitor = nil; return }
        if rec.phase == .stopped {
            finish(rec)
            return
        }
        rec.updateConnectivity()
        if rec.phase != lastPhase || lastActivityMuted != rec.muted {
            let wasIdle = lastPhase == .idle
            lastPhase = rec.phase
            lastActivityMuted = rec.muted
            lastActivityLinePush = Date()
            if wasIdle { activity.start(title: title, recorder: rec) }
            else { activity.update(recorder: rec) }
        } else if rec.phase == .recording || rec.phase == .paused,
                  Date().timeIntervalSince(lastActivityLinePush) >= 10 {
            lastActivityLinePush = Date()
            activity.update(recorder: rec)
        }
    }

    /// Stop → meeting item with the timestamped transcript + AI read.
    /// Deferred segments flush first so nothing spoken while minimized is lost.
    private func finish(_ rec: MeetingRecorder) {
        guard lastPhase != .stopped else { return }
        lastPhase = .stopped
        closeLiveAsk()
        MeetingCommands.clear(recordingId: rec.recordingId)
        monitor?.invalidate()
        monitor = nil
        activity.saving(durationSeconds: rec.storedDuration)
        backgroundSaveTask = UIApplication.shared.beginBackgroundTask(withName: "Save meeting") { [weak self] in
            Task { @MainActor in self?.endBackgroundSave() }
        }
        Task {
            defer { endBackgroundSave() }
            await finishAsync(rec)
        }
    }

    private func endBackgroundSave() {
        guard backgroundSaveTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundSaveTask)
        backgroundSaveTask = .invalid
    }

    /// Sign-out hook: stop an active recording and await its save so the
    /// meeting lands in the OLD account's store before the rebind.
    func stopAndSave() async {
        guard let rec = recorder, active else { return }
        // Mark stopped + kill the monitor first so tick can't race a
        // second finish().
        lastPhase = .stopped
        closeLiveAsk()
        monitor?.invalidate(); monitor = nil
        rec.stop()
        MeetingCommands.clear(recordingId: rec.recordingId)
        activity.saving(durationSeconds: rec.storedDuration)
        await finishAsync(rec)
    }

    func discard(_ rec: MeetingRecorder) {
        guard recorder === rec, active else { return }
        // Hide this take from recovery before giving up control of the recording.
        // Its sibling takes belong to the previously saved meeting.
        lastPhase = .stopped
        closeLiveAsk()
        monitor?.invalidate()
        monitor = nil
        rec.stop(discarding: true)
        reportVoice(for: rec)
        do { try rec.discardAudio() }
        catch { NSLog("Could not remove a discarded meeting take") }
        activity.cancel()
        MeetingCommands.clear(recordingId: rec.recordingId)
        recorder = nil
        presented = false
        resumingItemId = nil
    }

    private func reportVoice(for rec: MeetingRecorder) {
        let seconds = rec.cloudVoiceSeconds
        guard seconds > 0 else { return }
        if let voiceReporter { voiceReporter(seconds) }
        else { env?.reportVoiceUsage(words: 0, seconds: seconds) }
    }

    /// Set or clear the hidden `transcription.pending`/`transcription.gapfill`
    /// marker, preserving the item's other fields (setFields replaces them
    /// wholesale). `gapfill` marks a well-covered take whose tail still
    /// needs filling — it must not block the summary.
    static func setTranscriptionPending(env: AppEnvironment, itemId: UUID,
                                        pending: Bool, reason: String = "recover",
                                        gapfill: Bool = false) {
        var fields = (try? env.repo.fields(itemId: itemId)) ?? []
        fields.removeAll { $0.key == MeetingItem.transcriptionPendingKey
            || $0.key == MeetingItem.transcriptionGapfillKey
            || $0.key == MeetingItem.transcriptionIncompleteKey }
        if pending {
            let now = env.now()
            fields.append(ExtractedField(
                id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                deviceId: env.deviceId, itemId: itemId,
                key: gapfill ? MeetingItem.transcriptionGapfillKey
                             : MeetingItem.transcriptionPendingKey,
                value: "1:\(reason)",
                valueType: .text, confidence: 1, origin: .user))
        }
        try? env.repo.setFields(itemId: itemId, fields)
    }

    /// Untranscribed stretch that justifies the re-transcribe prompt —
    /// 5 minutes of lost audio; anything shorter is stream lag or a
    /// blip the user never noticed.
    private static let gapPromptMinSeconds = 300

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
        recoverMeetingAudio(env: env, excluding: activeId)
        let ids = PendingAudioWriter.strandedMeetingIds()
            .filter { $0 != activeId }
        guard !ids.isEmpty else { return }
        let id = AppPrefs.dictationLocale
        let tr = MeetingBatchTranscriber(
            locale: id.isEmpty ? .current : Locale(identifier: id))
        let transcribe = transcribe ?? { file in await tr.transcribe(file) }
        for meetingId in ids {
            // Marked items belong to the DeferredTranscriber.
            if ((try? env.repo.fields(itemId: meetingId)) ?? [])
                .contains(where: { $0.key == MeetingItem.transcriptionPendingKey
                    || $0.key == MeetingItem.transcriptionGapfillKey }) {
                continue
            }
            var segs: [MeetingSegment] = []
            var filesLeft = 0
            var completed: [URL] = []
            for f in PendingAudioWriter.strandedSegments(meetingId: meetingId) {
                if let s = await transcribe(f) {
                    segs.append(contentsOf: s)
                    completed.append(f.url)
                } else { filesLeft += 1 }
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
                    guard (try? env.repo.update(existing)) != nil else { continue }
                }
                completed.forEach { try? FileManager.default.removeItem(at: $0) }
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
            completed.forEach { try? FileManager.default.removeItem(at: $0) }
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
                    key: MeetingItem.transcriptionPendingKey, value: "1:recover",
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

    static func recoverMeetingAudio(env: AppEnvironment, excluding activeId: UUID?) {
        let store = AccountStore.current
        let fm = FileManager.default
        let dirs = try? fm.contentsOfDirectory(at: MeetingAudioTake.root(in: store),
                                               includingPropertiesForKeys: nil)
        for dir in dirs ?? [] {
            guard let itemId = UUID(uuidString: dir.lastPathComponent), itemId != activeId else { continue }
            for var take in MeetingAudioTake.all(for: itemId, in: store) {
                let path = take.directory(for: itemId, in: store)
                if take.state == .ready {
                    if !take.isRetained(at: env.now()) { try? fm.removeItem(at: path) }
                    continue
                }
                if take.state == .recording {
                    let files = PendingAudioWriter.segments(in: path)
                    let usable = files.compactMap { file -> Double? in
                        guard let audio = try? AVAudioFile(forReading: file.url), audio.length > 0
                        else {
                            try? fm.removeItem(at: file.url)
                            return nil
                        }
                        return file.offsetSeconds + Double(audio.length) / audio.fileFormat.sampleRate
                    }
                    guard let end = usable.max() else {
                        try? fm.removeItem(at: path)
                        continue
                    }
                    take.end = Int(ceil(end))
                }
                let now = env.now()
                if (try? env.repo.item(id: itemId)) == nil {
                    let item = Item(id: itemId, createdAt: take.savedAt, updatedAt: now,
                                    deletedAt: nil, deviceId: env.deviceId, source: .meeting, kind: .meeting,
                                    title: take.title, summary: "", rawText: "", language: nil,
                                    status: .captured, contentHash: nil, duplicateOf: nil)
                    guard (try? env.repo.insert(item, attachments: [])) != nil else { continue }
                }
                var fields = (try? env.repo.fields(itemId: itemId)) ?? []
                let duration = fields.first { $0.key == "durationSeconds" }?.value
                if take.end > (Int(duration ?? "") ?? 0) {
                    fields.removeAll { $0.key == "durationSeconds" }
                    fields.append(ExtractedField(id: UUID(), createdAt: now, updatedAt: now,
                                                 deletedAt: nil, deviceId: env.deviceId, itemId: itemId,
                                                 key: "durationSeconds", value: String(take.end),
                                                 valueType: .text, confidence: 1, origin: .user))
                    try? env.repo.setFields(itemId: itemId, fields)
                }
                if !MeetingItem.hasTranscriptionPending(fields) {
                    setTranscriptionPending(env: env, itemId: itemId, pending: true)
                }
                if take.state == .recording {
                    take.state = .pending
                    try? take.save(in: path)
                }
            }
            if (try? fm.contentsOfDirectory(atPath: dir.path))?.isEmpty == true {
                try? fm.removeItem(at: dir)
            }
        }
    }

    private func finishAsync(_ rec: MeetingRecorder) async {
        guard let env else { activity.cancel(); return }
        await rec.finishStream()
        reportVoice(for: rec)
        let now = env.now()
        let pendingAudio = rec.pendingOfflineAudio
        // Only flag a mid-meeting gap worth offering a re-transcribe for —
        // a dropped stop tail or brief blip stays silent.
        let gapAudio = rec.gapAudio && MeetingTranscript.longestUncoveredGap(
            of: rec.transcript, end: rec.storedDuration) > Self.gapPromptMinSeconds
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
            let wroteItem = (try? env.repo.update(existing)) != nil
            var fields = (try? env.repo.fields(itemId: existing.id)) ?? []
            fields.removeAll {
                $0.key == "durationSeconds"
                    || ((pendingAudio || gapAudio)
                        && ($0.key == MeetingItem.transcriptionPendingKey
                            || $0.key == MeetingItem.transcriptionGapfillKey
                            || $0.key == MeetingItem.transcriptionIncompleteKey))
            }
            fields.append(ExtractedField(
                id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                deviceId: env.deviceId, itemId: existing.id,
                key: "durationSeconds", value: String(rec.storedDuration),
                valueType: .text, confidence: 1, origin: .user))
            if pendingAudio || gapAudio {
                fields.append(ExtractedField(
                    id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                    deviceId: env.deviceId, itemId: existing.id,
                    key: pendingAudio ? MeetingItem.transcriptionPendingKey
                                      : MeetingItem.transcriptionIncompleteKey,
                    value: "1:\(rec.deferReason ?? "deferred")",
                    valueType: .text, confidence: 1, origin: .user))
            }
            if wroteItem, (try? env.repo.setFields(itemId: existing.id, fields)) != nil {
                try? rec.finalizeAudio()
                activity.finish(durationSeconds: rec.storedDuration,
                                transcriptionPending: pendingAudio)
            } else {
                activity.cancel()
            }
            Task {
                if pendingAudio {
                    env.scheduleTranscriptionTaskIfPending()
                    env.runDeferredTranscription()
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
        let wroteItem = (try? env.repo.insert(item, attachments: [])) != nil
        var fields = [ExtractedField(
            id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
            deviceId: env.deviceId, itemId: item.id,
            key: "durationSeconds", value: String(rec.storedDuration),
            valueType: .text, confidence: 1, origin: .user)]
        fields.append(ExtractedField(
            id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
            deviceId: env.deviceId, itemId: item.id, key: MeetingItem.speechLanguageKey,
            value: rec.speechLanguage.rawValue, valueType: .text, confidence: 1, origin: .user))
        if pendingAudio || gapAudio {
            fields.append(ExtractedField(
                id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                deviceId: env.deviceId, itemId: item.id,
                key: pendingAudio ? MeetingItem.transcriptionPendingKey
                                  : MeetingItem.transcriptionIncompleteKey,
                value: "1:\(rec.deferReason ?? "deferred")",
                valueType: .text, confidence: 1, origin: .user))
        }
        if wroteItem, (try? env.repo.setFields(itemId: item.id, fields)) != nil {
            try? rec.finalizeAudio()
            activity.finish(durationSeconds: rec.storedDuration,
                            transcriptionPending: pendingAudio)
        } else {
            activity.cancel()
        }
        Task {
            if pendingAudio {
                env.scheduleTranscriptionTaskIfPending()
                env.runDeferredTranscription()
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

    /// Import-an-audio-file flow: transcoding + staging in progress.
    var importInFlight = false
    /// Last import failed (unreadable/empty file) — views show an alert.
    var importFailed = false

    /// An imported audio file becomes a finished meeting: the file is
    /// transcoded into a pending take marked `transcription.pending`, and
    /// the deferred transcriber picks it up exactly like an offline
    /// recording — batch STT, merge, then the summary pipeline.
    func importAudio(_ url: URL, language: MeetingSpeechLanguage) {
        guard !importInFlight else { return }
        importInFlight = true
        importFailed = false
        Task {
            defer { importInFlight = false }
            do {
                let itemId = try await stageImportedAudio(url, language: language)
                env?.scheduleTranscriptionTaskIfPending()
                env?.runDeferredTranscription()
                lastSavedId = itemId
                savedCount += 1
            } catch {
                importFailed = true
            }
        }
    }

    private func stageImportedAudio(_ src: URL,
                                    language: MeetingSpeechLanguage) async throws -> UUID {
        guard let env else { throw CancellationError() }
        defer {
            // The importer hands us a staged copy — never the user's file.
            if src.path.hasPrefix(FileManager.default.temporaryDirectory.path) {
                try? FileManager.default.removeItem(at: src)
            }
        }
        let now = env.now()
        let itemId = UUID()
        let takeId = UUID()
        var take = MeetingAudioTake(id: takeId, title: "",
                                    language: language.cloudLanguage ?? "",
                                    start: 0, end: 0, state: .pending)
        let dir = take.directory(for: itemId, in: AccountStore.current)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Transcode to the take format — the deferred path only scans .m4a,
        // and Soniox gets a clean AAC stream whatever the source was.
        let dst = dir.appendingPathComponent("0-1.m4a")
        let asset = AVURLAsset(url: src)
        guard let exporter = AVAssetExportSession(asset: asset,
                                                  presetName: AVAssetExportPresetAppleM4A)
        else { throw ProviderError.invalidResponse }
        try await exporter.export(to: dst, as: .m4a)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else {
            try? FileManager.default.removeItem(at: dir)
            throw ProviderError.invalidResponse
        }
        take.end = Int(duration.rounded(.up)) + 2
        try take.save(in: dir)

        let fileName = src.deletingPathExtension().lastPathComponent
        let item = Item(id: itemId, createdAt: now, updatedAt: now, deletedAt: nil,
                        deviceId: env.deviceId, source: .meeting, kind: .meeting,
                        title: fileName.isEmpty
                            ? String(localized: "Imported audio") : fileName,
                        summary: "", rawText: "", language: nil,
                        status: .captured, contentHash: nil, duplicateOf: nil)
        guard (try? env.repo.insert(item, attachments: [])) != nil else {
            try? FileManager.default.removeItem(at: dir)
            throw ProviderError.invalidResponse
        }
        try? env.repo.setFields(itemId: itemId, [
            ExtractedField(
                id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                deviceId: env.deviceId, itemId: itemId,
                key: "durationSeconds",
                value: String(Int(duration.rounded(.up))),
                valueType: .text, confidence: 1, origin: .user),
            ExtractedField(
                id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                deviceId: env.deviceId, itemId: itemId,
                key: MeetingItem.transcriptionPendingKey, value: "1:import",
                valueType: .text, confidence: 1, origin: .user),
            // The file name stands in for a title with origin .ai, so the
            // extract's real title replaces it once transcription lands.
            ExtractedField(
                id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                deviceId: env.deviceId, itemId: itemId,
                key: MeetingItem.editedTitleKey, value: item.title,
                valueType: .text, confidence: 1, origin: .ai),
            ExtractedField(
                id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                deviceId: env.deviceId, itemId: itemId,
                key: MeetingItem.speechLanguageKey, value: language.rawValue,
                valueType: .text, confidence: 1, origin: .user),
        ])
        return itemId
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
