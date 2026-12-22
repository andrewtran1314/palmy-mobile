import AVFoundation
import Foundation
import os
import PalmyCore
import whisper

struct WhisperPhrase: Sendable {
    let start: TimeInterval
    let text: String
}

enum WhisperError: Error {
    case modelUnavailable
    case invalidAudio
    case inferenceFailed
}

actor WhisperDecoder {
    static let live = WhisperDecoder(useGPU: true)

    private final class Model {
        let pointer: OpaquePointer

        init?(url: URL, useGPU: Bool) {
            var params = whisper_context_default_params()
            #if targetEnvironment(simulator)
            params.use_gpu = false
            #else
            params.use_gpu = useGPU
            #endif
            guard let pointer = whisper_init_from_file_with_params(url.path, params) else { return nil }
            self.pointer = pointer
        }

        deinit { whisper_free(pointer) }
    }

    static var modelURL: URL? { WhisperModelStore.live.installedURL }

    private let useGPU: Bool
    private let modelURL: @Sendable () -> URL?
    private var model: Model?

    init(useGPU: Bool = false, modelURL: @escaping @Sendable () -> URL? = { WhisperDecoder.modelURL }) {
        self.useGPU = useGPU
        self.modelURL = modelURL
    }

    func prepare() throws {
        if model == nil {
            try Task.checkCancellation()
            guard let url = modelURL(),
                  let loaded = Model(url: url, useGPU: useGPU) else { throw WhisperError.modelUnavailable }
            model = loaded
        }
    }

    func decode(_ window: WhisperAudioWindow, language: String? = nil,
                draft: Bool = false) async throws -> [WhisperPhrase] {
        try Task.checkCancellation()
        try prepare()
        guard let context = model?.pointer else { throw WhisperError.modelUnavailable }
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler(operation: {
            var params = whisper_full_default_params(draft ? WHISPER_SAMPLING_GREEDY : WHISPER_SAMPLING_BEAM_SEARCH)
            params.beam_search.beam_size = 5
            params.suppress_nst = true
            params.n_threads = Int32(min(4, ProcessInfo.processInfo.activeProcessorCount))
            params.translate = false
            params.no_context = true
            params.print_progress = false
            params.print_realtime = false
            params.print_timestamps = false
            params.print_special = false
            params.abort_callback = { data in
                guard let data else { return false }
                return data.assumingMemoryBound(to: OSAllocatedUnfairLock<Bool>.self).pointee.withLock { $0 }
            }

            let rate = WhisperUtterances.rate
            var samples = window.samples
            if samples.count < rate {
                samples += Array(repeating: 0, count: rate - samples.count)
            }
            let code = language?.split(separator: "-").first.map(String.init)
            let hint = code.flatMap { whisper_lang_id($0) >= 0 ? $0 : nil } ?? "auto"
            var signal = cancelled
            let result = withUnsafeMutablePointer(to: &signal) { pointer in
                params.abort_callback_user_data = UnsafeMutableRawPointer(pointer)
                return hint.withCString { hint in
                    params.language = hint
                    return samples.withUnsafeBufferPointer {
                        whisper_full(context, params, $0.baseAddress, Int32($0.count))
                    }
                }
            }
            try Task.checkCancellation()
            guard result == 0 else { throw WhisperError.inferenceFailed }
            return (0..<whisper_full_n_segments(context)).compactMap { index in
                guard let raw = whisper_full_get_segment_text(context, index),
                      let text = String(validatingCString: raw)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !text.isEmpty, !Self.isNonSpeech(text) else { return nil }
                let start = Double(window.start) / Double(rate)
                    + Double(whisper_full_get_segment_t0(context, index)) / 100
                return WhisperPhrase(start: start, text: text)
            }
        }, onCancel: {
            cancelled.withLock { $0 = true }
        })
    }

    private static func isNonSpeech(_ text: String) -> Bool {
        let caption = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]() "))
        return (caption != text.lowercased()
                    && ["blank_audio", "silence", "music", "applause", "nhạc", "im lặng"].contains(caption))
            || text.allSatisfy { $0 == "♪" || $0.isWhitespace }
    }

    func transcribe(_ file: PendingAudioWriter.SegmentFile, language: String?) async throws -> [MeetingSegment] {
        let audio = try AVAudioFile(forReading: file.url)
        guard audio.length > 0, let resampler = WhisperResampler(format: audio.processingFormat),
              let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 8192) else {
            throw WhisperError.invalidAudio
        }
        var utterances = WhisperUtterances()
        var phrases: [WhisperPhrase] = []
        while audio.framePosition < audio.length {
            try Task.checkCancellation()
            try audio.read(into: buffer)
            guard buffer.frameLength > 0, let pcm = resampler.samples(from: buffer) else {
                throw WhisperError.invalidAudio
            }
            for window in utterances.append(pcm) {
                phrases += try await decode(window, language: language)
            }
        }
        if let tail = utterances.finish() { phrases += try await decode(tail, language: language) }
        return phrases.compactMap {
            let text = SpeechPresentation.clean($0.text)
            return text.isEmpty ? nil : MeetingSegment(seconds: Int(file.offsetSeconds + $0.start), text: text)
        }
    }
}
