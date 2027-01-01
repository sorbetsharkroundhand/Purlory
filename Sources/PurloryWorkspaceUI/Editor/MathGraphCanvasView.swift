import PurloryDocumentEngine
import SwiftUI

extension MathCurveStyle.Hue {
    var title: String {
        switch self {
        case .accent: "테마색"
        case .blue: "파랑"
        case .orange: "주황"
        case .teal: "청록"
        case .purple: "보라"
        }
    }

    func ink(theme: PurloryTheme, contrast: Bool) -> NSColor {
        let ink: NSColor = switch self {
        case .accent: theme.blue
        case .blue: NSColor(hex: theme.isDark ? 0x649FFF : 0x135FE0)
        case .orange: NSColor(hex: theme.isDark ? 0xF0A47A : 0xB85C38)
        case .teal: NSColor(hex: theme.isDark ? 0x8EDEC9 : 0x007765)
        case .purple: NSColor(hex: theme.isDark ? 0xD2B4FF : 0x75489C)
        }
        return ink.adjustedForContrast(against: theme.editorSurface, target: contrast ? 4.5 : 3, darken: !theme.isDark)
    }
}

extension MathCurveStyle.Pattern {
    var title: String {
        switch self {
        case .solid: "실선"
        case .dashed: "파선"
        case .dotted: "점선"
        case .dashdot: "일점쇄선"
        }
    }

    var dash: [CGFloat] {
        switch self {
        case .solid: []
        case .dashed: [6, 4]
        case .dotted: [1, 4]
        case .dashdot: [8, 3, 1, 3]
        }
    }
}

struct GraphStroke {
    let color: Color
    let dash: [CGFloat]
    let description: String

    init(
        index: Int,
        theme: PurloryTheme,
        contrast: Bool,
        styles: [Int: MathCurveStyle] = [:],
        kind: MathGraphKind? = nil
    ) {
        let style = styles[index] ?? .standard(for: index, kind: kind)
        color = Color(nsColor: style.hue.ink(theme: theme, contrast: contrast))
        dash = style.pattern.dash
        description = "\(style.hue.title) \(style.pattern.title)"
    }
}

/// Canvas only projects already clipped, immutable samples. While work is
/// pending the axes and paths share the last delivered scene's viewport.
struct MathGraphCanvasView: View {
    static let height: CGFloat = 176
    @ObservedObject var graph: MathGraphObservation
    let theme: PurloryTheme
    let contrast: Bool

