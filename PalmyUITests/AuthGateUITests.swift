import XCTest

/// Auth gate screenshots + the chat-style meeting-ask shots.
/// Uses the real backend for email/check and password sign-in via the
/// LocalDebug.xcconfig test account (skipped without it).
final class AuthGateUITests: XCTestCase {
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

    private func credentials() throws -> (email: String, password: String) {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
        let xcconfig = root.appendingPathComponent("Config/LocalDebug.xcconfig")
        guard let text = try? String(contentsOf: xcconfig, encoding: .utf8) else {
            throw XCTSkip("Config/LocalDebug.xcconfig missing — no test account")
        }
        var email = "", password = ""
        for line in text.components(separatedBy: .newlines) {
            let parts = line.components(separatedBy: "=")
            guard parts.count == 2 else { continue }
            let key = parts[0].trimmingCharacters(in: .whitespaces)
            let value = parts[1].trimmingCharacters(in: .whitespaces)
            if key == "PALMY_TEST_EMAIL" { email = value }
            if key == "PALMY_TEST_PASSWORD" { password = value }
        }
        guard !email.isEmpty, !password.isEmpty else {
            throw XCTSkip("PALMY_TEST_* creds empty in LocalDebug.xcconfig")
        }
        return (email, password)
    }

    private func launchGate(style: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-PalmyNoOnboarding", "-PalmyTempStore",
                               "-PalmyNoPasteChip", "-PalmyForceAuthGate",
                               "-PalmySignOut", "-PalmyForce\(style)"]
        app.launch()
        XCTAssertTrue(app.buttons["continueWithEmail"]
            .waitForExistence(timeout: 15), "gate root")
        return app
    }

    /// Gate root + email step + password step (existing account) +
    /// create-account step (new email), in light and dark.
    func testAuthGateScreenshots() throws {
        let creds = try credentials()
        for (style, tag) in [("Light", "light"), ("Dark", "dark")] {
            var app = launchGate(style: style)
            shoot("auth-gate-\(tag).png")

            app.buttons["continueWithEmail"].tap()
            let emailField = app.textFields["emailField"]
            XCTAssertTrue(emailField.waitForExistence(timeout: 5))
            emailField.tap()
            emailField.typeText(creds.email)
            sleep(1)
            shoot("auth-email-step-\(tag).png")
            app.buttons["emailContinue"].tap()
            XCTAssertTrue(app.secureTextFields["Password"]
                .waitForExistence(timeout: 15), "existing account → password")
            sleep(1)
            shoot("auth-password-existing-\(tag).png")

            app.terminate()
            // Fresh launch for the create-account step — the email field
            // keeps old text, so retyping would append.
            app = launchGate(style: style)
            app.buttons["continueWithEmail"].tap()
            let email2 = app.textFields["emailField"]
            XCTAssertTrue(email2.waitForExistence(timeout: 5))
            email2.tap()
            email2.typeText("new-\(UUID().uuidString.prefix(6))@example.com")
            app.buttons["emailContinue"].tap()
            XCTAssertTrue(app.secureTextFields["New password"]
                .waitForExistence(timeout: 15), "new email → create account")
            sleep(1)
            shoot("auth-create-account-\(tag).png")
            app.terminate()
        }
    }

    /// Success hold: real sign-in → "You're in" covers the shell.
    func testAuthSuccessScreenshot() throws {
        let creds = try credentials()
        for (style, tag) in [("Light", "light"), ("Dark", "dark")] {
            let app = launchGate(style: style)
            app.buttons["continueWithEmail"].tap()
            let emailField = app.textFields["emailField"]
            XCTAssertTrue(emailField.waitForExistence(timeout: 5))
            emailField.tap()
            emailField.typeText(creds.email)
            app.buttons["emailContinue"].tap()
            let pw = app.secureTextFields["Password"]
            XCTAssertTrue(pw.waitForExistence(timeout: 15))
            pw.tap()
            pw.typeText(creds.password)
            app.buttons["emailSubmit"].tap()
            // Poll fast — the hold lasts ~0.35–2s.
            let success = app.otherElements["authSuccess"]
            var caught = false
            for _ in 0..<60 where !caught {
                if success.exists {
                    shoot("auth-success-\(tag).png")
                    caught = true
                }
                usleep(50_000)
            }
            if !caught && success.waitForExistence(timeout: 2) {
                shoot("auth-success-\(tag).png")
            }
            XCTAssertTrue(app.buttons["Open menu"].firstMatch
                .waitForExistence(timeout: 30), "shell after sign-in")
            app.terminate()
        }
    }

    /// Chat-style ask sheet: two rounds with citations + action row,
    /// plus the thinking state, in light and dark.
    func testMeetingAskChatScreenshots() throws {
        for (style, tag) in [("Light", "light"), ("Dark", "dark")] {
            let app = XCUIApplication()
            app.launchArguments = ["-PalmyNoOnboarding", "-PalmyTempStore",
                                   "-PalmyNoPasteChip", "-PalmyDemoMeeting",
                                   "-PalmyFakeMeetingAsk",
                                   "-PalmyOpenSection", "notetaker",
                                   "-PalmyNow", "2026-12-03T08:40:00+07:00",
                                   "-PalmyForce\(style)"]
            app.launch()
            XCTAssertTrue(app.buttons["newMeeting"].waitForExistence(timeout: 15))
            app.staticTexts["Q1 budget review"].firstMatch.tap()
            let chip = app.buttons["What did we decide about marketing spend?"]
            XCTAssertTrue(chip.waitForExistence(timeout: 8))
            chip.tap()
            // Thinking state — poll fast; the fake answers after ~0.7s.
            let thinking = app.otherElements["thinkingBubble"]
            var shotThinking = false
            for _ in 0..<40 where !shotThinking {
                if thinking.exists {
                    // Let it scroll into view before shooting.
                    usleep(400_000)
                    shoot("meeting-ask-thinking-\(tag).png")
                    shotThinking = true
                }
                usleep(50_000)
            }
            if !shotThinking { shoot("meeting-ask-thinking-\(tag).png") }
            XCTAssertTrue(app.staticTexts.matching(
                NSPredicate(format: "label CONTAINS 'ship the beta on Friday'"))
                .firstMatch.waitForExistence(timeout: 10))
            // Second round via a follow-up chip → real chat transcript.
            let follow = app.buttons["Who owns the launch email?"].firstMatch
            if follow.waitForExistence(timeout: 5) {
                follow.tap()
                XCTAssertTrue(app.staticTexts.matching(
                    NSPredicate(format: "label CONTAINS 'Who owns the launch email?'"))
                    .firstMatch.waitForExistence(timeout: 5))
                sleep(3)
            }
            shoot("meeting-ask-chat-\(tag).png")
            app.terminate()
        }
    }
}
