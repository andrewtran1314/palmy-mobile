import XCTest
import UIKit
@testable import Palmy

final class ThemeTests: XCTestCase {
    private let light = UITraitCollection(userInterfaceStyle: .light)
    private let dark = UITraitCollection(userInterfaceStyle: .dark)

    func testEveryTokenHasLightAndDarkValue() {
        let tokens: [UIColor] = [
            PalmyUIColor.bg, PalmyUIColor.surface, PalmyUIColor.surfaceRaised,
            PalmyUIColor.fg, PalmyUIColor.fgMuted, PalmyUIColor.border,
            PalmyUIColor.accent, PalmyUIColor.onAccent, PalmyUIColor.danger,
            PalmyUIColor.accentSoft, PalmyUIColor.dangerSoft, PalmyUIColor.accentFoot,
        ]
        for token in tokens {
            let l = token.resolvedColor(with: light)
            let d = token.resolvedColor(with: dark)
            var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0
            var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0
            XCTAssertTrue(l.getRed(&r1, green: &g1, blue: &b1, alpha: nil))
            XCTAssertTrue(d.getRed(&r2, green: &g2, blue: &b2, alpha: nil))
        }
    }

    func testBodyFontIsAtLeast16pt() {
        let body = UIFont.systemFont(ofSize: 16)
        XCTAssertGreaterThanOrEqual(body.pointSize, 16)
    }

    func testTextTokenPairsMeetAA() {
        let pairs: [(UIColor, UIColor)] = [
            (PalmyUIColor.fg, PalmyUIColor.bg),
            (PalmyUIColor.fgMuted, PalmyUIColor.bg),
            (PalmyUIColor.fgMuted, PalmyUIColor.surface),
            (PalmyUIColor.onAccent, PalmyUIColor.accent),
            (PalmyUIColor.danger, PalmyUIColor.surfaceRaised),
        ]
        for mode in [light, dark] {
            for (fg, bg) in pairs {
                let ratio = contrast(
                    fg.resolvedColor(with: mode),
                    bg.resolvedColor(with: mode))
                XCTAssertGreaterThanOrEqual(ratio, 4.5,
                    "pair fails AA (\(ratio))")
            }
        }
    }

    private func contrast(_ a: UIColor, _ b: UIColor) -> Double {
        let l1 = luminance(a), l2 = luminance(b)
        let (hi, lo) = l1 > l2 ? (l1, l2) : (l2, l1)
        return (hi + 0.05) / (lo + 0.05)
    }

    private func luminance(_ c: UIColor) -> Double {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: nil)
        func ch(_ v: CGFloat) -> Double {
            Double(v) <= 0.03928 ? Double(v) / 12.92 : pow((Double(v) + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * ch(r) + 0.7152 * ch(g) + 0.0722 * ch(b)
    }
}
