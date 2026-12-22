import XCTest

/// Attachment viewer screenshots: 3-page scan + PDF document.
final class FileViewerUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func shoot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private let baseArgs = [
        "-PalmyDemoData", "-PalmyNow", "2026-12-03T08:40:00+07:00",
        "-PalmyNoOnboarding", "-PalmyTempStore", "-PalmyNoPasteChip",
        "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
    ]

    func testPortraitNoteAttachmentIsCenteredAndCanZoom() {
        for appearance in ["Light", "Dark"] {
            let app = XCUIApplication()
            app.launchArguments = baseArgs + ["-PalmyForce\(appearance)", "-PalmyPortraitNote",
                                             "-PalmyOpenSection", "library"]
            app.launch()
            let search = app.textFields["Search"]
            XCTAssertTrue(search.waitForExistence(timeout: 15))
            search.tap()
            search.typeText("Trung Nguyen")
            let note = app.collectionViews.staticTexts["Mum's coffee order"].firstMatch
            XCTAssertTrue(note.waitForExistence(timeout: 5))
            note.tap()
            let original = app.buttons["openOriginalPhoto"]
            XCTAssertTrue(original.waitForExistence(timeout: 5), app.debugDescription)
            original.tap()

            let image = app.images["attachmentImage"]
            XCTAssertTrue(image.waitForExistence(timeout: 8))
            let close = app.buttons["attachmentClose"]
            let share = app.buttons["attachmentShare"]
            let save = app.buttons["attachmentSave"]
            let centerX = app.windows.firstMatch.frame.midX
            let centerY = (close.frame.midY + save.frame.midY) / 2
            XCTAssertTrue(share.isHittable)
            XCTAssertTrue(save.isHittable)
            XCTAssertGreaterThanOrEqual(save.frame.height, 44)
            XCTAssertEqual(image.frame.midX, centerX, accuracy: 2)
            XCTAssertEqual(image.frame.midY, centerY, accuracy: 2)
            XCTAssertGreaterThan(image.frame.minX, 32)
            XCTAssertLessThan(image.frame.maxY, save.frame.minY)
            shoot("attachment-viewer-\(appearance.lowercased())")

            let originalWidth = image.frame.width
            image.doubleTap()
            let zoomed = NSPredicate { _, _ in image.frame.width > originalWidth * 1.25 }
            expectation(for: zoomed, evaluatedWith: nil)
            waitForExpectations(timeout: 4)
            image.doubleTap()
            let restored = NSPredicate { _, _ in abs(image.frame.width - originalWidth) < 2 }
            expectation(for: restored, evaluatedWith: nil)
            waitForExpectations(timeout: 4)
            XCTAssertEqual(image.frame.midX, centerX, accuracy: 2)
            XCTAssertEqual(image.frame.midY, centerY, accuracy: 2)

            close.tap()
            XCTAssertTrue(original.waitForExistence(timeout: 5))
            app.terminate()
        }
    }

    /// 3-page demo scan → paged viewer with "1 of 3" indicator.
    func testViewerPages() throws {
        let app = XCUIApplication()
        app.launchArguments = baseArgs + ["-PalmyForceLight", "-PalmyOpenItem", "Tax return 2024",
                                          "-PalmyOpenViewer"]
        app.launch()
        XCTAssertTrue(app.staticTexts["1 of 3"].waitForExistence(timeout: 15))
        let image = app.images["attachmentImage"].firstMatch
        XCTAssertTrue(image.waitForExistence(timeout: 5))
        image.swipeLeft()
        XCTAssertTrue(app.staticTexts["2 of 3"].waitForExistence(timeout: 5))
        app.terminate()
    }

    /// Demo PDF → PDFKit viewer.
    func testViewerPDF() throws {
        let app = XCUIApplication()
        app.launchArguments = baseArgs + ["-PalmyForceLight", "-PalmyOpenItem", "Lease agreement",
                                          "-PalmyOpenViewer", "-PalmyOpenPDF"]
        app.launch()
        XCTAssertTrue(app.buttons["Save to Files"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["attachmentTitle"].exists)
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
