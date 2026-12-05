import XCTest
import SwiftUI
@testable import Palmy

#if DEBUG
/// Renders the app icon + launch mascot from the real PalmyMascot geometry —
/// keeps the assets in sync with the mascot instead of hand-drawn copies.
@MainActor
final class AppIconTests: XCTestCase {
    private var assets: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Palmy/Assets.xcassets")
    }

    /// Palmy ~68% of the icon, centred slightly low so the sprout reads.
    private func icon(scheme: ColorScheme) -> some View {
        ZStack {
            PalmyTheme.bg
            PalmyMascot(state: .idle, size: 1024 * 0.68, prop: false)
                .canvas(t: 0)
                .offset(y: 24)
        }
        .environment(\.colorScheme, scheme)
    }

    private func mascotFrame(size: CGFloat) -> some View {
        PalmyMascot(state: .idle, size: size, prop: false).canvas(t: 0)
    }

    private func render<V: View>(_ view: V, size: CGFloat, scale: CGFloat = 1) throws -> UIImage {
        let renderer = ImageRenderer(content: view.frame(width: size, height: size))
        renderer.scale = scale
        return try XCTUnwrap(renderer.uiImage)
    }

    private func write(_ image: UIImage, to url: URL) throws {
        try XCTUnwrap(image.pngData()).write(to: url)
    }

    /// App Store rejects icons with an alpha channel — re-render opaque.
    private func opaque(_ image: UIImage) throws -> UIImage {
        let cg = try XCTUnwrap(image.cgImage)
        let ctx = try XCTUnwrap(CGContext(
            data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        return UIImage(cgImage: try XCTUnwrap(ctx.makeImage()))
    }

    func testAppIconRendered() throws {
        let dir = assets.appendingPathComponent("AppIcon.appiconset")
        try write(opaque(render(icon(scheme: .light), size: 1024)), to: dir.appendingPathComponent("icon-light.png"))
        try write(opaque(render(icon(scheme: .dark), size: 1024)), to: dir.appendingPathComponent("icon-dark.png"))
        // iOS tinted variant: grayscale mascot, transparent background.
        try write(render(
            mascotFrame(size: 1024 * 0.68).grayscale(1).offset(y: 24),
            size: 1024), to: dir.appendingPathComponent("icon-tinted.png"))

        let light = UIImage(contentsOfFile: dir.appendingPathComponent("icon-light.png").path)
        XCTAssertEqual(light?.size, CGSize(width: 1024, height: 1024))
    }

    /// Launch screen mascot at 1x/2x/3x (120pt) on transparent.
    func testLaunchMascotRendered() throws {
        let dir = assets.appendingPathComponent("mascot-launch.imageset")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, scale) in [("mascot-launch@1x.png", 1), ("mascot-launch@2x.png", 2), ("mascot-launch@3x.png", 3)] {
            try write(render(mascotFrame(size: 120),
                size: 120, scale: CGFloat(scale)),
                to: dir.appendingPathComponent(name))
        }
        let image = UIImage(contentsOfFile: dir.appendingPathComponent("mascot-launch@3x.png").path)
        XCTAssertEqual(image?.cgImage?.width, 360)
    }
}
#endif
