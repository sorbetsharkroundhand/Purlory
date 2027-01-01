import AppKit
import CoreText
import PurloryDocumentEngine

/// Resolve appearance-dependent colors on the main actor before starting a bitmap job.
struct MathPlotPalette: Hashable {
    fileprivate let background: CGColor
    fileprivate let grid: CGColor
    fileprivate let axis: CGColor
    fileprivate let label: CGColor
    fileprivate let strokes: [MathCurveStyle.Hue: CGColor]

    @MainActor init(theme: PurloryTheme, contrast: Bool) {
        background = theme.editorSurface.cgColor
        grid = theme.sep.cgColor
        axis = (contrast ? theme.ink3 : theme.sepStrong).cgColor
        label = (contrast ? theme.ink : theme.mutedInk).cgColor
        strokes = Dictionary(uniqueKeysWithValues: MathCurveStyle.Hue.allCases.map {
            ($0, $0.ink(theme: theme, contrast: contrast).cgColor)
        })
    }

    private init() {
        background = CGColor(gray: 1, alpha: 1)
        grid = CGColor(gray: 0.85, alpha: 1)
        axis = CGColor(gray: 0.32, alpha: 1)
        label = CGColor(gray: 0.1, alpha: 1)
        strokes = [
            .accent: CGColor(srgbRed: 0.04, green: 0.26, blue: 0.56, alpha: 1),
            .blue: CGColor(srgbRed: 0.07, green: 0.34, blue: 0.81, alpha: 1),
            .orange: CGColor(srgbRed: 0.62, green: 0.23, blue: 0.09, alpha: 1),
            .teal: CGColor(srgbRed: 0, green: 0.37, blue: 0.32, alpha: 1),
            .purple: CGColor(srgbRed: 0.39, green: 0.21, blue: 0.56, alpha: 1)
        ]
    }

    static let publication = Self()
}

struct SavedMathPlot {
    let program: MathCompiledProgram
    let settings: MathPlotSettings
    let equation: String

    init?(_ source: MathGraphSource) {
        guard source.isCompleteDisplay, case .supported(let settings) = source.status,
              case .compiled(let program) = MathExpressionCompiler.compileGraph(source.equationSource),
              case .success(let bound) = settings.binding(to: program)
        else { return nil }
        self.program = program
        var options = settings.options
        if program.kind != .cartesian { options.kind = program.kind }
        self.settings = MathPlotSettings(xSpan: settings.xSpan, ySpan: settings.ySpan,
                                         gridEnabled: settings.gridEnabled, parameters: bound,
                                         curveStyles: settings.curveStyles, options: options)
        equation = source.equationSource
    }
}

enum MathPlotRasterizer {
    static let publicationWidth = 1600
    static let publicationHeight = 640

    nonisolated static func render(
        source: MathGraphSource, width: Int, height: Int, palette: MathPlotPalette
    ) throws -> CGImage? {
        try Task.checkCancellation()
        guard let plot = SavedMathPlot(source) else { return nil }
        return try render(plot, width: width, height: height, palette: palette)
    }

