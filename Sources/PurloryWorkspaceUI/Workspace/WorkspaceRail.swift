import AppKit
import PurloryDocumentEngine
import SwiftUI

/// Native AppKit sidebar tool row that refuses first responder so toggling workspace tools
/// never steals editor focus, selection, or Hangul IME composition.
struct WorkspaceSidebarToolRow: NSViewRepresentable {
    let identifier: String
    let title: String
    let symbol: String
    let theme: PurloryTheme
    var selected = false
    var enabled = true
    let action: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(action: action)
    }

    func makeNSView(context: Context) -> SidebarToolRowButton {
        let button = SidebarToolRowButton(frame: .zero)
        button.target = context.coordinator
        button.action = #selector(Coordinator.invoke)
        return button
    }

    func updateNSView(_ button: SidebarToolRowButton, context: Context) {
        context.coordinator.action = action
        button.theme = theme
        button.selected = selected
        button.isEnabled = enabled
        button.rowTitle = title
        button.symbolName = symbol
        button.toolTip = title
        button.setAccessibilityLabel(title)
        button.setAccessibilityIdentifier(identifier)
        button.setAccessibilityValue(NSNumber(value: selected))
        button.refresh()
    }

    @MainActor final class Coordinator: NSObject {
        var action: () -> Void
        init(action: @escaping () -> Void) {
            self.action = action
        }

        @objc func invoke() {
            action()
        }
    }

    final class SidebarToolRowButton: NSButton {
        override var alignmentRectInsets: NSEdgeInsets {
            NSEdgeInsetsZero
        }

        override var isFlipped: Bool {
            true
        }

        override var mouseDownCanMoveWindow: Bool {
            false
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
            true
        }

        var theme: PurloryTheme = .light
        var selected = false
        var rowTitle = ""
        var symbolName = ""
        private var hovered = false
        private let iconView = NSImageView()
        private let labelField = NSTextField(labelWithString: "")

        override init(frame: NSRect) {
            super.init(frame: frame)
            title = ""
            isBordered = false
            refusesFirstResponder = true
            wantsLayer = true
            setAccessibilityElement(true)
            setAccessibilityRole(.button)

            iconView.imageScaling = .scaleProportionallyDown
            iconView.setAccessibilityElement(false)
            addSubview(iconView)

            labelField.lineBreakMode = .byTruncatingTail
            labelField.maximumNumberOfLines = 1
            labelField.setAccessibilityElement(false)
            addSubview(labelField)
        }

        required init?(coder: NSCoder) {
            nil
        }

        override func layout() {
            super.layout()
            let midY = bounds.height / 2
            iconView.frame = CGRect(x: 10, y: floor(midY - 7.5), width: 15, height: 15)
            labelField.frame = CGRect(
                x: 33,
                y: floor(midY - 8.5),
                width: max(0, bounds.width - 41),
                height: 17
            )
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
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            CATransaction.begin()
            CATransaction.setAnimationDuration(reduceMotion ? 0 : WorkspaceHTMLStyle.quickDuration)
            CATransaction.setAnimationTimingFunction(WorkspaceHTMLStyle.calm)
            layer?.cornerCurve = .continuous
            layer?.cornerRadius = bounds.height > 0 ? bounds.height / 2 : 15
            if selected {
                let bg = theme.selectedRowInk.withAlphaComponent(theme.isDark ? 0.16 : 0.14)
                layer?.backgroundColor = bg.cgColor
            } else if hovered || isHighlighted {
                layer?.backgroundColor = theme.pressSurface.cgColor
            } else {
                layer?.backgroundColor = NSColor.clear.cgColor
            }
            CATransaction.commit()

            let alpha: CGFloat = isEnabled ? (selected || hovered || increaseContrast ? 1.0 : 0.88) : 0.38
            let inkColor = (selected ? theme.selectedRowInk : (hovered ? theme.ink : theme.ink2))
                .withAlphaComponent(alpha)
            iconView.image = WorkspaceIcons.image(symbolName, size: 13, weight: selected ? .semibold : .regular)
            iconView.contentTintColor = inkColor
            labelField.stringValue = rowTitle
            labelField.font = PurloryFonts.ui(12.5, weight: selected ? .semibold : .regular)
            labelField.textColor = inkColor
            needsLayout = true
            needsDisplay = true
        }
    }
}

