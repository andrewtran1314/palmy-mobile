import AVFoundation
import Foundation
import Observation
import Speech
import PalmyCore

/// Starts the microphone locally and adds realtime Deepgram on a usable connection.
@Observable
final class SpeechTranscriber {
    private(set) var finalText = ""
    private(set) var unfinalText = ""
    private(set) var previewText = ""
    private(set) var level: Float = 0
    /// Rolling 24-sample history of the smoothed mic level for the bars/glow.
    private(set) var levels: [Float] = Array(repeating: 0, count: 24)
    private(set) var isRunning = false
    private(set) var recordedSeconds: Double = 0
    /// True once the per-take cap is 30 s away.
    private(set) var capWarning = false
    @ObservationIgnored private var pendingCloudSeconds: Double = 0
    @ObservationIgnored var onCloudUsage: (Int, Int) -> Void = { _, _ in }
    private(set) var usedCloudSTT = false
    private(set) var hasCapturedSpeech = false
    var locale: Locale
    /// Supplies top tags + title words as contextual strings.
    var contextProvider: () async -> [String] = { [] }
    /// POST /v1/stt-token — argument is the provider preference order; nil
    /// in tests or when unconfigured.
    var tokenFetcher: ([String]) async -> ProxyExtractionProvider.SttCredential? = { _ in nil }
    var canStream: () -> Bool = { false }
    /// Preferred realtime providers for the cloud fallback path, in order.
    var streamProviders: [String] = ["deepgram", "soniox"]
    var polishOperation: LiveSpeechPolisher.Operation?

    @ObservationIgnored private var engine: (any TranscriptionEngine)?
    @ObservationIgnored private var finishingWhisper: WhisperSpeechEngine?
    @ObservationIgnored private var realtimeToken: Task<Void, Never>?
    @ObservationIgnored private var mirrorTimer: Timer?
    @ObservationIgnored private var engineStartedAt = Date()
    /// Finalized text from earlier engines in this take (after a mid-take
    /// engine swap), plus the running engine's latest published final.
    @ObservationIgnored private var textPrefix = ""
    @ObservationIgnored private var bufferedFinal = ""
    @ObservationIgnored private var speechPause = SpeechPause()
    @ObservationIgnored private var takeID = UUID()
    @ObservationIgnored private var finalSpeech = FinalSpeechText()
    @ObservationIgnored private let polisher = LiveSpeechPolisher()
    @ObservationIgnored private let localEngine: () -> (any TranscriptionEngine)?

    /// DEBUG: stream a canned transcript when `-PalmyFakeTranscript <text>` is set.
    private var fakeWords: [String]?
    var isFake: Bool { fakeWords != nil }
    private var fakeTimer: Timer?
    private var startedAt: Date?

