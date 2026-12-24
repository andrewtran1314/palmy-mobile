import XCTest
@testable import PalmyCore

final class MeetingSummaryStreamTests: XCTestCase {
    func testPreviewDoesNotExposeSplitTokensAndKeepsPartialBullet() {
        XCTAssertEqual(MeetingSummaryPreview.render("#").sections, [])
        XCTAssertEqual(MeetingSummaryPreview.render("##").sections, [])
        XCTAssertEqual(MeetingSummaryPreview.render("## Action items\n-").sections, [.init(heading: "Action items")])
        let preview = MeetingSummaryPreview.render("## Action items\r\n- Linh will send the")
        XCTAssertEqual(preview.sections, [.init(heading: "Action items", bullets: ["Linh will send the"])])
        XCTAssertNil(preview.emailSubject)
    }

    func testPreviewRendersEmailBlocksButNotSubjectAndMetadataMarkers() {
        let preview = MeetingSummaryPreview.render("""
            SUBJECT: Sprint recap
            Hi all,

            Here is the recap.

            ## Next steps
            - Send the deck.
            <<<META>>>
            {"title":"internal"}
            """, email: true)
        XCTAssertEqual(preview.emailSubject, "Sprint recap")
        XCTAssertEqual(preview.sections, [
            .init(paragraph: "Hi all,"), .init(paragraph: "Here is the recap."),
            .init(heading: "Next steps", bullets: ["Send the deck."]),
        ])
    }

