import AppKit
import SwiftUI

/// Single-material opaque backdrop for the docked workspace window.
/// Keeps the main window opaque with zero whole-window glass or stacked vibrancy.
struct WorkspaceDockedBackdrop: NSViewRepresentable {
    let theme: PurloryTheme
    let surface: NSColor
    var topSurface: NSColor?
    var bottomSurface: NSColor?
    var trafficLightLeadingInset: CGFloat?
    var trafficLightCenterFromTop: CGFloat = 24
    var trafficLightSpacing: CGFloat = 20
    var trafficLightsVisible: Bool = true
    var reduceMotion: Bool = false

    func makeNSView(context: Context) -> Surface {
        Surface()
    }

    func updateNSView(_ view: Surface, context: Context) {
        view.configure(
            surface: surface,
            topSurface: topSurface,
            bottomSurface: bottomSurface,
            trafficLightLeadingInset: trafficLightLeadingInset,
            trafficLightCenterFromTop: trafficLightCenterFromTop,
            trafficLightSpacing: trafficLightSpacing,
            trafficLightsVisible: trafficLightsVisible,
            reduceMotion: reduceMotion
        )
    }

    final class Surface: NSView {
        private var surfaceColor: NSColor = PurloryTheme.light.workspaceSurface
        private var gradientLayer: CAGradientLayer?
        private var trafficLightLeadingInset: CGFloat?
        private var trafficLightCenterFromTop: CGFloat = 24
        private var trafficLightSpacing: CGFloat = 20
        private var trafficLightsVisible = true
        private var reduceMotion = false
        private var hasPositionedTrafficLights = false
        private var trafficLightAnimationGeneration: UInt64 = 0
        private weak var observedWindow: NSWindow?
        override var isFlipped: Bool {
            true
        }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            setAccessibilityIdentifier("purlory.workspace.docked-backdrop")
            setAccessibilityElement(false)
        }

        required init?(coder: NSCoder) {
            nil
        }

        @objc private func handleWindowDidResize() {
            repositionTrafficLights(animated: false)
        }

        func configure(
            surface: NSColor,
            topSurface: NSColor?,
            bottomSurface: NSColor?,
            trafficLightLeadingInset: CGFloat?,
            trafficLightCenterFromTop: CGFloat,
            trafficLightSpacing: CGFloat = 20,
            trafficLightsVisible: Bool = true,
            reduceMotion: Bool = false
        ) {
            let isClear = surface.alphaComponent == 0 && topSurface == nil && bottomSurface == nil
            surfaceColor = isClear ? .clear : (bottomSurface ?? surface).withAlphaComponent(1)
            let trafficLightTargetChanged = self.trafficLightLeadingInset != trafficLightLeadingInset
                || abs(self.trafficLightCenterFromTop - trafficLightCenterFromTop) > 0.5
                || abs(self.trafficLightSpacing - trafficLightSpacing) > 0.5
                || self.trafficLightsVisible != trafficLightsVisible
            self.trafficLightLeadingInset = trafficLightLeadingInset
            self.trafficLightCenterFromTop = trafficLightCenterFromTop
            self.trafficLightSpacing = trafficLightSpacing
            self.trafficLightsVisible = trafficLightsVisible
            self.reduceMotion = reduceMotion
            if let top = topSurface?.withAlphaComponent(1),
               let bottom = bottomSurface?.withAlphaComponent(1) {
                let gradient = gradientLayer ?? {
                    let g = CAGradientLayer()
                    g.startPoint = CGPoint(x: 0.12, y: 0.0)
                    g.endPoint = CGPoint(x: 0.88, y: 1.0)
                    layer?.insertSublayer(g, at: 0)
                    gradientLayer = g
                    return g
                }()
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                gradient.colors = [top.cgColor, bottom.cgColor]
                gradient.frame = bounds
                CATransaction.commit()
                layer?.backgroundColor = bottom.cgColor
            } else {
                gradientLayer?.removeFromSuperlayer()
                gradientLayer = nil
                layer?.backgroundColor = surfaceColor.cgColor
            }
            applyWindowChrome(animateTrafficLights: hasPositionedTrafficLights && trafficLightTargetChanged)
        }

        override func layout() {
            super.layout()
            if let gradientLayer {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                gradientLayer.frame = bounds
                CATransaction.commit()
            }
            repositionTrafficLights(animated: false)
        }

        private func applyWindowChrome(animateTrafficLights: Bool = false) {
            let transparent = surfaceColor.alphaComponent == 0
            window?.isOpaque = !transparent
            window?.hasShadow = !transparent
            window?.backgroundColor = surfaceColor
            window?.titlebarAppearsTransparent = true
            repositionTrafficLights(animated: animateTrafficLights)
        }

