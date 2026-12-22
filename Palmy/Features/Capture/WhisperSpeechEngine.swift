import AVFoundation
import Foundation
import os
import UIKit

final class WhisperSpeechEngine: TranscriptionEngine {
    private struct Input {
        var samples: [Float] = []
        var level: Float = 0
    }

    var finalText: String { showRealtime ? realtime.final : localFinal }
    var unfinalText: String { showRealtime ? (realtimeComplete ? "" : realtime.partial) : localPartial }
    private(set) var level: Float = 0
    private(set) var isRunning = false
    private(set) var recordedSeconds: Double = 0
    var onEvent: (@Sendable (TranscriptionEvent) -> Void)?
    var hasSpeech: Bool { utterances.hasSpeech || !queued.isEmpty || !finalText.isEmpty || !unfinalText.isEmpty }
    private(set) var usedRealtime = false
    private var closedStreamSeconds: Double = 0
    var cloudAudioSeconds: Double { closedStreamSeconds + (stream?.sentSeconds ?? 0) }

    private var localFinal = ""
    private var localPartial = ""
    private var localFailed = false
    private var realtime = RealtimeSpeechTake()
    private var stream: DeepgramMeetingStream?
    private var realtimeComplete = false
    private let replayLimit = WhisperUtterances.rate * 3
    private var startupAudio: [Float]? = []

    private var showRealtime: Bool {
        let cloudHasText = !realtime.final.isEmpty || !realtime.partial.isEmpty
        if stream != nil && cloudHasText { return true }
        return realtime.preferredOverLocal(drainIsComplete: realtimeComplete,
                                           localHasText: !localFinal.isEmpty || !localPartial.isEmpty)
    }

    private let audio = AVAudioEngine()
    private let input = OSAllocatedUnfairLock(initialState: Input())
    private let decoder = WhisperDecoder.live
    private var utterances = WhisperUtterances()
    private var queued: [WhisperAudioWindow] = []
    private var previewStart: Int?
    private var previewCount = 0
    private var startedAt: TimeInterval = 0
    private var lastWarning = false
    private var installedTap = false
    private var timer: Timer?
    private var interruption: NSObjectProtocol?
    private var background: NSObjectProtocol?
    private var warmup: Task<Void, Never>?
    private var work: Task<Void, Never>?