    func testMeetingSummarySSEMapsWireActionItemsToCachedModel() throws {
        let json = """
            {"title":"Sync","emailSubject":null,"sections":[{"heading":"Progress","bullets":["Design done"]}],
            "actionItems":[{"text":"Send the deck","owner":"Mai","due":"2026-12-11"}],"decisions":["Ship Friday"]}
            """
        let done = try XCTUnwrap(ProxyExtractionProvider.summaryEvent(.init(event: "done", data: json)))
        guard case .done(let summary) = done else { return XCTFail("Expected summary") }
        XCTAssertEqual(summary.actionItems, [.init(title: "Send the deck", owner: "Mai", dueDate: "2026-12-11")])
        XCTAssertEqual(try JSONDecoder().decode(MeetingSummaryResult.self, from: JSONEncoder().encode(summary)), summary)
        XCTAssertEqual(ProxyExtractionProvider.summaryEvent(.init(event: "delta", data: "{\"t\":\"## Risks\\n- Waiting\"}")),
                       .delta("## Risks\n- Waiting"))
        XCTAssertEqual(ProxyExtractionProvider.summaryEvent(.init(event: "error", data: #"{"code":"invalid_model_output"}"#)),
                       .error(code: "invalid_model_output"))
    }
}
final class MeetingSupportTests: XCTestCase {

    func testTranscriptStampsAndRender() {
        let segs = [MeetingSegment(seconds: 0, text: "Hello everyone"),
                    MeetingSegment(seconds: 65, text: "Budget next"),
                    MeetingSegment(seconds: 3725, text: "Wrap up")]
        XCTAssertEqual(MeetingTranscript.stamp(65), "[1:05]")
        XCTAssertEqual(MeetingTranscript.stamp(3725), "[62:05]")
        XCTAssertEqual(MeetingTranscript.render(segs),
            "[0:00] Hello everyone\n[1:05] Budget next\n[62:05] Wrap up")
    }

    func testNearbyUtteranceOffsetsSurviveMeetingSaveAndReload() throws {
        let repo = ItemRepository(db: try PalmyDatabase(path: nil))
        let recorded = [
            MeetingSegment(seconds: 1, text: "First topic"),
            MeetingSegment(seconds: 8, text: "Next topic"),
            MeetingSegment(seconds: 19, text: "One last question"),
            MeetingSegment(seconds: 32, text: "Wrap up"),
        ]
        let now = Date()
        let item = Item(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                        deviceId: "d", source: .meeting, kind: .meeting, title: "Standup",
                        summary: "", rawText: MeetingTranscript.render(recorded), language: nil,
                        status: .captured, contentHash: nil, duplicateOf: nil)
        try repo.insert(item, attachments: [])
        let saved = try XCTUnwrap(repo.item(id: item.id))
        XCTAssertEqual(MeetingTranscript.segments(from: saved.rawText), recorded)
    }

    func testReplaceMeetingTranscriptRejectsStaleAudioResultAndInvalidatesSummary() throws {
        let repo = ItemRepository(db: try PalmyDatabase(path: nil))
        let now = Date()
        let item = Item(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                        deviceId: "d", source: .meeting, kind: .meeting, title: "Standup",
                        summary: "Old summary", rawText: "[0:00] live", language: "vi",
                        status: .ready, contentHash: nil, duplicateOf: nil)
        try repo.insert(item, attachments: [])
        var style = field("summary.standup", "Old cached summary")
        style.itemId = item.id
        var notes = field("notes.user", "My notes")
        notes.itemId = item.id
        notes.origin = .user
        try repo.setFields(itemId: item.id, [style, notes])

        XCTAssertFalse(try repo.replaceMeetingTranscript(
            itemId: item.id, original: "[0:00] stale", transcript: "Batch", now: now))
        XCTAssertEqual(try repo.item(id: item.id)?.summary, "Old summary")

        XCTAssertTrue(try repo.replaceMeetingTranscript(
            itemId: item.id, original: item.rawText, transcript: "[0:00] batch", now: now))
        let saved = try XCTUnwrap(repo.item(id: item.id))
        XCTAssertEqual(saved.rawText, "[0:00] batch")
        XCTAssertEqual(saved.summary, "")
        XCTAssertEqual(saved.status, .captured)
        XCTAssertEqual(try repo.fields(itemId: item.id).map(\.key), ["notes.user"])
    }

    func testInactivityPromptsOnceAfterTwentyMinutesAndThenStops() {
        var inactivity = MeetingInactivity()
        inactivity.recordActivity(at: 0)
        XCTAssertEqual(inactivity.update(at: 1_199, elapsed: 1_199, maxLength: 7_200), .keepRecording)
        XCTAssertEqual(inactivity.update(at: 1_200, elapsed: 1_200, maxLength: 7_200), .confirm)
        XCTAssertEqual(inactivity.update(at: 1_259, elapsed: 1_259, maxLength: 7_200), .keepRecording)
        XCTAssertEqual(inactivity.update(at: 1_260, elapsed: 1_260, maxLength: 7_200), .stop)
    }

    func testNewSpeechOrUserResponseRestartsInactivityWindow() {
        var inactivity = MeetingInactivity()
        inactivity.recordActivity(at: 0)
        XCTAssertEqual(inactivity.update(at: 1_200, elapsed: 1_200, maxLength: 7_200), .confirm)
        inactivity.recordActivity(at: 1_230)
        XCTAssertEqual(inactivity.update(at: 1_260, elapsed: 1_260, maxLength: 7_200), .keepRecording)
        XCTAssertEqual(inactivity.update(at: 2_430, elapsed: 2_430, maxLength: 7_200), .confirm)
    }

    func testHardRecordingLimitRemainsIndependentOfSilence() {
        var inactivity = MeetingInactivity()
        inactivity.recordActivity(at: 7_199)
        XCTAssertEqual(inactivity.update(at: 7_200, elapsed: 7_200, maxLength: 7_200), .stop)
    }

    func testMeetingSpeechLanguageKeepsAutomaticHintsSeparateFromPinnedLanguage() {
        let auto = MeetingSpeechLanguage.automatic
        XCTAssertNil(auto.cloudLanguage)
        XCTAssertEqual(auto.deepgramParameters.filter { $0.name == "language_hint" }.compactMap(\.value),
                       ["vi", "en"])
        let vi = MeetingSpeechLanguage.vietnamese
        XCTAssertEqual(vi.cloudLanguage, "vi")
        XCTAssertEqual(vi.deepgramParameters, [URLQueryItem(name: "language", value: "vi")])
        XCTAssertEqual(vi.appleLocale(fallback: Locale(identifier: "en_US")).language.languageCode?.identifier, "vi")
    }

    func testTranscriptRenderAddsSpeakerLabelsOnlyWithMultipleSpeakers() {
        let solo = [MeetingSegment(seconds: 0, text: "hello", speaker: 0),
                    MeetingSegment(seconds: 5, text: "world", speaker: 0)]
        XCTAssertEqual(MeetingTranscript.render(solo),
                       "[0:00] hello\n[0:05] world")

        let duo = [MeetingSegment(seconds: 0, text: "hi", speaker: 1),
                   MeetingSegment(seconds: 4, text: "hey", speaker: 0),
                   MeetingSegment(seconds: 8, text: "yo", speaker: 1)]
        XCTAssertEqual(MeetingTranscript.render(duo),
                       "[0:00] Speaker 1: hi\n[0:04] Speaker 2: hey\n[0:08] Speaker 1: yo")
    }

    func testTranscriptSegmentsRoundTripsSpeakerMarkers() {
        let segs = [MeetingSegment(seconds: 3, text: "Xin chào", speaker: 0),
                    MeetingSegment(seconds: 9, text: "Chào bạn", speaker: 4)]
        let text = MeetingTranscript.render(segs)
        XCTAssertTrue(text.contains("Speaker 1: Xin chào"))
        XCTAssertTrue(text.contains("Speaker 2: Chào bạn"))
        let back = MeetingTranscript.segments(from: text)
        XCTAssertEqual(back.map(\.text), ["Xin chào", "Chào bạn"])
        XCTAssertEqual(back.map(\.speaker), [1, 2])
        // Re-render is stable — parsed ordinals render the same markers.
        XCTAssertEqual(MeetingTranscript.render(back), text)
    }

    func testTranscriptSegmentsKeepUnmarkedLinesSpeakerless() {
        let back = MeetingTranscript.segments(from: "[0:02] plain line\n[0:05] Speaker 7: tagged")
        XCTAssertNil(back[0].speaker)
        XCTAssertEqual(back[1].speaker, 7)
        XCTAssertEqual(back[1].text, "tagged")
    }

    func testUncoveredTail() {
        // 9-word line at t=0 → est. 4s of coverage → 2s tail on a 6s take.
        XCTAssertEqual(MeetingTranscript.uncoveredTail(
            of: "[0:00] Hello, my name is Quang. Do you know me?", end: 6), 2)
        XCTAssertEqual(MeetingTranscript.uncoveredTail(of: "", end: 6), 6)
    }

    func testLongestUncoveredGap() {
        // Stop-time tail: a few seconds after the last line is stream lag,
        // forgiven entirely by the 30s slack.
        XCTAssertEqual(MeetingTranscript.longestUncoveredGap(
            of: "[0:00] Hello, my name is Quang. Do you know me?", end: 6), 0)
        // A ~7-minute interior hole clears the 5-minute prompt threshold.
        let gappy = "[0:00] opening words here now\n[7:00] back after the drop"
        XCTAssertEqual(MeetingTranscript.longestUncoveredGap(of: gappy, end: 480), 388)
        // …a ~2.5-minute blip stays under it.
        let blip = "[0:00] opening words here now\n[2:30] back again already"
        XCTAssertEqual(MeetingTranscript.longestUncoveredGap(of: blip, end: 180), 118)
        // No transcript at all — the whole take is one gap.
        XCTAssertEqual(MeetingTranscript.longestUncoveredGap(of: "", end: 400), 370)
    }

    func testMeetingSpeechLanguageSonioxHintsRestrictToUserLanguages() {
        XCTAssertEqual(MeetingSpeechLanguage.automatic.sonioxLanguageHints, ["vi", "en"])
        XCTAssertEqual(MeetingSpeechLanguage.vietnamese.sonioxLanguageHints, ["vi"])
        XCTAssertEqual(MeetingSpeechLanguage.english.sonioxLanguageHints, ["en"])
    }

    // MARK: - UtteranceSplitter

    private func w(_ t: TimeInterval, _ d: TimeInterval = 0.4,
                   text: String) -> TimedWord {
        TimedWord(timestamp: t, duration: d, text: text)
    }

    func testUtteranceSplitsOnPauseGap() {
        let utts = UtteranceSplitter.utterances(from: [
            w(0.0, text: "Let's"), w(0.5, text: "start"), w(1.0, text: "now"),
            // 1.4 s gap → new line
            w(2.8, text: "Next"), w(3.3, text: "topic"),
        ])
        XCTAssertEqual(utts.count, 2)
        XCTAssertEqual(utts[0].seconds, 0)
        XCTAssertEqual(utts[0].text, "Let's start now")
        XCTAssertEqual(utts[1].seconds, 2)
        XCTAssertEqual(utts[1].text, "Next topic")
    }

    func testUtteranceNoSplitUnderGap() {
        let utts = UtteranceSplitter.utterances(from: [
            w(0.0, text: "one"), w(0.5, text: "two"), w(1.0, text: "three"),
        ])
        XCTAssertEqual(utts.count, 1)
        XCTAssertEqual(utts[0].text, "one two three")
    }

    func testUtteranceSplitsOnSentencePunctuation() {
        let utts = UtteranceSplitter.utterances(from: [
            w(0.0, text: "We"), w(0.3, text: "agreed."),
            // only 0.3 s later — still a new line after "."
            w(0.7, text: "Ship"), w(1.0, text: "it"),
        ])
        XCTAssertEqual(utts.count, 2)
        XCTAssertEqual(utts[0].text, "We agreed.")
        XCTAssertEqual(utts[1].text, "Ship it")
    }

    func testUtterancePunctuationHugsPreviousWord() {
        let utts = UtteranceSplitter.utterances(from: [
            w(0.0, text: "Done"), w(0.4, text: "."), w(2.0, text: "Go"),
        ])
        XCTAssertEqual(utts.count, 2)
        XCTAssertEqual(utts[0].text, "Done.")
        XCTAssertEqual(utts[1].text, "Go")
    }

    func testUtteranceRestartOffset() {
        // Second take: timestamps restart at 0; offset keeps meeting time.
        let utts = UtteranceSplitter.utterances(from: [
            w(0.0, text: "after"), w(0.4, text: "restart"),
        ], offsetSeconds: 65)
        XCTAssertEqual(utts.count, 1)
        XCTAssertEqual(utts[0].seconds, 65)
    }

    private func field(_ key: String, _ value: String) -> ExtractedField {
        ExtractedField(id: UUID(), createdAt: Date(), updatedAt: Date(),
                       deletedAt: nil, deviceId: "d", itemId: UUID(),
                       key: key, value: value, valueType: .text,
                       confidence: 1, origin: .ai)
    }

    func testMeetingNotesParsesFields() {
        let json = #"{"title":"Send deck","owner":"Mai","dueDate":"2026-12-08"}"#
        let notes = MeetingNotes(fields: [
            field("keyPoint", "Q1 budget approved"),
            field("keyPoint", "Hiring freeze"),
            field("decision", "Ship v1 in January"),
            field("actionItem", json),
        ])
        XCTAssertEqual(notes.keyPoints, ["Q1 budget approved", "Hiring freeze"])
        XCTAssertEqual(notes.decisions, ["Ship v1 in January"])
        XCTAssertEqual(notes.actionItems.count, 1)
        XCTAssertEqual(notes.actionItems[0].owner, "Mai")
        XCTAssertEqual(notes.actionItems[0].dueDate, "2026-12-08")
        XCTAssertFalse(notes.isEmpty)
    }

    func testActionItemReminderScheduling() {
        let itemId = UUID()
        let a = MeetingActionItem(title: "Send deck", owner: "Mai",
                                  dueDate: "2099-12-08")
        let r = a.reminder(itemId: itemId, deviceId: "d", now: Date(),
                           timeZoneId: "Asia/Ho_Chi_Minh", hour: 9)
        XCTAssertEqual(r.title, "Send deck")
        XCTAssertEqual(r.itemId, itemId)
        XCTAssertEqual(r.state, .scheduled)
        XCTAssertNotNil(r.fireAt)
        let comps = Calendar.current.dateComponents(
            in: TimeZone(identifier: "Asia/Ho_Chi_Minh")!, from: r.fireAt!)
        XCTAssertEqual(comps.hour, 9)
        XCTAssertEqual(comps.day, 8)
    }

    func testActionItemWithoutDateStaysSuggested() {
        let a = MeetingActionItem(title: "Think about pricing")
        let r = a.reminder(itemId: UUID(), deviceId: "d", now: Date(),
                           timeZoneId: "UTC")
        XCTAssertEqual(r.state, .suggested)
        XCTAssertNil(r.fireAt)
    }

    /// Deferred/recovered segment files carry meeting-time offsets; merging
    /// into the item's existing transcript must interleave by [mm:ss], not
    /// append, and leave non-transcript lines untouched.
    func testTranscriptMergeSortsBySeconds() {
        let raw = "[0:00] opening\n[1:30] later point\nplain tail line"
        let merged = MeetingTranscript.merged(rawText: raw, with: [
            MeetingSegment(seconds: 45, text: "deferred chunk"),
            MeetingSegment(seconds: 200, text: "end bit"),
        ])
        XCTAssertEqual(merged.map(\.seconds), [0, 45, 90, 200])
        let rendered = MeetingTranscript.render(merged)
        XCTAssertTrue(rendered.contains("[0:45] deferred chunk"))
        XCTAssertTrue(rendered.contains("[3:20] end bit"))
        // Non-timestamped lines are dropped by the parse — they can't be
        // ordered; callers keep metadata in fields, not rawText.
    }

    func testTranscriptionPendingField() {
        let f = ExtractedField(id: UUID(), createdAt: Date(), updatedAt: Date(),
                               deletedAt: nil, deviceId: "d", itemId: UUID(),
                               key: MeetingItem.transcriptionPendingKey,
                               value: "1", valueType: .text, confidence: 1,
                               origin: .user)
        XCTAssertTrue(MeetingItem.hasTranscriptionPending([f]))
        // Reason-tagged markers ("1:finish") and retry markers ("2:err")
        // still count as pending.
        var tagged = f
        tagged.value = "1:finish"
        XCTAssertTrue(MeetingItem.hasTranscriptionPending([tagged]))
        tagged.value = "2:offline+invalidResponse"
        XCTAssertTrue(MeetingItem.hasTranscriptionPending([tagged]))
        XCTAssertFalse(MeetingItem.hasTranscriptionPending([]))
    }

    func testTopWindowsFallsBackWhenNoKeywordMatches() {
        let id = UUID()
        let windows = [(meetingId: id, start: 0, text: "[0:00] Alo alo, một hai ba"),
                       (meetingId: id, start: 12, text: "[0:12] Nghe rõ không?")]
        let picked = MeetingRetrieval.topWindows(windows, query: "Cuộc họp nói về gì?")
        XCTAssertEqual(picked.map(\.start), [0, 12])
    }

    func testTopWindowsRanksMatchesFirstThenFills() {
        let id = UUID()
        let windows = [(meetingId: id, start: 0, text: "[0:00] hello"),
                       (meetingId: id, start: 30, text: "[0:30] budget review"),
                       (meetingId: id, start: 60, text: "[1:00] goodbye")]
        let picked = MeetingRetrieval.topWindows(windows, query: "budget", maxWindows: 2)
        XCTAssertEqual(picked.map(\.start), [0, 30])
    }
}

extension MeetingSupportTests {
    /// The ask catalog keeps input order (callers pass newest-first),
    /// carries duration + a ≤160-char first summary line.
    func testMeetingCatalogBuild() {
        let a = UUID(), b = UUID(), gone = UUID()
        let items = [
            Item(id: a, createdAt: Date(timeIntervalSince1970: 1_700_000_000),
                 updatedAt: Date(), deletedAt: nil, deviceId: "d",
                 source: .meeting, kind: .meeting, title: "Newest",
                 summary: "line one\nline two", rawText: "", language: nil,
                 status: .captured, contentHash: nil, duplicateOf: nil),
            Item(id: b, createdAt: Date(timeIntervalSince1970: 1_699_000_000),
                 updatedAt: Date(), deletedAt: nil, deviceId: "d",
                 source: .meeting, kind: .meeting, title: "Oldest",
                 summary: String(repeating: "x", count: 300), rawText: "",
                 language: nil, status: .captured, contentHash: nil,
                 duplicateOf: nil),
            Item(id: gone, createdAt: Date(), updatedAt: Date(),
                 deletedAt: Date(), deviceId: "d", source: .meeting,
                 kind: .meeting, title: "Deleted", summary: "", rawText: "",
                 language: nil, status: .captured, contentHash: nil,
                 duplicateOf: nil),
        ]
        let fields: [UUID: [ExtractedField]] = [
            a: [ExtractedField(id: UUID(), createdAt: Date(), updatedAt: Date(),
                               deletedAt: nil, deviceId: "d", itemId: a,
                               key: "durationSeconds", value: "900",
                               valueType: .text, confidence: 1, origin: .user)]
        ]
        let catalog = MeetingCatalog.build(items: items, fieldsByItem: fields)
        XCTAssertEqual(catalog.map(\.meetingId), [a.uuidString, b.uuidString],
                       "order preserved, deleted dropped")
        XCTAssertEqual(catalog[0].title, "Newest")
        XCTAssertEqual(catalog[0].durationSeconds, 900)
        XCTAssertEqual(catalog[0].summary, "line one")
        XCTAssertEqual(catalog[1].summary?.count, 160)
        XCTAssertTrue(catalog[0].date.contains("T"))
    }
}