    init(locale: Locale = Locale(identifier: "vi-VN"),
         localEngine: @escaping () -> (any TranscriptionEngine)? = {
             WhisperDecoder.modelURL == nil ? nil : WhisperSpeechEngine()
         }) {
        self.locale = locale
        self.localEngine = localEngine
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

    static func requestPermissions() async -> Bool {
        await withCheckedContinuation { cont in
            AVAudioApplication.requestRecordPermission { ok in cont.resume(returning: ok) }
        }
    }

    @MainActor
    func start() {
        realtimeToken?.cancel()
        realtimeToken = nil
        finishingWhisper?.stop()
        finishingWhisper = nil
        polisher.cancel()
        finalSpeech = FinalSpeechText()
        speechPause = SpeechPause()
        takeID = UUID()
        textPrefix = ""
        bufferedFinal = ""
        finalText = ""
        unfinalText = ""
        previewText = ""
        isRunning = true
        capWarning = false
        pendingCloudSeconds = 0
        usedCloudSTT = false
        hasCapturedSpeech = false
        startedAt = Date()
        recordedSeconds = 0
        if let fakeWords {
            streamFake(fakeWords)
            return
        }
        if let local = localEngine() {
            adopt(local)
            if let whisper = local as? WhisperSpeechEngine, canStream() {
                realtimeToken = Task { @MainActor [weak self, weak whisper] in
                    guard let credential = await self?.tokenFetcher(["deepgram"]),
                          !Task.isCancelled, let self, let whisper, self.engine === whisper,
                          self.canStream(), case .deepgram(let token) = credential else { return }
                    whisper.connectRealtime(accessToken: token)
                }
            }
        } else {
            startFallback(providers: streamProviders)
        }
    }

    private func startFallback(providers: [String]) {
        Task { @MainActor [id = takeID] in
            let ctx = await contextProvider()
            let cred = providers.isEmpty || !canStream() ? nil : await tokenFetcher(providers)
            guard takeID == id, isRunning else { return }
            if let cred {
                let providerName = cred.kind
                PerfLog.mark("stt credential \(providerName)")
                adopt(engine(for: cred, context: ctx))
            } else {
                PerfLog.mark("stt credential nil — apple")
                let authorized = await withCheckedContinuation { continuation in
                    SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
                }
                guard takeID == id, isRunning else { return }
                guard authorized else { stop(allowPolishCompletion: true); return }
                adoptApple(context: ctx)
            }
        }
    }

    /// Cloud engine for a minted credential.
    private func engine(for cred: ProxyExtractionProvider.SttCredential,
                        context: [String]) -> any TranscriptionEngine {
        switch cred {
        case .deepgram(let token):
            return DeepgramEngine(accessToken: token)
        case .soniox(let key):
            return SonioxEngine(apiKey: key,
                                languageHints: Self.languageHints(),
                                contextTerms: context)
        }
    }

    private func adoptApple(context: [String]) {
        let a = AppleSpeechEngine(locale: locale)
        a.contextualStrings = context
        adopt(a)
    }

    private func swapAfterFailure(of failed: any TranscriptionEngine) {
        guard engine === failed, isRunning else { return }
        let saved = textPrefix + TranscriptStitcher.append(existing: failed.finalText, segment: failed.unfinalText)
        bufferedFinal = saved
        unfinalText = ""
        settleBufferedText()
        textPrefix = saved.isEmpty ? "" : saved + " "
        failed.onEvent = nil
        realtimeToken?.cancel()
        realtimeToken = nil
        failed.stop()
        pendingCloudSeconds += failed.cloudAudioSeconds
        engine = nil
        let quickFail = Date().timeIntervalSince(engineStartedAt) < 3
        if failed is WhisperSpeechEngine { startFallback(providers: streamProviders) }
        else if quickFail {
            let dead = failed is DeepgramEngine ? "deepgram"
                : failed is SonioxEngine ? "soniox" : ""
            startFallback(providers: streamProviders.filter { $0 != dead })
        } else { startFallback(providers: []) }
    }

    /// Two-letter language hints: the device's preferred languages plus
    /// vi+en (the mix this app's users actually dictate in) — hints are
    /// strict, so leaving a real language out would break recognition.
    static func languageHints() -> [String] {
        var seen = Set<String>()
        let hints = (Locale.preferredLanguages
            .compactMap { Locale(identifier: $0).language.languageCode?.identifier }
            + ["vi", "en"])
            .filter { seen.insert($0).inserted }
        return Array(hints.prefix(4))
    }

    private func adopt(_ e: any TranscriptionEngine) {
        guard isRunning else { e.stop(); return }
        engine = e
        engineStartedAt = Date()
        e.onEvent = { [weak self, weak e] event in
            guard let self, let e, self.engine === e else { return }
            switch event {
            case .capWarning: self.capWarning = true
            case .finished: self.stop(allowPolishCompletion: true)
            case .failed:
                DispatchQueue.main.async { self.swapAfterFailure(of: e) }
            case .utteranceEnded:
                self.mirrorText(from: e)
                self.settleBufferedText()
            case .textChanged: break
            }
        }
        e.start()
        mirrorTimer?.invalidate()
        // Cheap mirror: copy engine outputs into the @Observable surface.
        mirrorTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            guard let self, let engine = self.engine else { return }
            self.mirrorText(from: engine)
            if let whisper = engine as? WhisperSpeechEngine {
                if whisper.hasSpeech { self.hasCapturedSpeech = true }
            }
            if self.speechPause.consumeIfQuiet(at: ProcessInfo.processInfo.systemUptime) {
                if let apple = engine as? AppleSpeechEngine, !self.unfinalText.isEmpty {
                    apple.restartTask()
                } else if self.unfinalText.isEmpty {
                    self.settleBufferedText()
                }
            }
            self.level = engine.level
            self.levels.removeFirst()
            self.levels.append(engine.level)
        }
    }

    private func mirrorText(from engine: any TranscriptionEngine) {
        let raw = (textPrefix + engine.finalText).trimmingCharacters(in: .whitespacesAndNewlines)
        let interim = engine.unfinalText
        let changed = raw != bufferedFinal || interim != unfinalText
        if changed || engine.level > 0.16 {
            speechPause.markActivity(at: ProcessInfo.processInfo.systemUptime)
        }
        guard changed else { return }
        bufferedFinal = raw
        unfinalText = interim
        updatePresentation()
    }

