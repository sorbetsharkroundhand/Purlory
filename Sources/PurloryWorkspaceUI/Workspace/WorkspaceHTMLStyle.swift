import AppKit
import PurloryDocumentEngine
import PurloryIntelligence
import SwiftUI

/// Motion tokens and keyframes transcribed directly from Stitch revision HTML
/// (`--ease` / `--quick`: cubic-bezier(.22, 1, .36, 1)).
/// All animations honor `accessibilityDisplayShouldReduceMotion`.
enum WorkspaceHTMLStyle {
    static let quickDuration: Double = 0.12
    static let pressDownDuration: Double = 0.08
    static let pressReturnDuration: Double = 0.16
    static let pillTabDuration: Double = 0.14
    static let inkInDuration: Double = 0.12
    static let toolInDuration: Double = 0.26
    static let surfaceInDuration: Double = 0.18
    static let appearDuration: Double = 0.18
    static let paletteInDuration: Double = 0.20
    static let miniRailDuration: Double = 0.22
    static let sidebarDuration: Double = 0.24
    static let sidebarTranslateDuration: Double = 0.26
    static let railSelectionDuration: Double = 0.16
    static let themeIconRotateDuration: Double = 0.68
    static let themeButtonPulseDuration: Double = 0.52
    static let pressScale: CGFloat = 0.97

    /// Invert the CSS cubic-bezier X component, then evaluate Y.
    static func progress(_ time: Double, x1: Double = 0.22, y1: Double = 1,
                         x2: Double = 0.36, y2: Double = 1) -> CGFloat {
        let x = min(1, max(0, time))
        var low = 0.0, high = 1.0
        for _ in 0 ..< 18 {
            let t = (low + high) / 2, u = 1 - t
            let sample = 3 * u * u * t * x1 + 3 * u * t * t * x2 + t * t * t
            if sample < x { low = t } else { high = t }
        }
        let t = (low + high) / 2, u = 1 - t
        return CGFloat(3 * u * u * t * y1 + 3 * u * t * t * y2 + t * t * t)
    }

