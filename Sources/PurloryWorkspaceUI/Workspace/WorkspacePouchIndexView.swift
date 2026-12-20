import AppKit

final class WorkspacePouchIndexView: NSView {
    private struct RenderedConfiguration: Equatable {
        let theme: PurloryTheme
        let reduceTransparency: Bool
        let increaseContrast: Bool
        let controllerID: ObjectIdentifier?
        let actions: [WorkspacePouchAction.Snapshot]
    }

    weak var controller: WorkspacePouchIndexController?
    private let grip = WorkspacePouchIndexGrip(frame: .zero)
    private let scroll = NSScrollView()
    private let list = FlippedList()
    private let material = WorkspaceLiquidGlass.Surface()
    private let silhouette = CAShapeLayer()
    private let contour = CAShapeLayer()
    private var buttons: [WorkspaceHTMLButton] = []
    private var actions: [WorkspacePouchAction] = []
    private var geometry: WorkspacePouchIndexGeometry?
    private var theme = PurloryTheme.light
    private var progress: CGFloat = 0
    private var reduceTransparency = false
    private var increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    private var railHovered = false
    private var materialTheme: PurloryTheme?
    private var materialOpaque: Bool?
    private var renderedConfiguration: RenderedConfiguration?
    private var renderedExpanded: Bool?
    private var renderedBoundsSize: CGSize?
    private var lastPathGeometry: WorkspacePouchIndexGeometry?
    private var lastPathBounds: CGRect?
    private var lastPathProgress: CGFloat?
    private var lastPathSeparators: [Bool] = []
    override var isFlipped: Bool {
        true
    }

    override var mouseDownCanMoveWindow: Bool {
        false
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.mask = silhouette
        contour.fillColor = nil
        contour.lineWidth = 0.5
        contour.zPosition = 1
        layer?.addSublayer(contour)
        material.setAccessibilityIdentifier("purlory.workspace.pouch.index.material")
        addSubview(material)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityIdentifier("purlory.workspace.pouch.index")
        setAccessibilityLabel("주머니")
        grip.target = self
        grip.action = #selector(toggle)
        grip.image = WorkspaceIcons.image("line.3.horizontal", size: 15)
        grip.setAccessibilityIdentifier("purlory.writer-tools.compatibility")
        grip.setAccessibilityLabel("주머니 열기")
        grip.toolTip = "주머니 열기 · 드래그하여 펼치기"
        grip.refresh()
        addSubview(grip)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.documentView = list
        addSubview(scroll)
    }

    required init?(coder: NSCoder) {
        nil
    }

    @discardableResult
    func configure(
        theme: PurloryTheme,
        actions: [WorkspacePouchAction],
        reduceTransparency: Bool = false,
        increaseContrast: Bool = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    ) -> Bool {
        self.actions = actions
        let snapshots = actions.map(\.snapshot)
        let controllerID = controller.map(ObjectIdentifier.init)
        let nextConfig = RenderedConfiguration(
            theme: theme,
            reduceTransparency: reduceTransparency,
            increaseContrast: increaseContrast,
            controllerID: controllerID,
            actions: snapshots
        )
        if renderedConfiguration == nextConfig {
            return false
        }

        let previous = renderedConfiguration
        let themeChanged = previous?.theme != theme
        let contrastChanged = previous?.increaseContrast != increaseContrast
        let styleChanged = themeChanged || contrastChanged
        let chromeChanged = styleChanged
            || previous?.controllerID != controllerID
            || previous?.reduceTransparency != reduceTransparency
        self.reduceTransparency = reduceTransparency
        self.increaseContrast = increaseContrast
        self.theme = theme
        var layoutChanged = themeChanged
        var visualsChanged = chromeChanged
        if chromeChanged {
            grip.theme = theme
            grip.index = controller
            grip.increaseContrast = increaseContrast
            grip.expanded = renderedExpanded ?? false
            grip.railHovered = railHovered || (geometry?.slide ?? 0) > 0.01
            grip.refresh()
            contour.strokeColor = WorkspacePouchStyle.border(theme, increaseContrast: increaseContrast).cgColor
            updateMaterial()
        }
        if buttons.count != actions.count {
            while buttons.count > actions.count {
                buttons.removeLast().removeFromSuperview()
            }
            while buttons.count < actions.count {
                let button = WorkspacePouchIndexButton(frame: .zero)
                button.target = self
                button.action = #selector(invoke(_:))
                button.radius = 12
                list.addSubview(button)
                buttons.append(button)
            }
            layoutChanged = true
            visualsChanged = true
        }
        let previousActions = previous?.actions ?? []
        for (i, action) in actions.enumerated() {
            let button = buttons[i]
            let snapshot = snapshots[i]
            let previousAction = i < previousActions.count ? previousActions[i] : nil
            button.tag = i
            if previousAction == nil || styleChanged || previousAction?.id != snapshot.id || previousAction?
                .label != snapshot.label || previousAction?.symbol != snapshot.symbol {
                if previousAction == nil || styleChanged { button.theme = theme }
                if previousAction?.symbol != snapshot.symbol {
                    button.image = WorkspaceIcons.image(action.symbol, size: 20)?
                        .withSymbolConfiguration(.init(pointSize: 18, weight: .regular))
                }
                if previousAction?.id != snapshot.id {
                    button.setAccessibilityIdentifier(action.id)
                }
                if previousAction?.label != snapshot.label {
                    button.setAccessibilityLabel(action.label)
                    button.toolTip = action.label
                }
                visualsChanged = true
            }
            if previousAction == nil || previousAction?.showsLeadingSeparator != snapshot.showsLeadingSeparator {
                layoutChanged = true
                visualsChanged = true
            }
            if previousAction == nil || styleChanged || previousAction?.enabled != snapshot.enabled || previousAction?
                .selected != snapshot.selected {
                button.isEnabled = snapshot.enabled
                button.selected = snapshot.selected
                button.setAccessibilityValue(NSNumber(value: snapshot.selected))
                button.refresh()
                visualsChanged = true
            }
        }
        renderedConfiguration = nextConfig
        if layoutChanged { needsLayout = true }
        if visualsChanged { needsDisplay = true }
        return layoutChanged || visualsChanged
    }

