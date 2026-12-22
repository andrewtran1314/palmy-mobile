import AVFoundation
import Foundation

struct WhisperAudioWindow: Equatable, Sendable {
    let start: Int
    let samples: [Float]
}

struct WhisperUtterances {
    static let rate = 16_000
    private static let preRoll = rate / 5
    private static let endSilence = rate * 85 / 100
    private static let minVoice = rate * 14 / 100
    private static let maxWindow = rate * 18

    private var cursor = 0
    private var samples: [Float] = []
    private var voiced = 0
    private var trailing = 0

    var hasSpeech: Bool { voiced >= Self.minVoice }
    var preview: WhisperAudioWindow? {
        guard hasSpeech else { return nil }
        let count = samples.count - max(0, trailing - Self.preRoll)
        return WhisperAudioWindow(start: cursor - samples.count, samples: Array(samples.prefix(count)))
    }

    mutating func append(_ pcm: [Float]) -> [WhisperAudioWindow] {
        var windows: [WhisperAudioWindow] = []
        for start in stride(from: 0, to: pcm.count, by: 320) {
            let block = pcm[start..<min(start + 320, pcm.count)]
            let rms = sqrt(block.reduce(Float(0)) { $0 + $1 * $1 } / Float(block.count))
            if rms >= 0.006 {
                voiced += block.count
                trailing = 0
            } else {
                trailing += block.count
            }
            samples.append(contentsOf: block)
            cursor += block.count
            if voiced == 0 {
                if samples.count > Self.preRoll * 2 { samples.removeFirst(samples.count - Self.preRoll) }
            } else if trailing >= Self.endSilence || samples.count >= Self.maxWindow {
                if let window = finish() { windows.append(window) }
            }
        }
        return windows
    }

    mutating func finish() -> WhisperAudioWindow? {
        let window = preview
        samples.removeAll(keepingCapacity: true)
        voiced = 0
        trailing = 0
        return window
    }
}

final class WhisperResampler {
    private let target = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                       sampleRate: Double(WhisperUtterances.rate),
                                       channels: 1, interleaved: false)!
    private let converter: AVAudioConverter

    init?(format: AVAudioFormat) {
        guard format.sampleRate > 0, format.channelCount > 0,
              let converter = AVAudioConverter(from: format, to: target) else { return nil }
        self.converter = converter
    }

    func samples(from buffer: AVAudioPCMBuffer) -> [Float]? {
        let capacity = AVAudioFrameCount(
            ceil(Double(buffer.frameLength) * target.sampleRate / buffer.format.sampleRate)
        ) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        var consumed = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            inputStatus.pointee = consumed ? .noDataNow : .haveData
            defer { consumed = true }
            return consumed ? nil : buffer
        }
        guard status != .error, let data = out.floatChannelData?[0] else { return nil }
        return Array(UnsafeBufferPointer(start: data, count: Int(out.frameLength)))
    }
}
