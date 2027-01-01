import Foundation
import os
import simd

package enum SpatialPlotSampler {
    package static func sample(program: MathCompiledProgram, xSpan: MathAxisSpan, ySpan: MathAxisSpan,
                               zSpan: MathAxisSpan, parameters: [String: Double], yaw: Double, pitch: Double,
                               zoom: Double, progress: Double, pixelWidth: Int, pixelHeight: Int,
                               quality: SamplingQuality, probe: MathPlotPoint? = nil,
                               cache: SpatialMeshCache? = nil) throws -> MathSampledScene {
        try Task.checkCancellation()
        guard let transform = MathPlotTransform(xSpan: xSpan, ySpan: ySpan, pixelWidth: pixelWidth,
                                                pixelHeight: pixelHeight), zSpan.isValid,
            (0 ... 1).contains(progress), yaw.isFinite, (-85 ... 85).contains(pitch), (0.25 ... 8).contains(zoom)
        else { throw MathPlotDiagnostic.invalidRange }
        var scene = MathSampledScene(xSpan: xSpan, ySpan: ySpan, quality: quality, curves: [], evaluationsUsed: 0,
                                     instructionsUsed: 0, invalidEvaluations: 0, unresolvedIntervals: 0,
                                     budgetExhausted: false)
        switch program.kind {
        case .surface where program.rows.count == 1:
            let camera = SurfaceCamera(transform: transform, zSpan: zSpan, yaw: yaw, pitch: pitch, zoom: zoom,
                                       width: Double(pixelWidth), height: Double(pixelHeight))
            try camera.draw(program: program, parameters: parameters, probe: probe, cache: cache, scene: &scene)
        case .vector where program.rows.count == 2:
            try field(program, parameters: parameters, transform: transform, probe: probe, scene: &scene)
        case .matrix where program.rows.count == 4:
            matrix(program, parameters: parameters, transform: transform, progress: progress, scene: &scene)
        default: throw MathPlotDiagnostic.malformed
        }
        try Task.checkCancellation()
        return scene
    }

    private static func step(_ minimum: Double) -> Double {
        let base = pow(10, floor(log10(minimum)))
        return base * ([1.0, 2, 5, 10].first { $0 * base >= minimum } ?? 10)
    }

    private static func field(_ program: MathCompiledProgram, parameters: [String: Double],
                              transform: MathPlotTransform, probe: MathPlotPoint?,
                              scene: inout MathSampledScene) throws {
        let cost = program.rows.reduce(0) { $0 + $1.instructions.count }
        let cap = min(scene.quality == .moving ? 512 : 1024, scene.quality.evaluationLimit * 32 / max(1, cost))
        let x = scene.xSpan, y = scene.ySpan
        var spacing = step(max(40 / transform.yScale, (y.upper - y.lower) / 10))
        // Include both edges in the upper bound. Never convert unbounded grid indices to Int.
        while ((x.upper - x.lower) / spacing + 1) * ((y.upper - y.lower) / spacing + 1) > Double(cap) {
            spacing = step(spacing * 1.5)
        }
        func ticks(_ span: MathAxisSpan) -> [Double] {
            let first = ceil(span.lower / spacing)
            let count = min(cap, max(0, Int(floor(span.upper / spacing) - first) + 1))
            return (0 ..< count).map { (first + Double($0)) * spacing }
        }
        let xs = ticks(x)
        var segments: [[MathPlotPoint]] = []
        var reading = ""
        var total = 0
        for y in ticks(y) {
            try Task.checkCancellation()
            for x in xs where total < cap {
                total += 1
                let point = MathPlotPoint(x: x, y: y)
                guard let value = program.vector(at: point, parameters: parameters) else {
                    scene.invalidEvaluations += 1
                    continue
                }
                let length = hypot(value.x, value.y)
                if reading.isEmpty || (x == spacing && y == 0) {
                    reading = "F(\(short(x)), \(short(y))) = (\(short(value.x)), \(short(value.y))) · |F| = \(short(length))"
                }
                if length == 0 {
                    let radius = spacing * 0.045
                    segments.append((0 ... 12).map { index in
                        let angle = Double(index) * .pi / 6
                        return .init(x: x + radius * cos(angle), y: y + radius * sin(angle))
                    })
                } else {
                    let scale = 0.74 * min(length, spacing) / length
                    let tip = MathPlotPoint(x: x + scale * value.x, y: y + scale * value.y)
                    segments += arrow(from: point, to: tip, head: spacing * 0.19)
                }
            }
        }
        if let probe {
            total += 1
            if let value = program.vector(at: probe, parameters: parameters) {
                reading = "F(\(short(probe.x)), \(short(probe.y))) = (\(short(value.x)), \(short(value.y))) · |F| = \(short(hypot(value.x, value.y)))"
                scene.annotations.append(.init(point: probe, text: "F"))
            } else {
                scene.invalidEvaluations += 1
                reading = "정의되지 않은 점"
            }
        }
        scene.summary = reading.isEmpty ? "표시할 벡터가 없습니다" : "\(reading) · 길이 0.74× (최대 \(short(0.74 * spacing)))"
        scene.curves = [.init(id: 0, label: program.rows[0].label, segments: segments)]
        scene.evaluationsUsed = 2 * total
        scene.instructionsUsed = cost * total
    }

    private static func arrow(from start: MathPlotPoint, to end: MathPlotPoint, head: Double) -> [[MathPlotPoint]] {
        let dx = end.x - start.x, dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length.isFinite, length > 0 else { return [] }
        let factor = min(0.33, head / length)
        func wing(_ side: Double) -> MathPlotPoint {
            .init(x: end.x - factor * (dx + side * dy), y: end.y - factor * (dy - side * dx))
        }
        return [[start, end], [wing(0.55), end, wing(-0.55)]]
    }

    private static func matrix(_ program: MathCompiledProgram, parameters: [String: Double],
                               transform: MathPlotTransform, progress: Double, scene: inout MathSampledScene) {
        let values = program.rows.map { $0.evaluate(x: 0, parameters: parameters) }
        scene.evaluationsUsed = 4
        scene.instructionsUsed = program.rows.reduce(0) { $0 + $1.instructions.count }
        guard values.allSatisfy({ abs($0) < 1e150 }) else {
            scene.invalidEvaluations = 1
            scene.summary = "행렬 성분을 확인하세요"
            return
        }
        let a = values[0], b = values[1], c = values[2], d = values[3]
        let norm = hypot(a, c)
        let linear = norm <= 1e-12 * max(1, hypot(b, d))
        let s = progress
        let u: MathPlotPoint, v: MathPlotPoint
        if s == 1 || s == 0 || linear {
            u = .init(x: (1 - s) + s * a, y: s * c)
            v = .init(x: s * b, y: (1 - s) + s * d)
        } else {
            // QR interpolation preserves rotations, including the positive half-turn tie.
            let angle = s * (c == 0 && a < 0 ? .pi : atan2(c, a))
            let r = 1 - s + s * norm
            let p = s * (a * b + c * d) / norm
            let q = 1 - s + s * (a * d - b * c) / norm
            u = .init(x: r * cos(angle), y: r * sin(angle))
            v = .init(x: p * cos(angle) - q * sin(angle), y: p * sin(angle) + q * cos(angle))
        }
        let determinant = u.x * v.y - u.y * v.x
        let size = max(abs(u.x), abs(u.y), abs(v.x), abs(v.y))
        let singular = abs(determinant) <= 1e-12 * size * size
        let state = singular ? "특이" : (determinant < 0 ? "방향 반전" : "방향 유지")
        let det = short(determinant)
        scene.summary = "det = \(det) · 넓이 \(short(abs(determinant))) · \(state)" + (linear ? " · 선형 보간" : "")
        let origin = MathPlotPoint(x: 0, y: 0)
        let head = 9 / transform.yScale
        let grid = transformedGrid(u: u, v: v, transform: transform, singular: singular)
        let square = [origin, u, .init(x: u.x + v.x, y: u.y + v.y), v, origin]
        scene.curves = [
            .init(id: 0, label: "e₁", segments: arrow(from: origin, to: u, head: head)),
            .init(id: 1, label: "e₂", segments: arrow(from: origin, to: v, head: head)),
            .init(id: 2, label: "격자", segments: grid),
            .init(id: 3, label: "단위 정사각형", segments: [square])
        ]
        if !singular {
            scene.faces = [.init(points: Array(square.dropLast()), shade: determinant > 0 ? 1 : 0)]
        }
        scene.annotations = [.init(point: u, text: "e₁"), .init(point: v, text: "e₂")]
    }

    private static func transformedGrid(u: MathPlotPoint, v: MathPlotPoint, transform: MathPlotTransform,
                                        singular: Bool) -> [[MathPlotPoint]] {
        let x = transform.xSpan, y = transform.ySpan
        let radius = hypot(max(abs(x.lower), abs(x.upper)), max(abs(y.lower), abs(y.upper)))
        let spacing = step(max(30 / transform.yScale, radius / 9))
        let count = Int(ceil(radius / spacing))
        var grid: [[MathPlotPoint]] = []
        for (base, direction) in [(u, v), (v, u)] {
            guard direction.x != 0 || direction.y != 0 else { continue }
            for index in -count ... count where !singular || index == 0 {
                let k = Double(index) * spacing
                var lo = -Double.infinity, hi = Double.infinity
                func clip(_ start: Double, _ delta: Double, _ span: MathAxisSpan) -> Bool {
                    if delta == 0 { return (span.lower ... span.upper).contains(start) }
                    let first = (span.lower - start) / delta, last = (span.upper - start) / delta
                    lo = max(lo, min(first, last))
                    hi = min(hi, max(first, last))
                    return lo < hi
                }
                guard clip(k * base.x, direction.x, x), clip(k * base.y, direction.y, y),
                      lo.isFinite, hi.isFinite else { continue }
                grid.append([lo, hi].map { t in
                    .init(x: min(x.upper, max(x.lower, k * base.x + t * direction.x)),
                          y: min(y.upper, max(y.lower, k * base.y + t * direction.y)))
                })
            }
            if singular { break }
        }
        return grid
    }
}

