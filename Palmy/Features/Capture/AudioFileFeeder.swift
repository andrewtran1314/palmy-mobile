#if DEBUG
import AVFoundation
import Foundation
import PalmyCore

/// `-PalmyAudioFile <path>`: streams an audio file into an engine's
/// `convert`→`send` path at real-time cadence instead of the mic tap, so
/// the cloud STT path can be verified end-to-end without a human voice.
final class AudioFileFeeder {
    static var launchPath: String? {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-PalmyAudioFile"),
              a.indices.contains(i + 1) else { return nil }
        return a[i + 1]
    }

    /// The file's processing format — the engine builds its converter
    /// from this instead of the mic's input format.
    let format: AVAudioFormat
    private var file: AVAudioFile?
    private var timer: DispatchSourceTimer?
    /// ~4096 input frames per chunk, like the mic tap.
    private let chunkFrames: AVAudioFrameCount = 4096

    /// Nil unless `-PalmyAudioFile` is set and the file opens.
    init?() {
        guard let path = Self.launchPath,
              let f = try? AVAudioFile(forReading: URL(fileURLWithPath: path)) else {
            if let path = Self.launchPath {
                PerfLog.mark("audiofile open failed \(path)")
            }
            return nil
        }
        file = f
        format = f.processingFormat
    }

    /// Reads the file in real-time chunks onto `onBuffer` until EOF.
    func run(onBuffer: @escaping (AVAudioPCMBuffer) -> Void) {
        guard let file,
              let buffer = AVAudioPCMBuffer(
                  pcmFormat: file.processingFormat,
                  frameCapacity: chunkFrames) else { return }
        let interval = Double(chunkFrames) / file.processingFormat.sampleRate
        PerfLog.mark("audiofile feed \(file.processingFormat.sampleRate)Hz "
                     + "\(file.length) frames")
        let t = DispatchSource.makeTimerSource(queue: .global(qos: .userInteractive))
        t.schedule(deadline: .now(), repeating: interval)
        t.setEventHandler { [weak self] in
            guard let self, let file = self.file else { return }
            buffer.frameLength = 0
            do { try file.read(into: buffer, frameCount: self.chunkFrames) }
            catch { self.stop(); return }
            if buffer.frameLength == 0 { self.stop(); return }
            onBuffer(buffer)
        }
        timer = t
        t.resume()
    }

    func stop() {
        timer?.cancel()
        timer = nil
        file = nil
    }
}
#endif
