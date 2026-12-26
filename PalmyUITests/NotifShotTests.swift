import XCTest

/// DEBUG: grants notification permission, fires -PalmyNotifDemo's six
/// sample notifications (real NotificationCopy payloads) and captures
/// screenshots as XCTAttachments at each stage: foreground banner,
/// lock-screen stack, long-press expanded bill, expanded plain reminder.
final class NotifShotTests: XCTestCase {
    func testStandaloneReminderDeliversAndOpensItsEditSheet() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-PalmyNoOnboarding", "-PalmyTempStore", "-PalmyAuditReminderDelivery"]
        app.launch()

        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.buttons["Allow"]
        if allow.waitForExistence(timeout: 4) { allow.tap() }
        let banner = springboard.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS[c] %@", "Call Linh after lunch")).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 14))
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "reminder-system-notification"
        attachment.lifetime = .keepAlways
        add(attachment)
        banner.tap()
        // Tapping the notification lands on the action card first —
        // Done/Snooze up front, Edit one level deeper.
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Snooze 1 hour"].exists)
        app.buttons["Edit reminder"].tap()
        XCTAssertTrue(app.navigationBars["Edit reminder"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.textFields["Reminder"].exists)
    }

    private var shotDir: URL {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PALMY_SHOT_DIR"]
            ?? "/Users/chiquang/Documents/workspace/palmy-app/docs/design/shots")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func shot(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        try? shot.pngRepresentation.write(
            to: shotDir.appendingPathComponent("\(name).png"))
    }

    /// Open the expanded long-look for the notification containing `text`:
    /// swipe left on the card → "Options" → "View". Falls back to a
    /// long-press when the swipe doesn't reveal the buttons.
    private func expand(_ text: String, in springboard: XCUIApplication) {
        let el = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS[c] %@", text))
            .firstMatch
        guard el.waitForExistence(timeout: 4) else {
            springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.78))
                .press(forDuration: 2.0)
            return
        }
        // Press-and-hold on the cell (drag back onto itself keeps the press
        // from becoming a swipe) — iOS shows the peek preview with actions.
        let center = el.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.press(forDuration: 2.4, thenDragTo: center)
    }

    private func runDemo(lang: String) {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(\(lang))",
                               "-AppleLocale", lang == "vi" ? "vi_VN" : "en_US",
                               "-PalmyNoOnboarding", "-PalmyTempStore",
                               "-PalmyTestLogin", "-PalmyNotifDemo"]
        app.launch()

        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.buttons["Allow"]
        if allow.waitForExistence(timeout: 5) { allow.tap() }

        // First notification fires ~3s after scheduling; foreground banner
        // auto-dismisses after a few seconds so shoot early.
        sleep(4)
        shot(lang == "vi" ? "notif-banner-vi" : "notif-banner-bill")

        // All six deliver by ~21s; background and open Notification Center.
        XCUIDevice.shared.press(.home)
        sleep(16)
        let top = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.0))
        let mid = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
        top.press(forDuration: 0.05, thenDragTo: mid)
        sleep(3)
        // Expand the collapsed group stack so every notification is visible.
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.78)).tap()
        sleep(1)
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)).tap()
        sleep(1)
        shot(lang == "vi" ? "notif-lock-stack-vi" : "notif-lock-stack")

        // Long-press the bill → expanded long look with subtitle, body,
        // thumbnail and the category actions.
        expand(lang == "vi" ? "Hóa đơn nước" : "Water bill", in: springboard)
        sleep(1)
        if lang != "vi" { shot("notif-expanded-bill") }
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap()
        sleep(1)

        // Plain reminder without a linked item (body = due time) — it sits in
        // a lower group, so scroll the center down to reveal it.
        springboard.swipeUp()
        sleep(1)
        expand(lang == "vi" ? "Gọi mẹ" : "Call mom", in: springboard)
        sleep(2)
        if lang != "vi" { shot("notif-reminder-plain") }
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap()
        sleep(1)
    }

    func testDeliverDemoNotificationsEn() { runDemo(lang: "en") }
    func testDeliverDemoNotificationsVi() { runDemo(lang: "vi") }
}
