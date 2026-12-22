import XCTest
@testable import PalmyCore

final class AppConfigurationTests: XCTestCase {
    func testVersionComparisonIsNumericAndRejectsAmbiguousLabels() throws {
        XCTAssertLessThan(try XCTUnwrap(AppVersion("1.9.9")), try XCTUnwrap(AppVersion("1.10")))
        XCTAssertEqual(AppVersion("1.0"), AppVersion("1"))
        XCTAssertEqual(AppVersion("1")?.canonical, "1.0.0")
        for value in ["", "1..2", "01.2", "1.2.3.4", "1.2beta", "-1", "١.٠"] {
            XCTAssertNil(AppVersion(value), value)
        }
    }

    func testForceUpdateNeverUsesCachedConfigOrBlocksOffline() throws {
        let configuration = try decode("""
            {"minSupportedVersion":"2.1","latestVersion":"2.3","appStoreUrl":"https://apps.apple.com/us/app/palmy/id123"}
            """)
        let current = AppVersion("2.0")
        XCTAssertNotNil(configuration.requiredUpdate(current: current, freshlyFetched: true, online: true))
        XCTAssertNil(configuration.requiredUpdate(current: current, freshlyFetched: false, online: true))
        XCTAssertNil(configuration.requiredUpdate(current: current, freshlyFetched: true, online: false))
        XCTAssertNil(configuration.requiredUpdate(current: AppVersion("2.1.0"), freshlyFetched: true, online: true))
        XCTAssertNil(configuration.requiredUpdate(current: nil, freshlyFetched: true, online: true))
        XCTAssertEqual(configuration.availableUpdate(current: AppVersion("2.1"))?.version.canonical, "2.3.0")
        let unsafe = try decode(#"{"minSupportedVersion":"3","appStoreUrl":"https://apps.apple.com.evil.test/app/id123"}"#)
        XCTAssertNil(unsafe.requiredUpdate(current: current, freshlyFetched: true, online: true))
    }

    func testBilingualNoticeSelectionAndExpiry() throws {
        let configuration = try decode("""
            {"announcement":{"id":"policy","severity":"info","title":{"en":"Policy","vi":"Chính sách"},
              "body":{"en":"Read it","vi":"Đọc"},"expiresAt":"2026-12-21T00:00:00.000Z",
              "ctaLabel":{"en":"Read","vi":"Đọc"},"ctaUrl":"https://palmy.example/privacy/"}}
            """)
        let notice = try XCTUnwrap(configuration.announcement)
        XCTAssertEqual(notice.title.text(locale: Locale(identifier: "vi-VN")), "Chính sách")
        XCTAssertEqual(notice.title.text(locale: Locale(identifier: "fr-FR")), "Policy")
        let expiry = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-21T00:00:00Z"))
        XCTAssertTrue(notice.isActive(at: expiry.addingTimeInterval(-1)))
        XCTAssertFalse(notice.isActive(at: expiry))
        XCTAssertEqual(notice.link?.path, "/privacy")
    }

    private func decode(_ raw: String) throws -> AppConfiguration {
        try JSONDecoder().decode(AppConfiguration.self, from: Data(raw.utf8))
    }
}
