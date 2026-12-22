import AVFoundation
import Foundation
import PalmyCore

/// Deepgram realtime transcription over `wss://api.deepgram.com/v1/listen`
/// (nova-3). Binary PCM16 mono 16 kHz frames over a bearer-authenticated
/// socket; `KeepAlive` messages hold the connection during pauses, and
/// `CloseStream` ends the take.
///
/// Fires `.failed` (not `.finished`) on socket errors so the transcriber
/// can swap engines mid-take instead of ending it.
@Observable
final class DeepgramEngine: TranscriptionEngine {
    private(set) var finalText = ""
    private(set) var unfinalText = ""
    private(set) var level: Float = 0
    private(set) var isRunning = false
    private(set) var recordedSeconds: Double = 0
    var onEvent: (@Sendable (TranscriptionEvent) -> Void)?

    private let accessToken: String
    private var task: URLSessionWebSocketTask?
    private var engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private var startedAt: Date?
    /// Max 5 minutes per take; warn 30 s before.
    private let capSeconds: TimeInterval = 300
    private var capTimer: Timer?
    private var keepAliveTimer: Timer?
    private var lastAudioAt = Date()
    private var meterState = AudioLevelMeter()

    init(accessToken: String) {
        self.accessToken = accessToken
    }

    /// Deepgram listen URL: nova-3 multilingual (vi + en code-switching),
    /// interim + endpointing + smart format. `endpointing=100` is the value
    /// Deepgram recommends for `language=multi`.
    static func listenURL(languageParameters: [URLQueryItem] = MeetingSpeechLanguage.automatic.deepgramParameters) -> URL {
        var c = URLComponents(string: "wss://api.deepgram.com/v1/listen")!
        c.queryItems = [
            URLQueryItem(name: "model", value: "nova-3"),
            URLQueryItem(name: "interim_results", value: "true"),
            URLQueryItem(name: "smart_format", value: "true"),
            URLQueryItem(name: "punctuate", value: "true"),
            URLQueryItem(name: "encoding", value: "linear16"),
            URLQueryItem(name: "sample_rate", value: "16000"),
            URLQueryItem(name: "channels", value: "1"),
            URLQueryItem(name: "endpointing", value: "100"),
            URLQueryItem(name: "utterance_end_ms", value: "1000"),
            URLQueryItem(name: "vad_events", value: "true"),
        ] + languageParameters
        return c.url!
    }

    /// Parse one `Results` message → appended final / replaced interim text.
    /// Returns nil for other message types (Metadata, UtteranceEnd…).
    static func applyResults(_ msg: [String: Any],
                             final: inout String, unfinal: inout String) {
        guard (msg["type"] as? String) == "Results" else { return }
        let channel = msg["channel"] as? [String: Any]
        let alt = (channel?["alternatives"] as? [[String: Any]])?.first
        let transcript = (alt?["transcript"] as? String ?? "")
            .trimmingCharacters(in: .whitespaces)
        guard !transcript.isEmpty else { return }
        if (msg["is_final"] as? Bool) == true {
            final = TranscriptStitcher.append(existing: final, segment: transcript)
            unfinal = ""
        } else {
            unfinal = transcript
        }
    }

    static func endsUtterance(_ message: [String: Any]) -> Bool {
        switch message["type"] as? String {
        case "UtteranceEnd": return (message["last_word_end"] as? Double ?? 0) >= 0
        case "Results":
            return message["is_final"] as? Bool == true && message["speech_final"] as? Bool == true
        default: return false
        }
    }

    func start() {
        isRunning = true
        startedAt = Date()
        var req = URLRequest(url: Self.listenURL())
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let t = URLSession.shared.webSocketTask(with: req)
        task = t
        t.resume()
        receive()
        startAudio()
        // Deepgram drops idle sockets; ping only when no audio flowed.
        keepAliveTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            guard let self, Date().timeIntervalSince(self.lastAudioAt) > 4 else { return }
            self.task?.send(.string(#"{"type":"KeepAlive"}"#)) { _ in }
        }
        capTimer = Timer.scheduledTimer(withTimeInterval: capSeconds - 30, repeats: false) { [weak self] _ in
            self?.onEvent?(.capWarning)
            self?.capTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: false) { [weak self] _ in
                self?.stop()
                self?.onEvent?(.finished)
            }
        }
    }

