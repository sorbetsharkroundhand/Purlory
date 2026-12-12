import AppKit
import SwiftUI

/// Single-material opaque backdrop for the docked workspace window.
/// Keeps the main window opaque with zero whole-window glass or stacked vibrancy.
struct WorkspaceDockedBackdrop: NSViewRepresentable {
    let theme: PurloryTheme
    let surface: NSColor

    func makeNSView(context: Context) -> Surface { Surface() }

    func updateNSView(_ view: Surface, context: Context) {
        view.configure(surface: surface)
    }

    final class Surface: NSView {
        private var surfaceColor: NSColor = PurloryTheme.light.workspaceSurface
        override var isFlipped: Bool { true }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            setAccessibilityIdentifier("purlory.workspace.docked-backdrop")
            setAccessibilityElement(false)
        }

        required init?(coder: NSCoder) { nil }

        func configure(surface: NSColor) {
            let opaque = surface.withAlphaComponent(1)
            surfaceColor = opaque
            layer?.backgroundColor = opaque.cgColor
            applyWindowChrome()
        }

        private func applyWindowChrome() {
            window?.isOpaque = true
            window?.backgroundColor = surfaceColor
            window?.titlebarAppearsTransparent = true
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applyWindowChrome()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// Restrained transient glass surface reserved solely for floating panels (e.g., pouch index).
/// Never used behind or between docked workspace panes.
struct WorkspaceLiquidGlass: NSViewRepresentable {
    nonisolated static let cornerRadius: CGFloat = 18
    let theme: PurloryTheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.purloryWorkspaceAccessibilityOptions) private var accessibilityOptions
    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) {
        view.configure(theme: theme, opaque: reduceTransparency || accessibilityOptions.reduceTransparency)
    }
    final class Surface: NSView {
        private var effect: NSView?
        override var isFlipped: Bool { true }
        override init(frame: NSRect) {
            super.init(frame: frame); wantsLayer = true
            setAccessibilityIdentifier("purlory.workspace.liquid-glass"); setAccessibilityElement(false)
            if #available(macOS 26.0, *) {
                let glass = NSGlassEffectView(); glass.style = .regular; glass.cornerRadius = WorkspaceLiquidGlass.cornerRadius
                effect = glass; addSubview(glass)
            } else {
                let material = NSVisualEffectView(); material.material = .underWindowBackground
                material.blendingMode = .behindWindow; material.state = .active
                material.wantsLayer = true
                effect = material; addSubview(material)
            }
        }
        required init?(coder: NSCoder) { nil }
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
            super.layout(); effect?.frame = bounds
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow(); window?.isOpaque = false; window?.backgroundColor = .clear
            window?.titlebarAppearsTransparent = true
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
