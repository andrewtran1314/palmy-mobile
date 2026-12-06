#if DEBUG
import Foundation
import QuartzCore
import UIKit

/// DEBUG-only main-thread frame-gap audit (`-PalmyFrameAudit`): counts
/// display-link gaps over the thresholds and prints a 5-second rolling line
/// to stdout — visible via `simctl launch --console`.
final class FrameGapMonitor {
    static let shared = FrameGapMonitor()
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var gaps50 = 0, gaps100 = 0, frames = 0
    private var windowStart = Date()

    func start() {
        guard link == nil else { return }
        let l = CADisplayLink(target: self, selector: #selector(tick))
        l.add(to: .main, forMode: .common)
        link = l
    }

    @objc private func tick(_ l: CADisplayLink) {
        let now = CACurrentMediaTime()
        if last > 0 {
            let gap = now - last
            frames += 1
            if gap > 0.100 { gaps100 += 1 } else if gap > 0.050 { gaps50 += 1 }
        }
        last = now
        if Date().timeIntervalSince(windowStart) >= 5 {
            let line = "framegap: 5s frames=\(frames) >50ms=\(gaps50) >100ms=\(gaps100)"
            print(line)
            if let dir = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: "group.com.andrewtran.palmy") {
                let url = dir.appendingPathComponent("framegap.log")
                let data = (line + "\n").data(using: .utf8)!
                if let h = try? FileHandle(forWritingTo: url) {
                    h.seekToEndOfFile(); h.write(data); try? h.close()
                } else {
                    try? data.write(to: url)
                }
            }
            frames = 0; gaps50 = 0; gaps100 = 0
            windowStart = Date()
        }
    }
}
#endif
