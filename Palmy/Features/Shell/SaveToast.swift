import SwiftUI
import PalmyCore

/// Post-save toast above the dock: "Saved" (+ "· 🔔 <when>" when a reminder
/// was created), Edit → item detail, Undo → soft-delete the session's item.
/// Auto-hides after 5s; announced to VoiceOver.
struct SaveToast: View {
    let result: CaptureCoordinator.SavedResult
    var onEdit: () -> Void
    var onUndo: () -> Void
    var onHide: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(text)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(PalmyTheme.fg)
                .lineLimit(1)
            Spacer(minLength: 0)
            Button("Edit", action: onEdit)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(PalmyTheme.fg)
                .frame(minWidth: 44, minHeight: 36)
                .contentShape(Rectangle())
            Button("Undo", action: onUndo)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(PalmyTheme.fg)
                .frame(minWidth: 44, minHeight: 36)
                .contentShape(Rectangle())
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .frame(height: 48)
        .background(PalmyTheme.surface, in: Capsule())
        .overlay(Capsule().strokeBorder(PalmyTheme.border, lineWidth: 0.5))
        .shadow(color: PalmyTheme.fg.opacity(0.08), radius: 4, x: 0, y: 2)
        .padding(.horizontal, PalmyTheme.Spacing.md)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(text))
        .accessibilityAddTraits(.isButton)
        .onAppear {
            UIAccessibility.post(notification: .announcement,
                                 argument: String(localized: "\(text)"))
            Task {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run { onHide() }
            }
        }
        .accessibilityIdentifier("saveToast")
    }

    private var text: String {
        if let fire = result.reminder?.fireAt {
            let when = fire.formatted(.dateTime.weekday(.abbreviated)
                .day().month(.abbreviated).hour().minute())
            return String(localized: "Saved · 🔔 \(when)")
        }
        return String(localized: "Saved")
    }
}
