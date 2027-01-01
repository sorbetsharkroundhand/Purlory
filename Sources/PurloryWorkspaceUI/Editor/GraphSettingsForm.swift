import AppKit
import PurloryDocumentEngine
import SwiftUI

struct GraphSettingsView: NSViewRepresentable {
    let graph: MathGraphObservation
    let theme: PurloryTheme
    let contrast: Bool
    let labels: [String]

    func makeNSView(context: Context) -> GraphSettingsForm {
        GraphSettingsForm(graph: graph, theme: theme, contrast: contrast, labels: labels)
    }

    func updateNSView(_ nsView: GraphSettingsForm, context: Context) {}
}

final class GraphSettingsForm: NSView, NSTextFieldDelegate {
    private let graph: MathGraphObservation
    private let grid = NSButton(checkboxWithTitle: "격자 표시", target: nil, action: nil)
    private let warning = NSTextField(wrappingLabelWithString: "")
    private var fields = [[NSTextField]]()
    private var curves: [(color: NSPopUpButton, pattern: NSPopUpButton)] = []

    override var isFlipped: Bool {
        true
    }

    init(graph: MathGraphObservation, theme: PurloryTheme, contrast: Bool, labels: [String]) {
        self.graph = graph
        super.init(frame: .zero)
        guard let session = graph.session else { return }
        session.settingsForm = self
        let draft = GraphSettingsDraft(session)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("그래프 설정")
        setAccessibilityIdentifier("purlory.math.graph.form")
        func label(_ text: String, _ x: Int, _ y: Int, _ width: Int) {
            let label = NSTextField(labelWithString: text)
            label.textColor = theme.ink2
            label.font = PurloryFonts.ui(11, weight: .medium)
            label.frame = NSRect(x: x, y: y, width: width, height: 17)
            addSubview(label)
        }
        let titles = ["최솟값", "최댓값", "현재값"]
        for (column, title) in titles.enumerated() {
            label(title, 36 + column * 90, 4, 84)
        }
        for (index, row) in draft.rows.enumerated() {
            let y = 23 + index * 29
            label(row.name, 9, y + 4, 24)
            var controls: [NSTextField] = []
            for (column, text) in [row.lower, row.upper, row.value].enumerated() {
                guard let text else { continue }
                let field = NSTextField(string: text)
                field.frame = NSRect(x: 36 + column * 90, y: y, width: 84, height: 23)
                field.font = PurloryFonts.mono(11.5)
                field.bezelStyle = .roundedBezel
                field.alignment = .right
                field.delegate = self
                field.setAccessibilityLabel(row.name + " " + titles[column])
                field.setAccessibilityIdentifier("plot.range.\(row.name).\(column)")
                addSubview(field)
                controls.append(field)
            }
            fields.append(controls)
        }
        let top = 25 + draft.rows.count * 29
        label("곡선", 9, top, 48)
        label("선 색상", 62, top, 110)
        label("선 종류", 184, top, 110)
        for (index, name) in labels.enumerated() {
            let y = top + 20 + index * 29
            label(name, 9, y + 4, 48)
            let style = draft.curveStyles[index] ?? .standard(for: index)
            let color = menu(x: 58, y: y, label: "\(name) 선 색상", identifier: "plot.curve.\(index).color")
            for hue in MathCurveStyle.Hue.allCases {
                color.addItem(withTitle: hue.title)
                color.lastItem?.image = Self.sample(ink: hue.ink(theme: theme, contrast: contrast), pattern: .solid)
            }
            color.selectItem(withTitle: style.hue.title)
            let pattern = menu(x: 180, y: y, label: "\(name) 선 종류", identifier: "plot.curve.\(index).pattern")
            for kind in MathCurveStyle.Pattern.allCases {
                pattern.addItem(withTitle: kind.title)
                let sample = Self.sample(ink: .black, pattern: kind)
                sample.isTemplate = true
                pattern.lastItem?.image = sample
            }
            pattern.selectItem(withTitle: style.pattern.title)
            curves.append((color, pattern))
        }
        let y = top + 20 + labels.count * 29
        grid.state = draft.grid ? .on : .off
        grid.frame = NSRect(x: 9, y: y, width: 106, height: 24)
        grid.refusesFirstResponder = true
        addSubview(grid)
        for (i, title) in ["취소", "적용"].enumerated() {
            let button = NSButton(title: title, target: self, action: i == 0 ? #selector(cancel) : #selector(confirm))
            button.frame = NSRect(x: 154 + i * 74, y: y - 2, width: 74, height: 28)
            button.refusesFirstResponder = true
            addSubview(button)
        }
        warning.frame = NSRect(x: 10, y: y + 27, width: 290, height: 36)
        warning.font = PurloryFonts.ui(11)
        warning.textColor = theme.ink
        addSubview(warning)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("Graph settings require a live preview")
    }

    private func menu(x: Int, y: Int, label: String, identifier: String) -> NSPopUpButton {
        let button = CurveMenu(frame: NSRect(x: x, y: y, width: 118, height: 24), pullsDown: false)
        button.refusesFirstResponder = true
        button.controlSize = .small
        button.font = PurloryFonts.ui(11)
        button.imagePosition = .imageLeading
        button.setAccessibilityLabel(label)
        button.setAccessibilityIdentifier(identifier)
        addSubview(button)
        return button
    }

    private static func sample(ink: NSColor, pattern: MathCurveStyle.Pattern) -> NSImage {
        NSImage(size: NSSize(width: 32, height: 12), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setStrokeColor(ink.cgColor)
            context.setLineWidth(2.5)
            context.setLineCap(.round)
            context.setLineDash(phase: 0, lengths: pattern.dash)
            context.move(to: CGPoint(x: 2, y: rect.midY))
            context.addLine(to: CGPoint(x: rect.width - 2, y: rect.midY))
            context.strokePath()
            return true
        }
    }

    func focusFirstField() {
        guard let first = fields.first?.first else { return }
        window?.makeFirstResponder(first)
    }

    private func moveFocus(after control: NSControl, backwards: Bool) {
        let inputs: [NSControl] = fields.flatMap { $0 } + curves.flatMap { [$0.color, $0.pattern] }
        guard let index = inputs.firstIndex(where: { $0 === control }) else { return }
        let next = inputs[(index + (backwards ? -1 : 1) + inputs.count) % inputs.count]
        next.refusesFirstResponder = false
        next.scrollToVisible(next.bounds)
        window?.makeFirstResponder(next)
    }

    private final class CurveMenu: NSPopUpButton {
        override var acceptsFirstResponder: Bool {
            !refusesFirstResponder
        }

        override func resignFirstResponder() -> Bool {
            let resigned = super.resignFirstResponder()
            if resigned { (superview as? GraphSettingsForm)?.graph.session?.controlResigned(self) }
            return resigned
        }

        override func keyDown(with event: NSEvent) {
            guard let form = superview as? GraphSettingsForm else { return }
            switch event.keyCode {
            case 48: form.moveFocus(after: self, backwards: event.modifierFlags.contains(.shift))
            case 53: form.cancel()
            case 36, 76: form.confirm()
            default: super.keyDown(with: event)
            }
        }
    }

    @objc private func cancel() {
        graph.session?.showSettings(false)
    }

    @objc private func confirm() {
        _ = apply()
    }

    func apply() -> Bool {
        guard let session = graph.session, session.settingsForm === self,
              (window?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
        var draft = GraphSettingsDraft(session)
        guard draft.rows.count == fields.count else { return false }
        for (i, row) in fields.enumerated() {
            func input(_ field: NSTextField) -> String {
                field.currentEditor()?.string ?? field.stringValue
            }
            draft.rows[i].lower = input(row[0])
            draft.rows[i].upper = input(row[1])
            if row.count == 3 { draft.rows[i].value = input(row[2]) }
        }
        guard curves.count == session.program?.rows.count else { return false }
        for (index, pair) in curves.enumerated() {
            let hues = MathCurveStyle.Hue.allCases
            let patterns = MathCurveStyle.Pattern.allCases
            let color = pair.color.indexOfSelectedItem, pattern = pair.pattern.indexOfSelectedItem
            guard hues.indices.contains(color), patterns.indices.contains(pattern) else { return false }
            let style = MathCurveStyle(hue: hues[color], pattern: patterns[pattern])
            if style != (draft.curveStyles[index] ?? .standard(for: index)) {
                draft.curveStyles[index] = style == .standard(for: index) ? nil : style
            }
        }
        draft.grid = grid.state == .on
        do {
            return try session.applySettings(draft.validated())
        } catch {
            warning.stringValue = error.localizedDescription
            NSAccessibility.post(element: warning, notification: .valueChanged)
            return false
        }
    }

    func controlTextDidChange(_ notification: Notification) {
        warning.stringValue = ""
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        switch selector {
        case #selector(cancelOperation(_:)): cancel()
        case #selector(insertNewline(_:)): confirm()
        case #selector(insertTab(_:)), #selector(insertBacktab(_:)):
            moveFocus(after: control, backwards: selector == #selector(insertBacktab(_:)))
        default: return false
        }
        return true
    }
}
