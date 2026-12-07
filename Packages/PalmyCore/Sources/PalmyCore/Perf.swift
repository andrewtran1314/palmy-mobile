import Foundation
import OSLog

/// DEBUG-only sync/file timing: os_log under `palmy.perf`, plus an optional
/// file sink (`Documents/palmy-perf.log`) so sim runs can be read back via
/// simctl. Compiled to a no-op in Release.
public enum PerfLog {
    #if DEBUG
    private static let logger = Logger(subsystem: "palmy", category: "perf")
    private static let sink = Sink()

    /// Serial box for the log file path + appends.
    private final class Sink: @unchecked Sendable {
        private let lock = NSLock()
        private var url: URL?
        func set(_ u: URL) { lock.lock(); url = u; lock.unlock() }
        func append(_ line: String) {
            lock.lock(); defer { lock.unlock() }
            guard let url else { return }
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
            } else {
                try? line.write(to: url, atomically: true, encoding: .utf8)
            }
        }
    }

    /// Enable the file sink — called once from the app when `-PalmyPerfSync`
    /// is on the command line.
    public static func enableFileSink() {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("palmy-perf.log")
        sink.set(url)
        try? "--- perf run \(ISO8601DateFormatter().string(from: Date())) ---\n"
            .write(to: url, atomically: true, encoding: .utf8)
    }

    @inline(__always)
    public static func mark(_ message: @autoclosure () -> String) {
        let msg = message()
        logger.notice("\(msg, privacy: .public)")
        sink.append("\(ISO8601DateFormatter().string(from: Date())) \(msg)\n")
    }

    /// Milliseconds elapsed since `start`, for inline timing marks.
    @inline(__always)
    public static func ms(_ start: Date) -> String {
        String(format: "%.0fms", Date().timeIntervalSince(start) * 1000)
    }
    #else
    public static func enableFileSink() {}
    @inline(__always) public static func mark(_ message: @autoclosure () -> String) {}
    @inline(__always) public static func ms(_ start: Date) -> String { "" }
    #endif
}
