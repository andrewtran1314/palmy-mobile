import SwiftUI

// Palmy — marigold mochi. Geometry ported 1:1 from the approved SVG in
// docs/design/mockups/v3-pocket.html (120×120 unit space).
// States: idle, listening, reading, happy, sleepy — same body/feet/sprout,
// only face, arms and prop change. Static under Reduce Motion.

public enum PalmyState {
    case idle, listening, reading, happy, sleepy
}

public struct PalmyMascot: View {
    let state: PalmyState
    let size: CGFloat
    /// The held prop (slip / mic / paper). Off for icon-style clean renders.
    let prop: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(state: PalmyState = .idle, size: CGFloat = 120, prop: Bool = true) {
        self.state = state
        self.size = size
        self.prop = prop
    }

    public var body: some View {
        if reduceMotion {
            canvas(t: 0)
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { tl in
                canvas(t: tl.date.timeIntervalSinceReferenceDate)
            }
        }
    }

    /// Single frozen frame — used directly by icon/launch rendering for a
    /// deterministic t=0 mascot (no TimelineView).
    func canvas(t: TimeInterval) -> some View {
        Canvas { ctx, canvasSize in
            let s = canvasSize.width / 120
            ctx.scaleBy(x: s, y: s)
            draw(ctx: &ctx, t: t)
        }
        .frame(width: size, height: size)
        .accessibilityLabel("Palmy")
    }

    // MARK: - drawing (120-unit space)

    private func draw(ctx: inout GraphicsContext, t: TimeInterval) {
        // squash/lean transform around the body's base centre (60, 103)
        var bodyCtx = ctx
        let phase: (sx: CGFloat, sy: CGFloat, rot: Double, dy: CGFloat) = bodyTransform(t: t)
        bodyCtx.translateBy(x: 60, y: 103)
        bodyCtx.scaleBy(x: phase.sx, y: phase.sy)
        bodyCtx.rotate(by: .degrees(phase.rot))
        bodyCtx.translateBy(x: -60, y: -103 + phase.dy)
        drawBody(ctx: &bodyCtx, t: t)
        drawSprout(ctx: &ctx, t: t)
        drawFace(ctx: &ctx, t: t)
    }

    private func bodyTransform(t: TimeInterval) -> (CGFloat, CGFloat, Double, CGFloat) {
        switch state {
        case .listening:
            let a = sin(2 * .pi * t / 2.2)
            return (1, 1, 2 * a, max(0, 2 * a))
        case .happy:
            // squash & stretch, cycle 2.4 s (percentages from the CSS keyframes)
            let keys: [(Double, CGFloat, CGFloat)] = [
                (0.00, 1, 1), (0.60, 1, 1), (0.70, 0.94, 0.92),
                (0.82, 1.03, 1.06), (0.92, 0.99, 1.0), (1.0, 1, 1)]
            let u = (t / 2.4).truncatingRemainder(dividingBy: 1)
            var i = 0
            while i < keys.count - 2 && keys[i + 1].0 < u { i += 1 }
            let (t0, x0, y0) = keys[i], (t1, x1, y1) = keys[i + 1]
            let f = CGFloat((u - t0) / (t1 - t0))
            return (x0 + (x1 - x0) * f, y0 + (y1 - y0) * f, 0, 0)
        default:
            return (1, 1, 0, 0)
        }
    }