    static var calm: CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
    }

    static func animation(_ duration: Double) -> Animation? {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .timingCurve(
            0.22,
            1,
            0.36,
            1,
            duration: duration
        )
    }

    static func animate(_ duration: Double, changes: () -> Void, completion: (@MainActor @Sendable () -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : duration
            context.timingFunction = calm
            changes()
        } completionHandler: { MainActor.assumeIsolated { completion?() } }
    }

    /// DESIGN.md §6 command palette entrance: vertical offset 4 → 0, opacity 0 → 1 (180ms ease out).
    static func animatePaletteIn(_ layer: CALayer?) {
        guard let layer, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = 0
        opacity.toValue = 1
        let slide = CABasicAnimation(keyPath: "transform.translation.y")
        slide.fromValue = 4
        slide.toValue = 0
        let group = CAAnimationGroup()
        group.animations = [opacity, slide]
        group.duration = paletteInDuration
        group.timingFunction = calm
        group.fillMode = .backwards
        layer.add(group, forKey: "stitch.palette-in")
    }

    /// Stitch `@keyframes tool-in { from { translate: 12px 0; opacity: 0 } }` (180ms --ease).
    static func animateToolIn(_ layer: CALayer?, fromOffsetX: CGFloat = 12) {
        guard let layer, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = 0
        opacity.toValue = 1
        let slide = CABasicAnimation(keyPath: "transform.translation.x")
        slide.fromValue = fromOffsetX
        slide.toValue = 0
        let group = CAAnimationGroup()
        group.animations = [opacity, slide]
        group.duration = toolInDuration
        group.timingFunction = calm
        group.fillMode = .backwards
        layer.add(group, forKey: "stitch.tool-in")
    }

    /// Centered `CATransform3D` scale around a layer's own bounds midpoint (safe for AppKit non-centered anchors).
    static func centeredScaleTransform(scale: CGFloat, bounds: CGRect) -> CATransform3D {
        guard scale != 1, bounds.width > 0, bounds.height > 0 else { return CATransform3DIdentity }
        let cx = bounds.midX
        let cy = bounds.midY
        var t = CATransform3DMakeTranslation(cx, cy, 0)
        t = CATransform3DScale(t, scale, scale, 1)
        t = CATransform3DTranslate(t, -cx, -cy, 0)
        return t
    }

    /// Centered `CATransform3D` rotation around a layer's own bounds midpoint.
    static func centeredRotationTransform(radians: CGFloat, bounds: CGRect) -> CATransform3D {
        guard radians != 0, bounds.width > 0, bounds.height > 0 else { return CATransform3DIdentity }
        let cx = bounds.midX
        let cy = bounds.midY
        var t = CATransform3DMakeTranslation(cx, cy, 0)
        t = CATransform3DRotate(t, radians, 0, 0, 1)
        t = CATransform3DTranslate(t, -cx, -cy, 0)
        return t
    }

    /// Stitch `:active { scale: .97 }` (`80ms ease-out` down, `160ms var(--ease)` return).
    static func applyPressScale(_ layer: CALayer?, pressed: Bool, bounds: CGRect, reduceMotion: Bool = false) {
        guard let layer else { return }
        let motionReduced = reduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let target = (!motionReduced && pressed)
            ? centeredScaleTransform(scale: pressScale, bounds: bounds)
            : CATransform3DIdentity
        if motionReduced {
            layer.removeAnimation(forKey: "stitch.press-scale")
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.transform = target
            CATransaction.commit()
            return
        }
        let anim = CABasicAnimation(keyPath: "transform")
        anim.fromValue = layer.presentation()?.transform ?? layer.transform
        anim.toValue = target
        anim.duration = pressed ? pressDownDuration : pressReturnDuration
        anim.timingFunction = pressed ? CAMediaTimingFunction(name: .easeOut) : calm
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = target
        CATransaction.commit()
        layer.add(anim, forKey: "stitch.press-scale")
    }

    /// Stitch `#theme-toggle-btn.is-rippling`: `@keyframes purlory-btn-pulse`
    /// `0%{scale(1)} 32%{scale(.88)} 68%{scale(1.06)} 100%{scale(1)}` over `520ms var(--ease)`.
    static func animateThemeButtonPulse(_ layer: CALayer?, bounds: CGRect, reduceMotion: Bool = false) {
        guard let layer, !reduceMotion, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let keyframe = CAKeyframeAnimation(keyPath: "transform")
        keyframe.values = [
            CATransform3DIdentity,
            centeredScaleTransform(scale: 0.88, bounds: bounds),
            centeredScaleTransform(scale: 1.06, bounds: bounds),
            CATransform3DIdentity
        ].map(NSValue.init(caTransform3D:))
        keyframe.keyTimes = [0, 0.32, 0.68, 1.0]
        keyframe.duration = themeButtonPulseDuration
        keyframe.timingFunction = calm
        layer.add(keyframe, forKey: "stitch.theme-pulse")
    }

    /// Stitch `@keyframes ink-in { from { opacity: 0 } }` (120ms linear).
    static func animateInkIn(_ layer: CALayer?) {
        guard let layer, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = 0
        opacity.toValue = 1
        opacity.duration = inkInDuration
        opacity.timingFunction = CAMediaTimingFunction(name: .linear)
        opacity.fillMode = .backwards
        layer.add(opacity, forKey: "stitch.ink-in")
    }
}

/// Tactile Stitch pill button style: 999px capsule feel with exact 80ms down / 160ms return `scale(0.97)`.
struct WorkspacePillButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var theme: PurloryTheme = .light

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? WorkspaceHTMLStyle.pressScale : 1.0)
            .animation(
                reduceMotion ? nil : WorkspaceHTMLStyle.animation(
                    configuration.isPressed ? WorkspaceHTMLStyle.pressDownDuration : WorkspaceHTMLStyle
                        .pressReturnDuration
                ),
                value: configuration.isPressed
            )
    }
}

/// SwiftUI view modifier mirroring Stitch `@keyframes surface-in` / `appear` (translateY + opacity).
struct StitchAppearModifier: ViewModifier {
    var offsetY: CGFloat = 4
    var duration: Double = WorkspaceHTMLStyle.appearDuration
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    func body(content: Content) -> some View {
        content
            .opacity(appeared || reduceMotion ? 1 : 0)
            .offset(y: appeared || reduceMotion ? 0 : offsetY)
            .onAppear {
                if reduceMotion {
                    appeared = true
                } else {
                    withAnimation(WorkspaceHTMLStyle.animation(duration)) {
                        appeared = true
                    }
                }
            }
    }
}

