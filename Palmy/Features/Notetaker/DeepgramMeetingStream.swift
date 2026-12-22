import Foundation
import PalmyCore

/// Maps Deepgram stream seconds (audio actually sent) to meeting seconds.
/// Deepgram's `start` timestamps count only the audio on the wire, so pauses
/// and reconnects need anchors: (sentSeconds on this socket, meetingSeconds
/// at that moment). A reconnect restarts the sent clock at 0 with a new
/// anchor.
struct DeepgramTimeMap {
    private(set) var anchors: [(sent: Double, meeting: Double)] = [(0, 0)]

    mutating func anchor(sent: Double, meeting: Double) {
        anchors.append((sent, meeting))
    }

    func meetingSeconds(for sent: Double) -> Double {
        let a = anchors.last { $0.sent <= sent } ?? anchors[0]
        return a.meeting + (sent - a.sent)
    }

    func stitchRange(start: Double?, end: Double?) -> ClosedRange<TimeInterval>? {
        guard let start, let end, start.isFinite, end.isFinite, start <= end,
              let anchor = anchors.last, start >= anchor.sent else { return nil }
        return meetingSeconds(for: start)...meetingSeconds(for: end)
    }
}

/// One long-lived Deepgram streaming connection for meeting recording:
/// mic (or `-PalmyAudioFile`) → PCM16 16 kHz → `wss` Results. Pauses/mutes
/// drop buffers without closing the socket (KeepAlive holds it); a stop
/// sends `CloseStream` and drains up to ~2 s for the last finals.
///
/// Not a `TranscriptionEngine`: meetings need the raw `start` timestamps
/// and keep streaming in the background, so MeetingRecorder drives this
/// directly. Message/signal handling is dispatched on the main queue.
final class DeepgramMeetingStream {
    private final class SocketDelegate: NSObject, URLSessionWebSocketDelegate {
        let opened: @MainActor () -> Void

        init(opened: @escaping @MainActor () -> Void) { self.opened = opened }

        func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                        didOpenWithProtocol protocol: String?) {
            DispatchQueue.main.async { self.opened() }
        }

