import AppKit
import PurloryDocumentEngine
import SwiftUI

/// SwiftUI can omit its native representables from the hosting view's AX children.
/// Keep one group with the same reading order as keyboard navigation.
final class MathPreviewHost: NSHostingView<MathPreviewView> {
    /// Resolve identifiers after SwiftUI lays out the controls. Nested AX queries
    /// during AXChildren can make AppKit report the entire attribute as unsupported.
    private var orderedElements: [NSView] = []

    override func layout() {
        super.layout()
        orderedElements = graphElements
    }

    /// SwiftUI places zoom buttons above the axes and can scroll controls out
    /// of sight. Follow the actual hit view rather than the AX reading order.
    func graphCursor(at locationInWindow: NSPoint) -> NSCursor? {
        guard let superview, !isHiddenOrHasHiddenAncestor,
              bounds.intersection(visibleRect).contains(convert(locationInWindow, from: nil)) else { return nil }
        var hit = hitTest(superview.convert(locationInWindow, from: nil))
        while let view = hit, view !== self {
            if let control = view as? GraphControl.View { return control.graphCursor }
            if let button = view as? NSButton { return button.isEnabled ? .pointingHand : .arrow }
            if let field = view as? NSTextField {
                return field.isEnabled && field.isEditable && !field.refusesFirstResponder ? .iBeam : .arrow
            }
            if view is NSTextView { return .iBeam }
            hit = view.superview
        }
        return .arrow
    }

    override func cursorUpdate(with event: NSEvent) {
        if let cursor = graphCursor(at: event.locationInWindow) { cursor.set() }
        else { super.cursorUpdate(with: event) }
    }

    override func accessibilityChildren() -> [Any]? {
        orderedElements.isEmpty ? super.accessibilityChildren() : orderedElements
    }

    override func accessibilityChildrenInNavigationOrder() -> [NSAccessibilityElementProtocol]? {
        orderedElements.isEmpty ? super.accessibilityChildrenInNavigationOrder() : orderedElements
    }

    override func accessibilityHelp() -> String? {
        rootView.explanation ?? rootView.message ?? super.accessibilityHelp()
    }
}

private extension NSHostingView where Content == MathPreviewView {
    var graphElements: [NSView] {
        func elements(in view: NSView) -> [NSView] {
            guard !view.isHidden else { return [] }
            if view.accessibilityIdentifier().hasPrefix("purlory.math.graph.") { return [view] }
            return view.subviews.flatMap(elements)
        }
        // Scrolling the parameter rows can move their projected frames above the axes.
        // Keep the same order as the preview, including first-occurrence parameter order.
        var order = ["toggle", "reset", "settings", "save", "unpin", "equation", "reason", "form"]
        order += rootView.labels.indices.map { "legend.\($0)" }
        order += ["axes", "zoomOut", "zoomIn", "fit"]
        for parameter in rootView.graph.session?.parameterSettings ?? [] {
            order += ["slider.\(parameter.name)", "value.\(parameter.name)"]
        }
        let views = Dictionary(grouping: subviews.flatMap(elements)) { $0.accessibilityIdentifier() }
        return order.compactMap { views["purlory.math.graph." + $0]?.first }
    }
}

/// The graph is a keyboard island only after explicit entry. Tab never edits
/// the equation, and its field editor belongs to this same preview host.
extension MathGraphSession {
    func focusControl(after previous: NSControl? = nil, backwards: Bool = false) {
        guard let editor, !editor.hasMarkedText(), let window = editor.window,
              let host = editor.mediaState.mathPreviewHost, host.superview === editor else { return }
        host.layoutSubtreeIfNeeded()
        let visible = host.graphElements.compactMap { $0 as? NSControl }.filter {
            $0.isEnabled && ($0 is GraphControl.View || $0 is GraphValueField.Field)
        }
        let index = previous.flatMap { visible.firstIndex(of: $0) }.map { $0 + (backwards ? -1 : 1) } ?? 0
        guard visible.indices.contains(index) else {
            window.makeFirstResponder(editor)
            return
        }
        let control = visible[index]
        control.refusesFirstResponder = false
        control.scrollToVisible(control.bounds)
        window.makeFirstResponder(control)
    }

