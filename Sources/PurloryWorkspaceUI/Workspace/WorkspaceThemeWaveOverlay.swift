import AppKit
import QuartzCore

/// Stitch's mask reveals the new root. AppKit keeps the new view live and masks
/// the old snapshot with its complement. A mask texel represents a 4x4 CSS cell.
@MainActor
enum WorkspaceThemeTransition {
    static let coverage: [UInt8] = {
        let bayer = [
            0, 32, 8, 40, 2, 34, 10, 42, 48, 16, 56, 24, 50, 18, 58, 26,
            12, 44, 4, 36, 14, 46, 6, 38, 60, 28, 52, 20, 62, 30, 54, 22,
            3, 35, 11, 43, 1, 33, 9, 41, 51, 19, 59, 27, 49, 17, 57, 25,
            15, 47, 7, 39, 13, 45, 5, 37, 63, 31, 55, 23, 61, 29, 53, 21
        ]
        func hash(_ n: Double) -> Double {
            let x = sin(n * 127.1 + 311.7) * 43758.5453123
            return x - floor(x)
        }
        func noise(_ t: Double) -> Double {
            let i = floor(t), f = t - i, u = f * f * (3 - 2 * f)
            return hash(i) * (1 - u) + hash(i + 1) * u
        }
        var cells = [UInt8](repeating: 255, count: 720 * 256)
        for y in 0 ..< 256 {
            let v = Double(y) / 256
            var drift = (v - 0.5) * 0.068 + 0.040 * sin(v * 4.7 + 0.6)
            drift += 0.026 * sin(v * 10.3 - 1.4) + 0.015 * cos(v * 18.1 + 2.1)
            drift += (noise(v * 7.3) - 0.5) * 0.044 + (noise(v * 19.7 + 11.3) - 0.5) * 0.022
            let front = 0.5 + min(0.095, max(-0.095, drift))
            let band = 0.046 + 0.032 * (0.5 + 0.5 * sin(v * 6.4 + 1.1)) + 0.018 * noise(v * 11.3 + 4.7)
            for x in 0 ..< 720 {
                let t = (Double(x) / 720 - (front - band)) / (2 * band)
                if t <= -0.04 { continue }
                let threshold = (Double(bayer[(y & 7) * 8 + (x & 7)]) + 0.5) / 64
                if t >= 1.04 || t + (hash(Double(x) * 0.73 + Double(y) * 19.17) - 0.5) * 0.08 > threshold {
                    cells[y * 720 + x] = 0
                }
            }
        }
        return cells
    }()

    private static let maskImage: CGImage? = {
        guard let data = CGDataProvider(data: coverage.map { UInt32($0) * 0x0101_0101 }
            .withUnsafeBytes { Data($0) } as CFData) else { return nil }
        return CGImage(width: 720, height: 256, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 2880,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: data, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }()

    /// Settings may be in its own window. Capture each old surface before the
    /// shared preference changes, then start the same reveal on both windows.
    static func perform(in window: NSWindow?, workspace: NSWindow? = nil,
                        reduceMotion: Bool = false, applyTheme: () -> Void) {
        var windows = [window].compactMap { $0 }
        if let workspace, workspace !== window, workspace.isVisible { windows.append(workspace) }
        for window in windows {
            window.contentView?.superview?.subviews.compactMap { $0 as? Sweep }.forEach { $0.removeFromSuperview() }
        }
        guard !reduceMotion, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let maskImage else {
            applyTheme()
            return
        }
        let snapshots = windows.compactMap { window -> (NSWindow, CGImage)? in
            guard let root = window.contentView, root.bounds.width > 1, root.bounds.height > 1,
                  let bitmap = root.bitmapImageRepForCachingDisplay(in: root.bounds) else { return nil }
            root.cacheDisplay(in: root.bounds, to: bitmap)
            return bitmap.cgImage.map { (window, $0) }
        }
        applyTheme()
        for (window, image) in snapshots {
            // SwiftUI owns the hosting view's layer tree and may leave an added
            // subview detached. Place the snapshot above the current content view.
            guard let root = window.contentView, let frame = root.superview else { continue }
            let overlay = Sweep(frame: root.frame)
            overlay.identifier = .init("purlory.theme.sweep")
            overlay.autoresizingMask = [.width, .height]
            overlay.wantsLayer = true
            overlay.layer?.masksToBounds = true
            overlay.setAccessibilityElement(false)
            frame.addSubview(overlay, positioned: .above, relativeTo: root)
            overlay.layer?.zPosition = 1000
            overlay.start(image: image, maskImage: maskImage)
        }
    }

    private final class Sweep: NSView {
        override var isFlipped: Bool {
            true
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        func start(image: CGImage, maskImage: CGImage) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let snapshot = CALayer(), mask = CALayer()
            snapshot.frame = bounds
            snapshot.contents = image
            snapshot.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            layer?.addSublayer(snapshot)
            mask.contents = maskImage
            mask.magnificationFilter = .nearest
            mask.minificationFilter = .nearest
            mask.anchorPoint = .zero
            mask.bounds.size = CGSize(width: bounds.width * 3.6, height: bounds.height)
            mask.position = CGPoint(x: -2.6 * bounds.width, y: 0)
            snapshot.mask = mask
            let move = CABasicAnimation(keyPath: "position.x")
            move.fromValue = 0
            move.toValue = mask.position.x
            move.duration = 1.5
            move.timingFunction = CAMediaTimingFunction(controlPoints: 0.36, 0.66, 0.38, 1)
            move.beginTime = mask.convertTime(CACurrentMediaTime(), from: nil)
            move.fillMode = .backwards
            mask.add(move, forKey: "sweep")
            CATransaction.commit()
            // A mask animation may not participate in the host's transaction
            // completion. Keep the overlay for the entire presentation interval.
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(move.duration))
                self?.removeFromSuperview()
            }
        }
    }
}
