import XCTest
import ImageIO

/// Final-audit screenshot pass (Task 16 Step 3). Run once per simulator:
///   PALMY_SHOT_DIR=<dir> xcodebuild test -only-testing:PalmyUITests/AuditUITests
/// Every screen is shot in light and dark via -UIUserInterfaceStyle.
final class AuditUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private var shotDir: URL {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PALMY_SHOT_DIR"]
            ?? "/Users/chiquang/Documents/workspace/palmy-app/docs/design/shots/final")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func shoot(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        try? shot.pngRepresentation.write(to: shotDir.appendingPathComponent(name))
    }

    private let baseArgs = [
        "-PalmyDemoData", "-PalmyNow", "2026-12-03T08:40:00+07:00",
        "-PalmyNoOnboarding", "-PalmyTempStore", "-PalmyNoPasteChip",
    ]

    private func launch(_ extra: [String], style: String) -> XCUIApplication {
        let app = XCUIApplication()
        // -UIUserInterfaceStyle isn't honoured by this app build; the DEBUG
        // arg applies .preferredColorScheme instead.
        app.launchArguments = baseArgs + extra + ["-PalmyForce\(style)"]
        app.launch()
        return app
    }

    func testLandingScreenshots() {
        let locale = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        let home = launch(locale + ["-PalmyOpenSection", "home"], style: "Light")
        XCTAssertTrue(home.buttons["Ask Palmy or search"].waitForExistence(timeout: 15))
        for tab in ["Home", "Library", "Capture", "Notetaker"] {
            XCTAssertTrue(home.buttons[tab].isHittable, tab)
        }
        attachLandingScreenshot("home")

        home.buttons["Capture"].tap()
        XCTAssertTrue(home.staticTexts["Tap to talk or type"].waitForExistence(timeout: 8))
        XCTAssertTrue(home.buttons["sessionSave"].isHittable)
        attachLandingScreenshot("capture")
        home.terminate()

        let notetaker = launch(locale + ["-PalmyDemoMeeting", "-PalmyOpenSection", "notetaker"], style: "Light")
        let meeting = notetaker.staticTexts["Q1 budget review"].firstMatch
        XCTAssertTrue(meeting.waitForExistence(timeout: 15))
        meeting.tap()
        let summary = notetaker.buttons["meetingTab-summary"]
        XCTAssertTrue(summary.waitForExistence(timeout: 8))
        XCTAssertTrue(summary.isSelected)
        XCTAssertTrue(notetaker.buttons["meetingResume"].isHittable)
        attachLandingScreenshot("meeting")
        notetaker.terminate()

        let ask = launch(locale + ["-PalmyFakeAsk", "Coffee spending in November"], style: "Light")
        XCTAssertTrue(ask.navigationBars["Ask Palmy"].waitForExistence(timeout: 15))
        XCTAssertTrue(ask.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "receipts"))
            .firstMatch.waitForExistence(timeout: 15))
        attachLandingScreenshot("ask")
    }

    private func attachLandingScreenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "landing-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testDictateCopiesAndCanStartAgainInLightAndDark() {
        let transcript = "The train leaves at noon."
        for (style, language) in [("Light", "en"), ("Dark", "vi")] {
            let app = launch(["-AppleLanguages", "(\(language))", "-PalmyOpenDictate",
                              "-PalmyFakeTranscript", transcript, "-PalmyDictateStyle", "asSpoken"], style: style)
            let done = app.buttons["dictateDone"]
            XCTAssertTrue(done.waitForExistence(timeout: 12))
            expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: done)
            waitForExpectations(timeout: 10)
            done.tap()
            let again = app.buttons["dictateAgain"]
            XCTAssertTrue(again.waitForExistence(timeout: 8))
            XCTAssertTrue(app.staticTexts[transcript].exists)
            XCTAssertTrue(app.staticTexts[language == "vi" ? "Đã sao chép — dán vào bất cứ đâu" : "Copied — paste it anywhere"].exists)
            attachLandingScreenshot("mobile-audit-dictate-\(style.lowercased())")
            again.tap()
            XCTAssertTrue(done.waitForExistence(timeout: 8))
            app.terminate()
        }
    }

    func testPaywallWithoutConfiguredPurchasesInLightAndDark() {
        for (style, language) in [("Light", "en"), ("Dark", "vi")] {
            let app = launch(["-AppleLanguages", "(\(language))", "-PalmyOpenSection", "paywall",
                              "-PalmyDisablePurchases"], style: style)
            let monthly = app.buttons["paywallMonthly"]
            let annual = app.buttons["paywallAnnual"]
            XCTAssertTrue(annual.waitForExistence(timeout: 12))
            XCTAssertTrue(annual.isSelected)
            monthly.tap()
            XCTAssertTrue(monthly.isSelected)
            XCTAssertFalse(annual.isSelected)
            XCTAssertTrue(app.staticTexts[language == "vi" ? "Ghi chú cuộc họp" : "Notetaker"].firstMatch.exists)
            attachLandingScreenshot("mobile-audit-paywall-\(style.lowercased())")
            let restore = app.buttons["paywallRestore"]
            for _ in 0..<4 where !restore.isHittable { app.swipeUp() }
            XCTAssertTrue(restore.exists)
            XCTAssertFalse(restore.isEnabled)
            XCTAssertFalse(app.buttons["paywallContinue"].isEnabled)
            XCTAssertFalse(app.activityIndicators.firstMatch.exists)
            app.terminate()
        }
    }

    func testOwnerNoticesAndRequiredUpdateInLightAndDark() throws {
        let id = UUID().uuidString
        let store = "https://apps.apple.com/us/app/palmy/id123456789"
        for style in ["Light", "Dark"] {
            let vi = style == "Dark"
            let language = vi ? "(vi)" : "(en)"
            let version = "9.\(Int.random(in: 100...99_999)).\(vi ? 2 : 1)"
            let app = XCUIApplication()
            app.launchArguments = baseArgs + ["-PalmyOpenSection", "home", "-PalmyForce\(style)",
            "-AppleLanguages", language, "-AppleLocale", vi ? "vi_VN" : "en_US"]
            app.launchEnvironment["PALMY_APP_CONFIG_FIXTURE"] = """
                {"minSupportedVersion":null,"latestVersion":"\(version)","appStoreUrl":"\(store)",
                 "announcement":{"id":"\(id)-\(style)","severity":"info",
                   "title":{"en":"A clearer privacy policy","vi":"Chính sách quyền riêng tư rõ ràng hơn"},
                   "body":{"en":"See how Palmy handles locations you choose to save.",
                           "vi":"Xem cách Palmy xử lý vị trí bạn chọn lưu."},
                   "ctaLabel":{"en":"Read the policy","vi":"Đọc chính sách"},
                   "ctaUrl":"https://palmy.example/privacy/"}}
                """
            app.launch()
            let notice = app.staticTexts[vi ? "Chính sách quyền riêng tư rõ ràng hơn" : "A clearer privacy policy"]
            XCTAssertTrue(notice.waitForExistence(timeout: 12))
            XCTAssertTrue(app.descendants(matching: .any)["homeNoticeLink"].firstMatch.isHittable)
            attachLandingScreenshot("home-notice-\(style.lowercased())")
            app.buttons["homeNoticeDismiss"].tap()
            XCTAssertFalse(notice.exists)
            let updateTitle = app.staticTexts[vi ? "Đã có bản Palmy mới" : "Palmy update available"]
            XCTAssertTrue(updateTitle.waitForExistence(timeout: 5))
            app.buttons["homeNoticeDismiss"].tap()
            XCTAssertFalse(updateTitle.exists)
            app.terminate()
            app.launch()
            let ask = app.staticTexts[vi ? "Hỏi Palmy hoặc tìm kiếm…" : "Ask Palmy or search…"]
            let header = app.buttons[vi ? "Mở menu" : "Open menu"]
            XCTAssertTrue(ask.waitForExistence(timeout: 8))
            XCTAssertFalse(notice.exists)
            XCTAssertFalse(updateTitle.exists)
            app.terminate()

            app.launchEnvironment["PALMY_APP_CONFIG_FIXTURE"] = """
                {"minSupportedVersion":"9","latestVersion":"9","appStoreUrl":"\(store)","announcement":null}
                """
            app.launch()
            XCTAssertTrue(app.staticTexts["requiredUpdateTitle"].waitForExistence(timeout: 12))
            XCTAssertTrue(app.descendants(matching: .any)["requiredUpdateLink"].firstMatch.isHittable)
            XCTAssertFalse(ask.exists)
            XCTAssertFalse(header.exists)
            attachLandingScreenshot("required-update-\(style.lowercased())")
            app.terminate()
        }
    }

    func testPlainNoteKeepsContentAndShowsOnlyUserSummary() {
        for style in ["Light", "Dark"] {
            let app = launch(["-PalmyLegacyNoteDemo", "-PalmyOpenItem", "Incorrect bill title",
                              "-AppleLanguages", "(en)", "-AppleLocale", "en_US"], style: style)
            XCTAssertTrue(app.staticTexts["Weekend market"].firstMatch.waitForExistence(timeout: 12))
            XCTAssertTrue(app.staticTexts["Bring a tote and pick up the order at stall 214."].exists)
            XCTAssertTrue(app.staticTexts["2 kg jasmine rice"].exists)
            XCTAssertTrue(app.staticTexts["Pickup code: `HN-0042`"].exists)
            XCTAssertFalse(app.staticTexts["Incorrect AI summary"].exists)
            XCTAssertFalse(app.staticTexts["Amount"].exists)
            XCTAssertFalse(app.buttons["field-dueDate"].exists)
            XCTAssertFalse(app.buttons["Mark paid"].exists)
            XCTAssertFalse(app.staticTexts["Summary"].exists)

            app.buttons["Edit note"].tap()
            let editor = app.descendants(matching: .any)["noteSummaryEditor"].firstMatch
            XCTAssertTrue(editor.waitForExistence(timeout: 5))
            editor.tap()
            editor.typeText("Pick up rice and mangoes at stall 214.")
            app.navigationBars["Edit"].buttons["Save"].tap()
            let summary = app.staticTexts["Pick up rice and mangoes at stall 214."]
            XCTAssertTrue(summary.waitForExistence(timeout: 6))
            XCTAssertGreaterThan(summary.frame.minY, app.staticTexts["2 kg jasmine rice"].frame.maxY)
            XCTAssertTrue(app.staticTexts["Pickup code: `HN-0042`"].exists)
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "note-detail-\(style.lowercased())"
            shot.lifetime = .keepAlways
            add(shot)
            app.terminate()
        }
    }

    func testReminderActionsAndComposerInLightAndDark() throws {
        for style in ["Light", "Dark"] {
            let app = launch(["-PalmyOpenSection", "reminders", "-AppleLanguages", "(en)",
                              "-PalmyFakeTranscript", "Take medicine with dinner"], style: style)
            let add = app.buttons["New reminder"].firstMatch
            XCTAssertTrue(add.waitForExistence(timeout: 15))
            add.tap()
            app.buttons["reminderMic"].tap()
            let title = app.textFields["reminderText"]
            let filled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS[c] %@", "Take medicine with dinner"), object: title)
            XCTAssertEqual(XCTWaiter.wait(for: [filled], timeout: 8), .completed)
            XCTAssertTrue(app.buttons["Change date and time"].exists)
            attachLandingScreenshot("reminder-audit-\(style.lowercased())")
            app.buttons["Save"].tap()
            let row = app.buttons.containing(.staticText, identifier: "Take medicine with dinner").firstMatch
            if !row.waitForExistence(timeout: 5) { app.swipeUp() }
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            row.tap()
            // Row tap opens the action card; Edit is one level deeper.
            XCTAssertTrue(app.buttons["Edit reminder"].waitForExistence(timeout: 5))
            app.buttons["Edit reminder"].tap()
            XCTAssertTrue(app.navigationBars["Edit reminder"].waitForExistence(timeout: 5))
            attachLandingScreenshot("reminder-edit-audit-\(style.lowercased())")
            app.buttons["Delete reminder"].tap()
            let confirmed = app.descendants(matching: .button).matching(identifier: "Delete reminder").allElementsBoundByIndex.last
            try XCTUnwrap(confirmed).tap()
            XCTAssertTrue(row.waitForNonExistence(timeout: 5))
            app.terminate()
        }
    }

    func testSavedDocumentShowsContentWithoutLegacyDetails() throws {
        for style in ["Light", "Dark"] {
            let app = launch(["-PalmyOpenSection", "library", "-PalmyLegacyDocumentDemo",
                              "-AppleLanguages", "(en)", "-AppleLocale", "en_US"], style: style)
            let item = app.staticTexts["Tài liệu poker WSOP"].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 10))
            item.tap()
            XCTAssertTrue(app.staticTexts["Content"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "giá 120K")).firstMatch.exists)
            XCTAssertFalse(app.staticTexts["Details"].exists)
            XCTAssertFalse(app.staticTexts["Amount"].exists)
            XCTAssertFalse(app.buttons["field-currency"].exists)
            attachLandingScreenshot("document-content-\(style.lowercased())")
            app.terminate()
        }
    }

    func testPhotoLocationOptInAndMapsRow() throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 140, height: 100)).image { ctx in
            UIColor.systemTeal.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 140, height: 100))
        }
        let out = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try XCTUnwrap(image.cgImage),
            [kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 16.0678,
                                            kCGImagePropertyGPSLongitude: 108.2208]] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        let address = "Hải Châu, Đà Nẵng, Việt Nam"
        for style in ["Light", "Dark"] {
            let app = XCUIApplication()
            app.launchArguments = ["-PalmyOpenSection", "library", "-PalmyNoOnboarding", "-PalmyTempStore",
                                   "-PalmyNoPasteChip", "-AppleLanguages", "(en)", "-PalmyForce\(style)"]
            app.launchEnvironment["PALMY_GPS_PHOTO_FIXTURE"] = (out as Data).base64EncodedString()
            app.launchEnvironment["PALMY_GPS_ADDRESS_FIXTURE"] = address
            app.launch()
            let toggle = app.switches["savePhotoLocation"]
            XCTAssertTrue(toggle.waitForExistence(timeout: 12))
            XCTAssertEqual(toggle.value as? String, "0")
            let switchOffset = toggle.frame.width > 100 ? 0.92 : 0.5
            toggle.coordinate(withNormalizedOffset: CGVector(dx: switchOffset, dy: 0.5)).tap()
            XCTAssertEqual(toggle.value as? String, "1")
            attachLandingScreenshot("photo-location-consent-\(style.lowercased())")
            app.buttons["sessionSave"].tap()
            XCTAssertTrue(toggle.waitForNonExistence(timeout: 10))
            let result = app.staticTexts["Document"].firstMatch
            XCTAssertTrue(result.waitForExistence(timeout: 10))
            result.tap()
            XCTAssertTrue(app.staticTexts[address].waitForExistence(timeout: 6))
            XCTAssertTrue(app.descendants(matching: .any)["photoLocationMaps"].firstMatch.exists)
            attachLandingScreenshot("photo-location-detail-\(style.lowercased())")
            app.terminate()
        }
    }

    func testAuditScreens() throws {
        for style in ["Light", "Dark"] {
            let tag = style.lowercased()

            var app = launch([], style: style)
            sleep(6)
            shoot("today-\(tag).png")
            XCTAssertTrue(app.staticTexts["Ask Palmy or search…"].waitForExistence(timeout: 15))
            app.terminate()

            app = launch(["-PalmyOpenItem", "Electricity bill"], style: style)
            XCTAssertTrue(app.staticTexts["EVN Hà Nội"].waitForExistence(timeout: 15))
            XCTAssertTrue(app.staticTexts["1,284,500 ₫"].firstMatch.exists)
            sleep(1)
            shoot("item-\(tag).png")
            app.terminate()

            app = launch(["-PalmyFakeAsk", "Coffee spending in November"], style: style)
            XCTAssertTrue(app.staticTexts
                .matching(NSPredicate(format: "label CONTAINS 'receipts'"))
                .firstMatch.waitForExistence(timeout: 15))
            sleep(1)
            shoot("ask-\(tag).png")
            app.terminate()

            app = launch(["-PalmyOpenSection", "reminders"], style: style)
            XCTAssertTrue(app.staticTexts["Reminders"].waitForExistence(timeout: 15))
            sleep(1)
            shoot("reminders-\(tag).png")
            app.terminate()

            app = launch(["-PalmyOpenSection", "library"], style: style)
            XCTAssertTrue(app.staticTexts["Mum's coffee order"]
                .waitForExistence(timeout: 15))
            sleep(1)
            shoot("library-\(tag).png")
            app.terminate()

            app = launch(["-PalmyOpenSection", "settings"], style: style)
            XCTAssertTrue(app.staticTexts["Language"].waitForExistence(timeout: 15))
            sleep(1)
            shoot("settings-\(tag).png")
            app.terminate()
        }
    }

    func testAuditOnboardingAndKeyboard() throws {
        for style in ["Light", "Dark"] {
            let tag = style.lowercased()
            var app = XCUIApplication()
            app.launchArguments = ["-PalmyDemoData", "-PalmyNow",
                                   "2026-12-03T08:40:00+07:00", "-PalmyTempStore",
                                   "-PalmyResetOnboarding", "-PalmyForce\(style)",
                                   "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
            app.launch()
            XCTAssertTrue(app.staticTexts["Save it while it’s fresh"].waitForExistence(timeout: 15))
            sleep(1)
            shoot("onboarding-1-\(tag).png")
            app.buttons["onboardingPrimary"].tap()
            XCTAssertTrue(app.staticTexts["Find the details later"].waitForExistence(timeout: 5))
            shoot("onboarding-2-\(tag).png")
            app.buttons["onboardingPrimary"].tap()
            XCTAssertTrue(app.staticTexts["How Palmy reads your things"].waitForExistence(timeout: 5))
            shoot("onboarding-3-\(tag).png")
            app.terminate()
        }

        // Ask composer with the keyboard up.
        var app = launch(["-PalmyOpenAsk"], style: "Light")
        XCTAssertTrue(app.staticTexts["Ask Palmy"].waitForExistence(timeout: 15))
        let field = app.textFields.firstMatch
        if field.waitForExistence(timeout: 5) {
            field.tap()
            field.typeText("when is my flight")
            sleep(1)
        }
        shoot("ask-keyboard-light.png")
        app.terminate()

        // Type sheet with the keyboard up.
        app = launch(["-PalmyOpenType"], style: "Light")
        if app.textViews.firstMatch.waitForExistence(timeout: 10) {
            app.textViews.firstMatch.tap()
            app.textViews.firstMatch.typeText("milk 50k")
            sleep(1)
        }
        shoot("type-keyboard-light.png")
        app.terminate()
    }
}

