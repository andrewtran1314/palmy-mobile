import XCTest
import Vision
@testable import PalmyCore

/// End-to-end against the REAL production worker: Vision-OCR a fixture
/// screenshot, then run the real extract → tidy → apply pipeline through
/// AIJobQueue. Gated on PALMY_E2E=1 plus PALMY_PROXY_URL/PALMY_CLIENT_KEY/
/// PALMY_FIXTURE_JPG in env so the suite stays hermetic by default.
final class OcrPipelineE2ETests: XCTestCase {

    /// Mirrors Palmy/Platform/VisionOCRProvider (app target — not reachable
    /// from the package) so the test sees the same OCR the app produces.
    private func visionOCR(_ image: Data) async throws -> String {
        try await withCheckedThrowingContinuation { cont in
            let request = VNRecognizeTextRequest { req, error in
                if let error { cont.resume(throwing: error); return }
                let lines = ((req.results as? [VNRecognizedTextObservation]) ?? [])
                    .compactMap { $0.topCandidates(1).first?.string }
                cont.resume(returning: lines.joined(separator: "\n"))
            }
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            let supported = (try? VNRecognizeTextRequest.supportedRecognitionLanguages(
                for: .accurate, revision: VNRecognizeTextRequestRevision3)) ?? []
            var langs = ["en-US"]
            if supported.contains("vi-VN") { langs.insert("vi-VN", at: 0) }
            request.recognitionLanguages = langs
            do { try VNImageRequestHandler(data: image).perform([request]) }
            catch { cont.resume(throwing: error) }
        }
    }

    func testChatScreenshotIsTidied() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["PALMY_E2E"] == "1",
              let proxy = env["PALMY_PROXY_URL"], let base = URL(string: proxy),
              let clientKey = env["PALMY_CLIENT_KEY"], !clientKey.isEmpty,
              let jpgPath = env["PALMY_FIXTURE_JPG"],
              let image = try? Data(contentsOf: URL(fileURLWithPath: jpgPath)) else {
            throw XCTSkip("needs PALMY_E2E=1 PALMY_PROXY_URL PALMY_CLIENT_KEY PALMY_FIXTURE_JPG")
        }

        let raw = try await visionOCR(image)
        XCTAssertFalse(raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       "fixture OCR produced nothing")
        print("=== RAW OCR ===\n\(raw)\n=== END ===")

        let provider = ProxyExtractionProvider(
            baseURL: base, deviceToken: { "e2e-tidy-fixture" },
            session: .shared, clientKey: clientKey)
        let db = try PalmyDatabase(path: nil)
        let repo = ItemRepository(db: db)
        let queue = AIJobQueue(repo: repo, provider: provider,
                               validator: ExtractionValidator(),
                               now: { Date() }, dailyCap: 50)

        let item = Item(id: UUID(), createdAt: Date(), updatedAt: Date(), deletedAt: nil,
                        deviceId: "e2e", source: .photo, kind: .document, title: "t",
                        summary: "", rawText: raw, language: "vi", status: .captured,
                        contentHash: nil, duplicateOf: nil)
        try await repo.insert(item, attachments: [])
        try await queue.enqueueExtract(itemId: item.id)
        await queue.drain()

        let saved = try await repo.item(id: item.id)
        let tidied = try XCTUnwrap(saved?.rawText, "item missing after extract")
        print("=== TIDIED ===\n\(tidied)\n=== END ===")

        // The chat screenshot's UI chrome must be gone: standalone
        // timestamps, read receipts, counters and stray characters.
        let noise = tidied.split(separator: "\n").filter {
            let t = $0.trimmingCharacters(in: .whitespaces)
            return t.range(of: #"^\d{1,2}:\d{2}$"#, options: .regularExpression) != nil
                || t.range(of: #"^\d{1,4}$"#, options: .regularExpression) != nil
                || t.count == 1
        }
        XCTAssertTrue(noise.isEmpty, "chrome lines survived: \(noise)")
        XCTAssertFalse(tidied.contains("Đã nhận"), "read receipt survived")
        XCTAssertFalse(tidied.contains("thành viên"), "member counter survived")
        // Real message content must survive.
        XCTAssertTrue(tidied.range(of: #"[^\s:]+:"#, options: .regularExpression) != nil
                      || tidied.count > 40,
                      "expected sender: message lines or meaningful text")
        // The raw OCR snapshot is stored once under originalText.
        let fields = try await repo.fields(itemId: item.id)
        XCTAssertEqual(fields.first { $0.key == "originalText" }?.value, raw)
    }
}
