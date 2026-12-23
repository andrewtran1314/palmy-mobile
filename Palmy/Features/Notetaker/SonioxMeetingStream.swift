import Foundation
import PalmyCore

/// Soniox realtime streaming for meetings over
/// `wss://stt-rt.soniox.com/transcribe-websocket`: bearer-authenticated
/// socket, JSON config first, then binary PCM16 mono 16 kHz frames.
///
/// Unlike Deepgram's bias-only `language_hint`, Soniox
/// `language_hints` + `language_hints_strict` *restricts* recognition to
/// the configured languages — this is the fix for multilingual meetings
/// occasionally flipping into an unrelated language on short/noisy audio.
///
/// Mirrors `DeepgramMeetingStream`'s contract: results on main, sent-audio
/// timestamps (tokens carry `start_ms`/`end_ms`), pauses drop buffers
/// while silence keepalives hold the socket, `finish()` drains finals
/// after the empty end-of-stream frame.
final class SonioxMeetingStream: MeetingStream {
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

    typealias Parsed = MeetingStreamResult

    /// Called on main for every non-empty transcript result.
    var onResult: (Parsed) -> Void = { _ in }
    var onSpeechStarted: () -> Void = {}
    var onUtteranceEnded: () -> Void = {}
    /// Terminal socket failure — the recorder decides what to do.
    var onFailure: () -> Void = {}
    /// False while paused/muted: buffers are dropped (not sent, not counted)
    /// and silence keepalives hold the socket.
    var sending = true

    /// Seconds of audio actually sent on this connection — the time axis
    /// token `start_ms`/`end_ms` fields refer to.
    private let sentAudio = CloudAudioMeter()
    var sentSeconds: TimeInterval { sentAudio.seconds }
    private var task: URLSessionWebSocketTask?
    private var handshakeSession: URLSession?
    private var keepAliveTimer: Timer?
    private var pingSentAt: Date?
    private var lastAudioAt = Date()
    /// Waits on the final finals after the end-of-stream frame
    /// (nil → already cancelled).
    private var finishContinuation: CheckedContinuation<Bool, Never>?
    private var finishTimeout: Task<Void, Never>?
    private var closing = false
    private var finished = false

