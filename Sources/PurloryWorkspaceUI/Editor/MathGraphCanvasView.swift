import PurloryDocumentEngine
import SwiftUI

struct GraphStroke {
    let color: Color
    let dash: [CGFloat]
    let description: String

    init(index: Int, theme: PurloryTheme, contrast: Bool) {
        let ink: NSColor
        switch index {
        case 0:
            ink = theme.blue
            dash = []
            description = "실선"
        case 1:
            ink = NSColor(hex: theme.isDark ? 0xF0A47A : 0xB85C38)
            dash = [6, 4]
            description = "파선"
        case 2:
            ink = NSColor(hex: theme.isDark ? 0x8EDEC9 : 0x007765)
            dash = [1, 4]
            description = "점선"
        default:
            ink = NSColor(hex: theme.isDark ? 0xD2B4FF : 0x75489C)
            dash = [8, 3, 1, 3]
            description = "일점쇄선"
        }
        let adjusted = ink.adjustedForContrast(against: theme.editorSurface, target: 3, darken: !theme.isDark)
        color = Color(nsColor: contrast ? adjusted : ink)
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
        let grid = graph.session?.gridEnabled ?? false
        ZStack(alignment: .bottomTrailing) {
            Canvas { context, size in
                drawAxes(in: &context, size: size, x: x, y: y, grid: grid)
                for curve in (scene?.curves ?? []).reversed() {
                    let stroke = GraphStroke(index: curve.id, theme: theme, contrast: contrast)
                    var path = Path()
                    for segment in curve.segments {
                        for (index, point) in segment.enumerated() {
                            let p = CGPoint(x: (point.x - x.lower) / (x.upper - x.lower) * size.width,
                                            y: (y.upper - point.y) / (y.upper - y.lower) * size.height)
                            if index == 0 { path.move(to: p) } else { path.addLine(to: p) }
                        }
                    }
                    context.stroke(path, with: .color(stroke.color),
                                   style: .init(lineWidth: curve.id == 0 ? 2.1 : 1.75,
                                                lineCap: .round, lineJoin: .round, dash: stroke.dash))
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
        grid: Bool
    ) {
        let originX = -x.lower / (x.upper - x.lower) * size.width
        let originY = y.upper / (y.upper - y.lower) * size.height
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
                let t = (value - span.lower) / (span.upper - span.lower)
                let position = (horizontal ? 1 - t : t) * length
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
                guard value != 0 else { continue }
                let label = Text(String(format: "%.5g", value)).font(PurloryFonts.monoUI(9.5))
                    .foregroundColor(contrast ? theme.inkC : theme.mutedInkC)
                let resolved = context.resolve(label)
                let width = resolved.measure(in: size).width
                let tx = horizontal ? originX + 5 : position + 3
                let ty = horizontal ? position - 3 : originY + 11
                context.draw(resolved, at: CGPoint(x: max(3, min(tx, size.width - width - 3)),
                                                   y: min(size.height - 3, max(12, ty))), anchor: .bottomLeading)
            }
        }
    }
}
