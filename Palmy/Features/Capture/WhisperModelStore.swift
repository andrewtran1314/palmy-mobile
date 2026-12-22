import CryptoKit
import Darwin
import Foundation
import Observation
import os

struct WhisperModelStore: Sendable {
    struct Model: Sendable {
        let source: URL
        let bytes: Int64
        let sha256: String
    }

    enum InstallError: Error {
        case invalidResponse
        case invalidModel
    }

    static let live = WhisperModelStore(
        directory: URL.applicationSupportDirectory.appending(path: "OfflineSpeech", directoryHint: .isDirectory),
        model: Model(
            source: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-small-q5_1.bin?download=true")!,
            bytes: 190_085_487,
            sha256: "ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb"
        )
    )

    let directory: URL
    let model: Model

    private var destination: URL {
        directory.appending(path: "\(model.sha256).bin", directoryHint: .notDirectory)
    }

    var installedURL: URL? {
        let url = destination
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes?[.type] as? FileAttributeType == .typeRegular,
              (attributes?[.size] as? NSNumber)?.int64Value == model.bytes else {
            return nil
        }
        return url
    }

    func download(progress: @Sendable @escaping (Double) -> Void) async throws {
        guard installedURL == nil else { return }
        var request = URLRequest(url: model.source, cachePolicy: .reloadIgnoringLocalCacheData)
        request.timeoutInterval = 45
        let temporary = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let transfer = ModelTransfer(bytes: model.bytes, temporary: temporary, update: progress)
        try await transfer.download(request)
        try install(downloaded: temporary)
    }

    func install(downloaded url: URL) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              (attributes[.size] as? NSNumber)?.int64Value == model.bytes else {
            throw InstallError.invalidModel
        }
        let reader = try FileHandle(forReadingFrom: url)
        defer { try? reader.close() }
        var hash = SHA256()
        while let chunk = try reader.read(upToCount: 1_048_576), !chunk.isEmpty {
            try Task.checkCancellation()
            hash.update(data: chunk)
        }
        let checksum = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard checksum == model.sha256 else { throw InstallError.invalidModel }
        try Task.checkCancellation()

        let fm = FileManager.default
        var folder = directory
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var options = URLResourceValues()
        options.isExcludedFromBackup = true
        try folder.setResourceValues(options)
        let staging = folder.appending(path: UUID().uuidString, directoryHint: .notDirectory)
        defer { try? fm.removeItem(at: staging) }
        try fm.moveItem(at: url, to: staging)
        try Task.checkCancellation()
        guard rename(staging.path, destination.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private final class ModelTransfer: NSObject, URLSessionDownloadDelegate {
        private struct TransferState {
            var task: URLSessionDownloadTask?
            var cancelled = false
            var continuation: CheckedContinuation<Void, Error>?
            var fileResult: Result<Void, Error> = .failure(InstallError.invalidResponse)
        }

        let bytes: Int64
        let temporary: URL
        let update: @Sendable (Double) -> Void
        private let state = OSAllocatedUnfairLock(initialState: TransferState())

        init(bytes: Int64, temporary: URL, update: @Sendable @escaping (Double) -> Void) {
            self.bytes = bytes
            self.temporary = temporary
            self.update = update
        }

        func download(_ request: URLRequest) async throws {
            let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
            defer { session.finishTasksAndInvalidate() }
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let task = session.downloadTask(with: request)
                    let cancelled = state.withLock {
                        $0.task = task
                        $0.continuation = continuation
                        return $0.cancelled
                    }
                    if cancelled { task.cancel() } else { task.resume() }
                }
            } onCancel: {
                let task = self.state.withLock {
                    $0.cancelled = true
                    return $0.task
                }
                task?.cancel()
            }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                        totalBytesExpectedToWrite: Int64) {
            guard totalBytesWritten <= bytes else { downloadTask.cancel(); return }
            update((100 * Double(totalBytesWritten) / Double(bytes)).rounded(.down) / 100)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didFinishDownloadingTo location: URL) {
            let result = Result {
                guard let http = downloadTask.response as? HTTPURLResponse, http.statusCode == 200,
                      http.url?.scheme == "https" else { throw InstallError.invalidResponse }
                try FileManager.default.moveItem(at: location, to: temporary)
            }
            state.withLock { $0.fileResult = result }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let (continuation, result) = state.withLock {
                let completed = ($0.continuation, $0.fileResult)
                $0 = TransferState()
                return completed
            }
            if let error { continuation?.resume(throwing: error) }
            else { continuation?.resume(with: result) }
        }
    }
}

@MainActor @Observable
final class OfflineSpeechDownload {
    static let shared = OfflineSpeechDownload()

    enum State: Equatable {
        case notInstalled, downloading(Double), installed, failed
    }

    private(set) var state: State
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var downloadID: UUID?

    private init() {
        state = WhisperModelStore.live.installedURL == nil ? .notInstalled : .installed
    }

    func start(onInstalled: @MainActor @escaping () -> Void) {
        guard task == nil else { return }
        let store = WhisperModelStore.live
        if store.installedURL != nil {
            state = .installed
            return
        }
        let id = UUID()
        downloadID = id
        state = .downloading(0)
        task = Task { [weak self] in
            let installed: Bool
            do {
                try await store.download { [weak self] progress in
                    Task { @MainActor in
                        guard let self, self.downloadID == id,
                              case .downloading(let previous) = self.state, progress > previous else { return }
                        self.state = .downloading(progress)
                    }
                }
                installed = true
            } catch {
                installed = false
            }
            guard let self, self.downloadID == id else { return }
            self.downloadID = nil
            self.task = nil
            self.state = installed ? .installed : (Task.isCancelled ? .notInstalled : .failed)
            if installed { onInstalled() }
        }
    }

    func cancel() {
        task?.cancel()
    }
}
