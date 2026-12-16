import Foundation
import PalmyCore

/// HTTP SyncTransport against the deployed Worker. Every request carries
/// X-Palmy-Key + the Bearer session; 401 session_invalid → SyncError.
final class PalmyCloudTransport: SyncTransport, @unchecked Sendable {
    let baseURL: URL
    let clientKey: String?
    let sessionTokenProvider: @Sendable () -> String?
    let session: URLSession

    init(baseURL: URL, clientKey: String?,
         sessionTokenProvider: @escaping @Sendable () -> String?,
         session: URLSession = .shared) {
        self.baseURL = baseURL
        self.clientKey = clientKey
        self.sessionTokenProvider = sessionTokenProvider
        self.session = session
    }

    private func request(_ path: String, method: String) -> URLRequest {
        // appendingPathComponent would percent-encode the "?" — paths may
        // carry a query string, so split manually.
        let url: URL
        if let q = path.firstIndex(of: "?") {
            let base = baseURL.appendingPathComponent(String(path[..<q]))
            url = URL(string: base.absoluteString + path[q...]) ?? base
        } else {
            url = baseURL.appendingPathComponent(path)
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue(TimeZone.current.identifier, forHTTPHeaderField: "X-Time-Zone")
        if let key = clientKey, !key.isEmpty {
            req.setValue(key, forHTTPHeaderField: "X-Palmy-Key")
        }
        if let token = sessionTokenProvider(), !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return req
    }

    /// Only a 401 `session_invalid` ends the session; other 401s (e.g. a
    /// rotated client key) are plain failures so they never sign the user out.
    private func check(_ res: URLResponse, _ body: Data? = nil) throws {
        guard let http = res as? HTTPURLResponse else { throw SyncError.http(0) }
        if http.statusCode == 401 {
            struct ErrorReply: Decodable { let error: String }
            if let body, let reply = try? JSONDecoder().decode(ErrorReply.self, from: body),
               reply.error == "session_invalid" {
                throw SyncError.sessionInvalid
            }
            throw SyncError.http(401)
        }
        if http.statusCode == 429 {
            throw SyncError.rateLimited(retryAfter: http
                .value(forHTTPHeaderField: "Retry-After")
                .flatMap(TimeInterval.init))
        }
        guard (200..<300).contains(http.statusCode) else {
            throw SyncError.http(http.statusCode)
        }
    }

    func push(_ records: [SyncedRecord]) async throws -> PushReply {
        var req = request("/v1/sync/push", method: "POST")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(["records": records])
        let (data, res) = try await session.data(for: req)
        try check(res, data)
        return try JSONDecoder().decode(PushReply.self, from: data)
    }

    func pull(cursor: Int64, limit: Int) async throws -> PullReply {
        let req = request("/v1/sync/pull?cursor=\(cursor)&limit=\(limit)", method: "GET")
        let (data, res) = try await session.data(for: req)
        try check(res, data)
        return try JSONDecoder().decode(PullReply.self, from: data)
    }

    func putFile(attachmentId: String, thumb: Bool, data: Data,
                 mime: String, sha256: String) async throws {
        var req = request("/v1/files/\(attachmentId)\(thumb ? "/thumb" : "")",
                          method: "PUT")
        req.setValue(mime, forHTTPHeaderField: "x-file-mime")
        req.setValue(sha256, forHTTPHeaderField: "x-file-sha256")
        let (body, res) = try await session.upload(for: req, from: data)
        try check(res, body)
    }

    func getFile(attachmentId: String, thumb: Bool) async throws -> Data {
        let req = request("/v1/files/\(attachmentId)\(thumb ? "/thumb" : "")",
                          method: "GET")
        let (data, res) = try await session.data(for: req)
        try check(res, data)
        return data
    }

    /// `POST /v1/files/status` — per-attachment cloud state: whether the
    /// Free-plan copy is available, expiring (with a date) or expired.
    func fileStatuses(ids: [String]) async throws -> [String: FileCloudStatus]? {
        var req = request("/v1/files/status", method: "POST")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(["ids": ids])
        let (data, res) = try await session.data(for: req)
        try check(res, data)
        return try JSONDecoder().decode([String: FileCloudStatus].self, from: data)
    }

    /// Streaming variant — writes chunks to `dest` and reports bytes received
    /// so viewers can show determinate progress.
    func getFile(attachmentId: String, thumb: Bool, to dest: URL,
                 progress: (@Sendable (Int64) -> Void)?) async throws {
        let req = request("/v1/files/\(attachmentId)\(thumb ? "/thumb" : "")",
                          method: "GET")
        let (bytes, res) = try await session.bytes(for: req)
        try check(res)
        FileManager.default.createFile(atPath: dest.path, contents: nil)
        let handle = try FileHandle(forWritingTo: dest)
        var received: Int64 = 0
        do {
            var buffer = Data()
            buffer.reserveCapacity(1 << 16)
            for try await byte in bytes {
                buffer.append(byte)
                if buffer.count >= (1 << 16) {
                    try handle.write(contentsOf: buffer)
                    received += Int64(buffer.count)
                    buffer.removeAll(keepingCapacity: true)
                    progress?(received)
                }
            }
            if !buffer.isEmpty {
                try handle.write(contentsOf: buffer)
                received += Int64(buffer.count)
            }
        } catch {
            try? handle.close()
            throw error
        }
        try handle.close()
        progress?(received)
    }
}
