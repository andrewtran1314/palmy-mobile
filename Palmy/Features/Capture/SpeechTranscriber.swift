import Foundation
import Speech
import AVFoundation
import Observation

/// On-device speech-to-text for the voice capture sheet.
/// Streams transcript + audio level; prefers on-device recognition.
@Observable
final class SpeechTranscriber: NSObject {
    private(set) var finalText = ""
    private(set) var unfinalText = ""
    private(set) var level: Float = 0
    private(set) var isRunning = false
    /// Seconds captured in the current/last session.
    private(set) var recordedSeconds: Double = 0
    private var startedAt: Date?
    var locale: Locale = Locale(identifier: "vi-VN")

    private let engine = AVAudioEngine()
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?

    /// DEBUG: stream a canned transcript when the arg `-PalmyFakeTranscript <text>` is set.
    private var fakeWords: [String]?
    var isFake: Bool { fakeWords != nil }
    private var fakeTimer: Timer?

    override init() {
        super.init()
        #if DEBUG
        if let idx = ProcessInfo.processInfo.arguments.firstIndex(of: "-PalmyFakeTranscript"),
           ProcessInfo.processInfo.arguments.indices.contains(idx + 1) {
            fakeWords = ProcessInfo.processInfo.arguments[idx + 1]
                .components(separatedBy: .whitespaces).filter { !$0.isEmpty }
        }
        #endif
    }

    static func requestPermissions() async -> Bool {
        let speechOK = await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status == .authorized)
            }
        }
        guard speechOK else { return false }
        return await withCheckedContinuation { cont in
            AVAudioApplication.requestRecordPermission { ok in cont.resume(returning: ok) }
        }
    }

    func start() {
        isRunning = true
        startedAt = Date()
        recordedSeconds = 0
        if let fakeWords {
            streamFake(fakeWords)
            return
        }
        recognizer = SFSpeechRecognizer(locale: locale)
        guard let recognizer, recognizer.isAvailable else { return }
        request = SFSpeechAudioBufferRecognitionRequest()
        guard let request else { return }
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.record, mode: .measurement, options: .duckOthers)
        try? session.setActive(true, options: .notifyOthersOnDeactivation)
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            self.request?.append(buffer)
            if let channel = buffer.floatChannelData?[0] {
                var sum: Float = 0
                for i in 0..<Int(buffer.frameLength) { sum += abs(channel[i]) }
                let avg = sum / max(Float(buffer.frameLength), 1)
                DispatchQueue.main.async { self.level = min(avg * 8, 1) }
            }
        }
        task = recognizer.recognitionTask(with: request) { [weak self] result, _ in
            guard let self, let result else { return }
            DispatchQueue.main.async {
                self.finalText = result.bestTranscription.formattedString
                if !result.isFinal {
                    self.unfinalText = ""
                } else {
                    self.unfinalText = ""
                }
            }
        }
        try? engine.start()
    }

    private func streamFake(_ words: [String]) {
        var i = 0
        fakeTimer = Timer.scheduledTimer(withTimeInterval: 0.28, repeats: true) { [weak self] t in
            guard let self else { t.invalidate(); return }
            if i < words.count {
                self.finalText = words[...i].joined(separator: " ")
                self.unfinalText = i + 1 < words.count ? words[i + 1] : ""
                self.level = Float.random(in: 0.3...0.8)
                i += 1
            } else {
                self.unfinalText = ""
                self.level = 0
                self.isRunning = false
                t.invalidate()
            }
        }
    }

    func stop() {
        if let startedAt { recordedSeconds = Date().timeIntervalSince(startedAt) }
        isRunning = false
        self.startedAt = nil
        fakeTimer?.invalidate(); fakeTimer = nil
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        level = 0
        unfinalText = ""
    }

    var transcript: String { (finalText + " " + unfinalText).trimmingCharacters(in: .whitespaces) }
}
