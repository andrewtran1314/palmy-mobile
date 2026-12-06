import AVFoundation
import Foundation

/// PCM → RMS → dB → 0…1, smoothed with a fast attack (~80 ms) and a slow
/// decay (~400 ms). Runs on the audio-render thread; the result is cheap to
/// read on main for the waveform and the listening glow.
struct AudioLevelMeter {
    private(set) var level: Float = 0

    /// Feed one tap buffer; returns the smoothed level.
    mutating func push(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let channel = buffer.floatChannelData?[0] else { return level }
        let n = Int(buffer.frameLength)
        var sum: Float = 0
        for i in 0..<n { let x = channel[i]; sum += x * x }
        let rms = sqrt(sum / max(Float(n), 1))
        // -50 dB ≈ silence … -5 dB ≈ loud speech.
        let db = 20 * log10f(max(rms, 1e-6))
        let v = min(max((db + 50) / 45, 0), 1)
        level = v > level ? level + (v - level) * 0.5
                          : level + (v - level) * 0.06
        return level
    }

    /// Muted/paused feed: decay toward zero.
    mutating func silence() -> Float {
        level *= 0.94
        if level < 0.01 { level = 0 }
        return level
    }
}
