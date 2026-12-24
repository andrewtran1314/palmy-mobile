import Foundation
import Observation
import PalmyCore

@Observable
final class RecorderViewState {
    struct Line: Identifiable {
        let id: Int
        let segment: MeetingSegment
        let isTentative: Bool
    }

    var level: Float = 0
    var levels: [Float] = Array(repeating: 0, count: 24)
    var lines: [Line] = []
    var liveLine = ""
    /// Speaker id of the current dimmed line (nil = undetermined).
    var liveSpeaker: Int?
    var elapsed: TimeInterval = 0
}

struct MeetingNetworkMode {
    private(set) var deferred = false
    /// First trigger that flipped `deferred` — kept for diagnostics; the
    /// pending marker stores it so the backend can see why a meeting went
    /// deferred instead of live.
    private(set) var reason: String?

    mutating func update(unreliable: Bool, reason: String? = nil) {
        deferred = deferred || unreliable
        if deferred, self.reason == nil { self.reason = reason }
    }
}

@Observable
final class MeetingRecorder {
    enum Phase { case idle, recording, paused, stopped }

    private(set) var phase: Phase = .idle
    private(set) var muted = false
    private(set) var offlineHint = false
    private(set) var audioWarning = false
    private(set) var hasAskTranscript = false
    private(set) var awaitingInactivityResponse = false
    private(set) var startedAt: Date?
    private(set) var accumulatedSeconds: TimeInterval = 0
    @ObservationIgnored private(set) var elapsed: TimeInterval = 0
    @ObservationIgnored private(set) var level: Float = 0
    @ObservationIgnored var visible = false
    @ObservationIgnored private var networkMode = MeetingNetworkMode()
    /// Why the session went deferred, for the pending marker.
    var deferReason: String? { networkMode.reason }
    @ObservationIgnored private var liveTranscript = LiveMeetingTranscript()
    @ObservationIgnored private let polisher = LiveSpeechPolisher()
    @ObservationIgnored private var queuedPolish: [Int] = []
    @ObservationIgnored private var readyPolish: [Int] = []
    @ObservationIgnored private var pendingPolish: Int?
    @ObservationIgnored private var speechPause = SpeechPause()
    @ObservationIgnored private var liveLine = "" {
        didSet { if liveLine.isEmpty { lineStabilizer.reset() } }
    }
    /// Holds back radical interim rewrites (e.g. a provider briefly flipping
    /// languages) so the dimmed line never visibly erases good text.
    @ObservationIgnored private var lineStabilizer = LiveLineStabilizer()
    /// Speaker of the current dimmed hypothesis (nil when not diarized yet).
    @ObservationIgnored private var liveSpeaker: Int?
    @ObservationIgnored private var levels = Array(repeating: Float(0), count: 24)
    let viewState = RecorderViewState()

    let meetingId: UUID
    let speechLanguage: MeetingSpeechLanguage
    var recordingId: UUID { take.id }
    let audioDirectory: URL
    private var take: MeetingAudioTake
    private let writer: PendingAudioWriter
    private var manifestSaved = false
    private var engine: AppleSpeechEngine?
    private var stream: (any MeetingStream)?
    @ObservationIgnored private var cloudAudio: MeetingStartupAudio?
    @ObservationIgnored private var cloudReady = false
    @ObservationIgnored private var previousCloudSeconds: TimeInterval = 0
    private var timeMap = DeepgramTimeMap()
    private var tokenTask: Task<Void, Never>?
    private var deferCheckTask: Task<Void, Never>?
    private var tick: Timer?
    private var levelTick: Timer?
    @ObservationIgnored private var inactivity = MeetingInactivity()
    private var lastUtteranceAt = Date()
    private var takeBaseSeconds: TimeInterval = 0
    private var emittedInTake = 0
    private let resumeBaseSeconds: TimeInterval
    private var fakeWords: [String]?
    private var fakeIndex = 0

