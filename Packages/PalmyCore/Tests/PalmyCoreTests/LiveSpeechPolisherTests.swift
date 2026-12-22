import Foundation
import XCTest
@testable import PalmyCore

final class LiveSpeechPolisherTests: XCTestCase {
    private func utterance(_ text: String, start: Double, end: Double, speaker: Int? = nil,
                           mixed: Bool = false) -> LiveMeetingTranscript.Utterance {
        .init(segment: .init(seconds: Int(start), text: text), start: start, end: end,
              speaker: speaker, mixedSpeakers: mixed)
    }

    func testStitchKeepsTheOriginalIdentityAndRollsTheTimingForward() throws {
        var transcript = LiveMeetingTranscript()
        let first = transcript.append(utterance("We need the report", start: 5, end: 12.2, speaker: 0))
        let second = transcript.append(utterance("by Friday.", start: 12.5, end: 13, speaker: 0))
        let window = try XCTUnwrap(transcript.window(for: second))
        XCTAssertEqual(window.gapMs, 300, "compare speech end with speech start, not the row timestamps")
        XCTAssertEqual(window.sameSpeaker, true)
        XCTAssertTrue(transcript.apply(.init(action: .merge, text: "We need the report by Friday."), to: window))
        XCTAssertEqual(transcript.visibleLines.map(\.id), [first])
        XCTAssertEqual(transcript.visibleLines.map(\.segment.seconds), [5])

        let third = transcript.append(utterance("The budget is ready", start: 13.7, end: 15, speaker: 0))
        let following = try XCTUnwrap(transcript.window(for: third))
        XCTAssertEqual(following.previous, "We need the report by Friday.")
        XCTAssertEqual(following.gapMs, 700)
        XCTAssertTrue(transcript.apply(.init(action: .keep, text: "The budget is ready."), to: following))
        XCTAssertEqual(transcript.visibleLines.map(\.id), [first, third])
        XCTAssertEqual(transcript.visibleLines.map(\.segment.seconds), [5, 13])
    }

    func testStitchExcludesSpeakersLongPausesMixedRowsAndExplicitBoundaries() {
        for (gap, speaker, mixed, reset) in [(0.3, 1, false, false), (1.6, 0, false, false),
                                             (0.3, 0, true, false), (0.3, 0, false, true),
                                             (-0.2, 0, false, false)] {
            var transcript = LiveMeetingTranscript()
            transcript.append(utterance("First", start: 0, end: 5, speaker: 0))
            if reset { transcript.startNewGroup() }
            let id = transcript.append(utterance("Second", start: 5 + gap, end: 8, speaker: speaker, mixed: mixed))
            XCTAssertNil(transcript.window(for: id))
        }
    }

    func testStitchRejectsStaleOrEmptyEditsWithoutDroppingSpeech() throws {
        var transcript = LiveMeetingTranscript()
        let first = transcript.append(utterance("First", start: 1, end: 2))
        let second = transcript.append(utterance("Second", start: 2.3, end: 4))
        let window = try XCTUnwrap(transcript.window(for: second))
        XCTAssertNil(window.sameSpeaker)
        XCTAssertFalse(transcript.apply(.init(action: .merge, text: "First"), to: window))
        XCTAssertFalse(transcript.apply(.init(action: .keep, text: ""), to: window))
        transcript.replace("First, edited.", at: first)
        XCTAssertFalse(transcript.apply(.init(action: .merge, text: "First and second."), to: window))
        XCTAssertEqual(transcript.visibleLines.map(\.segment.text), ["First, edited.", "Second"])
    }

    @MainActor
    func testStitchFailureUsesBothOriginalLines() async throws {
        var transcript = LiveMeetingTranscript()
        transcript.append(utterance("First", start: 0, end: 1))
        let id = transcript.append(utterance("Second", start: 1.2, end: 2))
        let window = try XCTUnwrap(transcript.window(for: id))
        let polisher = LiveSpeechPolisher()
        var settled = false
        XCTAssertTrue(polisher.submit(window, operation: { _ in throw URLError(.timedOut) }) { result in
            settled = true
            XCTAssertNil(result)
            if let result { transcript.apply(result, to: window) }
        })
        await polisher.finish(grace: .seconds(1))
        XCTAssertTrue(settled)
        XCTAssertEqual(transcript.visibleLines.map(\.segment.text), ["First", "Second"])
    }

