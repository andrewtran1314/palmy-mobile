import AVFoundation
import Foundation
import Observation
import PalmyCore

/// Long-form meeting recording on Apple on-device speech. Chains
/// AppleSpeechEngine takes, splits the transcript into `[mm:ss]` segments,
/// supports pause/resume/mute, auto-stops after 15 min of silence and at the
/// configured max length. Audio is never written to disk.
@Observable
final class MeetingRecorder {
    enum Phase { case idle, recording, paused, stopped }

    private(set) var phase: Phase = .idle
    private(set) var level: Float = 0
    /// Timestamped finalized segments.
    private(set) var segments: [MeetingSegment] = []
    /// The in-flight line (latest partial) for the rolling transcript.
    private(set) var liveLine = ""
    private(set) var elapsed: TimeInterval = 0
    private(set) var muted = false

    /// Wall clock of the current run segment (pause-aware).
    private(set) var startedAt: Date?
    private var accumulated: TimeInterval = 0

    var locale: Locale
    /// Auto-stop after this much silence (15 min).
    var silenceLimit: TimeInterval = 15 * 60
    /// Hard cap from Settings › Notetaker.
    var maxLength: TimeInterval = TimeInterval(AppPrefs.notetakerMaxMinutes * 60)

    private var engine: AppleSpeechEngine?
    private var tick: Timer?
    private var lastTextChangeAt = Date()
    private var lastText = ""
    /// Seconds where the current unfinalized text began.
    private var liveStartSeconds: Int = 0

    /// DEBUG: `-PalmyFakeTranscript <words>` streams a canned transcript.
    private var fakeWords: [String]?
    private var fakeIndex = 0

    init(locale: Locale) {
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

    var transcript: String { MeetingTranscript.render(segments) }
    var lastLine: String {
        liveLine.isEmpty ? (segments.last?.text ?? "") : liveLine
    }

    func start() {
        guard phase == .idle || phase == .stopped else { return }
        segments = []
        liveLine = ""
        accumulated = 0
        elapsed = 0
        startedAt = Date()
        lastTextChangeAt = Date()
        lastText = ""
        liveStartSeconds = 0
        // Drop any command left behind by a previous run's Live Activity.
        _ = MeetingCommands.take()
        phase = .recording
        if fakeWords == nil { startEngine() }
        tick = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.onTick()
        }
        if fakeWords != nil { fakeIndex = 0 }
    }

    private func startEngine() {
        let e = AppleSpeechEngine(locale: locale)
        e.isMuted = muted
        e.onEvent = { [weak self] event in
            guard let self else { return }
            switch event {
            case .finished:
                // Cap/interruption mid-meeting: take the text and chain a
                // fresh take so recording just continues.
                self.foldEngineText()
                if self.phase == .recording { self.startEngine() }
            case .capWarning, .textChanged:
                break
            }
        }
        engine = e
        e.start()
    }

    /// Cut whatever the engine finalized so far into a segment.
    private func foldEngineText() {
        guard let engine else { return }
        let text = (engine.finalText + " " + engine.unfinalText)
            .trimmingCharacters(in: .whitespaces)
        if text.count > lastText.count {
            let newPart = String(text.dropFirst(lastText.count))
                .trimmingCharacters(in: .whitespaces)
            if !newPart.isEmpty {
                segments.append(MeetingSegment(seconds: liveStartSeconds, text: newPart))
                liveStartSeconds = Int(elapsed)
            }
        }
        lastText = text
    }

    private func onTick() {
        guard phase == .recording else { return }
        if let startedAt { elapsed = accumulated + Date().timeIntervalSince(startedAt) }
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
        } else {
            let text = ((engine?.finalText ?? "") + " " + (engine?.unfinalText ?? ""))
                .trimmingCharacters(in: .whitespaces)
            if text != lastText {
                if text.count > lastText.count {
                    liveLine = String(text.dropFirst(lastText.count))
                        .trimmingCharacters(in: .whitespaces)
                }
                lastText = text
                lastTextChangeAt = Date()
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
        foldEngineText()
        if let startedAt { accumulated += Date().timeIntervalSince(startedAt) }
        startedAt = nil
        engine?.stop()
        engine = nil
        liveLine = ""
        level = 0
        phase = .paused
    }

    func resume() {
        guard phase == .paused else { return }
        startedAt = Date()
        lastText = ""
        liveStartSeconds = Int(elapsed)
        phase = .recording
        if fakeWords == nil { startEngine() }
    }

    func toggleMute() {
        muted.toggle()
        engine?.isMuted = muted
        if muted { level = 0 }
    }

    func stop() {
        guard phase == .recording || phase == .paused else { return }
        if phase == .recording { foldEngineText() }
        if let startedAt { accumulated += Date().timeIntervalSince(startedAt) }
        startedAt = nil
        elapsed = accumulated
        engine?.stop()
        engine = nil
        tick?.invalidate(); tick = nil
        liveLine = ""
        level = 0
        phase = .stopped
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
                segments.append(MeetingSegment(seconds: liveStartSeconds, text: liveLine))
                liveStartSeconds = Int(elapsed)
                liveLine = ""
            }
            fakeIndex += take
            level = Float.random(in: 0.3...0.8)
            lastTextChangeAt = Date()
        } else {
            level = 0
        }
    }
}
