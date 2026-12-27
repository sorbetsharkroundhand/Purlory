import AppKit
import PurloryDocumentEngine
import PurloryInference
import PurloryIntelligence
import SwiftUI

/// The background is a sibling of the editor, so rounding never clips its transients.
struct WorkspacePaperSurface: NSViewRepresentable {
    let theme: PurloryTheme
    var identifier = "purlory.workspace.frame"
    var surface: NSColor?
    var cornerRadius: CGFloat = 0
    var preserveAlpha = false
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.purloryWorkspaceAccessibilityOptions) private var accessibilityOptions

    func makeNSView(context: Context) -> SurfaceView {
        let view = SurfaceView()
        view.wantsLayer = true
        view.setAccessibilityIdentifier(identifier)
        return view
    }

    func updateNSView(_ view: SurfaceView, context: Context) {
        let resolved = surface ?? theme.editorSurface
        let color: NSColor = if resolved.alphaComponent == 0 {
            .clear
        } else if preserveAlpha {
            resolved
        } else {
            resolved.withAlphaComponent(1)
        }
        let reduceMotion = accessibilityOptions.resolvedReduceMotion(system: systemReduceMotion)
            || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        view.apply(color: color.cgColor, cornerRadius: cornerRadius, animated: !reduceMotion)
    }

    final class SurfaceView: NSView {
        private var hasConfigured = false
        private var lastColor: CGColor?

        func apply(color: CGColor, cornerRadius: CGFloat, animated: Bool) {
            guard let layer else { return }
            let shouldAnimate = hasConfigured && animated && lastColor != color
            if shouldAnimate {
                let fade = CABasicAnimation(keyPath: "backgroundColor")
                fade.fromValue = layer.presentation()?.backgroundColor ?? layer.backgroundColor
                fade.toValue = color
                fade.duration = WorkspaceHTMLStyle.surfaceInDuration
                fade.timingFunction = WorkspaceHTMLStyle.calm
                layer.add(fade, forKey: "stitch.paper-surface")
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.backgroundColor = color
            layer.cornerCurve = .continuous
            layer.cornerRadius = cornerRadius
            layer.masksToBounds = false
            CATransaction.commit()
            lastColor = color
            hasConfigured = true
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }
    }
}

/// Docked panes are separated by crisp 1pt hairline dividers rather than floating card rims.
struct WorkspaceTileRimOverlay: View {
    let theme: PurloryTheme
    var cornerRadius: CGFloat = 0
    var active: Bool = true

    var body: some View {
        EmptyView()
    }
}

struct WorkspaceWindowChrome: View {
    let projectTitle: String
    let theme: PurloryTheme
    var trailingInset: CGFloat = 16
    var onTitlePress: (() -> Void)?
    var documentTitle: String?
    var openCount: Int?
    var glass = false
    @State private var trafficLightMaxX: CGFloat?
    @State private var hoveringChrome = false
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private var increaseContrast: Bool {
        colorSchemeContrast == .increased || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }

    var body: some View {
        WorkspaceProjectTitle(
            title: projectTitle,
            theme: theme,
            action: onTitlePress,
            documentTitle: documentTitle,
            openCount: openCount,
            increaseContrast: increaseContrast
        )
        // Only the passive title fades. The transparent drag handle must remain hit-testable.
        .opacity(glass ? 0.001 : (increaseContrast ? 1.0 : (hoveringChrome ? 0.88 : 0.48)))
        .animation(WorkspaceHTMLStyle.animation(0.16), value: hoveringChrome)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, WindowChromeGeometry.leadingContentInset(trafficLightMaxX: trafficLightMaxX))
        .padding(.trailing, trailingInset)
        .frame(height: glass ? WorkspaceSpatialChrome.frameInset : WorkspaceLayoutPolicy.chromeHeight)
        .background { if !glass { WorkspaceChromeSurface(theme: theme).allowsHitTesting(false) } }
        .background(WorkspaceWindowDragRegion(onHover: { hoveringChrome = $0 }))
        .background(WindowChromeProbe(trafficLightMaxX: $trafficLightMaxX))
    }
}

