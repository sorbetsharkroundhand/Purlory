import Foundation

package extension MathCompiledProgram {
    /// The input belongs to the curve. Both coordinates are evaluated before
    /// the viewport transform, even when the curve doubles back or crosses itself.
    func point(at t: Double, parameters: [String: Double]) -> MathPlotPoint? {
        guard t.isFinite else { return nil }
        let point: MathPlotPoint
        switch kind {
        case .polar where rows.count == 1:
            let r = rows[0].evaluate(x: t, parameters: parameters)
            point = .init(x: r * cos(t), y: r * sin(t))
        case .parametric, .complex:
            guard rows.count == 2 else { return nil }
            point = .init(x: rows[0].evaluate(x: t, parameters: parameters),
                          y: rows[1].evaluate(x: t, parameters: parameters))
        default: return nil
        }
        return point.x.isFinite && point.y.isFinite ? point : nil
    }
}

package enum ParametricSampler {
    package static func sample(program: MathCompiledProgram, domain: MathAxisSpan, xSpan: MathAxisSpan,
                               ySpan: MathAxisSpan, parameters: [String: Double], pixelWidth: Int,
                               pixelHeight: Int, quality: SamplingQuality) throws -> MathSampledScene {
        try Task.checkCancellation()
        var scene = MathSampledScene(xSpan: xSpan, ySpan: ySpan, quality: quality, curves: [], evaluationsUsed: 0,
                                     instructionsUsed: 0, invalidEvaluations: 0, unresolvedIntervals: 0,
                                     budgetExhausted: false)
        guard domain.isValid, let transform = MathPlotTransform(
            xSpan: xSpan,
            ySpan: ySpan,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight
        ),
            (program.kind == .polar && program.rows.count == 1) ||
            ([.complex, .parametric].contains(program.kind) && program.rows.count == 2) else { return scene }

        let cost = program.rows.reduce(program.kind == .polar ? 4 : 0) { $0 + $1.instructions.count }
        let limit = min(quality.evaluationLimit / program.rows.count, quality.evaluationLimit * 32 / max(cost, 1))
        var sampler = Traversal(program: program, parameters: parameters, transform: transform,
                                tolerance: quality.errorInPixels, limit: limit)
        // Keep quarter turns on seed boundaries. Reserve room for refinement.
        let cells = max(4, min(max(pixelWidth, pixelHeight) / 16, limit / 40) * 4)
        try sampler.trace(domain, cells: cells)
        try Task.checkCancellation()
        let label = switch program.kind {
        case .parametric: "(x(t), y(t))"
        case .complex: "z(t)"
        default: program.rows[0].label
        }
        scene.curves = [.init(id: 0, label: label, segments: sampler.segments)]
        scene.evaluationsUsed = sampler.used * program.rows.count
        scene.instructionsUsed = sampler.used * cost
        scene.invalidEvaluations = sampler.invalid
        scene.unresolvedIntervals = sampler.unresolved
        scene.budgetExhausted = sampler.exhausted
        return scene
    }
}

private struct Traversal {
    let program: MathCompiledProgram
    let parameters: [String: Double]
    let transform: MathPlotTransform
    let tolerance: Double
    let limit: Int
    var segments: [[MathPlotPoint]] = []
    var line: [MathPlotPoint] = []
    var used = 0
    var invalid = 0
    var unresolved = 0
    var exhausted = false

    private struct BudgetReached: Error {}
    private struct Sample {
        let t: Double
        let point: MathPlotPoint?
    }

    private mutating func charge() throws {
        guard used < limit else { throw BudgetReached() }
        used += 1
    }

    private mutating func sample(_ t: Double) throws -> Sample {
        try charge()
        let point = program.point(at: t, parameters: parameters)
        if point == nil { invalid += 1 }
        return .init(t: t, point: point)
    }

