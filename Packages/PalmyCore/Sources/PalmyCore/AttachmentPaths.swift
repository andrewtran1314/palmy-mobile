import Foundation

/// Attachment paths are stored relative to filesDir — usually
/// `"<itemId>/<name>"`. Absolute paths in old rows break whenever the data
/// container UUID changes (reinstall, restore), so reads re-anchor them under
/// the current filesDir and the migration rewrites them relative.
public extension Attachment {
    /// Where a stored path lives on disk. Relative paths resolve under
    /// filesDir; legacy absolute paths try `<filesDir>/<parent>/<name>` then
    /// `<filesDir>/<name>` and default to the canonical nested location.
    static func resolveURL(_ stored: String, filesDir: URL) -> URL {
        guard stored.hasPrefix("/") else {
            return filesDir.appendingPathComponent(stored)
        }
        let storedURL = URL(fileURLWithPath: stored)
        let name = storedURL.lastPathComponent
        let parent = storedURL.deletingLastPathComponent().lastPathComponent
        let nested = filesDir.appendingPathComponent(parent)
            .appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: nested.path) { return nested }
        let flat = filesDir.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: flat.path) { return flat }
        return nested
    }

    /// The relative form to persist for a file under filesDir.
    static func relativePath(itemId: UUID, name: String) -> String {
        "\(itemId.uuidString)/\(name)"
    }

    /// Relative path for a file already on disk, best-effort when the file is
    /// not under filesDir (falls back to `<parent>/<name>`).
    static func relativize(_ url: URL, filesDir: URL) -> String {
        let base = filesDir.standardizedFileURL.path
        let full = url.standardizedFileURL.path
        if full.hasPrefix(base + "/") {
            return String(full.dropFirst(base.count + 1))
        }
        let name = url.lastPathComponent
        let parent = url.deletingLastPathComponent().lastPathComponent
        return parent.isEmpty ? name : "\(parent)/\(name)"
    }

    /// Resolved on-disk URL for `localPath`.
    func fileURL(filesDir: URL) -> URL {
        Self.resolveURL(localPath, filesDir: filesDir)
    }

    /// Resolved on-disk URL for `thumbnailPath`, if set.
    func thumbURL(filesDir: URL) -> URL? {
        thumbnailPath.map { Self.resolveURL($0, filesDir: filesDir) }
    }
}
