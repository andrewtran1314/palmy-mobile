import XCTest
@testable import Palmy
import PalmyCore

final class FakeNotificationCenter: NotificationCenterProtocol, @unchecked Sendable {
    var pending: [String] = []
    var scheduled: [(id: String, title: String, date: Date)] = []
    var cancelled: [String] = []

    func pendingRequests() async -> [String] { pending }
    func schedule(id: String, payload: NotificationPayload, date: Date, timeZoneId: String) async throws {
        scheduled.append((id, payload.title, date))
        pending.append(id)
    }
    func cancel(ids: [String]) async {
        cancelled.append(contentsOf: ids)
        pending.removeAll { ids.contains($0) }
    }
}

final class NotificationAdapterTests: XCTestCase {
    private func reminder(_ title: String, fireAt: Date?, id: UUID = UUID()) -> Reminder {
        Reminder(id: id, createdAt: Date(), updatedAt: Date(), deletedAt: nil,
                 deviceId: "d", itemId: nil, title: title, anchorFieldKey: nil,
                 offsetSeconds: nil, fireAt: fireAt, timeZoneId: "Asia/Ho_Chi_Minh",
                 origin: .user, state: .scheduled, notificationId: nil)
    }

    func testAdapterSchedulesOnlyPlannedReminders() async {
        let fake = FakeNotificationCenter()
        let now = Date()
        let adapter = NotificationAdapter(center: fake) { now }
        let future = reminder("Pay water", fireAt: now.addingTimeInterval(3600))
        let past = reminder("Already fired", fireAt: now.addingTimeInterval(-3600))
        let none = reminder("Anchored", fireAt: nil)
        await adapter.apply(reminders: [future, past, none])
        XCTAssertEqual(fake.scheduled.map(\.title), ["Pay water"])
        XCTAssertEqual(fake.scheduled.first?.date, future.fireAt)
    }

    func testAdapterCancelsRemindersOutsideWindow() async {
        let fake = FakeNotificationCenter()
        fake.pending = ["stale-1", "stale-2"]
        let now = Date()
        let adapter = NotificationAdapter(center: fake) { now }
        let live = reminder("Keep", fireAt: now.addingTimeInterval(3600))
        await adapter.apply(reminders: [live])
        XCTAssertEqual(Set(fake.cancelled), ["stale-1", "stale-2"])
        XCTAssertEqual(fake.pending, [live.id.uuidString])
    }
}
