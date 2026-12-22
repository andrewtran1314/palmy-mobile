import AVFoundation
@testable import Palmy
import XCTest

final class WhisperTests: XCTestCase {
    private final class LocalEngine: TranscriptionEngine {
        var finalText = ""
        var unfinalText = ""
        var level: Float = 0
        var isRunning = false
        var recordedSeconds: Double = 0
        var onEvent: (@Sendable (TranscriptionEvent) -> Void)?

        func start() { isRunning = true }
        func stop() { isRunning = false }
    }

    @MainActor
    func testLocalEngineStartsWithoutFetchingCloudToken() {
        let engine = LocalEngine()
        let transcriber = SpeechTranscriber(localEngine: { engine })
        transcriber.tokenFetcher = { _ in
            XCTFail("Local recognition must not mint a cloud token")
            return nil
        }
        transcriber.start()
        XCTAssertTrue(engine.isRunning)
        XCTAssertFalse(transcriber.usedCloudSTT)
        transcriber.stop()
        XCTAssertFalse(engine.isRunning)
    }

    private func pcm(_ seconds: Double, level: Float = 0) -> [Float] {
        Array(repeating: level, count: Int(seconds * Double(WhisperUtterances.rate)))
    }

    func testSilenceDoesNotCreateWindowsAndOffsetsIncludeLeadingSilence() throws {
        var utterances = WhisperUtterances()
        XCTAssertTrue(utterances.append(pcm(3)).isEmpty)
        XCTAssertNil(utterances.preview)
        let windows = utterances.append(pcm(1, level: 0.1) + pcm(1))
        XCTAssertEqual(windows.count, 1)
        let phrase = try XCTUnwrap(windows.first)
        XCTAssertGreaterThanOrEqual(phrase.start, 2 * WhisperUtterances.rate)
        XCTAssertLessThanOrEqual(phrase.start, 3 * WhisperUtterances.rate)
        XCTAssertNil(utterances.finish())
    }

    func testStopFlushesShortSpeechBeforeItQualifiesForLivePreview() throws {
        var utterances = WhisperUtterances()
        XCTAssertTrue(utterances.append(pcm(0.4, level: 0.1)).isEmpty)
        XCTAssertTrue(utterances.hasSpeech)
        let window = try XCTUnwrap(utterances.finish())
        XCTAssertEqual(window.start, 0)
        XCTAssertEqual(window.samples.count, 6400)
        XCTAssertFalse(utterances.hasSpeech)
    }

    func testContinuousSpeechIsBoundedWithoutDroppingSamples() throws {
        var utterances = WhisperUtterances()
        let windows = utterances.append(pcm(20, level: 0.1))
        XCTAssertEqual(windows.count, 1)
        let first = try XCTUnwrap(windows.first)
        let tail = try XCTUnwrap(utterances.finish())
        XCTAssertEqual(first.samples.count + tail.samples.count, 20 * WhisperUtterances.rate)
        XCTAssertEqual(tail.start, first.samples.count)
    }

    func testRealtimeFinalRequiresDrainOrMissingLocalAndKeepsIntentionalRepetition() {
        var take = RealtimeSpeechTake()
        func result(_ text: String, _ start: Double, final: Bool) -> DeepgramMeetingStream.Parsed {
            .init(transcript: text, isFinal: final, start: start, speechStart: nil, speechEnd: nil,
                  speaker: nil, mixedSpeakers: false)
        }
        take.apply(result("Yes.", 0, final: true))
        take.apply(result("Yes.", 1, final: true))
        take.apply(result("Yes!", 1, final: true))
        take.apply(result("partial tail", 2, final: false))
        XCTAssertEqual(take.final, "Yes. Yes!")
        XCTAssertEqual(take.partial, "partial tail")
        XCTAssertFalse(take.preferredOverLocal(drainIsComplete: false, localHasText: true))
        XCTAssertTrue(take.preferredOverLocal(drainIsComplete: false, localHasText: false))
        XCTAssertTrue(take.preferredOverLocal(drainIsComplete: true, localHasText: true))
    }

    func testDeepgramMetadataMustAcknowledgeTheFullAudio() {
        XCTAssertFalse(DeepgramMeetingStream.hasAudioCoverage(nil, sent: 12))
        XCTAssertFalse(DeepgramMeetingStream.hasAudioCoverage(8, sent: 12))
        XCTAssertFalse(DeepgramMeetingStream.hasAudioCoverage(0, sent: 0))
        XCTAssertTrue(DeepgramMeetingStream.hasAudioCoverage(11.9, sent: 12))
        let url = DeepgramMeetingStream.listenURL(language: .automatic, diarize: false)
        let params = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(params?.filter { $0.name == "language_hint" }.compactMap(\.value), ["vi", "en"])
        XCTAssertFalse(params?.contains { $0.name == "diarize" } ?? true)
        XCTAssertEqual(Array(RealtimeSpeechTake.pcm16([0, 1, -1, .nan])),
                       [0, 0, 255, 127, 1, 128, 0, 0])
    }

    func testNoBundledModelAndMissingModelIsReported() async throws {
        XCTAssertNil(Bundle.main.url(forResource: "ggml-small-q5_1", withExtension: "bin"))
        let decoder = WhisperDecoder(modelURL: { nil })
        do {
            try await decoder.prepare()
            XCTFail("A model is required for local inference")
        } catch WhisperError.modelUnavailable {}
    }

    func testInstallRejectsWrongSizeAndSameSizeCorruptionAndReusesInstalledModel() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let directory = folder.appending(path: "OfflineSpeech", directoryHint: .isDirectory)
        let model = WhisperModelStore.Model(
            source: try XCTUnwrap(URL(string: "https://example.test/model")), bytes: 3,
            sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
        let store = WhisperModelStore(directory: directory, model: model)
        let temporary = folder.appending(path: "download")
        for payload in ["ab", "abd"] {
            try Data(payload.utf8).write(to: temporary)
            XCTAssertThrowsError(try store.install(downloaded: temporary))
            XCTAssertNil(store.installedURL)
        }
        try Data("abc".utf8).write(to: temporary)
        XCTAssertNoThrow(try store.install(downloaded: temporary))
        let reopened = WhisperModelStore(directory: directory, model: model)
        let installed = try XCTUnwrap(reopened.installedURL)
        XCTAssertEqual(try Data(contentsOf: installed), Data("abc".utf8))
        XCTAssertEqual(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        try await reopened.download { _ in XCTFail("An installed model must not download again") }
        try Data("abc".utf8.prefix(2)).write(to: installed)
        XCTAssertNil(reopened.installedURL)
    }

    func testInstalledModelLoadsAndBatchSilenceDoesNotHallucinate() async throws {
        guard let modelURL = WhisperDecoder.modelURL ?? ProcessInfo.processInfo.environment["PALMY_WHISPER_TEST_MODEL"]
            .map({ URL(fileURLWithPath: $0) }) else {
            throw XCTSkip("Download the model or provide PALMY_WHISPER_TEST_MODEL to run inference")
        }
        let decoder = WhisperDecoder(modelURL: { modelURL })
        try await decoder.prepare()
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension("caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32_000))
        buffer.frameLength = 32_000
        buffer.floatChannelData?[0].update(repeating: 0, count: 32_000)
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }
        let result = try await decoder.transcribe(.init(url: url, offsetSeconds: 15), language: nil)
        XCTAssertTrue(result.isEmpty)
    }
}
