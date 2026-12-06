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

/// Floating capsule: surface fill, hairline, subtle shadow, four equal cells —
/// Home, Library, Capture (an action, never selected), Notetaker.
struct PalmyTabBar: View {
    @Binding var tab: PalmyTab
    var onCapture: () -> Void = {}

    var body: some View {
        HStack(spacing: 0) {
            cell(.home)
            cell(.library)
            captureCell
            cell(.notetaker)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 8)
        .background(PalmyTheme.surface, in: Capsule())
        .overlay(Capsule().strokeBorder(PalmyTheme.border, lineWidth: 0.5))
        .shadow(color: PalmyTheme.fg.opacity(0.06), radius: 1, x: 0, y: 1)
    }

    private func cell(_ t: PalmyTab) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.2)) { tab = t }
        } label: {
            cellContent(icon: t.icon, title: t.title, selected: tab == t)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(t.title)
        .accessibilityAddTraits(tab == t ? .isSelected : [])
    }

    /// Same Solar treatment as the tabs, always unselected — it opens the
    /// capture session instead of switching tabs.
    private var captureCell: some View {
        Button(action: onCapture) {
            cellContent(icon: .mic, title: "Capture", selected: false)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Capture")
    }

    private func cellContent(icon: PalmyIconName, title: LocalizedStringKey,
                             selected: Bool) -> some View {
        VStack(spacing: 2) {
            PalmyIcon(icon, selected: selected, size: 24)
            Text(title)
                .font(.system(size: 11, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? PalmyTheme.fg : PalmyTheme.fgMuted)
        }
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(Rectangle())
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
    /// Extra button(s) left of the bell — e.g. Notetaker's "New meeting" +.
    var trailing: AnyView? = nil

    var body: some View {
        HStack(spacing: PalmyTheme.Spacing.md) {
            Button(action: onMenu) {
                PalmyMascot(state: env.mascotCelebrating ? .happy : .idle, size: 36)
            }
            .frame(width: 44, height: 44)
            .accessibilityLabel("Open menu")
            center()
            Spacer()
            if let trailing { trailing }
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
