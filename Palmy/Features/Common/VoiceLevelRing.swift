import SwiftUI

/// One pulsing ring around the listening mascot, sized by mic level.
struct VoiceLevelRing: View {
    let index: Int
    let level: Float
    let baseDiameter: CGFloat
    let step: CGFloat

    var body: some View {
        let lvl = Double(level)
        let idx = Double(index)
        let diameter: CGFloat = baseDiameter + CGFloat(index) * step
        let opacity: Double = max(0.10, 0.20 + lvl * 0.15 - idx * 0.05)
        let scale: CGFloat = CGFloat(0.9 + lvl * 0.18 + idx * 0.02)
        return Circle()
            .strokeBorder(PalmyTheme.accent, lineWidth: 2)
            .frame(width: diameter, height: diameter)
            .opacity(opacity)
            .scaleEffect(scale)
            .animation(.easeOut(duration: 0.25), value: level)
    }
}
