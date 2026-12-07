import AVFoundation
import Foundation
import Observation
import PalmyCore
import Speech

/// Long-form meeting recording on Apple on-device speech. Chains
/// AppleSpeechEngine takes, splits the transcript into `[mm:ss]` segments,
/// supports pause/resume/mute, auto-stops after 15 min of silence and at the
/// configured max length. Audio is never written to disk.
/// What the recording screen renders: rolling level history for the
/// waveform/glow, the timestamped transcript and the live line. Lives in a
/// separate observable so the session/pill never observe the ~20 Hz churn —
/// the recorder only mirrors into it while the screen is visible.
@Observable
final class RecorderViewState {
    var level: Float = 0
    var levels: [Float] = Array(repeating: 0, count: 24)
    var segments: [MeetingSegment] = []
    var liveLine = ""
    var elapsed: TimeInterval = 0
}

@Observable
final class MeetingRecorder {
    enum Phase { case idle, recording, paused, stopped }

    private(set) var phase: Phase = .idle
    /// High-rate state is untracked; RecordingView reads the mirror in
    /// `viewState` instead, published only while the screen is up.
    @ObservationIgnored private(set) var level: Float = 0
    /// Rolling 24-sample history of the smoothed mic level (~20 Hz) — the
    /// waveform bars and listening glow animate from it.
    @ObservationIgnored private(set) var levels: [Float] = Array(repeating: 0, count: 24)
    /// Timestamped finalized segments.
    @ObservationIgnored private(set) var segments: [MeetingSegment] = []
    /// The in-flight line (latest partial) for the rolling transcript.
    @ObservationIgnored private(set) var liveLine = ""
    @ObservationIgnored private(set) var elapsed: TimeInterval = 0
    private(set) var muted = false

    /// Observed only by RecordingView; written at ~20 Hz (levels) / ~2 Hz
    /// (transcript, timer) while visible, never while hidden.
    let viewState = RecorderViewState()
    /// Set by RecordingView onAppear/onDisappear. While hidden the timers
    /// still run (commands, auto-stop, banking utterances) but nothing
    /// publishes into viewState — the rest of the app sees no invalidations.
    @ObservationIgnored var visible = false

    /// Wall clock of the current run segment (pause-aware).
    private(set) var startedAt: Date?
    /// Seconds banked by earlier run segments — `elapsed` adds the live run.
    private(set) var accumulatedSeconds: TimeInterval = 0
    private var accumulated: TimeInterval {
        get { accumulatedSeconds }
        set { accumulatedSeconds = newValue }
    }

    var locale: Locale
    /// Auto-stop after this much silence (15 min).
    var silenceLimit: TimeInterval = 15 * 60
    /// Hard cap from Settings › Notetaker.
    var maxLength: TimeInterval = TimeInterval(AppPrefs.notetakerMaxMinutes * 60)

    private var engine: AppleSpeechEngine?
    /// Live Deepgram socket (primary path once a token lands). Deepgram
    /// `start` timestamps count only audio sent, so `timeMap` anchors each
    /// send resume (unpause, unmute, reconnect) to the meeting clock.
    private var dgStream: DeepgramMeetingStream?
    private var timeMap = DeepgramTimeMap()
    /// The Deepgram socket failed — the deferred writer takes over with no
    /// audio lost until a fresh token reconnects.
    private var deepgramDown = false
    private var tokenTask: Task<Void, Never>?
    private var lastReconnectAt = Date.distantPast
    /// Deferred mode: while hidden the live recognizer is fully off and the
    /// tap only writes rotating AAC segments + an RMS value for the LA dot.
    private var writer: PendingAudioWriter?
    /// Finished segment files awaiting batch transcription.
    private var pendingFiles: [PendingAudioWriter.SegmentFile] = []
    /// True while batch transcription is catching up (RecordingView hint).
    private(set) var catchingUp = false
    private var drainTask: Task<Void, Never>?
    /// Stable per-recording id — names the pending-audio directory AND the
    /// meeting item, so a stopped recording and later recovery/deferred
    /// transcription all converge on one row.
    let meetingId: UUID
    /// Reachability probe — set by MeetingSession; drives deferred mode.
    var isOnline: (() -> Bool)?
    /// Fresh-Deepgram-token fetch — set by MeetingSession. A success swaps
    /// the Apple engine for one long-lived Deepgram socket; nil/failure
    /// keeps the Apple path.
    var sttTokenFetcher: (() async -> String?)?
    #if DEBUG
    /// `-PalmyForceOfflineMeeting` — writer-only mode regardless of
    /// connectivity/recognizer, for tests and screenshots.
    private let forceOffline =
        ProcessInfo.processInfo.arguments.contains("-PalmyForceOfflineMeeting")
    #else
    private let forceOffline = false
    #endif
    /// Whether Apple could do on-device recognition for this locale —
    /// without it, being offline means no live recognition at all.
    private var onDeviceChecked = false
    private var onDeviceCapable = false

