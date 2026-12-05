import Foundation
import PalmyCore

/// Fallback OCR via the Worker proxy (multipart POST /v1/ocr).
public struct CloudOCRProvider: OCRProvider {
    let baseURL: URL
    let deviceToken: @Sendable () async -> String
    let clientKey: String?
    let session: URLSession

    public init(baseURL: URL, deviceToken: @escaping @Sendable () async -> String,
                session: URLSession = .shared, clientKey: String? = nil) {
        self.baseURL = baseURL
        self.deviceToken = deviceToken
        self.clientKey = clientKey
        self.session = session
    }

    public func recognize(_ image: Data) async throws -> OCRResult {
        // Upload the compressed JPEG (≤2048, metadata stripped) — the on-device
        // pass already ran on the original, and 2048 keeps text legible.
        let upload = ImageCompressor.prepare(image)?.stored ?? image
        let boundary = "palmy-\(UUID().uuidString)"
        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"image\"; filename=\"image.jpg\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: image/jpeg\r\n\r\n".data(using: .utf8)!)
        body.append(upload)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        var request = URLRequest(url: baseURL.appendingPathComponent("v1/ocr"))
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue(await deviceToken(), forHTTPHeaderField: "X-Device-Token")
        request.setValue(TimeZone.current.identifier, forHTTPHeaderField: "X-Time-Zone")
        if let clientKey, !clientKey.isEmpty {
            request.setValue(clientKey, forHTTPHeaderField: "X-Palmy-Key")
        }
        request.httpBody = body

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ProviderError.invalidResponse }
        switch http.statusCode {
        case 200: break
        case 401: throw ProviderError.unauthorized
        case 429: throw ProviderError.rateLimited(retryAfter: nil)
        default: throw ProviderError.server(status: http.statusCode)
        }
        struct DTO: Decodable { let text: String; let confidence: Double }
        let dto = try JSONDecoder().decode(DTO.self, from: data)
        return OCRResult(text: dto.text, confidence: dto.confidence)
    }
}
