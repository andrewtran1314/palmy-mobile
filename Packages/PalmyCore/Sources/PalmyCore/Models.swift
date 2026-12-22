import Foundation
import GRDB

public enum ItemSource: String, Codable, Sendable {
    case camera, photo, paste, text, share, email, voice, meeting

    public var isPlainNoteSource: Bool { self == .text || self == .voice || self == .paste }
}

public enum ItemKind: String, Codable, Sendable {
    case bill, receipt, travel, document, note, meeting, photo, other
}

public enum ItemStatus: String, Codable, Sendable {
    case captured, processing, ready
    case needsReview = "needs_review"
    case failed
}

public enum FieldValueType: String, Codable, Sendable {
    case text, money, date, dateTime
}

public enum FieldOrigin: String, Codable, Sendable {
    case ai, user
}

public enum ReminderOrigin: String, Codable, Sendable {
    case user, suggested
}

public enum ReminderState: String, Codable, Sendable {
    case suggested, scheduled, fired, done, dismissed
}

public enum AIJobType: String, Codable, Sendable {
    case extract, extractBackfill, parseQuery
}

public enum AIJobState: String, Codable, Sendable {
    case queued, running, done, failed
}

public struct Item: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable, Identifiable {
    public static let databaseTableName = "item"

    public var id: UUID
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
    public var deviceId: String
    public var source: ItemSource
    public var kind: ItemKind
    public var title: String
    public var summary: String
    public var rawText: String
    public var language: String?
    public var status: ItemStatus
    public var contentHash: String?
    public var duplicateOf: UUID?

    public func isPlainNote(hasAttachments: Bool) -> Bool {
        !hasAttachments && (source.isPlainNoteSource || source == .share)
    }

    public func usesNoteLayout(hasAttachments: Bool) -> Bool {
        kind == .note || isPlainNote(hasAttachments: hasAttachments)
    }

    public init(id: UUID, createdAt: Date, updatedAt: Date, deletedAt: Date?, deviceId: String,
                source: ItemSource, kind: ItemKind, title: String, summary: String,
                rawText: String, language: String?, status: ItemStatus,
                contentHash: String?, duplicateOf: UUID?) {
        self.id = id
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.deviceId = deviceId
        self.source = source
        self.kind = kind
        self.title = title
        self.summary = summary
        self.rawText = rawText
        self.language = language
        self.status = status
        self.contentHash = contentHash
        self.duplicateOf = duplicateOf
    }
}

public struct Attachment: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable, Identifiable {
    public static let databaseTableName = "attachment"

    public var id: UUID
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
    public var deviceId: String
    public var itemId: UUID
    public var localPath: String
    public var mime: String
    public var byteSize: Int
    public var sha256: String
    public var pageIndex: Int
    public var thumbnailPath: String?
    public var remoteKey: String?

    public init(id: UUID, createdAt: Date, updatedAt: Date, deletedAt: Date?, deviceId: String,
                itemId: UUID, localPath: String, mime: String, byteSize: Int, sha256: String,
                pageIndex: Int, thumbnailPath: String?, remoteKey: String?) {
        self.id = id
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.deviceId = deviceId
        self.itemId = itemId
        self.localPath = localPath
        self.mime = mime
        self.byteSize = byteSize
        self.sha256 = sha256
        self.pageIndex = pageIndex
        self.thumbnailPath = thumbnailPath
        self.remoteKey = remoteKey
    }
}

public struct ExtractedField: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    public static let databaseTableName = "extractedField"

    public var id: UUID
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
    public var deviceId: String
    public var itemId: UUID
    public var key: String
    public var value: String
    public var valueType: FieldValueType
    public var confidence: Double
    public var origin: FieldOrigin

    public init(id: UUID, createdAt: Date, updatedAt: Date, deletedAt: Date?, deviceId: String,
                itemId: UUID, key: String, value: String, valueType: FieldValueType,
                confidence: Double, origin: FieldOrigin) {
        self.id = id
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.deviceId = deviceId
        self.itemId = itemId
        self.key = key
        self.value = value
        self.valueType = valueType
        self.confidence = confidence
        self.origin = origin
    }
}

public struct Reminder: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable, Identifiable {
    public static let databaseTableName = "reminder"

    public var id: UUID
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
    public var deviceId: String
    public var itemId: UUID?
    public var title: String
    public var anchorFieldKey: String?
    public var offsetSeconds: Int?
    public var fireAt: Date?
    public var timeZoneId: String
    public var origin: ReminderOrigin
    public var state: ReminderState
    public var notificationId: String?

    public init(id: UUID, createdAt: Date, updatedAt: Date, deletedAt: Date?, deviceId: String,
                itemId: UUID?, title: String, anchorFieldKey: String?, offsetSeconds: Int?,
                fireAt: Date?, timeZoneId: String, origin: ReminderOrigin,
                state: ReminderState, notificationId: String?) {
        self.id = id
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.deviceId = deviceId
        self.itemId = itemId
        self.title = title
        self.anchorFieldKey = anchorFieldKey
        self.offsetSeconds = offsetSeconds
        self.fireAt = fireAt
        self.timeZoneId = timeZoneId
        self.origin = origin
        self.state = state
        self.notificationId = notificationId
    }
}

