import Foundation
@testable import PurloryDocumentEngine
import XCTest

final class SpatialPlotSamplerTests: XCTestCase {
    private func program(_ source: String) throws -> MathCompiledProgram {
        switch MathExpressionCompiler.compileGraph(source) {
        case .compiled(let program): return program
        case .unsupported(let reason): throw reason
        }
    }

    private func scene(_ source: String, progress: Double = 1, yaw: Double = 35, pitch: Double = 30,
                       size: Int = 400, quality: SamplingQuality = .settled) throws -> MathSampledScene {
        try SpatialPlotSampler.sample(program: program(source), xSpan: .standard, ySpan: .standard,
                                      zSpan: .standard, parameters: ["a": 2], yaw: yaw, pitch: pitch, zoom: 1,
                                      progress: progress, pixelWidth: size, pixelHeight: size, quality: quality)
    }

    func testSurfaceMeshQualityAndCamera() throws {
        let source = "z=sin(x)cos(y)"
        let rest = try scene(source)
        let moving = try scene(source, quality: .moving)
        XCTAssertEqual(rest.annotations.map(\.text), ["x", "y", "z"])
        XCTAssertGreaterThan(rest.faces.count, moving.faces.count)
        XCTAssertGreaterThan(moving.faces.count, 0)
        XCTAssertNotEqual(rest.faces, try scene(source, yaw: 90).faces)
        XCTAssertTrue(rest.faces.allSatisfy { (0 ... 1).contains($0.shade) })
        XCTAssertLessThanOrEqual(rest.evaluationsUsed, SamplingQuality.settled.evaluationLimit)
        XCTAssertLessThanOrEqual(moving.evaluationsUsed, SamplingQuality.moving.evaluationLimit)
    }

    func testVectorFieldDirection() throws {
        let field = try scene("F(x,y)=(-y,x)")
        let lines = try XCTUnwrap(field.curves.first).segments
        let up = try XCTUnwrap(lines.first { $0.first == MathPlotPoint(x: 1, y: 0) })
        XCTAssertEqual(up.last?.x, 1)
        XCTAssertGreaterThan(try XCTUnwrap(up.last?.y), 0)
    }

    func testShearAtMidpoint() throws {
        let shear = try scene("A=[[1,a],[0,1]]", progress: 0.5)
        XCTAssertEqual(shear.annotations.map(\.point), [.init(x: 1, y: 0), .init(x: 1, y: 1)])
        XCTAssertTrue(shear.summary.contains("det = 1"))
    }

    func testOrthographicProjectionOmitsOffGridPolesAndClipsWithoutCaps() throws {
        // At the pole's small numerator both adjacent samples are inside the z box.
        let pole = try scene("z=0.01/(x-0.07)", yaw: 0, pitch: 85)
        XCTAssertFalse(pole.faces.isEmpty)
        for face in pole.faces {
            let signs = face.points.map { $0.x * 1.6 - 0.07 }
            XCTAssertTrue(signs.allSatisfy { $0 < 0 } || signs.allSatisfy { $0 > 0 })
        }
        let clipped = try scene("z=3x", yaw: 0, pitch: 85)
        let edge = try XCTUnwrap(clipped.faces.flatMap(\.points).map { abs($0.x) }.max())
        XCTAssertEqual(edge, 5 / 3 / 1.6, accuracy: 1e-10)
        XCTAssertTrue(try scene("z=10").faces.isEmpty)
        let dome = try scene("z=sqrt(1-x^2-y^2)", yaw: 0, pitch: 85)
        XCTAssertFalse(dome.faces.isEmpty)
        XCTAssertTrue(dome.faces.flatMap(\.points).allSatisfy { hypot($0.x, $0.y) <= 1 / 1.6 + 0.04 })
    }

    func testDepthOrderAndConsistentNormalOnAPlane() throws {
        let plane = try scene("z=0", yaw: 0, pitch: 30)
        let first = try XCTUnwrap(plane.faces.first)
        let last = try XCTUnwrap(plane.faces.last)
        XCTAssertGreaterThan(first.points[0].y, last.points[0].y)
        XCTAssertTrue(plane.faces.allSatisfy { $0.shade == first.shade })
        let same = try scene("z=0", yaw: 360, pitch: 30)
        XCTAssertEqual(plane.faces, same.faces)
    }

