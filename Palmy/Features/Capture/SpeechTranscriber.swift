import AVFoundation
import Foundation
import Observation
import Speech

/// Facade the capture view drives: picks Soniox when the proxy mints a token,
/// else Apple on-device — silently. Streams transcript + audio level.
@Observable
final class SpeechTranscriber {
    private(set) var finalText = ""
    private(set) var unfinalText = ""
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
    /// POST /v1/stt-token — nil in tests or when unconfigured.
    var tokenFetcher: () async -> String? = { nil }

    @ObservationIgnored private var engine: (any TranscriptionEngine)?
    @ObservationIgnored private var mirrorTimer: Timer?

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

    func start() {
        isRunning = true
        capWarning = false
        usedCloudSTT = false
        startedAt = Date()
        recordedSeconds = 0
        if let fakeWords {
            streamFake(fakeWords)
            return
        }
        // Engine choice happens off the main thread: Soniox needs a token
        // round-trip first, Apple starts without one.
        Task { @MainActor in
            let ctx = await contextProvider()
            if let key = await tokenFetcher() {
                usedCloudSTT = true
                let s = SonioxEngine(apiKey: key,
                                     languageHints: Self.languageHints(for: locale),
                                     contextTerms: ctx)
                adopt(s)
            } else {
                let a = AppleSpeechEngine(locale: locale)
                a.contextualStrings = ctx
                adopt(a)
            }
        }
    }

    /// Two-letter language hints from the dictation locale, preferred first.
    static func languageHints(for locale: Locale) -> [String] {
        var hints = [locale.language.languageCode?.identifier ?? "en"]
        let extra = Locale.preferredLanguages
            .compactMap { Locale(identifier: $0).language.languageCode?.identifier }
            .filter { !hints.contains($0) }
        hints.append(contentsOf: extra)
        return Array(hints.prefix(3))
    }

    private func adopt(_ e: any TranscriptionEngine) {
        guard isRunning else { e.stop(); return }
        engine = e
        e.onEvent = { [weak self] event in
            guard let self else { return }
            switch event {
            case .capWarning: self.capWarning = true
            case .finished: self.stop()
            case .textChanged: break  // mirror timer picks it up
            }
        }
        e.start()
        // Cheap mirror: copy engine outputs into the @Observable surface.
        mirrorTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            guard let self, let engine = self.engine else { return }
            self.finalText = engine.finalText
            self.unfinalText = engine.unfinalText
            self.level = engine.level
            self.levels.removeFirst()
            self.levels.append(engine.level)
        }
    }

    private func streamFake(_ words: [String]) {
        var i = 0
        fakeTimer = Timer.scheduledTimer(withTimeInterval: 0.28, repeats: true) { [weak self] t in
            guard let self else { t.invalidate(); return }
            if i < words.count {
                self.finalText = words[...i].joined(separator: " ")
                self.unfinalText = i + 1 < words.count ? words[i + 1] : ""
                self.level = Float.random(in: 0.3...0.8)
                self.levels.removeFirst()
                self.levels.append(self.level)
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
        startedAt = nil
        fakeTimer?.invalidate(); fakeTimer = nil
        mirrorTimer?.invalidate(); mirrorTimer = nil
        engine?.stop()
        if let engine {
            finalText = engine.finalText
            unfinalText = ""
        }
        engine = nil
        level = 0
        levels = Array(repeating: 0, count: 24)
    }

    var transcript: String { (finalText + " " + unfinalText).trimmingCharacters(in: .whitespaces) }
}