    func testPauseWaitsForSilenceAndOnlyFiresOnce() {
        var pause = SpeechPause()
        XCTAssertFalse(pause.consumeIfQuiet(at: 0))
        pause.markActivity(at: 3)
        pause.markActivity(at: 3.9)
        XCTAssertFalse(pause.consumeIfQuiet(at: 4.5))
        XCTAssertTrue(pause.consumeIfQuiet(at: 5.1))
        XCTAssertFalse(pause.consumeIfQuiet(at: 7))
        pause.markActivity(at: 8)
        XCTAssertTrue(pause.consumeIfQuiet(at: 9.2))
    }

    func testSettledPrefixNeverJumpsAheadOfPendingSpeech() throws {
        var text = FinalSpeechText()
        let one = try XCTUnwrap(text.update("xin chao"))
        text.setPending(true, for: one.id)
        let two = try XCTUnwrap(text.update("xin chao chuc mot ngay tot lanh"))
        text.setPending(true, for: two.id)
        XCTAssertEqual(text.settled, "")
        XCTAssertEqual(text.preview, "xin chao chuc mot ngay tot lanh")

        text.apply("Chúc một ngày tốt lành!", to: two.id)
        text.setPending(false, for: two.id)
        XCTAssertEqual(text.settled, "")
        XCTAssertEqual(text.preview, "xin chao Chúc một ngày tốt lành!")

        text.setPending(false, for: one.id)
        XCTAssertEqual(text.settled, "xin chao Chúc một ngày tốt lành!")
        XCTAssertEqual(text.preview, "")
        XCTAssertEqual(text.raw, "xin chao chuc mot ngay tot lanh")
    }

    @MainActor
    func testFailureStillSettlesAQueuedPhrase() async {
        let polisher = LiveSpeechPolisher()
        var didSettle = false
        XCTAssertTrue(polisher.submit("xin chao", operation: { _ in throw URLError(.timedOut) },
                                      onSettled: { didSettle = true }) { _ in
            XCTFail("An unsuccessful request must not replace raw speech")
        })
        await polisher.finish(grace: .seconds(1))
        XCTAssertTrue(didSettle)
    }

    func testOutOfOrderResultsPreserveFinalizedOrderAndRawText() throws {
        var text = FinalSpeechText()
        let first = try XCTUnwrap(text.update("ừm thứ sáu, à nhầm thứ năm"))
        let second = try XCTUnwrap(text.update("ừm thứ sáu, à nhầm thứ năm rồi ship sprint"))

        text.apply("rồi ship sprint", to: second.id)
        XCTAssertEqual(second.raw, " rồi ship sprint")
        XCTAssertEqual(text.text, "ừm thứ sáu, à nhầm thứ năm rồi ship sprint")
        text.apply("thứ năm", to: first.id)
        XCTAssertEqual(text.text, "thứ năm rồi ship sprint")
        XCTAssertEqual(text.raw, "ừm thứ sáu, à nhầm thứ năm rồi ship sprint")
    }

    func testRecognizerRevisionRejectsStalePolish() throws {
        var text = FinalSpeechText()
        let first = try XCTUnwrap(text.update("Friday"))
        XCTAssertNil(text.update("Thursday"))
        text.apply("Friday.", to: first.id)
        XCTAssertEqual(text.text, "Thursday")
    }

    func testExplicitFillerRemovalDoesNotRemoveAdjacentFragments() throws {
        var text = FinalSpeechText()
        let first = try XCTUnwrap(text.update("hello"))
        let filler = try XCTUnwrap(text.update("hello um"))
        let last = try XCTUnwrap(text.update("hello um there"))
        text.apply("", to: filler.id)
        text.apply("Hello", to: first.id)
        text.apply("there!", to: last.id)
        XCTAssertEqual(text.text, "Hello there!")
    }

