import XCTest

final class OnboardingUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testOnboardingShowsFeaturesAndDisclosureOnce() {
        for appearance in ["Light", "Dark"] {
            let dark = appearance == "Dark"
            let titles = dark
                ? ["Lưu lại ngay khi vừa nghĩ tới", "Tìm lại điều đã lưu", "Chủ động trước hạn"]
                : ["Save it while it’s fresh", "Find the details later", "Stay ahead of due dates"]
            let app = XCUIApplication()
            let args = launchArguments(appearance: appearance, language: dark ? "vi" : "en")
            app.launchArguments = args + ["-PalmyResetOnboarding"]
            app.launch()

            let primary = app.buttons["onboardingPrimary"]
            let back = app.buttons["onboardingBack"]
            let skip = app.buttons["onboardingSecondary"]
            let tag = appearance.lowercased()
            assertPage(titles[0], in: app)
            XCTAssertTrue(app.staticTexts[dark ? "Nhận dạng giọng nói ngoại tuyến" : "Offline speech"].exists)
            XCTAssertFalse(skip.exists)
            shoot("app-onboarding-1-\(tag)")
            primary.tap()

            assertPage(titles[1], in: app)
            shoot("app-onboarding-2-\(tag)")
            back.tap()
            assertPage(titles[0], in: app)
            primary.tap()
            primary.tap()

            assertPage(titles[2], in: app)
            let disclosure = app.staticTexts["onboardingDisclosure"]
            XCTAssertTrue(disclosure.isHittable)
            XCTAssertTrue(disclosure.label.contains("Palmy Cloud"))
            XCTAssertTrue(disclosure.label.contains(dark ? "âm thanh" : "sends audio"))
            XCTAssertGreaterThanOrEqual(primary.frame.height, 44)
            XCTAssertGreaterThanOrEqual(skip.frame.height, 44)
            shoot("app-onboarding-3-\(tag)")
            skip.tap()
            assertAccountGate(in: app)

            app.terminate()
            app.launchArguments = args
            app.launch()
            assertAccountGate(in: app)
            app.terminate()
        }
    }

    func testNotificationChoiceStillAdvancesToSignIn() {
        let app = XCUIApplication()
        app.launchArguments = launchArguments(appearance: "Light", language: "en") + ["-PalmyOnboarding", "2"]
        app.launch()
        assertPage("Stay ahead of due dates", in: app)
        let allowNotifications = app.buttons["onboardingPrimary"]
        XCTAssertEqual(allowNotifications.label, "Allow notifications")
        allowNotifications.tap()

        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.alerts.firstMatch.buttons["Allow"]
        if allow.waitForExistence(timeout: 4) { allow.tap() }
        assertAccountGate(in: app)
    }

    func testDisclosureCanScrollAtAccessibilityTextSize() {
        let app = XCUIApplication()
        app.launchArguments = launchArguments(appearance: "Dark", language: "en")
            + ["-PalmyOnboarding", "2", "-UIPreferredContentSizeCategoryName",
               "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        assertPage("Stay ahead of due dates", in: app)
        let disclosure = app.staticTexts["onboardingDisclosure"]
        let skip = app.buttons["onboardingSecondary"]
        let scroll = app.scrollViews.firstMatch
        for _ in 0..<4 where !disclosure.isHittable {
            XCTAssertTrue(skip.isHittable)
            scroll.swipeUp()
        }
        XCTAssertTrue(disclosure.isHittable)
        XCTAssertTrue(skip.isHittable)
        skip.tap()
        assertAccountGate(in: app)
    }

    private func launchArguments(appearance: String, language: String) -> [String] {
        ["-AppleLanguages", "(\(language))", "-AppleLocale", language == "vi" ? "vi_VN" : "en_US",
         "-PalmyForce\(appearance)", "-PalmyTempStore", "-PalmyNoPasteChip",
         "-PalmyForceAuthGate", "-PalmySignOut"]
    }

    private func assertPage(_ title: String, in app: XCUIApplication) {
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "identifier == %@ AND label == %@",
                                                            "onboardingTitle", title))
            .firstMatch.waitForExistence(timeout: 10))
    }

    private func assertAccountGate(in app: XCUIApplication) {
        XCTAssertTrue(app.buttons["continueWithEmail"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["onboardingTitle"].exists)
    }

    private func shoot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
