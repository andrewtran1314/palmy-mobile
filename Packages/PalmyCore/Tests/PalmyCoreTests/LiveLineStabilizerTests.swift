import XCTest
@testable import PalmyCore

final class LiveLineStabilizerTests: XCTestCase {
    func testForwardRevisionsShowImmediately() {
        var s = LiveLineStabilizer()
        XCTAssertEqual(s.update("xin"), "xin")
        XCTAssertEqual(s.update("xin chào"), "xin chào")
        XCTAssertEqual(s.update("xin chào mọi"), "xin chào mọi")
        // Tail revision — large shared prefix — shows right away.
        XCTAssertEqual(s.update("xin chào các"), "xin chào các")
    }

    func testDiacriticRewriteCountsAsSameText() {
        var s = LiveLineStabilizer()
        _ = s.update("toi se gui bao cao")
        XCTAssertEqual(s.update("Tôi sẽ gửi báo cáo"), "Tôi sẽ gửi báo cáo")
    }

    func testRadicalRewriteIsHeldUntilItRepeats() {
        var s = LiveLineStabilizer(requiredRepeats: 3)
        _ = s.update("hôm nay chúng ta họp sprint")
        // Language-flip glitch: held, keeps showing the good text.
        XCTAssertEqual(s.update("مرحبا بالجميع"), "hôm nay chúng ta họp sprint")
        XCTAssertEqual(s.update("مرحبا بالجميع اليوم"), "hôm nay chúng ta họp sprint")
        // Persisted — accept on the third similar candidate.
        XCTAssertEqual(s.update("مرحبا بالجميع اليوم في"), "مرحبا بالجميع اليوم في")
    }

    func testShiftingCandidatesDoNotAccumulateRepeats() {
        var s = LiveLineStabilizer(requiredRepeats: 3)
        _ = s.update("good correct text")
        XCTAssertEqual(s.update("zzz aaa bbb"), "good correct text")
        XCTAssertEqual(s.update("qqq ccc ddd"), "good correct text")
        XCTAssertEqual(s.update("zzz aaa bbb"), "good correct text")
        // Fourth unrelated candidate — still held.
        XCTAssertEqual(s.update("mmm nnn ooo"), "good correct text")
    }

    func testResetClearsShownText() {
        var s = LiveLineStabilizer()
        _ = s.update("hello there")
        s.reset()
        // After a commit, a fresh unrelated line shows immediately.
        XCTAssertEqual(s.update("totally new utterance"), "totally new utterance")
    }

    func testEmptyHypothesisClears() {
        var s = LiveLineStabilizer()
        _ = s.update("something")
        XCTAssertEqual(s.update("   "), "")
    }
}
