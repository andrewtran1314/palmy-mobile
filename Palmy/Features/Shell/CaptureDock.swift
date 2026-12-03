import SwiftUI

/// Bottom capture dock: Scan · Photos | raised 64pt marigold mic | Paste · Type.
/// Actions are wired by the caller (no-ops until the capture task).
struct CaptureDock: View {
    var onScan: () -> Void = {}
    var onPhotos: () -> Void = {}
    var onFiles: () -> Void = {}
    var onMic: () -> Void = {}
    var onPaste: () -> Void = {}
    var onType: () -> Void = {}

    var body: some View {
        HStack {
            HStack(spacing: 20) {
                item(icon: .scan, label: "Scan", action: onScan)
                Menu {
                    Button("Photo library", action: onPhotos)
                    Button("Files", action: onFiles)
                } label: {
                    VStack(spacing: 2) {
                        PalmyIcon(.photos, size: 22)
                        Text("Photos").font(.system(size: 9.5)).foregroundStyle(PalmyTheme.fgMuted)
                    }
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
            }
            Spacer()
            HStack(spacing: 20) {
                item(icon: .paste, label: "Paste", action: onPaste)
                item(icon: .type, label: "Type", action: onType)
            }
        }
        .padding(.horizontal, 20)
        .frame(height: 64)
        .background(PalmyTheme.surface, in: Capsule())
        .overlay(Capsule().strokeBorder(PalmyTheme.border, lineWidth: 0.5))
        .shadow(color: PalmyTheme.fg.opacity(0.06), radius: 1, x: 0, y: 1)
        .overlay(alignment: .top) {
            Button(action: onMic) {
                PalmyIcon(.mic, size: 28)
                    .foregroundStyle(PalmyTheme.onAccent)
                    .frame(width: 64, height: 64)
                    .background(PalmyTheme.accent, in: Circle())
                    .shadow(color: PalmyTheme.fg.opacity(0.06), radius: 1, x: 0, y: 1)
            }
            .offset(y: -12)
            .accessibilityLabel("Voice capture")
        }
    }

    private func item(icon: PalmyIconName, label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                PalmyIcon(icon, size: 22)
                Text(label).font(.system(size: 9.5)).foregroundStyle(PalmyTheme.fgMuted)
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
