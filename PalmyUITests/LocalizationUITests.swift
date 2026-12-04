import XCTest

/// Vietnamese localization shots. Args are passed by XCTest (simctl launch
/// drops bare flags), so this is the reliable way to pin `-PalmyNow`.
final class LocalizationUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private var shotDir: URL {
        URL(fileURLWithPath: ProcessInfo.processInfo.environment["PALMY_SHOT_DIR"]
            ?? "/Users/chiquang/Documents/workspace/palmy-app/docs/design/shots")
    }

    private func shoot(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        try? shot.pngRepresentation.write(to: shotDir.appendingPathComponent(name))
    }

    /// Today screen in Vietnamese with the fixed demo clock — verifies
    /// localized strings render and dates land on the right weekday.
    func testVietnameseToday() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
            "-PalmyDemoData", "-PalmyNow", "2026-12-03T08:40:00+07:00",
            "-PalmyNoOnboarding", "-PalmyTempStore", "-PalmyNoPasteChip",
        ]
        app.launch()
        XCTAssertTrue(app.staticTexts["Hỏi Palmy hoặc tìm kiếm…"]
            .waitForExistence(timeout: 10))
        // Fixed clock is Thu 3 Dec; the header must show Thursday.
        XCTAssertTrue(app.staticTexts["Thứ Năm, 3 tháng 12"].waitForExistence(timeout: 5))
        shoot("app-today-vi-light.png")
        app.terminate()

        // English counterpart on a fresh temp store.
        app.launchArguments = [
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
            "-PalmyDemoData", "-PalmyNow", "2026-12-03T08:40:00+07:00",
            "-PalmyNoOnboarding", "-PalmyTempStore", "-PalmyNoPasteChip",
        ]
        app.launch()
        XCTAssertTrue(app.staticTexts["Ask Palmy or search…"]
            .waitForExistence(timeout: 10))
        sleep(2)
        shoot("app-today-light.png")
    }
}
