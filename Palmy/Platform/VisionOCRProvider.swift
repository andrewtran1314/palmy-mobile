import Foundation
import Vision
import PalmyCore

/// On-device OCR via VNRecognizeTextRequest (.accurate, vi + en when supported).
public struct VisionOCRProvider: OCRProvider {
    public init() {}

    public func recognize(_ image: Data) async throws -> OCRResult {
        try await withCheckedThrowingContinuation { cont in
            let request = VNRecognizeTextRequest { req, error in
                if let error {
                    cont.resume(throwing: error)
                    return
                }
                let observations = (req.results as? [VNRecognizedTextObservation]) ?? []
                var lines: [String] = []
                var confidences: [Float] = []
                for obs in observations {
                    if let top = obs.topCandidates(1).first {
                        lines.append(top.string)
                        confidences.append(top.confidence)
                    }
                }
                let mean = confidences.isEmpty ? 0 : Double(confidences.reduce(0, +)) / Double(confidences.count)
                cont.resume(returning: OCRResult(text: lines.joined(separator: "\n"), confidence: mean))
            }
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            let supported = (try? VNRecognizeTextRequest.supportedRecognitionLanguages(
                for: .accurate, revision: VNRecognizeTextRequestRevision3)) ?? []
            var langs = ["en-US"]
            if supported.contains("vi-VN") { langs.insert("vi-VN", at: 0) }
            request.recognitionLanguages = langs

            let handler = VNImageRequestHandler(data: image)
            do {
                try handler.perform([request])
            } catch {
                cont.resume(throwing: error)
            }
        }
    }
}
