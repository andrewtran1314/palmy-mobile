import XCTest
import Foundation
import GRDB
@testable import PalmyCore

final class CaptureTests: XCTestCase {
    let clock = TestClock()
    private var now: Date { clock.now }

    private func makeStack(ocr: OCRResult, provider: StubExtractionProvider = StubExtractionProvider())
    throws -> (CaptureService, ItemRepository, PalmyDatabase, StubExtractionProvider) {
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        let clock = self.clock
        let queue = AIJobQueue(repo: repo, provider: provider,
                               validator: ExtractionValidator(),
                               now: { clock.now }, dailyCap: 50)
        let filesDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let capture = CaptureService(repo: repo, ocr: StubOCRProvider(ocr),
                                     queue: queue, deviceId: "dev",
                                     filesDir: filesDir, now: { clock.now })
        return (capture, repo, db, provider)
    }

    func testEmptyOCRGivesNeedsReviewAndNoJob() async throws {
        let (capture, repo, db, _) = try makeStack(ocr: OCRResult(text: "   ", confidence: 0.9))
        let item = try await capture.capture(images: [Data([0x1, 0x2])], source: .camera)
        XCTAssertEqual(item.status, .needsReview)
        let jobs = try await db.queue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM aiJob")!
        }
        XCTAssertEqual(jobs, 0)
        let saved = try await repo.item(id: item.id)
        XCTAssertNotNil(saved)
        XCTAssertEqual(try repo.attachments(itemId: item.id).count, 1,
                       "the original image must be kept")
    }

    func testMultiPageScanCreatesOneItemWithPageIndexedAttachments() async throws {
        let (capture, repo, _, _) = try makeStack(ocr: OCRResult(text: "receipt 50.000đ", confidence: 0.9))
        let item = try await capture.capture(images: [Data([1]), Data([2]), Data([3])], source: .camera)
        let attachments = try await repo.attachments(itemId: item.id)
        XCTAssertEqual(attachments.map(\.pageIndex), [0, 1, 2])
        let filesDir = await capture.filesDir
        for a in attachments {
            XCTAssertTrue(FileManager.default.fileExists(
                atPath: a.fileURL(filesDir: filesDir).path))
            XCTAssertEqual(a.sha256.count, 64)
        }
    }

    func testSameHashSkipsSecondAICall() async throws {
        let provider = StubExtractionProvider()
        provider.results = [.success(ExtractionResult(
            schemaVersion: 1, kind: .bill, title: "EVN", summary: "s",
            language: "vi",
            fields: [FieldDraft(key: "amount", value: "100", valueType: .money, confidence: 0.9)]))]
        let (capture, repo, db, _) = try makeStack(ocr: OCRResult(text: "EVN HÓA ĐƠN", confidence: 0.9),
                                                  provider: provider)
        let first = try await capture.capture(images: [Data([1])], source: .camera)
        XCTAssertNotEqual(first.status, .needsReview)

        // let the first item's job succeed
        let queue = AIJobQueue(repo: repo, provider: provider,
                               validator: ExtractionValidator(),
                               now: { [clock] in clock.now }, dailyCap: 50)
        await queue.drain()
        XCTAssertEqual(provider.calls, 1)

        let second = try await capture.capture(images: [Data([2])], source: .camera)
        XCTAssertEqual(second.duplicateOf, first.id)
        let jobs = try await db.queue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM aiJob")!
        }
        XCTAssertEqual(jobs, 1, "no new job for duplicate")
        XCTAssertEqual(second.kind, .bill)
        XCTAssertEqual(second.status, .ready)
        let fields = try await repo.fields(itemId: second.id)
        XCTAssertEqual(fields.first?.key, "amount")
    }

    func testPDFWithEmbeddedTextSkipsOCR() async throws {
        #if canImport(PDFKit)
        let pdfData = Self.minimalPDF(text: "Hello Invoice 123")
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".pdf")
        try pdfData.write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard PDFKit.PDFDocument(url: tmp)?.page(at: 0)?.string?.contains("Hello Invoice 123") == true else {
            throw XCTSkip("PDFKit could not extract text from generated PDF")
        }
        let ocr = CountingOCR(result: OCRResult(text: "OCR-SHOULD-NOT-RUN", confidence: 0.9))
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        let clock = self.clock
        let queue = AIJobQueue(repo: repo, provider: StubExtractionProvider(),
                               validator: ExtractionValidator(),
                               now: { clock.now }, dailyCap: 50)
        let svc = CaptureService(repo: repo, ocr: ocr, queue: queue, deviceId: "dev",
                                 filesDir: FileManager.default.temporaryDirectory
                                    .appendingPathComponent(UUID().uuidString),
                                 now: { clock.now })
        let item = try await svc.ingestPDF(tmp)
        XCTAssertEqual(ocr.calls, 0, "embedded text must skip OCR")
        let savedItem = try await repo.item(id: item.id)
        XCTAssertTrue(savedItem?.rawText.contains("Hello Invoice 123") ?? false)
        #endif
    }

    /// One session = one item: text + 2 images + 1 scanned PDF produce a
    /// single item with 4 attachments and combined rawText.
    func testCaptureBundleCreatesOneItemFromMixedInputs() async throws {
        #if canImport(PDFKit)
        let pdf = Self.minimalScannedPDF()
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".pdf")
        try pdf.write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let ocr = CountingOCR(result: OCRResult(text: "SCANNED PAGE", confidence: 0.9))
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        let clock = self.clock
        let queue = AIJobQueue(repo: repo, provider: StubExtractionProvider(),
                               validator: ExtractionValidator(),
                               now: { clock.now }, dailyCap: 50)
        let svc = CaptureService(repo: repo, ocr: ocr, queue: queue, deviceId: "dev",
                                 filesDir: FileManager.default.temporaryDirectory
                                    .appendingPathComponent(UUID().uuidString),
                                 now: { clock.now })
        let img1 = ImageCompressorTests.jpeg(ImageCompressorTests.makeImage(width: 60, height: 40))
        let img2 = ImageCompressorTests.jpeg(ImageCompressorTests.makeImage(width: 50, height: 50))
        let bundle = CaptureBundle(text: "my voice note",
                                   images: [img1, img2],
                                   pdfURLs: [tmp], source: .voice,
                                   voiceSeconds: 12, originalText: "uh my voice note uh")
        let item = try await svc.capture(bundle: bundle)

        XCTAssertEqual(item.source, .voice)
        let attachments = try await repo.attachments(itemId: item.id)
        XCTAssertEqual(attachments.count, 4)
        XCTAssertEqual(attachments.filter { $0.mime == "image/jpeg" }.count, 3)
        XCTAssertEqual(attachments.filter { $0.mime == "application/pdf" }.count, 1)
        let saved = try await repo.item(id: item.id)
        XCTAssertTrue(saved?.rawText.contains("my voice note") ?? false)
        XCTAssertTrue(saved?.rawText.contains("SCANNED PAGE") ?? false)
        let fields = try await repo.fields(itemId: item.id)
        XCTAssertEqual(fields.first { $0.key == "durationSeconds" }?.value, "12")
        XCTAssertEqual(fields.first { $0.key == "originalText" }?.value, "uh my voice note uh")
        #endif
    }

    /// Text-only bundle works fully offline: item + queued job, no network.
    func testCaptureBundleTextOnlyWorksOffline() async throws {
        let (capture, repo, db, _) = try makeStack(ocr: OCRResult(text: "", confidence: 0))
        let item = try await capture.capture(bundle: CaptureBundle(
            text: "buy milk tomorrow", source: .text))
        XCTAssertEqual(item.source, .text)
        let saved = try await repo.item(id: item.id)
        XCTAssertEqual(saved?.rawText, "buy milk tomorrow")
        let jobs = try await db.queue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM aiJob")!
        }
        XCTAssertEqual(jobs, 1, "the extract job is queued, not run")
    }

    // MARK: - TranscriptCleaner

    func testTranscriptCleanerStripsFillersAndCapitalizes() {
        XCTAssertEqual(TranscriptCleaner.clean("ừm ờ nhắc tôi trả tiền điện"),
                       "Nhắc tôi trả tiền điện.")
        XCTAssertEqual(TranscriptCleaner.clean("um uh pay the bill tomorrow"),
                       "Pay the bill tomorrow.")
        XCTAssertEqual(TranscriptCleaner.clean("kiểu như mai bay hà nội"),
                       "Mai bay hà nội.")
        // Terminal punctuation is kept; no double period.
        XCTAssertEqual(TranscriptCleaner.clean("done!"), "Done!")
        // Codes/numbers survive untouched.
        XCTAssertEqual(TranscriptCleaner.clean("ừ wifi là A1b2C3 đó"),
                       "Wifi là A1b2C3 đó.")
    }

    final class CountingOCR: OCRProvider, @unchecked Sendable {
        let result: OCRResult
        var calls = 0
        init(result: OCRResult) { self.result = result }
        func recognize(_ image: Data) async throws -> OCRResult {
            calls += 1
            return result
        }
    }

    static func minimalPDF(text: String) -> Data {
        var pdf = "%PDF-1.4\n"
        let objects = [
            "<</Type/Catalog/Pages 2 0 R>>",
            "<</Type/Pages/Kids[3 0 R]/Count 1>>",
            "<</Type/Page/Parent 2 0 R/MediaBox[0 0 612 792]/Resources<</Font<</F1 4 0 R>>>>/Contents 5 0 R>>",
            "<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>",
        ]
        var offsets: [Int] = []
        for (i, body) in objects.enumerated() {
            offsets.append(pdf.utf8.count)
            pdf += "\(i + 1) 0 obj\n\(body)\nendobj\n"
        }
        let stream = "BT /F1 24 Tf 100 700 Td (\(text)) Tj ET"
        offsets.append(pdf.utf8.count)
        pdf += "5 0 obj\n<</Length \(stream.utf8.count)>>\nstream\n\(stream)\nendstream\nendobj\n"
        let xref = pdf.utf8.count
        pdf += "xref\n0 6\n0000000000 65535 f \n"
        for off in offsets {
            pdf += String(format: "%010d 00000 n \n", off)
        }
        pdf += "trailer\n<</Size 6/Root 1 0 R>>\nstartxref\n\(xref)\n%%EOF\n"
        return Data(pdf.utf8)
    }

    /// A one-page PDF that draws a filled rect — no embedded text, so the
    /// ingest path falls back to render + OCR like a real scan.
    static func minimalScannedPDF() -> Data {
        var pdf = "%PDF-1.4\n"
        let objects = [
            "<</Type/Catalog/Pages 2 0 R>>",
            "<</Type/Pages/Kids[3 0 R]/Count 1>>",
            "<</Type/Page/Parent 2 0 R/MediaBox[0 0 612 792]/Resources<<>>/Contents 4 0 R>>",
        ]
        var offsets: [Int] = []
        for (i, body) in objects.enumerated() {
            offsets.append(pdf.utf8.count)
            pdf += "\(i + 1) 0 obj\n\(body)\nendobj\n"
        }
        let stream = "0.5 0.5 0.5 rg 100 100 200 200 re f"
        offsets.append(pdf.utf8.count)
        pdf += "4 0 obj\n<</Length \(stream.utf8.count)>>\nstream\n\(stream)\nendstream\nendobj\n"
        let xref = pdf.utf8.count
        pdf += "xref\n0 5\n0000000000 65535 f \n"
        for off in offsets {
            pdf += String(format: "%010d 00000 n \n", off)
        }
        pdf += "trailer\n<</Size 5/Root 1 0 R>>\nstartxref\n\(xref)\n%%EOF\n"
        return Data(pdf.utf8)
    }
}

#if canImport(PDFKit)
import PDFKit
#endif
