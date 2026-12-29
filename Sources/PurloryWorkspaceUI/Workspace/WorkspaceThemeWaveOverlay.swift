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

    static func perform(in window: NSWindow?, fromScreenPoint point: CGPoint? = nil, targetDark _: Bool,
                        reduceMotion: Bool = false, radial: Bool = false, applyTheme: () -> Void) {
        guard let window, let root = window.contentView else { applyTheme()
            return
        }
        root.subviews.compactMap { $0 as? Sweep }.forEach { $0.removeFromSuperview() }
        guard !reduceMotion, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              root.bounds.width > 1, root.bounds.height > 1, let maskImage,
              let bitmap = root.bitmapImageRepForCachingDisplay(in: root.bounds) else { applyTheme()
            return
        }
        root.cacheDisplay(in: root.bounds, to: bitmap)
        guard let image = bitmap.cgImage else { applyTheme()
            return
        }
        let overlay = Sweep(frame: root.bounds)
        overlay.identifier = .init("purlory.theme.sweep")
        overlay.autoresizingMask = [.width, .height]
        overlay.wantsLayer = true
        overlay.layer?.masksToBounds = true
        overlay.setAccessibilityElement(false)
        root.addSubview(overlay, positioned: .above, relativeTo: nil)
        applyTheme()
        let origin = radial ? point.map { overlay.convert(window.convertPoint(fromScreen: $0), from: nil) } : nil
        overlay.start(image: image, maskImage: maskImage, origin: origin)
    }

    private final class Sweep: NSView {
        override var isFlipped: Bool {
            true
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        func start(image: CGImage, maskImage: CGImage, origin: CGPoint?) {
            let snapshot = CALayer(), mask = CALayer()
            snapshot.frame = bounds
            snapshot.contents = image
            snapshot.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            layer?.addSublayer(snapshot)
            if let origin {
                reveal(snapshot, from: origin)
                return
            }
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
            CATransaction.begin()
            CATransaction.setCompletionBlock { [weak self] in
                Task { @MainActor in self?.removeFromSuperview() }
            }
            mask.add(move, forKey: "sweep")
            CATransaction.commit()
        }

        private func reveal(_ snapshot: CALayer, from origin: CGPoint) {
            let circle = CAShapeLayer()
            circle.frame = bounds
            circle.fillRule = .evenOdd
            func path(_ radius: CGFloat) -> CGPath {
                let result = CGMutablePath()
                result.addRect(bounds)
                result.addEllipse(in: CGRect(
                    x: origin.x - radius,
                    y: origin.y - radius,
                    width: 2 * radius,
                    height: 2 * radius
                ))
                return result
            }
            let radius = hypot(max(origin.x, bounds.width - origin.x), max(origin.y, bounds.height - origin.y))
            circle.path = path(radius)
            snapshot.mask = circle
            let reveal = CABasicAnimation(keyPath: "path")
            reveal.fromValue = path(0.001)
            reveal.toValue = circle.path
            reveal.duration = 0.68
            reveal.timingFunction = WorkspaceHTMLStyle.calm
            CATransaction.begin()
            CATransaction.setCompletionBlock { [weak self] in
                Task { @MainActor in self?.removeFromSuperview() }
            }
            circle.add(reveal, forKey: "reveal")
            CATransaction.commit()
        }
    }
}
