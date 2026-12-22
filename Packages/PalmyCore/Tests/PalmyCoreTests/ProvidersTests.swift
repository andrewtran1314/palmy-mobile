import XCTest
import Foundation
@testable import PalmyCore

final class ProvidersTests: XCTestCase {
    struct StubOCR: OCRProvider {
        let result: OCRResult?
        let error: Error?
        func recognize(_ image: Data) async throws -> OCRResult {
            if let error { throw error }
            return result!
        }
    }

    struct TestError: Error {}

    func testRouterUsesOnDeviceWhenConfident() async throws {
        let onDevice = StubOCR(result: OCRResult(text: "hi", confidence: 0.9), error: nil)
        let cloud = StubOCR(result: OCRResult(text: "cloud", confidence: 0.99), error: nil)
        let router = OCRRouter(onDevice: onDevice, cloud: cloud, threshold: 0.6)
        let r = try await router.recognize(Data())
        XCTAssertEqual(r.text, "hi")
    }

    func testRouterFallsBackToCloudBelowThreshold() async throws {
        let onDevice = StubOCR(result: OCRResult(text: "blurry", confidence: 0.4), error: nil)
        let cloud = StubOCR(result: OCRResult(text: "clear", confidence: 0.9), error: nil)
        let router = OCRRouter(onDevice: onDevice, cloud: cloud, threshold: 0.6)
        let r = try await router.recognize(Data())
        XCTAssertEqual(r.text, "clear")
    }

    func testRouterReturnsOnDeviceWhenCloudThrows() async throws {
        let onDevice = StubOCR(result: OCRResult(text: "blurry", confidence: 0.4), error: nil)
        let cloud = StubOCR(result: nil, error: TestError())
        let router = OCRRouter(onDevice: onDevice, cloud: cloud, threshold: 0.6)
        let r = try await router.recognize(Data())
        XCTAssertEqual(r.text, "blurry")
    }

    final class StubProtocol: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))!
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            do {
                let (res, data) = try Self.handler(request)
                client?.urlProtocol(self, didReceive: res, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
            }
        }
        override func stopLoading() {}
    }

    private func stubSession(_ handler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)) -> URLSession {
        StubProtocol.handler = handler
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: config)
    }

    private func httpResponse(_ status: Int, headers: [String: String] = [:]) -> HTTPURLResponse {
        HTTPURLResponse(url: URL(string: "https://proxy.test/v1/extract")!,
                        statusCode: status, httpVersion: nil, headerFields: headers)!
    }

    func testProxyMapsHTTP429ToRateLimited() async {
        let session = stubSession { _ in
            (self.httpResponse(429, headers: ["Retry-After": "60"]), Data())
        }
        let proxy = ProxyExtractionProvider(
            baseURL: URL(string: "https://proxy.test")!,
            deviceToken: { "tok" },
            session: session
        )
        do {
            _ = try await proxy.extract(text: "x", locale: Locale(identifier: "en_US"), source: nil)
            XCTFail("should throw")
        } catch let e as ProviderError {
            guard case .rateLimited(let retryAfter) = e else {
                return XCTFail("wrong error \(e)")
            }
            XCTAssertEqual(retryAfter, 60)
        } catch { XCTFail("wrong type \(error)") }
    }

    func testQueryParsePreservesTheAIQuotaError() async throws {
        let reset = "2026-12-13T17:00:00Z"
        let session = stubSession { request in
            XCTAssertEqual(request.url?.path, "/v1/parse")
            let body = Data(#"{"error":"quota_exceeded","kind":"ai","resetsAt":"2026-12-13T17:00:00.000Z"}"#.utf8)
            return (self.httpResponse(402), body)
        }
        let proxy = ProxyExtractionProvider(baseURL: URL(string: "https://proxy.test")!,
                                            deviceToken: { "test" }, session: session)
        do {
            _ = try await proxy.parseQuery("coffee", now: Date(), timeZone: .current)
            XCTFail("Quota response should throw")
        } catch ProviderError.quotaExceeded(let kind, let resetsAt) {
            XCTAssertEqual(kind, "ai")
            XCTAssertEqual(resetsAt, ISO8601DateFormatter().date(from: reset))
        }
    }

    func testParseReminderAcceptsNoteOnlyDraft() async throws {
        let session = stubSession { _ in
            let json = """
            {"title":"Mua sữa cho mẹ","anchorFieldKey":null,"offsetSeconds":null,"fireAt":null}
            """.data(using: .utf8)!
            return (self.httpResponse(200), json)
        }
        let proxy = ProxyExtractionProvider(
            baseURL: URL(string: "https://proxy.test")!,
            deviceToken: { "tok" },
            session: session
        )
        let draft = try await proxy.parseReminder("ghi lại đi", now: Date(), timeZone: .current)
        XCTAssertEqual(draft.title, "Mua sữa cho mẹ")
        XCTAssertNil(draft.anchorFieldKey)
        XCTAssertNil(draft.offsetSeconds)
        XCTAssertNil(draft.fireAt)
    }

    func testProxyMapsMalformedJSONToInvalidResponse() async {
        let session = stubSession { _ in
            (self.httpResponse(200), Data("{\"kind\":99}".utf8))
        }
        let proxy = ProxyExtractionProvider(
            baseURL: URL(string: "https://proxy.test")!,
            deviceToken: { "tok" },
            session: session
        )
        do {
            _ = try await proxy.extract(text: "x", locale: Locale(identifier: "en_US"), source: nil)
            XCTFail("should throw")
        } catch let e as ProviderError {
            guard case .invalidResponse = e else {
                return XCTFail("wrong error \(e)")
            }
        } catch { XCTFail("wrong type \(error)") }
    }
}
