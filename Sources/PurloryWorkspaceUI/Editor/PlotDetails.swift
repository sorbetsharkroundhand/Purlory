import AppKit
import CoreText
import PurloryDocumentEngine

/// Shared bottom-left drawing space for the live Canvas and publication bitmap.
struct PlotDetails {
    let scene: MathSampledScene
    let transform: MathPlotTransform
    let size: CGSize
    let ink: CGColor
    let paper: CGColor
    let label: CGColor
    let surface: Bool

    private func point(_ p: MathPlotPoint) -> CGPoint {
        let projected = transform.project(p)
        return CGPoint(x: projected.x, y: size.height - projected.y)
    }

    func fill(_ context: CGContext) {
        guard !scene.faces.isEmpty else { return }
        context.saveGState()
        defer { context.restoreGState() }
        let scale = size.height / 176
        context.setLineJoin(.round)
        context.setLineWidth(scale * 0.55)
        let palette = shades()
        for (i, face) in scene.faces.enumerated() {
            if i.isMultiple(of: 128), Task.isCancelled { return }
            guard face.shade.isFinite, face.points.count >= 3 else { continue }
            if surface {
                let color = palette.isEmpty ? ink : palette[Int(max(0, min(1, face.shade)) * 63)]
                context.setFillColor(color)
                context.setStrokeColor(color)
            } else {
                let color = face.shade > 0.5 ? ink : CGColor(srgbRed: 0.92, green: 0.42, blue: 0.17, alpha: 1)
                context.setFillColor(color.copy(alpha: 0.27) ?? color)
            }
            context.beginPath()
            for (index, vertex) in face.points.enumerated() {
                if index == 0 { context.move(to: point(vertex)) } else { context.addLine(to: point(vertex)) }
            }
            context.closePath()
            context.drawPath(using: surface ? .fillStroke : .fill)
        }
    }

    private func shades() -> [CGColor] {
        guard surface, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let tint = ink.converted(to: space, intent: .defaultIntent, options: nil)?.components else { return [] }
        return (0 ... 63).map { i in
            let t = CGFloat(i) / 63
            let components = tint.prefix(3).map { component in
                component * (0.38 + 0.62 * min(1, t * 1.5)) + max(0, t - 0.65) * (1 - component) * 1.9
            }
            return CGColor(colorSpace: space, components: components + [1]) ?? ink
        }
    }

    func mark(_ context: CGContext, includeSummary: Bool = true) {
        context.saveGState()
        defer { context.restoreGState() }
        let scale = size.height / 176
        let bounds = CGRect(origin: .zero, size: size)
        var occupied = [CGRect]()
        func badge(_ title: String, at p: CGPoint) {
            guard !title.isEmpty else { return }
            let attributes: [NSAttributedString.Key: Any] = [
                .font: PurloryFonts.ui(10, weight: .medium),
                .foregroundColor: NSColor(cgColor: label) ?? .labelColor
            ]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: title, attributes: attributes))
            let width = min(size.width, (CTLineGetTypographicBounds(line, nil, nil, nil) + 8) * scale)
            var rect = CGRect(x: max(0, min(size.width - width, p.x)), y: max(0, min(size.height - 15 * scale, p.y)),
                              width: width, height: 15 * scale)
            if occupied.contains(where: { $0.intersects(rect) }) {
                let alternatives = [
                    rect.offsetBy(dx: 0, dy: -21 * scale),
                    rect.offsetBy(dx: -width - 6 * scale, dy: 0),
                    rect.offsetBy(dx: -width - 6 * scale, dy: -21 * scale)
                ]
                guard let available = alternatives.first(where: { candidate in
                    bounds.contains(candidate) && !occupied.contains(where: { $0.intersects(candidate) })
                }) else { return }
                rect = available
            }
            occupied.append(rect)
            context.saveGState()
            context.clip(to: rect)
            context.setFillColor(paper.copy(alpha: 0.92) ?? paper)
            context.fill(rect)
            context.translateBy(x: rect.minX + 4 * scale, y: rect.minY + 4 * scale)
            context.scaleBy(x: scale, y: scale)
            context.textMatrix = .identity
            context.textPosition = .zero
            CTLineDraw(line, context)
            context.restoreGState()
        }
        if includeSummary { badge(scene.summary, at: .init(x: 3 * scale, y: size.height - 18 * scale)) }
        for marker in scene.annotations {
            let p = point(marker.point)
            guard bounds.insetBy(dx: -1, dy: -1).contains(p) else { continue }
            let radius = scale * (surface ? 1.6 : 2.8)
            context.setFillColor(ink)
            context.setStrokeColor(paper)
            context.setLineWidth(0.8 * scale)
            let dot = CGRect(x: p.x - radius, y: p.y - radius, width: 2 * radius, height: 2 * radius)
            context.fillEllipse(in: dot)
            context.strokeEllipse(in: dot)
            badge(marker.text, at: .init(x: p.x + 3 * scale, y: p.y + 3 * scale))
        }
    }
}
