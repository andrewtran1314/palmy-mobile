import AVFoundation
import Foundation

final class MeetingStartupAudio {
    private let lock = NSLock()
    private let capacity: Int
    private var frames: [Data] = []
    private var queuedBytes = 0
    private var totalBytes = 0
    private var ready = false
    private var scheduled = false
    private var overflow = false

    init(capacity: Int = 12 * 32_000) {
        self.capacity = capacity
    }

    var seconds: TimeInterval { lock.withLock { Double(totalBytes) / 32_000 } }

    func append(_ frame: Data) -> Bool {
        guard !frame.isEmpty else { return false }
        return lock.withLock {
            guard !overflow else { return false }
            if frame.count > capacity - queuedBytes {
                overflow = true
                frames.removeAll()
                queuedBytes = 0
            } else {
                totalBytes += frame.count
                queuedBytes += frame.count
                frames.append(frame)
            }
            guard !scheduled, ready || overflow else { return false }
            scheduled = true
            return true
        }
    }

    // Before the socket opens, nil means overflow; the local take is used instead.
    func drain(opened: Bool = false) -> [Data]? {
        lock.withLock {
            if opened { ready = true }
            scheduled = false
            guard !overflow else { return nil }
            guard ready else { return [] }
            let batch = frames
            frames.removeAll()
            queuedBytes = 0
            return batch
        }
    }
}

final class MeetingPCM16Encoder {
    private var converter: AVAudioConverter?
    private let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000,
                                       channels: 1, interleaved: true)!

    func encode(_ input: AVAudioPCMBuffer) -> Data {
        if converter?.inputFormat != input.format {
            converter = AVAudioConverter(from: input.format, to: target)
        }
        let capacity = AVAudioFrameCount(ceil(Double(input.frameLength) * target.sampleRate / input.format.sampleRate)) + 128
        guard let converter, let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return Data() }
        var error: NSError?
        var consumed = false
        converter.convert(to: out, error: &error) { _, status in
            if consumed { status.pointee = .noDataNow; return nil }
            consumed = true
            status.pointee = .haveData
            return input
        }
        guard error == nil, out.frameLength > 0, let samples = out.int16ChannelData else { return Data() }
        return Data(bytes: samples[0], count: Int(out.frameLength) * MemoryLayout<Int16>.size)
    }
}