    private func receive() {
        task?.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(.string(let str)):
                PerfLog.mark("deepgram message received")
                if let data = str.data(using: .utf8),
                   let msg = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    DispatchQueue.main.async {
                        var f = self.finalText, u = self.unfinalText
                        DeepgramEngine.applyResults(msg, final: &f, unfinal: &u)
                        if f != self.finalText || u != self.unfinalText {
                            self.finalText = f; self.unfinalText = u
                            PerfLog.mark("deepgram first results")
                            self.onEvent?(.textChanged)
                        }
                        if Self.endsUtterance(msg) { self.onEvent?(.utteranceEnded) }
                    }
                }
                self.receive()
            case .success:
                self.receive()
            case .failure(let error):
                let reason = self.task?.closeReason.flatMap {
                    String(data: $0, encoding: .utf8) } ?? ""
                PerfLog.mark("deepgram socket failed "
                             + "\((error as NSError).code) \(error.localizedDescription) "
                             + "closeCode=\(self.task?.closeCode.rawValue ?? -1) \(reason)")
                DispatchQueue.main.async { self.onEvent?(.failed) }
            }
        }
    }

    #if DEBUG
    private var fileFeeder: AudioFileFeeder?
    #endif

    private func startAudio() {
        guard let outFormat = AVAudioFormat(commonFormat: .pcmFormatInt16,
                                            sampleRate: 16000, channels: 1,
                                            interleaved: true) else { return }
        meterState = AudioLevelMeter()
        #if DEBUG
        if let feeder = AudioFileFeeder() {
            converter = AVAudioConverter(from: feeder.format, to: outFormat)
            feeder.run { [weak self] buffer in
                guard let self else { return }
                self.send(pcm: self.convert(buffer))
                let v = self.meterState.push(buffer)
                DispatchQueue.main.async { self.level = v }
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
            guard let self else { return }
            self.send(pcm: self.convert(buffer))
            let v = self.meterState.push(buffer)
            DispatchQueue.main.async { self.level = v }
        }
        try? engine.start()
    }

    /// Downmix/resample to PCM16 mono 16 kHz.
    private func convert(_ buffer: AVAudioPCMBuffer) -> Data {
        guard let converter else { return Data() }
        // Capacity follows the input length at the output rate, plus headroom
        // for the resampler's priming frames.
        let cap = AVAudioFrameCount(
            ceil(Double(buffer.frameLength) * 16000.0
                 / buffer.format.sampleRate)) + 128
        guard let out = AVAudioPCMBuffer(pcmFormat: converter.outputFormat,
                                         frameCapacity: cap) else { return Data() }
        var error: NSError?
        var consumed = false
        converter.convert(to: out, error: &error) { _, status in
            // Streaming: never signal .endOfStream — the converter is reused
            // across buffers and would flush/stop producing output.
            if consumed { status.pointee = .noDataNow; return nil }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, out.frameLength > 0,
              let data = out.int16ChannelData else { return Data() }
        return Data(bytes: data[0], count: Int(out.frameLength) * 2)
    }

    private let sentAudio = CloudAudioMeter()
    var cloudAudioSeconds: Double { sentAudio.seconds }

    private func send(pcm: Data) {
        guard !pcm.isEmpty, let task else { return }
        lastAudioAt = Date()
        sentAudio.recordPCM16(pcm)
        task.send(.data(pcm)) { _ in }
    }

    func stop() {
        if let startedAt { recordedSeconds = Date().timeIntervalSince(startedAt) }
        isRunning = false
        startedAt = nil
        capTimer?.invalidate(); capTimer = nil
        keepAliveTimer?.invalidate(); keepAliveTimer = nil
        #if DEBUG
        fileFeeder?.stop(); fileFeeder = nil
        #endif
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        task?.send(.string(#"{"type":"CloseStream"}"#)) { _ in }
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
        level = 0
    }
}