package extension MathCompiledProgram {
    func surfaceValue(at point: MathPlotPoint, parameters: [String: Double]) -> Double? {
        guard kind == .surface, rows.count == 1, point.y.isFinite else { return nil }
        var inputs = parameters
        inputs["y"] = point.y
        let z = rows[0].evaluate(x: point.x, parameters: inputs)
        return z.isFinite ? z : nil
    }

    func vector(at point: MathPlotPoint, parameters: [String: Double]) -> MathPlotPoint? {
        guard kind == .vector, rows.count == 2, point.y.isFinite else { return nil }
        var inputs = parameters
        inputs["y"] = point.y
        let p = rows[0].evaluate(x: point.x, parameters: inputs)
        let q = rows[1].evaluate(x: point.x, parameters: inputs)
        guard hypot(p, q).isFinite else { return nil }
        return .init(x: p, y: q)
    }
}

private func short(_ value: Double) -> String {
    String(format: "%.4g", value == 0 ? 0 : value)
}

/// Owned by a single graph worker. Camera and bitmap size do not invalidate domain geometry.
package final class SpatialMeshCache: Sendable {
    fileprivate struct Key: Equatable {
        let row: MathCompiledRow
        let parameters: [String: Double]
        let x: MathAxisSpan
        let y: MathAxisSpan
        let z: MathAxisSpan
        let quality: SamplingQuality
    }

    fileprivate struct Face {
        let points: [SIMD3<Double>]
        let center: SIMD3<Double>
        let shade: Double
    }

    fileprivate struct Mesh {
        let key: Key
        let faces: [Face]
        let invalid: Int
    }

    fileprivate let mesh = OSAllocatedUnfairLock<Mesh?>(initialState: nil)

    package init() {}
}

