import Foundation

extension AnalysisRequest {
    /// Integrate in world coordinates. Domain enclosures additionally bound the
    /// phase of periodic functions even when all five probes happen to agree.
    func integrate(_ row: MathCompiledRow, lower: Double, upper: Double) throws {
        guard lower.isFinite, upper.isFinite else { throw DomainIssue.invalid }
        let lo = min(lower, upper), hi = max(lower, upper)
        func point(_ x: Double) throws -> MathPlotPoint {
            let y = try value(row, x)
            guard y.isFinite else { throw DomainIssue.invalid }
            return .init(x: x, y: y)
        }
        var left = try point(lo)
        var estimate = 0.0, error = 0.0
        var nodes = [left]
        func visit(_ a: MathPlotPoint, _ mid: MathPlotPoint, _ b: MathPlotPoint, _ depth: Int) throws {
            let width = b.x - a.x
            guard depth < 18, a.x < mid.x, mid.x < b.x else { throw DomainIssue.uncertain }
            let u = try point((a.x + mid.x) / 2)
            let v = try point((mid.x + b.x) / 2)
            let coarse = width * (a.y + 4 * mid.y + b.y) / 6
            let fine = width * (a.y + 4 * u.y + 2 * mid.y + 4 * v.y + b.y) / 12
            let correction = (fine - coarse) / 15
            let tolerance = max(1e-8 * width / (hi - lo), 1e-7 * abs(fine))
            /// Both Simpson estimates may miss a narrow peak. Refine if the enclosure extends
            /// far beyond the observed variation and the excess could exceed the area tolerance.
            func probesCoverRange() throws -> Bool {
                try charge(row)
                guard let bounds = try? row.bounds(from: a.x, through: b.x, parameters: parameters) else {
                    return false
                }
                let low = min(a.y, u.y, mid.y, v.y, b.y)
                let high = max(a.y, u.y, mid.y, v.y, b.y)
                let excess = max(low - bounds.lo, bounds.hi - high)
                return excess <= max(4 * (high - low), tolerance / width)
            }
            if abs(correction) <= tolerance, try probesCoverRange() {
                estimate += fine + correction
                error += abs(correction)
                nodes.append(contentsOf: [u, mid, v, b])
            } else {
                try visit(a, u, mid, depth + 1)
                try visit(mid, v, b, depth + 1)
            }
        }
        if lo < hi {
            for i in 1 ... 32 {
                let right = try point(i == 32 ? hi : lo + (hi - lo) * Double(i) / 32)
                try visit(left, point((left.x + right.x) / 2), right, 0)
                left = right
            }
        }
        guard estimate.isFinite, error.isFinite,
              error <= max(1e-8, 1e-6 * abs(estimate)) else { throw DomainIssue.uncertain }
        let reverse = lower > upper
        if reverse { estimate = -estimate }
        let faces = try lobes(row, nodes: nodes)
        scene.faces += faces
        let bounds = "\(graphNumber(lower)) → \(graphNumber(upper))"
        let shades = Set(faces.map(\.shade))
        let legend = shades.count > 1 ? " · 양수 / 음수" : ""
        scene.summary = "\(row.label) 정적분 \(bounds) ≈ \(graphNumber(estimate)) · 추정 오차 \(graphNumber(error))" + legend
        for x in lower == upper ? [lower] : [lower, upper] {
            scene.annotations.append(.init(point: .init(x: x, y: 0), text: graphNumber(x)))
        }
    }

    private func lobes(_ row: MathCompiledRow, nodes: [MathPlotPoint]) throws -> [PlotFace] {
        var faces: [PlotFace] = []
        var line: [MathPlotPoint] = []
        func finish() {
            defer { line.removeAll(keepingCapacity: true) }
            guard let left = line.first, let right = line.last, let nonzero = line.first(where: { $0.y != 0 }),
                  left.x < right.x else { return }
            let polygon = [MathPlotPoint(x: left.x, y: 0)] + line + [MathPlotPoint(x: right.x, y: 0)]
            let clipped = clipPolygon(polygon)
            if clipped.count >= 3 { faces.append(.init(points: clipped, shade: nonzero.y > 0 ? 0.8 : 0.25)) }
        }
        for node in nodes {
            try Task.checkCancellation()
            if let previous = line.last, previous.y != 0, node.y != 0, node.y.sign != previous.y.sign {
                var lo = previous.x, hi = node.x
                for _ in 0 ..< 32 {
                    let x = (lo + hi) / 2
                    let y = try value(row, x)
                    guard y.isFinite else { throw DomainIssue.invalid }
                    if y.sign == previous.y.sign { lo = x } else { hi = x }
                }
                let zero = MathPlotPoint(x: (lo + hi) / 2, y: 0)
                line.append(zero)
                finish()
                line.append(zero)
            }
            line.append(node)
            if node.y == 0 {
                finish()
                line.append(node)
            }
        }
        finish()
        return faces
    }

    /// Clip the closed lobe after integration so an offscreen endpoint cannot alter the estimate.
    private func clipPolygon(_ points: [MathPlotPoint]) -> [MathPlotPoint] {
        var result = points
        func clip(_ key: KeyPath<MathPlotPoint, Double>, at bound: Double, keeping: (Double, Double) -> Bool) {
            guard var previous = result.last else { return }
            var output: [MathPlotPoint] = []
            for point in result {
                let start = previous[keyPath: key], end = point[keyPath: key]
                let inside = keeping(end, bound)
                if keeping(start, bound) != inside {
                    let t = (bound - start) / (end - start)
                    let x = key == \.x ? bound : previous.x.addingProduct(t, point.x - previous.x)
                    let y = key == \.y ? bound : previous.y.addingProduct(t, point.y - previous.y)
                    output.append(.init(x: x, y: y))
                }
                if inside { output.append(point) }
                previous = point
            }
            result = output
        }
        clip(\.x, at: scene.xSpan.lower, keeping:>=)
        clip(\.x, at: scene.xSpan.upper, keeping:<=)
        clip(\.y, at: scene.ySpan.lower, keeping:>=)
        clip(\.y, at: scene.ySpan.upper, keeping:<=)
        return result
    }
}
