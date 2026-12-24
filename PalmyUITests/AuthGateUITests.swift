import XCTest

/// Auth gate screenshots + the chat-style meeting-ask shots.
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

    private func launchGate(style: String, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-PalmyNoOnboarding", "-PalmyTempStore",
                               "-PalmyNoPasteChip", "-PalmyForceAuthGate",
                               "-PalmySignOut", "-PalmyForce\(style)"] + extra
        app.launch()
        XCTAssertTrue(app.buttons["continueWithEmail"]
            .waitForExistence(timeout: 15), "gate root")
        return app
    }

    func testSignInCoversHomeUntilStoreReadyAndSwitchesLanguageInSettings() {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-palmy.appLanguage", "system",
                               "-PalmyNoOnboarding", "-PalmyTempStore", "-PalmyNoPasteChip",
                               "-PalmyForceAuthGate", "-PalmySignOut", "-PalmyStubSignIn", "-PalmyForceLight"]
        app.launch()
        let google = app.buttons["continueWithGoogle"]
        let home = app.buttons["Open menu"].firstMatch
        XCTAssertTrue(google.waitForExistence(timeout: 10))
        XCTAssertFalse(home.exists, "Signed-out screens must not expose the shell")
        google.tap()
        let success = app.staticTexts.matching(NSPredicate(format: "label == %@", "You're in")).firstMatch
        XCTAssertTrue(success.waitForExistence(timeout: 5))
        XCTAssertFalse(home.exists, "A session must not expose the shell while the new store is preparing")
        let gateShot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        gateShot.name = "auth-store-readying"
        gateShot.lifetime = .keepAlways
        add(gateShot)
        XCTAssertTrue(home.waitForExistence(timeout: 10))
        XCTAssertFalse(success.exists)
        home.tap()
        app.buttons["Settings"].tap()

        // In-app language switch: pick Tiếng Việt — it applies on next
        // launch (AppleLanguages + CFBundle cache can't flip at runtime).
        let language = app.descendants(matching: .any)["settingsLanguage"].firstMatch
        XCTAssertTrue(language.waitForExistence(timeout: 5))
        language.tap()
        let vietnamese = app.buttons["Tiếng Việt"].firstMatch
        XCTAssertTrue(vietnamese.waitForExistence(timeout: 5))
        vietnamese.tap()
        let hint = app.staticTexts["Palmy switches to the new language the next time you open it."]
        XCTAssertTrue(hint.waitForExistence(timeout: 5))
        let postPick = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        postPick.name = "language-post-pick"
        postPick.lifetime = .keepAlways
        add(postPick)
        app.terminate()

        // Relaunch → Vietnamese everywhere. No -AppleLanguages arg this
        // time: the stored `palmy.appLanguage` override must win.
        app.launchArguments = ["-PalmyNoOnboarding", "-PalmyTempStore", "-PalmyNoPasteChip",
                               "-PalmyStubSignIn", "-PalmyForceLight"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Hỏi Palmy hoặc tìm kiếm…"]
            .waitForExistence(timeout: 20),
                      "language override must apply on next launch")
    }

    func testEmailCodeFlowInLightAndDark() {
        for (style, tag) in [("Light", "light"), ("Dark", "dark")] {
            let app = launchGate(style: style, extra: ["-PalmyStubEmailCode"])
            XCTAssertTrue(app.staticTexts["Less to remember."].exists)
            XCTAssertTrue(app.buttons["continueWithApple"].exists)
            XCTAssertTrue(app.buttons["continueWithGoogle"].exists)
            attachShot("otp-gate-\(tag)")
            app.buttons["continueWithEmail"].tap()
            let emailField = app.textFields["emailField"]
            XCTAssertTrue(emailField.waitForExistence(timeout: 5))
            emailField.tap()
            emailField.typeText("reader@example.test")
            app.buttons["emailContinue"].tap()
            let field = app.textFields["emailCodeField"]
            let verify = app.buttons["verifyEmailCode"]
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            XCTAssertFalse(verify.isEnabled)
            XCTAssertFalse(app.buttons["resendEmailCode"].isEnabled)
            XCTAssertFalse(app.buttons["Open menu"].exists)
            attachShot("otp-verify-\(tag)")
            field.tap()
            field.typeText("654321")
            verify.tap()
            XCTAssertTrue(app.staticTexts["That code doesn’t match. Try the latest code from your email."]
                .waitForExistence(timeout: 5))
            field.tap()
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 6) + "012345")
            verify.tap()
            XCTAssertTrue(app.buttons["Open menu"].firstMatch.waitForExistence(timeout: 15))
            app.terminate()
        }
    }

    func testExistingPasswordRouteUsesReviewAccount() throws {
        let creds = try credentials()
        let app = launchGate(style: "Light")
        app.buttons["continueWithEmail"].tap()
        let emailField = app.textFields["emailField"]
        XCTAssertTrue(emailField.waitForExistence(timeout: 5))
        emailField.tap()
        emailField.typeText(creds.email)
        app.buttons["existingPassword"].tap()
        XCTAssertTrue(app.secureTextFields["Password"].waitForExistence(timeout: 5))
        app.terminate()

        app.launchArguments += ["-PalmyTestLogin"]
        app.launch()
        XCTAssertTrue(app.buttons["Open menu"].firstMatch.waitForExistence(timeout: 25))
    }

    private func attachShot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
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
