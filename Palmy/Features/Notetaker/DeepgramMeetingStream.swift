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
    /// Terminal socket failure — the recorder decides what to do.
    var onFailure: () -> Void = {}
    /// False while paused/muted: buffers are dropped (not sent, not counted)
    /// and KeepAlive holds the socket.
    var sending = true

    /// Seconds of audio actually sent on this connection — the time axis
    /// Deepgram's `start` fields refer to.
    private(set) var sentSeconds: TimeInterval = 0
    private(set) var level: Float = 0

    private var task: URLSessionWebSocketTask?
    private var engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private var keepAliveTimer: Timer?
    private var lastAudioAt = Date()
    private var meterState = AudioLevelMeter()
    /// Waits on the final finals after CloseStream (nil → already cancelled).
    private var finishContinuation: CheckedContinuation<Void, Never>?
    private var finished = false
    #if DEBUG
    private var fileFeeder: AudioFileFeeder?
    #endif

    func start(accessToken: String) {
        var req = URLRequest(url: DeepgramEngine.listenURL())
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let t = URLSession.shared.webSocketTask(with: req)
        task = t
        t.resume()
        receive()
        startAudio()
        keepAliveTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            guard let self, Date().timeIntervalSince(self.lastAudioAt) > 4 else { return }
            self.task?.send(.string(#"{"type":"KeepAlive"}"#)) { _ in }
        }
        PerfLog.mark("meeting deepgram started")
    }

    private func startAudio() {
        guard let outFormat = AVAudioFormat(commonFormat: .pcmFormatInt16,
                                            sampleRate: 16000, channels: 1,
                                            interleaved: true) else { return }
        meterState = AudioLevelMeter()
        #if DEBUG
        if let feeder = AudioFileFeeder() {
            converter = AVAudioConverter(from: feeder.format, to: outFormat)
            feeder.run { [weak self] buffer in
                self?.push(buffer)
            }
            fileFeeder = feeder
            return
        }
        #endif
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.record, mode: .measurement, options: .duckOthers)
        try? session.setActive(true, options: .notifyOthersOnDeactivation)
        let input = engine.inputNode
        let inFormat = input.outputFormat(forBus: 0)
        converter = AVAudioConverter(from: inFormat, to: outFormat)
        input.installTap(onBus: 0, bufferSize: 4096, format: inFormat) { [weak self] buffer, _ in
            self?.push(buffer)
        }
        try? engine.start()
    }

    /// One input buffer → level + (if sending) converted PCM on the wire.
    private func push(_ buffer: AVAudioPCMBuffer) {
        let v = meterState.push(buffer)
        DispatchQueue.main.async { self.level = v }
        guard sending, !finished else { return }
        let pcm = convert(buffer)
        guard !pcm.isEmpty else { return }
        lastAudioAt = Date()
        sentSeconds += Double(pcm.count) / 32000.0 // 16 kHz × 2 B
        task?.send(.data(pcm)) { _ in }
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
                   let msg = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   (msg["type"] as? String) == "Results",
                   let parsed = Self.parse(msg) {
                    DispatchQueue.main.async {
                        self.onResult(parsed)
                        if parsed.isFinal { self.finishContinuation?.resume() ; self.finishContinuation = nil }
                    }
                } else if let data = str.data(using: .utf8),
                          let msg = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          (msg["type"] as? String) == "Results" {
                    // Empty-transcript final still counts for the drain wait.
                    if (msg["is_final"] as? Bool) == true {
                        DispatchQueue.main.async {
                            self.finishContinuation?.resume()
                            self.finishContinuation = nil
                        }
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
    func finish(seconds: TimeInterval = 2) async {
        guard !finished else { return }
        sendClose()
        await withTaskGroup(of: Void.self) { g in
            g.addTask {
                await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                    self.finishContinuation = c
                }
            }
            g.addTask { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }
            await g.next()
            g.cancelAll()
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
        #if DEBUG
        fileFeeder?.stop(); fileFeeder = nil
        #endif
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        keepAliveTimer?.invalidate(); keepAliveTimer = nil
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
        DispatchQueue.main.async { self.level = 0 }
    }
}
