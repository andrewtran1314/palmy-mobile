import XCTest
import Foundation
import GRDB
import ImageIO
@testable import PalmyCore

final class CaptureTests: XCTestCase {
    let clock = TestClock()
    private var now: Date { clock.now }

    private func makeStack(ocr: OCRResult, provider: StubExtractionProvider = StubExtractionProvider(),
                           geocode: (@Sendable (PhotoLocation) async -> String?)? = nil)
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
                                     filesDir: filesDir, now: { clock.now }, geocode: geocode)
        return (capture, repo, db, provider)
    }

    func testPhotoLocationRequiresOptInSurvivesExtractionAndIsIndexedWithoutLeakingToDuplicates() async throws {
        let image = ImageCompressorTests.makeImage(width: 64, height: 64)
        let plain = ImageCompressorTests.jpeg(image)
        let tagged = ImageCompressorTests.jpeg(image, gps: true)
        XCTAssertNil(PhotoLocation(imageData: plain))
        XCTAssertEqual(PhotoLocation(imageData: tagged)?.latitude ?? 0, 21.03, accuracy: 0.00001)
        XCTAssertEqual(PhotoLocation(imageData: tagged)?.longitude ?? 0, 105.85, accuracy: 0.00001)

        let provider = StubExtractionProvider()
        provider.results = [.success(ExtractionResult(schemaVersion: 1, kind: .receipt, title: "Cafe receipt", summary: "",
                                                      language: "en", fields: [
            FieldDraft(key: PhotoLocation.fieldPrefix + "0", value: "AI invented a place", valueType: .text, confidence: 1)
        ]))]
        let (capture, repo, db, _) = try makeStack(
            ocr: OCRResult(text: "Cafe receipt", confidence: 1), provider: provider,
            geocode: { _ in "Hải Châu, Đà Nẵng, Việt Nam" })
        defer { try? FileManager.default.removeItem(at: capture.filesDir) }
        let opted = try await capture.capture(bundle: .init(images: [tagged], source: .photo, includePhotoLocations: true))
        await capture.resolvePhotoAddresses(itemId: opted.id)
        await capture.queue.drain()
        let fields = try repo.fields(itemId: opted.id)
        let location = try XCTUnwrap(fields.compactMap(PhotoLocation.init(field:)).first)
        XCTAssertEqual(location.address, "Hải Châu, Đà Nẵng, Việt Nam")
        XCTAssertEqual(location.mapsURL?.host, "maps.apple.com")
        XCTAssertEqual(fields.filter { PhotoLocation.isLocationKey($0.key) }.count, 1)

        let duplicate = try await capture.capture(bundle: .init(images: [tagged], source: .photo))
        XCTAssertEqual(duplicate.duplicateOf, opted.id)
        XCTAssertFalse(try repo.fields(itemId: duplicate.id).contains { PhotoLocation.isLocationKey($0.key) })
        let index = SearchIndex(db: db)
        XCTAssertEqual(try index.search(SearchQuery(keywords: "Da Nang")).map(\.id), [opted.id])
        XCTAssertEqual(try index.search(SearchQuery(photoLocation: "Da Nang")).map(\.id), [opted.id])
        XCTAssertEqual(try index.photoLocationContext(for: "receipts photographed and taken in Da Nang"), [location.address!])
        XCTAssertEqual(try index.photoLocationContext(for: "Da Nang"), [])
        try repo.removePhotoLocations(itemId: opted.id, now: now)
        XCTAssertTrue(try index.search(SearchQuery(keywords: "Da Nang")).isEmpty)
        XCTAssertTrue(try index.photoLocationContext(for: "photos taken in Da Nang").isEmpty)
        XCTAssertEqual(try repo.attachments(itemId: opted.id).count, 1)
    }

    /// Share-extension ingest (`capture(images:)`) keeps EXIF GPS without
    /// needing the capture-session opt-in toggle.
    func testShareIngestImagesExtractPhotoLocation() async throws {
        let plain = ImageCompressorTests.jpeg(ImageCompressorTests.makeImage(width: 16, height: 16))
        let tagged = ImageCompressorTests.jpeg(ImageCompressorTests.makeImage(width: 32, height: 32), gps: true)
        let (capture, repo, _, _) = try makeStack(
            ocr: OCRResult(text: "a photo", confidence: 1),
            geocode: { _ in "Hải Châu, Đà Nẵng, Việt Nam" })
        defer { try? FileManager.default.removeItem(at: capture.filesDir) }
        let item = try await capture.capture(images: [plain, tagged], source: .share)
        await capture.resolvePhotoAddresses(itemId: item.id)
        let fields = try repo.fields(itemId: item.id)
        let locations = fields.compactMap(PhotoLocation.init(field:))
        XCTAssertEqual(locations.count, 1, "only the GPS-tagged image produces a location field")
        XCTAssertEqual(locations.first?.latitude ?? 0, 21.03, accuracy: 0.00001)
        XCTAssertEqual(locations.first?.address, "Hải Châu, Đà Nẵng, Việt Nam")
        XCTAssertEqual(fields.first { PhotoLocation.isLocationKey($0.key) }?.key,
                       PhotoLocation.fieldPrefix + "1")
    }

    func testSouthernAndWesternSignsAndInvalidCoordinates() throws {
        let out = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil))
        let gps = [kCGImagePropertyGPSLatitude: 33.4, kCGImagePropertyGPSLatitudeRef: "S",
                   kCGImagePropertyGPSLongitude: 70.6, kCGImagePropertyGPSLongitudeRef: "W"] as [CFString: Any]
        CGImageDestinationAddImage(dest, ImageCompressorTests.makeImage(width: 16, height: 16),
                                   [kCGImagePropertyGPSDictionary: gps] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        let location = try XCTUnwrap(PhotoLocation(imageData: out as Data))
        XCTAssertEqual(location.latitude, -33.4, accuracy: 0.00001)
        XCTAssertEqual(location.longitude, -70.6, accuracy: 0.00001)
        XCTAssertNil(PhotoLocation(latitude: 91, longitude: 0))
        XCTAssertNil(PhotoLocation(latitude: 0, longitude: .infinity))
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

    func testPlainNotesAreReadyEvenIfTaggingIsOffline() async throws {
        let (capture, repo, _, provider) = try makeStack(ocr: OCRResult(text: "", confidence: 0))
        provider.results = [.failure(ProviderError.offline)]
        let item = try await capture.capture(text: "Desk B-012\n\n3 boxes", source: .paste)
        XCTAssertEqual(item.kind, .note)
        XCTAssertEqual(item.status, .ready)
        XCTAssertEqual(item.title, "Desk B-012")
        XCTAssertEqual(item.rawText, "Desk B-012\n\n3 boxes")
        await capture.queue.drain()
        let saved = try await repo.item(id: item.id)
        XCTAssertEqual(saved?.status, .ready)
    }

    func testImageAddedToTypedCaptureStillUsesDocumentSource() async throws {
        let (capture, _, _, provider) = try makeStack(ocr: OCRResult(text: "TOTAL 85,000 ₫", confidence: 1))
        let item = try await capture.capture(bundle: CaptureBundle(
            text: "Coffee receipt", images: [Data([1])], pdfURLs: [], source: .text))
        XCTAssertEqual(item.source, .text)
        XCTAssertEqual(item.kind, .document)
        XCTAssertEqual(item.rawText, "Coffee receipt\nTOTAL 85,000 ₫")
        await capture.queue.drain()
        XCTAssertEqual(provider.lastSource, .photo)
    }

    func testSameHashSkipsSecondAICall() async throws {
        let provider = StubExtractionProvider()
        provider.results = [.success(ExtractionResult(
            schemaVersion: 1, kind: .bill, title: "EVN", summary: "s",
            language: "vi",
            fields: [FieldDraft(key: "amount", value: "100", valueType: .money, confidence: 0.9)]))]
        let (capture, repo, db, _) = try makeStack(ocr: OCRResult(text: "HÓA ĐƠN TIỀN ĐIỆN\nEVN\nTổng thanh toán: 100 VND", confidence: 0.9),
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

    /// Files over the 25 MB cap are refused at ingest — never stored, never
    /// queued for the cloud upload that would only 413 anyway.
    func testOversizedPDFFallsBackToRefusal() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".pdf")
        // Sparse file: the header is a real PDF, the tail is just a hole.
        let handle = try FileHandle(forWritingTo: {
            try Self.minimalPDF(text: "x").write(to: tmp)
            return tmp
        }())
        defer { try? FileManager.default.removeItem(at: tmp) }
        try handle.truncate(atOffset: UInt64(Limits.maxFileBytes + 1))
        try handle.close()
        let (svc, _, _, _) = try makeStack(ocr: OCRResult(text: "x", confidence: 0.9))
        do {
            _ = try await svc.ingestPDF(tmp)
            XCTFail("oversized PDF must be refused")
        } catch CaptureService.CaptureError.fileTooLarge {}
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
