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
    private let grid = SettingsButton(checkboxWithTitle: "격자 표시", target: nil, action: nil)
    private let warning = NSTextField(wrappingLabelWithString: "")
    private var fields = [[NSTextField]]()
    private var tools: [NSControl] = []
    private var readTools: [(inout EngineeringOptions) throws -> Void] = []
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
        let start = 25 + draft.rows.count * 29
        installTools(at: start, options: draft.options, kind: session.program?.kind, theme: theme)
        let top = start + Self.extraRows(session.program?.kind) * 29
        label("곡선", 9, top, 48)
        label("선 색상", 62, top, 110)
        label("선 종류", 184, top, 110)
        for (index, name) in labels.enumerated() {
            let y = top + 20 + index * 29
            label(name, 9, y + 4, 48)
            let style = draft.curveStyles[index] ?? .standard(for: index, kind: draft.options.kind)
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
            let button = SettingsButton(
                title: title,
                target: self,
                action: i == 0 ? #selector(cancel) : #selector(confirm)
            )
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
        let inputs: [NSControl] = fields.flatMap { $0 } + tools + curves.flatMap { [$0.color, $0.pattern] }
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
        guard let program = session.program, curves.count <= program.rows.count else { return false }
        for (index, pair) in curves.enumerated() {
            let hues = MathCurveStyle.Hue.allCases
            let patterns = MathCurveStyle.Pattern.allCases
            let color = pair.color.indexOfSelectedItem, pattern = pair.pattern.indexOfSelectedItem
            guard hues.indices.contains(color), patterns.indices.contains(pattern) else { return false }
            let style = MathCurveStyle(hue: hues[color], pattern: patterns[pattern])
            if style != (draft.curveStyles[index] ?? .standard(for: index, kind: draft.options.kind)) {
                draft.curveStyles[index] = style == .standard(for: index, kind: draft.options.kind) ? nil : style
            }
        }
        draft.grid = grid.state == .on
        do {
            for read in readTools {
                try read(&draft.options)
            }
            if draft.options.analysis == .intersections, program.rows.count < 2 {
                throw GraphSettingsDraft.Invalid("교점은 함수가 두 개 이상일 때 찾을 수 있습니다.")
            }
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

extension GraphSettingsForm {
    static func extraRows(_ kind: MathGraphKind?) -> Int {
        switch kind {
        case .cartesian: 4
        case .surface: 4
        case .matrix, .vector: 1
        case .parametric, .polar, .complex: 2
        default: 0
        }
    }

    private func installTools(at start: Int, options: EngineeringOptions, kind: MathGraphKind?, theme: PurloryTheme) {
        func label(_ title: String, _ row: Int) {
            let titleField = NSTextField(labelWithString: title)
            titleField.textColor = theme.ink2
            titleField.font = PurloryFonts.ui(11, weight: .medium)
            titleField.frame = NSRect(x: 9, y: start + row * 29 + 4, width: 111, height: 18)
            addSubview(titleField)
        }
        func input(_ title: String, _ id: String, _ row: Int, _ column: Int, _ value: Double,
                   _ set: @escaping (inout EngineeringOptions, Double) -> Void) {
            let field = NSTextField(string: String(value))
            field.frame = NSRect(x: 122 + column * 90, y: start + row * 29, width: 84, height: 23)
            field.font = PurloryFonts.mono(11.5)
            field.bezelStyle = .roundedBezel
            field.alignment = .right
            field.delegate = self
            field.setAccessibilityIdentifier("plot." + id)
            field.setAccessibilityLabel(title)
            field.toolTip = title
            addSubview(field)
            tools.append(field)
            readTools.append { options in
                guard let value = MathPlotSettings.scalar(field.currentEditor()?.string ?? field.stringValue) else {
                    throw GraphSettingsDraft.Invalid(title + "에 숫자를 입력하세요.")
                }
                set(&options, value)
            }
        }
        func choice(_ title: String, _ id: String, _ row: Int, _ items: [String], _ selected: Int,
                    _ set: @escaping (inout EngineeringOptions, Int) -> Void) {
            label(title, row)
            let popup = menu(x: 120, y: start + row * 29, label: title, identifier: "plot." + id)
            popup.frame.size.width = 178
            popup.addItems(withTitles: items)
            popup.selectItem(at: selected)
            tools.append(popup)
            readTools.append { options in
                guard items.indices.contains(popup.indexOfSelectedItem) else { return }
                set(&options, popup.indexOfSelectedItem)
            }
        }
        switch kind {
        case .cartesian:
            choice("축 눈금", "scale", 0, ["선형", "x 로그", "y 로그", "양쪽 로그"],
                   (options.logX ? 1 : 0) + (options.logY ? 2 : 0)) { o, i in
                o.logX = i == 1 || i == 3
                o.logY = i >= 2
            }
            let modes = PlotAnalysis.allCases
            choice("함수 분석", "analysis", 1, ["없음", "미분", "정적분", "극값", "교점", "좌표 추적"],
                   modes.firstIndex(of: options.analysis) ?? 0) { $0.analysis = modes[$1] }
            label("적분 시작 · 끝", 2)
            input("적분 시작", "lower", 2, 0, options.lower) { $0.lower = $1 }
            input("적분 끝", "upper", 2, 1, options.upper) { $0.upper = $1 }
            label("미분 · 추적 x", 3)
            input("관찰할 x", "probe", 3, 0, options.probe) { $0.probe = $1 }
        case .polar, .parametric, .complex:
            label(kind == .polar ? "각도 범위 (rad)" : "t 범위", 0)
            input("시작", "domain.min", 0, 0, options.domain.lower) {
                $0.domain = .init(lower: $1, upper: $0.domain.upper)
            }
            input("끝", "domain.max", 0, 1, options.domain.upper) { $0.domain = .init(lower: $0.domain.lower, upper: $1)
            }
            label(kind == .polar ? "관찰 각도 (rad)" : "관찰 t", 1)
            input("관찰 위치", "probe", 1, 0, options.probe) { $0.probe = $1 }
        case .surface:
            label("z 범위", 0)
            input("z 최솟값", "z.min", 0, 0, options.zSpan.lower) { $0.zSpan = .init(lower: $1, upper: $0.zSpan.upper) }
            input("z 최댓값", "z.max", 0, 1, options.zSpan.upper) { $0.zSpan = .init(lower: $0.zSpan.lower, upper: $1) }
            label("방위각 · 고도 (°)", 1)
            input("방위각 ±360°", "camera.yaw", 1, 0, options.yaw) { $0.yaw = $1 }
            input("고도 ±85°", "camera.pitch", 1, 1, options.pitch) { $0.pitch = $1 }
            label("배율 (0.25–8)", 2)
            input("배율", "camera.zoom", 2, 0, options.zoom) { $0.zoom = $1 }
            fallthrough
        case .vector:
            let row = kind == .surface ? 3 : 0
            label("관찰 x · y", row)
            input("관찰할 x", "point.x", row, 0, options.point?.x ?? 0) { $0.point = .init(x: $1, y: $0.point?.y ?? 0) }
            input("관찰할 y", "point.y", row, 1, options.point?.y ?? 0) { $0.point = .init(x: $0.point?.x ?? 0, y: $1) }
        case .matrix:
            label("변환 비율 (0–1)", 0)
            input("변환 비율", "progress", 0, 0, options.progress) { $0.progress = $1 }
        default: break
        }
    }
}

/// Explicitly opt in to native mouse tracking inside the SwiftUI scroll host.
/// A plain NSButton passes hit testing here but misses window-dispatched clicks.
/// Let AppKit handle release outside, tracking and checkbox state exactly once.
private final class SettingsButton: NSButton {
    override func mouseDown(with event: NSEvent) {
        guard isEnabled, (window?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return }
        super.mouseDown(with: event)
    }
}