    func controlResigned(_ control: NSControl) {
        // Changing refusesFirstResponder during resignation makes AppKit resign
        // the same control recursively. Wait for the new responder to be installed.
        DispatchQueue.main.async { [weak editor, weak control] in
            if let control, control.window?.firstResponder !== control, control.currentEditor() == nil {
                control.refusesFirstResponder = true
            }
            guard let editor, !editor.ownsMathFocus else { return }
            editor.refreshRenderedBlocks()
            editor.refreshActiveLineHighlight()
        }
    }

    func step(_ parameter: MathParameterSetting, direction: Double) {
        let range = parameter.range
        let increment = min(0.05, (range.upper - range.lower) / 100)
        let current = values[parameter.name] ?? parameter.value
        setParameter(parameter.name, value: min(range.upper, max(range.lower, current + increment * direction)),
                     quality: .settled)
    }
}

struct GraphControl: NSViewRepresentable {
    enum Kind: Equatable {
        case settings, save, update, saved, unpin
        case toggle, reset, zoomOut, zoomIn, fit, slider(MathParameterSetting)
        case axes(x: MathAxisSpan, y: MathAxisSpan)

        var isAxes: Bool {
            if case .axes = self { return true }
            return false
        }

        var info: (id: String, label: String, title: String) {
            switch self {
            case .toggle: ("toggle", "그래프", "그래프")
            case .settings: ("settings", "그래프 설정", "설정")
            case .save: ("save", "그래프 저장", "저장")
            case .update: ("save", "그래프 갱신", "갱신")
            case .saved: ("save", "저장됨", "저장됨")
            case .unpin: ("unpin", "그래프 고정 해제", "고정 해제")
            case .reset: ("reset", "초기화", "초기화")
            case .axes: ("axes", "좌표축", "")
            case .zoomOut: ("zoomOut", "축소", "−")
            case .zoomIn: ("zoomIn", "확대", "+")
            case .fit: ("fit", "맞춤", "맞춤")
            case .slider(let setting): ("slider." + setting.name, "매개변수 " + setting.name, "")
            }
        }
    }

    let graph: MathGraphObservation
    let theme: PurloryTheme
    let kind: Kind
    var selected = false
    var value: Double = 0
    var contrast = false

    func makeNSView(context: Context) -> View {
        let view = View(frame: .zero)
        view.wantsLayer = true
        view.refusesFirstResponder = true
        view.setAccessibilityElement(true)
        return view
    }

