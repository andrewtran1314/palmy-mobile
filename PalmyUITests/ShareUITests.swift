import XCTest

/// In-app share sheet (DEBUG -PalmyShareTest) → Palmy extension → toast.
final class ShareUITests: XCTestCase {

    func testShareTextShowsSavedToast() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-PalmyNoOnboarding", "-PalmyShareTest", "-PalmyTempStore", "-PalmyNoPasteChip"]
        app.launch()

        // The app extension only exists inside the share sheet's app row,
        // so waiting for it also proves the sheet is up.
        let palmy = app.cells
            .matching(NSPredicate(format: "label == 'Palmy'")).firstMatch
        XCTAssertTrue(palmy.waitForExistence(timeout: 15), "Palmy not in share sheet")
        palmy.tap()

        XCTAssertTrue(app.staticTexts["Saved to Palmy"].waitForExistence(timeout: 10))

        // Docs artifact: capture the toast while it is visible.
        let shot = XCUIScreen.main.screenshot()
        let path = ProcessInfo.processInfo.environment["PALMY_SHOT_DIR"]
            ?? "/Users/chiquang/Documents/workspace/palmy-app/docs/design/shots"
        try? shot.pngRepresentation.write(
            to: URL(fileURLWithPath: path + "/app-share-saved.png"))
    }
}
