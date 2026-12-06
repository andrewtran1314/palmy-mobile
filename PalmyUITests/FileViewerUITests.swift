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

extension FileViewerUITests {
    /// DEBUG repro (real store): seed a PDF item by driving the UI —
    /// open the item, tap the PDF tile, screenshot the result.
    func testPDFOpenRepro() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PalmyNoOnboarding"]
        app.launch()
        // Library → the seeded item.
        app.buttons["Library"].firstMatch.tap()
        sleep(2)
        // The seeded doc's title is whatever extract produced; find the cell
        // carrying the "PDF" badge and tap it.
        let badge = app.cells.staticTexts["PDF"].firstMatch
        if !badge.exists {
            print("=== A11Y ===")
            print(app.debugDescription)
        }
        XCTAssertTrue(badge.waitForExistence(timeout: 10), "PDF row visible")
        badge.tap()
        let pdfTile = app.buttons["PDF, Original"].firstMatch
        XCTAssertTrue(pdfTile.waitForExistence(timeout: 10), "PDF tile visible")
        let t0 = Date()
        pdfTile.tap()
        // The detail screen behind the cover has its own Share button, so
        // poll for the viewer's own outcomes instead: "Save to Files" chrome
        // (rendered file) or a Retry/error state.
        let save = app.buttons["Save to Files"].firstMatch
        let retry = app.buttons["Retry"].firstMatch
        let deadline = Date().addingTimeInterval(40)
        var openedAt: TimeInterval = -1
        while Date() < deadline {
            if save.exists || retry.exists {
                if openedAt < 0 { openedAt = Date().timeIntervalSince(t0) }
                break
            }
            sleep(1)
        }
        print("=== open elapsed: \(openedAt)s")
        print("=== save=\(save.exists) retry=\(retry.exists)")
        if !save.exists && !retry.exists {
            print("=== VIEWER A11Y ===")
            print(app.debugDescription)
        }
        print(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Downloading' OR label CONTAINS 'offline' OR label CONTAINS 'cloud' OR label CONTAINS 'Sign in'")).debugDescription)
        sleep(8) // let a rendered PDF paint before shooting
        shoot("pdf-open-xctest.png")
        app.terminate()
    }
}
