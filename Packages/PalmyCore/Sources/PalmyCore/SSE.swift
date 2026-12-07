import Foundation

/// One `event:`/`data:` frame from a Server-Sent Events stream.
public struct SSEFrame: Sendable, Equatable {
    public var event: String   // "message" when the stream omits `event:`
    public var data: String
}

/// Incremental SSE parser: feed raw text chunks (any byte boundaries), get
/// complete frames back. Handles a `data:` value split across lines and the
/// final event not being newline-terminated.
public struct SSEParser: Sendable {
    private var buf = ""
    private var eventName = "message"
    private var dataLines: [String] = []

    public init() {}

    public mutating func feed(_ chunk: String) -> [SSEFrame] {
        buf += chunk
        var frames: [SSEFrame] = []
        while let nl = buf.firstIndex(of: "\n") {
            var line = String(buf[..<nl])
            buf.removeSubrange(...nl)
            if line.hasSuffix("\r") { line.removeLast() }
            if line.isEmpty {
                if let f = takeFrame() { frames.append(f) }
                continue
            }
            if line.hasPrefix(":") { continue }            // comment / keepalive
            if line.hasPrefix("event:") {
                var v = line.dropFirst(6)
                if v.hasPrefix(" ") { v = v.dropFirst() }
                eventName = String(v)
            } else if line.hasPrefix("data:") {
                var v = line.dropFirst(5)
                if v.hasPrefix(" ") { v = v.dropFirst() }
                dataLines.append(String(v))
            }
            // id:/retry: ignored.
        }
        return frames
    }

    /// Flush an unterminated trailing event at end-of-stream.
    public mutating func finish() -> SSEFrame? {
        var tail = buf
        buf.removeAll()
        if tail.hasSuffix("\r") { tail.removeLast() }
        if !tail.isEmpty { _ = feed(tail + "\n") }
        return takeFrame()
    }

    private mutating func takeFrame() -> SSEFrame? {
        guard !dataLines.isEmpty else { eventName = "message"; return nil }
        let f = SSEFrame(event: eventName, data: dataLines.joined(separator: "\n"))
        eventName = "message"
        dataLines = []
        return f
    }
}
