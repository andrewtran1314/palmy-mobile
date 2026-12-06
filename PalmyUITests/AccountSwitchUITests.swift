import XCTest

/// Account-switch privacy: a saved note belongs to its account's store —
/// sign out → the gate is back and the shell shows nothing; sign back in
/// → the same account's data returns on the Home tab, at the root.
final class AccountSwitchUITests: XCTestCase {

    /// LocalDebug.xcconfig (gitignored, Debug-only) holds the prod test
    /// account; the same values land in the app's Info.plist.
    private func testCredentials() throws -> (email: String, password: String) {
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

    /// Library → search the unique token → a result row carries it in its
    /// combined accessibility label (title + raw-text snippet + date).
    private func assertNoteVisible(_ app: XCUIApplication, token: String,
                                   timeout: TimeInterval) -> Bool {
        // A keyboard left over from the auth form can cover the search
        // field — wait for it to drop before tapping.
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: app.keyboards.firstMatch)
        waitForExpectations(timeout: 5)
        app.buttons["Library"].tap()
        let search = app.textFields["Search your things…"]
        guard search.waitForExistence(timeout: 10) else { return false }
        // The tap may land while the view is still animating in — retry
        // until the field really takes the keyboard.
        for _ in 0..<3 {
            search.tap()
            if app.keyboards.firstMatch.waitForExistence(timeout: 3) { break }
        }
        search.typeText(token)
        return app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", token))
            .firstMatch.waitForExistence(timeout: timeout)
    }

    func testSignOutHidesDataAndSignInRestoresIt() throws {
        let creds = try testCredentials()
        // Unique token; the AI may retitle the note, so search rawText.
        let token = "T\(UUID().uuidString.prefix(8))"
        let note = "switch note \(token)"

        let app = XCUIApplication()
        let baseArgs = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                        "-PalmyNoOnboarding", "-PalmyTempStore",
                        "-PalmyNoPasteChip", "-PalmyForceAuthGate",
                        "-PalmyTestLogin"]
        app.launchArguments = baseArgs
        app.launch()

        // -PalmyTestLogin signs in through the real backend; the gate
        // cover drops once the session is accepted and the shell mounts.
        let menu = app.buttons["Open menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 30), "signed-in shell")

        // -PalmyOpenType on the FIRST launch would lose the sheet: sign-in
        // completes after applyDebugArgs and the cloudUser reset clears
        // sessionEntry. On relaunch the cached user is restored before the
        // sheet opens, so it stays.
        app.terminate()
        app.launchArguments = baseArgs + ["-PalmyOpenType"]
        app.launch()
        XCTAssertTrue(menu.waitForExistence(timeout: 30), "shell after relaunch")
        let composer = app.textFields["sessionComposer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        composer.tap()
        // The gate cover dismissing can steal the first focus; retry.
        if !app.keyboards.firstMatch.waitForExistence(timeout: 3) {
            composer.tap()
            _ = app.keyboards.firstMatch.waitForExistence(timeout: 3)
        }
        composer.typeText(note)
        let save = app.buttons["sessionSave"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()
        XCTAssertTrue(app.buttons["Undo"].waitForExistence(timeout: 8),
                      "save toast confirms the note landed")

        // The note is searchable in this account's store.
        XCTAssertTrue(assertNoteVisible(app, token: token, timeout: 15),
                      "note saved into the account store")

        // Sign out via Account: drawer → Account → Sign out.
        app.buttons["Home"].tap()
        app.buttons["Open menu"].firstMatch.tap()
        app.buttons["Account"].tap()
        let signOut = app.buttons["accountSignOut"]
        XCTAssertTrue(signOut.waitForExistence(timeout: 10))
        signOut.tap()

        // The mandatory gate returns…
        XCTAssertTrue(app.buttons["continueWithEmail"]
            .waitForExistence(timeout: 15), "auth gate after sign-out")
        // …and the shell behind it shows none of the account's data.
        XCTAssertFalse(app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", token))
            .firstMatch.waitForExistence(timeout: 3),
            "previous account's note must not be visible")

        // Sign back in: Continue with email → type email → Continue →
        // "Welcome back" password step → Sign in.
        app.buttons["continueWithEmail"].tap()
        let emailField = app.textFields["emailField"]
        XCTAssertTrue(emailField.waitForExistence(timeout: 5))
        emailField.tap()
        emailField.typeText(creds.email)
        let cont = app.buttons["emailContinue"]
        XCTAssertTrue(cont.waitForExistence(timeout: 5))
        cont.tap()
        let passwordField = app.secureTextFields["Password"]
        XCTAssertTrue(passwordField.waitForExistence(timeout: 15),
                      "email check routes to the password step")
        passwordField.tap()
        passwordField.typeText(creds.password)
        app.buttons["emailSubmit"].tap()

        // Same account → same store. Lands on the Home tab at the root.
        // The shell mounts under the gate overlay, so wait for the gate's
        // crossfade to fully remove it (its Back button + keyboard linger).
        XCTAssertTrue(app.buttons["Open menu"].firstMatch
            .waitForExistence(timeout: 30), "shell back after re-sign-in")
        // Shell mounts under the gate overlay, so "Open menu" exists while
        // the gate is still up — wait until every gate element (form or
        // success hold) is really gone before checking the shell.
        let gateGone = NSPredicate(format: "exists == false")
        for probe in [app.buttons["continueWithEmail"],
                      app.buttons["emailSubmit"],
                      app.buttons["Back"],
                      app.otherElements["authSuccess"]] {
            expectation(for: gateGone, evaluatedWith: probe)
        }
        waitForExpectations(timeout: 15)
        XCTAssertTrue(app.buttons["Home"].isSelected, "lands on the Home tab")
        XCTAssertFalse(app.buttons["Back"].exists, "no pushed screen behind")
        XCTAssertTrue(assertNoteVisible(app, token: token, timeout: 20),
                      "note restored after re-sign-in")
    }
}