private struct SurfaceCamera {
    typealias Vertex = SIMD3<Double>
    let transform: MathPlotTransform
    let zSpan: MathAxisSpan
    let yaw: Double
    let pitch: Double
    let zoom: Double
    let width: Double
    let height: Double

    func draw(program: MathCompiledProgram, parameters: [String: Double], probe: MathPlotPoint?,
              cache: SpatialMeshCache?, scene: inout MathSampledScene) throws {
        let row = program.rows[0]
        var n = scene.quality == .moving ? 32 : 64
        let limit = scene.quality.evaluationLimit
        let cost = row.instructions.count
        while (n + 1) * (n + 1) + n * n + 1 > min(limit, limit * 32 / max(1, cost)) {
            n /= 2
        }
        let x = transform.xSpan, y = transform.ySpan
        let widthX = x.upper - x.lower, widthY = y.upper - y.lower
        let widthZ = zSpan.upper - zSpan.lower
        let az = yaw.remainder(dividingBy: 360) * .pi / 180, el = pitch.remainder(dividingBy: 360) * .pi / 180
        let ca = cos(az), sa = sin(az), ce = cos(el), se = sin(el)
        let scale = min(width / 3.2, height / 2.85) * zoom
        /// A right-handed, z-up world with the camera looking along +y at zero yaw.
        func project(_ vertex: Vertex) -> MathPlotPoint {
            let horizontal = ca * vertex.x + sa * vertex.y
            let vertical = se * (ca * vertex.y - sa * vertex.x) + ce * vertex.z
            return transform.unproject(.init(x: width / 2 + scale * horizontal, y: height / 2 - scale * vertical))
        }
        func depth(_ v: Vertex) -> Double {
            ce * (sa * v.x - ca * v.y) + se * v.z
        }
        func axisOrigin(_ span: MathAxisSpan, _ half: Double) -> Double {
            half * min(1, max(-1, -(span.upper + span.lower) / (span.upper - span.lower)))
        }
        let origin = Vertex(axisOrigin(x, 1), axisOrigin(y, 1), axisOrigin(zSpan, 0.7))
        let axes = [Vertex(1, 0, 0), Vertex(0, 1, 0), Vertex(0, 0, 0.7)]
        var lines: [[MathPlotPoint]] = []
        for (index, name) in ["x", "y", "z"].enumerated() {
            var anchor = origin
            anchor[index] = 0
            let axis = axes[index]
            lines.append([project(anchor - axis), project(anchor + axis * 1.1)])
            scene.annotations.append(.init(point: project(anchor + axis * 1.2), text: name))
        }
        scene.curves = [.init(id: 0, label: "x, y, z", segments: lines)]
        let key = SpatialMeshCache.Key(row: row, parameters: parameters, x: x, y: y, z: zSpan, quality: scene.quality)
        let mesh: SpatialMeshCache.Mesh
        if let existing = cache?.mesh.withLock({ $0 }), existing.key == key {
            mesh = existing
            scene.invalidEvaluations = existing.invalid
        } else {
            mesh = try buildMesh(key: key, n: n, scene: &scene)
            try Task.checkCancellation()
            cache?.mesh.withLock { $0 = mesh }
        }
        let ordered = mesh.faces.map { (depth($0.center), $0) }.sorted { $0.0 < $1.0 }
        try Task.checkCancellation()
        scene.faces = ordered.map { _, face in .init(points: face.points.map(project), shade: face.shade) }
        scene.summary = mesh.faces.isEmpty ? "범위 안에 표시할 곡면이 없습니다" :
            "방위각 \(short(yaw))° · 고도 \(short(pitch))° · \(short(zoom))× · z \(zSpan.encoded)"
        if let probe, (x.lower ... x.upper).contains(probe.x), (y.lower ... y.upper).contains(probe.y) {
            scene.evaluationsUsed += 1
            if let z = program.surfaceValue(at: probe, parameters: parameters) {
                let label = "(\(short(probe.x)), \(short(probe.y)), \(short(z)))"
                if (zSpan.lower ... zSpan.upper).contains(z) {
                    let vertex = Vertex((probe.x - x.lower) / widthX * 2 - 1, (probe.y - y.lower) / widthY * 2 - 1,
                                        ((z - zSpan.lower) / widthZ - 0.5) * 1.4)
                    scene.annotations.append(.init(point: project(vertex), text: label))
                    scene.summary += " · \(label)"
                } else {
                    scene.summary += " · \(label) 범위 밖"
                }
            } else {
                scene.invalidEvaluations += 1
                scene.summary += " · 정의되지 않은 점"
            }
        }
        scene.instructionsUsed = scene.evaluationsUsed * cost
    }

