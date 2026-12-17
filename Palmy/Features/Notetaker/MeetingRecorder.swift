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
    var elapsed: TimeInterval = 0
}

struct MeetingNetworkMode {
    private(set) var deferred = false

    mutating func update(unreliable: Bool) {
        deferred = deferred || unreliable
    }
}

@Observable
final class MeetingRecorder {
    enum Phase { case idle, recording, paused, stopped }

    private(set) var phase: Phase = .idle
    private(set) var muted = false
    private(set) var offlineHint = false
    private(set) var audioWarning = false
    private(set) var awaitingInactivityResponse = false
    private(set) var startedAt: Date?
    private(set) var accumulatedSeconds: TimeInterval = 0
    @ObservationIgnored private(set) var elapsed: TimeInterval = 0
    @ObservationIgnored private(set) var level: Float = 0
    @ObservationIgnored var visible = false
    @ObservationIgnored private var networkMode = MeetingNetworkMode()
    @ObservationIgnored private var segments: [MeetingSegment] = []
    @ObservationIgnored private let polisher = LiveSpeechPolisher()
    @ObservationIgnored private var queuedPolish: [Int] = []
    @ObservationIgnored private var pendingPolish: Set<Int> = []
    @ObservationIgnored private var speechPause = SpeechPause()
    @ObservationIgnored private var liveLine = ""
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
    private var dgStream: DeepgramMeetingStream?
    private var timeMap = DeepgramTimeMap()
    private var tokenTask: Task<Void, Never>?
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
    var sttTokenFetcher: (() async -> String?)?
    var polishOperation: LiveSpeechPolisher.Operation?
    var onInactivityChange: ((Bool) -> Void)?
    var onStopped: (() -> Void)?
    var maxLength: TimeInterval = TimeInterval(AppPrefs.notetakerMaxMinutes * 60)

    #if DEBUG
    private let forceOffline = ProcessInfo.processInfo.arguments.contains("-PalmyForceOfflineMeeting")
    #else
    private let forceOffline = false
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

    var transcript: String { MeetingTranscript.render(segments.filter { !$0.text.isEmpty }) }
    var lastLine: String {
        liveLine.isEmpty ? (segments.last { !$0.text.isEmpty }?.text ?? "") : liveLine
    }
    var storedDuration: Int { Int(ceil(elapsed)) }
    var hasPendingAudio: Bool {
        networkMode.deferred && manifestSaved
            && !PendingAudioWriter.segments(in: audioDirectory).isEmpty
    }

