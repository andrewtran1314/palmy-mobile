import Foundation
import CryptoKit
import GRDB

#if canImport(PDFKit)
import PDFKit
#endif
#if canImport(UIKit)
import UIKit
#endif
#if canImport(AppKit) && !canImport(UIKit)
import AppKit
#endif

public struct CaptureService: Sendable {
    let repo: ItemRepository
    let ocr: OCRProvider
    let queue: AIJobQueue
    let deviceId: String
    let filesDir: URL
    let now: @Sendable () -> Date

    public init(repo: ItemRepository, ocr: OCRProvider, queue: AIJobQueue,
                deviceId: String, filesDir: URL, now: @escaping @Sendable () -> Date = Date.init) {
        self.repo = repo
        self.ocr = ocr
        self.queue = queue
        self.deviceId = deviceId
        self.filesDir = filesDir
        self.now = now
    }

    public func capture(images: [Data], source: ItemSource) async throws -> Item {
        var item = newItem(source: source)
        // Item is written before OCR so it exists even offline.
        try repo.insert(item, attachments: [])

        var attachments: [Attachment] = []
        var texts: [String] = []
        for (index, data) in images.enumerated() {
            let path = try saveFile(data, itemId: item.id, pageIndex: index)
            attachments.append(Attachment(
                id: UUID(), createdAt: now(), updatedAt: now(), deletedAt: nil,
                deviceId: deviceId, itemId: item.id, localPath: path,
                mime: "image/jpeg", byteSize: data.count,
                sha256: Self.sha256Hex(data), pageIndex: index,
                thumbnailPath: nil, remoteKey: nil))
            let result = try await ocr.recognize(data)
            texts.append(result.text)
        }
        try saveAttachments(attachments)
        return try await finish(item: &item, rawText: texts.joined(separator: "\n"))
    }

    public func capture(text: String, source: ItemSource) async throws -> Item {
        var item = newItem(source: source)
        try repo.insert(item, attachments: [])
        return try await finish(item: &item, rawText: text)
    }

    public func ingestPDF(_ url: URL) async throws -> Item {
        var item = newItem(source: .share)
        try repo.insert(item, attachments: [])

        var rawText = ""
        var attachments: [Attachment] = []
        #if canImport(PDFKit)
        if let doc = PDFDocument(url: url) {
            let embedded = (0..<doc.pageCount).compactMap { doc.page(at: $0)?.string }
                .joined(separator: "\n")
            if !embedded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                rawText = embedded
                if let data = try? Data(contentsOf: url) {
                    let path = try saveFile(data, itemId: item.id, pageIndex: 0, ext: "pdf")
                    attachments.append(attachment(path: path, mime: "application/pdf",
                                                  data: data, itemId: item.id, pageIndex: 0))
                }
            } else {
                for index in 0..<doc.pageCount {
                    guard let page = doc.page(at: index) else { continue }
                    let bounds = page.bounds(for: .mediaBox)
                    #if canImport(UIKit)
                    let renderer = UIGraphicsImageRenderer(size: bounds.size)
                    let imageData = renderer.jpegData(withCompressionQuality: 0.9) { ctx in
                        UIColor.white.setFill()
                        ctx.fill(bounds)
                        page.draw(with: .mediaBox, to: ctx.cgContext)
                    }
                    #else
                    // macOS: render via the page's thumbnail
                    let image = page.thumbnail(of: bounds.size, for: .mediaBox)
                    guard let tiff = image.tiffRepresentation,
                          let rep = NSBitmapImageRep(data: tiff),
                          let imageData = rep.representation(using: .jpeg, properties: [:])
                    else { continue }
                    #endif
                    let path = try saveFile(imageData, itemId: item.id, pageIndex: index)
                    attachments.append(attachment(path: path, mime: "image/jpeg",
                                                  data: imageData, itemId: item.id,
                                                  pageIndex: index))
                    let result = try await ocr.recognize(imageData)
                    rawText += result.text + "\n"
                }
            }
        }
        #endif
        try saveAttachments(attachments)
        return try await finish(item: &item, rawText: rawText)
    }

    // MARK: - internals

    private func finish(item: inout Item, rawText: String) async throws -> Item {
        item.rawText = rawText
        let normalized = Self.normalizedText(rawText)
        if normalized.isEmpty {
            item.status = .needsReview
            item.updatedAt = now()
            try repo.update(item)
            return item
        }
        let hash = Self.sha256Hex(Data(normalized.utf8))
        item.contentHash = hash
        if let existing = try repo.item(contentHash: hash), existing.id != item.id {
            item.duplicateOf = existing.id
            item.kind = existing.kind
            item.title = existing.title
            item.summary = existing.summary
            item.status = existing.status
            item.updatedAt = now()
            try repo.update(item)
            let fields = try repo.fields(itemId: existing.id).map {
                ExtractedField(id: UUID(), createdAt: now(), updatedAt: now(),
                               deletedAt: nil, deviceId: deviceId, itemId: item.id,
                               key: $0.key, value: $0.value, valueType: $0.valueType,
                               confidence: $0.confidence, origin: $0.origin)
            }
            try repo.setFields(itemId: item.id, fields)
            return item
        }
        item.updatedAt = now()
        try repo.update(item)
        try await queue.enqueueExtract(itemId: item.id)
        return item
    }

    private func newItem(source: ItemSource) -> Item {
        Item(id: UUID(), createdAt: now(), updatedAt: now(), deletedAt: nil,
             deviceId: deviceId, source: source, kind: .document, title: "",
             summary: "", rawText: "", language: nil, status: .captured,
             contentHash: nil, duplicateOf: nil)
    }

    private func attachment(path: String, mime: String, data: Data,
                            itemId: UUID, pageIndex: Int) -> Attachment {
        Attachment(id: UUID(), createdAt: now(), updatedAt: now(), deletedAt: nil,
                   deviceId: deviceId, itemId: itemId, localPath: path, mime: mime,
                   byteSize: data.count, sha256: Self.sha256Hex(data),
                   pageIndex: pageIndex, thumbnailPath: nil, remoteKey: nil)
    }

    private func saveAttachments(_ attachments: [Attachment]) throws {
        guard !attachments.isEmpty else { return }
        try repo.db.queue.write { db in
            for var a in attachments { try a.insert(db) }
        }
    }

    private func saveFile(_ data: Data, itemId: UUID, pageIndex: Int, ext: String = "jpg") throws -> String {
        let dir = filesDir.appendingPathComponent(itemId.uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("\(pageIndex).\(ext)")
        try data.write(to: path)
        return path.path
    }

    static func normalizedText(_ s: String) -> String {
        s.lowercased()
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
