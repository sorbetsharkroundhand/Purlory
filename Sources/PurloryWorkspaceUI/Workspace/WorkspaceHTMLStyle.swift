import AppKit
import PurloryDocumentEngine
import PurloryIntelligence
import SwiftUI

/// Motion tokens and keyframes transcribed directly from Stitch revision HTML
/// (`--ease` / `--quick`: cubic-bezier(.22, 1, .36, 1)).
/// All animations honor `accessibilityDisplayShouldReduceMotion`.
enum WorkspaceHTMLStyle {
    static let quickDuration: Double = 0.12
    static let pressDownDuration: Double = 0.12
    static let pressReturnDuration: Double = 0.12
    static let inkInDuration: Double = 0.12
    static let toolInDuration: Double = 0.18
    static let surfaceInDuration: Double = 0.18
    static let appearDuration: Double = 0.18
    static let paletteInDuration: Double = 0.18
    static let railSelectionDuration: Double = 0.16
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

    static func linearAnimation(_ duration: Double) -> Animation? {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .linear(duration: duration)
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

    /// Stitch `@keyframes surface-in { from { opacity: 0; translate: 0 5px } }` (180ms --ease).
    static func animateSurfaceIn(_ layer: CALayer?, fromOffsetY: CGFloat = 5) {
        guard let layer, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = 0
        opacity.toValue = 1
        let slide = CABasicAnimation(keyPath: "transform.translation.y")
        slide.fromValue = fromOffsetY
        slide.toValue = 0
        let group = CAAnimationGroup()
        group.animations = [opacity, slide]
        group.duration = surfaceInDuration
        group.timingFunction = calm
        group.fillMode = .backwards
        layer.add(group, forKey: "stitch.surface-in")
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
    var prominent = false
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
            .opacity(reduceMotion ? 1 : (visible ? 1 : 0))
            .task(id: reduceMotion) {
                guard !reduceMotion else { visible = true
                    return
                }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(525))
                    guard !Task.isCancelled else { return }
                    visible.toggle()
                }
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
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let scale: CGFloat = flag ? WorkspaceHTMLStyle.pressScale : 1.0
            let anim = CABasicAnimation(keyPath: "transform.scale")
            anim.toValue = scale
            anim.duration = flag ? WorkspaceHTMLStyle.pressDownDuration : WorkspaceHTMLStyle.pressReturnDuration
            anim.timingFunction = WorkspaceHTMLStyle.calm
            layer?.add(anim, forKey: "stitch.press")
            layer?.transform = CATransform3DMakeScale(scale, scale, 1)
        }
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

struct WorkspaceTextAction: NSViewRepresentable {
    let title: String
    var symbol: String?
    let identifier: String
    let theme: PurloryTheme
    var chip = true
    let action: () -> Void
    func makeCoordinator() -> WorkspaceActionButton.Coordinator {
        .init(action: action)
    }

    func makeNSView(context: Context) -> WorkspaceHTMLButton {
        let button = WorkspaceHTMLButton(frame: .zero)
        button.target = context.coordinator
        button.action = #selector(WorkspaceActionButton.Coordinator.invokeAction)
        return button
    }

    func updateNSView(_ button: WorkspaceHTMLButton, context: Context) {
        context.coordinator.action = action
        button.title = title
        button.font = PurloryFonts.ui(10.5, weight: .medium)
        button.image = symbol.flatMap { WorkspaceIcons.image($0, size: 12) }
        button.theme = theme
        button.chip = chip
        button.refresh()
        button.setAccessibilityIdentifier(identifier)
        button.setAccessibilityLabel(title)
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