    func testTrueComponentsZeroAndFieldBudget() throws {
        let rotation = try program("F(x,y)=(-ay,ax)")
        let vector = try XCTUnwrap(rotation.vector(at: .init(x: 3, y: 4), parameters: ["a": 1]))
        XCTAssertEqual(vector, .init(x: -4, y: 3))
        XCTAssertEqual(hypot(vector.x, vector.y), 5)
        let field = try scene("F(x,y)=(-y,x)")
        let lines = try XCTUnwrap(field.curves.first).segments
        XCTAssertTrue(lines.contains { $0.count > 3 && $0.allSatisfy { hypot($0.x, $0.y) < 0.1 } })
        let left = try XCTUnwrap(lines.first { $0.first == MathPlotPoint(x: 0, y: 1) })
        XCTAssertEqual(left.last?.y, 1)
        XCTAssertLessThan(try XCTUnwrap(left.last?.x), 0)
        for quality in [SamplingQuality.moving, .settled] {
            let large = try scene("F(x,y)=(1/x,1/y)", size: Int.max, quality: quality)
            XCTAssertLessThanOrEqual(large.evaluationsUsed, quality == .moving ? 1024 : 2048)
            XCTAssertGreaterThan(large.invalidEvaluations, 0)
            XCTAssertTrue(large.curves.flatMap(\.segments).joined().allSatisfy { $0.x.isFinite && $0.y.isFinite })
        }
    }

    func testRotationReflectionAndRankDeficientMaps() throws {
        let rotation = try scene("A=[[-1,0],[0,-1]]", progress: 0.5)
        XCTAssertEqual(rotation.annotations[0].point.y, 1, accuracy: 1e-10)
        XCTAssertEqual(rotation.annotations[1].point.x, -1, accuracy: 1e-10)
        XCTAssertTrue(rotation.summary.contains("det = 1"))
        let reflection = "A=[[1,0],[0,-1]]"
        let collapse = try scene(reflection, progress: 0.5)
        XCTAssertTrue(collapse.summary.contains("det = 0"))
        XCTAssertTrue(collapse.faces.isEmpty)
        XCTAssertLessThanOrEqual(collapse.curves[2].segments.count, 1)
        let flipped = try scene(reflection)
        XCTAssertTrue(flipped.summary.contains("det = -1"))
        XCTAssertEqual(flipped.faces.first?.points.count, 4)
        XCTAssertNotEqual(flipped.faces.first?.shade, rotation.faces.first?.shade)
        XCTAssertTrue(try scene("A=[[0,0],[0,0]]").summary.contains("선형 보간"))
        XCTAssertTrue(try scene("A=[[0,0],[0,0]]").curves[2].segments.isEmpty)
    }

    func testSurfaceProbeAndOrbitReuseOnlyMatchingGeometry() throws {
        let wave = try program("z=a*sin(x)cos(y)")
        let cache = SpatialMeshCache()
        let hit = MathPlotPoint(x: .pi / 2, y: 0)
        XCTAssertEqual(wave.surfaceValue(at: hit, parameters: ["a": 1]), 1)
        XCTAssertNil(try program("z=1/(x-y)").surfaceValue(at: .init(x: 1, y: 1), parameters: [:]))
        func render(_ angle: Double, _ a: Double, probe: MathPlotPoint? = nil) throws -> MathSampledScene {
            try SpatialPlotSampler.sample(program: wave, xSpan: .standard, ySpan: .standard, zSpan: .standard,
                                          parameters: ["a": a], yaw: angle, pitch: 0, zoom: 1, progress: 1,
                                          pixelWidth: 400, pixelHeight: 400, quality: .moving, probe: probe,
                                          cache: cache)
        }
        let baseline = try render(0, 1)
        XCTAssertGreaterThan(baseline.evaluationsUsed, 0)
        let orbit = try render(45, 1)
        XCTAssertEqual(orbit.evaluationsUsed, 0)
        XCTAssertNotEqual(orbit.faces, baseline.faces)
        let inspected = try render(0, 1, probe: hit)
        XCTAssertEqual(inspected.evaluationsUsed, 1)
        XCTAssertEqual(inspected.faces, baseline.faces)
        let label = try XCTUnwrap(inspected.annotations.last)
        XCTAssertTrue(inspected.summary.contains(label.text))
        XCTAssertEqual(label.point.x, hit.x / 1.6, accuracy: 1e-12)
        XCTAssertEqual(label.point.y, 0.7 / 1.6, accuracy: 1e-12)
        XCTAssertGreaterThan(try render(0, 2).evaluationsUsed, 1)
        XCTAssertThrowsError(try scene("z=x", pitch: 86))
    }
}

extension SpatialPlotSamplerTests {
    func testContinuousHighFrequencySurfacesRemainVisible() throws {
        XCTAssertFalse(try scene("z=sin(6x)", quality: .moving).faces.isEmpty)
        XCTAssertFalse(try scene("z=sin(11x)").faces.isEmpty)
    }
}