/// Compact native AppKit icon button for sidebar footer, mini rail, and header utility actions.
/// Refuses first responder to keep editor focus and Hangul IME composition intact.
struct WorkspaceSidebarUtilityButton: NSViewRepresentable {
    let identifier: String
    let label: String
    let symbol: String
    let theme: PurloryTheme
    var symbolSize: CGFloat = 12.5
    var cornerRadius: CGFloat = 9
    var selected = false
    var enabled = true
    var rotatesOnDark = false
    var pulsesOnClick = false
    var onAnchorView: ((NSView) -> Void)?
    var actionWithOrigin: ((NSWindow?, CGPoint?) -> Void)?
    let action: () -> Void

    init(
        identifier: String,
        label: String,
        symbol: String,
        theme: PurloryTheme,
        symbolSize: CGFloat = 12.5,
        cornerRadius: CGFloat = 9,
        selected: Bool = false,
        enabled: Bool = true,
        rotatesOnDark: Bool = false,
        pulsesOnClick: Bool = false,
        onAnchorView: ((NSView) -> Void)? = nil,
        action: @escaping () -> Void
    ) {
        self.identifier = identifier
        self.label = label
        self.symbol = symbol
        self.theme = theme
        self.symbolSize = symbolSize
        self.cornerRadius = cornerRadius
        self.selected = selected
        self.enabled = enabled
        self.rotatesOnDark = rotatesOnDark
        self.pulsesOnClick = pulsesOnClick
        self.onAnchorView = onAnchorView
        actionWithOrigin = nil
        self.action = action
    }

    init(
        identifier: String,
        label: String,
        symbol: String,
        theme: PurloryTheme,
        symbolSize: CGFloat = 12.5,
        cornerRadius: CGFloat = 9,
        selected: Bool = false,
        enabled: Bool = true,
        rotatesOnDark: Bool = false,
        pulsesOnClick: Bool = false,
        onAnchorView: ((NSView) -> Void)? = nil,
        actionWithOrigin: @escaping (NSWindow?, CGPoint?) -> Void
    ) {
        self.identifier = identifier
        self.label = label
        self.symbol = symbol
        self.theme = theme
        self.symbolSize = symbolSize
        self.cornerRadius = cornerRadius
        self.selected = selected
        self.enabled = enabled
        self.rotatesOnDark = rotatesOnDark
        self.pulsesOnClick = pulsesOnClick
        self.onAnchorView = onAnchorView
        self.actionWithOrigin = actionWithOrigin
        action = {}
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(action: action, actionWithOrigin: actionWithOrigin)
    }

    func makeNSView(context: Context) -> UtilityIconButton {
        let button = UtilityIconButton(frame: .zero)
        button.target = context.coordinator
        button.action = #selector(Coordinator.invoke(_:))
        return button
    }

    func updateNSView(_ button: UtilityIconButton, context: Context) {
        context.coordinator.action = action
        context.coordinator.actionWithOrigin = actionWithOrigin
        button.onAnchorView = onAnchorView
        button.theme = theme
        button.selected = selected
        button.buttonCornerRadius = cornerRadius
        button.rotatesOnDark = rotatesOnDark
        button.pulsesOnClick = pulsesOnClick
        button.isEnabled = enabled
        button.image = WorkspaceIcons.image(symbol, size: symbolSize, weight: selected ? .semibold : .regular)
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.setAccessibilityIdentifier(identifier)
        button.setAccessibilityValue(NSNumber(value: selected))
        button.refresh()
        if button.window != nil {
            onAnchorView?(button)
        }
    }

    @MainActor final class Coordinator: NSObject {
        var action: () -> Void
        var actionWithOrigin: ((NSWindow?, CGPoint?) -> Void)?
        init(action: @escaping () -> Void, actionWithOrigin: ((NSWindow?, CGPoint?) -> Void)?) {
            self.action = action
            self.actionWithOrigin = actionWithOrigin
        }

