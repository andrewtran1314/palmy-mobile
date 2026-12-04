import SwiftUI

/// v8 navigation: bottom row = tab capsule (Home, Library, Notetaker) + a
/// round mic action button at its right end, iOS 26 style.
enum PalmyTab: String, CaseIterable {
    case home, library, notetaker

    var title: LocalizedStringKey {
        switch self {
        case .home: "Home"
        case .library: "Library"
        case .notetaker: "Notetaker"
        }
    }

    var icon: PalmyIconName {
        switch self {
        case .home: return .home
        case .library: return .library
        case .notetaker: return .soundwave
        }
    }
}

/// Floating capsule: surface fill, hairline, subtle shadow, equal thirds.
struct PalmyTabBar<Center: View>: View {
    @Binding var tab: PalmyTab
    /// Sits between Library and Notetaker (the mic).
    @ViewBuilder var center: Center

    var body: some View {
        HStack(spacing: 0) {
            ForEach(PalmyTab.allCases, id: \.self) { t in
                if t == .notetaker {
                    center.frame(maxWidth: .infinity)
                }
                Button {
                    withAnimation(.easeOut(duration: 0.2)) { tab = t }
                } label: {
                    VStack(spacing: 2) {
                        PalmyIcon(t.icon, selected: tab == t, size: 24)
                        Text(t.title)
                            .font(.system(size: 11,
                                          weight: tab == t ? .semibold : .regular))
                            .foregroundStyle(tab == t ? PalmyTheme.fg : PalmyTheme.fgMuted)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(t.title)
                .accessibilityAddTraits(tab == t ? .isSelected : [])
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 8)
        .background(PalmyTheme.surface, in: Capsule())
        .overlay(Capsule().strokeBorder(PalmyTheme.border, lineWidth: 0.5))
        .shadow(color: PalmyTheme.fg.opacity(0.06), radius: 1, x: 0, y: 1)
    }
}

/// Round accent action button at the right end of the bottom row, matching
/// the capsule's height: tap → listening session, hold → hold-to-talk (same
/// DragGesture as the old dock mic — a Button can't carry the hold). While
/// listening or held the fill shifts to accentFoot and it scales down a touch.
struct FloatingMicButton: View {
    /// Driven by the caller while a hold is in progress.
    var listening = false
    var onMic: () -> Void = {}
    var onVoiceHoldStart: () -> Void = {}
    var onVoiceHoldMove: (CGFloat) -> Void = { _ in }
    var onVoiceHoldEnd: (Bool) -> Void = { _ in }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pressStart: Date?
    @State private var holding = false
    @State private var holdTask: Task<Void, Never>?

    private var pressed: Bool { holding || listening }

    var body: some View {
        PalmyIcon(.mic, size: 24)
            .foregroundStyle(PalmyTheme.onAccent)
            .frame(width: 48, height: 48)
            .background(pressed ? PalmyTheme.accentFoot : PalmyTheme.accent,
                        in: Circle())
            .scaleEffect(pressed && !reduceMotion ? 0.96 : 1)
            .animation(.easeOut(duration: 0.15), value: pressed)
            .contentShape(Circle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Talk to Palmy")
            .accessibilityHint("Opens a capture. Add photos or files inside.")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default) { onMic() }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        if pressStart == nil {
                            pressStart = Date()
                            holdTask = Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 300_000_000)
                                guard !Task.isCancelled, pressStart != nil, !holding
                                else { return }
                                holding = true
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                onVoiceHoldStart()
                            }
                        }
                        if holding { onVoiceHoldMove(v.translation.width) }
                    }
                    .onEnded { v in
                        holdTask?.cancel()
                        holdTask = nil
                        pressStart = nil
                        if holding {
                            holding = false
                            onVoiceHoldEnd(v.translation.width < -80)
                        } else {
                            onMic()
                        }
                    }
            )
    }

}

/// Shared top header for the three tabs: Palmy avatar → drawer, a center
/// slot (Home's date, or a screen title + count), and the bell → Reminders.
struct MainTabHeader<Center: View>: View {
    @Environment(AppEnvironment.self) private var env
    var overdue = 0
    let onMenu: () -> Void
    let onBell: () -> Void
    @ViewBuilder let center: () -> Center

    var body: some View {
        HStack(spacing: PalmyTheme.Spacing.md) {
            Button(action: onMenu) {
                PalmyMascot(state: env.mascotCelebrating ? .happy : .idle, size: 36)
            }
            .frame(width: 44, height: 44)
            .accessibilityLabel("Open menu")
            center()
            Spacer()
            BellButton(overdue: overdue, action: onBell)
        }
        .padding(.horizontal, PalmyTheme.Spacing.lg)
        .padding(.top, PalmyTheme.Spacing.sm)
    }
}

/// Bell → Reminders with an 8pt danger dot while anything is overdue.
struct BellButton: View {
    var overdue = 0
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            PalmyIcon(.bell, size: 24)
                .overlay(alignment: .topTrailing) {
                    if overdue > 0 {
                        Circle()
                            .fill(PalmyTheme.danger)
                            .frame(width: 8, height: 8)
                            .offset(x: 2, y: -2)
                    }
                }
        }
        .frame(width: 44, height: 44)
        .accessibilityLabel(overdue > 0
                            ? Text("Reminders, \(overdue) overdue")
                            : Text("Reminders"))
        .accessibilityIdentifier("homeBell")
    }
}
