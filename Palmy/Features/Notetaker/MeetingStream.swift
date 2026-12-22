import Foundation

/// One transcript result from a live meeting STT stream — a finalized
/// utterance chunk or the current interim hypothesis.
struct MeetingStreamResult {
    let transcript: String
    let isFinal: Bool
    /// Seconds of sent audio where this result begins.
    let start: TimeInterval
    let speechStart: TimeInterval?
    let speechEnd: TimeInterval?
    let speaker: Int?
    let mixedSpeakers: Bool
}

/// A long-lived live STT connection for meeting recording (Deepgram or
/// Soniox). PCM16 16 kHz audio goes in via `appendPCM16`; results arrive
/// on the main queue. Pauses/mutes drop buffers without closing the
/// socket; a stop sends the provider's close frame and drains the last
/// finals. Timestamps are in *sent-audio* seconds — callers map them to
/// meeting seconds with `DeepgramTimeMap`.
protocol MeetingStream: AnyObject {
    var onResult: (MeetingStreamResult) -> Void { get set }
    var onSpeechStarted: () -> Void { get set }
    var onUtteranceEnded: () -> Void { get set }
    /// Terminal socket failure — the recorder decides what to do.
    var onFailure: () -> Void { get set }
    /// False while paused/muted: buffers are dropped (not sent, not counted).
    var sending: Bool { get set }
    /// Seconds of audio actually sent on this connection — the time axis
    /// result `start` fields refer to.
    var sentSeconds: TimeInterval { get }

    func appendPCM16(_ pcm: Data)
    /// Graceful close: send the end-of-stream signal and wait briefly for
    /// the last finals. Returns false when the drain timed out.
    @MainActor func finish(seconds: TimeInterval) async -> Bool
    /// Immediate teardown — used when failing over to the deferred writer.
    func cancel()
}
