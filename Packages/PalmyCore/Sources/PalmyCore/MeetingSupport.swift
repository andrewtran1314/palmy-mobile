import Foundation

/// One timestamped transcript line of a recorded meeting.
public struct MeetingSegment: Equatable, Sendable, Codable {
    /// Start offset inside the recording, seconds.
    public var seconds: Int
    public var text: String
    /// Diarized speaker id from the STT stream (0-based, opaque). nil when
    /// the transcript path has no diarization (offline, Apple fallback).
    public var speaker: Int?

    public init(seconds: Int, text: String, speaker: Int? = nil) {
        self.seconds = seconds; self.text = text; self.speaker = speaker
    }
}

/// Transcript formatting: `[mm:ss] text` per segment, or
/// `[mm:ss] Speaker N: text` once the meeting actually has 2+ speakers.
public enum MeetingTranscript {
    public static func stamp(_ seconds: Int) -> String {
        String(format: "[%d:%02d]", max(0, seconds) / 60, max(0, seconds) % 60)
    }

    /// Distinct speaker ids → stable 1-based ordinals by first appearance —
    /// "Speaker 1" is whoever spoke first. Empty under 2 speakers: a solo
    /// recording gets no labels at all.
    public static func speakerOrdinals(_ speakers: [Int?]) -> [Int: Int] {
        var order: [Int] = []
        var seen = Set<Int>()
        for s in speakers.compactMap({ $0 }) where !seen.contains(s) {
            seen.insert(s); order.append(s)
        }
        guard order.count > 1 else { return [:] }
        return Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0 + 1) })
    }

    /// Display ordinal for one stored marker (`Speaker N:` → N), plus the
    /// line text with the marker stripped.
    public static func speakerLabel(in text: String) -> (ordinal: Int, text: String)? {
        guard text.hasPrefix("Speaker ") else { return nil }
        let rest = text.dropFirst("Speaker ".count)
        guard let colon = rest.firstIndex(of: ":") else { return nil }
        let digits = rest[..<colon]
        guard !digits.isEmpty, digits.allSatisfy(\.isNumber), let n = Int(digits) else { return nil }
        return (n, String(text[text.index(after: colon)...])
            .trimmingCharacters(in: .whitespaces))
    }

    public static func render(_ segments: [MeetingSegment]) -> String {
        let ordinals = speakerOrdinals(segments.map(\.speaker))
        return segments.map { seg in
            let label = seg.speaker.flatMap { ordinals[$0] }
                .map { " Speaker \($0):" } ?? ""
            return "\(stamp(seg.seconds))\(label) \(seg.text)"
        }.joined(separator: "\n")
    }

    /// `[mm:ss]` lines back into segments — the inverse of `render`.
    /// `Speaker N:` markers come back out as `speaker` ids (dense, 1-based).
    public static func segments(from rawText: String) -> [MeetingSegment] {
        rawText.split(separator: "\n").compactMap {
            guard let parsed = MeetingRetrieval.parseLine(String($0)) else { return nil }
            let marked = speakerLabel(in: parsed.text)
            return MeetingSegment(seconds: parsed.seconds,
                                  text: marked?.text ?? parsed.text,
                                  speaker: marked?.ordinal)
        }
    }

    /// Existing transcript + newly transcribed segments, timestamp-sorted —
    /// recovered audio lands in meeting order without duplicating lines.
    public static func merged(rawText: String,
                              with new: [MeetingSegment]) -> [MeetingSegment] {
        (segments(from: rawText) + new).sorted { $0.seconds < $1.seconds }
    }

    /// Fraction of `range` covered by transcript segments — only `seconds`
    /// is stored, so each line's duration is inferred from its word count
    /// (~160 wpm speech). ≥0.85 means the live stream already covered the
    /// span and a deferred pass is gap-fill rather than real transcription.
    public static func coverage(of rawText: String, in range: Range<Int>) -> Double {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        let covered = coverageIntervals(
            segments(from: rawText)
                .filter { $0.seconds >= range.lowerBound && $0.seconds < range.upperBound })
            .reduce(0) { $0 + ($1.upperBound - $1.lowerBound) }
        return Double(covered) / Double(span)
    }

    /// Seconds from the last segment's estimated end to `end` — the tail
    /// the stream never had time to finalize before stop. Word-count
    /// durations underestimate real speech (pauses), so a small tail is
    /// stream lag, not missing content.
    public static func uncoveredTail(of rawText: String, end: Int) -> Int {
        guard let last = coverageIntervals(segments(from: rawText)).last else { return end }
        return max(0, end - last.upperBound)
    }

    /// Longest stretch with no transcript coverage — head, interior gaps
    /// between segments, and the tail — minus `slack` seconds forgiven as
    /// natural pauses or stop-time stream lag. Threshold the opt-in
    /// re-transcribe prompt on this so a dropped tail never prompts.
    public static func longestUncoveredGap(of rawText: String, end: Int,
                                           slack: Int = 30) -> Int {
        var longest = 0, prevEnd = 0
        for iv in coverageIntervals(segments(from: rawText)) {
            longest = max(longest, iv.lowerBound - prevEnd)
            prevEnd = iv.upperBound
        }
        longest = max(longest, end - prevEnd)
        return max(0, longest - slack)
    }

    /// Estimated [start, end) coverage per segment.
    public static func coverageIntervals(_ segments: [MeetingSegment]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        for s in segments.sorted(by: { $0.seconds < $1.seconds }) {
            let words = s.text.split { $0 == " " || $0 == "\n" }.count
            let dur = min(90, max(2, Int((Double(words) / 2.7).rounded(.up))))
            let iv = s.seconds..<(s.seconds + dur)
            if let last = out.last, last.upperBound >= iv.lowerBound {
                out[out.count - 1] = last.lowerBound..<max(last.upperBound, iv.upperBound)
            } else { out.append(iv) }
        }
        return out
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
        timedUtterances(from: words, offsetSeconds: offsetSeconds).map(\.segment)
    }

    public static func timedUtterances(from words: [TimedWord],
                                       offsetSeconds: TimeInterval = 0) -> [LiveMeetingTranscript.Utterance] {
        var out: [LiveMeetingTranscript.Utterance] = []
        var text = ""
        var start = 0.0
        var prevEnd: TimeInterval?
        func appendUtterance() {
            let begins = offsetSeconds + start
            out.append(.init(segment: MeetingSegment(seconds: Int(begins), text: text),
                             start: begins, end: prevEnd.map { offsetSeconds + $0 }))
        }
        for w in words {
            let piece = w.text.trimmingCharacters(in: .whitespaces)
            if piece.isEmpty { continue }
            let gapBreak = prevEnd.map { w.timestamp - $0 >= pauseGap } ?? false
            let punctBreak = text.last.map(sentenceTerminators.contains) ?? false
            if gapBreak || punctBreak {
                appendUtterance()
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
        if !text.isEmpty { appendUtterance() }
        return out
    }
}

public struct MeetingInactivity {
    public enum Decision: Equatable {
        case keepRecording, confirm, stop
    }

    private let silenceLimit: TimeInterval
    private let responseWindow: TimeInterval
    private var lastActivity: TimeInterval?
    private var promptedAt: TimeInterval?

    public init(silenceLimit: TimeInterval = 20 * 60, responseWindow: TimeInterval = 60) {
        self.silenceLimit = silenceLimit
        self.responseWindow = responseWindow
    }

    public mutating func recordActivity(at now: TimeInterval) {
        lastActivity = now
        promptedAt = nil
    }

    public mutating func update(at now: TimeInterval, elapsed: TimeInterval,
                                maxLength: TimeInterval) -> Decision {
        if elapsed >= maxLength { return .stop }
        if let promptedAt {
            return now - promptedAt >= responseWindow ? .stop : .keepRecording
        }
        if let lastActivity, now - lastActivity >= silenceLimit {
            promptedAt = now
            return .confirm
        }
        return .keepRecording
    }
}

public enum MeetingSpeechLanguage: String, CaseIterable, Sendable {
    case automatic
    case vietnamese = "vi"
    case english = "en"

    public var cloudLanguage: String? { self == .automatic ? nil : rawValue }

    public var deepgramParameters: [URLQueryItem] {
        [URLQueryItem(name: "language", value: cloudLanguage ?? "multi")] +
            (self == .automatic ? ["vi", "en"].map { URLQueryItem(name: "language_hint", value: $0) } : [])
    }

    /// Soniox realtime `language_hints` — sent with `language_hints_strict`
    /// so recognition is restricted to these languages (unlike Deepgram's
    /// bias-only hints, which can still flip to an unrelated language).
    public var sonioxLanguageHints: [String] {
        switch self {
        case .automatic: ["vi", "en"]
        case .vietnamese: ["vi"]
        case .english: ["en"]
        }
    }

    public func appleLocale(fallback: Locale) -> Locale {
        switch self {
        case .automatic: fallback
        case .vietnamese: Locale(identifier: "vi-VN")
        case .english:
            fallback.language.languageCode?.identifier == "en" ? fallback : Locale(identifier: "en-US")
        }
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

public enum MeetingNotesRefinement: String, CaseIterable, Sendable {
    case grammar, bullets, todos, reminders, translate

    public static let maxInputLength = 4_000

    public struct Result: Codable, Sendable {
        public let text: String
        public let reminders: [MeetingActionItem]

        public init(text: String, reminders: [MeetingActionItem]) {
            self.text = text
            self.reminders = reminders
        }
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

public enum MeetingSummaryEvent: Sendable, Equatable {
    case delta(String)
    case done(MeetingSummaryResult)
    case error(code: String)
}

public enum MeetingSummaryPreview {
    public static func render(_ text: String, email: Bool = false) -> MeetingSummaryResult {
        var subject: String?
        var sections: [MeetingSummaryResult.Section] = []
        var heading: String?
        var paragraph: [String] = []
        var bullets: [String] = []
        func flush(includeHeading: Bool = false) {
            guard !paragraph.isEmpty || !bullets.isEmpty || (includeHeading && heading != nil) else { return }
            sections.append(.init(heading: heading,
                                  paragraph: paragraph.isEmpty ? nil : paragraph.joined(separator: " "),
                                  bullets: bullets.isEmpty ? nil : bullets))
            heading = nil
            paragraph.removeAll(keepingCapacity: true)
            bullets.removeAll(keepingCapacity: true)
        }
        let lines = text.components(separatedBy: .newlines)
        for (index, raw) in lines.enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line == "<<<META>>>" { break }
            if line.isEmpty { flush(); continue }
            if index == lines.count - 1,
               ["## ", "- ", "• ", "* ", "<<<META>>>", email ? "SUBJECT:" : ""].contains(where: { $0.hasPrefix(line) }) {
                break
            }
            if line.hasPrefix("SUBJECT:") {
                let value = line.dropFirst("SUBJECT:".count).trimmingCharacters(in: .whitespaces)
                if email && !value.isEmpty { subject = subject ?? value }
            } else if line.hasPrefix("## ") {
                flush()
                heading = String(line.dropFirst(3))
            } else if line.hasPrefix("- ") || line.hasPrefix("• ") || line.hasPrefix("* ") {
                if !paragraph.isEmpty { flush() }
                bullets.append(String(line.dropFirst(2)))
            } else {
                if !bullets.isEmpty { flush() }
                paragraph.append(line)
            }
        }
        flush(includeHeading: true)
        return MeetingSummaryResult(title: nil, emailSubject: subject, sections: sections, actionItems: [], decisions: [])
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

/// Shared meeting constants + the /v1/meeting/ask payload shapes.
public enum MeetingItem {
    /// Summary text when a recording captured no speech — settled, never
    /// leaves the item on the "Palmy is reading this…" row.
    public static let noSpeechSummary = "No speech recorded"

    /// Hidden field keys used by the meeting features.
    public static let askSuggestionsKey = "ask.suggestions"
    public static let askSavedKey = "ask.saved"
    public static let speechLanguageKey = "stt.language"
    public static let editedTitleKey = "meeting.editedTitle"
    /// "1" while untranscribed segment files still wait in pending-audio —
    /// blocks the no-speech settle, the orphan requeue and extract jobs.
    public static let transcriptionPendingKey = "transcription.pending"
    /// Same work as `transcription.pending` but non-blocking: the live
    /// transcript already covered the take (≥85%), so the summary may run
    /// immediately while the DeferredTranscriber backfills the tail gap.
    public static let transcriptionGapfillKey = "transcription.gapfill"
    /// The live stream dropped mid-meeting — the summary already ran on
    /// the partial transcript, and the detail screen offers an opt-in
    /// audio re-transcribe to fill the gaps. Non-blocking, never
    /// auto-transcribed.
    public static let transcriptionIncompleteKey = "transcription.incomplete"

    public static func hasTranscriptionPending(_ fields: [ExtractedField]) -> Bool {
        // Marker presence = pending. Values are "<attempts>:<reason>" now
        // ("1:offline"), so value equality would miss tagged markers.
        fields.contains { $0.key == transcriptionPendingKey }
    }

    /// Suggested ask chips stored by the meeting extract.
    public static func askSuggestions(from fields: [ExtractedField]) -> [String] {
        guard let raw = fields.first(where: { $0.key == askSuggestionsKey })?.value,
              let data = raw.data(using: .utf8),
              let list = try? JSONDecoder().decode([String].self, from: data)
        else { return [] }
        return list
    }

    /// "Save to notes" Q&As persisted on the meeting.
    public static func savedAnswers(from fields: [ExtractedField]) -> [MeetingSavedAnswer] {
        guard let raw = fields.first(where: { $0.key == askSavedKey })?.value,
              let data = raw.data(using: .utf8),
              let list = try? JSONDecoder().decode([MeetingSavedAnswer].self, from: data)
        else { return [] }
        return list
    }

    public static func savedAnswersJSON(_ answers: [MeetingSavedAnswer]) -> String {
        guard let data = try? JSONEncoder().encode(answers) else { return "[]" }
        return String(data: data, encoding: .utf8) ?? "[]"
    }
}

/// Reply of `POST /v1/stt/async/status` while a deferred segment file is
/// transcribed in the cloud.
public enum SttAsyncStatus: Sendable, Equatable {
    /// "queued" or "processing" — keep polling.
    case running
    /// Utterances relative to the start of that segment file.
    case done([MeetingSegment])
    case error
}

/// One transcript window sent to /v1/meeting/ask.
public struct MeetingAskWindow: Codable, Sendable, Equatable {
    public var meetingId: String?
    /// Start offset in seconds (the first utterance's [mm:ss]).
    public var start: Int
    public var text: String

    public init(meetingId: String? = nil, start: Int, text: String) {
        self.meetingId = meetingId; self.start = start; self.text = text
    }
}

/// One previous Q&A turn (in-memory only, last ≤4 are sent).
public struct MeetingAskTurn: Codable, Sendable, Equatable {
    public var q: String
    public var a: String
    public init(q: String, a: String) { self.q = q; self.a = a }
}

/// Response of POST /v1/meeting/ask.
/// Events from the streaming `/v1/meeting/ask` SSE endpoint.
public enum MeetingAskEvent: Sendable, Equatable {
    /// Answer text delta — append to the live bubble.
    case delta(String)
    /// Final validated payload (same shape as the JSON endpoint).
    case done(MeetingAskResult)
    /// Server-side failure (`upstream_timeout`, `invalid_model_output`, …).
    case error(code: String)
}

public struct MeetingAskResult: Sendable, Equatable {
    public struct Citation: Sendable, Equatable, Codable {
        public var meetingId: String?
        /// Window start in seconds — nil for a whole-meeting metadata citation.
        public var start: Int?
        public var quote: String
        public init(meetingId: String? = nil, start: Int? = nil, quote: String = "") {
            self.meetingId = meetingId; self.start = start; self.quote = quote
        }
    }
    public struct Email: Sendable, Equatable {
        public var subject: String
        public var body: String
        public init(subject: String, body: String) {
            self.subject = subject; self.body = body
        }
    }
    public var answer: String
    public var citations: [Citation]
    public var followups: [String]
    public var actionItems: [MeetingActionItem]?
    public var email: Email?
    public var offTopic: Bool
    /// Answered by the on-device fallback (offline / backend error).
    public var degraded: Bool

    public init(answer: String, citations: [Citation] = [], followups: [String] = [],
                actionItems: [MeetingActionItem]? = nil, email: Email? = nil,
                offTopic: Bool = false, degraded: Bool = false) {
        self.answer = answer; self.citations = citations
        self.followups = followups; self.actionItems = actionItems
        self.email = email; self.offTopic = offTopic
        self.degraded = degraded
    }
}

/// One entry in the `meetings` catalog sent with /v1/meeting/ask — lets the
/// model answer metadata questions (dates, counts, longest) without a
/// transcript window.
public struct MeetingCatalogEntry: Codable, Sendable, Equatable {
    public var meetingId: String
    public var title: String
    /// ISO 8601 with offset — the meeting's createdAt.
    public var date: String
    public var durationSeconds: Int?
    /// First summary line, ≤160 chars.
    public var summary: String?

    public init(meetingId: String, title: String, date: String,
                durationSeconds: Int? = nil, summary: String? = nil) {
        self.meetingId = meetingId; self.title = title; self.date = date
        self.durationSeconds = durationSeconds; self.summary = summary
    }
}

public enum MeetingCatalog {
    /// Newest-first catalog for one scope. `items` should already be sorted
    /// (meetingItems() is createdAt-desc) — ordering is preserved.
    public static func build(items: [Item],
                             fieldsByItem: [UUID: [ExtractedField]] = [:])
        -> [MeetingCatalogEntry] {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withTimeZone]
        fmt.timeZone = .current
        return items.filter { $0.deletedAt == nil }.map { item in
            let duration = fieldsByItem[item.id]?
                .first { $0.key == "durationSeconds" }
                .flatMap { Int($0.value) }
            var summary = item.summary
                .split(separator: "\n").first.map(String.init) ?? ""
            if summary.count > 160 { summary = String(summary.prefix(160)) }
            return MeetingCatalogEntry(
                meetingId: item.id.uuidString, title: item.title,
                date: fmt.string(from: item.createdAt),
                durationSeconds: duration,
                summary: summary.isEmpty ? nil : summary)
        }
    }
}

/// One entry in the hidden `ask.saved` field — a Q&A the user kept.
public struct MeetingSavedAnswer: Codable, Sendable, Equatable {
    public var q: String
    public var a: String
    public var citations: [MeetingAskResult.Citation]
    /// Unix seconds.
    public var savedAt: TimeInterval

    public init(q: String, a: String, citations: [MeetingAskResult.Citation],
                savedAt: TimeInterval) {
        self.q = q; self.a = a; self.citations = citations; self.savedAt = savedAt
    }
}

/// Cross-meeting retrieval: split a timestamped transcript into windows of
/// `size` utterances, each window keeping the first utterance's start.
public enum MeetingRetrieval {
    /// All transcript windows of one meeting (4–6 utterances each).
    public static func windows(from rawText: String, size: Int = 5)
        -> [(start: Int, text: String)] {
        var utterances: [(seconds: Int, text: String)] = []
        for line in rawText.split(separator: "\n") {
            let s = String(line)
            guard let (sec, text) = parseLine(s), !text.isEmpty else { continue }
            utterances.append((sec, text))
        }
        var out: [(start: Int, text: String)] = []
        var i = 0
        while i < utterances.count {
            let end = min(i + size, utterances.count)
            let chunk = utterances[i..<end]
            out.append((start: chunk[chunk.startIndex].seconds,
                        text: chunk.map { "\(MeetingTranscript.stamp($0.seconds)) \($0.text)" }
                            .joined(separator: "\n")))
            i = end
        }
        return out
    }

    /// "[mm:ss] text" → (seconds, text); nil for non-timestamped lines.
    public static func parseLine(_ line: String) -> (seconds: Int, text: String)? {
        guard line.hasPrefix("["),
              let close = line.firstIndex(of: "]") else { return nil }
        let stamp = String(line[line.index(after: line.startIndex)..<close])
        let parts = stamp.split(separator: ":")
        guard parts.count == 2,
              let m = Int(parts[0]), let s = Int(parts[1]) else { return nil }
        return (m * 60 + s,
                String(line[line.index(after: close)...])
                    .trimmingCharacters(in: .whitespaces))
    }

    /// Folded-token overlap between a window and the query — the offline /
    /// embed-failure rank. Pure so tests can pin the ordering.
    public static func keywordScore(window: String, query: String) -> Double {
        let q = tokens(query)
        guard !q.isEmpty else { return 0 }
        let w = Set(tokens(window))
        var hits = 0.0
        for t in q {
            if w.contains(t) { hits += 1 }
            else if w.contains(where: { $0.hasPrefix(t) || t.hasPrefix($0) }) {
                hits += 0.5
            }
        }
        return hits / Double(q.count)
    }

    private static func tokens(_ s: String) -> [String] {
        SearchIndex.foldSearchText(s)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 }
    }

    /// Rank `candidates` (meeting-scored windows) by keyword overlap, take
    /// the top `maxWindows` within `charCap`, keep chronological order per
    /// meeting for the model.
    public static func topWindows(_ candidates: [(meetingId: UUID, start: Int, text: String)],
                                  query: String, maxWindows: Int = 10,
                                  charCap: Int = 12_000)
        -> [(meetingId: UUID, start: Int, text: String)] {
        let scored = candidates
            .map { ($0, keywordScore(window: $0.text, query: query)) }
            .sorted { $0.1 > $1.1 }
        var picked: [(meetingId: UUID, start: Int, text: String)] = []
        var chars = 0
        for (w, score) in scored where score > 0 {
            if picked.count >= maxWindows || chars + w.text.count > charCap { break }
            picked.append(w)
            chars += w.text.count
        }
        // Generic questions ("what was this about?") share no words with
        // the transcript — fill the remaining budget with windows in their
        // original (chronological / meeting-list) order so the model always
        // gets context instead of an empty request.
        if picked.count < maxWindows {
            var taken = Set(picked.map { "\($0.meetingId)\($0.start)" })
            for w in candidates where !taken.contains("\(w.meetingId)\(w.start)") {
                if picked.count >= maxWindows || chars + w.text.count > charCap { break }
                picked.append(w)
                taken.insert("\(w.meetingId)\(w.start)")
                chars += w.text.count
            }
        }
        // Stable presentation: group by meeting, chronological inside.
        return picked.sorted {
            $0.meetingId.uuidString == $1.meetingId.uuidString
                ? $0.start < $1.start
                : $0.meetingId.uuidString < $1.meetingId.uuidString
        }
    }
}
