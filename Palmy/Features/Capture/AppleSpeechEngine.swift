import AVFoundation
import Foundation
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
    var onEvent: (@Sendable (TranscriptionEvent) -> Void)?

    var locale: Locale
    /// Top tags + distinctive title words biasing recognition.
    var contextualStrings: [String] = []
    /// Muted input still runs the session but feeds it nothing.
    var isMuted = false

    private let engine = AVAudioEngine()
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var startedAt: Date?
    /// Max 5 minutes per take; warn 30 s before.
    private let capSeconds: TimeInterval = 300
    private var capTimer: Timer?
    private var interruptionObserver: NSObjectProtocol?

    init(locale: Locale) {
        self.locale = locale
        super.init()
    }

    func start() {
        isRunning = true
        startedAt = Date()
        recordedSeconds = 0
        recognizer = SFSpeechRecognizer(locale: locale)
        guard let recognizer, recognizer.isAvailable else {
            isRunning = false
            onEvent?(.finished)
            return
        }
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
                // Interruption → stop cleanly, keep the transcript so far.
                self.stop()
                self.onEvent?(.finished)
            }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self, !self.isMuted else { self?.level = 0; return }
            self.request?.append(buffer)
            if let channel = buffer.floatChannelData?[0] {
                var sum: Float = 0
                for i in 0..<Int(buffer.frameLength) { sum += abs(channel[i]) }
                let avg = sum / max(Float(buffer.frameLength), 1)
                DispatchQueue.main.async { self.level = min(avg * 8, 1) }
            }
        }
        startTask(recognizer: recognizer)
        try? engine.start()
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

    /// One recognition task; on natural end or error mid-take it restarts so
    /// dictation continues seamlessly — the accumulated text is stitched on.
    private func startTask(recognizer: SFSpeechRecognizer) {
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.addsPunctuation = true
        req.taskHint = .dictation
        if !contextualStrings.isEmpty { req.contextualStrings = contextualStrings }
        if recognizer.supportsOnDeviceRecognition {
            req.requiresOnDeviceRecognition = true
        }
        request = req
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            guard let self else { return }
            DispatchQueue.main.async {
                if let result {
                    self.unfinalText = result.isFinal
                        ? "" : result.bestTranscription.formattedString
                }
                let taskEnded = result?.isFinal == true || error != nil
                if taskEnded && self.isRunning {
                    // Task hit its limit or ended — restart and keep going.
                    let segment = result?.bestTranscription.formattedString ?? ""
                    self.finalText = TranscriptStitcher.append(
                        existing: self.finalText, segment: segment)
                    self.unfinalText = ""
                    self.request?.endAudio()
                    self.task = nil
                    self.request = nil
                    self.startTask(recognizer: recognizer)
                }
            }
        }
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
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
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
