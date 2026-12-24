import AVFoundation
import Foundation

/// Soniox realtime transcription over `wss://stt-rt.soniox.com/transcribe-websocket`.
/// First message is the JSON config, then binary PCM16 mono 16 kHz frames
/// (~120 ms = 1,920 samples). An empty frame finishes the stream.
///
/// Inactive until the proxy's /v1/stt-token returns a key — the caller falls
/// back to AppleSpeechEngine on 503 or any token failure.
@Observable
final class SonioxEngine: TranscriptionEngine {
    private(set) var finalText = ""
    private(set) var unfinalText = ""
    private(set) var level: Float = 0
    private(set) var isRunning = false
    private(set) var recordedSeconds: Double = 0
    var onEvent: (@Sendable (TranscriptionEvent) -> Void)?

    private let wsURL = URL(string: "wss://stt-rt.soniox.com/transcribe-websocket")!
    private let apiKey: String
    private let languageHints: [String]
    private let contextTerms: [String]
    private var task: URLSessionWebSocketTask?
    private var engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private var startedAt: Date?
    /// Max 5 minutes per take; warn 30 s before.
    private let capSeconds: TimeInterval = 300
    private var capTimer: Timer?
    private var meterState = AudioLevelMeter()

    init(apiKey: String, languageHints: [String] = ["vi", "en"],
         contextTerms: [String] = []) {
        self.apiKey = apiKey
        self.languageHints = languageHints
        self.contextTerms = contextTerms
    }

    /// The config JSON sent as the first WebSocket message. Field names follow
    /// docs.soniox.com/stt/rt/real-time-transcription.
    func configMessage() -> [String: Any] {
        var cfg: [String: Any] = [
            "api_key": apiKey,
            "model": "stt-rt-v6",
            "audio_format": "pcm_s16le",
            "sample_rate": 16000,
            "num_channels": 1,
            "language_hints": languageHints,
            "language_hints_strict": true,
            "enable_language_identification": true,
            "enable_endpoint_detection": true,
        ]
        var context: [String: Any] = [
            "general": [
                ["key": "topic", "value": "dictation mixing Vietnamese and English"],
            ],
        ]
        if !contextTerms.isEmpty { context["terms"] = contextTerms }
        cfg["context"] = context
        return cfg
    }

    /// Parse one server message: tokens → appended final / replaced non-final.
    static func applyTokens(_ tokens: [[String: Any]],
                            final: inout String, unfinal: inout String) {
        let tokens = tokens.filter { token in
            let text = token["text"] as? String
            return text != "<end>" && text != "<fin>"
        }
        let finalPart = tokens
            .filter { ($0["is_final"] as? Bool) == true }
            .compactMap { $0["text"] as? String }
            .joined()
        let unfinalPart = tokens
            .filter { ($0["is_final"] as? Bool) == false }
            .compactMap { $0["text"] as? String }
            .joined()
        if !finalPart.isEmpty {
            final = TranscriptStitcher.append(existing: final, segment: finalPart)
        }
        unfinal = unfinalPart
    }

    static func endsUtterance(_ tokens: [[String: Any]]) -> Bool {
        tokens.contains {
            ($0["is_final"] as? Bool == true) && ($0["text"] as? String == "<end>" || $0["text"] as? String == "<fin>")
        }
    }

    /// Response body of GET the proxy's stt token endpoint.
    struct TokenResponse: Decodable {
        let apiKey: String
        let expiresAt: String?
    }

    func start() {
        isRunning = true
        startedAt = Date()
        let t = URLSession.shared.webSocketTask(with: wsURL)
        task = t
        let cfg = try? JSONSerialization.data(withJSONObject: configMessage())
        t.resume()
        t.send(.string(String(data: cfg ?? Data(), encoding: .utf8) ?? "{}")) { _ in }
        receive()
        startAudio()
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
                if let data = str.data(using: .utf8),
                   let msg = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let tokens = msg["tokens"] as? [[String: Any]] {
                    DispatchQueue.main.async {
                        var f = self.finalText, u = self.unfinalText
                        SonioxEngine.applyTokens(tokens, final: &f, unfinal: &u)
                        self.finalText = f; self.unfinalText = u
                        self.onEvent?(.textChanged)
                        if Self.endsUtterance(tokens) { self.onEvent?(.utteranceEnded) }
                    }
                }
                if let data = str.data(using: .utf8),
                   let msg = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   msg["finished"] as? Bool == true {
                    DispatchQueue.main.async { self.onEvent?(.finished) }
                }
                self.receive()
            case .success:
                self.receive()
            case .failure:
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
            // 4096-frame buffers arrive ~11 Hz — publish every one.
            DispatchQueue.main.async { self.level = v }
        }
        try? engine.start()
    }

    /// Downmix/resample to PCM16 mono 16 kHz.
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
        sentAudio.recordPCM16(pcm)
        task.send(.data(pcm)) { _ in }
    }

    func stop() {
        if let startedAt { recordedSeconds = Date().timeIntervalSince(startedAt) }
        isRunning = false
        startedAt = nil
        capTimer?.invalidate(); capTimer = nil
        #if DEBUG
        fileFeeder?.stop(); fileFeeder = nil
        #endif
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        // Empty frame ends the stream, then close.
        task?.send(.data(Data())) { _ in }
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
        level = 0
    }
}
