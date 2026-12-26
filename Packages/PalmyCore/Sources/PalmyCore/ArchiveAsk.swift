import Foundation

/// Digest shipped to POST /v1/ask — the client does retrieval; the model
/// only reads this catalog. All strings are clipped server-side.
public struct ArchiveAskItem: Sendable {
    public var id: UUID
    public var kind: String
    public var title: String
    /// Save time, ISO 8601.
    public var date: String
    public var fields: [String: String]
    public var snippet: String?

    public init(id: UUID, kind: String, title: String, date: String,
                fields: [String: String] = [:], snippet: String? = nil) {
        self.id = id; self.kind = kind; self.title = title; self.date = date
        self.fields = fields; self.snippet = snippet
    }
}

public struct ArchiveAskSubscription: Sendable {
    public var id: UUID
    public var itemId: UUID?
    public var name: String
    public var amount: String
    public var currency: String
    public var cycle: String
    public var intervalCount: Int
    public var nextRenewal: String
    public var status: String

    public init(id: UUID, itemId: UUID?, name: String, amount: String,
                currency: String, cycle: String, intervalCount: Int,
                nextRenewal: String, status: String) {
        self.id = id; self.itemId = itemId; self.name = name
        self.amount = amount; self.currency = currency; self.cycle = cycle
        self.intervalCount = intervalCount; self.nextRenewal = nextRenewal
        self.status = status
    }
}

public struct ArchiveAskReminder: Sendable {
    public var id: UUID
    public var itemId: UUID?
    public var title: String
    /// ISO 8601; nil for unscheduled.
    public var fireAt: String?
    public var state: String

    public init(id: UUID, itemId: UUID?, title: String, fireAt: String?, state: String) {
        self.id = id; self.itemId = itemId; self.title = title
        self.fireAt = fireAt; self.state = state
    }
}

public struct ArchiveAskDigest: Sendable {
    public var items: [ArchiveAskItem]
    public var subscriptions: [ArchiveAskSubscription]
    public var reminders: [ArchiveAskReminder]

    public init(items: [ArchiveAskItem], subscriptions: [ArchiveAskSubscription],
                reminders: [ArchiveAskReminder]) {
        self.items = items; self.subscriptions = subscriptions; self.reminders = reminders
    }
}

/// Response of POST /v1/ask.
public struct ArchiveAskResult: Sendable, Equatable {
    public var answer: String
    /// Cited entry ids — always `Item` ids (sub/reminder links resolve to
    /// their itemId on the client before reaching the model).
    public var itemIds: [UUID]
    public var followups: [String]
    public var offTopic: Bool

    public init(answer: String, itemIds: [UUID], followups: [String], offTopic: Bool) {
        self.answer = answer; self.itemIds = itemIds
        self.followups = followups; self.offTopic = offTopic
    }
}