    func updateNSView(_ view: View, context: Context) {
        view.model = self
        view.isEnabled = kind != .saved
        view.setAccessibilityEnabled(view.isEnabled)
        view.setAccessibilityIdentifier("purlory.math.graph." + kind.info.id)
        view.setAccessibilityLabel(kind.info.label)
        switch kind {
        case .slider(let setting):
            view.setAccessibilityRole(.slider)
            view.setAccessibilityValue(value)
            view.setAccessibilityMinValue(setting.range.lower)
            view.setAccessibilityMaxValue(setting.range.upper)
        case .axes(let x, let y):
            view.setAccessibilityRole(.group)
            let session = graph.session
            let x = x.linear(session?.scene != nil && session?.options.logX == true)
            let y = y.linear(session?.scene != nil && session?.options.logY == true)
            let axes = String(format: "x %g … %g, y %g … %g", x.lower, x.upper, y.lower, y.upper)
            let summary = session?.scene?.summary ?? ""
            view.setAccessibilityValue(summary.isEmpty ? axes : axes + " · " + summary)
            if graph.session?.program?.kind == .surface {
                view.setAccessibilityHelp("드래그 또는 화살표로 회전, + 또는 − 키로 확대 및 축소")
                view.setAccessibilityValue(graph.session?.scene?.summary ?? "3차원 곡면")
            } else {
                view.setAccessibilityHelp("화살표로 이동, + 또는 − 키로 확대 및 축소")
            }
        case .toggle:
            let help = "그래프 탐색 (⌥⌘G) · Tab으로 이동, Esc로 원문 복귀"
            view.setAccessibilityHelp(help)
            view.toolTip = help
            view.setAccessibilityRole(.button)
            view.setAccessibilityExpanded(selected)
        default:
            view.setAccessibilityRole(.button)
        }
        view.needsDisplay = true
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: View, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    final class View: NSControl {
        var model: GraphControl?
        private var hover = false
        private var previous: NSPoint?

        override var isFlipped: Bool {
            true
        }

        override var mouseDownCanMoveWindow: Bool {
            false
        }

        override var acceptsFirstResponder: Bool {
            !refusesFirstResponder
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(.init(rect: .zero, options: [
                .inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow, .cursorUpdate
            ], owner: self))
        }

        var graphCursor: NSCursor {
            guard isEnabled, let model else { return .arrow }
            guard model.kind.isAxes else { return .pointingHand }
            return previous == nil ? .openHand : .closedHand
        }

        override func cursorUpdate(with event: NSEvent) {
            if let cursor = model?.graph.session?.editor?.graphCursor(at: event.locationInWindow) { cursor.set() }
            else { super.cursorUpdate(with: event) }
        }

        override func mouseEntered(with event: NSEvent) {
            hover = true
            updateAppearance()
        }

        override func mouseExited(with event: NSEvent) {
            hover = false
            updateAppearance()
        }

        private func updateAppearance(pressed: Bool = false) {
            guard let layer, model?.kind.info.title.isEmpty == false else { return }
            let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            let target = WorkspaceHTMLStyle.centeredScaleTransform(
                scale: !reduced && pressed ? WorkspaceHTMLStyle.pressScale : 1, bounds: bounds
            )
            if !reduced {
                let scale = CABasicAnimation(keyPath: "transform")
                scale.fromValue = layer.presentation()?.transform ?? layer.transform
                scale.toValue = target
                scale.duration = WorkspaceHTMLStyle.quickDuration
                scale.timingFunction = WorkspaceHTMLStyle.calm
                layer.add(scale, forKey: "graph.press")
                let transition = CATransition()
                transition.duration = WorkspaceHTMLStyle.quickDuration
                transition.timingFunction = WorkspaceHTMLStyle.calm
                layer.add(transition, forKey: "graph.tint")
            } else {
                layer.removeAllAnimations()
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.transform = target
            CATransaction.commit()
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let model else { return }
            let theme = model.theme
            switch model.kind {
            case .axes: break
            case .slider(let parameter):
                let track = NSRect(x: 0, y: bounds.midY - 2, width: bounds.width, height: 4)
                (model.contrast ? theme.ink3 : theme.sepStrong).setFill()
                NSBezierPath(roundedRect: track, xRadius: 2, yRadius: 2).fill()
                let span = parameter.range
                let position = (model.value - span.lower) / (span.upper - span.lower)
                let rect = NSRect(x: position * (bounds.width - 13), y: bounds.midY - 6.5, width: 13, height: 13)
                NSGraphicsContext.saveGraphicsState()
                let shadow = NSShadow()
                shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
                shadow.shadowOffset = NSSize(width: 0, height: -1)
                shadow.shadowBlurRadius = 3
                shadow.set()
                theme.editorSurface.setFill()
                NSBezierPath(ovalIn: rect).fill()
                NSGraphicsContext.restoreGraphicsState()
                theme.blue.setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: 2, dy: 2)).fill()
            default: drawButton(model)
            }
            if window?.firstResponder === self {
                theme.blue.setStroke()
                let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8)
                ring.lineWidth = 2
                ring.stroke()
            }
        }

