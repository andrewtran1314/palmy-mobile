import Foundation

/// Raw text is rendered immediately; only an accepted response replaces its
/// own finalized fragment. New speech never waits for network work.
@MainActor
public final class LiveSpeechPolisher {
    public typealias Operation = @MainActor (String) async throws -> String?
    public typealias StitchOperation = @MainActor (LiveMeetingTranscript.Window) async throws -> SpeechStitchResult?

    private var jobs: [UUID: Task<Void, Never>] = [:]
    private var generation = UUID()

    public nonisolated init() {}

    @discardableResult
    public func submit(_ raw: String, operation: Operation?,
                       onSettled: (@MainActor () -> Void)? = nil,
                       replace: @escaping @MainActor (String) -> Void) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let operation, !text.isEmpty, text.utf16.count <= 1_200 else { return false }
        return enqueue(operation: { try await operation(text) }) { polished in
            if let polished { replace(polished) }
            onSettled?()
        }
    }

    @discardableResult
    public func submit(_ window: LiveMeetingTranscript.Window, operation: @escaping StitchOperation,
                       onSettled: @escaping @MainActor (SpeechStitchResult?) -> Void) -> Bool {
        enqueue(operation: { try await operation(window) }, onSettled: onSettled)
    }

    private func enqueue<Value: Sendable>(operation: @escaping @MainActor () async throws -> Value?,
                                           onSettled: @escaping @MainActor (Value?) -> Void) -> Bool {
        guard jobs.count < 3 else { return false }
        let id = UUID()
        jobs[id] = Task { [weak self] in
            let polished = await Self.result(timeout: .seconds(3), operation: operation)
            self?.jobs[id] = nil
            guard !Task.isCancelled else { return }
            onSettled(polished)
        }
        return true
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
        guard !text.isEmpty, text.utf16.count <= 4_000,
              let formatted = await result(timeout: timeout, operation: { try await operation(text) }) else { return nil }
        let result = formatted.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? nil : result
    }

    private static func result<Value: Sendable>(timeout: Duration,
                                                 operation: @escaping @MainActor () async throws -> Value?) async -> Value? {
        guard !Task.isCancelled else { return nil }
        let (results, continuation) = AsyncStream<Value?>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let request = Task { _ = continuation.yield(try? await operation()) }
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
        return formatted
    }

    public func cancel() {
        generation = UUID()
        jobs.values.forEach { $0.cancel() }
        jobs.removeAll()
    }
}

public struct SpeechPause {
    private var lastActivity: TimeInterval?

    public init() {}

    public mutating func markActivity(at time: TimeInterval) { lastActivity = time }

    public mutating func consumeIfQuiet(at time: TimeInterval) -> Bool {
        guard let lastActivity, time - lastActivity >= 1.1 else { return false }
        self.lastActivity = nil
        return true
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
        var pending = false

        var display: String {
            guard let polished else { return raw }
            guard !polished.isEmpty else { return "" }
            return String(raw.prefix(while: \.isWhitespace)) + polished
        }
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

    public mutating func setPending(_ pending: Bool, for id: UUID) {
        guard let index = fragments.firstIndex(where: { $0.id == id }) else { return }
        fragments[index].pending = pending
    }

    public mutating func settleAll() {
        for index in fragments.indices { fragments[index].pending = false }
    }

    public var text: String { render(fragments[...]) }
    public var settled: String { render(fragments.prefix(while: { !$0.pending })) }
    public var preview: String {
        guard let index = fragments.firstIndex(where: \.pending) else { return "" }
        return render(fragments[index...])
    }

    private func render(_ fragments: ArraySlice<Fragment>) -> String {
        fragments.map(\.display).joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