    @MainActor
    func testOfflineErrorAndTransportTimeoutDoNotReplaceRaw() async {
        let polisher = LiveSpeechPolisher()
        var replacements: [String] = []
        polisher.submit("offline", operation: { _ in nil }) { replacements.append($0) }
        polisher.submit("timed out", operation: { _ in throw URLError(.timedOut) }) {
            replacements.append($0)
        }
        polisher.submit("bad response", operation: { _ in throw ProviderError.invalidResponse }) {
            replacements.append($0)
        }
        await polisher.finish(grace: .milliseconds(250))
        XCTAssertTrue(replacements.isEmpty)
    }

    @MainActor
    func testFinishCancelsLateResponseAndSubsequentUtterancesStillWork() async {
        let polisher = LiveSpeechPolisher()
        var replacement: String?
        var release: CheckedContinuation<String, Never>?
        polisher.submit("raw", operation: { _ in
            await withCheckedContinuation { release = $0 }
        }) { replacement = $0 }
        for _ in 0..<20 where release == nil { await Task.yield() }
        XCTAssertNotNil(release, "the polish request is in flight")
        await polisher.finish(grace: .milliseconds(1))
        release?.resume(returning: "late")

        polisher.submit("new", operation: { _ in "fresh" }) { replacement = $0 }
        await polisher.finish(grace: .milliseconds(250))
        XCTAssertEqual(replacement, "fresh")
    }

    @MainActor
    func testTooLongAndOverCapacityFragmentsKeepRaw() async {
        let polisher = LiveSpeechPolisher()
        var calls: [String] = []
        let operation: LiveSpeechPolisher.Operation = { text in
            calls.append(text)
            return text
        }
        for raw in ["one", "two", "three", "overflow"] {
            polisher.submit(raw, operation: operation) { _ in }
        }
        await polisher.finish(grace: .milliseconds(250))
        polisher.submit(String(repeating: "à", count: 1201), operation: operation) { _ in }
        await polisher.finish(grace: .milliseconds(250))
        XCTAssertEqual(Set(calls), ["one", "two", "three"])
    }

    @MainActor
    func testCaptureFormatsTheCompleteTakeAndPreservesParagraphBreaks() async {
        let raw = "toi se gui bao cao sang mai review sprint"
        let result = await LiveSpeechPolisher.formatCapture(" \(raw) ") { text in
            XCTAssertEqual(text, raw)
            return "  Tôi sẽ gửi báo cáo sáng mai.\n\nReview sprint.\n"
        }
        XCTAssertEqual(result, "Tôi sẽ gửi báo cáo sáng mai.\n\nReview sprint.")
    }

    @MainActor
    func testCaptureReturnsNilOnFailureEmptyOutputOrCancellation() async {
        let offline = await LiveSpeechPolisher.formatCapture("hello") { _ in nil }
        let failed = await LiveSpeechPolisher.formatCapture("hello") { _ in
            throw URLError(.networkConnectionLost)
        }
        let empty = await LiveSpeechPolisher.formatCapture("hello") { _ in " \n " }
        let cancelled = Task {
            await LiveSpeechPolisher.formatCapture("hello") { _ in
                XCTFail("cancelled request should not run")
                return "Hello."
            }
        }
        cancelled.cancel()
        let cancelledValue = await cancelled.value
        XCTAssertNil(offline)
        XCTAssertNil(failed)
        XCTAssertNil(empty)
        XCTAssertNil(cancelledValue)
    }

    @MainActor
    func testCaptureDeadlineDoesNotWaitForAnUncooperativeFormatter() async {
        var resume: CheckedContinuation<String, Never>?
        let result = await LiveSpeechPolisher.formatCapture("hello", timeout: .milliseconds(80)) { _ in
            await withCheckedContinuation { resume = $0 }
        }
        XCTAssertNil(result)
        XCTAssertNotNil(resume)
        resume?.resume(returning: "Hello.")
    }
}
