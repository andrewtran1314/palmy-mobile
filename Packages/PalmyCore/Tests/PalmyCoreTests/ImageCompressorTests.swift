import XCTest
import Foundation
import CoreGraphics
import ImageIO
import GRDB
@testable import PalmyCore

final class ImageCompressorTests: XCTestCase {

    // MARK: - helpers

    /// Solid-ish bitmap, generated without UIKit so tests run on macOS.
    static func makeImage(width: Int, height: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height,
                            bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.85, green: 0.4, blue: 0.15, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // Stripes keep JPEG sizes honest (a flat fill compresses to nothing).
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
        for i in stride(from: 0, to: max(width, height), by: 37) {
            ctx.fill(CGRect(x: i % max(width, 1), y: 0, width: 9, height: height))
        }
        return ctx.makeImage()!
    }

    static func jpeg(_ cg: CGImage, orientation: UInt32? = nil,
                     gps: Bool = false, quality: CGFloat = 0.9) -> Data {
        let out = NSMutableData()
        let dst = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil)!
        var opts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        if let orientation { opts[kCGImagePropertyOrientation] = orientation }
        if gps {
            opts[kCGImagePropertyGPSDictionary] = [
                kCGImagePropertyGPSLatitude: 21.03,
                kCGImagePropertyGPSLongitude: 105.85,
            ]
            opts[kCGImagePropertyExifDictionary] = [
                kCGImagePropertyExifDateTimeOriginal: "2026:12:05 09:00:00",
            ]
        }
        CGImageDestinationAddImage(dst, cg, opts as CFDictionary)
        CGImageDestinationFinalize(dst)
        return out as Data
    }

    static func png(_ cg: CGImage) -> Data {
        let out = NSMutableData()
        let dst = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dst, cg, nil)
        CGImageDestinationFinalize(dst)
        return out as Data
    }

    static func properties(_ data: Data) -> [CFString: Any]? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
    }

    // MARK: - prepare()

    func testLargeImageDownscalesTo2048AndShrinks() throws {
        let data = Self.jpeg(Self.makeImage(width: 4000, height: 3000))
        let prepared = try XCTUnwrap(ImageCompressor.prepare(data))
        XCTAssertEqual(max(prepared.pixelSize.width, prepared.pixelSize.height), 2048)
        XCTAssertLessThan(prepared.stored.count, data.count)
        let p = try XCTUnwrap(Self.properties(prepared.stored))
        XCTAssertEqual(p[kCGImagePropertyPixelWidth] as? Int, 2048)
        XCTAssertEqual(p[kCGImagePropertyPixelHeight] as? Int, 1536)
    }

    func testGPSAndExifAreStripped() throws {
        let data = Self.jpeg(Self.makeImage(width: 300, height: 200), gps: true)
        // sanity: the source does carry GPS
        XCTAssertNotNil(Self.properties(data)?[kCGImagePropertyGPSDictionary])
        let prepared = try XCTUnwrap(ImageCompressor.prepare(data))
        let p = try XCTUnwrap(Self.properties(prepared.stored))
        XCTAssertNil(p[kCGImagePropertyGPSDictionary], "GPS must be stripped")
        let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        // CGImageDestination rewrites pixel dims; the user's EXIF must be gone.
        XCTAssertNil(exif[kCGImagePropertyExifDateTimeOriginal], "EXIF data must be stripped")
        let t = try XCTUnwrap(Self.properties(prepared.thumbnail))
        XCTAssertNil(t[kCGImagePropertyGPSDictionary])
    }

    func testOrientationIsBakedIn() throws {
        // 4000×2000 tagged orientation 6 (right/rotate90) → 1024×2048 stored.
        let data = Self.jpeg(Self.makeImage(width: 4000, height: 2000), orientation: 6)
        let prepared = try XCTUnwrap(ImageCompressor.prepare(data))
        XCTAssertEqual(prepared.pixelSize, CGSize(width: 1024, height: 2048))
        let p = try XCTUnwrap(Self.properties(prepared.stored))
        XCTAssertEqual(p[kCGImagePropertyPixelWidth] as? Int, 1024)
        XCTAssertEqual(p[kCGImagePropertyPixelHeight] as? Int, 2048)
        let o = p[kCGImagePropertyOrientation] as? UInt32 ?? 1
        XCTAssertEqual(o, 1, "orientation must be applied, not carried as a flag")
    }

    func testSmallJPEGPassesThrough() throws {
        let data = Self.jpeg(Self.makeImage(width: 100, height: 50))
        XCTAssertLessThan(data.count, ImageCompressor.passthroughBytes)
        let prepared = try XCTUnwrap(ImageCompressor.prepare(data))
        XCTAssertEqual(prepared.stored, data, "small JPEG keeps its bytes")
        XCTAssertFalse(prepared.thumbnail.isEmpty)
    }

    func testSmallPNGIsReencodedToJPEG() throws {
        let data = Self.png(Self.makeImage(width: 100, height: 50))
        let prepared = try XCTUnwrap(ImageCompressor.prepare(data))
        XCTAssertNotEqual(prepared.stored, data)
        XCTAssertEqual(ImageCompressor.sniffMime(prepared.stored), "image/jpeg")
    }

    func testUndecodableReturnsNil() {
        XCTAssertNil(ImageCompressor.prepare(Data([0x00, 0x01, 0x02])))
        XCTAssertNil(ImageCompressor.prepare(Data("not an image".utf8)))
    }

    // MARK: - capture integration

    final class RecordingOCR: OCRProvider, @unchecked Sendable {
        var received: [Data] = []
        func recognize(_ image: Data) async throws -> OCRResult {
            received.append(image)
            return OCRResult(text: "TOTAL 50.000", confidence: 0.9)
        }
    }

    func testCaptureStoresCompressedAndThumbnailOCRSeesOriginal() async throws {
        let original = Self.jpeg(Self.makeImage(width: 4000, height: 3000))
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        let queue = AIJobQueue(repo: repo, provider: StubExtractionProvider(),
                               validator: ExtractionValidator(), now: { Date() },
                               dailyCap: 50)
        let filesDir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        let ocr = RecordingOCR()
        let svc = CaptureService(repo: repo, ocr: ocr, queue: queue, deviceId: "dev",
                                 filesDir: filesDir)

        let item = try await svc.capture(images: [original], source: .camera)
        let attachments = try await repo.attachments(itemId: item.id)
        let a = try XCTUnwrap(attachments.first as Attachment?)

        XCTAssertEqual(ocr.received.count, 1)
        XCTAssertEqual(ocr.received.first?.count, original.count,
                       "OCR must see the incoming full-resolution data")
        XCTAssertEqual(a.mime, "image/jpeg")
        XCTAssertLessThan(a.byteSize, original.count)
        XCTAssertEqual(a.localPath, "\(item.id.uuidString)/0.jpg",
                       "stored paths are relative to filesDir")
        XCTAssertEqual(a.sha256, CaptureService.sha256Hex(
            try Data(contentsOf: a.fileURL(filesDir: filesDir))))
        let thumbURL = try XCTUnwrap(a.thumbURL(filesDir: filesDir))
        XCTAssertTrue(FileManager.default.fileExists(atPath: thumbURL.path))
        let thumbData = try Data(contentsOf: thumbURL)
        XCTAssertLessThan(thumbData.count, a.byteSize)
    }

    func testCaptureKeepsUndecodableWithSniffedMime() async throws {
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        let queue = AIJobQueue(repo: repo, provider: StubExtractionProvider(),
                               validator: ExtractionValidator(), now: { Date() },
                               dailyCap: 50)
        let ocr = RecordingOCR()
        let filesDir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        let svc = CaptureService(repo: repo, ocr: ocr, queue: queue, deviceId: "dev",
                                 filesDir: filesDir)
        let raw = Data([0x01, 0x02, 0x03])
        let item = try await svc.capture(images: [raw], source: .camera)
        let list = try await repo.attachments(itemId: item.id)
        let a = try XCTUnwrap(list.first as Attachment?)
        XCTAssertEqual(a.mime, "application/octet-stream")
        XCTAssertNil(a.thumbnailPath)
        XCTAssertEqual(try Data(contentsOf: a.fileURL(filesDir: filesDir)), raw)
    }

    // MARK: - migration

    func testMigrationCompressesAndIsIdempotent() async throws {
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        let item = Item(id: UUID(), createdAt: Date(), updatedAt: Date(),
                        deletedAt: nil, deviceId: "dev", source: .camera,
                        kind: .document, title: "t", summary: "", rawText: "x",
                        language: nil, status: .ready, contentHash: nil, duplicateOf: nil)
        try repo.insert(item, attachments: [])
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("0.jpg")
        // Over 600 KB but compresses under it, so a second run is a no-op.
        let original = Self.jpeg(Self.makeImage(width: 2600, height: 2000))
        try original.write(to: file)
        let a = Attachment(id: UUID(), createdAt: Date(), updatedAt: Date(),
                           deletedAt: nil, deviceId: "dev", itemId: item.id,
                           localPath: file.path, mime: "image/jpeg",
                           byteSize: original.count,
                           sha256: CaptureService.sha256Hex(original),
                           pageIndex: 0, thumbnailPath: nil, remoteKey: nil)
        let aId = a.id
        try await db.queue.write { d in try a.insert(d) }

        let migrated = await AttachmentImageMigration.run(db: db, filesDir: dir,
                                                          defaults: nil)
        XCTAssertEqual(migrated, 1)
        let fetched = try await db.queue.read { d in
            try Attachment.fetchOne(d, key: aId) }
        let after = try XCTUnwrap(fetched)
        XCTAssertLessThan(after.byteSize, original.count)
        XCTAssertEqual(after.localPath, "0.jpg",
                       "absolute path rewritten relative to filesDir")
        let thumb = try XCTUnwrap(after.thumbnailPath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent(thumb).path))

        // Second run: relative path + thumbnail + size under the cap → no-op.
        let again = await AttachmentImageMigration.run(db: db, filesDir: dir,
                                                       defaults: nil)
        XCTAssertEqual(again, 0)
    }

    /// Absolute localPaths go stale when the data container moves; the pass
    /// re-resolves `<filesDir>/<itemId>/<name>` and repairs the row.
    func testMigrationHealsStaleLocalPath() async throws {
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        let item = Item(id: UUID(), createdAt: Date(), updatedAt: Date(),
                        deletedAt: nil, deviceId: "dev", source: .camera,
                        kind: .document, title: "t", summary: "", rawText: "x",
                        language: nil, status: .ready, contentHash: nil, duplicateOf: nil)
        try repo.insert(item, attachments: [])
        let filesDir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        let dir = filesDir.appendingPathComponent(item.id.uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("0.jpg")
        let original = Self.jpeg(Self.makeImage(width: 2600, height: 2000))
        try original.write(to: file)
        let stale = "/gone/old-container/\(item.id.uuidString)/0.jpg"
        let a = Attachment(id: UUID(), createdAt: Date(), updatedAt: Date(),
                           deletedAt: nil, deviceId: "dev", itemId: item.id,
                           localPath: stale, mime: "image/jpeg",
                           byteSize: original.count,
                           sha256: CaptureService.sha256Hex(original),
                           pageIndex: 0, thumbnailPath: nil, remoteKey: nil)
        let aId = a.id
        try await db.queue.write { d in try a.insert(d) }

        let migrated = await AttachmentImageMigration.run(db: db, filesDir: filesDir,
                                                          defaults: nil)
        XCTAssertEqual(migrated, 1)
        let healed = try await db.queue.read { d in
            try Attachment.fetchOne(d, key: aId) }
        let after = try XCTUnwrap(healed)
        XCTAssertEqual(after.localPath, "\(item.id.uuidString)/0.jpg")
        XCTAssertLessThan(after.byteSize, original.count)
        XCTAssertNotNil(after.thumbnailPath)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: after.fileURL(filesDir: filesDir).path))
    }
}
