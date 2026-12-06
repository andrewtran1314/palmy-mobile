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
