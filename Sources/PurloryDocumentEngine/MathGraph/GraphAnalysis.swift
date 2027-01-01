import Foundation

package enum PlotAnalysis: String, CaseIterable {
    case none, derivative, integral, extrema, intersections, trace
}

package enum GraphAnalysis {
    package static func apply(
        _ analysis: PlotAnalysis,
        to scene: MathSampledScene,
        program: MathCompiledProgram,
        parameters: [String: Double],
        lower: Double,
        upper: Double,
        probe: Double
    ) throws -> MathSampledScene {
        try Task.checkCancellation()
        guard analysis != .none, program.kind == .cartesian, let first = program.rows.first,
              scene.xSpan.isValid, scene.ySpan.isValid else { return scene }
        let work = AnalysisRequest(scene: scene, parameters: parameters)
        do {
            switch analysis {
            case .none: break
            case .trace: try work.trace(program.rows, probe: probe)
            case .derivative: try work.derivative(first, probe: probe, id: program.rows.count)
            case .integral: try work.integrate(first, lower: lower, upper: upper)
            case .extrema: try work.markers(program.rows, intersections: false)
            case .intersections: try work.markers(program.rows, intersections: true)
            }
        } catch AnalysisRequest.Limit.exhausted {
            work.scene.budgetExhausted = true
            work.scene.summary = "계산 한도를 초과했습니다. 범위를 좁혀 주세요."
        } catch is DomainIssue {
            work.scene.summary = "정의역 또는 수렴 여부를 확인할 수 없어 계산할 수 없습니다."
            work.scene.unresolvedIntervals += 1
        }
        try Task.checkCancellation()
        return work.scene
    }
}

/// One request owns all numerical work and debits the original sampler's remaining budget.
final class AnalysisRequest {
    var scene: MathSampledScene
    let parameters: [String: Double]

    init(scene: MathSampledScene, parameters: [String: Double]) {
        self.scene = scene
        self.parameters = parameters
    }

    enum Limit: Error { case exhausted }

    func charge(_ row: MathCompiledRow, cost: Int = 1) throws {
        try Task.checkCancellation()
        let limit = scene.quality.evaluationLimit
        let instructions = row.instructions.count * cost
        guard scene.evaluationsUsed < limit,
              scene.instructionsUsed + instructions <= limit * 32 else { throw Limit.exhausted }
        scene.evaluationsUsed += 1
        scene.instructionsUsed += instructions
    }

    func value(_ row: MathCompiledRow, _ x: Double) throws -> Double {
        try charge(row)
        let y = row.evaluate(x: x, parameters: parameters)
        if !y.isFinite { scene.invalidEvaluations += 1 }
        return y
    }

    func continuous(_ row: MathCompiledRow, _ a: Double, _ b: Double) throws -> Bool {
        try charge(row)
        return (try? row.bounds(from: a, through: b, parameters: parameters)) != nil
    }

    func trace(_ rows: [MathCompiledRow], probe: Double) throws {
        var labels = ["x = \(graphNumber(probe))"]
        for row in rows {
            let y = try value(row, probe)
            let label = "\(row.label) = \(graphNumber(y))"
            labels.append(label)
            if y.isFinite { scene.annotations.append(.init(point: .init(x: probe, y: y), text: label)) }
        }
        scene.summary = labels.joined(separator: " · ")
    }

    func derivative(_ row: MathCompiledRow, probe: Double, id: Int) throws {
        try charge(row, cost: 2)
        let sampled = row.differential(probe, parameters: parameters)
        let name = row.label + "′"
        scene.summary = "x = \(graphNumber(probe)) · \(row.label) = \(graphNumber(sampled.value)) · 기울기 \(name) = \(graphNumber(sampled.slope))"
        for (label, y) in [(row.label, sampled.value), (name, sampled.slope)] where y.isFinite {
            scene.annotations.append(.init(point: .init(x: probe, y: y), text: "\(label) = \(graphNumber(y))"))
        }
        let span = scene.xSpan, y = scene.ySpan
        let tolerance = (y.upper - y.lower) * scene.quality.errorInPixels / 768
        var lines: [[MathPlotPoint]] = []
        func slope(_ x: Double) throws -> MathPlotPoint {
            try charge(row, cost: 2)
            return .init(x: x, y: row.differential(x, parameters: parameters).slope)
        }
        func visit(_ a: MathPlotPoint, _ b: MathPlotPoint, _ depth: Int) throws {
            let mid = try slope((a.x + b.x) / 2)
            guard a.x < mid.x, mid.x < b.x, a.y.isFinite || mid.y.isFinite || b.y.isFinite else { return }
            if try continuous(row, a.x, b.x) {
                if min(a.y, mid.y, b.y) > y.upper || max(a.y, mid.y, b.y) < y.lower { return }
                if abs(mid.y - (a.y + b.y) / 2) <= tolerance {
                    guard let (start, end) = y.clipY(a, b) else { return }
                    if lines.last?.last == start { lines[lines.count - 1].append(end) }
                    else { lines.append([start, end]) }
                    return
                }
            }
            guard depth < 10 else {
                scene.unresolvedIntervals += 1
                return
            }
            try visit(a, mid, depth + 1)
            try visit(mid, b, depth + 1)
        }
        var left = try slope(span.lower)
        let cells = scene.quality == .moving ? 96 : 256
        for i in 1 ... cells {
            let right = try slope(span.lower + Double(i) * (span.upper - span.lower) / Double(cells))
            try visit(left, right, 0)
            left = right
        }
        scene.curves.append(.init(id: id, label: name, segments: lines))
    }

