import AVFoundation
import Foundation
import PalmyCore
import Speech

/// Buffers meeting audio to rotating AAC segment files while the live
/// recognizer is off (minimized/background, later offline mode). Device-only:
/// files live in the App Group under pending-audio/, excluded from backup,
/// deleted right after they're transcribed — never synced.
final class PendingAudioWriter {
    /// A finished segment: file on disk + its meeting-time start offset.
    struct SegmentFile {
        let url: URL
        let offsetSeconds: TimeInterval
    }

    /// RMS level for the Live Activity dot (~tap rate, read on demand).
    private(set) var level: Float = 0
    var isMuted = false

    private let engine = AVAudioEngine()
    private let meetingId: UUID
    private let segmentSeconds: TimeInterval
    private var meter = AudioLevelMeter()
    private var file: AVAudioFile?
    private var fileStartedAt = Date()
    private var fileOffset: TimeInterval = 0
    private var index = 0
    private var running = false
    private let dirURL: URL
    /// Meeting-time zero for file offsets.
    private var baseSeconds: TimeInterval = 0
    private var writerStart = Date()
    private var finishedSegments: [SegmentFile] = []

    /// Audio stays below this size by rotation (≈14 MB/h at 32 kbps).
    init(meetingId: UUID, segmentSeconds: TimeInterval = 45) {
        self.meetingId = meetingId
        self.segmentSeconds = segmentSeconds
        dirURL = Self.pendingDirectory(meetingId: meetingId)
    }

    /// Pending audio lives inside the active per-account store so a
    /// recording can never leak into another account's folder.
    static func pendingDirectory(meetingId: UUID) -> URL {
        AccountStore.current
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
        let dir = pendingDirectory(meetingId: meetingId)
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

    func start(baseSeconds: TimeInterval) {
        guard !running else { return }
        self.baseSeconds = baseSeconds
        writerStart = Date()
        finishedSegments = []
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        try? (dirURL as NSURL).setResourceValue(true, forKey: .isExcludedFromBackupKey)
        meter = AudioLevelMeter()
        rotate()
        let input = engine.inputNode
        let tapFormat = input.outputFormat(forBus: 0)
        let target = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                   sampleRate: 16000, channels: 1,
                                   interleaved: false)!
        let converter = AVAudioConverter(from: tapFormat, to: target)
        input.installTap(onBus: 0, bufferSize: 4096, format: tapFormat) { [weak self] buffer, _ in
            guard let self else { return }
            if self.isMuted {
                self.level = self.meter.silence()
            } else {
                self.level = self.meter.push(buffer)
            }
            // Downconvert to 16 kHz mono AAC for the segment file.
            guard let converter,
                  let out = AVAudioPCMBuffer(
                    pcmFormat: target,
                    frameCapacity: AVAudioFrameCount(
                        Double(buffer.frameLength) * 16000.0
                        / tapFormat.sampleRate) + 64) else { return }
            var consumed = false
            var convErr: NSError?
            converter.convert(to: out, error: &convErr) { _, status in
                if consumed {
                    status.pointee = .noDataNow
                    return nil
                }
                consumed = true
                status.pointee = .haveData
                return self.isMuted ? nil : buffer
            }
            if self.isMuted {
                out.frameLength = out.frameCapacity
                out.floatChannelData?[0].update(repeating: 0,
                                                count: Int(out.frameCapacity))
            }
            try? self.file?.write(from: out)
            if Date().timeIntervalSince(self.fileStartedAt) >= self.segmentSeconds {
                self.rotate()
            }
        }
        try? engine.start()
        running = true
    }

    /// Flush and return every finished + in-flight segment file with offsets.
    func stop() -> [SegmentFile] {
        guard running else { return [] }
        running = false
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        return finishedSegments + closeCurrent()
    }

    private func rotate() {
        let finished = closeCurrent()
        finished.forEach { finishedSegments.append($0) }
        fileOffset = currentOffset()
        fileStartedAt = Date()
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
        try? (url as NSURL).setResourceValue(true, forKey: .isExcludedFromBackupKey)
    }

    private func closeCurrent() -> [SegmentFile] {
        guard let f = file else { return [] }
        let out = SegmentFile(url: f.url, offsetSeconds: fileOffset)
        file = nil
        return [out]
    }

    /// Meeting-time when the next file begins.
    private func currentOffset() -> TimeInterval {
        baseSeconds + Date().timeIntervalSince(writerStart)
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

    /// One file → utterance segments with meeting-relative timestamps.
    /// Deletes `file` on success. Returns nil on failure.
    func transcribe(_ file: PendingAudioWriter.SegmentFile) async -> [MeetingSegment]? {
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
        let segments = await withCheckedContinuation { (cont: CheckedContinuation<[TimedWord]?, Never>) in
            var done = false
            var task: SFSpeechRecognitionTask?
            task = recognizer.recognitionTask(with: req) { result, error in
                guard !done else { return }
                if let result, result.isFinal {
                    done = true
                    cont.resume(returning: result.bestTranscription.segments.map {
                        TimedWord(timestamp: $0.timestamp, duration: $0.duration,
                                  text: $0.substring)
                    })
                } else if error != nil {
                    done = true
                    cont.resume(returning: nil)
                }
            }
            _ = task
        }
        guard let segments else { return nil }
        try? FileManager.default.removeItem(at: file.url)
        return UtteranceSplitter.utterances(from: segments,
                                            offsetSeconds: file.offsetSeconds)
    }
}
