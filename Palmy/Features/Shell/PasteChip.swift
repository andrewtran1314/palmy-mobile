import SwiftUI

/// What the clipboard currently offers — detected via has* flags only, so no
/// read happens until the user taps PasteButton (no iOS paste banner).
enum PasteChipKind {
    case link, text, image

    var copy: LocalizedStringKey {
        switch self {
        case .link: return "Link on your clipboard"
        case .text: return "Text on your clipboard"
        case .image: return "Image on your clipboard"
        }
    }
}

enum ClipboardPayload {
    case text(String)
    case images([Data])
}

/// Contextual chip floating just above the dock when the clipboard has
/// content: description + PasteButton + close.
struct PasteChip: View {
    let kind: PasteChipKind
    var onSave: (ClipboardPayload) -> Void
    var onClose: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            PalmyIcon(.paste, size: 14)
                .foregroundStyle(PalmyTheme.fgMuted)
            Text(kind.copy)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(PalmyTheme.fg)
                .lineLimit(1)
            PasteButton(supportedContentTypes: [.url, .plainText, .image]) { _ in
                let pb = UIPasteboard.general
                if let url = pb.url {
                    onSave(.text(url.absoluteString))
                } else if let string = pb.string {
                    onSave(.text(string))
                } else if let images = pb.images {
                    onSave(.images(images.compactMap {
                        $0.jpegData(compressionQuality: 0.9)
                    }))
                }
            }
            .labelStyle(.titleAndIcon)
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .tint(PalmyTheme.accent)
            .controlSize(.small)
            Button(action: onClose) {
                PalmyIcon(.close, size: 14)
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
            .padding(.trailing, -14)
        }
        .padding(.leading, 14)
        .frame(height: 40)
        .background(PalmyTheme.surface, in: Capsule())
        .overlay(Capsule().strokeBorder(PalmyTheme.border, lineWidth: 0.5))
        .shadow(color: PalmyTheme.fg.opacity(0.06), radius: 1, x: 0, y: 1)
    }
}
