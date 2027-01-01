import AppKit
import PurloryDocumentEngine
import SwiftUI

struct GraphSettingsView: NSViewRepresentable {
    let graph: MathGraphObservation
    let theme: PurloryTheme

    func makeNSView(context: Context) -> GraphSettingsForm {
        GraphSettingsForm(graph: graph, theme: theme)
    }

    func updateNSView(_ nsView: GraphSettingsForm, context: Context) {}
}

final class GraphSettingsForm: NSView, NSTextFieldDelegate {
    private let graph: MathGraphObservation
    private let grid = NSButton(checkboxWithTitle: "격자 표시", target: nil, action: nil)
    private let warning = NSTextField(wrappingLabelWithString: "")
    private var fields = [[NSTextField]]()

    override var isFlipped: Bool {
        true
    }

    init(graph: MathGraphObservation, theme: PurloryTheme) {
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
        let y = 25 + draft.rows.count * 29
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
            let inputs = fields.flatMap { $0 }
            guard let index = inputs.firstIndex(where: { $0 === control }) else { return false }
            let delta = selector == #selector(insertTab(_:)) ? 1 : -1
            let next = inputs[(index + delta + inputs.count) % inputs.count]
            next.scrollToVisible(next.bounds)
            window?.makeFirstResponder(next)
        default: return false
        }
        return true
    }
}
