import Foundation

/// Product-wide ceilings that both the share extension and the app need —
/// keep them in sync with the Worker's MAX_FILE_BYTES / MAX_STT_BYTES (25 MB).
public enum Limits {
    /// Max bytes for any single file — photos, PDFs, audio. Oversized drops
    /// are refused at the edge, never queued for cloud upload.
    public static let maxFileBytes = 25 * 1024 * 1024
}

/// One payload dropped into the App Group inbox by the share extension.
public struct InboxPayload: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case text, url, image, pdf, audio
    }
    public var id: UUID
    public var kind: Kind
    public var text: String?
    public var fileName: String?
    public var mime: String?
    /// Sender-side name (e.g. the Voice Memos recording name) — the
    /// stored file is UUID-named, so the manifest carries the label.
    public var originalName: String?

    public init(id: UUID, kind: Kind, text: String?, fileName: String?, mime: String?,
                originalName: String? = nil) {
        self.id = id
        self.kind = kind
        self.text = text
        self.fileName = fileName
        self.mime = mime
        self.originalName = originalName
    }
}

/// Drop box shared between the share extension and the app via the App Group
/// container. Each payload is a `<id>.json` manifest + optional `<id>` binary
/// file; the app ingests `pending()` then removes them.
public struct Inbox: Sendable {
    public let dir: URL

    /// App Group ID — from the host's Info.plist `PalmyAppGroup` so a
    /// PALMY_BUNDLE_PREFIX change needs no code edit.
    public static var defaultAppGroupId: String {
        Bundle.main.object(forInfoDictionaryKey: "PalmyAppGroup") as? String
            ?? "group.com.palmy.app"
    }

    /// Production: App Group container (app-support fallback when the group
    /// isn't available, e.g. unsigned simulator builds).
    public init(appGroupId: String = Inbox.defaultAppGroupId) {
        if let c = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: appGroupId) {
            dir = c.appendingPathComponent("inbox", isDirectory: true)
        } else {
            dir = FileManager.default
                .urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
                .appendingPathComponent("inbox", isDirectory: true)
        }
    }

    public init(dir: URL) { self.dir = dir }

    @discardableResult
    public func drop(text: String, kind: InboxPayload.Kind = .text) throws -> InboxPayload {
        try ensureDir()
        let payload = InboxPayload(id: UUID(), kind: kind, text: text,
                                   fileName: nil, mime: nil)
        try writeManifest(payload)
        return payload
    }

    @discardableResult
    public func drop(data: Data, mime: String, originalName: String? = nil) throws -> InboxPayload {
        try ensureDir()
        let id = UUID()
        let name = id.uuidString
        let kind: InboxPayload.Kind = mime == "application/pdf" ? .pdf
            : mime.hasPrefix("audio/") ? .audio : .image
        try data.write(to: dir.appendingPathComponent(name))
        let payload = InboxPayload(id: id, kind: kind, text: nil,
                                   fileName: name, mime: mime,
                                   originalName: originalName)
        try writeManifest(payload)
        return payload
    }

    /// All payloads waiting to be ingested, oldest first.
    public func pending() -> [InboxPayload] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else {
            return []
        }
        return names
            .filter { $0.hasSuffix(".json") }
            .sorted()
            .compactMap { name in
                guard let data = try? Data(contentsOf: dir.appendingPathComponent(name)) else {
                    return nil
                }
                return try? JSONDecoder().decode(InboxPayload.self, from: data)
            }
    }

    public func data(for payload: InboxPayload) -> Data? {
        guard let name = payload.fileName else { return nil }
        return try? Data(contentsOf: dir.appendingPathComponent(name))
    }

    public func remove(_ payload: InboxPayload) {
        try? FileManager.default.removeItem(
            at: dir.appendingPathComponent(payload.id.uuidString + ".json"))
        if let name = payload.fileName {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
    }

    public func clear() {
        try? FileManager.default.removeItem(at: dir)
    }

    private func ensureDir() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    private func writeManifest(_ payload: InboxPayload) throws {
        let data = try JSONEncoder().encode(payload)
        try data.write(to: dir.appendingPathComponent(payload.id.uuidString + ".json"))
    }
}
