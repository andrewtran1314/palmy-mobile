import Foundation
import UIKit
import PalmyCore
import GRDB

/// Turns dock saves into items/reminders, drains the queue, and feeds back
/// (haptic + drop-in flag + mascot celebration) to the shell.
final class CaptureCoordinator {
    let db: PalmyDatabase
    let repo: ItemRepository
    let capture: CaptureService
    let queue: AIJobQueue
    let deviceId: String
    let now: () -> Date
    var reschedule: () async -> Void = {}
    var celebrate: () -> Void = {}
    var onDroppedIn: (UUID) -> Void = { _ in }

    init(db: PalmyDatabase, repo: ItemRepository, capture: CaptureService,
         queue: AIJobQueue, deviceId: String, now: @escaping () -> Date) {
        self.db = db
        self.repo = repo
        self.capture = capture
        self.queue = queue
        self.deviceId = deviceId
        self.now = now
    }

    convenience init(env: AppEnvironment) {
        self.init(db: env.db, repo: env.repo, capture: env.capture,
                  queue: env.queue, deviceId: env.deviceId, now: env.now)
        reschedule = { await env.rescheduleNotifications() }
        celebrate = { env.celebrate() }
    }

    private func afterSave(_ itemId: UUID?) {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        celebrate()
        if let itemId { onDroppedIn(itemId) }
        Task { await queue.drain() }
    }

    func saveImages(_ images: [Data], source: ItemSource) {
        Task {
            guard !images.isEmpty else { return }
            if let item = try? await capture.capture(images: images, source: source) {
                afterSave(item.id)
            }
        }
    }

    /// Files-app import: PDFs keep their original file, images become pages.
    func saveFiles(urls: [URL]) {
        Task {
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                if url.pathExtension.lowercased() == "pdf" {
                    if let item = try? await capture.ingestPDF(url) { afterSave(item.id) }
                } else if let data = try? Data(contentsOf: url),
                          let item = try? await capture.capture(images: [data], source: .photo) {
                    afterSave(item.id)
                }
                if scoped { url.stopAccessingSecurityScopedResource() }
            }
        }
    }

    func saveText(_ text: String, source: ItemSource = .text) {
        Task {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            if let item = try? await capture.capture(text: trimmed, source: source) {
                afterSave(item.id)
            }
        }
    }

    /// Voice sheet save: reminder if the draft carries a fire time, else a note.
    func saveVoice(draft: ReminderDraft, transcript: String, durationSeconds: Double = 0) {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        Task {
            if let fireAt = draft.fireAt {
                let title = draft.title.isEmpty ? String(text.prefix(60)) : draft.title
                let reminder = Reminder(
                    id: UUID(), createdAt: now(), updatedAt: now(), deletedAt: nil,
                    deviceId: deviceId, itemId: nil, title: title,
                    anchorFieldKey: draft.anchorFieldKey,
                    offsetSeconds: draft.offsetSeconds, fireAt: fireAt,
                    timeZoneId: TimeZone.current.identifier, origin: .user,
                    state: .scheduled, notificationId: nil)
                try? await db.queue.write { d in try reminder.insert(d) }
                await reschedule()
                afterSave(nil)
            } else if let item = try? await capture.capture(text: text, source: .voice) {
                // Voice saves become notes — including anchored drafts with no
                // resolvable item (the slip tells the user to open the bill).
                var patched = item
                patched.kind = .note
                if !draft.title.isEmpty { patched.title = draft.title }
                else if patched.title.isEmpty { patched.title = String(text.prefix(40)) }
                try? repo.update(patched)
                if durationSeconds > 0 {
                    var fields = (try? repo.fields(itemId: item.id)) ?? []
                    fields.append(ExtractedField(
                        id: UUID(), createdAt: now(), updatedAt: now(), deletedAt: nil,
                        deviceId: deviceId, itemId: item.id, key: "durationSeconds",
                        value: String(Int(durationSeconds)), valueType: .text,
                        confidence: 1, origin: .user))
                    try? repo.setFields(itemId: item.id, fields)
                }
                afterSave(item.id)
            }
        }
    }
}