    func start(apiKey: String, language: MeetingSpeechLanguage, diarize: Bool = true,
               onOpen: (@MainActor () -> Void)? = nil) {
        var req = URLRequest(url: URL(string: "wss://stt-rt.soniox.com/transcribe-websocket")!)
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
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
        sendConfig(language: language, diarize: diarize)
        receive()
        keepAliveTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            self?.checkConnection()
        }
        PerfLog.mark("meeting soniox started")
    }

    /// The session config — first (and only) JSON message. Auth rides the
    /// Authorization header; `api_key` here is deprecated upstream.
    static func config(language: MeetingSpeechLanguage, diarize: Bool) -> [String: Any] {
        [
            "model": "stt-rt-v6",
            "audio_format": "pcm_s16le",
            "sample_rate": 16000,
            "num_channels": 1,
            "language_hints": language.sonioxLanguageHints,
            "language_hints_strict": true,
            "enable_language_identification": true,
            "enable_endpoint_detection": true,
            "enable_speaker_diarization": diarize,
            "context": [
                "general": [
                    ["key": "domain", "value": "Work meeting"],
                    ["key": "topic", "value": "team discussion mixing Vietnamese and English technical terms"],
                ],
                "terms": contextTerms,
            ],
        ]
    }

    /// English vocabulary Vietnamese business speech borrows wholesale —
    /// without these, strict vi+en hints still vietnamize loanwords
    /// ("roadmap" → "doanh mức", "QA" → "K").
    private static let contextTerms: [String] = [
        "API", "QA", "UI", "UX", "PR", "app", "backend", "frontend", "bug",
        "deadline", "demo", "deploy", "feedback", "meeting", "merge",
        "offline", "online", "project", "refactor", "release", "review",
        "roadmap", "sprint", "staging", "timeline", "update",
    ]

    private func sendConfig(language: MeetingSpeechLanguage, diarize: Bool) {
        guard let data = try? JSONSerialization.data(
                withJSONObject: Self.config(language: language, diarize: diarize)),
              let json = String(data: data, encoding: .utf8) else { return }
        task?.send(.string(json)) { [weak self] error in
            guard error != nil else { return }
            DispatchQueue.main.async { self?.fail() }
        }
    }

    private func checkConnection() {
        guard let task, !finished else { return }
        if Date().timeIntervalSince(lastAudioAt) > 4 {
            // Soniox has no KeepAlive message — a 10 ms silence frame both
            // holds the socket and keeps the sent-audio clock honest.
            let silence = Data(count: 320)
            sentAudio.recordPCM16(silence)
            task.send(.data(silence)) { _ in }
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
                    self.handle(msg)
                }
                self.receive()
            case .success:
                self.receive()
            case .failure(let error):
                let reason = self.task?.closeReason.flatMap {
                    String(data: $0, encoding: .utf8) } ?? ""
                PerfLog.mark("meeting soniox socket failed "
                             + "\((error as NSError).code) \(error.localizedDescription) "
                             + "closeCode=\(self.task?.closeCode.rawValue ?? -1) \(reason)")
                DispatchQueue.main.async { self.fail() }
            }
        }
    }

    private func handle(_ msg: [String: Any]) {
        if msg["error_code"] != nil || msg["error_message"] != nil {
            PerfLog.mark("meeting soniox error \(msg["error_message"] ?? msg["error_code"] ?? "?")")
            DispatchQueue.main.async { self.fail() }
            return
        }
        let tokens = (msg["tokens"] as? [[String: Any]]) ?? []
        DispatchQueue.main.async {
            let ended = Self.endsUtterance(tokens)
            for parsed in self.parseBuffered(tokens: tokens) {
                self.onSpeechStarted()
                self.onResult(parsed)
            }
            if ended { self.onUtteranceEnded() }
        }
        if (msg["finished"] as? Bool) == true {
            flushHeldFinals()
            completeDrain(true)
        }
    }

    /// Soniox ships final tokens in arbitrary batches — a batch can end
    /// mid-word or mid-sentence, so committing each batch directly cuts
    /// words in half ("…are ver" / "y, very…"). Finals accumulate until an
    /// `<end>` marker closes the utterance, then emit the whole utterance
    /// as one committed line — like Deepgram's utterance-aligned finals.
    private var heldFinals: [[String: Any]] = []

    private func parseBuffered(tokens: [[String: Any]]) -> [Parsed] {
        var out: [Parsed] = []
        var nonFinals: [[String: Any]] = []
        for t in tokens {
            let text = t["text"] as? String
            if text == "<end>" || text == "<fin>" {
                if (t["is_final"] as? Bool) == true,
                   let p = Self.makeResult(from: heldFinals, isFinal: true) {
                    out.append(p)
                    heldFinals.removeAll()
                }
                continue
            }
            if (t["is_final"] as? Bool) == true { heldFinals.append(t) }
            else { nonFinals.append(t) }
        }
        // Long unbroken speech still commits in chunks — otherwise a
        // 40 s monologue lands as one giant line. Emit through the last
        // sentence boundary once the held text is long enough; without a
        // boundary, hard-cap to keep lines readable.
        if let cut = heldSplitIndex,
           let p = Self.makeResult(from: Array(heldFinals[...cut]), isFinal: true) {
            out.append(p)
            heldFinals.removeFirst(cut + 1)
        }
        // The still-open utterance rides along with the live hypothesis so
        // held finals stay visible until the <end> marker commits them.
        if let p = Self.makeResult(from: heldFinals + nonFinals, isFinal: false) { out.append(p) }
        return out
    }

    private static let terminators: Set<Character> = [".", "?", "!", "。", "？", "！"]

    /// Index to cut `heldFinals` at: the last sentence-ending token once
    /// the utterance passes ~35 words, else the cap at ~90 words.
    private var heldSplitIndex: Int? {
        let words = heldFinals.reduce(0) { $0 + ((($1["text"] as? String) ?? "")
            .split(separator: " ").count) }
        if words >= 90 { return heldFinals.count - 1 }
        guard words >= 35 else { return nil }
        return heldFinals.indices.reversed().first {
            (($0 < heldFinals.count ? heldFinals[$0]["text"] as? String : nil) ?? "")
                .last.map(Self.terminators.contains) == true
        }
    }

    private func flushHeldFinals() {
        DispatchQueue.main.async {
            guard let p = Self.makeResult(from: self.heldFinals, isFinal: true) else { return }
            self.heldFinals.removeAll()
            self.onSpeechStarted()
            self.onResult(p)
        }
    }

    /// Soniox tokens → up to two results: the just-finalized run and the
    /// current non-final hypothesis. Timestamps are seconds of sent audio.
    static func parse(tokens: [[String: Any]]) -> [Parsed] {
        let finals = tokens.filter { ($0["is_final"] as? Bool) == true }
        let nonFinals = tokens.filter { ($0["is_final"] as? Bool) != true }
        var out: [Parsed] = []
        if let p = makeResult(from: finals, isFinal: true) { out.append(p) }
        if let p = makeResult(from: nonFinals, isFinal: false) { out.append(p) }
        return out
    }

    private static func makeResult(from tokens: [[String: Any]],
                                   isFinal: Bool) -> Parsed? {
        let transcript = tokens.compactMap { $0["text"] as? String }
            .joined().trimmingCharacters(in: .whitespaces)
        guard !transcript.isEmpty else { return nil }
        let labels = tokens.compactMap { speakerIndex($0["speaker"]) }
        let speakers = Set(labels)
        let start = ((tokens.first?["start_ms"] as? Double)
                     ?? (tokens.first?["start_ms"] as? NSNumber)?.doubleValue
                     ?? 0) / 1000
        let end = tokens.last?["end_ms"] as? Double
        return Parsed(transcript: transcript, isFinal: isFinal,
                      start: start,
                      speechStart: start,
                      speechEnd: end.map { $0 / 1000 },
                      speaker: labels.count == tokens.count && speakers.count == 1
                        ? labels.first : nil,
                      mixedSpeakers: speakers.count > 1)
    }

    /// Soniox `speaker` is a number or a numeric string depending on version.
    private static func speakerIndex(_ value: Any?) -> Int? {
        if let n = value as? Int { return n }
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String {
            let digits = s.filter(\.isNumber)
            return digits.isEmpty ? nil : Int(digits)
        }
        return nil
    }

    static func endsUtterance(_ tokens: [[String: Any]]) -> Bool {
        tokens.contains {
            ($0["is_final"] as? Bool == true) && ($0["text"] as? String == "<end>")
        }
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

    /// End-of-stream is an empty binary frame; the server flushes its last
    /// finals then replies with `finished: true` (or just closes).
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
            task.send(.data(Data())) { [weak self] error in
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
