import AVFoundation
import Foundation
import PalmyCore
import Speech
import os

/// The meeting's microphone tap and rotating local AAC writer.
final class PendingAudioWriter {
    /// A finished segment: file on disk + its meeting-time start offset.
    struct SegmentFile {
        let url: URL
        let offsetSeconds: TimeInterval
    }

    /// RMS level for the Live Activity dot (~tap rate, read on demand).
    private let meterLevel = OSAllocatedUnfairLock(initialState: Float(0))
    var level: Float { meterLevel.withLock { $0 } }
    private let inputLock = NSLock()
    private var muted = false
    private var consumer: ((AVAudioPCMBuffer) -> Void)?
    private var cloudConsumer: ((AVAudioPCMBuffer) -> Void)?
    var isMuted: Bool {
        get { inputLock.withLock { muted } }
        set { inputLock.withLock { muted = newValue } }
    }

    func forwardAudio(to consumer: ((AVAudioPCMBuffer) -> Void)?) {
        inputLock.withLock { self.consumer = consumer }
    }

    func forwardCloudAudio(to consumer: ((AVAudioPCMBuffer) -> Void)?) {
        inputLock.withLock { cloudConsumer = consumer }
    }

    private let engine = AVAudioEngine()
    private let segmentSeconds: TimeInterval
    private var meter = AudioLevelMeter()
    private var file: AVAudioFile?
    private var fileOffset: TimeInterval = 0
    private var index = 0
    private var running = false
    private let dirURL: URL
    /// Meeting-time zero for file offsets.
    private var baseSeconds: TimeInterval = 0
    private var writtenSeconds: TimeInterval = 0
    private let writeFailed = OSAllocatedUnfairLock(initialState: false)
    var failed: Bool { writeFailed.withLock { $0 } }
    #if DEBUG
    private var feeder: AudioFileFeeder?
    private let feederLock = NSLock()
    #endif

    init(directory: URL, segmentSeconds: TimeInterval = 120) {
        dirURL = directory
        self.segmentSeconds = segmentSeconds
    }

    /// Pending audio lives inside the active per-account store so a
    /// recording can never leak into another account's folder.
    static func pendingDirectory(meetingId: UUID, in store: URL = AccountStore.current) -> URL {
        store
            .appendingPathComponent("pending-audio/\(meetingId.uuidString)")
    }

    /// meetingIds whose pending-audio dirs survived a previous launch
    /// (killed mid-recording — the item was never written).
    static func strandedMeetingIds() -> [UUID] {
        let root = AccountStore.current.appendingPathComponent("pending-audio")
        guard let names = try? FileManager.default.contentsOfDirectory(
            atPath: root.path) else { return [] }
        return names.compactMap(UUID.init(uuidString:))
    }

    /// Segments left behind by a previous run (crash / force-quit) — so the
    /// audio is still transcribed rather than stranded.
    static func strandedSegments(meetingId: UUID) -> [SegmentFile] {
        segments(in: pendingDirectory(meetingId: meetingId))
    }

    static func segments(in dir: URL) -> [SegmentFile] {
        guard let names = try? FileManager.default.contentsOfDirectory(
            atPath: dir.path) else { return [] }
        // "<offsetMs>-<index>.m4a"
        return names.compactMap { n in
            guard n.hasSuffix(".m4a"),
                  let ms = Double(n.split(separator: "-").first.map(String.init) ?? "") else {
                return nil
            }
            return SegmentFile(url: dir.appendingPathComponent(n),
                               offsetSeconds: ms / 1000)
        }.sorted { $0.offsetSeconds < $1.offsetSeconds }
    }

