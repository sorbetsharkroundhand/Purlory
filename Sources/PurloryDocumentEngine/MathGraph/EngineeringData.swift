import Foundation

/// Embedded numeric pairs only. Never interpret file paths, formulas or external references.
package enum EngineeringData {
    package static func compile(_ text: String) -> MathCompileResult? {
        let lines = text.split(whereSeparator: \.isNewline).filter { !$0.allSatisfy(\.isWhitespace) }
        guard let first = lines.first,
              first.trimmingCharacters(in: .whitespaces).lowercased() == "csv" else { return nil }
        func invalid(_ line: Substring) -> MathCompileResult {
            .unsupported(reason: .init(code: .invalidCSV, range: NSRange(line.startIndex ..< line.endIndex, in: text)))
        }
        var points: [MathPlotPoint] = []
        for (index, line) in lines.dropFirst().enumerated() {
            let pair = line.split(separator: ",", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            if index == 0, pair.map({ $0.lowercased() }) == ["x", "y"] { continue }
            guard pair.count == 2, let x = try? number(pair[0][...]), let y = try? number(pair[1][...]) else {
                return invalid(line)
            }
            points.append(.init(x: x, y: y))
        }
        guard points.count >= 2 else { return invalid(first) }
        let rows = ["잔차", "선형 회귀"].map {
            MathCompiledRow(label: $0, expressionSource: $0, parameterNames: [], instructions: [.constant(0)])
        }
        return .compiled(.init(rows: rows, sharedParameters: [], kind: .data, observations: points))
    }

    package static func sample(program: MathCompiledProgram, xSpan: MathAxisSpan,
                               ySpan: MathAxisSpan) throws -> MathSampledScene {
        try Task.checkCancellation()
        let points = program.observations
        let count = Double(points.count)
        var scene = MathSampledScene(
            xSpan: xSpan,
            ySpan: ySpan,
            quality: .settled,
            curves: [],
            evaluationsUsed: 0,
            instructionsUsed: 0,
            invalidEvaluations: 0,
            unresolvedIntervals: 0,
            budgetExhausted: false
        )
        guard xSpan.isValid, ySpan.isValid else { return scene }
        scene.annotations = points
            .filter { (xSpan.lower ... xSpan.upper).contains($0.x) && (ySpan.lower ... ySpan.upper).contains($0.y) }
            .map { .init(
                point: $0,
                text: ""
            ) }
        scene.summary = "측정값 \(points.count)개 · 선형 회귀 계산 불가"
        guard count >= 2, let first = points.first, points.contains(where: { $0.x != first.x }) else { return scene }
        // The mean of adjacent doubles can round to either endpoint. Keep offsets until rendering.
        let dxMean = points.reduce(0) { $0 + ($1.x - first.x) / count }
        let dyMean = points.reduce(0) { $0 + ($1.y - first.y) / count }
        func centeredX(_ x: Double) -> Double {
            (x - first.x) - dxMean
        }
        func centeredY(_ y: Double) -> Double {
            (y - first.y) - dyMean
        }
        var xx = 0.0, xy = 0.0, yy = 0.0
        for point in points {
            let x = centeredX(point.x), y = centeredY(point.y)
            xx += x * x
            xy += x * y
            yy += y * y
        }
        let slope = xy / xx
        guard xx.isFinite, yy.isFinite, slope.isFinite else { return scene }
        func fitted(_ x: Double) -> MathPlotPoint {
            .init(x: x, y: first.y + dyMean.addingProduct(slope, centeredX(x)))
        }
        var sum = 0.0
        var residuals: [[MathPlotPoint]] = []
        for point in points {
            try Task.checkCancellation()
            let predicted = fitted(point.x)
            let delta = centeredY(point.y).addingProduct(-slope, centeredX(point.x))
            sum += delta * delta
            if point.x >= xSpan.lower, point.x <= xSpan.upper, let (a, b) = ySpan.clipY(point, predicted) {
                residuals.append([a, b])
            }
        }
        let intercept = first.y.addingProduct(-slope, first.x) + dyMean.addingProduct(-slope, dxMean)
        guard sum.isFinite, intercept.isFinite else { return scene }
        let fit = ySpan.clipY(fitted(xSpan.lower), fitted(xSpan.upper))
        scene.curves = [
            .init(id: 0, label: "잔차", segments: residuals),
            .init(id: 1, label: "선형 회귀", segments: fit.map { [[$0.0, $0.1]] } ?? [])
        ]
        let r2 = yy > 0 ? graphNumber(1 - sum / yy) : "정의되지 않음"
        let sign = intercept < 0 ? "−" : "+"
        scene.summary = "측정값 \(points.count)개 · y = \(graphNumber(slope))x \(sign) \(graphNumber(abs(intercept))) · R² \(r2) · RMSE \(graphNumber(sqrt(sum / count)))"
        return scene
    }
}

func graphNumber(_ number: Double) -> String {
    guard number.isFinite else { return "정의되지 않음" }
    return String(format: "%.7g", number == 0 ? 0 : number)
}