    private func drawBody(ctx: inout GraphicsContext, t: TimeInterval) {
        let accent = PalmyTheme.accent
        // mochi body
        var body = Path()
        body.move(to: CGPoint(x: 60, y: 26))
        body.addCurve(to: CGPoint(x: 102, y: 62), control1: CGPoint(x: 82, y: 26), control2: CGPoint(x: 99, y: 40))
        body.addCurve(to: CGPoint(x: 84, y: 100), control1: CGPoint(x: 104, y: 80), control2: CGPoint(x: 98, y: 94))
        body.addCurve(to: CGPoint(x: 36, y: 100), control1: CGPoint(x: 76, y: 103.5), control2: CGPoint(x: 44, y: 103.5))
        body.addCurve(to: CGPoint(x: 18, y: 62), control1: CGPoint(x: 22, y: 94), control2: CGPoint(x: 16, y: 80))
        body.addCurve(to: CGPoint(x: 60, y: 26), control1: CGPoint(x: 21, y: 40), control2: CGPoint(x: 38, y: 26))
        body.closeSubpath()
        ctx.fill(body, with: .color(accent))

        // feet
        ctx.fill(Ellipse().path(in: CGRect(x: 33, y: 99, width: 18, height: 8)), with: .color(PalmyTheme.accentFoot))
        ctx.fill(Ellipse().path(in: CGRect(x: 69, y: 99, width: 18, height: 8)), with: .color(PalmyTheme.accentFoot))

        // arms + prop per state
        switch state {
        case .idle, .sleepy:
            ctx.fill(armEllipse(cx: 17, cy: 80, rx: 8, ry: 12, deg: 18), with: .color(accent))
            ctx.fill(armEllipse(cx: 103, cy: 80, rx: 8, ry: 12, deg: -18), with: .color(accent))
            if state == .idle && prop {
                // slip of paper
                let slip = RoundedRectangle(cornerRadius: 3).path(in: CGRect(x: 46, y: 78, width: 28, height: 22))
                ctx.fill(slip, with: .color(PalmyTheme.surfaceRaised))
                ctx.stroke(slip, with: .color(PalmyTheme.border), lineWidth: 1)
                var lines = Path()
                lines.move(to: CGPoint(x: 50, y: 85)); lines.addLine(to: CGPoint(x: 70, y: 85))
                lines.move(to: CGPoint(x: 50, y: 89.5)); lines.addLine(to: CGPoint(x: 64, y: 89.5))
                lines.move(to: CGPoint(x: 50, y: 94)); lines.addLine(to: CGPoint(x: 67, y: 94))
                ctx.stroke(lines, with: .color(PalmyTheme.fgMuted), lineWidth: 1.4)
            }
        case .listening:
            ctx.fill(armEllipse(cx: 26, cy: 82, rx: 7, ry: 11, deg: 32), with: .color(accent))
            ctx.fill(armEllipse(cx: 94, cy: 82, rx: 7, ry: 11, deg: -32), with: .color(accent))
            if prop {
            // mic
            let mic = Circle().path(in: CGRect(x: 51, y: 79, width: 18, height: 18))
            ctx.fill(mic, with: .color(PalmyTheme.surfaceRaised))
            ctx.stroke(mic, with: .color(PalmyTheme.fg), lineWidth: 1.75)
            var stem = Path()
            stem.move(to: CGPoint(x: 60, y: 97)); stem.addLine(to: CGPoint(x: 60, y: 103))
            stem.move(to: CGPoint(x: 55, y: 103)); stem.addLine(to: CGPoint(x: 65, y: 103))
            ctx.stroke(stem, with: .color(PalmyTheme.fg), style: StrokeStyle(lineWidth: 1.75, lineCap: .round))
            }
            // rings, staggered 0.7 s over 2.2 s
            for i in 0..<3 {
                let p = ((t / 2.2) + Double(i) * (0.7 / 2.2)).truncatingRemainder(dividingBy: 1)
                let r = 14 * (0.5 + 1.1 * CGFloat(p))
                let ring = Circle().path(in: CGRect(x: 60 - r, y: 88 - r, width: 2 * r, height: 2 * r))
                ctx.stroke(ring, with: .color(accent.opacity(0.8 * (1 - p))), lineWidth: 1.5)
            }
        case .reading:
            ctx.fill(armEllipse(cx: 20, cy: 80, rx: 7, ry: 11, deg: 20), with: .color(accent))
            ctx.fill(armEllipse(cx: 100, cy: 80, rx: 7, ry: 11, deg: -20), with: .color(accent))
            if prop {
            // paper
            let paper = RoundedRectangle(cornerRadius: 3).path(in: CGRect(x: 40, y: 80, width: 30, height: 24))
            ctx.fill(paper, with: .color(PalmyTheme.surfaceRaised))
            ctx.stroke(paper, with: .color(PalmyTheme.border), lineWidth: 1)
            var lines = Path()
            lines.move(to: CGPoint(x: 44, y: 87)); lines.addLine(to: CGPoint(x: 66, y: 87))
            lines.move(to: CGPoint(x: 44, y: 91.5)); lines.addLine(to: CGPoint(x: 59, y: 91.5))
            lines.move(to: CGPoint(x: 44, y: 96)); lines.addLine(to: CGPoint(x: 63, y: 96))
            ctx.stroke(lines, with: .color(PalmyTheme.fgMuted), lineWidth: 1.4)
            // scan line
            let p = (t / 2.6).truncatingRemainder(dividingBy: 1)
            if p > 0.08 && p < 0.92 {
                let y = 88 - 14 + 30 * CGFloat(p)
                let scan = RoundedRectangle(cornerRadius: 1.2).path(in: CGRect(x: 42, y: y, width: 26, height: 2.5))
                ctx.fill(scan, with: .color(accent.opacity(0.9)))
            }
            // magnifier
            let lens = Circle().path(in: CGRect(x: 71, y: 63, width: 22, height: 22))
            ctx.fill(lens, with: .color(PalmyTheme.surfaceRaised.opacity(0.9)))
            ctx.stroke(lens, with: .color(PalmyTheme.fg.opacity(0.9)), lineWidth: 1.75)
            var handle = Path()
            handle.move(to: CGPoint(x: 90, y: 82)); handle.addLine(to: CGPoint(x: 98, y: 90))
            ctx.stroke(handle, with: .color(PalmyTheme.fg), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            }
        case .happy:
            ctx.fill(armEllipse(cx: 14, cy: 72, rx: 7, ry: 12, deg: 55), with: .color(accent))
            ctx.fill(armEllipse(cx: 106, cy: 72, rx: 7, ry: 12, deg: -55), with: .color(accent))
        }
    }

    private func armEllipse(cx: CGFloat, cy: CGFloat, rx: CGFloat, ry: CGFloat, deg: Double) -> Path {
        Ellipse().path(in: CGRect(x: cx - rx, y: cy - ry, width: rx * 2, height: ry * 2))
            .applying(CGAffineTransform(translationX: -cx, y: -cy)
                .rotated(by: deg * .pi / 180)
                .translatedBy(x: cx, y: cy))
    }

    private func drawSprout(ctx: inout GraphicsContext, t: TimeInterval) {
        var c = ctx
        let sway: Double = (state == .idle) ? 3 * sin(2 * .pi * t / 4) : 0
        c.translateBy(x: 57, y: 26)
        c.rotate(by: .degrees(sway))
        c.translateBy(x: -57, y: -26)
        var stem = Path()
        stem.move(to: CGPoint(x: 60, y: 26))
        stem.addCurve(to: CGPoint(x: 54, y: 13), control1: CGPoint(x: 59, y: 21), control2: CGPoint(x: 57, y: 17))
        c.stroke(stem, with: .color(PalmyTheme.fg), style: StrokeStyle(lineWidth: 3, lineCap: .round))
        var leaf = Path()
        leaf.move(to: CGPoint(x: 54, y: 14))
        leaf.addCurve(to: CGPoint(x: 24, y: 20), control1: CGPoint(x: 45, y: 7), control2: CGPoint(x: 32, y: 9))
        leaf.addCurve(to: CGPoint(x: 54, y: 14), control1: CGPoint(x: 35, y: 24), control2: CGPoint(x: 50, y: 21))
        leaf.closeSubpath()
        c.fill(leaf, with: .color(PalmyTheme.accent))
        c.stroke(leaf, with: .color(PalmyTheme.fg), lineWidth: 1.5)
    }

    private func drawFace(ctx: inout GraphicsContext, t: TimeInterval) {
        let fg = PalmyTheme.fg
        // eyes
        var eyeCtx = ctx
        switch state {
        case .happy:
            var l = Path(); l.move(to: CGPoint(x: 40, y: 62)); l.addQuadCurve(to: CGPoint(x: 52, y: 62), control: CGPoint(x: 46, y: 53))
            var r = Path(); r.move(to: CGPoint(x: 68, y: 62)); r.addQuadCurve(to: CGPoint(x: 80, y: 62), control: CGPoint(x: 74, y: 53))
            eyeCtx.stroke(l, with: .color(fg), style: StrokeStyle(lineWidth: 3, lineCap: .round))
            eyeCtx.stroke(r, with: .color(fg), style: StrokeStyle(lineWidth: 3, lineCap: .round))
        case .sleepy:
            var l = Path(); l.move(to: CGPoint(x: 41, y: 60)); l.addQuadCurve(to: CGPoint(x: 51, y: 60), control: CGPoint(x: 46, y: 64))
            var r = Path(); r.move(to: CGPoint(x: 69, y: 60)); r.addQuadCurve(to: CGPoint(x: 79, y: 60), control: CGPoint(x: 74, y: 64))
            eyeCtx.stroke(l, with: .color(fg), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            eyeCtx.stroke(r, with: .color(fg), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
        default:
            // blink (idle) / look left-right (reading)
            var scaleY: CGFloat = 1
            if state == .idle {
                let u = t.truncatingRemainder(dividingBy: 4)
                let pulse = max(0, 1 - abs(u - 3.8) / 0.12)
                scaleY = 1 - 0.9 * CGFloat(pulse * pulse * (3 - 2 * pulse))
            }
            var dx: CGFloat = 0
            if state == .reading { dx = 3 * sin(2 * .pi * t / 2.6) }
            eyeCtx.translateBy(x: 60 + dx, y: 57)
            eyeCtx.scaleBy(x: 1, y: scaleY)
            eyeCtx.translateBy(x: -60, y: -57)
            let rx: CGFloat = state == .listening ? 6 : 5.5
            let ry: CGFloat = state == .listening ? 8.5 : 7.5
            let hi: CGFloat = state == .listening ? 53.5 : 54
            eyeCtx.fill(Ellipse().path(in: CGRect(x: 46 - rx + dx, y: 57 - ry, width: rx * 2, height: ry * 2)), with: .color(fg))
            eyeCtx.fill(Ellipse().path(in: CGRect(x: 74 - rx + dx, y: 57 - ry, width: rx * 2, height: ry * 2)), with: .color(fg))
            eyeCtx.fill(Circle().path(in: CGRect(x: 44 - 1.8 + dx, y: hi - 1.8, width: 3.6, height: 3.6)), with: .color(PalmyTheme.surface))
            eyeCtx.fill(Circle().path(in: CGRect(x: 72 - 1.8 + dx, y: hi - 1.8, width: 3.6, height: 3.6)), with: .color(PalmyTheme.surface))
        }

        // mouth
        var mouth = Path()
        switch state {
        case .idle:
            mouth.move(to: CGPoint(x: 54, y: 73)); mouth.addQuadCurve(to: CGPoint(x: 66, y: 73), control: CGPoint(x: 60, y: 77.5))
            ctx.stroke(mouth, with: .color(fg), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
        case .listening:
            ctx.fill(Ellipse().path(in: CGRect(x: 56.8, y: 71, width: 6.4, height: 8)), with: .color(fg))
        case .reading:
            mouth.move(to: CGPoint(x: 54, y: 74)); mouth.addQuadCurve(to: CGPoint(x: 66, y: 74), control: CGPoint(x: 60, y: 76))
            ctx.stroke(mouth, with: .color(fg), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
        case .happy:
            mouth.move(to: CGPoint(x: 52, y: 70)); mouth.addQuadCurve(to: CGPoint(x: 68, y: 70), control: CGPoint(x: 60, y: 78))
            ctx.stroke(mouth, with: .color(fg), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
        case .sleepy:
            ctx.fill(Ellipse().path(in: CGRect(x: 57.4, y: 70.8, width: 5.2, height: 6.4)), with: .color(fg))
        }

        // blush
        let blushOpacity: Double = state == .happy ? 0.3 : 0.25
        let bw: CGFloat = state == .happy ? 7 : 6.5
        let bh: CGFloat = state == .happy ? 4.2 : 3.8
        ctx.fill(Ellipse().path(in: CGRect(x: 35 - bw, y: 68 - bh, width: bw * 2, height: bh * 2)),
                 with: .color(PalmyTheme.danger.opacity(blushOpacity)))
        ctx.fill(Ellipse().path(in: CGRect(x: 85 - bw, y: 68 - bh, width: bw * 2, height: bh * 2)),
                 with: .color(PalmyTheme.danger.opacity(blushOpacity)))

        // sleepy z's
        if state == .sleepy {
            let zs: [(CGFloat, CGFloat, CGFloat)] = [(90, 40, 14), (98, 30, 11), (104, 48, 9)]
            for (i, z) in zs.enumerated() {
                let p = ((t / 3) + Double(i) / 3).truncatingRemainder(dividingBy: 1)
                let opacity = p < 0.2 ? 4 * p : max(0, 1 - (p - 0.2) / 0.8) * 0.8
                var resolved = ctx.resolve(Text("z").font(PalmyFont.bvp(PalmyFont.BVP.bold, size: z.2)).foregroundColor(PalmyTheme.fgMuted))
                let offset = CGSize(width: z.0 + 6 * CGFloat(p), height: z.1 - 18 * CGFloat(p))
                ctx.opacity = opacity
                ctx.draw(resolved, at: CGPoint(x: offset.width, y: offset.height), anchor: .top)
                ctx.opacity = 1
            }
        }
    }
}
