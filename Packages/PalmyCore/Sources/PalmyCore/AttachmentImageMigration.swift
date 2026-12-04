import Foundation
import GRDB

/// One-time background migration:
/// - Rewrites `localPath`/`thumbnailPath` from absolute paths (which die when
///   the data-container UUID changes) to paths relative to filesDir.
/// - Compresses image attachments over 600 KB or missing a thumbnail, in
///   place, plus a `<name>-thumb.jpg` sibling; a leftover thumb under a
///   different name is removed.
/// PDFs are never re-encoded. Idempotent and flag-guarded — a crash mid-pass
/// just re-runs the remaining rows on next launch.
public enum AttachmentImageMigration {
    public static let flagKey = "palmy.imageMigrationV3"
    /// Above this size an image is recompressed even if a thumbnail exists.
    public static let recompressOverBytes = 600 * 1024

    /// Returns the number of attachment rows changed. `defaults` is injectable
    /// for tests (nil → no flag written, always runs).
    @discardableResult
    public static func run(db: PalmyDatabase, filesDir: URL,
                           now: @Sendable () -> Date = Date.init,
                           defaults: UserDefaults? = .standard) async -> Int {
        if let defaults, defaults.bool(forKey: flagKey) { return 0 }
        let all = (try? await db.queue.read { d in
            try Attachment.filter(Column("deletedAt") == nil).fetchAll(d)
        }) ?? []
        var migrated = 0
        for a in all {
            var copy = a
            var dirty = false

            let url = Attachment.resolveURL(a.localPath, filesDir: filesDir)
            let rel = Attachment.relativize(url, filesDir: filesDir)
            if rel != a.localPath {
                copy.localPath = rel
                dirty = true
            }
            if let tp = a.thumbnailPath {
                let thumbRel = Attachment.relativize(
                    Attachment.resolveURL(tp, filesDir: filesDir),
                    filesDir: filesDir)
                if thumbRel != tp {
                    copy.thumbnailPath = thumbRel
                    dirty = true
                }
            }

            if a.mime.hasPrefix("image/"),
               copy.byteSize > recompressOverBytes || copy.thumbnailPath == nil,
               let data = try? Data(contentsOf: url),
               let prepared = ImageCompressor.prepare(data) {
                do {
                    try prepared.stored.write(to: url)
                    let thumbURL = url.deletingLastPathComponent()
                        .appendingPathComponent(
                            "\(url.deletingPathExtension().lastPathComponent)-thumb.jpg")
                    // Drop a stale thumb stored under a different name.
                    if let old = a.thumbnailPath {
                        let oldURL = Attachment.resolveURL(old, filesDir: filesDir)
                        if oldURL.path != thumbURL.path {
                            try? FileManager.default.removeItem(at: oldURL)
                        }
                    }
                    try prepared.thumbnail.write(to: thumbURL)
                    copy.mime = "image/jpeg"
                    copy.byteSize = prepared.stored.count
                    copy.sha256 = CaptureService.sha256Hex(prepared.stored)
                    copy.thumbnailPath = Attachment.relativize(thumbURL, filesDir: filesDir)
                    copy.updatedAt = now()
                    dirty = true
                } catch {
                    continue
                }
            }

            if dirty {
                let snapshot = copy
                try? await db.queue.write { d in try snapshot.update(d) }
                migrated += 1
            }
        }
        defaults?.set(true, forKey: flagKey)
        return migrated
    }
}
