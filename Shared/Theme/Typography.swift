import SwiftUI

// Type roles: DESIGN.md → "Fonts". Be Vietnam Pro carries titles/amounts/speech;
// SF carries body, fields and labels. Amounts/dates use tabular digits.

public enum PalmyFont {
    public enum BVP {
        public static let regular = "BeVietnamPro-Regular"
        public static let medium = "BeVietnamPro-Medium"
        public static let semibold = "BeVietnamPro-SemiBold"
        public static let bold = "BeVietnamPro-Bold"
    }

    public static func bvp(_ name: String, size: CGFloat, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom(name, size: size, relativeTo: style)
    }

    /// Section/screen titles, e.g. "Notes".
    public static var largeTitle: Font { bvp(BVP.bold, size: 32, relativeTo: .largeTitle) }
    /// Transcript / capture titles.
    public static var title: Font { bvp(BVP.semibold, size: 24, relativeTo: .title2) }
    /// Drawer labels & row titles.
    public static var headline: Font { bvp(BVP.semibold, size: 17, relativeTo: .headline) }
    /// Palmy's speech.
    public static var speech: Font { bvp(BVP.semibold, size: 16, relativeTo: .body) }
    /// Item detail amount.
    public static var amountXL: Font { bvp(BVP.bold, size: 40, relativeTo: .largeTitle) }
    /// Card amounts.
    public static var amount: Font { bvp(BVP.semibold, size: 22, relativeTo: .title3) }

    public static var body: Font { scaled(16, weight: .regular, style: .body) }
    /// Callout-size labels, 600 (links are fg 600, never accent).
    public static var callout: Font { scaled(15, weight: .semibold, style: .callout) }
    public static var footnote: Font { scaled(13, style: .footnote) }
    public static var caption: Font { scaled(12, style: .caption1) }

    /// SF roles scaled against the current Dynamic Type size.
    private static func scaled(_ size: CGFloat, weight: UIFont.Weight = .regular,
                             style: UIFont.TextStyle) -> Font {
        Font(UIFontMetrics(forTextStyle: style)
            .scaledFont(for: .systemFont(ofSize: size, weight: weight)))
    }
}

public extension View {
    /// Tabular figures for amounts and dates.
    func tabular() -> some View {
        fontDesign(.default).monospacedDigit()
    }
}
