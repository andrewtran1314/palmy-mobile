import Foundation

/// Persistent breadcrumbs for the notification-action path plus a boot
/// marker. Two tiny files survive a crash; on the next launch:
///
/// - `boot` file still saying "launching"  → the previous run died during
///   startup, before the notification delegate could even run.
/// - `trace` file whose last line isn't a terminal mark → the previous
///   run died mid-path (the line shows exactly where).
///
/// Terminal marks are deliberately late: "settled" is written a few
/// seconds after a deep-link opens so a crash *presenting* the
/// destination still leaves a non-terminal tail, and "bg" closes the
/// session on backgrounding (also covers force-quit from the switcher).
enum NotiTrace {
    private static let terminalMarks = ["settled", "bg", ":skip", ":abort"]
    private static let maxBytes = 8192

    private static var traceURL: URL {
        URL.applicationSupportDirectory.appendingPathComponent("palmy-noti-trace.log")
    }
    private static var bootURL: URL {
        URL.applicationSupportDirectory.appendingPathComponent("palmy-noti-boot.log")
    }

    /// Set when bootStart finds a stale "launching" — proof the previous
    /// run died mid-boot. Must be captured in bootStart because the same
    /// call overwrites the file with this run's own "launching".
    private static var prevBootUnfinished = false

    static func mark(_ step: String) {
        var data = (try? Data(contentsOf: traceURL)) ?? Data()
        data.append(Data("\(Int(Date().timeIntervalSince1970)) \(step)\n".utf8))
        if data.count > maxBytes { data = data.suffix(maxBytes) }
        try? data.write(to: traceURL, options: .atomic)
    }

    /// Deferred marker — the "this survived" point after a deep-link so a
    /// crash while SwiftUI presents the destination is still caught.
    static func markSettled(after seconds: UInt64 = 4) {
        Task.detached {
            try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
            mark("settled")
        }
    }

    static func bootStart() {
        if let prev = try? String(contentsOf: bootURL, encoding: .utf8),
           prev.trimmingCharacters(in: .whitespacesAndNewlines) == "launching" {
            prevBootUnfinished = true
        }
        try? Data("launching".utf8).write(to: bootURL, options: .atomic)
    }

    static func bootOK() {
        try? Data("ok".utf8).write(to: bootURL, options: .atomic)
    }

    /// The previous run's unfinished evidence — nil when both files show a
    /// clean end (they're then cleared silently).
    static func pendingReport() -> String? {
        var sections: [String] = []
        if prevBootUnfinished {
            sections.append("boot:died-during-launch")
        }
        if let data = try? Data(contentsOf: traceURL), !data.isEmpty,
           let text = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty, let last = text.split(separator: "\n").last,
           !terminalMarks.contains(where: { last.contains($0) }) {
            sections.append("trace:\n\(text)")
        }
        guard !sections.isEmpty else {
            clear()
            return nil
        }
        return sections.joined(separator: "\n")
    }

    static func clear() {
        try? FileManager.default.removeItem(at: traceURL)
        try? FileManager.default.removeItem(at: bootURL)
    }
}