    func matches(geometry: WorkspacePouchIndexGeometry, progress: CGFloat, expanded: Bool) -> Bool {
        self.geometry == geometry
            && self.progress == progress
            && renderedExpanded == expanded
            && renderedBoundsSize == bounds.size
    }

    func update(geometry: WorkspacePouchIndexGeometry, progress: CGFloat, expanded: Bool) {
        guard !matches(geometry: geometry, progress: progress, expanded: expanded) else { return }
        let expandedChanged = renderedExpanded != expanded
        let wasHovered = (self.geometry?.slide ?? 0) > 0.01
        let isHovered = railHovered || geometry.slide > 0.01
        self.geometry = geometry
        self.progress = progress
        renderedExpanded = expanded
        renderedBoundsSize = bounds.size
        updateMaterial()
        if expandedChanged {
            grip.setAccessibilityLabel(expanded ? "주머니 접기" : "주머니 열기")
            grip.toolTip = expanded ? "주머니 접기 · Esc" : "주머니 열기 · 드래그하여 펼치기"
            grip.setAccessibilityValue(NSNumber(value: expanded))
        }
        if expandedChanged || wasHovered != isHovered {
            grip.expanded = expanded
            grip.railHovered = isHovered
            grip.refresh()
        }
        scroll.isHidden = progress < 0.8
        scroll.alphaValue = min(1, max(0, (progress - 0.8) / 0.2))
        needsLayout = true
        needsDisplay = true
        layoutSubtreeIfNeeded()
    }

    override func layout() {
        super.layout()
        guard let geometry else { return }
        let separators = actions.map(\.showsLeadingSeparator)
        var buttonOriginsY: [CGFloat] = []
        buttonOriginsY.reserveCapacity(buttons.count)
        var separatorYPositions: [CGFloat] = []
        var cursorY: CGFloat = 0
        for i in buttons.indices {
            if i < separators.count, separators[i] {
                separatorYPositions.append(72 + cursorY + 2)
                cursorY += 12
            }
            buttonOriginsY.append(cursorY)
            cursorY += 52
        }
        if lastPathGeometry != geometry || lastPathBounds != bounds || lastPathProgress != progress ||
            lastPathSeparators != separators {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            material.frame = geometry.materialFrame
            material.layoutSubtreeIfNeeded()
            silhouette.frame = bounds
            silhouette.path = geometry.path.cgPath
            let edge = geometry.outerEdge
            if progress > 0.98 {
                for separatorY in separatorYPositions {
                    edge.move(to: CGPoint(x: geometry.controlsMidX - 10, y: separatorY))
                    edge.line(to: CGPoint(x: geometry.controlsMidX + 10, y: separatorY))
                }
            }
            contour.frame = bounds
            contour.path = edge.cgPath
            CATransaction.commit()
            lastPathGeometry = geometry
            lastPathBounds = bounds
            lastPathProgress = progress
            lastPathSeparators = separators
        }
        let center = geometry.controlsMidX
        let gripWidth = min(44, geometry.exposedWidth)
        grip.frame = CGRect(x: center - gripWidth / 2, y: 8, width: gripWidth, height: 44)
        let listHeight = max(0, cursorY - 8) + 12
        list.frame = CGRect(x: 0, y: 0, width: 44, height: listHeight)
        scroll.frame = CGRect(x: center - 22, y: 72, width: 44, height: max(44, geometry.height - geometry.tail - 80))
        for (i, button) in buttons.enumerated() {
            button.frame = CGRect(x: 0, y: buttonOriginsY[i], width: 44, height: 44)
        }
    }

