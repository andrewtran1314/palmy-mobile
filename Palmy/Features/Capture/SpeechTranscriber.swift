import AVFoundation
import Foundation
import Observation
import Speech
import PalmyCore

/// Facade the capture view drives: picks Soniox when the proxy mints a token,
/// else Apple on-device — silently. Streams transcript + audio level.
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
    /// True when this take ran on the cloud STT engine (voice-seconds
    /// reporting applies only then — on-device Apple dictation is free).
    private(set) var usedCloudSTT = false
    var locale: Locale
    /// Supplies top tags + title words as contextual strings.
    var contextProvider: () async -> [String] = { [] }
    /// POST /v1/stt-token — argument is the provider preference order; nil
    /// in tests or when unconfigured.
    var tokenFetcher: ([String]) async -> ProxyExtractionProvider.SttCredential? = { _ in nil }
    var polishOperation: LiveSpeechPolisher.Operation?

    @ObservationIgnored private var engine: (any TranscriptionEngine)?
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

    /// DEBUG: stream a canned transcript when `-PalmyFakeTranscript <text>` is set.
    private var fakeWords: [String]?
    var isFake: Bool { fakeWords != nil }
    private var fakeTimer: Timer?
    private var startedAt: Date?

    init(locale: Locale = Locale(identifier: "vi-VN")) {
        self.locale = locale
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

    @MainActor
    func start() {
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
        usedCloudSTT = false
        startedAt = Date()
        recordedSeconds = 0
        if let fakeWords {
            streamFake(fakeWords)
            return
        }
        // Engine choice happens off the main thread: cloud STT needs a
        // token round-trip first, Apple starts without one.
        Task { @MainActor [id = takeID] in
            let ctx = await contextProvider()
            let cred = await tokenFetcher(["deepgram", "soniox"])
            guard takeID == id, isRunning else { return }
            if let cred {
                usedCloudSTT = true
                let providerName = cred.kind
                PerfLog.mark("stt credential \(providerName)")
                adopt(engine(for: cred, context: ctx))
            } else {
                PerfLog.mark("stt credential nil — apple")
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

    /// Engine died mid-take: keep the text already received and continue on
    /// the next engine down the list — Soniox if Deepgram failed at the
    /// start, else on-device Apple.
    private func swapAfterFailure(of failed: any TranscriptionEngine) {
        guard engine === failed, isRunning else { return }
        let saved = textPrefix + TranscriptStitcher.append(existing: failed.finalText, segment: failed.unfinalText)
        bufferedFinal = saved
        unfinalText = ""
        settleBufferedText()
        textPrefix = saved.isEmpty ? "" : saved + " "
        failed.onEvent = nil
        failed.stop()
        engine = nil
        let quickFail = Date().timeIntervalSince(engineStartedAt) < 3
        Task { @MainActor [id = takeID] in
            let ctx = await contextProvider()
            let cred = quickFail && failed is DeepgramEngine ? await tokenFetcher(["soniox"]) : nil
            guard takeID == id, isRunning else { return }
            if let cred {
                adopt(engine(for: cred, context: ctx))
            } else {
                adoptApple(context: ctx)
            }
        }
    }

    /// Two-letter language hints from the device's preferred languages.
    static func languageHints() -> [String] {
        let hints = Locale.preferredLanguages
            .compactMap { Locale(identifier: $0).language.languageCode?.identifier }
        return Array(hints.prefix(3))
    }

    private func adopt(_ e: any TranscriptionEngine) {
        guard isRunning else { e.stop(); return }
        engine = e
        engineStartedAt = Date()
        e.onEvent = { [weak self] event in
            guard let self, self.engine === e else { return }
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
        if let startedAt { recordedSeconds = Date().timeIntervalSince(startedAt) }
        isRunning = false
        startedAt = nil
        fakeTimer?.invalidate(); fakeTimer = nil
        mirrorTimer?.invalidate(); mirrorTimer = nil
        if let engine {
            engine.onEvent = nil
            engine.stop()
            let committed = TranscriptStitcher.append(existing: engine.finalText, segment: engine.unfinalText)
            bufferedFinal = (textPrefix + committed).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            bufferedFinal = rawTranscript
        }
        unfinalText = ""
        settleBufferedText(submit: allowPolishCompletion)
        if !allowPolishCompletion {
            MainActor.assumeIsolated { polisher.cancel() }
            finalSpeech.settleAll()
            updatePresentation()
        }
        engine = nil
        textPrefix = ""
        level = 0
        levels = Array(repeating: 0, count: 24)
    }

    @MainActor
    func finishPolishing() async {
        let id = takeID
        await polisher.finish(grace: .milliseconds(650))
        guard takeID == id, !Task.isCancelled else { return }
        finalSpeech.settleAll()
        updatePresentation()
    }

    var rawTranscript: String { joined(bufferedFinal, unfinalText) }

    var transcript: String { joined(finalText, previewText) }
}
