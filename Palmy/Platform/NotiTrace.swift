import Foundation

/// Persistent breadcrumbs for the notification-action path. Each milestone
/// appends one line to a small file that survives a crash; on the next
/// launch a tail that never reached a terminal marker means the previous
/// run died mid-path — the trace is uploaded once (POST /v1/diag), then
/// deleted.
enum NotiTrace {
    /// Marker suffixes that end a path cleanly — anything else as the last
    /// line means the run never finished it.
    private static let terminalMarks = [":done", ":skip", ":abort"]
    private static let maxBytes = 8192

    private static var url: URL {
        URL.applicationSupportDirectory.appendingPathComponent("palmy-noti-trace.log")
    }

    static func mark(_ step: String) {
        var data = (try? Data(contentsOf: url)) ?? Data()
        data.append(Data("\(Int(Date().timeIntervalSince1970)) \(step)\n".utf8))
        if data.count > maxBytes { data = data.suffix(maxBytes) }
        try? data.write(to: url, options: .atomic)
    }

    /// The previous run's unfinished trace — nil when nothing was recorded
    /// or the path closed on a terminal marker (file cleared silently).
    static func pendingReport() -> String? {
        guard let data = try? Data(contentsOf: url), !data.isEmpty,
              let text = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty,
              let last = text.split(separator: "\n").last else { return nil }
        if terminalMarks.contains(where: { last.contains($0) }) {
            clear()
            return nil
        }
        return text
    }

    static func clear() {
        try? FileManager.default.removeItem(at: url)
    }
}
