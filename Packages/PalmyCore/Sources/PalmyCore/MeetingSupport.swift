import Foundation

/// One timestamped transcript line of a recorded meeting.
public struct MeetingSegment: Equatable, Sendable, Codable {
    /// Start offset inside the recording, seconds.
    public var seconds: Int
    public var text: String

    public init(seconds: Int, text: String) {
        self.seconds = seconds; self.text = text
    }
}

/// Transcript formatting: `[mm:ss] text` per segment.
public enum MeetingTranscript {
    public static func stamp(_ seconds: Int) -> String {
        String(format: "[%d:%02d]", max(0, seconds) / 60, max(0, seconds) % 60)
    }

    public static func render(_ segments: [MeetingSegment]) -> String {
        segments
            .map { "\(stamp($0.seconds)) \($0.text)" }
            .joined(separator: "\n")
    }
}

/// One word/piece of a live transcription with its audio timing — mirrors
/// `SFTranscriptionSegment` so the splitter stays pure and testable.
public struct TimedWord: Equatable, Sendable {
    /// Seconds from the start of the current recognition task.
    public var timestamp: TimeInterval
    public var duration: TimeInterval
    public var text: String

    public init(timestamp: TimeInterval, duration: TimeInterval, text: String) {
        self.timestamp = timestamp; self.duration = duration; self.text = text
    }

    public var end: TimeInterval { timestamp + duration }
}

/// Splits a running transcription into utterance lines: a new line starts at
/// a pause of `pauseGap`+ seconds between words, or after sentence-ending
/// punctuation. All returned lines except the last are immutable; the last
/// is the still-growing live line. `offsetSeconds` shifts every timestamp so
/// task restarts keep meeting-relative `[mm:ss]` marks.
public enum UtteranceSplitter {
    /// Silence between consecutive words that starts a new utterance.
    public static let pauseGap: TimeInterval = 1.2

    private static let sentenceTerminators: Set<Character> =
        [".", "?", "!", "。", "？", "！"]

    public static func utterances(from words: [TimedWord],
                                  offsetSeconds: TimeInterval = 0) -> [MeetingSegment] {
        var out: [MeetingSegment] = []
        var text = ""
        var start = 0.0
        var prevEnd: TimeInterval?
        for w in words {
            let piece = w.text.trimmingCharacters(in: .whitespaces)
            if piece.isEmpty { continue }
            let gapBreak = prevEnd.map { w.timestamp - $0 >= pauseGap } ?? false
            let punctBreak = text.last.map(sentenceTerminators.contains) ?? false
            if gapBreak || punctBreak {
                out.append(MeetingSegment(seconds: Int(offsetSeconds + start),
                                          text: text))
                text = ""
            }
            if text.isEmpty {
                start = w.timestamp
                text = piece
            } else if piece.first.map({ !CharacterSet.alphanumerics.contains($0.unicodeScalars.first!) }) == true {
                // Punctuation hugs the previous word.
                text += piece
            } else {
                text += " " + piece
            }
            prevEnd = w.end
        }
        if !text.isEmpty {
            out.append(MeetingSegment(seconds: Int(offsetSeconds + start), text: text))
        }
        return out
    }
}

/// When to auto-stop a meeting recording. Pure so tests can drive the clock.
public enum MeetingAutoStop {
    /// Stop when no new transcript text has arrived for `silenceLimit`
    /// seconds, or elapsed recording time reaches `maxLength` seconds.
    public static func shouldStop(now: Date, lastTextChangeAt: Date,
                                  silenceLimit: TimeInterval,
                                  elapsed: TimeInterval,
                                  maxLength: TimeInterval) -> Bool {
        if elapsed >= maxLength { return true }
        return now.timeIntervalSince(lastTextChangeAt) >= silenceLimit
    }
}

/// One action item decoded from an `actionItem` extracted field.
public struct MeetingActionItem: Equatable, Sendable, Codable {
    public var title: String
    public var owner: String?
    /// ISO date (YYYY-MM-DD) when the due date was said in the meeting.
    public var dueDate: String?