    /// RecordingView hint state — tracked mirror of `deferredOffline`,
    /// refreshed on mode transitions (the predicate itself isn't observed).
    private(set) var offlineHint = false

    /// Writer-only mode: offline with no on-device recognition for this
    /// locale (or the DEBUG force flag) — audio buffers to segment files
    /// and the network transcribes them later.
    var deferredOffline: Bool {
        if forceOffline { return true }
        guard !(isOnline?() ?? true) else { return false }
        if !onDeviceChecked {
            onDeviceCapable = SFSpeechRecognizer(locale: locale)?
                .supportsOnDeviceRecognition ?? false
            onDeviceChecked = true
        }
        return !onDeviceCapable
    }

    /// Segment files still waiting to be transcribed — set on stop to mark
    /// the item `transcription.pending`.
    var hasPendingAudio: Bool { !pendingFiles.isEmpty }

    private var deferred: Bool { writer != nil }
    private var tick: Timer?
    private var levelTick: Timer?
    private var lastTextChangeAt = Date()
    /// Meeting-time seconds where the current take began — utterance
    /// timestamps are `takeBaseSeconds + task offset + word.timestamp`.
    private var takeBaseSeconds: TimeInterval = 0
    /// Utterances of the current take already moved into `segments` —
    /// finalized lines are immutable, only the last one stays live.
    private var emittedInTake = 0
    /// Last time the utterance split changed — drives the ~2 s
    /// silence-restart that keeps on-device recognition fresh.
    private var lastUtteranceAt = Date()

    /// DEBUG: `-PalmyFakeTranscript <words>` streams a canned transcript.
    private var fakeWords: [String]?
    private var fakeIndex = 0

    /// Seconds already on the meeting when resuming — the time base for
    /// elapsed + every new utterance timestamp.
    private let resumeBaseSeconds: TimeInterval

    init(locale: Locale, resuming meetingId: UUID? = nil,
         baseSeconds: TimeInterval = 0) {
        self.locale = locale
        self.meetingId = meetingId ?? UUID()
        self.resumeBaseSeconds = baseSeconds
        #if DEBUG
        if let idx = ProcessInfo.processInfo.arguments.firstIndex(of: "-PalmyFakeTranscript"),
           ProcessInfo.processInfo.arguments.indices.contains(idx + 1) {
            // XCTest backslash-escapes spaces and quotes inside a single
            // launch argument — unescape so the demo transcript reads honestly.
            let raw = ProcessInfo.processInfo.arguments[idx + 1]
                .replacingOccurrences(of: "\\ ", with: " ")
                .replacingOccurrences(of: "\\'", with: "'")
            fakeWords = raw.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
        }
        #endif
    }

    var transcript: String { MeetingTranscript.render(segments) }
    var lastLine: String {
        liveLine.isEmpty ? (segments.last?.text ?? "") : liveLine
    }

