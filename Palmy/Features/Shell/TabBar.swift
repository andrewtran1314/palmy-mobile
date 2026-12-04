import SwiftUI

/// v7 navigation: bottom tab bar (custom, not TabView chrome) + a floating
/// mic above it. Tabs: Home, Library, Notetaker (placeholder).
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
struct PalmyTabBar: View {
    @Binding var tab: PalmyTab

    var body: some View {
        HStack(spacing: 0) {
            ForEach(PalmyTab.allCases, id: \.self) { t in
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

/// 60pt accent circle over the tab bar: tap → listening session, hold →
/// hold-to-talk (same DragGesture as the old dock mic — a Button can't carry
/// the hold). The Palmy leaf sprout sways gently while held.
struct FloatingMicButton: View {
    /// Driven by the caller while a hold is in progress (sprout sway).
    var listening = false
    var onMic: () -> Void = {}
    var onVoiceHoldStart: () -> Void = {}
    var onVoiceHoldMove: (CGFloat) -> Void = { _ in }
    var onVoiceHoldEnd: (Bool) -> Void = { _ in }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pressStart: Date?
    @State private var holding = false
    @State private var holdTask: Task<Void, Never>?
    @State private var sway = false

    var body: some View {
        PalmyIcon(.mic, size: 28)
            .foregroundStyle(PalmyTheme.onAccent)
            .frame(width: 60, height: 60)
            .background(holding ? PalmyTheme.accentFoot : PalmyTheme.accent,
                        in: Circle())
            .background(Circle().fill(PalmyTheme.bg).padding(-4))
            .overlay(alignment: .topLeading) {
                LeafSprout(size: 30)
                    .rotationEffect(.degrees(swaying ? 6 : 0),
                                    anchor: UnitPoint(x: 1, y: 1))
                    .offset(x: 7, y: -13)
            }
            .shadow(color: PalmyTheme.fg.opacity(0.12), radius: 8, x: 0, y: 3)
            .contentShape(Circle())
            .onChange(of: holding) { _, h in sway = h }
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

    private var swaying: Bool {
        (holding || listening) && !reduceMotion
    }
}

/// The mascot's palm sprout on its own — same stem + leaf paths as PalmyMascot
/// (120-unit space, leaf bbox x24–60 · y7–26), accent leaf, ink stroke.
struct LeafSprout: View {
    var size: CGFloat = 18

    var body: some View {
        Canvas { ctx, s in
            let k = s.width / 36
            ctx.scaleBy(x: k, y: k)
            ctx.translateBy(x: -24, y: -7)
            var stem = Path()
            stem.move(to: CGPoint(x: 60, y: 26))
            stem.addCurve(to: CGPoint(x: 54, y: 13),
                          control1: CGPoint(x: 59, y: 21),
                          control2: CGPoint(x: 57, y: 17))
            ctx.stroke(stem, with: .color(PalmyTheme.fg),
                       style: StrokeStyle(lineWidth: 3, lineCap: .round))
            var leaf = Path()
            leaf.move(to: CGPoint(x: 54, y: 14))
            leaf.addCurve(to: CGPoint(x: 24, y: 20),
                          control1: CGPoint(x: 45, y: 7),
                          control2: CGPoint(x: 32, y: 9))
            leaf.addCurve(to: CGPoint(x: 54, y: 14),
                          control1: CGPoint(x: 35, y: 24),
                          control2: CGPoint(x: 50, y: 21))
            leaf.closeSubpath()
            ctx.fill(leaf, with: .color(PalmyTheme.accent))
            ctx.stroke(leaf, with: .color(PalmyTheme.fg), lineWidth: 1.5)
        }
        .frame(width: size, height: size * 19 / 36)
        .accessibilityHidden(true)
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