    /// Search all visible rows and pairs, capping both labels and numerical work.
    /// Minimizing |f-g| also catches isolated tangencies without a sign change.
    func markers(_ rows: [MathCompiledRow], intersections: Bool) throws {
        if intersections, rows.count < 2 {
            scene.summary = "교점을 찾으려면 함수 두 개 이상을 입력하세요."
            return
        }
        for (index, row) in rows.enumerated() {
            if intersections {
                for other in rows.dropFirst(index + 1) {
                    try search(row, other)
                }
            } else { try search(row, nil) }
        }
        scene.summary = scene.annotations.isEmpty ? "표시 범위에서 \(intersections ? "교점" : "극점")을 찾지 못했습니다." : scene
            .annotations.map(\.text).joined(separator: " · ")
        if scene.annotations.count == 12 { scene.summary += " (최대 12개 표시)" }
    }

    private func search(_ row: MathCompiledRow, _ other: MathCompiledRow?) throws {
        let span = scene.xSpan, step = (span.upper - span.lower) / 256
        func objective(_ x: Double) throws -> Double {
            let y = try value(row, x)
            guard let other else { return y }
            return try abs(y - value(other, x))
        }
        var a = Double.greatestFiniteMagnitude
        var b = try objective(span.lower)
        for i in 0 ... 256 {
            if scene.annotations.count >= 12 { return }
            let x = i == 256 ? span.upper : span.lower + Double(i) * step
            var left = max(span.lower, x - step), right = min(span.upper, x + step)
            let c = i == 256 ? Double.greatestFiniteMagnitude : try objective(right)
            defer {
                a = b
                b = c
            }
            // The viewport boundary alone does not establish a change of direction.
            if other == nil, i == 0 || i == 256 { continue }
            let minimum = b <= a && b < c
            guard a.isFinite, b.isFinite, c.isFinite, minimum || (other == nil && b >= a && b > c),
                  try continuous(row, left, right) else { continue }
            if let other, try !continuous(other, left, right) { continue }
            for _ in 0 ..< 54 {
                let third = (right - left) / 3
                let p = left + third, q = right - third
                let u = try objective(p), v = try objective(q)
                if u == v {
                    left = p
                    right = q
                } else if (u < v) == minimum { right = q }
                else { left = p }
            }
            let candidate = other != nil && b == 0 ? x : (left + right) / 2
            let y = try value(row, candidate)
            guard y >= scene.ySpan.lower, y <= scene.ySpan.upper else { continue }
            let label: String
            if let other {
                let residual = try objective(candidate)
                // A small residual alone also accepts curves separated by a tiny positive gap.
                try charge(row)
                try charge(other)
                guard residual <= 1e-8 * max(1, abs(y)), residual < min(a, c) * 1e-4,
                      let f = try? row.bounds(from: left, through: right, parameters: parameters),
                      let g = try? other.bounds(from: left, through: right, parameters: parameters),
                      f.lo <= g.hi, g.lo <= f.hi else { continue }
                label = "\(row.label)∩\(other.label)"
            } else {
                guard minimum ? y < min(a, c) : y > max(a, c) else { continue }
                label = row.label + (minimum ? " 극소" : " 극대")
            }
            let text = "\(label) (\(graphNumber(candidate)), \(graphNumber(y)))"
            scene.annotations.append(.init(point: .init(x: candidate, y: y), text: text))
        }
    }
}

extension MathAxisSpan {
    /// Both x coordinates are already inside the viewport. Keep vertical residual bars too.
    func clipY(_ a: MathPlotPoint, _ b: MathPlotPoint) -> (MathPlotPoint, MathPlotPoint)? {
        guard a.y.isFinite, b.y.isFinite, max(a.y, b.y) >= lower, min(a.y, b.y) <= upper else { return nil }
        func clipped(_ p: MathPlotPoint) -> MathPlotPoint {
            let y = max(lower, min(upper, p.y))
            guard p.y != y else { return p }
            let scale = max(abs(a.y), abs(b.y)).binade
            let t = ((y - a.y) / scale) / (b.y / scale - a.y / scale)
            return .init(x: a.x.addingProduct(t, b.x - a.x), y: y)
        }
        return (clipped(a), clipped(b))
    }
}