    func start() {
        guard phase == .idle || phase == .stopped else { return }
        segments = []
        liveLine = ""
        accumulated = resumeBaseSeconds
        elapsed = resumeBaseSeconds
        startedAt = Date()
        lastTextChangeAt = Date()
        takeBaseSeconds = resumeBaseSeconds
        emittedInTake = 0
        lastUtteranceAt = Date()
        // Drop any command left behind by a previous run's Live Activity.
        _ = MeetingCommands.take()
        phase = .recording
        #if DEBUG
        // `-PalmyLiveCommand pause@6,stop@14` — simulates Live Activity
        // intent commands after N seconds (screenshot automation).
        if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-PalmyLiveCommand"),
           ProcessInfo.processInfo.arguments.indices.contains(i + 1) {
            for spec in ProcessInfo.processInfo.arguments[i + 1].split(separator: ",") {
                let parts = spec.split(separator: "@")
                guard let c = parts.first, parts.count > 1,
                      let delay = Double(parts[1]) else { continue }
                Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
                    switch c {
                    case "pause": self?.pause()
                    case "resume": self?.resume()
                    case "stop": self?.stop()
                    default: break
                    }
                }
            }
        }
        #endif
        // Recover segments stranded by a previous run's crash.
        pendingFiles += PendingAudioWriter.strandedSegments(meetingId: meetingId)
        if deferredOffline {
            startWriter()
        } else if fakeWords == nil {
            startEngine()
            // Deepgram is primary: the Apple engine covers the ~1 s while
            // the token request is in flight, then the socket takes over.
            if let fetch = sttTokenFetcher { fetchDeepgramToken(fetch) }
        }
        offlineHint = deferredOffline
        tick = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.onTick()
        }
        levelTick = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            self?.sampleLevel()
        }
        if fakeWords != nil { fakeIndex = 0 }
        drainPending()
    }

    private func startEngine() {
        let e = AppleSpeechEngine(locale: locale)
        e.isMuted = muted
        e.onEvent = { [weak self] event in
            guard let self else { return }
            switch event {
            case .finished:
                // Cap/interruption mid-meeting: bank the utterances and
                // chain a fresh take so recording just continues.
                self.foldUtterances()
                if self.phase == .recording {
                    self.takeBaseSeconds = self.elapsed
                    self.emittedInTake = 0
                    self.startEngine()
                }
            case .failed:
                // Engine error mid-meeting: same as a natural end — restart
                // the take and keep recording.
                self.foldUtterances()
                if self.phase == .recording {
                    self.takeBaseSeconds = self.elapsed
                    self.emittedInTake = 0
                    self.startEngine()
                }
            case .capWarning, .textChanged:
                break
            }
        }
        engine = e
        e.start()
    }

    /// Async token fetch → `adoptDeepgram`. Used at start and on reconnect
    /// (a fresh token every time — it only needs to be valid at connect).
    private func fetchDeepgramToken(_ fetch: @escaping () async -> String?) {
        tokenTask?.cancel()
        tokenTask = Task { @MainActor [weak self] in
            guard let self,
                  let token = await fetch(), !Task.isCancelled,
                  self.dgStream == nil, !self.deepgramDown,
                  self.phase == .recording || self.phase == .paused
            else { return }
            self.adoptDeepgram(token: token)
        }
    }

    /// Swap whatever is live (Apple engine, or the writer after a socket
    /// drop) for a Deepgram stream anchored at the current meeting clock.
    private func adoptDeepgram(token: String) {
        guard !deferredOffline else { return }
        foldUtterances()
        engine?.stop()
        engine = nil
        stopWriter()
        deepgramDown = false
        timeMap = DeepgramTimeMap()
        timeMap.anchor(sent: 0, meeting: elapsed)
        let s = DeepgramMeetingStream()
        s.sending = phase == .recording && !muted
        s.onResult = { [weak self] r in self?.handleDeepgramResult(r) }
        s.onFailure = { [weak self] in self?.deepgramFailed() }
        dgStream = s
        s.start(accessToken: token)
        PerfLog.mark("meeting deepgram adopted")
    }

    /// Results → MeetingSegment: `r.start` is on the sent-audio axis, mapped
    /// through the anchors to meeting seconds. Interims become `liveLine`.
    private func handleDeepgramResult(_ r: DeepgramMeetingStream.Parsed) {
        guard dgStream != nil else { return }
        if r.isFinal {
            segments.append(MeetingSegment(
                seconds: Int(timeMap.meetingSeconds(for: r.start)),
                text: r.transcript))
            liveLine = ""
            if visible { mirrorTranscript() }
        } else if liveLine != r.transcript {
            liveLine = r.transcript
            if visible { viewState.liveLine = liveLine }
        }
        lastTextChangeAt = Date()
        lastUtteranceAt = Date()
    }

    /// Socket died or connectivity dropped: keep every word — the deferred
    /// AAC writer starts immediately and reconnect brings Deepgram back.
    private func deepgramFailed() {
        dgStream?.cancel()
        dgStream = nil
        deepgramDown = true
        liveLine = ""
        PerfLog.mark("meeting deepgram down")
        guard phase == .recording, !deferredOffline, fakeWords == nil,
              writer == nil else { return }
        startWriter()
    }

    /// Reconnect after a socket failure once the network is back — always a
    /// fresh token (it only has to be valid at connect). Rate-limited so a
    /// persistent failure can't spin.
    private func attemptDeepgramReconnect() {
        guard let fetch = sttTokenFetcher,
              Date().timeIntervalSince(lastReconnectAt) > 10 else { return }
        lastReconnectAt = Date()
        tokenTask?.cancel()
        tokenTask = Task { @MainActor [weak self] in
            guard let self,
                  let token = await fetch(), !Task.isCancelled,
                  self.phase == .recording, self.dgStream == nil
            else { return }
            self.deepgramDown = false
            self.adoptDeepgram(token: token)
        }
    }

    /// Current take's utterances (finalized + live), timestamped relative to
    /// the meeting start across task restarts.
    private func currentUtterances() -> [MeetingSegment] {
        UtteranceSplitter.utterances(
            from: engine?.timedWords ?? [],
            offsetSeconds: takeBaseSeconds + (engine?.taskTimeOffset ?? 0))
    }

    /// Bank every remaining utterance of the take into `segments` — called on
    /// engine end, pause, silence-restart and stop.
    private func foldUtterances() {
        let utts = currentUtterances()
        while emittedInTake < utts.count {
            segments.append(utts[emittedInTake])
            emittedInTake += 1
        }
        liveLine = ""
    }

    /// Push the internal transcript/elapsed into the observable mirror.
    /// Called only when a publish is needed and only while visible.
    private func mirrorTranscript() {
        viewState.segments = segments
        viewState.liveLine = liveLine
        viewState.elapsed = elapsed
    }

    /// Connectivity change while recording (session polls it once a
    /// second): offline with no on-device recognition switches live
    /// recognition to the segment writer; coming back online while visible
    /// resumes live recognition and drains what was buffered.
    func updateConnectivity() {
        guard phase == .recording else { return }
        // A dead network drops the socket soon anyway — fail over now so
        // no audio is lost.
        if dgStream != nil, !(isOnline?() ?? true) { deepgramFailed() }
        if deferredOffline {
            if writer == nil, engine != nil {
                foldUtterances()
                engine?.stop()
                engine = nil
                liveLine = ""
                startWriter()
            } else if writer == nil, dgStream == nil, engine == nil,
                      fakeWords == nil {
                // Deepgram path died while offline: buffer anyway.
                startWriter()
            }
        } else if writer != nil {
            if deepgramDown {
                attemptDeepgramReconnect()
            } else if visible {
                switchToLive()
            }
        }
        offlineHint = deferredOffline
        drainPending()
    }

    /// Stop the writer and resume live recognition from the current
    /// meeting timestamp; buffered files go through batch transcription.
    private func switchToLive() {
        stopWriter()
        guard fakeWords == nil else { return }
        takeBaseSeconds = elapsed
        emittedInTake = 0
        lastUtteranceAt = Date()
        startEngine()
    }

    private func startWriter() {
        #if DEBUG
        if forceOffline {
            // No real mic needed for tests/screenshots: write one empty
            // segment file now so the deferred → pending flow is real.
            let dir = PendingAudioWriter.pendingDirectory(meetingId: meetingId)
            try? FileManager.default.createDirectory(
                at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent(
                "\(Int(elapsed * 1000))-offline.m4a")
            FileManager.default.createFile(atPath: url.path, contents: Data())
            pendingFiles.append(.init(url: url, offsetSeconds: elapsed))
            writer = PendingAudioWriter(meetingId: meetingId) // marker only
            return
        }
        #endif
        let w = PendingAudioWriter(meetingId: meetingId)
        w.isMuted = muted
        w.start(baseSeconds: elapsed)
        writer = w
    }

    private func stopWriter() {
        guard let w = writer else { return }
        writer = nil
        pendingFiles += w.stop()
    }

    /// Catch-up when the screen reappears after being minimized: stop the
    /// audio writer, resume live recognition from the current timestamp and
    /// batch-transcribe what was buffered in the background.
    func becameVisible() {
        if phase == .recording, writer != nil, !deferredOffline {
            if deepgramDown {
                attemptDeepgramReconnect()
            } else {
                switchToLive()
            }
        }
        drainPending()
        viewState.levels = levels
        mirrorTranscript()
    }

    /// Adaptive transcription: with the screen hidden the live recognizer is
    /// torn down and audio just buffers to segments — no SwiftUI publishes,
    /// no speech callbacks, nothing on main except the 0.5 s tick. A live
    /// Deepgram socket keeps streaming (audio background mode is on).
    func becameHidden() {
        guard phase == .recording, writer == nil, fakeWords == nil,
              dgStream == nil else { return }
        foldUtterances()
        engine?.stop()
        engine = nil
        liveLine = ""
        startWriter()
    }

    /// Sequential off-main transcription of buffered segments; files are
    /// deleted as they succeed. Appends finish in recording order. Skipped
    /// while deferred — offline there's nobody to transcribe with, and the
    /// files keep their `transcription.pending` claim on the saved item.
    private func drainPending() {
        guard drainTask == nil, !pendingFiles.isEmpty, !deferredOffline else { return }
        let files = pendingFiles
        pendingFiles = []
        catchingUp = true
        drainTask = Task { [weak self] in
            guard let self else { return }
            let tr = MeetingBatchTranscriber(locale: self.locale)
            for f in files {
                if Task.isCancelled { self.pendingFiles.append(f); continue }
                if let segs = await tr.transcribe(f) {
                    await MainActor.run {
                        self.segments.append(contentsOf: segs)
                        // Deepgram live + a buffered gap can interleave —
                        // keep the transcript in meeting order.
                        self.segments.sort { $0.seconds < $1.seconds }
                        self.lastTextChangeAt = Date()
                    }
                } else {
                    // Failed file goes back on the queue — never dropped.
                    await MainActor.run { self.pendingFiles.append(f) }
                }
            }
            await MainActor.run {
                self.catchingUp = false
                if self.visible { self.mirrorTranscript() }
            }
            self.drainTask = nil
        }
    }

    /// Stop path: flush the writer and finish transcribing every buffered
    /// segment before the item is saved. Awaited by MeetingSession.finish.
    func drainPendingForStop() async {
        // CloseStream went out in stop(); wait ≤2 s for the last finals so
        // the final words land in `segments` before the item is saved.
        if let s = dgStream {
            // Keep dgStream set during the wait so trailing finals still
            // append via handleDeepgramResult.
            await s.finish()
            dgStream = nil
            if visible { mirrorTranscript() }
        }
        if let w = writer {
            writer = nil
            pendingFiles += w.stop()
        }
        drainPending()
        // Serially wait for the drain task to settle.
        while catchingUp || drainTask != nil {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    private func onTick() {
        guard phase == .recording else { return }
        if let startedAt { elapsed = accumulated + Date().timeIntervalSince(startedAt) }
        if visible { viewState.elapsed = elapsed }
        // Live Activity buttons poll through the App Group.
        if let cmd = MeetingCommands.take() {
            switch cmd {
            case "pause": pause()
            case "resume": resume()
            case "stop": stop()
            default: break
            }
        }
        guard phase == .recording else { return }
        if fakeWords != nil {
            fakeTick()
        } else if deferred {
            // Cheap path only: RMS for the LA dot; speech above noise counts
            // as activity for the silence auto-stop.
            level = writer?.level ?? 0
            if level > 0.08 { lastTextChangeAt = Date() }
        } else if dgStream != nil {
            // Segments/liveLine flow in via handleDeepgramResult; the tick
            // only carries the level (and the silence auto-stop below).
            level = dgStream?.level ?? 0
        } else {
            let utts = currentUtterances()
            var changed = false
            while emittedInTake < max(utts.count - 1, 0) {
                segments.append(utts[emittedInTake])
                emittedInTake += 1
                changed = true
            }
            let live = utts.last?.text ?? ""
            if live != liveLine { liveLine = live; changed = true }
            if changed && visible { mirrorTranscript() }
            if changed {
                lastTextChangeAt = Date()
                lastUtteranceAt = Date()
            } else if engine != nil,
                      Date().timeIntervalSince(lastUtteranceAt) > 2 {
                // ~2 s of silence: bank the utterance and restart the task so
                // on-device recognition stays fresh (tasks also end near the
                // ~1 min limit — the offset carries across either way).
                foldUtterances()
                engine?.restartTask()
                lastUtteranceAt = Date()
            }
            level = engine?.level ?? 0
        }
        if MeetingAutoStop.shouldStop(now: Date(), lastTextChangeAt: lastTextChangeAt,
                                      silenceLimit: silenceLimit,
                                      elapsed: elapsed, maxLength: maxLength) {
            stop()
        }
    }

    func pause() {
        guard phase == .recording else { return }
        foldUtterances()
        if let startedAt { accumulated += Date().timeIntervalSince(startedAt) }
        startedAt = nil
        elapsed = accumulated
        engine?.stop()
        engine = nil
        stopWriter()
        // Deepgram socket stays up on KeepAlive; sending is what pauses.
        dgStream?.sending = false
        liveLine = ""
        level = 0
        if visible { mirrorTranscript() }
        phase = .paused
    }

    func resume() {
        guard phase == .paused else { return }
        startedAt = Date()
        takeBaseSeconds = elapsed
        emittedInTake = 0
        lastUtteranceAt = Date()
        phase = .recording
        if let s = dgStream {
            // Meeting clock moved during the pause but the sent-audio clock
            // didn't — anchor the resume point before audio flows again.
            timeMap.anchor(sent: s.sentSeconds, meeting: elapsed)
            s.sending = !muted
        } else if deferredOffline {
            startWriter()
        } else if deepgramDown {
            // Socket died (or we were offline) while paused: buffer now,
            // reconnect when the network/token allows.
            startWriter()
            attemptDeepgramReconnect()
        } else if fakeWords == nil {
            if visible {
                startEngine()
            } else {
                // Resumed while minimized: stay in deferred mode.
                startWriter()
            }
        }
        offlineHint = deferredOffline
    }

    func toggleMute() {
        muted.toggle()
        engine?.isMuted = muted
        writer?.isMuted = muted
        if muted {
            dgStream?.sending = false
            level = 0
        } else if let s = dgStream {
            // Sent clock paused while muted — anchor the unmute point.
            timeMap.anchor(sent: s.sentSeconds, meeting: elapsed)
            s.sending = phase == .recording
        }
    }

    func stop() {
        guard phase == .recording || phase == .paused else { return }
        if phase == .recording { foldUtterances() }
        if let startedAt { accumulated += Date().timeIntervalSince(startedAt) }
        startedAt = nil
        elapsed = accumulated
        engine?.stop()
        engine = nil
        stopWriter()
        tokenTask?.cancel()
        tokenTask = nil
        // CloseStream now; drainPendingForStop waits ≤2 s for last finals
        // before tearing the socket down.
        dgStream?.sendClose()
        tick?.invalidate(); tick = nil
        levelTick?.invalidate(); levelTick = nil
        liveLine = ""
        level = 0
        levels = Array(repeating: 0, count: 24)
        offlineHint = false
        phase = .stopped
    }

    /// ~20 Hz rolling level history; flat while paused or muted.
    private func sampleLevel() {
        #if DEBUG
        // `-PalmyFakeLevel 0.6` pins the bars/glow for screenshots.
        if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-PalmyFakeLevel"),
           ProcessInfo.processInfo.arguments.indices.contains(i + 1),
           let v = Float(ProcessInfo.processInfo.arguments[i + 1]) {
            levels.removeFirst()
            levels.append(v)
            if visible { viewState.levels = levels; viewState.level = v }
            return
        }
        #endif
        let v: Float = (phase == .recording && !muted)
            ? (dgStream?.level ?? engine?.level ?? level) : 0
        levels.removeFirst()
        levels.append(v)
        if visible { viewState.levels = levels; viewState.level = v }
    }

    /// DEBUG fake: stream words as ticking segments.
    private func fakeTick() {
        guard let fakeWords else { return }
        let step = 2
        if fakeIndex < fakeWords.count {
            let take = min(step, fakeWords.count - fakeIndex)
            let chunk = fakeWords[fakeIndex..<(fakeIndex + take)].joined(separator: " ")
            liveLine = (liveLine + " " + chunk).trimmingCharacters(in: .whitespaces)
            if liveLine.count > 60 || fakeIndex + take >= fakeWords.count {
                segments.append(MeetingSegment(seconds: Int(elapsed), text: liveLine))
                liveLine = ""
            }
            fakeIndex += take
            level = Float.random(in: 0.3...0.8)
            if visible { mirrorTranscript() }
            lastTextChangeAt = Date()
        } else {
            level = 0
        }
    }
}
