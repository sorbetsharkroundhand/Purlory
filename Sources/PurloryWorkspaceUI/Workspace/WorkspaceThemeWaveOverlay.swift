import AppKit
import QuartzCore

/// Plays the exact Stitch `#purlory-theme-wave` radial reveal + 4-layer steel ripple
/// (`sheen`, `crest`, `echo`, `tail`) when switching between Light and Dark themes.
/// Respects Reduce Motion and never intercepts pointer/IME input.
@MainActor
enum WorkspaceThemeTransition {
    private static let revealDuration: CFTimeInterval = 0.82
    private static let waveEase = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.3, 1.0)

    static func perform(
        in window: NSWindow?,
        fromScreenPoint screenPoint: CGPoint? = nil,
        targetDark: Bool,
        reduceMotion: Bool = false,
        applyTheme: @escaping () -> Void
    ) {
        let motionReduced = reduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard !motionReduced,
              let window,
              let contentView = window.contentView,
              contentView.bounds.width > 1,
              contentView.bounds.height > 1,
              let snapshot = captureSnapshot(of: contentView)
        else {
            applyTheme()
            return
        }

        let originInWindow = screenPoint.map { window.convertPoint(fromScreen: $0) }
            ?? CGPoint(x: 120, y: 28)
        let center = contentView.convert(originInWindow, from: nil)
        let bounds = contentView.bounds
        let maxX = max(center.x, bounds.width - center.x)
        let maxY = max(center.y, bounds.height - center.y)
        let endRadius = hypot(maxX, maxY) + 12

        // Remove any previous in-flight wave overlay so rapid toggles stay crisp.
        contentView.subviews.compactMap { $0 as? ThemeWaveOverlayView }.forEach { $0.removeFromSuperview() }

        let overlay = ThemeWaveOverlayView(
            frame: bounds,
            snapshot: snapshot,
            center: center,
            endRadius: endRadius,
            targetDark: targetDark
        )
        overlay.autoresizingMask = [.width, .height]
        contentView.addSubview(overlay, positioned: .above, relativeTo: nil)

        applyTheme()
        overlay.start(duration: revealDuration, timing: waveEase)
    }

    private static func captureSnapshot(of view: NSView) -> CGImage? {
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap.cgImage
    }

    private final class ThemeWaveOverlayView: NSView {
        private let snapshotLayer = CALayer()
        private let maskLayer = CAShapeLayer()
        private let center: CGPoint
        private let endRadius: CGFloat
        private let targetDark: Bool

        init(frame: NSRect, snapshot: CGImage, center: CGPoint, endRadius: CGFloat, targetDark: Bool) {
            self.center = center
            self.endRadius = endRadius
            self.targetDark = targetDark
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = true
            setAccessibilityElement(false)

            snapshotLayer.frame = bounds
            snapshotLayer.contents = snapshot
            snapshotLayer.contentsGravity = .resize

            maskLayer.frame = bounds
            maskLayer.fillRule = .evenOdd
            maskLayer.path = cutoutPath(radius: 0.5)
            snapshotLayer.mask = maskLayer
            layer?.addSublayer(snapshotLayer)
        }

        required init?(coder: NSCoder) {
            nil
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        private func cutoutPath(radius: CGFloat) -> CGPath {
            let path = CGMutablePath()
            path.addRect(bounds)
            path.addEllipse(in: CGRect(
                x: center.x - radius,
                y: center.y - radius,
                width: radius * 2,
                height: radius * 2
            ))
            return path
        }

        private func circlePath(radius: CGFloat) -> CGPath {
            CGPath(
                ellipseIn: CGRect(
                    x: center.x - radius,
                    y: center.y - radius,
                    width: radius * 2,
                    height: radius * 2
                ),
                transform: nil
            )
        }

        func start(duration: CFTimeInterval, timing: CAMediaTimingFunction) {
            let startPath = cutoutPath(radius: 0.5)
            let endPath = cutoutPath(radius: endRadius)
            let maskAnim = CABasicAnimation(keyPath: "path")
            maskAnim.fromValue = startPath
            maskAnim.toValue = endPath
            maskAnim.duration = duration
            maskAnim.timingFunction = timing
            maskAnim.fillMode = .forwards
            maskAnim.isRemovedOnCompletion = false
            maskLayer.add(maskAnim, forKey: "theme.wave.reveal")

            let now = CACurrentMediaTime()

            // Layer 1: Stitch `.purlory-theme-ripple--sheen` (radial luminous wash expanding 0 -> 1.02 over 820ms).
            let sheen = CAGradientLayer()
            sheen.type = .radial
            sheen.startPoint = CGPoint(x: 0.5, y: 0.5)
            sheen.endPoint = CGPoint(x: 1.0, y: 1.0)
            let diameter = endRadius * 2
            sheen.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
            sheen.position = center
            sheen.cornerRadius = endRadius
            sheen.masksToBounds = true
            if targetDark {
                sheen.colors = [
                    NSColor.clear.cgColor,
                    NSColor(hex: 0xA9CDEE).withAlphaComponent(0.12).cgColor,
                    NSColor(hex: 0xE8F3FF).withAlphaComponent(0.32).cgColor,
                    NSColor(hex: 0xA9CDEE).withAlphaComponent(0.52).cgColor,
                    NSColor.clear.cgColor
                ]
            } else {
                sheen.colors = [
                    NSColor.clear.cgColor,
                    NSColor(hex: 0x305C84).withAlphaComponent(0.08).cgColor,
                    NSColor(hex: 0x305C84).withAlphaComponent(0.22).cgColor,
                    NSColor(hex: 0x305C84).withAlphaComponent(0.42).cgColor,
                    NSColor.clear.cgColor
                ]
            }
            sheen.locations = [0.62, 0.82, 0.94, 0.985, 1.0]
            sheen.opacity = 0
            sheen.transform = CATransform3DMakeScale(0.001, 0.001, 1)
            layer?.addSublayer(sheen)

            let sheenScale = CABasicAnimation(keyPath: "transform")
            sheenScale.fromValue = CATransform3DMakeScale(0.001, 0.001, 1)
            sheenScale.toValue = CATransform3DMakeScale(1.02, 1.02, 1)
            sheenScale.duration = 0.82
            sheenScale.beginTime = now
            sheenScale.timingFunction = timing
            sheenScale.fillMode = .forwards
            sheenScale.isRemovedOnCompletion = false

            let sheenOpacity = CAKeyframeAnimation(keyPath: "opacity")
            sheenOpacity.values = [0.92, 0.68, 0.0]
            sheenOpacity.keyTimes = [0.0, 0.55, 1.0]
            sheenOpacity.duration = 0.82
            sheenOpacity.beginTime = now
            sheenOpacity.timingFunction = timing
            sheenOpacity.fillMode = .forwards
            sheenOpacity.isRemovedOnCompletion = false

            sheen.add(sheenScale, forKey: "sheen.scale")
            sheen.add(sheenOpacity, forKey: "sheen.opacity")

            // Layers 2-4: Stitch `crest` (0ms/820ms, scale 1.0), `echo` (+95ms/940ms, scale 0.96), `tail`
            // (+190ms/1040ms, scale 0.90).
            struct RingSpec {
                let delay: CFTimeInterval
                let dur: CFTimeInterval
                let scale: CGFloat
                let lineWidth: CGFloat
                let strokeAlpha: CGFloat
                let glowAlpha: CGFloat
                let glowRadius: CGFloat
                let peakOpacity: Float
                let midOpacity: Float
                let midTime: NSNumber
            }
            let rings: [RingSpec] = [
                .init(delay: 0.0, dur: 0.82, scale: 1.0, lineWidth: 2.0,
                      strokeAlpha: targetDark ? 0.82 : 0.66, glowAlpha: targetDark ? 0.36 : 0.24,
                      glowRadius: 14, peakOpacity: 0.95, midOpacity: 0.58, midTime: 0.60),
                .init(delay: 0.095, dur: 0.94, scale: 0.96, lineWidth: 1.5,
                      strokeAlpha: targetDark ? 0.46 : 0.38, glowAlpha: targetDark ? 0.18 : 0.14,
                      glowRadius: 10, peakOpacity: 0.72, midOpacity: 0.34, midTime: 0.65),
                .init(delay: 0.19, dur: 1.04, scale: 0.90, lineWidth: 1.0,
                      strokeAlpha: targetDark ? 0.28 : 0.22, glowAlpha: targetDark ? 0.12 : 0.08,
                      glowRadius: 7, peakOpacity: 0.50, midOpacity: 0.20, midTime: 0.70)
            ]
            let crestRGB = targetDark ? NSColor(hex: 0xC4DFF8) : NSColor(hex: 0x305C84)
            let glowRGB = targetDark ? NSColor(hex: 0xA9CDEE) : NSColor(hex: 0x305C84)

            for (index, spec) in rings.enumerated() {
                let ring = CAShapeLayer()
                ring.frame = bounds
                ring.fillColor = NSColor.clear.cgColor
                let baseColor = index == 0 ? crestRGB : glowRGB
                ring.strokeColor = baseColor.withAlphaComponent(spec.strokeAlpha).cgColor
                ring.lineWidth = spec.lineWidth
                ring.shadowColor = glowRGB.cgColor
                ring.shadowOpacity = Float(spec.glowAlpha)
                ring.shadowRadius = spec.glowRadius
                ring.shadowOffset = .zero
                ring.path = circlePath(radius: 0.5)
                ring.opacity = 0
                layer?.addSublayer(ring)

                let pathAnim = CABasicAnimation(keyPath: "path")
                pathAnim.fromValue = circlePath(radius: 0.5)
                pathAnim.toValue = circlePath(radius: endRadius * spec.scale)
                pathAnim.duration = spec.dur
                pathAnim.beginTime = now + spec.delay
                pathAnim.timingFunction = timing
                pathAnim.fillMode = .forwards
                pathAnim.isRemovedOnCompletion = false

                let opacityAnim = CAKeyframeAnimation(keyPath: "opacity")
                opacityAnim.values = [spec.peakOpacity, spec.midOpacity, 0.0]
                opacityAnim.keyTimes = [0.0, spec.midTime, 1.0]
                opacityAnim.duration = spec.dur
                opacityAnim.beginTime = now + spec.delay
                opacityAnim.timingFunction = timing
                opacityAnim.fillMode = .forwards
                opacityAnim.isRemovedOnCompletion = false

                ring.add(pathAnim, forKey: "ring.path.\(index)")
                ring.add(opacityAnim, forKey: "ring.opacity.\(index)")
            }

            DispatchQueue.main.asyncAfter(deadline: .now() + 1.30) { [weak self] in
                self?.removeFromSuperview()
            }
        }
    }
}
