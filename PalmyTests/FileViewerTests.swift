import XCTest
import Foundation
import UIKit
import GRDB
import PalmyCore
@testable import Palmy

final class FileViewerTests: XCTestCase {
    private func makeEnv() throws -> AppEnvironment {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        return AppEnvironment(testBaseDirectory: base)
    }

    private func makePDF(text: String) throws -> (URL, Data) {
        let bounds = CGRect(x: 0, y: 0, width: 300, height: 400)
        let data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { ctx in
            ctx.beginPage()
            text.draw(at: CGPoint(x: 20, y: 40),
                      withAttributes: [.font: UIFont.systemFont(ofSize: 12)])
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString).pdf")
        try data.write(to: url)
        return (url, data)
    }

    /// The original PDF is stored as an `application/pdf` attachment alongside
    /// any rendered pages.
    func testPDFIngestKeepsOriginalAsAttachment() async throws {
        let env = try makeEnv()
        let (url, pdfData) = try makePDF(text: "Boarding pass VN 255")
        let item = try await env.capture.ingestPDF(url)

        let attachments = try await env.db.queue.read { d in
            try Attachment.filter(Column("itemId") == item.id).fetchAll(d)
        }
        let pdf = try XCTUnwrap(attachments.first { $0.mime == "application/pdf" })
        XCTAssertEqual(pdf.byteSize, pdfData.count)
        let pdfURL = pdf.fileURL(filesDir: env.filesDir)
        XCTAssertTrue(FileManager.default.fileExists(atPath: pdfURL.path))
        XCTAssertEqual(try XCTUnwrap(
            try? Data(contentsOf: pdfURL)).count,
            pdfData.count)
    }

    /// First thumbnail call renders + caches; the file persists at
    /// `thumbnailPath` so the second call serves the cache even when the
    /// original is gone.
    @MainActor
    func testThumbnailIsCached() async throws {
        let env = try makeEnv()
        let item = Item(id: UUID(), createdAt: env.now(), updatedAt: env.now(),
                        deletedAt: nil, deviceId: env.deviceId, source: .camera,
                        kind: .document, title: "Scan", summary: "", rawText: "",
                        language: nil, status: .ready, contentHash: nil,
                        duplicateOf: nil)
        let img = UIGraphicsImageRenderer(size: CGSize(width: 200, height: 300))
            .image { ctx in UIColor.white.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 300)) }
        let file = env.filesDir.appendingPathComponent("scan-0.jpg")
        try img.jpegData(compressionQuality: 0.9)!.write(to: file)
        let attachment = Attachment(
            id: UUID(), createdAt: env.now(), updatedAt: env.now(),
            deletedAt: nil, deviceId: env.deviceId, itemId: item.id,
            localPath: file.path, mime: "image/jpeg",
            byteSize: img.jpegData(compressionQuality: 0.9)!.count,
            sha256: "x", pageIndex: 0, thumbnailPath: nil, remoteKey: nil)
        try env.repo.insert(item, attachments: [attachment])

        let vm = ItemDetailViewModel(item: item, db: env.db, repo: env.repo,
                                   filesDir: env.filesDir)
        XCTAssertNotNil(vm.thumbnail(for: attachment))
        let stored = try await env.db.queue.read { d in
            try Attachment.fetchOne(d, key: attachment.id)
        }
        let thumbPath = try XCTUnwrap(stored?.thumbnailPath)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: env.filesDir.appendingPathComponent(thumbPath).path))

        // Cache survives the original file being deleted.
        try FileManager.default.removeItem(at: file)
        var refreshed = stored!
        refreshed.thumbnailPath = thumbPath
        XCTAssertNotNil(vm.thumbnail(for: refreshed),
                        "second call serves the cached thumbnail file")
    }
}
