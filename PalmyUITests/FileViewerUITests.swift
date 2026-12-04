import XCTest

/// Attachment viewer screenshots: 3-page scan + PDF document.
final class FileViewerUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private var shotDir: URL {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PALMY_SHOT_DIR"]
            ?? "/Users/chiquang/Documents/workspace/palmy-app/docs/design/shots")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func shoot(_ name: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation
            .write(to: shotDir.appendingPathComponent(name))
    }

    private let baseArgs = [
        "-PalmyDemoData", "-PalmyNow", "2026-12-03T08:40:00+07:00",
        "-PalmyNoOnboarding", "-PalmyTempStore", "-PalmyNoPasteChip", "-PalmyForceLight",
    ]

    /// 3-page demo scan → paged viewer with "1 of 3" indicator.
    func testViewerPages() throws {
        let app = XCUIApplication()
        app.launchArguments = baseArgs + ["-PalmyOpenItem", "Tax return 2024",
                                          "-PalmyOpenViewer"]
        app.launch()
        XCTAssertTrue(app.staticTexts["1 of 3"].waitForExistence(timeout: 15))
        sleep(1)
        shoot("app-viewer-light.png")
        app.terminate()
    }

    /// Demo PDF → PDFKit viewer.
    func testViewerPDF() throws {
        let app = XCUIApplication()
        app.launchArguments = baseArgs + ["-PalmyOpenItem", "Lease agreement",
                                          "-PalmyOpenViewer", "-PalmyOpenPDF"]
        app.launch()
        XCTAssertTrue(app.buttons["Save to Files"].waitForExistence(timeout: 15))
        sleep(1)
        shoot("app-viewer-pdf-light.png")
        app.terminate()
    }
}