    static func render(_ plot: SavedMathPlot, width: Int, height: Int, palette: MathPlotPalette) throws -> CGImage? {
        let settings = plot.settings
        guard (1 ... 4096).contains(width), (1 ... 4096).contains(height),
              width * height <= 8_388_608 else { return nil }
        let scene = try settings.options.sample(
            program: plot.program, x: settings.xSpan, y: settings.ySpan,
            parameters: Dictionary(uniqueKeysWithValues: settings.parameters.map { ($0.name, $0.value) }),
            width: width, height: height, quality: .settled
        )
        guard let transform = MathPlotTransform(xSpan: scene.xSpan, ySpan: scene.ySpan,
                                                pixelWidth: width, pixelHeight: height) else { return nil }
        guard !scene.budgetExhausted, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        let size = CGSize(width: width, height: height)
        let scale = size.height / 176
        context.setFillColor(palette.background)
        context.fill(CGRect(origin: .zero, size: size))
        if plot.program.kind != .surface {
            drawAxes(context, settings: settings, size: size, scale: scale, palette: palette,
                     transform: transform, scene: scene)
        }
        let detail = PlotDetails(scene: scene, transform: transform, size: size,
                                 ink: palette.strokes[settings.curveStyles[0]?.hue ?? .accent] ?? palette.axis,
                                 paper: palette.background, label: palette.label,
                                 surface: plot.program.kind == .surface)
        detail.fill(context)
        context.setLineJoin(.round)
        context.setLineCap(.round)
        for curve in scene.curves.reversed() {
            try Task.checkCancellation()
            let style = settings.curveStyles[curve.id] ?? .standard(for: curve.id, kind: plot.program.kind)
            guard let stroke = palette.strokes[style.hue] else { return nil }
            let mesh = plot.program.kind == .matrix && curve.id == 2
            context.setStrokeColor(mesh ? (stroke.copy(alpha: 0.35) ?? stroke) : stroke)
            let weight: CGFloat = mesh ? 0.65 : plot.program.kind == .surface ? 1 : curve.id == 0 ? 2.1 : 1.75
            context.setLineWidth(weight * scale)
            context.setLineDash(phase: 0, lengths: style.pattern.dash.map { $0 * scale })
            for segment in curve.segments {
                for (index, point) in segment.enumerated() {
                    let pixel = transform.project(point)
                    let position = CGPoint(x: pixel.x, y: size.height - pixel.y)
                    if index == 0 { context.move(to: position) } else { context.addLine(to: position) }
                }
            }
            context.strokePath()
        }
        try Task.checkCancellation()
        detail.mark(context)
        return context.makeImage()
    }

    private static func drawAxes(
        _ context: CGContext, settings: MathPlotSettings, size: CGSize, scale: CGFloat,
        palette: MathPlotPalette, transform: MathPlotTransform, scene: MathSampledScene
    ) {
        let x = scene.xSpan, y = scene.ySpan
        let origin = transform.project(.init(x: 0, y: 0))
        let originY = size.height - origin.y
        let attributes: [NSAttributedString.Key: Any] = [
            .font: PurloryFonts.mono(9.5 * scale), .foregroundColor: NSColor(cgColor: palette.label) ?? .black
        ]
        for horizontal in [false, true] {
            let span = horizontal ? y : x
            let length = horizontal ? size.height : size.width
            let rawStep = (span.upper - span.lower) * (horizontal ? 40 : 60) * scale / length
            let unit = pow(10, floor(log10(rawStep)))
            let step = ([1.0, 2, 5, 10].first { $0 * unit >= rawStep } ?? 10) * unit
            let first = ceil(span.lower / step)
            let count = max(0, min(32, Int(floor(span.upper / step) - first) + 1))
            for index in 0 ..< count {
                let value = (first + Double(index)) * step
                let tick = transform.project(.init(x: value, y: value))
                let position = horizontal ? size.height - tick.y : tick.x
                if settings.gridEnabled || value == 0 {
                    context.setStrokeColor(value == 0 ? palette.axis : palette.grid)
                    context.setLineWidth((value == 0 ? 1.2 : 1) * scale)
                    context.move(to: horizontal ? CGPoint(x: 0, y: position) : CGPoint(x: position, y: 0))
                    context.addLine(to: horizontal ? CGPoint(x: size.width, y: position) :
                        CGPoint(x: position, y: size.height))
                    context.strokePath()
                }
                let logScale = horizontal ? settings.options.logY : settings.options.logX
                guard value != 0 || logScale else { continue }
                let text = NSAttributedString(
                    string: String(format: "%.5g", logScale ? pow(10, value) : value),
                    attributes: attributes
                )
                let line = CTLineCreateWithAttributedString(text)
                let width = CTLineGetTypographicBounds(line, nil, nil, nil)
                let tx = horizontal ? origin.x + 5 * scale : position + 3 * scale
                let ty = horizontal ? position + 3 * scale : originY - 11 * scale
                context.textPosition = CGPoint(x: max(3 * scale, min(tx, size.width - width - 3 * scale)),
                                               y: max(3 * scale, min(ty, size.height - 12 * scale)))
                CTLineDraw(line, context)
            }
        }
    }
}
