import PurloryDocumentEngine
import SwiftUI

/// The editor measures this shell only when its content or width changes. The
/// canvas and parameter rows observe the live session independently.
struct MathPreviewView: View {
    let theme: PurloryTheme
    let image: NSImage?
    let message: String?
    let isError: Bool
    var maxWidth: CGFloat
    let equation: String
    let graph: MathGraphObservation
    let increaseContrast: Bool
    var expanded = false
    var explanation: String?
    var labels: [String] = []
    var curveStyles: [Int: MathCurveStyle] = [:]
    var hasDiagnostic = false
    var pinned = false
    var configuring = false

    mutating func refreshGraph() {
        let session = graph.session
        let rows = session?.program?.rows ?? []
        let multipleY = rows.filter { $0.label == "y" }.count > 1
        var yIndex = 0
        labels = rows.map { row in
            guard row.label == "y" else { return "\(row.label)(x)" }
            yIndex += 1
            return multipleY ? "y\(yIndex)" : "y"
        }
        switch session?.program?.kind {
        case .surface: labels = ["z(x,y)"]
        case .vector: labels = ["F(x,y)"]
        case .matrix: labels = ["e₁", "e₂", "격자", "단위"]
        case .complex: labels = ["z(t)"]
        case .polar: labels = ["r(θ)"]
        case .parametric: labels = ["x,y"]
        case .data: labels = ["잔차", "회귀"]
        default: break
        }
        curveStyles = session?.curveStyles ?? [:]
        expanded = session?.isExpanded == true
        configuring = session?.editingSettings == true
        pinned = session?.pinned == true
        hasDiagnostic = session?.diagnostic != nil
        explanation = session?.explaining == true ? session?.diagnostic : nil
    }

    private var cardWidth: CGFloat {
        min(580, maxWidth)
    }

    private var inset: CGFloat {
        expanded ? 16.5 : 16
    }

    var plotWidth: CGFloat {
        max(1, cardWidth - 35)
    }

    var body: some View {
        if !labels.isEmpty || hasDiagnostic {
            VStack(spacing: 8) {
                header
                equationRow
                if let explanation {
                    Text(explanation)
                        .purloryUIFont(11.5)
                        .foregroundStyle(theme.ink2C)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("purlory.math.graph.reason")
                }
                if configuring {
                    let rows = 2 + (graph.session?.parameterSettings.count ?? 0) + labels.count
                    let extra = GraphSettingsForm.extraRows(graph.session?.program?.kind)
                    let height = CGFloat(107 + 29 * (rows + extra))
                    ScrollView([.horizontal, .vertical]) {
                        GraphSettingsView(graph: graph, theme: theme, contrast: increaseContrast, labels: labels)
                            .frame(width: 314, height: height)
                    }
                    .frame(maxWidth: 314).frame(height: min(368, height))
                    .graphSurface(theme, radius: 11, contrast: increaseContrast)
                } else if expanded {
                    VStack(spacing: 7) {
                        MathGraphCanvasView(graph: graph, theme: theme, contrast: increaseContrast)
                        if graph.session?.program?.kind != .cartesian || graph.session?.options.analysis != PlotAnalysis
                            .none {
                            EngineeringReadout(graph: graph, theme: theme)
                        }
                        parameters
                    }
                }
            }
            .padding(.horizontal, inset)
            .padding(.vertical, inset - 4)
            .frame(width: cardWidth)
            .background(theme.activeToolSurfaceC, in: RoundedRectangle(cornerRadius: 18))
            .overlay {
                RoundedRectangle(cornerRadius: 18)
                    .strokeBorder(
                        increaseContrast ? theme.blueC : expanded ? theme.blueC.opacity(0.42) : theme.paperRimC,
                        lineWidth: expanded ? 1.5 : 1
                    )
            }
            .clipped()
        } else {
            formula(width: max(1, maxWidth - 28))
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(theme.pillC, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(theme.pillBorderC))
                .shadow(color: .black.opacity(0.10), radius: 12, y: 4)
        }
    }