        private func drawButton(_ model: GraphControl) {
            let theme = model.theme
            let save = model.kind == .save || model.kind == .update || model.kind == .saved
            let header = save || [.toggle, .reset, .settings, .unpin].contains(model.kind)
            let foreground = save ? theme.blue.accessibleForeground() : model.selected ? theme
                .selectedRowInk : hover ? theme.ink : theme.ink2
            let background = save ? theme.blue : model.selected ? theme
                .activeBg : hover ? (header ? theme.hover : theme.pressSurface) : .clear
            background.setFill()
            let radius: CGFloat = header ? 10 : 7
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
            let font = header ? PurloryFonts.ui(11, weight: model.selected ? .semibold : .medium)
                : model.kind == .fit ? PurloryFonts.ui(10.5) : PurloryFonts.mono(10.5)
            let text = NSAttributedString(
                string: model.kind.info.title,
                attributes: [.font: font, .foregroundColor: foreground]
            )
            let size = text.size()
            var x = (bounds.width - size.width) / 2
            if save {
                x += 8
                let icon = NSBezierPath()
                let l = x - 16
                icon.move(to: CGPoint(x: l + 3, y: 4))
                for point in [(9, 4), (8, 5), (8, 9), (10, 11), (2, 11), (4, 9), (4, 5), (3, 4)] {
                    icon.line(to: CGPoint(x: l + CGFloat(point.0), y: CGFloat(point.1)))
                }
                icon.move(to: CGPoint(x: l + 6, y: 11))
                icon.line(to: CGPoint(x: l + 6, y: 16))
                foreground.setStroke()
                icon.stroke()
            } else if model.kind == .toggle {
                x += 8.5
                let icon = NSBezierPath()
                let origin = x - 17
                icon.move(to: CGPoint(x: origin + 1, y: 13))
                icon.line(to: CGPoint(x: origin + 5, y: 8))
                icon.line(to: CGPoint(x: origin + 8, y: 11))
                icon.line(to: CGPoint(x: origin + 12, y: 5))
                icon.move(to: CGPoint(x: origin + 1, y: 8))
                icon.line(to: CGPoint(x: origin + 5, y: 12))
                icon.line(to: CGPoint(x: origin + 9, y: 8))
                icon.line(to: CGPoint(x: origin + 12, y: 12))
                icon.lineWidth = 1
                foreground.setStroke()
                icon.stroke()
            }
            text.draw(at: CGPoint(x: x, y: (bounds.height - size.height) / 2))
        }

        override func mouseDown(with event: NSEvent) {
            guard isEnabled else { return }
            previous = convert(event.locationInWindow, from: nil)
            updateAppearance(pressed: true)
            drag(event)
        }

        override func mouseDragged(with event: NSEvent) {
            drag(event)
        }

        private func drag(_ event: NSEvent) {
            guard let model, let previous, bounds.width > 13, bounds.height > 0 else { return }
            let point = convert(event.locationInWindow, from: nil)
            switch model.kind {
            case .axes:
                NSCursor.closedHand.set()
                if previous != point {
                    model.graph.session?.pan(dx: (point.x - previous.x) / bounds.width,
                                             dy: (point.y - previous.y) / bounds.height, quality: .moving)
                }
            case .slider(let setting):
                let t = max(0, min(1, (point.x - 6.5) / (bounds.width - 13)))
                let range = setting.range
                model.graph.session?.setParameter(
                    setting.name,
                    value: range.lower + t * (range.upper - range.lower),
                    quality: .moving
                )
            default: break
            }
            self.previous = point
        }

        override func mouseUp(with event: NSEvent) {
            guard let model, previous != nil else { return }
            updateAppearance()
            switch model.kind {
            case .slider, .axes:
                drag(event)
                model.graph.session?.settle()
            default:
                if bounds.contains(convert(event.locationInWindow, from: nil)) { _ = accessibilityPerformPress() }
            }
            previous = nil
            if model.kind.isAxes {
                let editor = model.graph.session?.editor
                let location = event.locationInWindow
                if let cursor = editor?.graphCursor(at: location) { cursor.set() }
                else if let editor, editor.visibleRect.contains(editor.convert(location, from: nil)) {
                    NSCursor.iBeam.set()
                } else { NSCursor.arrow.set() }
            }
        }

        override func magnify(with event: NSEvent) {
            guard let model, model.kind.isAxes, bounds.width > 0, bounds.height > 0 else {
                super.magnify(with: event)
                return
            }
            let p = convert(event.locationInWindow, from: nil)
            let anchor = CGPoint(x: p.x / bounds.width, y: p.y / bounds.height)
            model.graph.session?.zoom(by: 1 + event.magnification, anchor: anchor, quality: .moving)
            if event.phase.isEmpty || event.phase.contains(.ended) || event.phase.contains(.cancelled) {
                model.graph.session?.settle()
            }
        }

        override func scrollWheel(with event: NSEvent) {
            if let editor = model?.graph.session?.editor { editor.scrollWheel(with: event) }
            else { super.scrollWheel(with: event) }
        }

        override func accessibilityPerformPress() -> Bool {
            guard let model, let session = model.graph.session else { return false }
            switch model.kind {
            case .settings: session.showSettings(!session.editingSettings)
            case .save, .update: return session.savePlot()
            case .unpin: return session.unpin()
            case .toggle: session.toggle()
            case .reset: session.reset()
            case .fit: session.fit()
            case .zoomIn: session.zoom(by: 1.25)
            case .zoomOut: session.zoom(by: 0.8)
            default: return false
            }
            return true
        }