        func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {}
    }

    struct Parsed {
        let transcript: String
        let isFinal: Bool
        /// Seconds of sent audio where this result begins.
        let start: TimeInterval
        let speechStart: TimeInterval?
        let speechEnd: TimeInterval?
        let speaker: Int?
        let mixedSpeakers: Bool
    }

    /// Called on main for every non-empty transcript result.
    var onResult: (Parsed) -> Void = { _ in }
    var onSpeechStarted: () -> Void = {}
    var onUtteranceEnded: () -> Void = {}
    /// Terminal socket failure — the recorder decides what to do.
    var onFailure: () -> Void = {}
    /// False while paused/muted: buffers are dropped (not sent, not counted)
    /// and KeepAlive holds the socket.
    var sending = true

    /// Seconds of audio actually sent on this connection — the time axis
    /// Deepgram's `start` fields refer to.
    private let sentAudio = CloudAudioMeter()
    var sentSeconds: TimeInterval { sentAudio.seconds }
    private var task: URLSessionWebSocketTask?
    private var handshakeSession: URLSession?
    private var keepAliveTimer: Timer?
    private var pingSentAt: Date?
    private var lastAudioAt = Date()
    /// Waits on the final finals after CloseStream (nil → already cancelled).
    private var finishContinuation: CheckedContinuation<Bool, Never>?
    private var finishTimeout: Task<Void, Never>?
    private var closing = false
    private var finished = false

    func start(accessToken: String, language: MeetingSpeechLanguage, diarize: Bool = true,
               onOpen: (@MainActor () -> Void)? = nil) {
        var req = URLRequest(url: Self.listenURL(language: language, diarize: diarize))
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        if let onOpen {
            let delegate = SocketDelegate { [weak self] in
                guard let self, !self.finished else { return }
                onOpen()
            }
            handshakeSession = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        }
        let t = (handshakeSession ?? .shared).webSocketTask(with: req)
        task = t
        t.resume()
        receive()
        keepAliveTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            self?.checkConnection()
        }
        PerfLog.mark("meeting deepgram started")
    }

    static func listenURL(language: MeetingSpeechLanguage, diarize: Bool = true) -> URL {
        let options = diarize ? [URLQueryItem(name: "diarize", value: "true")] : []
        return DeepgramEngine.listenURL(languageParameters: language.deepgramParameters + options)
    }

    private func checkConnection() {
        guard let task, !finished else { return }
        if Date().timeIntervalSince(lastAudioAt) > 4 {
            task.send(.string(#"{"type":"KeepAlive"}"#)) { _ in }
        }
        if let pingSentAt {
            if Date().timeIntervalSince(pingSentAt) >= 10 { onFailure() }
            return
        }
        pingSentAt = Date()
        task.sendPing { [weak self] error in
            DispatchQueue.main.async {
                guard let self, !self.finished else { return }
                self.pingSentAt = nil
                if error != nil { self.onFailure() }
            }
        }
    }

    func appendPCM16(_ pcm: Data) {
        guard sending, !finished, !pcm.isEmpty, let task else { return }
        lastAudioAt = Date()
        sentAudio.recordPCM16(pcm)
        task.send(.data(pcm)) { [weak self] error in
            guard error != nil else { return }
            DispatchQueue.main.async { self?.fail() }
        }
    }

    private func receive() {
        task?.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(.string(let str)):
                if let data = str.data(using: .utf8),
                   let msg = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    if msg["type"] as? String == "SpeechStarted" {
                        DispatchQueue.main.async { self.onSpeechStarted() }
                    } else if msg["type"] as? String == "Results" {
                        let parsed = Self.parse(msg)
                        DispatchQueue.main.async {
                            if let parsed { self.onResult(parsed) }
                            if DeepgramEngine.endsUtterance(msg) { self.onUtteranceEnded() }
                        }
                    } else if msg["type"] as? String == "Metadata" {
                        let duration = msg["duration"] as? Double
                        DispatchQueue.main.async {
                            self.completeDrain(Self.hasAudioCoverage(duration, sent: self.sentSeconds))
                        }
                    } else if DeepgramEngine.endsUtterance(msg) {
                        DispatchQueue.main.async { self.onUtteranceEnded() }
                    }
                }
                self.receive()
            case .success:
                self.receive()
            case .failure(let error):
                let reason = self.task?.closeReason.flatMap {
                    String(data: $0, encoding: .utf8) } ?? ""
                PerfLog.mark("meeting deepgram socket failed "
                             + "\((error as NSError).code) \(error.localizedDescription) "
                             + "closeCode=\(self.task?.closeCode.rawValue ?? -1) \(reason)")
                DispatchQueue.main.async { self.fail() }
            }
        }
    }

    /// Parse one Results message; nil for empty transcripts/other types.
    static func parse(_ msg: [String: Any]) -> Parsed? {
        let channel = msg["channel"] as? [String: Any]
        let alt = (channel?["alternatives"] as? [[String: Any]])?.first
        let transcript = (alt?["transcript"] as? String ?? "")
            .trimmingCharacters(in: .whitespaces)
        guard !transcript.isEmpty else { return nil }
        let words = (alt?["words"] as? [[String: Any]]) ?? []
        let labels = words.compactMap { $0["speaker"] as? Int }
        let speakers = Set(labels)
        return Parsed(transcript: transcript,
                      isFinal: (msg["is_final"] as? Bool) == true,
                      start: (msg["start"] as? Double)
                          ?? (msg["start"] as? NSNumber)?.doubleValue ?? 0,
                      speechStart: words.first?["start"] as? Double,
                      speechEnd: words.last?["end"] as? Double,
                      speaker: labels.count == words.count && speakers.count == 1 ? labels.first : nil,
                      mixedSpeakers: speakers.count > 1)
    }

    static func hasAudioCoverage(_ duration: Double?, sent: Double) -> Bool {
        guard let duration, duration.isFinite, duration > 0 else { return false }
        return sent > 0 && duration + 0.25 >= sent
    }

    private func completeDrain(_ complete: Bool) {
        let waiting = finishContinuation
        finishContinuation = nil
        waiting?.resume(returning: complete)
    }

    private func fail() {
        guard !finished else { return }
        if closing { completeDrain(false) }
        else { onFailure() }
    }

    /// Metadata follows the last final result, not necessarily the first one received after CloseStream.
    @MainActor
    func finish(seconds: TimeInterval = 2) async -> Bool {
        guard !finished, let task else { return false }
        closing = true
        keepAliveTimer?.invalidate()
        let complete = await withCheckedContinuation { continuation in
            finishContinuation = continuation
            finishTimeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                self?.completeDrain(false)
            }
            task.send(.string(#"{"type":"CloseStream"}"#)) { [weak self] error in
                if error != nil { DispatchQueue.main.async { self?.fail() } }
            }
        }
        tearDown()
        return complete
    }

    /// Immediate teardown — used when failing over to the deferred writer.
    func cancel() {
        if finished { return }
        finished = true
        task?.cancel(with: .abnormalClosure, reason: nil)
        tearDown()
    }

    private func tearDown() {
        finished = true
        completeDrain(false)
        finishTimeout?.cancel(); finishTimeout = nil
        keepAliveTimer?.invalidate(); keepAliveTimer = nil
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
        handshakeSession?.invalidateAndCancel()
        handshakeSession = nil
    }
}
