import XCTest
import Foundation
@testable import Palmy

final class RemindMeTests: XCTestCase {
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Ho_Chi_Minh")!
        return c
    }
    private func at(_ s: String) -> Date {
        ISO8601DateFormatter().date(from: "2026-12-03T\(s):00+07:00")! // Thu 3 Dec
    }

    func testTonightIsTodayAt20() {
        let t = RemindMePicks.tonight(now: at("10:00"), calendar: cal)
        let c = cal.dateComponents([.day, .hour, .minute], from: t!)
        XCTAssertEqual(c.day, 3); XCTAssertEqual(c.hour, 20); XCTAssertEqual(c.minute, 0)
    }

    func testTonightHiddenAfter1930() {
        XCTAssertNil(RemindMePicks.tonight(now: at("19:45"), calendar: cal))
        XCTAssertNil(RemindMePicks.tonight(now: at("22:00"), calendar: cal))
        XCTAssertNotNil(RemindMePicks.tonight(now: at("19:29"), calendar: cal))
    }

    func testTomorrowMorning() {
        let t = RemindMePicks.tomorrowMorning(now: at("10:00"), calendar: cal)
        let c = cal.dateComponents([.day, .hour, .minute], from: t)
        XCTAssertEqual(c.day, 4); XCTAssertEqual(c.hour, 9); XCTAssertEqual(c.minute, 0)
    }

    func testNextWeekIsNextMondayAt9() {
        // Thu 3 Dec -> Mon 7 Dec 09:00
        let t = RemindMePicks.nextWeek(now: at("10:00"), calendar: cal)
        let c = cal.dateComponents([.day, .weekday, .hour, .minute], from: t)
        XCTAssertEqual(c.weekday, 2); XCTAssertEqual(c.hour, 9); XCTAssertEqual(c.minute, 0)
        XCTAssertEqual(c.day, 7)
        // Sunday 6 Dec -> Mon 7 Dec 09:00 (tomorrow, not today+8)
        let sun = ISO8601DateFormatter().date(from: "2026-12-06T10:00:00+07:00")!
        let t2 = RemindMePicks.nextWeek(now: sun, calendar: cal)
        XCTAssertEqual(cal.dateComponents([.day], from: t2).day, 7)
        // Monday 7 Dec -> next Monday 14 Dec (strictly after today)
        let mon = ISO8601DateFormatter().date(from: "2026-12-07T10:00:00+07:00")!
        let t3 = RemindMePicks.nextWeek(now: mon, calendar: cal)
        XCTAssertEqual(cal.dateComponents([.day], from: t3).day, 14)
    }
}
