import AppKit
import QuartzCore

enum SpatialResizeAxis: Equatable {
    case column(Int)
    case row(Int, Int)
}

final class SpatialResizeHandle: NSView {
    weak var canvas: SpatialWorkspaceCanvasView?
    var axis: SpatialResizeAxis = .column(0) {
        didSet {
            if oldValue != axis {
                window?.invalidateCursorRects(for: self)
                updateIndicator(animated: false)
            }
        }
    }

    var theme: PurloryTheme = .light {
        didSet {
            if oldValue != theme { updateIndicator(animated: false) }
        }
    }

    var isInteractive = true {
        didSet {
            if oldValue != isInteractive {
                if !isInteractive { hovered = false }
                window?.invalidateCursorRects(for: self)
                updateIndicator(animated: false)
            }
        }
    }

    private var hovered = false
    private var dragging = false
    private var area: NSTrackingArea?
    private let hairline = CALayer()
    private let indicator = CAShapeLayer()
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(hairline)
        layer?.addSublayer(indicator)
        indicator.opacity = 0.22
    }

    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    override var acceptsFirstResponder: Bool {
        isInteractive
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        isInteractive ? super.hitTest(point) : nil
    }

    override func accessibilityPerformIncrement() -> Bool {
        adjust(1)
    }

    override func accessibilityPerformDecrement() -> Bool {
        adjust(-1)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 124 || event.keyCode == 125 { _ = adjust(1) }
        else if event.keyCode == 123 || event.keyCode == 126 { _ = adjust(-1) }
        else { super.keyDown(with: event) }
    }

    private func adjust(_ direction: Double) -> Bool {
        guard isInteractive, let canvas, let model = canvas.model, !model.isDragging else { return false }
        var layout = model.layout
        switch axis {
        case .column(let left):
            guard layout.columns.indices.contains(left + 1) else { return false }
            let rightFixed = layout.columns[left].width == nil && layout.columns[left + 1].width != nil
            let index = rightFixed ? left + 1 : left
            layout.setColumnWidth(
                index,
                width: (layout.columns[index].width ?? canvas.geometry.columns[index].width) + 16 * direction *
                    (rightFixed ? -1 : 1)
            )
        case .row(let column, let row):
            guard canvas.geometry.columns.indices.contains(column) else { return false }
            let height = canvas.geometry.columns[column].height
            layout.resizeRows(column: column, row: row, delta: height * 0.05 * direction, height: height)
        }
        model.setLayout(layout)
        canvas.layoutTiles()
        return true
    }

    override func resetCursorRects() {
        guard isInteractive else { return }
        let cursor: NSCursor = if case .column = axis { .resizeLeftRight } else { .resizeUpDown }
        addCursorRect(bounds, cursor: cursor)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        self.area = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard isInteractive else { return }
        hovered = true
        updateIndicator(animated: true)
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        updateIndicator(animated: true)
    }

    override func layout() {
        super.layout()
        updateIndicator(animated: false)
    }

    private func updateIndicator(animated: Bool) {
        let thickness = SpatialWorkspaceGeometry.dividerThickness
        let hairlineFrame: CGRect
        let rect: CGRect
        let activeHover = (hovered || dragging) && isInteractive
        let pillThickness: CGFloat = 3
        let length: CGFloat = activeHover ? 52 : 36
        let isNavigatorEdge: Bool = {
            guard case .column(let index) = axis,
                  let columns = canvas?.model?.presentationLayout.columns,
                  columns.indices.contains(index) else { return false }
            return columns[index].slots.contains { $0.tile == .navigator }
        }()
        if case .column = axis {
            hairlineFrame = CGRect(x: floor(bounds.midX), y: 0, width: thickness, height: bounds.height)
            rect = CGRect(
                x: bounds.midX - pillThickness / 2,
                y: bounds.midY - length / 2,
                width: pillThickness,
                height: length
            )
        } else {
            hairlineFrame = CGRect(x: 0, y: floor(bounds.midY), width: bounds.width, height: thickness)
            rect = CGRect(
                x: bounds.midX - length / 2,
                y: bounds.midY - pillThickness / 2,
                width: length,
                height: pillThickness
            )
        }
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let path = CGPath(
            roundedRect: rect,
            cornerWidth: pillThickness / 2,
            cornerHeight: pillThickness / 2,
            transform: nil
        )
        let restingOpacity: Float = isInteractive ? (isNavigatorEdge ? 0.0 : 0.22) : 0.0
        let targetOpacity: Float = activeHover ? 0.85 : restingOpacity
        let targetColor = (activeHover ? theme.selectedRowInk : theme.workspaceMuted).cgColor
        if animated, canvas?.reduceMotion != true, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let ease = CAMediaTimingFunction(name: .easeInEaseOut)
            let shape = CABasicAnimation(keyPath: "path")
            shape.fromValue = indicator.presentation()?.path ?? indicator.path
            shape.toValue = path
            shape.duration = 0.14
            shape.timingFunction = ease
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = indicator.presentation()?.opacity ?? indicator.opacity
            fade.toValue = targetOpacity
            fade.duration = 0.14
            fade.timingFunction = ease
            let color = CABasicAnimation(keyPath: "fillColor")
            color.fromValue = indicator.presentation()?.fillColor ?? indicator.fillColor
            color.toValue = targetColor
            color.duration = 0.14
            color.timingFunction = ease
            indicator.add(shape, forKey: "resize.length")
            indicator.add(fade, forKey: "resize.opacity")
            indicator.add(color, forKey: "resize.color")
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hairline.frame = hairlineFrame
        hairline.backgroundColor = (increaseContrast ? theme.sepStrong : .clear).cgColor
        indicator.path = path
        indicator.fillColor = targetColor
        indicator.opacity = targetOpacity
        CATransaction.commit()
    }

    override func mouseDown(with event: NSEvent) {
        guard isInteractive else { return }
        if event.clickCount == 2, case .row(let column, let row) = axis, let model = canvas?.model {
            var layout = model.layout
            layout.equalizeRows(column: column, row: row)
            model.setLayout(layout)
            canvas?.layoutTiles()
            return
        }
        dragging = true
        updateIndicator(animated: true)
        canvas?.beginResize(axis, event: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isInteractive else { return }
        canvas?.continueResize(event)
    }

    override func mouseUp(with event: NSEvent) {
        guard isInteractive else { return }
        dragging = false
        updateIndicator(animated: true)
        canvas?.finishResize()
    }

    override func cancelOperation(_ sender: Any?) {
        dragging = false
        updateIndicator(animated: true)
        canvas?.cancelInteraction()
    }
}