    mutating func trace(_ domain: MathAxisSpan, cells: Int) throws {
        do {
            var start = try sample(domain.lower)
            for index in 1 ... cells {
                let t = domain.lower + (domain.upper - domain.lower) * (Double(index) / Double(cells))
                let end = try sample(index == cells ? domain.upper : t)
                try visit(start, end, depth: 0)
                start = end
            }
        } catch is BudgetReached {
            exhausted = true
            unresolved += 1
        }
        finish()
    }

    /// Enclose both coordinates to distinguish a pole from a steep chord.
    private func visible(from a: Double, to b: Double) throws -> Bool {
        let first = try program.rows[0].bounds(from: a, through: b, parameters: parameters)
        let x: Bounds
        let y: Bounds
        if program.kind == .polar {
            let angle = Bounds(a, b)
            x = try first.applying(.multiply, angle.applying(.cos))
            y = try first.applying(.multiply, angle.applying(.sin))
        } else {
            x = first
            y = try program.rows[1].bounds(from: a, through: b, parameters: parameters)
        }
        return x.lo <= transform.xSpan.upper && x.hi >= transform.xSpan.lower
            && y.lo <= transform.ySpan.upper && y.hi >= transform.ySpan.lower
    }

    private mutating func visit(_ start: Sample, _ end: Sample, depth: Int) throws {
        try Task.checkCancellation()
        try charge()
        var continuous = false
        do {
            guard try visible(from: start.t, to: end.t) else { return finish() }
            continuous = true
        } catch DomainIssue.invalid {
            return finish()
        } catch DomainIssue.uncertain {
            // Subdivide below. Never join across an unresolved domain boundary.
        }
        let step = end.t - start.t
        let middle = try sample(start.t + step * 0.5)
        if continuous, let a = start.point, let b = end.point, let m = middle.point,
           agrees(m, a, b, fraction: 0.5),
           let left = try sample(start.t + step * 0.25).point, agrees(left, a, b, fraction: 0.25),
           let right = try sample(start.t + step * 0.75).point, agrees(right, a, b, fraction: 0.75) {
            append(a, m)
            append(m, b)
        } else if depth < 12, start.t < middle.t, middle.t < end.t {
            try visit(start, middle, depth: depth + 1)
            try visit(middle, end, depth: depth + 1)
        } else {
            unresolved += 1
            finish()
        }
    }

    private func agrees(_ probe: MathPlotPoint, _ a: MathPlotPoint, _ b: MathPlotPoint, fraction: Double) -> Bool {
        let actual = transform.project(probe)
        let expected = transform.project(.init(x: a.x + fraction * (b.x - a.x), y: a.y + fraction * (b.y - a.y)))
        return hypot(actual.x - expected.x, actual.y - expected.y) <= tolerance
    }

    private mutating func finish() {
        if line.count >= 2 { segments.append(line) }
        line = []
    }

    /// Clip a directed chord against both world axes, retaining the authored order.
    private mutating func append(_ a: MathPlotPoint, _ b: MathPlotPoint) {
        var enter = 0.0
        var leave = 1.0
        func clip(_ start: Double, _ end: Double, _ span: MathAxisSpan) -> Bool {
            if end == start { return start >= span.lower && start <= span.upper }
            let lower = (span.lower - start) / (end - start)
            let upper = (span.upper - start) / (end - start)
            enter = max(enter, min(lower, upper))
            leave = min(leave, max(lower, upper))
            return enter < leave
        }
        guard clip(a.x, b.x, transform.xSpan), clip(a.y, b.y, transform.ySpan) else { return finish() }
        func interpolate(_ f: Double) -> MathPlotPoint {
            func coordinate(_ x: Double, _ y: Double, _ bounds: MathAxisSpan) -> Double {
                min(bounds.upper, max(bounds.lower, (1 - f) * x + f * y))
            }
            return .init(x: coordinate(a.x, b.x, transform.xSpan), y: coordinate(a.y, b.y, transform.ySpan))
        }
        let start = interpolate(enter)
        let end = interpolate(leave)
        if line.last != start {
            finish()
            line.append(start)
        }
        if end != start { line.append(end) }
    }
}