extension AuditUITests {
    /// Dynamic Type xxxLarge pass on Today, Item and Ask.
    func testAuditDynamicTypeXXXL() throws {
        let xxl = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXXL"]

        var app = launch(xxl, style: "Light")
        sleep(6)
        XCTAssertTrue(app.staticTexts["Ask Palmy or search…"].waitForExistence(timeout: 15))
        shoot("today-xxl-light.png")
        app.terminate()

        app = launch(xxl + ["-PalmyOpenItem", "Electricity bill"], style: "Light")
        XCTAssertTrue(app.staticTexts["EVN Hà Nội"].waitForExistence(timeout: 15))
        sleep(1)
        shoot("item-xxl-light.png")
        app.terminate()

        app = launch(xxl + ["-PalmyFakeAsk", "Coffee spending in November"], style: "Light")
        XCTAssertTrue(app.staticTexts
            .matching(NSPredicate(format: "label CONTAINS 'receipts'"))
            .firstMatch.waitForExistence(timeout: 15))
        sleep(1)
        shoot("ask-xxl-light.png")
        app.terminate()
    }

    /// Schedules a real local notification 75s out via -PalmyTestNotif, accepts
    /// the system permission alert, then terminates the app. Delivery is
    /// verified host-side (usernotifications log + Notification Center).
    func testAuditNotificationScheduled() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PalmyNoOnboarding", "-PalmyTestNotif", "-PalmyTempStore"]
        app.launch()
        sleep(3)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.alerts.firstMatch.buttons["Allow"]
        if allow.waitForExistence(timeout: 5) { allow.tap() }
        sleep(8) // give requestAuthorization completion time to schedule
        app.terminate()
    }
}
