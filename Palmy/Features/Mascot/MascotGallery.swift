import SwiftUI

#if DEBUG
/// DEBUG-only gallery for screenshot comparison with the mockup.
/// Reachable via launch argument -PalmyMascotGallery.
struct MascotGallery: View {
    private let states: [(PalmyState, String)] = [
        (.idle, "idle"), (.listening, "listening"), (.reading, "reading"),
        (.happy, "happy"), (.sleepy, "sleepy"),
    ]

    var body: some View {
        ScrollView {
            ForEach(states, id: \.1) { state, name in
                HStack(spacing: PalmyTheme.Spacing.xl) {
                    PalmyMascot(state: state, size: 120)
                    PalmyMascot(state: state, size: 44)
                    Text(name).font(PalmyFont.footnote).foregroundStyle(PalmyTheme.fgMuted)
                }
                .padding(.vertical, PalmyTheme.Spacing.md)
            }
        }
        .frame(maxWidth: .infinity)
        .background(PalmyTheme.bg)
    }
}
#endif
