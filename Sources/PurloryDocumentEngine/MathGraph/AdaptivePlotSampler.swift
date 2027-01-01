import Foundation

package enum SamplingQuality: Equatable {
    case moving, settled

    var evaluationLimit: Int {
        self == .moving ? 8192 : 32768
    }

    var errorInPixels: Double {
        self == .moving ? 1 : 0.5
    }
}

package struct MathPlotPoint: Equatable {
    package let x: Double
    package let y: Double

    package init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// Use top-left coordinates for both fractional canvas points and physical pixels.
package struct MathPlotTransform {
    let xSpan: MathAxisSpan
    let ySpan: MathAxisSpan
    let yScale: Double
    private let xScale: Double

    package init?(xSpan: MathAxisSpan, ySpan: MathAxisSpan, pixelWidth: Int, pixelHeight: Int) {
        self.init(xSpan: xSpan, ySpan: ySpan, width: Double(pixelWidth), height: Double(pixelHeight))
    }

    package init?(xSpan: MathAxisSpan, ySpan: MathAxisSpan, width: Double, height: Double) {
        guard xSpan.isValid, ySpan.isValid, width.isFinite, height.isFinite,
              width > 0, height > 0 else { return nil }
        self.xSpan = xSpan
        self.ySpan = ySpan
        xScale = width / (xSpan.upper - xSpan.lower)
        yScale = height / (ySpan.upper - ySpan.lower)
    }

    package func project(_ point: MathPlotPoint) -> MathPlotPoint {
        .init(x: (point.x - xSpan.lower) * xScale, y: (ySpan.upper - point.y) * yScale)
    }

    package func unproject(_ pixel: MathPlotPoint) -> MathPlotPoint {
        .init(x: xSpan.lower + pixel.x / xScale, y: ySpan.upper - pixel.y / yScale)
    }
}

package struct MathSampledCurve: Equatable {
    package let id: Int
    package let label: String
    package let segments: [[MathPlotPoint]]
}

package struct PlotFace: Equatable {
    package let points: [MathPlotPoint]
    package let shade: Double
}

package struct PlotAnnotation: Equatable {
    package let point: MathPlotPoint
    package let text: String
}

package struct MathSampledScene: Equatable {
    package var xSpan: MathAxisSpan
    package var ySpan: MathAxisSpan
    package var quality: SamplingQuality
    package var curves: [MathSampledCurve]
    package var evaluationsUsed: Int
    package var instructionsUsed: Int
    package var invalidEvaluations: Int
    package var unresolvedIntervals: Int
    package var budgetExhausted: Bool

    package var faces: [PlotFace] = []
    package var annotations: [PlotAnnotation] = []
    package var summary: String = ""

    package var isTruncated: Bool {
        budgetExhausted || unresolvedIntervals > 0
    }
}

package enum AdaptivePlotSampler {
    package static func sample(program: MathCompiledProgram, xSpan: MathAxisSpan, ySpan: MathAxisSpan,
                               parameters: [String: Double], pixelWidth: Int, pixelHeight: Int,
                               quality: SamplingQuality) throws -> MathSampledScene {
        try Task.checkCancellation()
        var curves: [MathSampledCurve] = []
        var evaluations = 0
        var instructions = 0
        var invalid = 0
        var unresolved = 0
        var exhausted = false
        if let transform = MathPlotTransform(
            xSpan: xSpan, ySpan: ySpan, pixelWidth: pixelWidth, pixelHeight: pixelHeight
        ) {
            for (id, row) in program.rows.enumerated() {
                try Task.checkCancellation()
                // Reserve equal shares, including the instruction allowance for long rows.
                let evaluationLimit = quality.evaluationLimit / program.rows.count
                let cost = row.instructions.count
                let limit = min(evaluationLimit, evaluationLimit * 32 / cost)
                var sampler = CurveSampler(
                    row: row, parameters: parameters, transform: transform, quality: quality, limit: limit,
                    repeatedInput: row.instructions.filter { $0 == .x }.count > 1
                )
                let segments = try sampler.sample(pixelWidth: pixelWidth)
                curves.append(.init(id: id, label: row.label, segments: segments))
                evaluations += sampler.used
                instructions += sampler.used * cost
                invalid += sampler.invalid
                unresolved += sampler.unresolved
                exhausted = exhausted || sampler.exhausted
            }
        }
        try Task.checkCancellation()
        return MathSampledScene(
            xSpan: xSpan, ySpan: ySpan, quality: quality, curves: curves,
            evaluationsUsed: evaluations, instructionsUsed: instructions, invalidEvaluations: invalid,
            unresolvedIntervals: unresolved, budgetExhausted: exhausted
        )
    }
}

private struct CurveSampler {
    let row: MathCompiledRow
    let parameters: [String: Double]
    let transform: MathPlotTransform
    let quality: SamplingQuality
    let limit: Int
    let repeatedInput: Bool

    var used = 0
    var invalid = 0
    var unresolved = 0
    var exhausted = false
    var segments: [[MathPlotPoint]] = []
    var line: [MathPlotPoint] = []

    /// Both interval and scalar passes reserve the full VM cost, even on early exit.
    private struct OutOfBudget: Error {}

    private mutating func charge() throws {
        guard used < limit else { throw OutOfBudget() }
        used += 1
    }

    private mutating func point(_ x: Double) throws -> MathPlotPoint {
        try charge()
        let y = row.evaluate(x: x, parameters: parameters)
        if !y.isFinite { invalid += 1 }
        return MathPlotPoint(x: x, y: y)
    }

    mutating func sample(pixelWidth: Int) throws -> [[MathPlotPoint]] {
        // One cell per four pixels, leaving room for adaptive probes on long programs.
        let cells = max(1, min(limit / (repeatedInput ? 16 : 8), (pixelWidth - 1) / 4 + 1))
        let width = Double(pixelWidth)
        do {
            var left = try point(transform.xSpan.lower)
            for index in 1 ... cells {
                let pixel = MathPlotPoint(x: width * Double(index) / Double(cells), y: 0)
                let x = index == cells ? transform.xSpan.upper : transform.unproject(pixel).x
                let right = try point(x)
                try visit(left, right, depth: 0)
                left = right
            }
        } catch is OutOfBudget {
            exhausted = true
            unresolved += 1
        }
        finishLine()
        return segments
    }

    /// Depth-first traversal bounds the call stack to 13 levels and emits points in x order.
    private mutating func visit(_ left: MathPlotPoint, _ right: MathPlotPoint, depth: Int) throws {
        try Task.checkCancellation()
        let midX = left.x + (right.x - left.x) * 0.5
        guard left.x < midX, midX < right.x else {
            unresolved += 1
            finishLine()
            return
        }
        try charge()
        var enclosure: Bounds?
        do {
            let bounds = try row.bounds(from: left.x, through: right.x, parameters: parameters)
            if bounds.hi < transform.ySpan.lower || bounds.lo > transform.ySpan.upper {
                finishLine()
                return
            }
            if left.y.isFinite, right.y.isFinite { enclosure = bounds }
        } catch DomainIssue.invalid {
            finishLine()
            return
        } catch DomainIssue.uncertain {
            // A possible domain boundary or aliased period requires subdivision.
        }
        let middle = try point(midX)
        if let enclosure, middle.y.isFinite,
           try agreesWithChord(left, middle, right, enclosure: enclosure, depth: depth) {
            appendClipped(left, middle)
            appendClipped(middle, right)
        } else if depth < 12 {
            try visit(left, middle, depth: depth + 1)
            try visit(middle, right, depth: depth + 1)
        } else {
            unresolved += 1
            finishLine()
        }
    }

    private mutating func agreesWithChord(_ a: MathPlotPoint, _ mid: MathPlotPoint,
                                          _ b: MathPlotPoint, enclosure: Bounds, depth: Int) throws -> Bool {
        // The operator bounds still intersect the viewport. If both proposed
        // chords miss it, subdivide to look for a narrow visible peak.
        guard max(a.y, mid.y, b.y) >= transform.ySpan.lower,
              min(a.y, mid.y, b.y) <= transform.ySpan.upper else { return false }
        // Quarter probes catch inflections that happen to coincide with the midpoint.
        let tolerance = 0.8 * quality.errorInPixels / transform.yScale
        var lo = min(a.y, b.y)
        var hi = max(a.y, b.y)
        for t in [0.5, 0.25, 0.75] {
            let probe = t == 0.5 ? mid : try point(a.x + t * (b.x - a.x))
            let expected = (1 - t) * a.y + t * b.y
            guard abs(probe.y - expected) <= tolerance else { return false }
            lo = min(lo, probe.y)
            hi = max(hi, probe.y)
        }
        // Look beyond apparently flat probes for a missed peak or trough.
        // Repeated x operands (e.g. x - x) can exaggerate both extremes.
        // Give that ambiguous signal one extra split, then rely on the probes.
        let below = enclosure.lo < lo - tolerance
        let above = enclosure.hi > hi + tolerance
        if repeatedInput, below, above, depth > 0 { return true }
        return !below && !above
    }

    private mutating func finishLine() {
        if line.count >= 2 { segments.append(line) }
        line = []
    }

    /// All x coordinates are inside the viewport. Clip the accepted chord in world y.
    private mutating func appendClipped(_ a: MathPlotPoint, _ b: MathPlotPoint) {
        let span = transform.ySpan
        guard max(a.y, b.y) >= span.lower, min(a.y, b.y) <= span.upper else {
            finishLine()
            return
        }
        func clip(_ point: MathPlotPoint) -> MathPlotPoint {
            let y = min(span.upper, max(span.lower, point.y))
            guard point.y != y else { return point }
            // A tiny y range can round both intersection fractions to the same
            // value. Interpolate around the zero crossing when the chord spans it.
            let dx = b.x - a.x
            let x: Double
            if a.y.sign != b.y.sign {
                // Power-of-two scaling keeps the determinant finite without
                // rounding the ratio before subtracting nearly equal products.
                let scale = max(abs(a.y), abs(b.y)).binade
                let ay = a.y / scale
                let by = b.y / scale
                let product = b.x * ay
                let determinant = (-product).addingProduct(a.x, by) + product.addingProduct(-b.x, ay)
                x = determinant.addingProduct(y / scale, dx) / (by - ay)
            } else if abs(y - a.y) < abs(y - b.y) {
                x = a.x + ((y - a.y) / (b.y - a.y)) * dx
            } else {
                x = b.x + ((y - b.y) / (b.y - a.y)) * dx
            }
            return MathPlotPoint(x: min(b.x, max(a.x, x)), y: y)
        }
        let start = clip(a)
        let end = clip(b)
        guard start.x < end.x else {
            if start.y != end.y {
                unresolved += 1
                finishLine()
            }
            return
        }
        if line.last != start {
            finishLine()
            line.append(start)
        }
        line.append(end)
    }
}

enum DomainIssue: Error {
    case invalid, uncertain
}

/// Enclose each intermediate operand over a cell. Dependency between operands is
/// intentionally lost, so an enclosure containing a hole is a reason to refine,
/// not a proof of discontinuity.
struct Bounds {
    let lo: Double
    let hi: Double

    init(_ a: Double, _ b: Double) {
        lo = min(a, b)
        hi = max(a, b)
    }

    var includesZero: Bool {
        lo <= 0 && hi >= 0
    }

    func applying(_ operation: MathInstruction, _ rhs: Self) throws -> Self {
        switch operation {
        case .add: return Self(lo + rhs.lo, hi + rhs.hi)
        case .subtract: return Self(lo - rhs.hi, hi - rhs.lo)
        case .divide where rhs.includesZero:
            throw rhs.lo == rhs.hi ? DomainIssue.invalid : DomainIssue.uncertain
        case .power:
            if includesZero, rhs.lo <= 0 {
                throw lo == hi && rhs.hi <= 0 ? DomainIssue.invalid : DomainIssue.uncertain
            }
            if lo < 0, rhs.lo != rhs.hi || rhs.lo.rounded() != rhs.lo {
                // Negative bases require an integer exponent. Skip only cells that cannot contain one.
                if hi < 0, ceil(rhs.lo) > floor(rhs.hi) { throw DomainIssue.invalid }
                throw DomainIssue.uncertain
            }
        default: break
        }
        // Products, quotients and real powers attain extrema at corners,
        // plus the interior zero for an even positive power.
        let a = operation.apply(lo, rhs.lo)
        let b = operation.apply(lo, rhs.hi)
        let c = operation.apply(hi, rhs.lo)
        let d = operation.apply(hi, rhs.hi)
        var minimum = min(a, b, c, d)
        if operation == .power, includesZero { minimum = min(minimum, 0) }
        return Self(minimum, max(a, b, c, d))
    }

    func applying(_ op: MathUnaryOperation, surface: Bool = false) throws -> Self {
        switch op {
        case .sqrt:
            if hi < 0 { throw DomainIssue.invalid }
            if lo < 0 { throw DomainIssue.uncertain }
        case .ln, .log:
            if hi <= 0 { throw DomainIssue.invalid }
            if lo <= 0 { throw DomainIssue.uncertain }
        case .arcsin, .arccos:
            if hi < -1 || lo > 1 { throw DomainIssue.invalid }
            if lo < -1 || hi > 1 { throw DomainIssue.uncertain }
        case .absolute where includesZero: return Self(0, max(-lo, hi))
        case .sin, .cos, .tan:
            // Surface cells have a fixed mesh. Bound a wide continuous phase instead of dropping the face.
            if surface, op != .tan, hi - lo > .pi / 2 { return Self(-1, 1) }
            return try periodic(op)
        default: break
        }
        return Self(op.apply(lo), op.apply(hi))
    }

    private func periodic(_ op: MathUnaryOperation) throws -> Self {
        // Restrict the phase excursion even if every probe hits the same value.
        guard hi - lo <= .pi / 2 else { throw DomainIssue.uncertain }
        let start = op.apply(lo)
        let end = op.apply(hi)
        if op == .tan {
            // A continuous tangent is increasing over this ordered argument interval.
            guard start.isFinite, end.isFinite, start <= end else { throw DomainIssue.uncertain }
            return Self(start, end)
        }
        let derivative: MathUnaryOperation = op == .sin ? .cos : .sin
        if derivative.apply(lo).sign != derivative.apply(hi).sign {
            return start < 0 ? Self(-1, max(start, end)) : Self(min(start, end), 1)
        }
        return Self(start, end)
    }
}

extension MathCompiledRow {
    func bounds(from left: Double, through right: Double, parameters: [String: Double],
                yBounds: Bounds? = nil) throws -> Bounds {
        // Same bounded operand stack as evaluate(x:parameters:).
        try withUnsafeTemporaryAllocation(of: Bounds.self, capacity: 128) { stack in
            var top = -1
            for instruction in instructions {
                switch instruction {
                case .constant(let value):
                    top += 1
                    stack[top] = Bounds(value, value)
                case .x:
                    top += 1
                    stack[top] = Bounds(left, right)
                case .parameter(let index):
                    if parameterNames[index] == "y", let yBounds {
                        top += 1
                        stack[top] = yBounds
                        continue
                    }
                    guard let value = parameters[parameterNames[index]], value.isFinite else {
                        throw DomainIssue.invalid
                    }
                    top += 1
                    stack[top] = Bounds(value, value)
                case .negate: stack[top] = Bounds(-stack[top].hi, -stack[top].lo)
                case .unary(let op): stack[top] = try stack[top].applying(op, surface: yBounds != nil)
                case .add, .subtract, .multiply, .divide, .power:
                    top -= 1
                    stack[top] = try stack[top].applying(instruction, stack[top + 1])
                }
                let range = stack[top]
                guard range.lo.isFinite, range.hi.isFinite else {
                    throw range.lo == range.hi ? DomainIssue.invalid : DomainIssue.uncertain
                }
            }
            return stack[0]
        }
    }
}
