import XCTest
@testable import Palmy
import PalmyCore
import UserNotifications

final class FakeNotificationCenter: NotificationCenterProtocol, @unchecked Sendable {
    var pending: [PendingReminderNotification] = []
    var scheduled: [(id: String, title: String, date: Date)] = []
    var cancelled: [String] = []
    var delivered: [String] = []
    var atCapacity: Bool { pending.count >= 64 }

    func pendingRequests() async -> [PendingReminderNotification] { pending }
    func deliveredReminderIds() async -> [String] { delivered }
    func removeDelivered(ids: [String]) async { delivered.removeAll { ids.contains($0) } }
    func schedule(id: String, payload: NotificationPayload, date: Date, timeZoneId: String) async throws {
        if atCapacity && !pending.contains(where: { $0.id == id }) { throw URLError(.cannotWriteToFile) }
        scheduled.append((id, payload.title, date))
        pending.removeAll { $0.id == id }
        pending.append(.init(id: id, revision: NotificationAdapter.revision(payload, date: date), isReminder: true))
    }
    func cancel(ids: [String]) async {
        cancelled.append(contentsOf: ids)
        pending.removeAll { ids.contains($0.id) }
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
        fake.pending = ["stale-1", "stale-2"].map { .init(id: $0, revision: nil, isReminder: true) }
        let now = Date()
        let adapter = NotificationAdapter(center: fake) { now }
        let live = reminder("Keep", fireAt: now.addingTimeInterval(3600))
        await adapter.apply(reminders: [live])
        XCTAssertEqual(Set(fake.cancelled), ["stale-1", "stale-2"])
        XCTAssertEqual(fake.pending.map(\.id), [live.id.uuidString])
    }

    func testEditingReplacesPendingRequestAndDoneClearsItWithoutTouchingMeetingAlert() async {
        let fake = FakeNotificationCenter()
        fake.pending = [.init(id: "meeting-inactivity", revision: nil, isReminder: false)]
        let now = Date()
        let adapter = NotificationAdapter(center: fake, now: { now })
        var r = reminder("Old title", fireAt: now.addingTimeInterval(120))
        await adapter.apply(reminders: [r])
        await adapter.apply(reminders: [r])
        XCTAssertEqual(fake.scheduled.count, 1)
        r.fireAt = now.addingTimeInterval(300)
        r.title = "New title"
        await adapter.apply(reminders: [r])
        XCTAssertEqual(fake.scheduled.map(\.title), ["Old title", "New title"])
        XCTAssertEqual(fake.scheduled.last?.date, r.fireAt)
        fake.delivered = [r.id.uuidString]
        r.state = .done
        await adapter.apply(reminders: [r])
        XCTAssertEqual(fake.pending.map(\.id), ["meeting-inactivity"])
        XCTAssertTrue(fake.delivered.isEmpty)
    }

    func testCapCancelsBeforeAddingAndReservesMeetingSlot() async {
        let fake = FakeNotificationCenter()
        fake.pending = (0..<64).map { .init(id: "old-\($0)", revision: nil, isReminder: true) }
        let now = Date()
        let adapter = NotificationAdapter(center: fake, now: { now })
        let upcoming = (1...70).map { reminder("Reminder \($0)", fireAt: now.addingTimeInterval(Double($0))) }
        await adapter.apply(reminders: Array(upcoming.reversed()))
        XCTAssertEqual(fake.cancelled.count, 64)
        XCTAssertEqual(fake.pending.count, 63)
        XCTAssertEqual(fake.scheduled.last?.title, "Reminder 63")
    }

    func testCalendarTriggerKeepsTheAbsoluteTime() throws {
        let date = Date(timeIntervalSince1970: floor(Date().addingTimeInterval(3600).timeIntervalSince1970))
        let parts = SystemNotificationCenter.triggerComponents(for: date)
        XCTAssertEqual(parts.timeZone, .gmt)
        let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
        XCTAssertEqual(trigger.nextTriggerDate(), date)
    }

    @MainActor
    func testStandaloneTapAndOutdatedSnooze() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let env = AppEnvironment(testBaseDirectory: dir)
        let delegate = NotificationDelegate.shared
        let oldEnv = delegate.env
        defer { delegate.env = oldEnv; delegate.onOpen = nil }
        delegate.env = env
        let date = Date(timeIntervalSince1970: floor(env.now().timeIntervalSince1970) + 1800)
        let r = reminder("Call Linh", fireAt: date)
        try env.repo.saveReminder(r)
        var destination: NotificationDelegate.Destination?
        delegate.onOpen = { destination = $0 }
        await delegate.act(UNNotificationDefaultActionIdentifier, reminderId: r.id, subId: nil, fireAt: date, category: "reminder")
        XCTAssertEqual(destination, .reminders(r.id))
        await delegate.act("PALMY_SNOOZE_HOUR", reminderId: r.id, subId: nil, fireAt: date.addingTimeInterval(-60), category: "reminder")
        XCTAssertEqual(try env.repo.reminder(id: r.id)?.fireAt, date)
    }
}
