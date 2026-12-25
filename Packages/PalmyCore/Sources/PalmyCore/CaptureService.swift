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

/// One capture session = exactly one item. The user never picks a type —
/// mixed inputs (typed/dictated text, images, PDFs) land on a single item
/// and the AI enriches it afterwards.
public struct CaptureBundle: Sendable {
    public var text: String
    public var images: [Data]
    public var pdfURLs: [URL]
    public var source: ItemSource
    /// Voice take length, stored as a `durationSeconds` field.
    public var voiceSeconds: Double?
    /// The uncleaned transcript, stored as an `originalText` field when it
    /// differs from `text`.
    public var originalText: String?
    public var includePhotoLocations: Bool

    public init(text: String = "", images: [Data] = [], pdfURLs: [URL] = [],
                source: ItemSource, voiceSeconds: Double? = nil,
                originalText: String? = nil, includePhotoLocations: Bool = false) {
        self.text = text
        self.images = images
        self.pdfURLs = pdfURLs
        self.source = source
        self.voiceSeconds = voiceSeconds
        self.originalText = originalText
        self.includePhotoLocations = includePhotoLocations
    }
}

public struct CaptureService: Sendable {
    let repo: ItemRepository
    let ocr: OCRProvider
    let queue: AIJobQueue
    let deviceId: String
    let filesDir: URL
    let now: @Sendable () -> Date
    let geocode: @Sendable (PhotoLocation) async -> String?

    public init(repo: ItemRepository, ocr: OCRProvider, queue: AIJobQueue,
                deviceId: String, filesDir: URL, now: @escaping @Sendable () -> Date = Date.init,
                geocode: (@Sendable (PhotoLocation) async -> String?)? = nil) {
        self.repo = repo
        self.ocr = ocr
        self.queue = queue
        self.deviceId = deviceId
        self.filesDir = filesDir
        self.now = now
        self.geocode = geocode ?? { await PhotoLocation.reverseGeocode($0) }
    }

    public func capture(images: [Data], source: ItemSource) async throws -> Item {
        var item = newItem(source: source)
        // Item is written before OCR so it exists even offline.
        try repo.insert(item, attachments: [])

        // EXIF GPS survives only when the sender kept it (share sheet
        // "Include Location") — presence implies consent, so always save it.
        let photoLocations = images.enumerated().compactMap { index, data in
            PhotoLocation(imageData: data).map { (index, $0) }
        }
        var attachments: [Attachment] = []
        var texts: [String] = []
        for (index, data) in images.enumerated() {
            // OCR the incoming full-resolution bytes, then store compressed.
            let result = try await ocr.recognize(data)
            texts.append(result.text)
            attachments.append(try storeImage(data, itemId: item.id, pageIndex: index))
        }
        try saveAttachments(attachments)
        let itemId = item.id
        if !photoLocations.isEmpty {
            try repo.insertPhotoLocations(itemId: itemId, photoLocations.map { index, location in
                field(itemId: itemId, key: "\(PhotoLocation.fieldPrefix)\(index)", value: location.storageValue)
            })
            Task(priority: .utility) { await resolvePhotoAddresses(itemId: itemId) }
        }
        return try await finish(item: &item, rawText: texts.joined(separator: "\n"), isPlainNote: false)
    }

    public func capture(text: String, source: ItemSource) async throws -> Item {
        var item = newItem(source: source)
        try repo.insert(item, attachments: [])
        return try await finish(item: &item, rawText: text,
                                isPlainNote: source.isPlainNoteSource || source == .share)
    }