    private func updateMaterial() {
        // An inward rail covers manuscript pixels. Use the shared opaque
        // fallback there instead of stacking glass over paper or window glass.
        let opaque = reduceTransparency || geometry?.opensInward == true
        guard materialTheme != theme || materialOpaque != opaque else { return }
        materialTheme = theme
        materialOpaque = opaque
        material.configure(theme: theme, opaque: opaque)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateContourScale()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateContourScale()
        for button in buttons {
            button.refresh()
        }
    }

    private func updateContourScale() {
        let scale = max(1, window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2)
        contour.lineWidth = 1 / scale
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard geometry?.path.contains(local) == true else { return nil }
        return super.hitTest(point)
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
        railHovered = true
        grip.railHovered = true
        grip.refresh()
        controller?.setHovered(true)
    }

    override func mouseExited(with event: NSEvent) {
        railHovered = false
        grip.railHovered = false
        grip.refresh()
        controller?.setHovered(false)
    }

    @objc private func toggle() {
        controller?.toggle()
    }

    @objc private func invoke(_ sender: NSButton) {
        guard actions.indices.contains(sender.tag), actions[sender.tag].enabled() else { return }
        actions[sender.tag].perform()
    }
}

private final class FlippedList: NSView { override var isFlipped: Bool {
    true
} }

private final class WorkspacePouchIndexButton: WorkspaceHTMLButton {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refresh()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        refresh()
    }

    override func refresh() {
        imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        let scale = max(1, window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2)
        layer?.cornerRadius = radius
        layer?.borderWidth = selected ? (1 / scale) : 0
        layer?.borderColor = selected ? theme.glassSelectedBorder.cgColor : nil

        let fill: NSColor = if isEnabled, isHighlighted {
            theme.ink.withAlphaComponent(0.12)
        } else if selected {
            theme.glassSelectedFill
        } else if hovered {
            theme.ink.withAlphaComponent(theme.isDark ? 0.08 : 0.06)
        } else {
            .clear
        }
        layer?.backgroundColor = fill.cgColor

        if selected {
            contentTintColor = theme.blue
        } else if hovered {
            contentTintColor = theme.glassIconHover
        } else if !isEnabled {
            contentTintColor = theme.glassIconIdle.withAlphaComponent(0.45)
        } else {
            contentTintColor = theme.glassIconIdle
        }
        needsDisplay = true
    }
}

private final class WorkspacePouchIndexGrip: WorkspaceHTMLButton {
    weak var index: WorkspacePouchIndexController?
    var expanded = false
    var railHovered = false
    var increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast

    override func refresh() {
        super.refresh()
        // Lateral motion is the hover affordance; do not add a clipped capsule.
        layer?.backgroundColor = NSColor.clear.cgColor
        let isHovered = hovered || railHovered
        contentTintColor = isHovered ? theme.glassIconHover : theme.glassIconIdle
        alphaValue = (expanded || isHovered || increaseContrast) ? 1.0 : 0.60
    }

    override func mouseDown(with event: NSEvent) {
        index?.beginDrag(at: screenX(event))
    }

    override func mouseDragged(with event: NSEvent) {
        index?.updateDrag(to: screenX(event))
    }

    override func mouseUp(with event: NSEvent) {
        index?.endDrag(at: screenX(event))
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    private func screenX(_ event: NSEvent) -> CGFloat {
        window?.convertPoint(toScreen: event.locationInWindow).x ?? event.locationInWindow.x
    }
}