    func start(baseSeconds: TimeInterval, saveAudio: Bool) {
        guard !running else { return }
        self.baseSeconds = baseSeconds
        writtenSeconds = 0
        meter = AudioLevelMeter()
        #if DEBUG
        if let feeder = AudioFileFeeder() {
            let consume = makeConsumer(format: feeder.format, saveAudio: saveAudio)
            feederLock.withLock {
                self.feeder = feeder
                feeder.run { [weak self] buffer in
                    self?.feederLock.withLock {
                        if self?.feeder != nil { consume(buffer) }
                    }
                }
            }
            running = true
            return
        }
        #endif
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.record, mode: .measurement, options: .duckOthers)
        try? session.setActive(true)
        let input = engine.inputNode
        let tapFormat = input.outputFormat(forBus: 0)
        guard tapFormat.sampleRate > 0, tapFormat.channelCount > 0 else {
            writeFailed.withLock { $0 = true }
            return
        }
        let consume = makeConsumer(format: tapFormat, saveAudio: saveAudio)
        input.installTap(onBus: 0, bufferSize: 4096, format: tapFormat) { buffer, _ in
            consume(buffer)
        }
        do {
            try engine.start()
            running = true
        } catch {
            engine.inputNode.removeTap(onBus: 0)
            writeFailed.withLock { $0 = true }
        }
    }

    private func makeConsumer(format: AVAudioFormat, saveAudio: Bool) -> (AVAudioPCMBuffer) -> Void {
        let target = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                   sampleRate: 16000, channels: 1,
                                   interleaved: false)!
        let converter = AVAudioConverter(from: format, to: target)
        return { [weak self] buffer in
            guard let self else { return }
            let silent = self.inputLock.withLock {
                if !self.muted {
                    self.cloudConsumer?(buffer)
                    self.consumer?(buffer)
                }
                return self.muted
            }
            let level = silent ? self.meter.silence() : self.meter.push(buffer)
            self.meterLevel.withLock { $0 = level }
            guard saveAudio else { return }
            if self.file == nil { self.rotate() }
            guard let converter,
                  let out = AVAudioPCMBuffer(
                    pcmFormat: target,
                    frameCapacity: AVAudioFrameCount(
                        Double(buffer.frameLength) * 16000.0
                        / format.sampleRate) + 64) else {
                self.writeFailed.withLock { $0 = true }
                return
            }
            if silent {
                out.frameLength = AVAudioFrameCount(
                    Double(buffer.frameLength) * 16000.0 / format.sampleRate)
                out.floatChannelData?[0].update(repeating: 0, count: Int(out.frameLength))
            } else {
                var consumed = false
                var error: NSError?
                converter.convert(to: out, error: &error) { _, status in
                    if consumed {
                        status.pointee = .noDataNow
                        return nil
                    }
                    consumed = true
                    status.pointee = .haveData
                    return buffer
                }
                guard error == nil else {
                    self.writeFailed.withLock { $0 = true }
                    return
                }
            }
            do { try self.file?.write(from: out) }
            catch { self.writeFailed.withLock { $0 = true } }
            self.writtenSeconds += Double(out.frameLength) / 16000
            if self.writtenSeconds + self.baseSeconds - self.fileOffset >= self.segmentSeconds {
                self.closeCurrent()
            }
        }
    }

    func stop() {
        guard running else { return }
        running = false
        #if DEBUG
        if feederLock.withLock({
            guard let feeder else { return false }
            feeder.stop()
            self.feeder = nil
            return true
        }) {
            closeCurrent()
            return
        }
        #endif
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        closeCurrent()
    }

    private func rotate() {
        fileOffset = baseSeconds + writtenSeconds
        index += 1
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 16000,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 32000,
        ]
        let url = dirURL.appendingPathComponent(
            "\(Int(fileOffset * 1000))-\(index).m4a")
        file = try? AVAudioFile(forWriting: url, settings: settings,
                                commonFormat: .pcmFormatFloat32,
                                interleaved: false)
        if file == nil { writeFailed.withLock { $0 = true } }
    }

    private func closeCurrent() {
        guard let f = file else { return }
        file = nil
        if f.framePosition == 0 {
            try? FileManager.default.removeItem(at: f.url)
        }
    }
}

struct MeetingAudioTake: Codable {
    enum State: String, Codable { case recording, pending, ready }

    let id: UUID
    let title: String
    let language: String
    let start: Int
    var end: Int
    var state: State = .recording
    var savedAt: Date = .now
    static let retention: TimeInterval = 7 * 24 * 60 * 60

    static func root(in store: URL) -> URL {
        store.appendingPathComponent("meeting-audio", isDirectory: true)
    }

    static func directory(for itemId: UUID, in store: URL) -> URL {
        root(in: store).appendingPathComponent(itemId.uuidString, isDirectory: true)
    }

    func directory(for itemId: UUID, in store: URL) -> URL {
        Self.directory(for: itemId, in: store).appendingPathComponent(id.uuidString, isDirectory: true)
    }

    func save(in directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try (directory as NSURL).setResourceValue(true, forKey: .isExcludedFromBackupKey)
        try JSONEncoder().encode(self).write(to: directory.appendingPathComponent("take.json"),
                                            options: .atomic)
    }