    /// One item out of a whole capture session: text + image pages + PDFs.
    /// Images take page indices 0…n; each PDF keeps its original at a negative
    /// index and any rendered pages live in a high index band, so nothing
    /// collides inside the item's files directory.
    public func capture(bundle: CaptureBundle) async throws -> Item {
        var item = newItem(source: bundle.source)
        try repo.insert(item, attachments: [])

        let photoLocations = bundle.includePhotoLocations ? bundle.images.enumerated().compactMap { index, data in
            PhotoLocation(imageData: data).map { (index, $0) }
        } : []
        var attachments: [Attachment] = []
        var texts: [String] = []
        let text = bundle.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { texts.append(text) }

        for (index, data) in bundle.images.enumerated() {
            let result = try await ocr.recognize(data)
            texts.append(result.text)
            attachments.append(try storeImage(data, itemId: item.id, pageIndex: index))
        }
        for (ordinal, url) in bundle.pdfURLs.enumerated() {
            let parts = try await pdfParts(url, itemId: item.id,
                                           originalIndex: -(ordinal + 1),
                                           pageBase: 1000 * (ordinal + 1))
            attachments.append(contentsOf: parts.attachments)
            if !parts.text.isEmpty { texts.append(parts.text) }
        }
        try saveAttachments(attachments)

        var fields: [ExtractedField] = []
        if let seconds = bundle.voiceSeconds, seconds > 0 {
            fields.append(field(itemId: item.id, key: "durationSeconds",
                                value: String(Int(seconds))))
        }
        if let original = bundle.originalText,
           original.trimmingCharacters(in: .whitespacesAndNewlines) != text,
           !original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            fields.append(field(itemId: item.id, key: "originalText",
                                value: original.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        if !fields.isEmpty { try repo.setFields(itemId: item.id, fields) }
        let itemId = item.id
        if !photoLocations.isEmpty {
            try repo.insertPhotoLocations(itemId: itemId, photoLocations.map { index, location in
                field(itemId: itemId, key: "\(PhotoLocation.fieldPrefix)\(index)", value: location.storageValue)
            })
            Task(priority: .utility) { await resolvePhotoAddresses(itemId: itemId) }
        }

        return try await finish(item: &item, rawText: texts.joined(separator: "\n"),
                                isPlainNote: bundle.source.isPlainNoteSource && attachments.isEmpty)
    }

    public func resolvePhotoAddresses(itemId: UUID) async {
        let fields = (try? repo.fields(itemId: itemId)) ?? []
        var lookedUp: [String: String] = [:]
        for field in fields {
            guard let location = PhotoLocation(field: field), location.address == nil else { continue }
            let address: String?
            if let cached = lookedUp[location.coordinates] {
                address = cached
            } else {
                address = await geocode(location)
                if let address { lookedUp[location.coordinates] = address }
            }
            guard let address, !Task.isCancelled else { continue }
            try? repo.updatePhotoAddress(field, address: address, now: now())
        }
    }

    public func ingestPDF(_ url: URL) async throws -> Item {
        var item = newItem(source: .share)
        try repo.insert(item, attachments: [])
        let parts = try await pdfParts(url, itemId: item.id,
                                       originalIndex: -1, pageBase: 0)
        try saveAttachments(parts.attachments)
        return try await finish(item: &item, rawText: parts.text, isPlainNote: false)
    }

    // MARK: - internals

    private func field(itemId: UUID, key: String, value: String) -> ExtractedField {
        ExtractedField(id: UUID(), createdAt: now(), updatedAt: now(),
                       deletedAt: nil, deviceId: deviceId, itemId: itemId,
                       key: key, value: value, valueType: .text,
                       confidence: 1, origin: .user)
    }

    /// Stores the PDF's original file (at `originalIndex`) and extracts text —
    /// embedded when present, else renders each page and OCRs it (rendered
    /// pages land at `pageBase + index`).
    private func pdfParts(_ url: URL, itemId: UUID, originalIndex: Int,
                          pageBase: Int) async throws -> (attachments: [Attachment], text: String) {
        var rawText = ""
        var attachments: [Attachment] = []
        // Refuse oversized files at the edge — they exceed the cloud cap.
        if let size = (try? FileManager.default
            .attributesOfItem(atPath: url.path)[.size] as? Int) ?? nil,
           size > Limits.maxFileBytes {
            throw CaptureError.fileTooLarge
        }
        #if canImport(PDFKit)
        if let doc = PDFDocument(url: url) {
            if let data = try? Data(contentsOf: url), data.count <= Limits.maxFileBytes {
                let path = try saveFile(data, itemId: itemId, pageIndex: originalIndex, ext: "pdf")
                attachments.append(attachment(path: path, mime: "application/pdf",
                                              data: data, itemId: itemId,
                                              pageIndex: originalIndex))
            }
            let embedded = (0..<doc.pageCount).compactMap { doc.page(at: $0)?.string }
                .joined(separator: "\n")
            if !embedded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                rawText = embedded
            } else {
                for index in 0..<doc.pageCount {
                    guard let page = doc.page(at: index) else { continue }
                    let bounds = page.bounds(for: .mediaBox)
                    #if canImport(UIKit)
                    // 2× the mediaBox for OCR accuracy; prepare() caps storage.
                    let renderer = UIGraphicsImageRenderer(
                        size: CGSize(width: bounds.width * 2, height: bounds.height * 2))
                    let imageData = renderer.jpegData(withCompressionQuality: 0.9) { ctx in
                        UIColor.white.setFill()
                        ctx.fill(CGRect(origin: .zero,
                                        size: CGSize(width: bounds.width * 2,
                                                     height: bounds.height * 2)))
                        ctx.cgContext.scaleBy(x: 2, y: 2)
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
                    let pageIndex = pageBase + index
                    let result = try await ocr.recognize(imageData)
                    rawText += result.text + "\n"
                    attachments.append(try storeImage(imageData, itemId: itemId,
                                                      pageIndex: pageIndex))
                }
            }
        }
        #endif
        return (attachments, rawText)
    }

    public enum CaptureError: Error, Sendable {
        /// Over `Limits.maxFileBytes` (25 MB) — we refuse to process or store it.
        case fileTooLarge
    }

    private func finish(item: inout Item, rawText: String, isPlainNote: Bool) async throws -> Item {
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
        if let existing = try repo.item(contentHash: hash), existing.id != item.id,
           try existing.isPlainNote(hasAttachments: !repo.attachments(itemId: existing.id).isEmpty) == isPlainNote {
            item.duplicateOf = existing.id
            item.kind = isPlainNote ? .note : existing.kind
            item.title = isPlainNote ? NoteFormatter.noteTitle(from: rawText) : existing.title
            item.summary = isPlainNote ? "" : existing.summary
            item.status = isPlainNote ? .ready : existing.status
            item.updatedAt = now()
            try repo.update(item)
            let fields = try repo.fields(itemId: existing.id).filter {
                !PhotoLocation.isLocationKey($0.key) && (!isPlainNote || $0.origin == .user)
            }.map {
                ExtractedField(id: UUID(), createdAt: now(), updatedAt: now(),
                               deletedAt: nil, deviceId: deviceId, itemId: item.id,
                               key: $0.key, value: $0.value, valueType: $0.valueType,
                               confidence: $0.confidence, origin: $0.origin)
            }
            try repo.setFields(itemId: item.id, fields)
            return item
        }
        if isPlainNote {
            item.kind = .note
            item.title = NoteFormatter.noteTitle(from: rawText)
            item.status = .ready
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
                            itemId: UUID, pageIndex: Int,
                            thumbnailPath: String? = nil) -> Attachment {
        Attachment(id: UUID(), createdAt: now(), updatedAt: now(), deletedAt: nil,
                   deviceId: deviceId, itemId: itemId, localPath: path, mime: mime,
                   byteSize: data.count, sha256: Self.sha256Hex(data),
                   pageIndex: pageIndex, thumbnailPath: thumbnailPath, remoteKey: nil)
    }

    /// Compress + write an image page: JPEG ≤2048 with all metadata stripped,
    /// plus a 320 px `<idx>-thumb.jpg` sibling. Undecodable data keeps its
    /// original bytes and gets its real sniffed mime.
    private func storeImage(_ data: Data, itemId: UUID, pageIndex: Int) throws -> Attachment {
        guard let prepared = ImageCompressor.prepare(data) else {
            guard PhotoLocation(imageData: data) == nil else { throw CocoaError(.fileReadCorruptFile) }
            let mime = ImageCompressor.sniffMime(data)
            let path = try saveFile(data, itemId: itemId, pageIndex: pageIndex,
                                    ext: Self.ext(for: mime))
            return attachment(path: path, mime: mime, data: data,
                              itemId: itemId, pageIndex: pageIndex)
        }
        let path = try saveFile(prepared.stored, itemId: itemId, pageIndex: pageIndex)
        let thumbPath = try saveFile(prepared.thumbnail, itemId: itemId,
                                     pageIndex: pageIndex, name: "\(pageIndex)-thumb")
        return attachment(path: path, mime: "image/jpeg", data: prepared.stored,
                          itemId: itemId, pageIndex: pageIndex,
                          thumbnailPath: thumbPath)
    }

    static func ext(for mime: String) -> String {
        switch mime {
        case "image/png": return "png"
        case "image/gif": return "gif"
        case "image/heic": return "heic"
        case "application/pdf": return "pdf"
        default: return "jpg"
        }
    }

    private func saveAttachments(_ attachments: [Attachment]) throws {
        guard !attachments.isEmpty else { return }
        try repo.db.queue.write { db in
            for var a in attachments { try a.insert(db) }
        }
    }

    /// Writes under `<filesDir>/<itemId>/<name>` and returns the path RELATIVE
    /// to filesDir — absolute paths die when the container UUID changes.
    private func saveFile(_ data: Data, itemId: UUID, pageIndex: Int,
                          ext: String = "jpg", name: String? = nil) throws -> String {
        let dir = filesDir.appendingPathComponent(itemId.uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let filename = "\(name ?? String(pageIndex)).\(ext)"
        try data.write(to: dir.appendingPathComponent(filename))
        return Attachment.relativePath(itemId: itemId, name: filename)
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