        @objc func invoke(_ sender: NSButton) {
            if let utility = sender as? UtilityIconButton, utility.pulsesOnClick {
                WorkspaceHTMLStyle.animateThemeButtonPulse(utility.layer, bounds: utility.bounds)
            }
            if let actionWithOrigin {
                let centerInWindow = sender.convert(
                    CGPoint(x: sender.bounds.midX, y: sender.bounds.midY),
                    to: nil
                )
                let screenPoint = sender.window?.convertPoint(toScreen: centerInWindow)
                actionWithOrigin(sender.window, screenPoint)
            } else {
                action()
            }
        }
    }

    final class UtilityIconButton: NSButton {
        override var alignmentRectInsets: NSEdgeInsets {
            NSEdgeInsetsZero
        }

        override var mouseDownCanMoveWindow: Bool {
            false
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
            true
        }

        var theme: PurloryTheme = .light
        var selected = false
        var buttonCornerRadius: CGFloat = 9
        var rotatesOnDark = false
        var pulsesOnClick = false
        var onAnchorView: ((NSView) -> Void)?
        private var hovered = false
        private var lastDarkRotationState: Bool?
        private let iconOverlay = NSImageView()

        override init(frame: NSRect) {
            super.init(frame: frame)
            title = ""
            isBordered = false
            refusesFirstResponder = true
            wantsLayer = true
            imagePosition = .imageOnly
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
        }

        required init?(coder: NSCoder) {
            nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                onAnchorView?(self)
            }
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

        override func layout() {
            super.layout()
            if rotatesOnDark {
                iconOverlay.frame = bounds
                if let dark = lastDarkRotationState {
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    iconOverlay.layer?.transform = WorkspaceHTMLStyle.centeredRotationTransform(
                        radians: dark ? .pi : 0,
                        bounds: iconOverlay.bounds
                    )
                    CATransaction.commit()
                }
            }
        }

        func refresh() {
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            CATransaction.begin()
            CATransaction.setAnimationDuration(reduceMotion ? 0 : WorkspaceHTMLStyle.quickDuration)
            CATransaction.setAnimationTimingFunction(WorkspaceHTMLStyle.calm)
            layer?.cornerCurve = .continuous
            layer?.cornerRadius = buttonCornerRadius
            let resolvedTint: NSColor
            if selected {
                let bg = theme.selectedRowInk.withAlphaComponent(theme.isDark ? 0.16 : 0.14)
                layer?.backgroundColor = bg.cgColor
                resolvedTint = theme.selectedRowInk
            } else if hovered || isHighlighted {
                layer?.backgroundColor = theme.pressSurface.cgColor
                resolvedTint = theme.ink
            } else {
                layer?.backgroundColor = NSColor.clear.cgColor
                let idleAlpha: CGFloat = isEnabled ? (increaseContrast ? 1.0 : 0.78) : 0.35
                resolvedTint = theme.ink2.withAlphaComponent(idleAlpha)
            }
            CATransaction.commit()

            if rotatesOnDark {
                if iconOverlay.superview == nil {
                    iconOverlay.wantsLayer = true
                    iconOverlay.imageScaling = .scaleNone
                    iconOverlay.setAccessibilityElement(false)
                    addSubview(iconOverlay)
                }
                iconOverlay.frame = bounds
                if let image {
                    iconOverlay.image = image
                    self.image = nil
                }
                iconOverlay.contentTintColor = resolvedTint
                let isDark = theme.isDark
                let targetTransform = WorkspaceHTMLStyle.centeredRotationTransform(
                    radians: isDark ? .pi : 0,
                    bounds: iconOverlay.bounds
                )
                if let previousDark = lastDarkRotationState, previousDark != isDark, !reduceMotion,
                   let iconLayer = iconOverlay.layer {
                    let anim = CABasicAnimation(keyPath: "transform")
                    anim.fromValue = iconLayer.presentation()?.transform ?? iconLayer.transform
                    anim.toValue = targetTransform
                    anim.duration = WorkspaceHTMLStyle.themeIconRotateDuration
                    anim.timingFunction = WorkspaceHTMLStyle.calm
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    iconLayer.transform = targetTransform
                    CATransaction.commit()
                    iconLayer.add(anim, forKey: "stitch.theme-rotate")
                } else {
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    iconOverlay.layer?.transform = targetTransform
                    CATransaction.commit()
                }
                lastDarkRotationState = isDark
            } else {
                contentTintColor = resolvedTint
            }
            needsDisplay = true
        }
    }
}