    var unreliableConnection: (() -> Bool)?
    var sttTokenFetcher: (() async -> ProxyExtractionProvider.SttCredential?)?
    var polishOperation: LiveSpeechPolisher.Operation?
    var stitchOperation: LiveSpeechPolisher.StitchOperation?
    var onInactivityChange: ((Bool) -> Void)?
    var onStarted: (() -> Void)?
    var onStopped: (() -> Void)?
    var maxLength: TimeInterval = TimeInterval(AppPrefs.notetakerMaxMinutes * 60)

    #if DEBUG
    private let forceOffline = ProcessInfo.processInfo.arguments.contains("-PalmyForceOfflineMeeting")
    private let deferForTest = ProcessInfo.processInfo.arguments.contains("-PalmyDeferMeetingStream")
    private let fakeStitch = ProcessInfo.processInfo.arguments.contains("-PalmyFakeMeetingStitch")
    #else
    private let forceOffline = false
    private let deferForTest = false
    private let fakeStitch = false
    #endif

    init(language: MeetingSpeechLanguage, title: String = "", resuming meetingId: UUID? = nil,
         baseSeconds: TimeInterval = 0, store: URL = AccountStore.current) {
        let id = meetingId ?? UUID()
        self.meetingId = id
        self.speechLanguage = language
        self.resumeBaseSeconds = baseSeconds
        let start = Int(baseSeconds)
        let take = MeetingAudioTake(id: UUID(), title: title,
                                    language: language.cloudLanguage ?? "",
                                    start: start, end: start)
        self.take = take
        let directory = take.directory(for: id, in: store)
        audioDirectory = directory
        writer = PendingAudioWriter(directory: directory)
        #if DEBUG
        if fakeStitch { fakeWords = [] }
        if ProcessInfo.processInfo.arguments.contains("-PalmyFastMeetingInactivity") {
            inactivity = MeetingInactivity(silenceLimit: 2, responseWindow: 8)
        }
        if let idx = ProcessInfo.processInfo.arguments.firstIndex(of: "-PalmyFakeTranscript"),
           ProcessInfo.processInfo.arguments.indices.contains(idx + 1) {
            let raw = ProcessInfo.processInfo.arguments[idx + 1]
                .replacingOccurrences(of: "\\ ", with: " ")
                .replacingOccurrences(of: "\\'", with: "'")
            fakeWords = raw.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
        }
        #endif
    }

    var transcript: String { MeetingTranscript.render(liveTranscript.visibleLines.map(\.segment)) }
    var askSegments: [MeetingSegment] { liveTranscript.visibleLines.map(\.segment) }
    var lastLine: String {
        liveLine.isEmpty ? liveTranscript.lastLine : liveLine
    }
    var storedDuration: Int { Int(ceil(elapsed)) }
    var cloudVoiceSeconds: Int { Int(ceil(previousCloudSeconds + (stream?.sentSeconds ?? 0))) }
    var hasPendingAudio: Bool {
        networkMode.deferred && manifestSaved
            && !PendingAudioWriter.segments(in: audioDirectory).isEmpty
    }

