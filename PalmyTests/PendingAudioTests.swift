@testable import Palmy
import XCTest

/// Deferred-mode segment files: "<offsetMs>-<index>.m4a" must round-trip
/// through strandedSegments sorted by meeting-time offset — the batch
/// transcriber appends utterances in that order, so ordering is what
/// keeps the transcript gap/dup free across minimize/restore cycles.
final class PendingAudioTests: XCTestCase {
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
}