    static func all(for itemId: UUID, in store: URL) -> [MeetingAudioTake] {
        let dirs = try? FileManager.default.contentsOfDirectory(
            at: directory(for: itemId, in: store), includingPropertiesForKeys: nil)
        return (dirs ?? []).compactMap { dir in
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("take.json")),
                  let take = try? JSONDecoder().decode(Self.self, from: data),
                  dir.lastPathComponent == take.id.uuidString else { return nil }
            return take
        }.sorted { $0.start < $1.start }
    }

    static func prune(in store: URL, now: Date) {
        let fm = FileManager.default
        let meetings = try? fm.contentsOfDirectory(at: root(in: store), includingPropertiesForKeys: nil)
        for directory in meetings ?? [] {
            guard let itemId = UUID(uuidString: directory.lastPathComponent) else { continue }
            for take in all(for: itemId, in: store)
                where take.state == .ready && !take.isRetained(at: now) {
                try? fm.removeItem(at: take.directory(for: itemId, in: store))
            }
        }
    }

    func isRetained(at date: Date) -> Bool {
        state == .ready && date.timeIntervalSince(savedAt) < Self.retention
    }

    func replacing(rawText: String, with segments: [MeetingSegment]) -> String {
        let existing = MeetingTranscript.segments(from: rawText)
            .filter { $0.seconds < start || $0.seconds >= end }
        let replacements = segments.map {
            MeetingSegment(seconds: min(max(start, $0.seconds), max(start, end - 1)), text: $0.text)
        }
        return MeetingTranscript.render(
            (existing + replacements).sorted { $0.seconds < $1.seconds })
    }
}

/// Transcribes pending segment files off the main thread, one at a time,
/// via SFSpeechURLRecognitionRequest — on-device when the locale supports
/// it, server-side otherwise. Successful files are deleted immediately;
/// failed ones are kept (audio is never dropped on failure).
final class MeetingBatchTranscriber {
    let locale: Locale
    private var recognizer: SFSpeechRecognizer?
    private var onDeviceChecked = false
    private var onDevice = false

    init(locale: Locale) {
        self.locale = locale
    }

    /// Lock-protected one-shot for the recognition callback + timeout —
    /// SFSpeech tasks occasionally never call back at all, and Task
    /// cancellation alone can't unblock a checked continuation.
    private final class RecognitionGate: @unchecked Sendable {
        var done = false
        var task: SFSpeechRecognitionTask?
        let lock = NSLock()
        func finish(_ body: () -> Void) {
            lock.lock()
            defer { lock.unlock() }
            guard !done else { return }
            done = true
            body()
        }
    }

    /// One file → utterance segments with meeting-relative timestamps.
    /// A hung recognition task resolves to nil after `timeout` so a single
    /// bad file can't park the deferred queue until the item watchdog.
    func transcribe(_ file: PendingAudioWriter.SegmentFile,
                    timeout: TimeInterval = 90) async -> [MeetingSegment]? {
        if !onDeviceChecked {
            recognizer = SFSpeechRecognizer(locale: locale)
            onDevice = recognizer?.supportsOnDeviceRecognition ?? false
            onDeviceChecked = true
        }
        guard let recognizer, recognizer.isAvailable else { return nil }
        let req = SFSpeechURLRecognitionRequest(url: file.url)
        req.shouldReportPartialResults = false
        req.addsPunctuation = true
        if onDevice { req.requiresOnDeviceRecognition = true }
        let gate = RecognitionGate()
        let segments = await withCheckedContinuation { (cont: CheckedContinuation<[TimedWord]?, Never>) in
            gate.task = recognizer.recognitionTask(with: req) { result, error in
                if let result, result.isFinal {
                    gate.finish {
                        cont.resume(returning: result.bestTranscription.segments.map {
                            TimedWord(timestamp: $0.timestamp, duration: $0.duration,
                                      text: $0.substring)
                        })
                    }
                } else if error != nil {
                    gate.finish { cont.resume(returning: nil) }
                }
            }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                gate.finish {
                    gate.task?.cancel()
                    cont.resume(returning: nil)
                }
            }
        }
        guard let segments else { return nil }
        return UtteranceSplitter.utterances(from: segments,
                                            offsetSeconds: file.offsetSeconds)
    }
}