        override func accessibilityPerformIncrement() -> Bool {
            step(1)
        }

        override func accessibilityPerformDecrement() -> Bool {
            step(-1)
        }

        private func step(_ direction: Double) -> Bool {
            guard let model, let session = model.graph.session,
                  case .slider(let parameter) = model.kind else { return false }
            session.step(parameter, direction: direction)
            return true
        }

        override func keyDown(with event: NSEvent) {
            guard let model, let graph = model.graph.session else { return }
            switch event.keyCode {
            case 53: window?.makeFirstResponder(graph.editor)
            case 48: graph.focusControl(after: self, backwards: event.modifierFlags.contains(.shift))
            case 36, 49, 76: _ = accessibilityPerformPress()
            case 123 ... 126:
                if model.kind.isAxes {
                    let dx = event.keyCode == 123 ? 0.1 : event.keyCode == 124 ? -0.1 : 0
                    let dy = event.keyCode == 125 ? -0.1 : event.keyCode == 126 ? 0.1 : 0
                    graph.pan(dx: dx, dy: dy)
                } else {
                    _ = step([124, 126].contains(event.keyCode) ? 1 : -1)
                }
            default:
                switch event.charactersIgnoringModifiers {
                case "+", "=": graph.zoom(by: 1.25)
                case "-": graph.zoom(by: 0.8)
                default: super.keyDown(with: event)
                }
            }
        }

        override func becomeFirstResponder() -> Bool {
            needsDisplay = true
            return super.becomeFirstResponder()
        }

        override func resignFirstResponder() -> Bool {
            guard super.resignFirstResponder() else { return false }
            needsDisplay = true
            model?.graph.session?.controlResigned(self)
            return true
        }
    }
}

struct GraphValueField: NSViewRepresentable {
    let graph: MathGraphObservation
    let setting: MathParameterSetting
    let value: Double
    let theme: PurloryTheme

    func makeNSView(context: Context) -> Field {
        let field = Field(frame: .zero)
        field.setAccessibilityElement(true)
        field.setAccessibilityRole(.textField)
        field.isBordered = false
        field.drawsBackground = false
        field.refusesFirstResponder = true
        field.alignment = .right
        field.font = PurloryFonts.mono(11.5, weight: .semibold)
        field.delegate = field
        field.lineBreakMode = .byClipping
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        field.model = self
        field.textColor = theme.ink2
        field.setAccessibilityIdentifier("purlory.math.graph.value." + setting.name)
        field.setAccessibilityLabel("매개변수 " + setting.name + " 값")
        if field.currentEditor() == nil { field.restore() }
    }

    final class Field: NSTextField, NSTextFieldDelegate {
        var model: GraphValueField?
        private var displayedValue = ""

        func restore() {
            guard let model else { return }
            let number = model.graph.session?.values[model.setting.name] ?? model.value
            displayedValue = String(format: "%.2f", number)
            stringValue = displayedValue
            toolTip = String(number)
        }

        override func mouseDown(with event: NSEvent) {
            guard !refusesFirstResponder else { return }
            super.mouseDown(with: event)
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            if let model, stringValue != displayedValue, let number = Double(stringValue), number.isFinite {
                model.graph.session?.setParameter(model.setting.name, value: number, quality: .settled)
            }
            restore()
            model?.graph.session?.controlResigned(self)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard let model, let graph = model.graph.session, !textView.hasMarkedText() else { return false }
            switch selector {
            case #selector(cancelOperation(_:)):
                let window = window
                abortEditing()
                restore()
                window?.makeFirstResponder(graph.editor)
                graph.controlResigned(self)
            case #selector(insertTab(_:)), #selector(insertBacktab(_:)):
                graph.focusControl(after: self, backwards: selector == #selector(insertBacktab(_:)))
            case #selector(moveUp(_:)), #selector(moveDown(_:)):
                graph.step(model.setting, direction: selector == #selector(moveUp(_:)) ? 1 : -1)
                restore()
                textView.string = stringValue
                textView.selectAll(nil)
            case #selector(insertNewline(_:)):
                window?.makeFirstResponder(graph.editor)
            default: return false
            }
            return true
        }
    }
}