    var body: some View {
        let scene = graph.session?.scene
        let x = scene?.xSpan ?? graph.session?.xSpan ?? .standard
        let y = scene?.ySpan ?? graph.session?.ySpan ?? .standard
        let styles = graph.session?.curveStyles ?? [:]
        let grid = graph.session?.gridEnabled ?? false
        let options = graph.session?.options ?? .init()
        let surface = graph.session?.program?.kind == .surface
        let ink = (styles[0]?.hue ?? .accent).ink(theme: theme, contrast: contrast).cgColor
        ZStack(alignment: .bottomTrailing) {
            Canvas { context, size in
                guard let transform = MathPlotTransform(xSpan: x, ySpan: y, width: size.width, height: size.height)
                else { return }
                if !surface {
                    drawAxes(in: &context, size: size, x: x, y: y, grid: grid, transform: transform, options: options)
                }
                let detail = scene.map {
                    PlotDetails(scene: $0, transform: transform, size: size, ink: ink,
                                paper: theme.editorSurface.cgColor, label: theme.ink.cgColor, surface: surface)
                }
                if scene?.faces.isEmpty == false {
                    context.withCGContext { cg in
                        cg.translateBy(x: 0, y: size.height)
                        cg.scaleBy(x: 1, y: -1)
                        detail?.fill(cg)
                    }
                }
                for curve in (scene?.curves ?? []).reversed() {
                    let stroke = GraphStroke(
                        index: curve.id,
                        theme: theme,
                        contrast: contrast,
                        styles: styles,
                        kind: options.kind
                    )
                    let mesh = options.kind == .matrix && curve.id == 2
                    var path = Path()
                    for segment in curve.segments {
                        for (index, point) in segment.enumerated() {
                            let position = transform.project(point)
                            let p = CGPoint(x: position.x, y: position.y)
                            if index == 0 { path.move(to: p) } else { path.addLine(to: p) }
                        }
                    }
                    context.stroke(path, with: .color(stroke.color.opacity(mesh ? 0.35 : 1)),
                                   style: .init(lineWidth: mesh ? 0.65 : surface ? 1 : curve.id == 0 ? 2.1 : 1.75,
                                                lineCap: .round, lineJoin: .round, dash: stroke.dash))
                }
                if scene?.annotations.isEmpty == false {
                    context.withCGContext { cg in
                        cg.translateBy(x: 0, y: size.height)
                        cg.scaleBy(x: 1, y: -1)
                        detail?.mark(cg, includeSummary: false)
                    }
                }
            }
            .accessibilityHidden(true)
            // Give SwiftUI the rendered spans so AXValue changes with the displayed scene.
            GraphControl(graph: graph, theme: theme, kind: .axes(x: x, y: y))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(spacing: 2) {
                GraphControl(graph: graph, theme: theme, kind: .zoomOut).frame(width: 20, height: 20)
                GraphControl(graph: graph, theme: theme, kind: .zoomIn).frame(width: 20, height: 20)
                GraphControl(graph: graph, theme: theme, kind: .fit).frame(width: 33, height: 20)
            }
            .padding(3)
            .graphSurface(theme, radius: 9, contrast: contrast, floating: true)
            .padding(.trailing, 8).padding(.bottom, 7)
        }
        .padding(1)
        .frame(height: Self.height)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .graphSurface(theme, radius: 12, contrast: contrast)
    }

    private func drawAxes(
        in context: inout GraphicsContext,
        size: CGSize,
        x: MathAxisSpan,
        y: MathAxisSpan,
        grid: Bool,
        transform: MathPlotTransform, options: EngineeringOptions
    ) {
        let origin = transform.project(.init(x: 0, y: 0))
        for horizontal in [false, true] {
            let span = horizontal ? y : x
            let length = horizontal ? size.height : size.width
            let rawStep = (span.upper - span.lower) * (horizontal ? 40 : 60) / max(1, length)
            let unit = pow(10, floor(log10(rawStep)))
            let step = ([1.0, 2, 5, 10].first { $0 * unit >= rawStep } ?? 10) * unit
            let first = ceil(span.lower / step)
            let count = max(0, min(32, Int(floor(span.upper / step) - first) + 1))
            for index in 0 ..< count {
                let value = (first + Double(index)) * step
                let tick = transform.project(.init(x: value, y: value))
                let position = horizontal ? tick.y : tick.x
                if grid || value == 0 {
                    var line = Path()
                    line.move(to: horizontal ? CGPoint(x: 0, y: position) : CGPoint(x: position, y: 0))
                    line.addLine(to: horizontal ? CGPoint(x: size.width, y: position) : CGPoint(
                        x: position,
                        y: size.height
                    ))
                    let color = value == 0 ? (contrast ? theme.ink3C : theme.sepStrongC) : theme.sepC
                    context.stroke(line, with: .color(color), lineWidth: value == 0 ? 1.2 : 1)
                }
                let logScale = horizontal ? options.logY : options.logX
                guard value != 0 || logScale else { continue }
                let label = Text(String(format: "%.5g", logScale ? pow(10, value) : value))
                    .font(PurloryFonts.monoUI(9.5))
                    .foregroundColor(contrast ? theme.inkC : theme.mutedInkC)
                let resolved = context.resolve(label)
                let width = resolved.measure(in: size).width
                let tx = horizontal ? origin.x + 5 : position + 3
                let ty = horizontal ? position - 3 : origin.y + 11
                context.draw(resolved, at: CGPoint(x: max(3, min(tx, size.width - width - 3)),
                                                   y: min(size.height - 3, max(12, ty))), anchor: .bottomLeading)
            }
        }
    }
}