    /// Untranscribed audio needing the batch path automatically — the
    /// stream never produced usable text (offline meetings, credential
    /// or startup failures), so audio is the only transcript source.
    var pendingOfflineAudio: Bool {
        hasPendingAudio
            && transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    /// Untranscribed audio behind a mid-meeting drop — live text exists,
    /// the gap fill is opt-in from the detail screen.
    var gapAudio: Bool { hasPendingAudio && !pendingOfflineAudio }

    func start(captureAudio: Bool = true) {
        guard phase == .idle else { return }
        elapsed = resumeBaseSeconds
        accumulatedSeconds = resumeBaseSeconds
        startedAt = Date()
        noteSpeechActivity()
        phase = .recording
        updateConnectivity()
        #if DEBUG
        if forceOffline {
            prepareAudio()
            let file = audioDirectory.appendingPathComponent("\(Int(elapsed * 1000))-offline.m4a")
            try? Data().write(to: file)
        }
        if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-PalmyLiveCommand"),
           ProcessInfo.processInfo.arguments.indices.contains(i + 1) {
            for spec in ProcessInfo.processInfo.arguments[i + 1].split(separator: ",") {
                let parts = spec.split(separator: "@")
                guard parts.count == 2, let delay = Double(parts[1]) else { continue }
                Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
                    self?.handleCommand(String(parts[0]))
                }
            }
        }
        #endif
        if captureAudio && fakeWords == nil && !forceOffline {
            prepareAudio()
            if !networkMode.deferred { startLiveRecognition() }
            writer.start(baseSeconds: elapsed, saveAudio: manifestSaved)
            if visible && !networkMode.deferred { startApple() }
        }
        tick = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.onTick()
        }
        levelTick = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            self?.sampleLevel()
        }
        onStarted?()
    }

    private func prepareAudio() {
        do {
            try take.save(in: audioDirectory)
            manifestSaved = true
        } catch {
            audioWarning = true
        }
    }

    func updateConnectivity() {
        guard phase == .recording || phase == .paused else { return }
        if forceOffline || deferForTest { deferTranscription(reason: "test"); return }
        // A momentary path blip (wifi↔cellular handoff, VPN toggle) must
        // not kill a healthy stream — defer only if the connection stays
        // unreliable for a few seconds.
        if unreliableConnection?() == true {
            guard deferCheckTask == nil else { return }
            deferCheckTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard let self, !Task.isCancelled else { return }
                self.deferCheckTask = nil
                if self.unreliableConnection?() == true { self.deferTranscription(reason: "offline") }
            }
        } else {
            deferCheckTask?.cancel()
            deferCheckTask = nil
        }
    }

    private func deferTranscription(unreliable: Bool = true,
                                    reason: String = "offline") {
        let alreadyDeferred = networkMode.deferred
        networkMode.update(unreliable: unreliable, reason: reason)
        guard networkMode.deferred, !alreadyDeferred else { return }
        offlineHint = true
        MainActor.assumeIsolated { polisher.cancel() }
        queuedPolish.removeAll()
        readyPolish.removeAll()
        pendingPolish = nil
        tokenTask?.cancel()
        tokenTask = nil
        stopApple()
        closeCloudStream()
        liveLine = ""
        if visible { mirrorTranscript() }
    }

    private func startLiveRecognition() {
        if stream != nil { return }
        guard tokenTask == nil else { return }
        guard let fetch = sttTokenFetcher else { return }
        let audio = MeetingStartupAudio()
        cloudAudio = audio
        timeMap = DeepgramTimeMap()
        timeMap.anchor(sent: 0, meeting: elapsed)
        let encoder = MeetingPCM16Encoder()
        writer.forwardCloudAudio { [weak self] buffer in
            if audio.append(encoder.encode(buffer)) {
                DispatchQueue.main.async { self?.drainCloudAudio(audio) }
            }
        }
        tokenTask = Task { @MainActor [weak self] in
            var credential = await fetch()
            // Retries absorb a transient blip (cold-start token refresh,
            // brief connectivity drop); a durable failure (quota, backend
            // down) still defers below. The Apple engine keeps the live
            // preview running meanwhile.
            for delay in [2.0, 6.0] where credential == nil && !Task.isCancelled {
                try? await Task.sleep(for: .seconds(delay))
                if !Task.isCancelled { credential = await fetch() }
            }
            guard let self, !Task.isCancelled else { return }
            self.tokenTask = nil
            guard self.phase == .recording || self.phase == .paused else { return }
            if let credential { self.adoptStream(credential) }
            else {
                // Without cloud STT the Apple engine alone saves word-level
                // garbage as the final transcript — defer so the pending
                // audio is re-transcribed properly after save, same as a
                // mid-meeting stream failure.
                self.clearCloudAudio()
                self.deferTranscription(reason: "credential")
            }
        }
    }

    private func startApple() {
        takeBaseSeconds = elapsed
        emittedInTake = 0
        lastUtteranceAt = Date()
        let speech = AppleSpeechEngine(locale: speechLanguage.appleLocale(fallback: .current))
        speech.start(usingMicrophone: false)
        guard speech.isRunning else { return }
        speech.onEvent = { [weak self] event in
            switch event {
            case .finished, .failed:
                guard let self else { return }
                self.stopApple()
                if self.phase == .recording && !self.networkMode.deferred { self.startApple() }
            default:
                break
            }
        }
        engine = speech
        writer.forwardAudio { [weak speech] in speech?.appendAudio($0) }
    }

    private func stopApple(keepTranscript: Bool = true) {
        guard let engine else { return }
        writer.forwardAudio(to: nil)
        if keepTranscript && cloudAudio == nil { foldUtterances() }
        engine.stop()
        self.engine = nil
        liveLine = ""
    }

    private func adoptStream(_ credential: ProxyExtractionProvider.SttCredential) {
        guard !networkMode.deferred else { return }
        let stream: any MeetingStream = switch credential {
        case .deepgram: DeepgramMeetingStream()
        case .soniox: SonioxMeetingStream()
        }
        stream.onResult = { [weak self, weak stream] result in
            guard let self, self.stream === stream else { return }
            self.speechPause.markActivity(at: ProcessInfo.processInfo.systemUptime)
            if self.phase == .recording, !self.muted, result.isFinal || result.transcript != self.liveLine {
                self.noteSpeechActivity()
            }
            if result.isFinal {
                PerfLog.mark("meeting STREAM FINAL: \(result.transcript)")
                let seconds = Int(self.timeMap.meetingSeconds(for: result.start))
                let range = self.timeMap.stitchRange(start: result.speechStart, end: result.speechEnd)
                self.appendFinal(.init(segment: MeetingSegment(seconds: seconds,
                                                               text: result.transcript,
                                                               speaker: result.speaker),
                                       start: range?.lowerBound, end: range?.upperBound,
                                       speaker: result.speaker, mixedSpeakers: result.mixedSpeakers),
                                 atBoundary: self.phase != .recording)
                self.liveLine = ""
            } else if self.phase == .recording {
                self.liveSpeaker = result.speaker
                self.liveLine = self.lineStabilizer.update(result.transcript)
            }
            if self.visible { self.mirrorTranscript() }
        }
        stream.onSpeechStarted = { [weak self, weak stream] in
            guard let self, self.stream === stream, self.phase == .recording, !self.muted else { return }
            self.speechPause.markActivity(at: ProcessInfo.processInfo.systemUptime)
            self.noteSpeechActivity()
        }
        stream.onUtteranceEnded = { [weak self, weak stream] in
            guard let self, self.stream === stream else { return }
            self.settleQueuedSegments()
        }
        stream.onFailure = { [weak self, weak stream] in
            guard let self, self.stream === stream else { return }
            self.deferTranscription(reason: "streamFail")
        }
        self.stream = stream
        let onOpen: @MainActor () -> Void = { [weak self, weak stream] in
            guard let self, self.stream === stream, let cloudAudio = self.cloudAudio else { return }
            self.stopApple(keepTranscript: false)
            self.liveTranscript.startNewGroup()
            self.cloudReady = true
            self.drainCloudAudio(cloudAudio, opened: true)
        }
        switch credential {
        case .deepgram(let token):
            (stream as? DeepgramMeetingStream)?.start(accessToken: token,
                                                      language: speechLanguage, onOpen: onOpen)
        case .soniox(let key):
            (stream as? SonioxMeetingStream)?.start(apiKey: key,
                                                    language: speechLanguage, onOpen: onOpen)
        }
    }

    private func drainCloudAudio(_ audio: MeetingStartupAudio, opened: Bool = false) {
        guard cloudAudio === audio else { return }
        guard let frames = audio.drain(opened: opened) else {
            deferTranscription(reason: "drain")
            return
        }
        for frame in frames { stream?.appendPCM16(frame) }
    }

    private func clearCloudAudio() {
        writer.forwardCloudAudio(to: nil)
        cloudAudio = nil
        cloudReady = false
    }

    private func currentUtterances() -> [LiveMeetingTranscript.Utterance] {
        guard let engine else { return [] }
        return UtteranceSplitter.timedUtterances(from: engine.timedWords,
                                                offsetSeconds: takeBaseSeconds + engine.taskTimeOffset)
    }

    private func foldUtterances() {
        for segment in currentUtterances().dropFirst(emittedInTake) { PerfLog.mark("meeting FOLD FINAL: \(segment.segment.text)"); appendFinal(segment) }
        liveLine = ""
    }

    private func appendFinal(_ utterance: LiveMeetingTranscript.Utterance, atBoundary: Bool = true) {
        var utterance = utterance
        if utterance.segment.speaker == nil, let speaker = utterance.speaker {
            utterance = .init(segment: .init(seconds: utterance.segment.seconds,
                                             text: utterance.segment.text, speaker: speaker),
                              start: utterance.start, end: utterance.end,
                              speaker: utterance.speaker, mixedSpeakers: utterance.mixedSpeakers)
        }
        let id = appendTranscript(utterance)
        guard !networkMode.deferred else { return }
        if queuedPolish.count + readyPolish.count < 3 { queuedPolish.append(id) }
        if atBoundary { settleQueuedSegments() }
    }

    @discardableResult
    private func appendTranscript(_ utterance: LiveMeetingTranscript.Utterance) -> Int {
        if !hasAskTranscript, !utterance.segment.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            hasAskTranscript = true
        }
        return liveTranscript.append(utterance)
    }

    private func settleQueuedSegments() {
        readyPolish.append(contentsOf: queuedPolish)
        queuedPolish.removeAll()
        polishNextLine()
    }

    private func polishNextLine() {
        while pendingPolish == nil, !readyPolish.isEmpty {
            let id = readyPolish.removeFirst()
            guard let line = liveTranscript[id] else { continue }
            let accepted = MainActor.assumeIsolated {
                if let window = liveTranscript.window(for: id), let stitchOperation {
                    return polisher.submit(window, operation: stitchOperation) { [weak self] result in
                        guard let self else { return }
                        if let result { self.liveTranscript.apply(result, to: window) }
                        self.pendingPolish = nil
                        self.polishNextLine()
                    }
                }
                return polisher.submit(line.segment.text, operation: polishOperation, onSettled: { [weak self] in
                    guard let self else { return }
                    self.pendingPolish = nil
                    self.polishNextLine()
                }) { [weak self] polished in
                    guard let self,
                          !polished.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    else { return }
                    self.liveTranscript.replace(polished, at: id)
                }
            }
            if accepted { pendingPolish = id }
        }
        if visible { mirrorTranscript() }
    }

    private func mirrorTranscript() {
        let tentative = Set(queuedPolish + readyPolish + [pendingPolish].compactMap { $0 })
        viewState.lines = liveTranscript.visibleLines.map { line in
            .init(id: line.id, segment: line.segment, isTentative: tentative.contains(line.id))
        }
        viewState.liveLine = liveLine
        viewState.liveSpeaker = liveLine.isEmpty ? nil : liveSpeaker
        viewState.elapsed = elapsed
    }

    func becameVisible() {
        viewState.levels = levels
        mirrorTranscript()
    }

    private var clock: TimeInterval {
        accumulatedSeconds + (startedAt.map { Date().timeIntervalSince($0) } ?? 0)
    }

    func handleCommand(_ command: String) {
        guard phase == .recording || phase == .paused else { return }
        switch command {
        case "pause": pause()
        case "resume": resume()
        case "stop": stop()
        case "mute": if !muted { toggleMute() }
        case "unmute": if muted { toggleMute() }
        default: break
        }
    }

    private func onTick() {
        guard phase == .recording else { return }
        elapsed = clock
        if visible { viewState.elapsed = elapsed }
        if liveLine.isEmpty, speechPause.consumeIfQuiet(at: ProcessInfo.processInfo.systemUptime) {
            settleQueuedSegments()
        }
        if fakeWords != nil && !networkMode.deferred {
            fakeTick()
        } else {
            level = writer.level
            if (networkMode.deferred || (cloudAudio != nil && !cloudReady)), !muted, level > 0.08 {
                noteSpeechActivity()
            }
            if writer.failed { audioWarning = true }
            if engine != nil {
                let utterances = currentUtterances()
                let finalized = cloudAudio == nil ? utterances.dropLast() : utterances.prefix(0)
                let new = finalized.dropFirst(emittedInTake)
                let line = utterances.last?.segment.text ?? ""
                if !new.isEmpty || line != liveLine {
                    for segment in new { PerfLog.mark("meeting APPLE FINAL: \(segment.segment.text)"); appendFinal(segment) }
                    emittedInTake = max(emittedInTake, finalized.count)
                    liveLine = line
                    if !muted, !new.isEmpty || !line.isEmpty { noteSpeechActivity() }
                    lastUtteranceAt = Date()
                    if visible { mirrorTranscript() }
                } else if cloudAudio == nil, !utterances.isEmpty && Date().timeIntervalSince(lastUtteranceAt) > 2 {
                    foldUtterances()
                    engine?.restartTask()
                    emittedInTake = 0
                    lastUtteranceAt = Date()
                }
            }
        }
        switch inactivity.update(at: ProcessInfo.processInfo.systemUptime, elapsed: elapsed,
                                 maxLength: maxLength) {
        case .confirm: setInactivityPrompt(true)
        case .stop: stop()
        case .keepRecording: break
        }
    }

    private func noteSpeechActivity() {
        inactivity.recordActivity(at: ProcessInfo.processInfo.systemUptime)
        setInactivityPrompt(false)
    }

    private func setInactivityPrompt(_ value: Bool) {
        guard value != awaitingInactivityResponse else { return }
        awaitingInactivityResponse = value
        onInactivityChange?(value)
    }

    func keepRecordingAfterInactivity() {
        guard awaitingInactivityResponse else { return }
        noteSpeechActivity()
    }

    func pause() {
        guard phase == .recording else { return }
        setInactivityPrompt(false)
        bankClock()
        writer.stop()
        stopApple()
        settleQueuedSegments()
        liveLine = ""
        level = 0
        phase = .paused
        if visible { mirrorTranscript() }
    }

    func resume() {
        guard phase == .paused else { return }
        startedAt = Date()
        noteSpeechActivity()
        phase = .recording
        liveTranscript.startNewGroup()
        updateConnectivity()
        guard fakeWords == nil, !forceOffline else { return }
        if let audio = cloudAudio {
            timeMap.anchor(sent: audio.seconds, meeting: elapsed)
        }
        if stream == nil, !networkMode.deferred {
            startLiveRecognition()
        }
        writer.start(baseSeconds: elapsed, saveAudio: manifestSaved)
        if stream == nil, engine == nil, visible, !networkMode.deferred { startApple() }
    }

    func toggleMute() {
        muted.toggle()
        if muted {
            writer.isMuted = true
            level = 0
        } else {
            if let audio = cloudAudio {
                timeMap.anchor(sent: audio.seconds, meeting: clock)
            }
            liveTranscript.startNewGroup()
            writer.isMuted = false
        }
    }

    private func bankClock() {
        elapsed = clock
        accumulatedSeconds = elapsed
        startedAt = nil
    }

    func stop(discarding: Bool = false) {
        guard phase == .recording || phase == .paused else { return }
        setInactivityPrompt(false)
        if !discarding { updateConnectivity() }
        bankClock()
        writer.stop()
        if !discarding, let audio = cloudAudio {
            if cloudReady { drainCloudAudio(audio) }
            else { deferTranscription(reason: "notReady") }
        }
        stopApple()
        if discarding {
            MainActor.assumeIsolated { polisher.cancel() }
            queuedPolish.removeAll()
            readyPolish.removeAll()
            pendingPolish = nil
            closeCloudStream()
        } else {
            settleQueuedSegments()
        }
        tokenTask?.cancel()
        tokenTask = nil
        tick?.invalidate(); tick = nil
        levelTick?.invalidate(); levelTick = nil
        liveLine = ""
        level = 0
        phase = .stopped
        if !discarding { onStopped?() }
    }

    @MainActor
    func finishStream() async {
        if let stream, stream.sentSeconds > 0, !(await stream.finish(seconds: 2)) {
            deferTranscription(reason: "finish")
        } else {
            closeCloudStream()
        }
        settleQueuedSegments()
        await polisher.finish(grace: .milliseconds(650))
        readyPolish.removeAll()
        pendingPolish = nil
        if visible { mirrorTranscript() }
    }

    private func closeCloudStream() {
        clearCloudAudio()
        guard let stream else { return }
        previousCloudSeconds += stream.sentSeconds
        stream.cancel()
        self.stream = nil
    }

    func discardAudio() throws {
        let manager = FileManager.default
        guard manager.fileExists(atPath: audioDirectory.path) else { return }
        let holding = audioDirectory.deletingLastPathComponent()
            .appendingPathComponent(".discarded-\(recordingId.uuidString)")
        do { try manager.moveItem(at: audioDirectory, to: holding) }
        catch { try manager.removeItem(at: audioDirectory); return }
        try? manager.removeItem(at: holding)
    }

    #if DEBUG
    func setTestCloudSeconds(_ seconds: TimeInterval) {
        previousCloudSeconds = seconds
    }
    #endif

    func finalizeAudio() throws {
        guard manifestSaved else { return }
        guard !PendingAudioWriter.segments(in: audioDirectory).isEmpty else {
            try FileManager.default.removeItem(at: audioDirectory)
            return
        }
        take.end = storedDuration
        take.state = pendingOfflineAudio ? .pending : .ready
        take.savedAt = Date()
        try take.save(in: audioDirectory)
    }

    private func sampleLevel() {
        var value = (phase == .recording && !muted) ? (fakeWords == nil ? writer.level : level) : 0
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-PalmyFakeLevel"), args.indices.contains(i + 1),
           let demo = Float(args[i + 1]) { value = demo }
        #endif
        levels.removeFirst()
        levels.append(value)
        if visible {
            viewState.levels = levels
            viewState.level = value
        }
    }

    private func fakeTick() {
        #if DEBUG
        if fakeStitch {
            let fixture: [(reveal: Double, start: Double, end: Double, speaker: Int, text: String)] = [
                (1, 1, 2.7, 0, "We need the report"),
                (4, 3, 3.9, 0, "by Friday."),
                (6, 4, 5.2, 0, "The budget is approved"),
                (8, 6, 7.2, 1, "Who will own the launch?"),
            ]
            if fixture.indices.contains(fakeIndex), elapsed >= fixture[fakeIndex].reveal {
                let line = fixture[fakeIndex]
                fakeIndex += 1
                appendFinal(.init(segment: .init(seconds: Int(line.start), text: line.text),
                                  start: line.start, end: line.end, speaker: line.speaker))
                noteSpeechActivity()
            }
            return
        }
        #endif
        guard let fakeWords, fakeIndex < fakeWords.count else { level = 0; return }
        let end = min(fakeIndex + 2, fakeWords.count)
        liveLine = (liveLine + " " + fakeWords[fakeIndex..<end].joined(separator: " "))
            .trimmingCharacters(in: .whitespaces)
        fakeIndex = end
        if liveLine.count > 60 || end == fakeWords.count {
            appendTranscript(.init(segment: MeetingSegment(seconds: Int(elapsed), text: liveLine)))
            liveLine = ""
        }
        level = Float.random(in: 0.3...0.8)
        if visible { mirrorTranscript() }
        if !muted { noteSpeechActivity() }
    }
}
