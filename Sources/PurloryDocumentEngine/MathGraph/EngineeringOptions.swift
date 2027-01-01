import Foundation

/// The plot header is the sole durable state. Domains and camera do not depend on bitmap size.
package struct EngineeringOptions: Equatable {
    package var kind: MathGraphKind?
    package var domain = MathAxisSpan(lower: 0, upper: 2 * .pi)
    package var zSpan = MathAxisSpan.standard
    package var yaw = 35.0
    package var pitch = 30.0
    package var zoom = 1.0
    package var progress = 1.0
    package var analysis = PlotAnalysis.none
    package var lower = 0.0
    package var upper = 1.0
    package var probe = 0.0
    package var point: MathPlotPoint?
    package var logX = false
    package var logY = false

    package init() {}

    package func valid(x: MathAxisSpan, y: MathAxisSpan) -> Bool {
        let base = Self()
        let type = kind ?? .cartesian
        if let point {
            guard type == .surface || type == .vector, abs(point.x) <= 1e6, abs(point.y) <= 1e6 else { return false }
        }
        guard domain.isValid, zSpan.isValid,
              (-360 ... 360).contains(yaw), (-85 ... 85).contains(pitch),
              (0.25 ... 8).contains(zoom), (0 ... 1).contains(progress),
              [lower, upper, probe].allSatisfy({ abs($0) <= 1e6 }),
              (!logX || (x.lower > 0 && log10(x.upper) - log10(x.lower) > 1e-9)),
              (!logY || (y.lower > 0 && log10(y.upper) - log10(y.lower) > 1e-9)),
              (!logX && !logY) || analysis == .none,
              type == .cartesian || (analysis == .none && !logX && !logY),
              type == .matrix || progress == 1,
              type == .surface || (zSpan == base.zSpan && yaw == base.yaw && pitch == base.pitch && zoom == 1)
        else { return false }
        return domain == base.domain || type.usesDomain
    }

    var fields: [String] {
        var result: [String] = []
        if let kind { result.append("kind=\(kind.rawValue)") }
        if kind?.usesDomain == true || domain != Self().domain { result.append("t=\(domain.encoded)") }
        if kind == .surface {
            result.append("z=\(zSpan.encoded)")
            result.append("camera=[\(decimal(yaw)),\(decimal(pitch)),\(decimal(zoom))]")
        }
        if kind == .matrix { result.append("progress=\(decimal(progress))") }
        if analysis != .none { result.append("analysis=\(analysis.rawValue)") }
        if lower != 0 || upper != 1 { result.append("bounds=[\(decimal(lower)),\(decimal(upper))]") }
        if let point { result.append("point=[\(decimal(point.x)),\(decimal(point.y))]") }
        if probe != 0 { result.append("probe=\(decimal(probe))") }
        if logX { result.append("logx=1") }
        if logY { result.append("logy=1") }
        return result
    }

    mutating func read(_ key: String, value: String) throws(MathPlotDiagnostic) -> Bool {
        switch key {
        case "kind":
            guard let kind = MathGraphKind(rawValue: value) else { throw .malformed }
            self.kind = kind
        case "analysis":
            guard let analysis = PlotAnalysis(rawValue: value) else { throw .malformed }
            self.analysis = analysis
        case "t" where value.hasPrefix("["): domain = try MathAxisSpan.parse(value[...])
        case "z" where value.hasPrefix("["): zSpan = try MathAxisSpan.parse(value[...])
        case "camera", "bounds", "point":
            guard value.first == "[", value.last == "]" else { throw .malformed }
            let parts = value.dropFirst().dropLast().split(separator: ",", omittingEmptySubsequences: false)
            guard parts.count == (key == "camera" ? 3 : 2) else { throw .malformed }
            if key == "camera" {
                yaw = try number(parts[0])
                pitch = try number(parts[1])
                zoom = try number(parts[2])
            } else if key == "point" {
                point = try .init(x: number(parts[0]), y: number(parts[1]))
            } else {
                lower = try number(parts[0])
                upper = try number(parts[1])
            }
        case "progress": progress = try number(value[...])
        case "probe": probe = try number(value[...])
        case "logx", "logy":
            guard value == "1" || value == "0" else { throw .malformed }
            if key == "logx" { logX = value == "1" } else { logY = value == "1" }
        default: return false
        }
        return true
    }
}