    private func settleBufferedText(submit: Bool = true) {
        if let added = finalSpeech.update(bufferedFinal), submit {
            let pending = MainActor.assumeIsolated {
                polisher.submit(added.raw, operation: polishOperation, onSettled: { [weak self] in
                    guard let self else { return }
                    self.finalSpeech.setPending(false, for: added.id)
                    self.updatePresentation()
                }) { [weak self] polished in
                    self?.finalSpeech.apply(polished, to: added.id)
                }
            }
            finalSpeech.setPending(pending, for: added.id)
        }
        updatePresentation()
    }

    private func updatePresentation() {
        finalText = finalSpeech.settled
        let bufferedSuffix = bufferedFinal.hasPrefix(finalSpeech.raw)
            ? String(bufferedFinal.dropFirst(finalSpeech.raw.count)) : bufferedFinal
        previewText = joined(finalSpeech.preview, bufferedSuffix, unfinalText)
    }

    private func joined(_ parts: String...) -> String {
        parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    private func streamFake(_ words: [String]) {
        var i = 0
        var pauseTicks = 0
        fakeTimer = Timer.scheduledTimer(withTimeInterval: 0.28, repeats: true) { [weak self] t in
            guard let self else { t.invalidate(); return }
            if pauseTicks > 0 { pauseTicks -= 1; return }
            if i < words.count {
                let word = words[i]
                i += 1
                if word == "|" {
                    self.bufferedFinal = self.rawTranscript
                    self.unfinalText = ""
                    self.level = 0
                    self.settleBufferedText()
                    pauseTicks = 15
                    return
                }
                self.unfinalText = self.joined(self.unfinalText, word)
                self.updatePresentation()
                self.level = Float.random(in: 0.3...0.8)
                self.levels.removeFirst()
                self.levels.append(self.level)
            } else {
                self.level = 0
                self.isRunning = false
                t.invalidate()
            }
        }
    }

    func stop(allowPolishCompletion: Bool = false) {
        if allowPolishCompletion, finishingWhisper != nil { return }
        realtimeToken?.cancel()
        realtimeToken = nil
        if let startedAt { recordedSeconds = Date().timeIntervalSince(startedAt) }
        isRunning = false
        startedAt = nil
        fakeTimer?.invalidate(); fakeTimer = nil
        mirrorTimer?.invalidate(); mirrorTimer = nil
        if let engine {
            engine.onEvent = nil
            if let whisper = engine as? WhisperSpeechEngine, allowPolishCompletion {
                whisper.endInput()
                pendingCloudSeconds += whisper.cloudAudioSeconds
                finishingWhisper = whisper
                bufferedFinal = textPrefix + whisper.finalText
                unfinalText = whisper.unfinalText
                updatePresentation()
                reportCloudUsage()
                self.engine = nil
                level = 0
                levels = Array(repeating: 0, count: 24)
                return
            }
            engine.stop()
            pendingCloudSeconds += engine.cloudAudioSeconds
            let committed = TranscriptStitcher.append(existing: engine.finalText, segment: engine.unfinalText)
            bufferedFinal = (textPrefix + committed).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            bufferedFinal = rawTranscript
        }
        unfinalText = ""
        settleBufferedText(submit: allowPolishCompletion)
        reportCloudUsage()
        if !allowPolishCompletion {
            finishingWhisper?.stop()
            finishingWhisper = nil
            MainActor.assumeIsolated { polisher.cancel() }
            finalSpeech.settleAll()
            updatePresentation()
        }
        engine = nil
        textPrefix = ""
        level = 0
        levels = Array(repeating: 0, count: 24)
    }

    private func reportCloudUsage() {
        guard pendingCloudSeconds > 0 else { return }
        let seconds = Int(ceil(pendingCloudSeconds))
        pendingCloudSeconds = 0
        usedCloudSTT = true
        let words = rawTranscript.split(whereSeparator: \.isWhitespace).count
        onCloudUsage(words, seconds)
    }

    @MainActor
    func finishRecognition() async {
        guard let whisper = finishingWhisper else { return }
        await whisper.finish()
        guard finishingWhisper === whisper, !Task.isCancelled else { return }
        finishingWhisper = nil
        bufferedFinal = (textPrefix + TranscriptStitcher.append(existing: whisper.finalText,
                                                               segment: whisper.unfinalText))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        unfinalText = ""
        textPrefix = ""
        settleBufferedText()
    }

    @MainActor
    func finishPolishing(grace: Duration = .milliseconds(650)) async {
        let id = takeID
        await finishRecognition()
        await polisher.finish(grace: grace)
        guard takeID == id, !Task.isCancelled else { return }
        finalSpeech.settleAll()
        updatePresentation()
    }

    var rawTranscript: String { joined(bufferedFinal, unfinalText) }

    var transcript: String { joined(finalText, previewText) }
}