    private func buildMesh(key: SpatialMeshCache.Key, n: Int, scene: inout MathSampledScene) throws -> SpatialMeshCache
        .Mesh {
        let x = key.x, y = key.y, row = key.row, parameters = key.parameters
        let widthX = x.upper - x.lower, widthY = y.upper - y.lower, widthZ = zSpan.upper - zSpan.lower
        var vertices: [Vertex] = []
        var inputs = parameters
        let step = 2 / Double(n)
        for j in 0 ... n {
            try Task.checkCancellation()
            inputs["y"] = y.lower + Double(j) / Double(n) * widthY
            for i in 0 ... n {
                let z = row.evaluate(x: x.lower + Double(i) / Double(n) * widthX, parameters: inputs)
                if !z.isFinite { scene.invalidEvaluations += 1 }
                vertices.append(Vertex(Double(i) * step - 1, Double(j) * step - 1,
                                       ((z - zSpan.lower) / widthZ - 0.5) * 1.4))
            }
        }
        scene.evaluationsUsed = vertices.count
        var faces: [SpatialMeshCache.Face] = []
        faces.reserveCapacity(2 * n * n)
        for j in 0 ..< n {
            try Task.checkCancellation()
            let y0 = y.lower + Double(j) / Double(n) * widthY
            let y1 = y.lower + Double(j + 1) / Double(n) * widthY
            for i in 0 ..< n {
                let k = j * (n + 1) + i
                let a = vertices[k], b = vertices[k + 1], c = vertices[k + n + 2], d = vertices[k + n + 1]
                guard a.z.isFinite, b.z.isFinite, c.z.isFinite, d.z.isFinite else { continue }
                // Enclose both inputs, including off-grid poles between finite corners.
                scene.evaluationsUsed += 1
                let x0 = x.lower + Double(i) / Double(n) * widthX
                let x1 = x.lower + Double(i + 1) / Double(n) * widthX
                guard (try? row.bounds(from: x0, through: x1, parameters: parameters, yBounds: Bounds(y0, y1))) != nil
                else { continue }
                for triangle in [[a, b, c], [a, c, d]] {
                    let poly = clipped(clipped(triangle, at: -0.7), at: 0.7)
                    guard poly.count >= 3 else { continue }
                    let p = poly[1] - poly[0], q = poly[2] - poly[0]
                    let normal = simd_cross(p, q)
                    let length = simd_length(normal)
                    guard length > 0 else { continue }
                    let light = simd_dot(normal / length, Vertex(-0.45, -0.36, 0.8))
                    let center = poly.reduce(Vertex.zero, +) / Double(poly.count)
                    let shade = min(1, max(0, 0.43 + light * 0.32 + center.z * 0.27))
                    faces.append(.init(points: poly, center: center, shade: shade))
                }
            }
        }
        return .init(key: key, faces: faces, invalid: scene.invalidEvaluations)
    }

    /// Cut crossing edges at the clipping planes without creating horizontal caps.
    private func clipped(_ vertices: [Vertex], at plane: Double) -> [Vertex] {
        guard var previous = vertices.last else { return [] }
        func inside(_ point: Vertex) -> Bool {
            plane < 0 ? point.z >= plane : point.z <= plane
        }
        if vertices.allSatisfy(inside) { return vertices }
        var output: [Vertex] = []
        for point in vertices {
            if inside(point) != inside(previous) {
                let t = (plane - previous.z) / (point.z - previous.z)
                var cut = previous * (1 - t) + point * t
                cut.z = plane
                if cut != previous, cut != point { output.append(cut) }
            }
            if inside(point) { output.append(point) }
            previous = point
        }
        return output
    }
}