public struct AIJob: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    public static let databaseTableName = "aiJob"

    public var id: UUID
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
    public var deviceId: String
    public var itemId: UUID
    public var type: AIJobType
    public var state: AIJobState
    public var attempts: Int
    public var lastError: String?
    public var nextAttemptAt: Date

    public init(id: UUID, createdAt: Date, updatedAt: Date, deletedAt: Date?, deviceId: String,
                itemId: UUID, type: AIJobType, state: AIJobState, attempts: Int,
                lastError: String?, nextAttemptAt: Date) {
        self.id = id
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.deviceId = deviceId
        self.itemId = itemId
        self.type = type
        self.state = state
        self.attempts = attempts
        self.lastError = lastError
        self.nextAttemptAt = nextAttemptAt
    }
}

public struct ExtractionRun: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    public static let databaseTableName = "extractionRun"

    public var id: UUID
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
    public var deviceId: String
    public var itemId: UUID
    public var model: String
    public var schemaVersion: Int
    public var tokensIn: Int
    public var tokensOut: Int
    public var costEstimate: Double

    public init(id: UUID, createdAt: Date, updatedAt: Date, deletedAt: Date?, deviceId: String,
                itemId: UUID, model: String, schemaVersion: Int, tokensIn: Int,
                tokensOut: Int, costEstimate: Double) {
        self.id = id
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.deviceId = deviceId
        self.itemId = itemId
        self.model = model
        self.schemaVersion = schemaVersion
        self.tokensIn = tokensIn
        self.tokensOut = tokensOut
        self.costEstimate = costEstimate
    }
}

public struct Tag: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable, Identifiable {
    public static let databaseTableName = "tag"

    public var id: UUID
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
    public var deviceId: String
    public var name: String

    public init(id: UUID, createdAt: Date, updatedAt: Date, deletedAt: Date?, deviceId: String,
                name: String) {
        self.id = id
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.deviceId = deviceId
        self.name = name
    }
}

public struct ItemTag: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    public static let databaseTableName = "itemTag"

    public var id: UUID
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
    public var deviceId: String
    public var itemId: UUID
    public var tagId: UUID
    public var origin: FieldOrigin

    public init(id: UUID, createdAt: Date, updatedAt: Date, deletedAt: Date?, deviceId: String,
                itemId: UUID, tagId: UUID, origin: FieldOrigin = .user) {
        self.id = id
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.deviceId = deviceId
        self.itemId = itemId
        self.tagId = tagId
        self.origin = origin
    }
}

/// One bge-m3 embedding for an item — "summary" or a rawText chunk.
/// `vec` is a little-endian float16 blob (`dim` entries, 2 bytes each).
public struct ItemVector: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    public static let databaseTableName = "itemVector"

    public var id: UUID
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
    public var deviceId: String
    public var itemId: UUID
    public var idx: Int
    public var kind: String
    public var model: String
    public var dim: Int
    public var vec: Data

    public init(id: UUID, createdAt: Date, updatedAt: Date, deletedAt: Date?, deviceId: String,
                itemId: UUID, idx: Int, kind: String, model: String, vec: Data) {
        self.id = id
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.deviceId = deviceId
        self.itemId = itemId
        self.idx = idx
        self.kind = kind
        self.model = model
        self.vec = vec
        self.dim = vec.count / 2
    }

    /// float32 array decoded from the float16 blob.
    public func floats() -> [Float] {
        vec.withUnsafeBytes { raw in
            let u16 = raw.bindMemory(to: UInt16.self)
            return u16.map { Float(Float16(bitPattern: $0)) }
        }
    }

    /// float16 blob from float32/float64 values.
    public static func pack(_ values: some Sequence<Double>) -> Data {
        var bytes = Data()
        for v in values {
            var bits = Float16(v).bitPattern
            withUnsafeBytes(of: &bits) { bytes.append(contentsOf: $0) }
        }
        return bytes
    }
}

public enum SubscriptionCycle: String, Codable, Sendable {
    case week, month, year, custom
}

public enum SubscriptionStatus: String, Codable, Sendable {
    case active, cancelled
}

/// A recurring charge the user tracks (streaming, utilities, memberships).
/// Renewal math lives in SubscriptionLogic.
public struct Subscription: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable, Identifiable {
    public static let databaseTableName = "subscription"

    public var id: UUID
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
    public var deviceId: String
    public var name: String
    /// Decimal stored as text — exact, locale-free.
    public var amount: String
    public var currency: String
    public var cycle: SubscriptionCycle
    public var intervalCount: Int
    /// Day-of-month anchor for monthly cycles (clamped on short months).
    public var anchorDay: Int
    public var nextRenewal: Date
    public var trialEndsAt: Date?
    public var remindDaysBefore: Int
    public var remindHour: Int
    public var notes: String
    public var status: SubscriptionStatus
    public var itemId: UUID?

    public init(id: UUID, createdAt: Date, updatedAt: Date, deletedAt: Date?,
                deviceId: String, name: String, amount: String, currency: String,
                cycle: SubscriptionCycle, intervalCount: Int = 1, anchorDay: Int = 1,
                nextRenewal: Date, trialEndsAt: Date? = nil,
                remindDaysBefore: Int = 3, remindHour: Int = 9, notes: String = "",
                status: SubscriptionStatus = .active, itemId: UUID? = nil) {
        self.id = id
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.deviceId = deviceId
        self.name = name
        self.amount = amount
        self.currency = currency
        self.cycle = cycle
        self.intervalCount = intervalCount
        self.anchorDay = anchorDay
        self.nextRenewal = nextRenewal
        self.trialEndsAt = trialEndsAt
        self.remindDaysBefore = remindDaysBefore
        self.remindHour = remindHour
        self.notes = notes
        self.status = status
        self.itemId = itemId
    }
}
