import SwiftUI
import UIKit

// Brand tokens — the ONLY file allowed to contain hex literals (DESIGN.md).
// Roles, values and rules: DESIGN.md → "Brand tokens".

extension UIColor {
    fileprivate convenience init(hex: String) {
        var s = hex
        if s.hasPrefix("#") { s.removeFirst() }
        var v: UInt64 = 0
        Scanner(string: s).scanHexInt64(&v)
        self.init(red: CGFloat((v >> 16) & 0xFF) / 255,
                  green: CGFloat((v >> 8) & 0xFF) / 255,
                  blue: CGFloat(v & 0xFF) / 255,
                  alpha: 1)
    }

    fileprivate static func dynamic(_ light: String, _ dark: String) -> UIColor {
        UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light)
        }
    }

    /// sRGB-over-background mix, equivalent to CSS color-mix(in srgb, a p%, b).
    fileprivate func mixing(over other: UIColor, percent p: CGFloat, inDark dark: Bool) -> UIColor {
        let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        let a = resolvedColor(with: traits)
        let b = other.resolvedColor(with: traits)
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, al: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        a.getRed(&r1, green: &g1, blue: &b1, alpha: &al)
        b.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return UIColor(red: r1 * p + r2 * (1 - p),
                       green: g1 * p + g2 * (1 - p),
                       blue: b1 * p + b2 * (1 - p), alpha: 1)
    }
}

/// Raw UIColor tokens (also used by the ThemeTests contrast checks).
public enum PalmyUIColor {
    public static let bg = UIColor.dynamic("#FAF9F7", "#121110")
    public static let surface = UIColor.dynamic("#FFFFFF", "#1B1A18")
    public static let surfaceRaised = UIColor.dynamic("#FFFFFF", "#24221F")
    public static let fg = UIColor.dynamic("#1A1814", "#EDEAE4")
    public static let fgMuted = UIColor.dynamic("#625D55", "#A39E95")
    public static let border = UIColor.dynamic("#ECE9E3", "#2E2B27")
    public static let accent = UIColor.dynamic("#F2A900", "#FFC233")
    public static let onAccent = UIColor.dynamic("#1A1814", "#1A1814")
    public static let danger = UIColor.dynamic("#C4321C", "#FF7B63")
    /// Voice-reactive listening glow — warm marigold; in dark mode slightly
    /// deeper so it reads as a glow, not a flashlight.
    public static let listeningGlow = UIColor.dynamic("#F2A900", "#FFB84D")

    // accentSoft = accent 28% over bg; dangerSoft = danger 14% over bg
    public static let accentSoft = UIColor { t in
        let d = t.userInterfaceStyle == .dark
        return UIColor.dynamic("#F2A900", "#FFC233")
            .mixing(over: UIColor.dynamic("#FAF9F7", "#121110"), percent: 0.28, inDark: d)
    }
    public static let dangerSoft = UIColor { t in
        let d = t.userInterfaceStyle == .dark
        return UIColor.dynamic("#C4321C", "#FF7B63")
            .mixing(over: UIColor.dynamic("#FAF9F7", "#121110"), percent: 0.14, inDark: d)
    }

    // feet = accent 88% + fg 12% (from the approved mascot SVG)
    public static let accentFoot = UIColor { t in
        let d = t.userInterfaceStyle == .dark
        return UIColor.dynamic("#F2A900", "#FFC233")
            .mixing(over: UIColor.dynamic("#1A1814", "#EDEAE4"), percent: 0.88, inDark: d)
    }
}

public enum PalmyTheme {
    public static let bg = Color(uiColor: PalmyUIColor.bg)
    public static let surface = Color(uiColor: PalmyUIColor.surface)
    public static let surfaceRaised = Color(uiColor: PalmyUIColor.surfaceRaised)
    public static let fg = Color(uiColor: PalmyUIColor.fg)
    public static let fgMuted = Color(uiColor: PalmyUIColor.fgMuted)
    public static let border = Color(uiColor: PalmyUIColor.border)
    public static let accent = Color(uiColor: PalmyUIColor.accent)
    public static let onAccent = Color(uiColor: PalmyUIColor.onAccent)
    public static let danger = Color(uiColor: PalmyUIColor.danger)
    public static let accentSoft = Color(uiColor: PalmyUIColor.accentSoft)
    public static let dangerSoft = Color(uiColor: PalmyUIColor.dangerSoft)
    public static let accentFoot = Color(uiColor: PalmyUIColor.accentFoot)
    public static let listeningGlow = Color(uiColor: PalmyUIColor.listeningGlow)

    public enum Radius {
        public static let control: CGFloat = 8
        public static let card: CGFloat = 12
        public static let sheet: CGFloat = 18
    }

    public enum Spacing {
        public static let xs: CGFloat = 4
        public static let sm: CGFloat = 8
        public static let md: CGFloat = 12
        public static let lg: CGFloat = 16
        public static let xl: CGFloat = 24
        public static let xxl: CGFloat = 32
    }

    public static let spring = Animation.spring(response: 0.35, dampingFraction: 0.85)
}

public extension View {
    /// Card depth: 0.5pt hairline + 0 1 2 shadow at fg 6%.
    func palmyCard(radius: CGFloat = PalmyTheme.Radius.card) -> some View {
        background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(PalmyTheme.surfaceRaised)
                .shadow(color: PalmyTheme.fg.opacity(0.06), radius: 1, x: 0, y: 1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(PalmyTheme.border, lineWidth: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}
