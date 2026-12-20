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

    func makeNSView(context: Context) -> Surface {
        Surface()
    }

    func updateNSView(_ view: Surface, context: Context) {
        view.configure(
            surface: surface,
            topSurface: topSurface,
            bottomSurface: bottomSurface,
            trafficLightLeadingInset: trafficLightLeadingInset
        )
    }

    final class Surface: NSView {
        private var surfaceColor: NSColor = PurloryTheme.light.workspaceSurface
        private var gradientLayer: CAGradientLayer?
        private var trafficLightLeadingInset: CGFloat?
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
            repositionTrafficLights()
        }

        func configure(
            surface: NSColor,
            topSurface: NSColor?,
            bottomSurface: NSColor?,
            trafficLightLeadingInset: CGFloat?
        ) {
            let isClear = surface.alphaComponent == 0 && topSurface == nil && bottomSurface == nil
            surfaceColor = isClear ? .clear : (bottomSurface ?? surface).withAlphaComponent(1)
            self.trafficLightLeadingInset = trafficLightLeadingInset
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
            applyWindowChrome()
        }

        override func layout() {
            super.layout()
            if let gradientLayer {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                gradientLayer.frame = bounds
                CATransaction.commit()
            }
            repositionTrafficLights()
        }

        private func applyWindowChrome() {
            let transparent = surfaceColor.alphaComponent == 0
            window?.isOpaque = !transparent
            window?.hasShadow = !transparent
            window?.backgroundColor = surfaceColor
            window?.titlebarAppearsTransparent = true
            repositionTrafficLights()
        }

        private func repositionTrafficLights() {
            guard let window,
                  let leading = trafficLightLeadingInset,
                  window.styleMask.contains(.titled),
                  !window.styleMask.contains(.fullScreen),
                  let close = window.standardWindowButton(.closeButton),
                  let mini = window.standardWindowButton(.miniaturizeButton),
                  let zoom = window.standardWindowButton(.zoomButton),
                  let titlebarView = close.superview else { return }
            let desiredTitlebarHeight: CGFloat = 42
            if let container = titlebarView.superview, container.frame.height < desiredTitlebarHeight {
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
            let spacing: CGFloat = 20
            let buttons = [close, mini, zoom]
            // Center horizontally opposite the sidebar collapse chevron (`frame pad 10 + row half 14 = 24pt`).
            let targetCenterFromTop: CGFloat = 24
            let targetY = titlebarView.isFlipped
                ? max(4, targetCenterFromTop - close.frame.height * 0.5)
                : max(4, titlebarView.bounds.height - targetCenterFromTop - close.frame.height * 0.5)
            for (index, button) in buttons.enumerated() {
                let targetX = leading + CGFloat(index) * spacing
                if abs(button.frame.origin.x - targetX) > 0.5 || abs(button.frame.origin.y - targetY) > 0.5 {
                    button.setFrameOrigin(NSPoint(x: targetX, y: targetY))
                }
            }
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
