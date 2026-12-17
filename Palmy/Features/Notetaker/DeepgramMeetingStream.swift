import AVFoundation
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
    struct Parsed {
        let transcript: String
        let isFinal: Bool
        /// Seconds of sent audio where this result begins.
        let start: TimeInterval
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
    private(set) var sentSeconds: TimeInterval = 0
    private var task: URLSessionWebSocketTask?
    private var converter: AVAudioConverter?
    private var keepAliveTimer: Timer?
    private var pingSentAt: Date?
    private var lastAudioAt = Date()
    /// Waits on the final finals after CloseStream (nil → already cancelled).
    private var finishContinuation: CheckedContinuation<Void, Never>?
    private var finishTimeout: Task<Void, Never>?
    private var finished = false

    func start(accessToken: String, language: MeetingSpeechLanguage) {
        var req = URLRequest(url: DeepgramEngine.listenURL(languageParameters: language.deepgramParameters))
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let t = URLSession.shared.webSocketTask(with: req)
        task = t
        t.resume()
        receive()
        keepAliveTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            self?.checkConnection()
        }
        PerfLog.mark("meeting deepgram started")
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

    func appendAudio(_ buffer: AVAudioPCMBuffer) {
        guard sending, !finished else { return }
        if converter?.inputFormat != buffer.format,
           let format = AVAudioFormat(commonFormat: .pcmFormatInt16,
                                      sampleRate: 16000, channels: 1, interleaved: true) {
            converter = AVAudioConverter(from: buffer.format, to: format)
        }
        let pcm = convert(buffer)
        guard !pcm.isEmpty else { return }
        lastAudioAt = Date()
        sentSeconds += Double(pcm.count) / 32000.0 // 16 kHz × 2 B
        task?.send(.data(pcm)) { [weak self] error in
            guard error != nil else { return }
            DispatchQueue.main.async {
                guard let self, !self.finished else { return }
                self.onFailure()
            }
        }
    }

    /// Downmix/resample to PCM16 mono 16 kHz (same fix as the engines:
    /// `.noDataNow`, dynamic capacity).
    private func convert(_ buffer: AVAudioPCMBuffer) -> Data {
        guard let converter else { return Data() }
        let cap = AVAudioFrameCount(
            ceil(Double(buffer.frameLength) * 16000.0
                 / buffer.format.sampleRate)) + 128
        guard let out = AVAudioPCMBuffer(pcmFormat: converter.outputFormat,
                                         frameCapacity: cap) else { return Data() }
        var error: NSError?
        var consumed = false
        converter.convert(to: out, error: &error) { _, status in
            if consumed { status.pointee = .noDataNow; return nil }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, out.frameLength > 0,
              let data = out.int16ChannelData else { return Data() }
        return Data(bytes: data[0], count: Int(out.frameLength) * 2)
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
                        let isFinal = msg["is_final"] as? Bool == true
                        DispatchQueue.main.async {
                            if let parsed { self.onResult(parsed) }
                            if DeepgramEngine.endsUtterance(msg) { self.onUtteranceEnded() }
                            if isFinal {
                                self.finishContinuation?.resume()
                                self.finishContinuation = nil
                            }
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
                DispatchQueue.main.async {
                    self.finishContinuation?.resume()
                    self.finishContinuation = nil
                    if !self.finished { self.onFailure() }
                }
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
        return Parsed(transcript: transcript,
                      isFinal: (msg["is_final"] as? Bool) == true,
                      start: (msg["start"] as? Double)
                          ?? (msg["start"] as? NSNumber)?.doubleValue ?? 0)
    }

    /// Kick the graceful close from a sync context (stop()); the async
    /// `finish()` then waits for the trailing finals.
    func sendClose() {
        guard !finished else { return }
        task?.send(.string(#"{"type":"CloseStream"}"#)) { _ in }
    }

    /// CloseStream, wait up to `seconds` for one more final, then tear down.
    @MainActor
    func finish(seconds: TimeInterval = 2) async {
        guard !finished else { return }
        await withCheckedContinuation { continuation in
            finishContinuation = continuation
            finishTimeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                self?.finishContinuation?.resume()
                self?.finishContinuation = nil
            }
            sendClose()
        }
        tearDown()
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
        finishContinuation?.resume(); finishContinuation = nil
        finishTimeout?.cancel(); finishTimeout = nil
        converter = nil
        keepAliveTimer?.invalidate(); keepAliveTimer = nil
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
    }
}
