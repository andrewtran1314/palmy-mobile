import AVFoundation
import Foundation
import PalmyCore
import Speech

/// On-device dictation via SFSpeechRecognizer: dictation hint + punctuation,
/// on-device when supported, contextual strings, seamless task restart for
/// long takes, interruption-safe. Never writes audio to disk.
final class AppleSpeechEngine: NSObject, TranscriptionEngine {
    private(set) var finalText = ""
    private(set) var unfinalText = ""
    private(set) var level: Float = 0
    private(set) var isRunning = false
    private(set) var recordedSeconds: Double = 0
    /// Word timings of the current task's latest result — drives the
    /// Notetaker's utterance splitting. Reset on every task restart.
    private(set) var timedWords: [TimedWord] = []
    /// Seconds of audio handled by earlier tasks in this take — add it to
    /// `TimedWord.timestamp` for take-relative times.
    private(set) var taskTimeOffset: TimeInterval = 0
    var onEvent: (@Sendable (TranscriptionEvent) -> Void)?

    var locale: Locale
    /// Top tags + distinctive title words biasing recognition.
    var contextualStrings: [String] = []
    /// Muted input still runs the session but feeds it nothing.
    var isMuted = false

    private let engine = AVAudioEngine()
    private var recognizer: SFSpeechRecognizer?
    /// Cached at start(): reading it hits the speech daemon over a
    /// synchronous XPC — doing it per task restart stalls the main thread.
    private var onDeviceSupported = false
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var startedAt: Date?
    private var taskStartedAt: Date?
    /// Max 5 minutes per take; warn 30 s before.
    private let capSeconds: TimeInterval = 300
    private var capTimer: Timer?
    private var interruptionObserver: NSObjectProtocol?
    private var meterState = AudioLevelMeter()
    private var publishTick = 0
    private var usesMicrophone = false

    init(locale: Locale) {
        self.locale = locale
        super.init()
    }

    func start() {
        start(usingMicrophone: true)
    }

    func start(usingMicrophone: Bool) {
        isRunning = true
        startedAt = Date()
        recordedSeconds = 0
        recognizer = SFSpeechRecognizer(locale: locale)
        guard let recognizer, recognizer.isAvailable else {
            isRunning = false
            onEvent?(.finished)
            return
        }
        onDeviceSupported = recognizer.supportsOnDeviceRecognition
        self.usesMicrophone = usingMicrophone
        if usingMicrophone {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try? session.setActive(true, options: .notifyOthersOnDeactivation)
            interruptionObserver = NotificationCenter.default.addObserver(
                forName: AVAudioSession.interruptionNotification,
                object: session, queue: .main) { [weak self] note in
                    guard let self,
                          (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                            .map(AVAudioSession.InterruptionType.init(rawValue:)) == .began
                    else { return }
                    self.stop()
                    self.onEvent?(.finished)
                }
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            meterState = AudioLevelMeter()
            publishTick = 0
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
                guard let self else { return }
                var v: Float
                if self.isMuted {
                    v = self.meterState.silence()
                } else {
                    self.appendAudio(buffer)
                    v = self.meterState.push(buffer)
                }
                self.publishTick += 1
                if self.publishTick % 2 == 0 || v == 0 {
                    DispatchQueue.main.async { self.level = v }
                }
            }
        }
        startTask(recognizer: recognizer)
        if usingMicrophone { try? engine.start() }
        capTimer = Timer.scheduledTimer(withTimeInterval: capSeconds - 30,
                                        repeats: false) { [weak self] _ in
            guard let self, self.isRunning else { return }
            self.onEvent?(.capWarning)
            self.capTimer = Timer.scheduledTimer(withTimeInterval: 30,
                                                 repeats: false) { [weak self] _ in
                self?.stop()
                self?.onEvent?(.finished)
            }
        }
    }

    func appendAudio(_ buffer: AVAudioPCMBuffer) {
        request?.append(buffer)
    }

    /// One recognition task; on natural end or error mid-take it restarts so
    /// dictation continues seamlessly — the accumulated text is stitched on.
    private func startTask(recognizer: SFSpeechRecognizer) {
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.addsPunctuation = true
        req.taskHint = .dictation
        if !contextualStrings.isEmpty { req.contextualStrings = contextualStrings }
        if onDeviceSupported {
            req.requiresOnDeviceRecognition = true
        }
        request = req
        taskStartedAt = Date()
        timedWords = []
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            guard let self else { return }
            DispatchQueue.main.async {
                guard self.request === req else { return }
                if let result {
                    self.timedWords = result.bestTranscription.segments.map {
                        TimedWord(timestamp: $0.timestamp, duration: $0.duration,
                                  text: $0.substring)
                    }
                    self.unfinalText = result.isFinal
                        ? "" : result.bestTranscription.formattedString
                }
                let taskEnded = result?.isFinal == true || error != nil
                if taskEnded && self.isRunning {
                    // Task hit its limit or ended — restart and keep going.
                    self.foldTask(result?.bestTranscription.formattedString)
                    self.startTask(recognizer: recognizer)
                    self.onEvent?(.utteranceEnded)
                }
            }
        }
    }

    /// Fold the current task's text into `finalText`, bank its audio time in
    /// `taskTimeOffset`, and clear for the next task.
    private func foldTask(_ lastText: String?) {
        let segment = lastText ?? unfinalText
        finalText = TranscriptStitcher.append(existing: finalText, segment: segment)
        unfinalText = ""
        if let taskStartedAt { taskTimeOffset += Date().timeIntervalSince(taskStartedAt) }
        self.taskStartedAt = nil
        timedWords = []
        request?.endAudio()
        task = nil
        request = nil
    }

    /// End the current recognition task and start a fresh one mid-take —
    /// keeps on-device recognition fresh during pauses.
    func restartTask() {
        guard isRunning, let recognizer else { return }
        let previous = task
        foldTask(nil)
        previous?.cancel()
        startTask(recognizer: recognizer)
        onEvent?(.utteranceEnded)
    }

    func stop() {
        if let startedAt { recordedSeconds = Date().timeIntervalSince(startedAt) }
        isRunning = false
        startedAt = nil
        capTimer?.invalidate(); capTimer = nil
        if let obs = interruptionObserver {
            NotificationCenter.default.removeObserver(obs)
            interruptionObserver = nil
        }
        if usesMicrophone {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
            usesMicrophone = false
        }
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        // Fold the last partial into the final text on stop.
        if !unfinalText.isEmpty {
            finalText = TranscriptStitcher.append(existing: finalText, segment: unfinalText)
        }
        unfinalText = ""
        level = 0
    }
}