package extension MathGraphKind {
    var usesDomain: Bool {
        self == .parametric || self == .polar || self == .complex
    }
}

package extension EngineeringOptions {
    func sample(program: MathCompiledProgram, x: MathAxisSpan, y: MathAxisSpan, parameters: [String: Double],
                width: Int, height: Int, quality: SamplingQuality,
                cache: SpatialMeshCache? = nil) throws -> MathSampledScene {
        try Task.checkCancellation()
        guard width > 0, height > 0, x.isValid, y.isValid, valid(x: x, y: y) else {
            throw MathPlotDiagnostic.invalidRange
        }
        switch program.kind {
        case .cartesian:
            let rows = program.rows.map { row in
                var code = row.instructions
                if logX {
                    code = code.flatMap { $0 == .x ? [.constant(10), .x, .power] : [$0] }
                }
                if logY { code.append(.unary(.log)) }
                return MathCompiledRow(label: row.label, expressionSource: row.expressionSource,
                                       parameterNames: row.parameterNames, instructions: code)
            }
            let scene = try AdaptivePlotSampler.sample(
                program: logX || logY ? .init(rows: rows, sharedParameters: program.sharedParameters) : program,
                xSpan: x.display(logX), ySpan: y.display(logY), parameters: parameters, pixelWidth: width,
                pixelHeight: height, quality: quality
            )
            guard analysis != .none else { return scene }
            return try GraphAnalysis.apply(analysis, to: scene, program: program, parameters: parameters,
                                           lower: lower, upper: upper, probe: probe)
        case .data:
            return try EngineeringData.sample(program: program, xSpan: x, ySpan: y)
        case .polar, .parametric, .complex:
            let spans = Self.equalUnits(x: x, y: y, width: width, height: height)
            var scene = try ParametricSampler.sample(program: program, domain: domain, xSpan: spans.0, ySpan: spans.1,
                                                     parameters: parameters, pixelWidth: width, pixelHeight: height,
                                                     quality: quality)
            if (domain.lower ... domain.upper).contains(probe) {
                let name = program.kind == .polar ? "θ" : "t"
                let prefix = "\(name) = \(graphNumber(probe))"
                if let value = program.point(at: probe, parameters: parameters) {
                    let label = "(\(graphNumber(value.x)), \(graphNumber(value.y)))"
                    scene.summary = "\(prefix) · \(label)"
                    scene.annotations.append(.init(point: value, text: label))
                } else {
                    scene.summary = "\(prefix) · 정의되지 않은 점"
                }
            }
            return scene
        case .surface, .vector, .matrix:
            let spans = program.kind == .surface ? (x, y) : Self.equalUnits(x: x, y: y, width: width, height: height)
            return try SpatialPlotSampler.sample(program: program, xSpan: spans.0, ySpan: spans.1, zSpan: zSpan,
                                                 parameters: parameters, yaw: yaw, pitch: pitch, zoom: zoom,
                                                 progress: progress, pixelWidth: width, pixelHeight: height,
                                                 quality: quality, probe: point, cache: cache)
        }
    }

    func displayed(x: MathAxisSpan, y: MathAxisSpan, width: Int, height: Int) -> (MathAxisSpan, MathAxisSpan) {
        if width > 0, height > 0, kind?.usesDomain == true || kind == .matrix || kind == .vector {
            return Self.equalUnits(x: x, y: y, width: width, height: height)
        }
        return (x.display(logX), y.display(logY))
    }

    private static func equalUnits(x: MathAxisSpan, y: MathAxisSpan, width: Int,
                                   height: Int) -> (MathAxisSpan, MathAxisSpan) {
        let unit = max((x.upper - x.lower) / Double(width), (y.upper - y.lower) / Double(height))
        func expand(_ span: MathAxisSpan, _ size: Int) -> MathAxisSpan {
            let mid = (span.upper + span.lower) / 2
            let radius = unit * Double(size) / 2
            let candidate = MathAxisSpan(lower: mid - radius, upper: mid + radius)
            return candidate.isValid ? candidate : span
        }
        return (expand(x, width), expand(y, height))
    }
}

package extension MathAxisSpan {
    func display(_ logarithmic: Bool) -> Self {
        logarithmic ? .init(lower: log10(lower), upper: log10(upper)) : self
    }

    func linear(_ logarithmic: Bool) -> Self {
        logarithmic ? .init(lower: pow(10, lower), upper: pow(10, upper)) : self
    }
}
