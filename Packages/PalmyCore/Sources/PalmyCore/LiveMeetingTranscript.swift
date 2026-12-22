import Foundation

public struct SpeechStitchResult: Decodable, Equatable, Sendable {
    public enum Action: String, Decodable, Sendable { case keep, merge }
    public let action: Action
    public let text: String

    public init(action: Action, text: String) {
        self.action = action
        self.text = text
    }
}

public struct LiveMeetingTranscript {
    public struct Utterance: Equatable, Sendable {
        public let segment: MeetingSegment
        public let start: TimeInterval?
        public let end: TimeInterval?
        public let speaker: Int?
        public let mixedSpeakers: Bool

        public init(segment: MeetingSegment, start: TimeInterval? = nil, end: TimeInterval? = nil,
                    speaker: Int? = nil, mixedSpeakers: Bool = false) {
            self.segment = segment
            self.start = start
            self.end = end
            self.speaker = speaker
            self.mixedSpeakers = mixedSpeakers
        }
    }

    public struct Line: Identifiable {
        public let id: Int
        public fileprivate(set) var segment: MeetingSegment
        fileprivate let start: TimeInterval?
        fileprivate var end: TimeInterval?
        fileprivate var speaker: Int?
        fileprivate let mixedSpeakers: Bool
        fileprivate let group: Int
    }

    public struct Window: Equatable, Sendable {
        public let previous: String
        public let text: String
        public let gapMs: Int
        public let sameSpeaker: Bool?
        fileprivate let previousID: Int
        fileprivate let currentID: Int
    }

    private var lines: [Line?] = []
    private var group = 0
    public init() {}

    public var visibleLines: [Line] { lines.compactMap { $0 } }
    public var lastLine: String { lines.lazy.reversed().compactMap { $0?.segment.text }.first ?? "" }

    public subscript(id: Int) -> Line? { lines.indices.contains(id) ? lines[id] : nil }

    public mutating func startNewGroup() { group += 1 }

    @discardableResult
    public mutating func append(_ utterance: Utterance) -> Int {
        let id = lines.count
        lines.append(Line(id: id, segment: utterance.segment, start: utterance.start, end: utterance.end,
                          speaker: utterance.speaker, mixedSpeakers: utterance.mixedSpeakers, group: group))
        return id
    }

    public func window(for id: Int) -> Window? {
        guard let current = self[id], let start = current.start,
              let previousID = lines[..<id].lastIndex(where: { $0 != nil }),
              let previous = self[previousID], let end = previous.end,
              previous.group == current.group, !previous.mixedSpeakers, !current.mixedSpeakers else { return nil }
        let gap = start - end
        guard (0...1.5).contains(gap) else { return nil }
        if let a = previous.speaker, let b = current.speaker, a != b { return nil }
        let before = previous.segment.text
        let after = current.segment.text
        guard !before.isEmpty, !after.isEmpty, !before.contains(where: \.isNewline),
              !after.contains(where: \.isNewline), before.utf16.count + 1 + after.utf16.count <= 480 else { return nil }
        return Window(previous: before, text: after, gapMs: Int((gap * 1_000).rounded()),
                      sameSpeaker: previous.speaker != nil && current.speaker != nil ? true : nil,
                      previousID: previousID, currentID: id)
    }

    public mutating func replace(_ text: String, at id: Int) {
        guard self[id] != nil else { return }
        if text.isEmpty {
            lines[id] = nil
        } else {
            lines[id]?.segment.text = text
        }
    }

    @discardableResult
    public mutating func apply(_ result: SpeechStitchResult, to window: Window) -> Bool {
        guard self.window(for: window.currentID) == window else { return false }
        let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isNewline) else { return false }
        switch result.action {
        case .keep:
            replace(text, at: window.currentID)
        case .merge:
            guard let current = self[window.currentID], text != window.previous, text != window.text else { return false }
            replace(text, at: window.previousID)
            lines[window.previousID]?.end = current.end
            if current.speaker == nil { lines[window.previousID]?.speaker = nil }
            lines[window.currentID] = nil
        }
        return true
    }
}