    public init(title: String, owner: String? = nil, dueDate: String? = nil) {
        self.title = title; self.owner = owner; self.dueDate = dueDate
    }
}

/// Structured meeting notes, stored on the item as extracted fields:
/// repeated `keyPoint`, `decision` and `actionItem` (JSON) keys.
public struct MeetingNotes: Sendable, Equatable {
    public var keyPoints: [String]
    public var decisions: [String]
    public var actionItems: [MeetingActionItem]

    public init(fields: [ExtractedField]) {
        keyPoints = fields.filter { $0.key == "keyPoint" }.map(\.value)
        decisions = fields.filter { $0.key == "decision" }.map(\.value)
        actionItems = fields.filter { $0.key == "actionItem" }.compactMap {
            guard let data = $0.value.data(using: .utf8),
                  let a = try? JSONDecoder().decode(MeetingActionItem.self, from: data)
            else { return nil }
            return a
        }
    }

    public var isEmpty: Bool {
        keyPoints.isEmpty && decisions.isEmpty && actionItems.isEmpty
    }
}

/// Structured result of `POST /v1/meeting/summarize` — the meeting summary
/// rendered in a chosen style/tone/length. Cached per meeting as a
/// `summary.<style>` field so switching back is instant and free.
public struct MeetingSummaryResult: Codable, Sendable, Equatable {
    public struct Section: Codable, Sendable, Equatable {
        public var heading: String?
        public var paragraph: String?
        public var bullets: [String]?
        public init(heading: String? = nil, paragraph: String? = nil,
                    bullets: [String]? = nil) {
            self.heading = heading; self.paragraph = paragraph; self.bullets = bullets
        }
    }
    public var title: String?
    public var emailSubject: String?
    public var sections: [Section]
    public var actionItems: [MeetingActionItem]
    public var decisions: [String]

    public init(title: String?, emailSubject: String?, sections: [Section],
                actionItems: [MeetingActionItem], decisions: [String]) {
        self.title = title; self.emailSubject = emailSubject
        self.sections = sections; self.actionItems = actionItems
        self.decisions = decisions
    }

    /// Plain-text rendering for copy/share/email bodies.
    public func plainText() -> String {
        var out: [String] = []
        if let emailSubject { out.append(emailSubject) }
        for s in sections {
            if let h = s.heading { out.append("\n\(h)") }
            if let p = s.paragraph { out.append(p) }
            for b in s.bullets ?? [] { out.append("- \(b)") }
        }
        if !actionItems.isEmpty {
            out.append("\nTo-dos")
            for a in actionItems {
                var line = "- \(a.title)"
                let meta = [a.owner, a.dueDate].compactMap { $0 }.joined(separator: " · ")
                if !meta.isEmpty { line += " — \(meta)" }
                out.append(line)
            }
        }
        if !decisions.isEmpty {
            out.append("\nDecisions")
            out.append(contentsOf: decisions.map { "- \($0)" })
        }
        return out.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public extension MeetingActionItem {
    /// A linked reminder for this action item. `dueDate` becomes 09:00 local;
    /// without a date the reminder stays unscheduled (suggested).
    func reminder(itemId: UUID, deviceId: String, now: Date,
                  timeZoneId: String, hour: Int = 9) -> Reminder {
        var fireAt: Date?
        if let dueDate,
           let day = MeetingActionItem.parseDay(dueDate) {
            var cal = Calendar.current
            if let tz = TimeZone(identifier: timeZoneId) { cal.timeZone = tz }
            fireAt = cal.date(bySettingHour: hour, minute: 0, second: 0, of: day)
        }
        return Reminder(id: UUID(), createdAt: now, updatedAt: now,
                        deletedAt: nil, deviceId: deviceId, itemId: itemId,
                        title: title, anchorFieldKey: nil, offsetSeconds: nil,
                        fireAt: fireAt, timeZoneId: timeZoneId,
                        origin: .suggested,
                        state: fireAt != nil ? .scheduled : .suggested,
                        notificationId: nil)
    }

    private static func parseDay(_ s: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: String(s.prefix(10)))
    }
}