private struct WorkspaceProjectTitle: NSViewRepresentable {
    let title: String
    let theme: PurloryTheme
    let action: (() -> Void)?
    var documentTitle: String?
    var openCount: Int?
    var increaseContrast = false
    func makeNSView(context: Context) -> NSTextField {
        let field = TitleField(labelWithString: title)
        field.font = PurloryFonts.serif(11.5, weight: .medium)
        field.maximumNumberOfLines = 1
        field.lineBreakMode = .byTruncatingMiddle
        field.setAccessibilityIdentifier("purlory.workspace.chrome.title")
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        field.stringValue = title
        field.textColor = theme.ink2
        if let documentTitle {
            let mutedAlpha: CGFloat = increaseContrast ? 1.0 : 0.65
            let value = NSMutableAttributedString(
                string: title,
                attributes: [.font: PurloryFonts.serif(11.5, weight: .medium), .foregroundColor: theme.ink2]
            )
            value.append(NSAttributedString(
                string: "  /  ",
                attributes: [
                    .font: PurloryFonts.ui(11.5),
                    .foregroundColor: theme.workspaceMuted.withAlphaComponent(mutedAlpha)
                ]
            ))
            value.append(NSAttributedString(
                string: documentTitle,
                attributes: [.font: PurloryFonts.ui(11.5), .foregroundColor: theme.workspaceMuted]
            ))
            if let openCount { value.append(NSAttributedString(
                string: "   \(openCount)개 열림",
                attributes: [
                    .font: PurloryFonts.mono(10),
                    .foregroundColor: theme.workspaceMuted.withAlphaComponent(mutedAlpha)
                ]
            )) }
            field.attributedStringValue = value
        }
        (field as? TitleField)?.onPress = action
        field.setAccessibilityRole(action == nil ? .staticText : .button)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextField, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? nsView.intrinsicContentSize.width, height: 18)
    }

    final class TitleField: NSTextField {
        var onPress: (() -> Void)?
        private var press: NSEvent?
        private var dragged = false
        override var alignmentRectInsets: NSEdgeInsets {
            NSEdgeInsetsZero
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            onPress == nil ? nil : super.hitTest(point)
        }

        override func accessibilityPerformPress() -> Bool {
            guard let onPress else { return false }
            onPress()
            return true
        }

        override func mouseDown(with event: NSEvent) {
            press = event
            dragged = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let press, !dragged, hypot(
                event.locationInWindow.x - press.locationInWindow.x,
                event.locationInWindow.y - press.locationInWindow.y
            ) > 3 else { return }
            dragged = true
            window?.dragFromWorkspaceFrame(with: press)
        }

        override func mouseUp(with event: NSEvent) {
            if !dragged { onPress?() }
            press = nil
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
            true
        }
    }
}

private extension NSWindow {
    func dragFromWorkspaceFrame(with event: NSEvent) {
        let original = isMovable
        isMovable = true
        defer { isMovable = original }
        performDrag(with: event)
    }
}

struct WorkspaceWindowDragRegion: NSViewRepresentable {
    var identifier = "purlory.workspace.chrome"
    var onHover: ((Bool) -> Void)?
    func makeNSView(context: Context) -> DragView {
        let view = DragView()
        view.setAccessibilityIdentifier(identifier)
        view.onHover = onHover
        return view
    }

    func updateNSView(_ view: DragView, context: Context) {
        view.onHover = onHover
    }

    final class DragView: NSView {
        var onHover: ((Bool) -> Void)?
        private var tracking: NSTrackingArea?
        override var mouseDownCanMoveWindow: Bool {
            true
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
            true
        }

        override func mouseDown(with event: NSEvent) {
            window?.dragFromWorkspaceFrame(with: event)
        }

        /// Track chrome hover at the AppKit drag layer so hit-testing never detours through a SwiftUI overlay.
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let next = NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self
            )
            addTrackingArea(next)
            tracking = next
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { onHover?(false) }
        }

        override func mouseEntered(with event: NSEvent) {
            onHover?(true)
        }

        override func mouseExited(with event: NSEvent) {
            onHover?(false)
        }
    }
}

/// Native actions preserve pointer-click caret state and remain keyboard accessible.
struct WorkspaceActionButton: NSViewRepresentable {
    let identifier: String
    let label: String
    let symbol: String
    let theme: PurloryTheme
    var symbolSize: CGFloat?
    var selected: Bool?
    let action: () -> Void
    func makeCoordinator() -> Coordinator {
        Coordinator(action: action)
    }

    func makeNSView(context: Context) -> NSButton {
        let button = SizedActionButton(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        button.title = ""
        button.target = context.coordinator
        button.action = #selector(Coordinator.invokeAction)
        button.bezelStyle = .shadowlessSquare
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyDown
        button.refusesFirstResponder = true
        return button
    }

    private final class SizedActionButton: NSButton {
        override var alignmentRectInsets: NSEdgeInsets {
            NSEdgeInsetsZero
        }

        override var intrinsicContentSize: NSSize {
            NSSize(width: 28, height: 28)
        }
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.action = action
        if let symbolSize {
            button.image = WorkspaceIcons.image(symbol, size: symbolSize)
        } else {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        }
        button.contentTintColor = selected == true ? theme.blue : theme.ink2
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.setAccessibilityIdentifier(identifier)
        if let selected {
            button.setButtonType(.toggle)
            button.state = selected ? .on : .off
            button.setAccessibilityValue(NSNumber(value: selected))
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSButton, context: Context) -> CGSize? {
        guard let w = proposal.width, let h = proposal.height else { return nil }
        return CGSize(width: w, height: h)
    }

    @MainActor final class Coordinator: NSObject {
        var action: () -> Void
        init(action: @escaping () -> Void) {
            self.action = action
        }

        @objc func invokeAction() {
            action()
        }
    }
}

/// Production options can enable accommodations, never disable system choices.
struct WorkspaceAccessibilityOptions {
    #if DEBUG
    /// Only debug fixtures can replace the host's preference for motion checks.
    var systemReduceMotionOverride: Bool?
    #endif
    func resolvedReduceMotion(system: Bool) -> Bool {
        #if DEBUG
        if let systemReduceMotionOverride { return systemReduceMotionOverride || reduceMotion }
        #endif
        return system || reduceMotion
    }

    var reduceMotion = false
    var reduceTransparency = false
}

extension EnvironmentValues {
    @Entry var purloryWorkspaceAccessibilityOptions: WorkspaceAccessibilityOptions = WorkspaceAccessibilityOptions()
}
