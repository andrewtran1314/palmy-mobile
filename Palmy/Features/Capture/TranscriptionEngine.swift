import Foundation
import os

/// A live dictation engine. Implementations: AppleSpeechEngine (on-device
/// SFSpeechRecognizer) and SonioxEngine (WebSocket realtime).
protocol TranscriptionEngine: AnyObject {
    var finalText: String { get }
    var unfinalText: String { get }
    var level: Float { get }
    var isRunning: Bool { get }
    var recordedSeconds: Double { get }
    var cloudAudioSeconds: Double { get }
    func start()
    func stop()
    var onEvent: (@Sendable (TranscriptionEvent) -> Void)? { get set }
}

extension TranscriptionEngine {
    var cloudAudioSeconds: Double { 0 }
}

struct CloudAudioMeter {
    private let bytes = OSAllocatedUnfairLock(initialState: 0)

    var seconds: Double { bytes.withLock { Double($0) / 32_000 } }

    func recordPCM16(_ data: Data) { bytes.withLock { $0 += data.count } }
}

enum TranscriptionEvent {
    case textChanged
    case utteranceEnded
    case finished          // engine ended on its own (endpoint, cap, task end)
    case failed            // unrecoverable error — caller may swap engines
    case capWarning        // 30 s before the per-take cap
}

/// Pure stitching logic for seamless long dictation: when a recognition task
/// ends mid-take the next task starts from empty — join segments cleanly.
enum TranscriptStitcher {
    /// Append a new finalized segment to the accumulated text.
    static func append(existing: String, segment: String) -> String {
        let seg = segment.trimmingCharacters(in: .whitespaces)
        guard !seg.isEmpty else { return existing }
        let cur = existing.trimmingCharacters(in: .whitespaces)
        guard !cur.isEmpty else { return seg }
        // Avoid duplicating when the new task re-heard the tail of the last one.
        let words = cur.split(separator: " ")
        let tail = words.suffix(6).joined(separator: " ")
        if !tail.isEmpty, seg.hasPrefix(tail) { return cur + String(seg.dropFirst(tail.count)) }
        return cur + " " + seg
    }
}