    func start() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true)
            let node = audio.inputNode
            let format = node.outputFormat(forBus: 0)
            guard let resampler = WhisperResampler(format: format) else { throw WhisperError.invalidAudio }
            var meter = AudioLevelMeter()
            node.installTap(onBus: 0, bufferSize: 1024, format: format) { [input] buffer, _ in
                guard let pcm = resampler.samples(from: buffer) else { return }
                let level = meter.push(buffer)
                input.withLock {
                    $0.samples.append(contentsOf: pcm)
                    $0.level = level
                }
            }
            installedTap = true
            try audio.start()
        } catch {
            stop()
            onEvent?(.failed)
            return
        }
        startedAt = ProcessInfo.processInfo.systemUptime
        isRunning = true
        warmup = Task { @MainActor [weak self, decoder] in
            do {
                try await decoder.prepare()
            } catch {
                if !Task.isCancelled { self?.localRecognitionFailed() }
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.drainInput()
            self.schedule()
            self.recordedSeconds = ProcessInfo.processInfo.systemUptime - self.startedAt
            if self.recordedSeconds >= 300 { self.onEvent?(.finished) }
            else if self.recordedSeconds >= 270, !self.lastWarning {
                self.lastWarning = true
                self.onEvent?(.capWarning)
            }
        }
        interruption = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification,
                                                               object: nil, queue: .main) { [weak self] note in
            guard note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                == AVAudioSession.InterruptionType.began.rawValue else { return }
            self?.onEvent?(.finished)
        }
        background = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                                             object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.stop()
            self.onEvent?(.finished)
        }
    }

    func connectRealtime(accessToken: String) {
        guard isRunning, stream == nil, let startupAudio else { return }
        self.startupAudio = nil
        let connection = DeepgramMeetingStream()
        stream = connection
        connection.onResult = { [weak self, weak connection] result in
            guard let self, self.stream === connection else { return }
            self.realtime.apply(result)
            self.onEvent?(.textChanged)
        }
        connection.onUtteranceEnded = { [weak self] in self?.onEvent?(.utteranceEnded) }
        connection.onFailure = { [weak self, weak connection] in
            guard let self, let connection, self.stream === connection else { return }
            self.closeStream()
            if self.localFailed && self.isRunning { self.onEvent?(.failed) }
            else { self.onEvent?(.textChanged) }
        }
        connection.start(accessToken: accessToken, language: .automatic, diarize: false)
        send(startupAudio)
    }

    private func send(_ audio: [Float]) {
        guard !audio.isEmpty, let stream else { return }
        usedRealtime = true
        stream.appendPCM16(RealtimeSpeechTake.pcm16(audio))
    }

    private func drainInput() {
        let batch = input.withLock { state -> Input in
            let batch = state
            state.samples = []
            return batch
        }
        level = batch.level
        queued += utterances.append(batch.samples)
        if stream != nil {
            send(batch.samples)
        } else if let count = startupAudio?.count {
            if batch.samples.count <= replayLimit - count {
                startupAudio?.append(contentsOf: batch.samples)
            } else {
                startupAudio = nil
            }
        }
    }

    private func schedule() {
        guard work == nil, !localFailed else { return }
        let window: WhisperAudioWindow
        let isFinal: Bool
        if !queued.isEmpty {
            window = queued[0]
            isFinal = true
        } else if isRunning, (stream == nil || !showRealtime), let snapshot = utterances.preview,
                  snapshot.samples.count >= WhisperUtterances.rate * 2,
                  snapshot.start != previewStart || snapshot.samples.count >= previewCount + WhisperUtterances.rate * 3 {
            window = snapshot
            isFinal = false
        } else { return }

        work = Task { @MainActor [weak self, decoder] in
            let phrases: [WhisperPhrase]
            do {
                phrases = try await decoder.decode(window, draft: !isFinal)
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.work = nil
                self.localRecognitionFailed()
                return
            }
            guard !Task.isCancelled, let self else { return }
            let text = phrases.map(\.text).joined(separator: " ")
            if isFinal {
                self.queued.removeFirst()
                if !text.isEmpty {
                    self.localFinal += (self.localFinal.isEmpty ? "" : " ") + text
                }
                self.localPartial = ""
                self.previewStart = nil
                if !self.showRealtime { self.onEvent?(.utteranceEnded) }
            } else {
                self.previewStart = window.start
                self.previewCount = window.samples.count
                if !text.isEmpty {
                    self.localPartial = text
                }
            }
            self.work = nil
            self.schedule()
        }
    }

    private func localRecognitionFailed() {
        localFailed = true
        queued.removeAll()
        work?.cancel()
        work = nil
        if stream == nil && isRunning { onEvent?(.failed) }
    }

    func endInput() {
        guard isRunning else { return }
        endMicrophone()
        drainInput()
        if let tail = utterances.finish() { queued.append(tail) }
        level = 0
        schedule()
    }

    @MainActor
    func finish() async {
        if let stream, usedRealtime {
            let complete = await stream.finish(seconds: 1.0)
            closeStream()
            realtimeComplete = complete && !realtime.final.isEmpty
        }
        if !realtimeComplete {
            while let work, !Task.isCancelled { await work.value }
        }
        stop()
    }

    func stop() {
        endMicrophone()
        warmup?.cancel()
        work?.cancel()
        work = nil
        queued.removeAll()
        closeStream()
        startupAudio = nil
        level = 0
        if let background { NotificationCenter.default.removeObserver(background) }
        background = nil
    }

    private func closeStream() {
        guard let stream else { return }
        closedStreamSeconds += stream.sentSeconds
        self.stream = nil
        stream.cancel()
    }

    private func endMicrophone() {
        if isRunning { recordedSeconds = ProcessInfo.processInfo.systemUptime - startedAt }
        isRunning = false
        timer?.invalidate()
        timer = nil
        if installedTap {
            audio.stop()
            audio.inputNode.removeTap(onBus: 0)
            installedTap = false
        }
        if let interruption { NotificationCenter.default.removeObserver(interruption) }
        interruption = nil
    }
}
