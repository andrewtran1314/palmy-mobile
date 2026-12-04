import XCTest

/// Editable dates: reminder edit sheet + item "Add date" sheet screenshots.
final class EditableDatesUITests: XCTestCase {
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

    /// Edit sheet opens when tapping a reminder row.
    func testReminderEditSheet() throws {
        let app = XCUIApplication()
        app.launchArguments = baseArgs + ["-PalmyOpenSection", "reminders", "-PalmyEditReminder"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Edit reminder"].waitForExistence(timeout: 15))
        sleep(1)
        shoot("app-reminder-edit-light.png")
        app.terminate()
    }

    /// "Add due date" sheet on a receipt without a dueDate.
    func testItemAddDateSheet() throws {
        let app = XCUIApplication()
        app.launchArguments = baseArgs + ["-PalmyOpenItem", "Highlands Coffee",
                                          "-PalmyOpenAddDate"]
        app.launch()
        if !app.navigationBars["Add due date"].waitForExistence(timeout: 15) {
            print(String(app.debugDescription.prefix(6000)))
            XCTFail("Add due date sheet never appeared")
        }
        sleep(1)
        shoot("app-item-add-date-light.png")
        app.terminate()
    }
}