        private func repositionTrafficLights(animated: Bool) {
            guard let window,
                  let leading = trafficLightLeadingInset,
                  window.styleMask.contains(.titled),
                  !window.styleMask.contains(.fullScreen),
                  let close = window.standardWindowButton(.closeButton),
                  let mini = window.standardWindowButton(.miniaturizeButton),
                  let zoom = window.standardWindowButton(.zoomButton),
                  let titlebarView = close.superview else { return }
            let desiredTitlebarHeight = max(44, trafficLightCenterFromTop + 18)
            if let container = titlebarView.superview, abs(container.frame.height - desiredTitlebarHeight) > 0.5 {
                let topY = window.frame.height
                var containerFrame = container.frame
                containerFrame.size.height = desiredTitlebarHeight
                containerFrame.origin.y = topY - desiredTitlebarHeight
                container.frame = containerFrame
                var titlebarFrame = titlebarView.frame
                titlebarFrame.size.height = desiredTitlebarHeight
                titlebarFrame.origin.y = 0
                titlebarView.frame = titlebarFrame
            }
            let spacing = trafficLightSpacing
            let buttons = [close, mini, zoom]
            let targetY = titlebarView.isFlipped
                ? max(4, trafficLightCenterFromTop - close.frame.height * 0.5)
                : max(4, titlebarView.bounds.height - trafficLightCenterFromTop - close.frame.height * 0.5)
            // Exact Stitch `#binder-sidebar` rule: traffic lights belong inside the sidebar header,
            // sliding -12pt left (260ms var(--ease)) and fading out (180ms var(--ease)) when collapsed.
            let visible = trafficLightsVisible
            let xOffset: CGFloat = visible ? 0 : -12
            let shouldAnimate = animated
                && !reduceMotion
                && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            trafficLightAnimationGeneration &+= 1
            let generation = trafficLightAnimationGeneration

            if shouldAnimate {
                if visible {
                    for (index, button) in buttons.enumerated() where button.isHidden {
                        button.isHidden = false
                        button.alphaValue = 0
                        button.setFrameOrigin(NSPoint(x: leading - 12 + CGFloat(index) * spacing, y: targetY))
                    }
                }
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = visible ? WorkspaceHTMLStyle.sidebarDuration : WorkspaceHTMLStyle
                        .sidebarTranslateDuration
                    context.timingFunction = WorkspaceHTMLStyle.calm
                    for (index, button) in buttons.enumerated() {
                        let targetX = leading + xOffset + CGFloat(index) * spacing
                        if abs(button.frame.origin.x - targetX) > 0.5 || abs(button.frame.origin.y - targetY) > 0.5 {
                            button.animator().setFrameOrigin(NSPoint(x: targetX, y: targetY))
                        }
                    }
                }
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = WorkspaceHTMLStyle.surfaceInDuration
                    context.timingFunction = WorkspaceHTMLStyle.calm
                    for button in buttons {
                        button.animator().alphaValue = visible ? 1 : 0
                    }
                } completionHandler: { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.trafficLightAnimationGeneration == generation,
                              !self.trafficLightsVisible else {
                            return
                        }
                        for button in buttons {
                            button.isHidden = true
                        }
                    }
                }
            } else {
                for (index, button) in buttons.enumerated() {
                    let targetX = leading + xOffset + CGFloat(index) * spacing
                    button.isHidden = !visible
                    button.alphaValue = visible ? 1 : 0
                    if abs(button.frame.origin.x - targetX) > 0.5 || abs(button.frame.origin.y - targetY) > 0.5 {
                        button.setFrameOrigin(NSPoint(x: targetX, y: targetY))
                    }
                }
            }
            hasPositionedTrafficLights = true
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observedWindow {
                NotificationCenter.default.removeObserver(
                    self,
                    name: NSWindow.didResizeNotification,
                    object: observedWindow
                )
                self.observedWindow = nil
            }
            if let window {
                NotificationCenter.default.addObserver(
                    self,
                    selector: #selector(handleWindowDidResize),
                    name: NSWindow.didResizeNotification,
                    object: window
                )
                observedWindow = window
            }
            applyWindowChrome()
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }
    }
}

/// Restrained transient glass surface reserved solely for floating panels (e.g., pouch index).
/// Never used behind or between docked workspace panes.
struct WorkspaceLiquidGlass: NSViewRepresentable {
    nonisolated static let cornerRadius: CGFloat = 18
    let theme: PurloryTheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.purloryWorkspaceAccessibilityOptions) private var accessibilityOptions
    func makeNSView(context: Context) -> Surface {
        Surface()
    }

    func updateNSView(_ view: Surface, context: Context) {
        view.configure(theme: theme, opaque: reduceTransparency || accessibilityOptions.reduceTransparency)
    }

    final class Surface: NSView {
        private var effect: NSView?
        override var isFlipped: Bool {
            true
        }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            setAccessibilityIdentifier("purlory.workspace.liquid-glass")
            setAccessibilityElement(false)
            if #available(macOS 26.0, *) {
                let glass = NSGlassEffectView()
                glass.style = .regular
                glass.cornerRadius = WorkspaceLiquidGlass.cornerRadius
                effect = glass
                addSubview(glass)
            } else {
                let material = NSVisualEffectView()
                material.material = .underWindowBackground
                material.blendingMode = .behindWindow
                material.state = .active
                material.wantsLayer = true
                effect = material
                addSubview(material)
            }
        }

        required init?(coder: NSCoder) {
            nil
        }

        func configure(theme: PurloryTheme, opaque: Bool, cornerRadius: CGFloat = WorkspaceLiquidGlass.cornerRadius) {
            let dark = (theme.editorSurface.usingColorSpace(.sRGB)?.redComponent ?? 1) < 0.5
            effect?.isHidden = opaque
            layer?.backgroundColor = opaque ? theme.workspaceSurface.cgColor : NSColor.clear.cgColor
            let tintColor = theme.workspaceSurface.withAlphaComponent(dark ? 0.72 : 0.78)
            if #available(macOS 26.0, *), let glass = effect as? NSGlassEffectView {
                glass.style = .regular
                glass.tintColor = tintColor
                glass.cornerRadius = cornerRadius
            } else if let material = effect as? NSVisualEffectView {
                material.layer?.backgroundColor = tintColor.cgColor
            }
            needsLayout = true
        }

        override func layout() {
            super.layout()
            effect?.frame = bounds
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.isOpaque = false
            window?.backgroundColor = .clear
            window?.titlebarAppearsTransparent = true
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }
    }
}