    func start() {
        guard phase == .idle else { return }
        elapsed = resumeBaseSeconds
        accumulatedSeconds = resumeBaseSeconds
        startedAt = Date()
        noteSpeechActivity()
        _ = MeetingCommands.take()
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
        if fakeWords == nil && !forceOffline {
            prepareAudio()
            if !networkMode.deferred { startLiveRecognition() }
            writer.start(baseSeconds: elapsed, saveAudio: manifestSaved)
        }
        tick = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.onTick()
        }
        levelTick = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            self?.sampleLevel()
        }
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
        deferTranscription(unreliable: forceOffline || unreliableConnection?() == true)
    }

    private func deferTranscription(unreliable: Bool = true) {
        let alreadyDeferred = networkMode.deferred
        networkMode.update(unreliable: unreliable)
        guard networkMode.deferred, !alreadyDeferred else { return }
        offlineHint = true
        MainActor.assumeIsolated { polisher.cancel() }
        queuedPolish.removeAll()
        pendingPolish.removeAll()
        tokenTask?.cancel()
        tokenTask = nil
        stopApple()
        dgStream?.cancel()
        dgStream = nil
        liveLine = ""
        if visible { mirrorTranscript() }
    }

    private func startLiveRecognition() {
        if dgStream != nil { return }
        if visible { startApple() }
        guard tokenTask == nil, let fetch = sttTokenFetcher else {
            if engine == nil && visible { deferTranscription() }
            return
        }
        tokenTask = Task { @MainActor [weak self] in
            let token = await fetch()
            guard let self, !Task.isCancelled else { return }
            self.tokenTask = nil
            guard self.phase == .recording || self.phase == .paused else { return }
            if let token { self.adoptDeepgram(token) }
            else if self.engine == nil { self.deferTranscription() }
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

    private func stopApple() {
        guard let engine else { return }
        writer.forwardAudio(to: nil)
        foldUtterances()
        engine.stop()
        self.engine = nil
    }

    private func adoptDeepgram(_ token: String) {
        guard !networkMode.deferred else { return }
        stopApple()
        timeMap = DeepgramTimeMap()
        timeMap.anchor(sent: 0, meeting: clock)
        let stream = DeepgramMeetingStream()
        stream.sending = phase == .recording
        stream.onResult = { [weak self, weak stream] result in
            guard let self, self.dgStream === stream else { return }
            self.speechPause.markActivity(at: ProcessInfo.processInfo.systemUptime)
            if self.phase == .recording, !self.muted, result.isFinal || result.transcript != self.liveLine {
                self.noteSpeechActivity()
            }
            if result.isFinal {
                self.appendFinal(MeetingSegment(
                    seconds: Int(self.timeMap.meetingSeconds(for: result.start)), text: result.transcript),
                    atBoundary: self.phase != .recording)
                self.liveLine = ""
            } else if self.phase == .recording {
                self.liveLine = result.transcript
            }
            if self.visible { self.mirrorTranscript() }
        }
        stream.onSpeechStarted = { [weak self, weak stream] in
            guard let self, self.dgStream === stream, self.phase == .recording, !self.muted else { return }
            self.speechPause.markActivity(at: ProcessInfo.processInfo.systemUptime)
            self.noteSpeechActivity()
        }
        stream.onUtteranceEnded = { [weak self, weak stream] in
            guard let self, self.dgStream === stream else { return }
            self.settleQueuedSegments()
        }
        stream.onFailure = { [weak self, weak stream] in
            guard let self, self.dgStream === stream else { return }
            self.writer.forwardAudio(to: nil)
            self.deferTranscription()
        }
        dgStream = stream
        stream.start(accessToken: token, language: speechLanguage)
        writer.forwardAudio { [weak stream] in stream?.appendAudio($0) }
    }

    private func currentUtterances() -> [MeetingSegment] {
        guard let engine else { return [] }
        return UtteranceSplitter.utterances(from: engine.timedWords,
                                           offsetSeconds: takeBaseSeconds + engine.taskTimeOffset)
    }

    private func foldUtterances() {
        for segment in currentUtterances().dropFirst(emittedInTake) { appendFinal(segment) }
        liveLine = ""
    }

    private func appendFinal(_ segment: MeetingSegment, atBoundary: Bool = true) {
        let index = segments.count
        segments.append(segment)
        guard !networkMode.deferred else { return }
        queuedPolish.append(index)
        if atBoundary { settleQueuedSegments() }
    }

    private func settleQueuedSegments() {
        guard !queuedPolish.isEmpty else { return }
        for index in queuedPolish {
            let pending = MainActor.assumeIsolated {
                polisher.submit(segments[index].text, operation: polishOperation, onSettled: { [weak self] in
                    guard let self else { return }
                    self.pendingPolish.remove(index)
                    if self.visible { self.mirrorTranscript() }
                }) { [weak self] polished in
                    self?.segments[index].text = polished
                }
            }
            if pending { pendingPolish.insert(index) }
        }
        queuedPolish.removeAll()
        if visible { mirrorTranscript() }
    }

    private func mirrorTranscript() {
        let tentative = pendingPolish.union(queuedPolish)
        viewState.lines = segments.enumerated().compactMap { index, segment in
            segment.text.isEmpty ? nil : .init(id: index, segment: segment, isTentative: tentative.contains(index))
        }
        viewState.liveLine = liveLine
        viewState.elapsed = elapsed
    }

    func becameVisible() {
        viewState.levels = levels
        mirrorTranscript()
    }

    private var clock: TimeInterval {
        accumulatedSeconds + (startedAt.map { Date().timeIntervalSince($0) } ?? 0)
    }

    private func handleCommand(_ command: String) {
        switch command {
        case "pause": pause()
        case "resume": resume()
        case "stop": stop()
        default: break
        }
    }

    private func onTick() {
        if let command = MeetingCommands.take() { handleCommand(command) }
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
            if networkMode.deferred && !muted && level > 0.08 { noteSpeechActivity() }
            if writer.failed { audioWarning = true }
            if engine != nil {
                let utterances = currentUtterances()
                let finalized = utterances.dropLast()
                let new = finalized.dropFirst(emittedInTake)
                let line = utterances.last?.text ?? ""
                if !new.isEmpty || line != liveLine {
                    for segment in new { appendFinal(segment) }
                    emittedInTake = max(emittedInTake, finalized.count)
                    liveLine = line
                    if !muted, !new.isEmpty || !line.isEmpty { noteSpeechActivity() }
                    lastUtteranceAt = Date()
                    if visible { mirrorTranscript() }
                } else if !utterances.isEmpty && Date().timeIntervalSince(lastUtteranceAt) > 2 {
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
        dgStream?.sending = false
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
        updateConnectivity()
        guard fakeWords == nil, !forceOffline else { return }
        if let stream = dgStream {
            timeMap.anchor(sent: stream.sentSeconds, meeting: elapsed)
            stream.sending = true
        } else if !networkMode.deferred {
            startLiveRecognition()
        }
        writer.start(baseSeconds: elapsed, saveAudio: manifestSaved)
    }

    func toggleMute() {
        muted.toggle()
        if muted {
            writer.isMuted = true
            level = 0
        } else {
            if let stream = dgStream {
                timeMap.anchor(sent: stream.sentSeconds, meeting: clock)
            }
            writer.isMuted = false
        }
    }

    private func bankClock() {
        elapsed = clock
        accumulatedSeconds = elapsed
        startedAt = nil
    }

    func stop() {
        guard phase == .recording || phase == .paused else { return }
        setInactivityPrompt(false)
        updateConnectivity()
        bankClock()
        writer.stop()
        stopApple()
        settleQueuedSegments()
        tokenTask?.cancel()
        tokenTask = nil
        tick?.invalidate(); tick = nil
        levelTick?.invalidate(); levelTick = nil
        liveLine = ""
        level = 0
        phase = .stopped
        onStopped?()
    }

    @MainActor
    func finishStream() async {
        await dgStream?.finish()
        dgStream = nil
        settleQueuedSegments()
        await polisher.finish(grace: .milliseconds(650))
        pendingPolish.removeAll()
        if visible { mirrorTranscript() }
    }

    func finalizeAudio() throws {
        guard manifestSaved else { return }
        guard !PendingAudioWriter.segments(in: audioDirectory).isEmpty else {
            try FileManager.default.removeItem(at: audioDirectory)
            return
        }
        take.end = storedDuration
        take.state = hasPendingAudio ? .pending : .ready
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
        guard let fakeWords, fakeIndex < fakeWords.count else { level = 0; return }
        let end = min(fakeIndex + 2, fakeWords.count)
        liveLine = (liveLine + " " + fakeWords[fakeIndex..<end].joined(separator: " "))
            .trimmingCharacters(in: .whitespaces)
        fakeIndex = end
        if liveLine.count > 60 || end == fakeWords.count {
            segments.append(MeetingSegment(seconds: Int(elapsed), text: liveLine))
            liveLine = ""
        }
        level = Float.random(in: 0.3...0.8)
        if visible { mirrorTranscript() }
        if !muted { noteSpeechActivity() }
    }
}
