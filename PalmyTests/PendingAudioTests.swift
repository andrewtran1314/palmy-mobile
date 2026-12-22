@testable import Palmy
import PalmyCore
import XCTest

/// Deferred-mode segment files: "<offsetMs>-<index>.m4a" must round-trip
/// through strandedSegments sorted by meeting-time offset — the batch
/// transcriber appends utterances in that order, so ordering is what
/// keeps the transcript gap/dup free across minimize/restore cycles.
final class PendingAudioTests: XCTestCase {
    @MainActor
    func testDiscardRemovesUnfinishedAudioAndBillsCloudSecondsOnce() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let env = AppEnvironment(testBaseDirectory: base)
        defer { try? FileManager.default.removeItem(at: base) }
        let session = MeetingSession()
        session.env = env
        var reports: [Int] = []
        session.voiceReporter = { reports.append($0) }
        session.begin(title: "Discarded call", language: .english)
        let rec = try XCTUnwrap(session.recorder)
        rec.start(captureAudio: false)
        rec.setTestCloudSeconds(65.1)
        try FileManager.default.createDirectory(at: rec.audioDirectory, withIntermediateDirectories: true)
        try Data([0]).write(to: rec.audioDirectory.appendingPathComponent("0-1.m4a"))

        session.discard(rec)
        session.discard(rec)
        XCTAssertEqual(reports, [66])
        XCTAssertFalse(FileManager.default.fileExists(atPath: rec.audioDirectory.path))
        XCTAssertNil(session.recorder)
        XCTAssertNil(session.lastSavedId)
        XCTAssertFalse(session.presented)
        XCTAssertTrue(try env.repo.meetingItems().isEmpty)
    }

    @MainActor
    func testSaveBillsOnlyNewCloudAudioAndDiscardOfResumeKeepsTheMeeting() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let env = AppEnvironment(testBaseDirectory: base)
        defer { try? FileManager.default.removeItem(at: base) }
        let session = MeetingSession()
        session.env = env
        var reports: [Int] = []
        session.voiceReporter = { reports.append($0) }
        session.begin(title: "Saved call", language: .english)
        let first = try XCTUnwrap(session.recorder)
        first.start(captureAudio: false)
        first.setTestCloudSeconds(21.2)
        await session.stopAndSave()
        XCTAssertEqual(reports, [22])
        XCTAssertEqual(try env.repo.meetingItems().first?.id, first.meetingId)

        session.begin(title: "Saved call", language: .english, resuming: first.meetingId, baseSeconds: 300)
        let second = try XCTUnwrap(session.recorder)
        second.start(captureAudio: false)
        second.setTestCloudSeconds(2.4)
        session.discard(second)
        XCTAssertEqual(reports, [22, 3])
        XCTAssertEqual(try env.repo.meetingItems().map(\.id), [first.meetingId])
    }

    func testNetworkFallbackStaysDeferredAfterReconnect() {
        var mode = MeetingNetworkMode()
        mode.update(unreliable: false)
        XCTAssertFalse(mode.deferred)
        mode.update(unreliable: true)
        mode.update(unreliable: false)
        XCTAssertTrue(mode.deferred)
    }

    func testBatchReplacesOnlyTheRetainedTake() {
        let take = MeetingAudioTake(id: UUID(), title: "Call", language: "vi", start: 30, end: 90)
        let result = take.replacing(
            rawText: "[0:00] older take\n[0:30] rough start\n[1:10] rough ending\n[1:30] next take",
            with: [MeetingSegment(seconds: 32, text: "clean start"),
                   MeetingSegment(seconds: 95, text: "clean ending")])
        XCTAssertEqual(result,
                       "[0:00] older take\n[0:32] clean start\n[1:29] clean ending\n[1:30] next take")
    }

    func testExpiredAudioIsPrunedButPendingAudioStaysAvailable() throws {
        let store = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: store) }
        let itemId = UUID()
        let now = Date()
        let old = now.addingTimeInterval(-MeetingAudioTake.retention)
        let ready = MeetingAudioTake(id: UUID(), title: "", language: "vi",
                                     start: 0, end: 30, state: .ready, savedAt: old)
        let pending = MeetingAudioTake(id: UUID(), title: "", language: "vi",
                                       start: 30, end: 60, state: .pending, savedAt: old)
        try ready.save(in: ready.directory(for: itemId, in: store))
        try pending.save(in: pending.directory(for: itemId, in: store))

        MeetingAudioTake.prune(in: store, now: now)

        XCTAssertEqual(MeetingAudioTake.all(for: itemId, in: store).map(\.id), [pending.id])
    }

    func testStrandedSegmentsSortedByOffset() throws {
        let id = UUID()
        let dir = PendingAudioWriter.pendingDirectory(meetingId: id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        // Write out of order to prove sorting, plus noise files to skip.
        for name in ["27000-2.m4a", "4500-1.m4a", "README.txt", "12000-3.m4a", "bad-name.m4a"] {
            try Data().write(to: dir.appendingPathComponent(name))
        }
        let segs = PendingAudioWriter.strandedSegments(meetingId: id)
        XCTAssertEqual(segs.map(\.offsetSeconds), [4.5, 12.0, 27.0])
        XCTAssertTrue(segs.allSatisfy { $0.url.lastPathComponent.hasSuffix(".m4a") })
    }

    func testStrandedSegmentsEmptyDir() {
        let segs = PendingAudioWriter.strandedSegments(meetingId: UUID())
        XCTAssertTrue(segs.isEmpty)
    }

    /// The meeting item and its pending-audio dir share the recorder's
    /// meetingId, so launch recovery merges leftover segments into THAT
    /// item — never a second meeting — and removes the dir only after the
    /// write lands.
    @MainActor
    func testRecoveryMergesIntoExistingItem() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let env = AppEnvironment(testBaseDirectory: base)
        defer { try? FileManager.default.removeItem(at: base) }
        let meetingId = UUID()
        let now = Date()
        let item = Item(id: meetingId, createdAt: now, updatedAt: now,
                        deletedAt: nil, deviceId: "dev", source: .meeting,
                        kind: .meeting, title: "Standup", summary: "",
                        rawText: "[0:00] opening words", language: nil,
                        status: .captured, contentHash: nil, duplicateOf: nil)
        try await env.repo.insert(item, attachments: [])
        let dir = PendingAudioWriter.pendingDirectory(meetingId: meetingId)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data().write(to: dir.appendingPathComponent("30000-0.m4a"))

        await MeetingSession.recoverPendingMeetings(env: env) { f in
            [MeetingSegment(seconds: Int(f.offsetSeconds), text: "recovered tail")]
        }

        let meetings = (try? env.repo.meetingItems()) ?? []
        XCTAssertEqual(meetings.count, 1, "recovery merges, never duplicates")
        XCTAssertEqual(meetings.first?.rawText,
                       "[0:00] opening words\n[0:30] recovered tail")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path),
                       "dir removed once the merge landed")
    }

    /// Everything failing to transcribe leaves the dir and claims the item
    /// for the DeferredTranscriber via the pending marker.
    @MainActor
    func testRecoveryFailedSegmentsKeepAudioAndMarkPending() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let env = AppEnvironment(testBaseDirectory: base)
        defer { try? FileManager.default.removeItem(at: base) }
        let meetingId = UUID()
        let now = Date()
        let item = Item(id: meetingId, createdAt: now, updatedAt: now,
                        deletedAt: nil, deviceId: "dev", source: .meeting,
                        kind: .meeting, title: "t", summary: "",
                        rawText: "[0:00] words", language: nil,
                        status: .captured, contentHash: nil, duplicateOf: nil)
        try await env.repo.insert(item, attachments: [])
        let dir = PendingAudioWriter.pendingDirectory(meetingId: meetingId)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("30000-0.m4a")
        try Data().write(to: file)

        await MeetingSession.recoverPendingMeetings(env: env) { _ in nil }

        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path),
                      "failed audio is never dropped")
        let fields = (try? env.repo.fields(itemId: meetingId)) ?? []
        XCTAssertTrue(MeetingItem.hasTranscriptionPending(fields))
    }

    /// An item already carrying `transcription.pending` is owned by the
    /// DeferredTranscriber (cloud first) — recovery leaves it and its
    /// segment files completely untouched.
    @MainActor
    func testRecoverySkipsMarkedItem() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let env = AppEnvironment(testBaseDirectory: base)
        defer { try? FileManager.default.removeItem(at: base) }
        let meetingId = UUID()
        let now = Date()
        let item = Item(id: meetingId, createdAt: now, updatedAt: now,
                        deletedAt: nil, deviceId: "dev", source: .meeting,
                        kind: .meeting, title: "t", summary: "",
                        rawText: "[0:00] words", language: nil,
                        status: .captured, contentHash: nil, duplicateOf: nil)
        try await env.repo.insert(item, attachments: [])
        MeetingSession.setTranscriptionPending(env: env, itemId: meetingId,
                                               pending: true)
        let dir = PendingAudioWriter.pendingDirectory(meetingId: meetingId)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("30000-0.m4a")
        try Data().write(to: file)

        var transcribed = false
        await MeetingSession.recoverPendingMeetings(env: env) { _ in
            transcribed = true
            return [MeetingSegment(seconds: 30, text: "should not land")]
        }

        XCTAssertFalse(transcribed, "marked items are skipped wholesale")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path),
                      "files stay for the DeferredTranscriber")
        XCTAssertEqual((try? env.repo.item(id: meetingId))??.rawText,
                       "[0:00] words")
        XCTAssertTrue(MeetingItem.hasTranscriptionPending(
            (try? env.repo.fields(itemId: meetingId)) ?? []))
    }
}
