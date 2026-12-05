import SwiftUI

// Solar icon set (480 Design, CC BY 4.0). Linear for normal state;
// Bold Duotone for selected, split into a base layer (fg) and an accent layer.
// Glyph names: docs/design/mockups/icons/MANIFEST.md → solar/.

public enum PalmyIconName: String, CaseIterable {
    case today, reminders, bills, travel, docs, notes, meetings, library
    case search, settings, scan, photos, paste, type, mic
    case calendar, receipt, send, close, add
    case globe, bell, trash, share, `import`, camera, stop, user
    case back
    case checklist, grid
    case documentAdd = "document-add"
    case checkCircle = "check-circle"
    case checkRead = "check-read"
    case home, soundwave
    case info
}

public struct PalmyIcon: View {
    let name: PalmyIconName
    let selected: Bool
    let size: CGFloat
    let tint: Color

    public init(_ name: PalmyIconName, selected: Bool = false, size: CGFloat = 24,
                tint: Color = PalmyTheme.fg) {
        self.name = name
        self.selected = selected
        self.size = size
        self.tint = tint
    }

    public var body: some View {
        Group {
            if selected {
                ZStack {
                    Image("ic-\(name.rawValue)-accent")
                        .resizable().interpolation(.high)
                        .foregroundStyle(PalmyTheme.accent)
                    Image("ic-\(name.rawValue)-base")
                        .resizable().interpolation(.high)
                        .foregroundStyle(PalmyTheme.fg)
                }
            } else {
                Image("ic-\(name.rawValue)")
                    .resizable().interpolation(.high)
                    .foregroundStyle(tint)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// CC BY 4.0 — show in Settings → About.
public let solarAttribution = "Icons: Solar by 480 Design, CC BY 4.0"
