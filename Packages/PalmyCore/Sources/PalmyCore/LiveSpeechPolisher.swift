import Foundation

/// Raw text is rendered immediately; only an accepted response replaces its
/// own finalized fragment. New speech never waits for network work.
@MainActor
public final class LiveSpeechPolisher {
    public typealias Operation = @MainActor (String) async throws -> String?

    private var jobs: [UUID: Task<Void, Never>] = [:]
    private var generation = UUID()

    public nonisolated init() {}

    public func submit(_ raw: String, operation: Operation?,
                       replace: @escaping @MainActor (String) -> Void) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let operation, !text.isEmpty, text.utf16.count <= 1_200, jobs.count < 3 else { return }
        let id = UUID()
        jobs[id] = Task { [weak self] in
            defer { self?.jobs[id] = nil }
            guard !Task.isCancelled, let polished = try? await operation(text),
                  !Task.isCancelled else { return }
            replace(polished)
        }
    }

    public func finish(grace: Duration) async {
        let current = generation
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: grace)
        while generation == current, !jobs.isEmpty, clock.now < deadline, !Task.isCancelled {
            try? await clock.sleep(until: min(deadline, clock.now.advanced(by: .milliseconds(20))))
        }
        if generation == current { cancel() }
    }

    public static func formatCapture(_ raw: String, timeout: Duration = .seconds(4),
                                     operation: @escaping Operation) async -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf16.count <= 4_000, !Task.isCancelled else { return nil }
        let (results, continuation) = AsyncStream<String?>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let request = Task { _ = continuation.yield(try? await operation(text)) }
        let deadline = Task {
            do { try await Task.sleep(for: timeout) } catch { return }
            continuation.yield(nil)
        }
        defer {
            continuation.finish()
            request.cancel()
            deadline.cancel()
        }
        var iterator = results.makeAsyncIterator()
        guard let value = await iterator.next(), let formatted = value,
              !Task.isCancelled else { return nil }
        let result = formatted.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? nil : result
    }

    public func cancel() {
        generation = UUID()
        jobs.values.forEach { $0.cancel() }
        jobs.removeAll()
    }
}

/// Converts a recognizer's cumulative final text into independently replaceable
/// fragments. If the recognizer revises its earlier text, keep its new raw text
/// and invalidate the outstanding replacements rather than applying them in place.
public struct FinalSpeechText {
    private struct Fragment {
        let id = UUID()
        let raw: String
        var polished: String?
    }

    private var fragments: [Fragment] = []
    public private(set) var raw = ""

    public init() {}

    public mutating func update(_ latest: String) -> (id: UUID, raw: String)? {
        guard latest != raw else { return nil }
        defer { raw = latest }
        guard latest.hasPrefix(raw) else {
            fragments = [Fragment(raw: latest)]
            return nil
        }
        let fragment = Fragment(raw: String(latest.dropFirst(raw.count)))
        fragments.append(fragment)
        return (fragment.id, fragment.raw)
    }

    public mutating func apply(_ polished: String, to id: UUID) {
        guard let index = fragments.firstIndex(where: { $0.id == id }) else { return }
        fragments[index].polished = polished
    }

    public var text: String {
        fragments.map { fragment in
            guard let polished = fragment.polished else { return fragment.raw }
            guard !polished.isEmpty else { return "" }
            return String(fragment.raw.prefix(while: \.isWhitespace)) + polished
        }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
