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

    public static var body: Font { .system(size: 16, weight: .regular) }
    /// Callout-size labels, 600 (links are fg 600, never accent).
    public static var callout: Font { .system(size: 15, weight: .semibold) }
    public static var footnote: Font { .system(size: 13) }
    public static var caption: Font { .system(size: 12) }
}

public extension View {
    /// Tabular figures for amounts and dates.
    func tabular() -> some View {
        fontDesign(.default).monospacedDigit()
    }
}
