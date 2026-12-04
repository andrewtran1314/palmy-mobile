import Foundation
import GRDB

/// One-time background migration: existing image attachments over 600 KB, or
/// missing a thumbnail, are compressed in place (same localPath, JPEG bytes,
/// metadata stripped) and get a `<name>-thumb.jpg` sibling. PDFs are never
/// touched. Idempotent and flag-guarded — a crash mid-pass just re-runs the
/// remaining files on next launch.
///
/// localPath/thumbnailPath are stored as absolute paths, so they go stale
/// whenever the data-container UUID changes (reinstall, restore). The pass
/// re-resolves missing files under the current filesDir (`<filesDir>/<itemId>/
/// <name>`) and repairs the DB row — that's also what restores the images.
public enum AttachmentImageMigration {
    public static let flagKey = "palmy.imageMigrationV2"
    /// Above this size an image is recompressed even if a thumbnail exists.
    public static let recompressOverBytes = 600 * 1024

    /// Returns the number of attachments rewritten or repaired. `filesDir`
    /// enables stale-path healing; `defaults` is injectable for tests
    /// (nil → no flag written, always runs).
    @discardableResult
    public static func run(db: PalmyDatabase, filesDir: URL? = nil,
                           now: @Sendable () -> Date = Date.init,
                           defaults: UserDefaults? = .standard) async -> Int {
        if let defaults, defaults.bool(forKey: flagKey) { return 0 }
        let all = (try? await db.queue.read { d in
            try Attachment.filter(Column("deletedAt") == nil).fetchAll(d)
        }) ?? []
        var migrated = 0
        for a in all where a.mime.hasPrefix("image/") {
            var url = URL(fileURLWithPath: a.localPath)
            var copy = a
            var healed = false
            if !FileManager.default.fileExists(atPath: a.localPath), let filesDir {
                let dir = filesDir.appendingPathComponent(a.itemId.uuidString)
                let candidate = dir.appendingPathComponent(url.lastPathComponent)
                if FileManager.default.fileExists(atPath: candidate.path) {
                    url = candidate
                    copy.localPath = candidate.path
                    if let tp = a.thumbnailPath {
                        let tc = dir.appendingPathComponent(
                            URL(fileURLWithPath: tp).lastPathComponent)
                        copy.thumbnailPath =
                            FileManager.default.fileExists(atPath: tc.path) ? tc.path : nil
                    }
                    healed = true
                }
            }
            func persistHealed() async {
                guard healed else { return }
                let snapshot = copy
                try? await db.queue.write { d in try snapshot.update(d) }
                migrated += 1
            }
            let needsCompress = copy.byteSize > recompressOverBytes
                || copy.thumbnailPath == nil
            guard needsCompress else {
                await persistHealed()
                continue
            }
            guard let data = try? Data(contentsOf: url),
                  let prepared = ImageCompressor.prepare(data) else {
                // File unreadable: still persist a healed path if we found one.
                await persistHealed()
                continue
            }
            do {
                try prepared.stored.write(to: url)
                let thumbURL = url.deletingLastPathComponent()
                    .appendingPathComponent("\(url.deletingPathExtension().lastPathComponent)-thumb.jpg")
                try prepared.thumbnail.write(to: thumbURL)
                copy.mime = "image/jpeg"
                copy.byteSize = prepared.stored.count
                copy.sha256 = CaptureService.sha256Hex(prepared.stored)
                copy.thumbnailPath = thumbURL.path
                copy.updatedAt = now()
                let updated = copy
                try await db.queue.write { d in try updated.update(d) }
                migrated += 1
            } catch {
                continue
            }
        }
        defaults?.set(true, forKey: flagKey)
        return migrated
    }
}