/// SwiftUI view modifier mirroring Stitch `@keyframes caretBlink` (1.05s steps(1, end) infinite).
struct StitchCaretBlink: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = true

    func body(content: Content) -> some View {
        content
            .opacity(reduceMotion ? 1 : (visible ? 1 : 0.18))
            .task(id: reduceMotion) {
                guard !reduceMotion else { visible = true
                    return
                }
                visible = true
                do {
                    try await Task.sleep(for: .milliseconds(1800))
                    while !Task.isCancelled {
                        try await Task.sleep(for: .milliseconds(896))
                        visible = false
                        try await Task.sleep(for: .milliseconds(504))
                        visible = true
                    }
                } catch { return }
            }
    }
}

extension View {
    func stitchAppear(offsetY: CGFloat = 4, duration: Double = WorkspaceHTMLStyle.appearDuration) -> some View {
        modifier(StitchAppearModifier(offsetY: offsetY, duration: duration))
    }

    func stitchCaretBlink() -> some View {
        modifier(StitchCaretBlink())
    }
}

/// Borderless source-sized controls retain AppKit keyboard and accessibility behavior.
class WorkspaceHTMLButton: NSButton {
    var theme = PurloryTheme.light
    var selected = false
    var chip = false
    var radius: CGFloat = 6
    private(set) var hovered = false
    override init(frame: NSRect) {
        super.init(frame: frame)
        title = ""
        isBordered = false
        refusesFirstResponder = true
        wantsLayer = true
        imagePosition = .imageOnly
        imageHugsTitle = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        super.updateTrackingAreas()
        addTrackingArea(.init(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        ))
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        refresh()
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        refresh()
    }

    override func highlight(_ flag: Bool) {
        super.highlight(flag)
        WorkspaceHTMLStyle.applyPressScale(layer, pressed: flag && isEnabled, bounds: bounds)
        refresh()
    }

    func refresh() {
        imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        layer?.cornerCurve = .continuous
        layer?.cornerRadius = radius
        let fill = isEnabled && isHighlighted ? theme.ink.withAlphaComponent(0.08)
            : (selected ? theme.activeBg : (hovered ? theme.hover : (chip ? theme.chip : .clear)))
        layer?.backgroundColor = fill.cgColor
        contentTintColor = selected ? theme.blue : (hovered ? theme.ink : theme.workspaceMuted)
        needsDisplay = true
    }
}

/// Borderless transient panels can accept text input without adding a second title bar.
final class WorkspaceModalPanel: NSPanel {
    override var canBecomeKey: Bool {
        true
    }

    override var canBecomeMain: Bool {
        false
    }
}

@MainActor final class WorkspaceModalBackdrop {
    private var panel: NSPanel?
    func show(over parent: NSWindow, opacity: CGFloat) {
        let panel = NSPanel(
            contentRect: parent.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = true
        let surface = NSView(frame: .init(origin: .zero, size: parent.frame.size))
        surface.wantsLayer = true
        surface.layer?.backgroundColor = NSColor.black.withAlphaComponent(opacity).cgColor
        surface.layer?.cornerCurve = .continuous
        surface.layer?.cornerRadius = PurloryRadius.frame
        panel.contentView = surface
        parent.addChildWindow(panel, ordered: .above)
        panel.orderFront(nil)
        WorkspaceHTMLStyle.animateInkIn(surface.layer)
        self.panel = panel
    }

    func close() {
        guard let panel else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        panel.close()
        self.panel = nil
    }
}

struct WorkspaceAccessibilityProbe: NSViewRepresentable {
    let identifier: String
    var label: String = ""
    var value: String = ""
    var role: NSAccessibility.Role = .button
    func makeNSView(context: Context) -> ProbeView {
        ProbeView()
    }

    func updateNSView(_ view: ProbeView, context: Context) {
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(role)
        view.setAccessibilityIdentifier(identifier)
        view.setAccessibilityLabel(label.isEmpty ? nil : label)
        view.setAccessibilityValue(value.isEmpty ? nil : value)
    }

    final class ProbeView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }
    }
}
