import XCTest
@testable import PalmyCore

final class SmokeTests: XCTestCase {
    func testCoreLoads() {
        XCTAssertEqual(PalmyCore.version, "0.1.0")
    }
}
