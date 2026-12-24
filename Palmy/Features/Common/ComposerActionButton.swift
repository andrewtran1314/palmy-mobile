import SwiftUI

/// The round action at the end of a composer pill: accent circle holding
/// a mic when the field is empty and a send arrow when there's text.
/// Sits INSIDE the pill — 40pt circle, 44pt hit area — never overflowing
/// the capsule's edge.
struct ComposerActionButton: View {
    let hasText: Bool
    let label: String
    var isProminent = true
    var recording = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(isProminent ? PalmyTheme.accent : .clear)
                    .frame(width: 40, height: 40)
                PalmyIcon(hasText ? .send : (recording ? .stop : .mic), size: 20,
                          tint: isProminent ? PalmyTheme.onAccent : PalmyTheme.fg)
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
