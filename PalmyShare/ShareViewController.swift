import UIKit
import SwiftUI
import UniformTypeIdentifiers
import PalmyCore

/// Share extension: drops the payload into the App Group inbox, shows a tiny
/// "Saved to Palmy" sheet and closes — no compose UI.
final class ShareViewController: UIViewController {
    private let inbox = Inbox()
    /// Set when any provider was refused for exceeding the file cap — the
    /// toast then explains instead of claiming "Saved".
    private var refusedOversize = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        Task { await process() }
    }

    private func process() async {
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        for item in items {
            for provider in item.attachments ?? [] {
                await drop(provider)
            }
        }
        await MainActor.run { showSaved() }
        #if DEBUG
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        #else
        try? await Task.sleep(nanoseconds: 800_000_000)
        #endif
        extensionContext?.completeRequest(returningItems: nil)
    }

    /// Files over `Limits.maxFileBytes` (25 MB) are refused — matching the
    /// Worker's hard cap. Anything too big never enters the inbox.
    private func refuseIfOversize(_ url: URL) -> Bool {
        let size = (try? FileManager.default
            .attributesOfItem(atPath: url.path)[.size] as? Int) ?? nil
        let tooBig = (size ?? 0) > Limits.maxFileBytes
        if tooBig { refusedOversize = true }
        return tooBig
    }

    private func refuseIfOversize(_ data: Data) -> Bool {
        let tooBig = data.count > Limits.maxFileBytes
        if tooBig { refusedOversize = true }
        return tooBig
    }

    /// text, URL, image and PDF payloads → one inbox drop each.
    private func drop(_ provider: NSItemProvider) async {
        if provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) {
            let item = await load(provider, type: UTType.pdf.identifier)
            if let url = item as? URL {
                guard !refuseIfOversize(url), let data = try? Data(contentsOf: url) else { return }
                try? inbox.drop(data: data, mime: "application/pdf")
            } else if let data = item as? Data, !refuseIfOversize(data) {
                try? inbox.drop(data: data, mime: "application/pdf")
            }
        } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            // loadFileRepresentation preserves the original bytes — including
            // EXIF GPS — where loadItem may hand back a re-encoded UIImage.
            if let file = await loadFile(provider, type: UTType.image.identifier) {
                try? inbox.drop(data: file.data, mime: "image/\(file.ext)")
            } else if !refusedOversize {
                let item = await load(provider, type: UTType.image.identifier)
                if let url = item as? URL {
                    guard !refuseIfOversize(url), let data = try? Data(contentsOf: url) else { return }
                    try? inbox.drop(data: data, mime: "image/\(url.pathExtension)")
                } else if let data = item as? Data, !refuseIfOversize(data) {
                    try? inbox.drop(data: data, mime: "image/png")
                } else if let image = item as? UIImage, let data = image.pngData() {
                    try? inbox.drop(data: data, mime: "image/png")
                }
            }
        } else if provider.hasItemConformingToTypeIdentifier(UTType.audio.identifier) {
            // Voice Memos & friends share an audio file; it becomes a
            // meeting (transcribed), not a note — the app routes .audio
            // inbox drops through the meeting import pipeline.
            let item = await load(provider, type: UTType.audio.identifier)
            if let url = item as? URL {
                guard !refuseIfOversize(url), let data = try? Data(contentsOf: url) else { return }
                try? inbox.drop(data: data, mime: "audio/\(url.pathExtension)",
                                originalName: provider.suggestedName
                                    ?? url.deletingPathExtension().lastPathComponent)
            } else if let data = item as? Data, !refuseIfOversize(data) {
                try? inbox.drop(data: data, mime: "audio/mp4",
                                originalName: provider.suggestedName)
            }
        } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
                  let url = await load(provider, type: UTType.url.identifier) as? URL {
            try? inbox.drop(text: url.absoluteString, kind: .url)
        } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                  let text = await load(provider, type: UTType.plainText.identifier) as? String {
            try? inbox.drop(text: text, kind: .text)
        }
    }

    private func load(_ provider: NSItemProvider, type: String) async -> Any? {
        await withCheckedContinuation { cont in
            provider.loadItem(forTypeIdentifier: type, options: nil) { item, _ in
                cont.resume(returning: item)
            }
        }
    }

    /// File bytes straight off the provider's temp URL — it is only valid
    /// inside the callback, so read eagerly. nil when unsupported.
    private func loadFile(_ provider: NSItemProvider, type: String) async -> (data: Data, ext: String)? {
        await withCheckedContinuation { cont in
            provider.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
                guard let url, !self.refuseIfOversize(url),
                      let data = try? Data(contentsOf: url) else {
                    cont.resume(returning: nil)
                    return
                }
                let ext = url.pathExtension.isEmpty ? "jpeg" : url.pathExtension
                cont.resume(returning: (data, ext))
            }
        }
    }

    @MainActor private func showSaved() {
        let host = UIHostingController(rootView: SavedToast(refused: refusedOversize))
        host.view.backgroundColor = .clear
        addChild(host)
        view.addSubview(host.view)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            host.view.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            host.view.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
        host.didMove(toParent: self)
    }
}

private struct SavedToast: View {
    var refused = false

    var body: some View {
        VStack(spacing: 10) {
            PalmyMascot(state: refused ? .sleepy : .happy, size: 44)
            Text(refused ? "File is over 25 MB — too large to save" : "Saved to Palmy")
                .font(PalmyFont.callout)
                .foregroundStyle(PalmyTheme.fg)
        }
        .padding(.horizontal, 28).padding(.vertical, 20)
        .background(PalmyTheme.surface,
                    in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.sheet, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: PalmyTheme.Radius.sheet, style: .continuous)
            .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
    }
}