    private var header: some View {
        let title = HStack(spacing: 7) {
            Text("그래프 탐색")
                .font(PurloryFonts.monoUI(10, .semibold))
                .foregroundStyle(theme.selectedRowInkC)
            Text(pinned ? "고정됨" : "미고정 · 원문 유지")
                .purloryUIFont(10.5, .medium)
                .foregroundStyle(theme.ink2C)
                .padding(.horizontal, 8)
                .frame(height: 34.5)
                .background(theme.chipC, in: Capsule())
        }.fixedSize()
        let actions = HStack(spacing: 2) {
            GraphControl(graph: graph, theme: theme, kind: .toggle, selected: expanded || explanation != nil)
                .frame(width: 64, height: 20)
            if !hasDiagnostic, !configuring {
                GraphControl(graph: graph, theme: theme, kind: .reset)
                    .frame(width: 47, height: 20)
            }
            if expanded {
                GraphControl(graph: graph, theme: theme, kind: .settings, selected: configuring)
                    .frame(width: 40, height: 20)
                if !configuring {
                    GraphSaveButton(graph: graph, theme: theme).frame(width: 69, height: 20)
                }
            }
            if pinned, !configuring {
                GraphControl(graph: graph, theme: theme, kind: .unpin)
                    .frame(width: 61, height: 20)
            }
        }
        .padding(3)
        .graphSurface(theme, radius: 13, contrast: increaseContrast)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 7) { title
                Spacer(minLength: 0)
                actions
            }
            VStack(spacing: 5) { title
                actions.fixedSize()
            }.fixedSize()
            VStack(spacing: 5) {
                title
                ScrollView(.horizontal) { actions }.frame(height: 32)
            }
        }
    }

    private var equationRow: some View {
        let width = max(1, cardWidth - 2 * inset - 26)
        let legendWidth = CGFloat(labels.count) * 56
        return Group {
            if labels.isEmpty {
                formula(width: width)
            } else if width >= legendWidth + 110 {
                HStack(spacing: 10) {
                    formula(width: width - legendWidth - 10)
                    Spacer(minLength: 0)
                    legend
                }
            } else {
                VStack(spacing: 6) {
                    formula(width: width)
                    if width < legendWidth {
                        ScrollView(.horizontal) { legend }.frame(height: 31)
                    } else {
                        legend
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8).padding(.horizontal, 13)
        .graphSurface(theme, radius: 11, contrast: increaseContrast)
    }

    private var legend: some View {
        HStack(spacing: 10) {
            ForEach(labels.indices, id: \.self) { index in
                let curve = GraphStroke(
                    index: index,
                    theme: theme,
                    contrast: increaseContrast,
                    styles: curveStyles,
                    kind: graph.session?.program?.kind
                )
                HStack(spacing: 5) {
                    Path { path in
                        path.move(to: CGPoint(x: 0, y: 1))
                        path.addLine(to: CGPoint(x: 14, y: 1))
                    }
                    .stroke(curve.color, style: StrokeStyle(lineWidth: 2, dash: curve.dash))
                    .frame(width: 14, height: 2)
                    CurveLabel(index: index, title: labels[index], pattern: curve.description, color: theme.ink2)
                }
            }
        }.fixedSize().frame(height: 30.5)
    }

    @ViewBuilder
    private var parameters: some View {
        let settings = graph.session?.parameterSettings ?? []
        let count = settings.count
        let rows = VStack(spacing: 7) {
            ForEach(settings, id: \.name) { setting in
                GraphParameterRow(graph: graph, setting: setting, theme: theme, contrast: increaseContrast)
            }
        }
        if count > 2 || (count > 0 && cardWidth < 300) {
            ScrollView([.vertical, .horizontal]) {
                rows.frame(width: max(250, cardWidth - 2 * inset))
            }.frame(height: count > 1 ? 92 : 42.5)
        } else if count > 0 {
            rows
        }
    }

    @ViewBuilder
    private func formula(width: CGFloat) -> some View {
        if let image {
            let scale = min(1, min(520, width) / max(image.size.width, 1), 120 / max(image.size.height, 1))
            EquationImage(image: image, equation: equation)
                .frame(width: image.size.width * scale, height: image.size.height * scale)
        } else if let message {
            Text(message)
                .purloryUIFont(11.5)
                .foregroundStyle(isError ? theme.ink2C : theme.ink3C)
                .lineLimit(2)
                .frame(maxWidth: width)
                .help(message)
        }
    }
}

extension View {
    func graphSurface(_ theme: PurloryTheme, radius: CGFloat, contrast: Bool, floating: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let fill = floating ? Color(nsColor: NSColor(hex: theme.isDark ? 0x26292D : 0xF5F6F8)) : theme.editorSurfaceC
        return background(fill, in: shape)
            .overlay(shape.strokeBorder(contrast ? theme.ink3C : theme.paperRimC).allowsHitTesting(false))
    }
}

private struct GraphParameterRow: View {
    @ObservedObject var graph: MathGraphObservation
    let setting: MathParameterSetting
    let theme: PurloryTheme
    let contrast: Bool

    var body: some View {
        let range = setting.range
        let value = graph.session?.values[setting.name] ?? setting.value
        HStack(spacing: 9) {
            Text(setting.name)
                .font(PurloryFonts.monoUI(12, .semibold))
                .foregroundStyle(theme.selectedRowInkC)
                .frame(width: 16)
            GraphControl(graph: graph, theme: theme, kind: .slider(setting), value: value, contrast: contrast)
                .frame(minWidth: 40, maxWidth: .infinity).frame(height: 24)
            GraphValueField(graph: graph, setting: setting, value: value, theme: theme)
                .frame(width: 44, height: 20)
            Text(String(format: "[%g, %g]", range.lower, range.upper))
                .font(PurloryFonts.monoUI(10))
                .foregroundStyle(contrast ? theme.inkC : theme.mutedInkC)
                .lineLimit(1)
                .frame(maxWidth: 108, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .frame(height: 42.5)
        .graphSurface(theme, radius: 11, contrast: contrast)
    }
}

/// Use native image and text elements so the editor's AppKit accessibility
/// hierarchy exposes the equation and stroke patterns independently of Canvas.
private struct EquationImage: NSViewRepresentable {
    let image: NSImage
    let equation: String

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.imageScaling = .scaleProportionallyDown
        view.refusesFirstResponder = true
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.image)
        view.setAccessibilityIdentifier("purlory.math.graph.equation")
        return view
    }

    func updateNSView(_ view: NSImageView, context: Context) {
        view.image = image
        view.setAccessibilityLabel("수식 \(equation)")
    }
}

private struct CurveLabel: NSViewRepresentable {
    let index: Int
    let title: String
    let pattern: String
    let color: NSColor

    func makeNSView(context: Context) -> NSTextField {
        let label = NSTextField(labelWithString: title)
        label.setAccessibilityElement(true)
        label.setAccessibilityRole(.staticText)
        label.font = PurloryFonts.mono(10.5)
        label.refusesFirstResponder = true
        return label
    }

    func updateNSView(_ label: NSTextField, context: Context) {
        label.stringValue = title
        label.textColor = color
        label.setAccessibilityIdentifier("purlory.math.graph.legend.\(index)")
        label.setAccessibilityLabel("\(title) \(pattern)")
    }
}

private struct GraphSaveButton: View {
    @ObservedObject var graph: MathGraphObservation
    let theme: PurloryTheme

    var body: some View {
        let session = graph.session
        let kind: GraphControl.Kind = session?.canSave == true ? (session?.pinned == true ? .update : .save) : .saved
        GraphControl(graph: graph, theme: theme, kind: kind, selected: true)
    }
}

private struct EngineeringReadout: View {
    @ObservedObject var graph: MathGraphObservation
    let theme: PurloryTheme

    var body: some View {
        let summary = graph.session?.scene?.summary ?? ""
        let fallback = graph.session?.program?.kind == .surface ? "드래그하여 회전 · + / − 확대 및 축소" : ""
        ScrollView(.horizontal, showsIndicators: false) {
            Text(summary.isEmpty ? fallback : summary)
                .purloryUIFont(11, .medium)
                .foregroundStyle(theme.ink2C)
                .accessibilityIdentifier("purlory.math.graph.readout")
                .textSelection(.disabled)
        }
        .frame(height: 18)
    }
}
