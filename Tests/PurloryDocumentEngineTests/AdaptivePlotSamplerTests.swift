import Foundation
@testable import PurloryDocumentEngine
import XCTest

final class AdaptivePlotSamplerTests: XCTestCase {
    private func program(_ source: String) throws -> MathCompiledProgram {
        switch MathExpressionCompiler.compileCartesian(source) {
        case .compiled(let program): return program
        case .unsupported(let reason): throw reason
        }
    }

    private func sample(_ source: String, x: MathAxisSpan = .init(lower: -4, upper: 4),
                        y: MathAxisSpan = .init(lower: -3, upper: 3),
                        width: Int = 515, height: Int = 360, quality: SamplingQuality = .settled,
                        parameters: [String: Double] = [:]) throws -> MathSampledScene {
        try AdaptivePlotSampler.sample(
            program: program(source), xSpan: x, ySpan: y, parameters: parameters,
            pixelWidth: width, pixelHeight: height, quality: quality
        )
    }

    func testOffGridPolesAndRemovableHolesEvenWhenAllProbesAreFinite() throws {
        let fixtures: [(String, [Double])] = [
            (#"\frac{1}{x}"#, [0]), ("1/(x-0.13)", [0.13]), ("1/(x-0.13)^2", [0.13]),
            ("(x-0.13)/(x-0.13)", [0.13]), ("((x-0.13)^2)/((x-0.13)^2)", [0.13]),
            (#"\tan(x)"#, [-.pi / 2, .pi / 2]), (#"\arctan(\tan(x))"#, [-.pi / 2, .pi / 2]),
            (#"\sin(x)/\sin(x)"#, [-.pi, 0, .pi])
        ]
        for (expression, poles) in fixtures {
            for width in [21, 513] {
                let scene = try sample("y=" + expression, width: width)
                let segments = try XCTUnwrap(scene.curves.first).segments
                XCTAssertEqual(segments.count, poles.count + 1, expression)
                XCTAssertFalse(scene.budgetExhausted, expression)
                for pole in poles {
                    for segment in segments {
                        XCTAssertTrue(
                            segment.allSatisfy { $0.x < pole } || segment.allSatisfy { $0.x > pole },
                            expression
                        )
                    }
                }
            }
        }
    }

    func testDomainLimitsIncludingNarrowHiddenInvalidInterval() throws {
        for (source, inclusive) in [(#"y=\sqrt{x}"#, true), (#"y=\ln(x)"#, false)] {
            let scene = try sample(source)
            XCTAssertGreaterThan(scene.invalidEvaluations, 0)
            let segments = try XCTUnwrap(scene.curves.first).segments
            XCTAssertEqual(segments.count, 1)
            XCTAssertTrue(segments.joined().allSatisfy { inclusive ? $0.x >= 0 : $0.x > 0 })
        }
        let scene = try sample(#"y=\sqrt{x^2-1}"#, x: .init(lower: -3, upper: 3))
        let segments = try XCTUnwrap(scene.curves.first).segments
        XCTAssertEqual(segments.count, 2)
        XCTAssertTrue(try XCTUnwrap(segments.first).allSatisfy { $0.x <= -1 })
        XCTAssertTrue(try XCTUnwrap(segments.last).allSatisfy { $0.x >= 1 })
        let narrow = try sample(#"y=\sqrt{(x-0.13)^2-0.000001}"#, width: 19)
        XCTAssertEqual(narrow.curves.first?.segments.count, 2)
    }

    func testVariablePowerReachesPositiveBranchAfterInvalidNegativeBases() throws {
        for quality in [SamplingQuality.moving, .settled] {
            let scene = try sample("y=x^x", x: .init(lower: -5, upper: 5), width: 545, quality: quality)
            XCTAssertFalse(scene.budgetExhausted)
            let segments = try XCTUnwrap(scene.curves.first).segments
            XCTAssertTrue(segments.joined().allSatisfy { $0.x > 0 })
            let branch = try XCTUnwrap(segments.first { line in
                line.contains { $0.x < 1 } && line.contains { $0.x > 1 }
            })
            let index = try XCTUnwrap(branch.firstIndex { $0.x >= 1 })
            let a = branch[index - 1]
            let b = branch[index]
            XCTAssertEqual(a.y + (1 - a.x) * (b.y - a.y) / (b.x - a.x), 1, accuracy: 0.01)
        }
    }

    func testOffscreenProbesCannotHideNarrowVisiblePeak() throws {
        let scene = try sample(
            #"y=\exp(-100000(x-0.13)^2)"#, y: .init(lower: 0.5, upper: 1.5), width: 103
        )
        let segments = try XCTUnwrap(scene.curves.first).segments
        XCTAssertEqual(segments.count, 1)
        XCTAssertGreaterThan(segments.joined().map(\.y).max() ?? 0, 0.99)
        XCTAssertFalse(scene.isTruncated)
    }

    func testFlatVisibleProbesCannotHidePeakOrTrough() throws {
        for sign in [-1.0, 1.0] {
            let scene = try sample(
                #"y=a\exp(-100000(x-0.13)^2)"#,
                y: sign > 0 ? .init(lower: -0.5, upper: 1.5) : .init(lower: -1.5, upper: 0.5),
                width: 103, parameters: ["a": sign]
            )
            let segments = try XCTUnwrap(scene.curves.first).segments
            XCTAssertEqual(segments.count, 1)
            XCTAssertGreaterThan(segments.joined().map { sign * $0.y }.max() ?? 0, 0.997)
            XCTAssertFalse(scene.isTruncated)
        }
    }

    func testDependentOperandsDoNotSpendWholeBudgetRefiningAConstant() throws {
        let scene = try sample("y=1000x-1000x", width: 1024, quality: .moving)
        XCTAssertFalse(scene.isTruncated)
        let segments = try XCTUnwrap(scene.curves.first).segments
        XCTAssertEqual(segments.count, 1)
        XCTAssertEqual(segments.first?.first?.x, -4)
        XCTAssertEqual(segments.first?.last?.x, 4)
    }

    func testClippingNearZeroWhenIntersectionFractionsRoundTogether() throws {
        let tiny = try sample(
            "y=1000x", x: .init(lower: -250_000, upper: 750_000),
            y: .init(lower: -1e-9, upper: 1e-9), width: 17
        )
        let asymmetric = try sample(
            "y=1000x", x: .init(lower: -10000, upper: 110_000),
            y: .init(lower: -1e-9, upper: 1e-9), width: 4
        )
        let steep = try sample("y=10^{20}x", x: .init(lower: -1, upper: 3), width: 4)
        for (scene, slope) in [(tiny, 1000.0), (asymmetric, 1000.0), (steep, 1e20)] {
            let segments = try XCTUnwrap(scene.curves.first).segments
            XCTAssertEqual(segments.count, 1)
            XCTAssertFalse(scene.isTruncated)
            XCTAssertEqual(segments.first?.first?.y, scene.ySpan.lower)
            XCTAssertEqual(segments.first?.last?.y, scene.ySpan.upper)
            for point in segments.joined() {
                XCTAssertEqual(point.x * slope, point.y, accuracy: scene.ySpan.upper * 1e-10)
            }
        }
    }

    func testUnrepresentableClippedWidthExplicitlyTruncates() throws {
        let scene = try sample("y=10^{20}(x-1)", x: .init(lower: 0, upper: 4), width: 4)
        XCTAssertTrue(scene.isTruncated)
        XCTAssertGreaterThan(scene.unresolvedIntervals, 0)
    }

    func testUnresolvedHoleTruncatesAtDepthLimitWithoutExhaustingRequest() throws {
        let scene = try sample("y=(x-0.13)/(x-0.13)", width: 4)
        XCTAssertTrue(scene.isTruncated)
        XCTAssertFalse(scene.budgetExhausted)
        XCTAssertEqual(scene.unresolvedIntervals, 1)
        let segments = try XCTUnwrap(scene.curves.first).segments
        let left = try XCTUnwrap(segments.first?.last)
        let right = try XCTUnwrap(segments.last?.first)
        XCTAssertEqual(right.x - left.x, 8.0 / 4096, accuracy: 1e-14)
    }

    func testClipsSteepContinuousLineAcrossOrigin() throws {
        let scene = try sample("y=1000x", width: 17)
        let segments = try XCTUnwrap(scene.curves.first).segments
        XCTAssertEqual(segments.count, 1)
        let line = try XCTUnwrap(segments.first)
        XCTAssertEqual(try XCTUnwrap(line.first).y, -3)
        XCTAssertEqual(try XCTUnwrap(line.last).y, 3)
        for point in line {
            XCTAssertEqual(point.y, point.x * 1000, accuracy: 1e-10)
        }
        XCTAssertFalse(scene.isTruncated)
    }

    func testDenseReferenceAtBackingScalesAndNarrowWidths() throws {
        for quality in [SamplingQuality.moving, .settled] {
            for width in [29, 412, 824] {
                let height = width == 824 ? 720 : 360
                let scene = try sample(
                    "f(x)=a\\sin(bx)\ng(x)=x^3-3x", x: .init(lower: -2, upper: 2),
                    width: width, height: height, quality: quality, parameters: ["a": 2, "b": 10]
                )
                XCTAssertEqual(scene.quality, quality)
                XCTAssertFalse(scene.isTruncated)
                XCTAssertEqual(scene.curves.map(\.id), [0, 1])
                XCTAssertEqual(scene.curves.map(\.label), ["f", "g"])
                for curve in scene.curves {
                    XCTAssertEqual(curve.segments.count, 1)
                    let line = try XCTUnwrap(curve.segments.first)
                    XCTAssertEqual(line.first?.x, -2)
                    XCTAssertEqual(line.last?.x, 2)
                    var worst = 0.0
                    for (left, right) in zip(line, line.dropFirst()) {
                        for step in 1 ..< 64 {
                            let t = Double(step) / 64
                            let x = left.x + t * (right.x - left.x)
                            let y = left.y + t * (right.y - left.y)
                            let expected = curve.id == 0 ? 2 * sin(10 * x) : x * x * x - 3 * x
                            worst = max(worst, abs(y - expected) * Double(height) / 6)
                        }
                    }
                    XCTAssertLessThanOrEqual(worst, quality == .moving ? 1 : 0.5)
                }
            }
        }
    }

    func testFiniteClippingFairBudgetsAndDeterminism() throws {
        let source = "y=\\sin(999999x)\ny=x^{99999}\ny=x\ny=x+1"
        for quality in [SamplingQuality.moving, .settled] {
            let scene = try sample(source, quality: quality)
            XCTAssertEqual(scene, try sample(source, quality: quality))
            XCTAssertTrue(scene.isTruncated)
            XCTAssertTrue(scene.budgetExhausted)
            XCTAssertGreaterThan(scene.unresolvedIntervals, 0)
            XCTAssertLessThanOrEqual(scene.evaluationsUsed, quality == .moving ? 8192 : 32768)
            XCTAssertLessThanOrEqual(scene.instructionsUsed, quality == .moving ? 262_144 : 1_048_576)
            XCTAssertEqual(scene.curves.map(\.id), [0, 1, 2, 3])
            for curve in scene.curves {
                if curve.id >= 2 { XCTAssertEqual(curve.segments.count, 1) }
                for segment in curve.segments {
                    XCTAssertGreaterThanOrEqual(segment.count, 2)
                    XCTAssertTrue(segment.allSatisfy { (-4 ... 4).contains($0.x) && (-3 ... 3).contains($0.y) })
                }
            }
        }
    }

    func testLongProgramLimitedByInstructionsBeforeEvaluationCap() throws {
        let source = #"y=\sin(999999x)"# + String(repeating: "+x", count: 200)
        let scene = try sample(source, quality: .moving)
        let cost = try XCTUnwrap(program(source).rows.first).instructions.count
        XCTAssertTrue(scene.budgetExhausted)
        XCTAssertEqual(scene.instructionsUsed, scene.evaluationsUsed * cost)
        XCTAssertLessThanOrEqual(scene.instructionsUsed, 262_144)
        XCTAssertGreaterThan(scene.instructionsUsed + cost, 262_144)
        XCTAssertLessThan(scene.evaluationsUsed, 8192)
    }

    func testFractionalCanvasAndPublicationAgreeOnCurveAndAxisPositions() throws {
        let x = MathAxisSpan(lower: -3, upper: 5)
        let y = MathAxisSpan(lower: -6, upper: 2)
        let canvas = try XCTUnwrap(MathPlotTransform(xSpan: x, ySpan: y, width: 400.5, height: 160.25))
        let export = try XCTUnwrap(MathPlotTransform(xSpan: x, ySpan: y, pixelWidth: 1602, pixelHeight: 641))
        for point in [MathPlotPoint(x: 0, y: 0), .init(x: -3, y: 2), .init(x: 2, y: -4)] {
            let position = canvas.project(point)
            XCTAssertEqual(export.project(point), .init(x: position.x * 4, y: position.y * 4))
            XCTAssertEqual(canvas.unproject(position).x, point.x, accuracy: 1e-12)
            XCTAssertEqual(canvas.unproject(position).y, point.y, accuracy: 1e-12)
        }
        XCTAssertNil(MathPlotTransform(xSpan: x, ySpan: y, width: .infinity, height: 160))
    }

    func testZeroViewportAndInvertibleTopLeftOrigin() throws {
        for (width, height) in [(0, 100), (100, 0)] {
            let scene = try sample("y=x", width: width, height: height)
            XCTAssertEqual(scene.evaluationsUsed, 0)
            XCTAssertEqual(scene.instructionsUsed, 0)
            XCTAssertTrue(scene.curves.isEmpty)
        }
        let transform = try XCTUnwrap(MathPlotTransform(
            xSpan: .init(lower: -7, upper: 3), ySpan: .init(lower: -2, upper: 4),
            pixelWidth: 500, pixelHeight: 600
        ))
        let source = MathPlotPoint(x: -2, y: 3)
        let pixel = transform.project(source)
        XCTAssertEqual(pixel, MathPlotPoint(x: 250, y: 100))
        XCTAssertEqual(transform.unproject(pixel), source)
    }

    func testCancelledTaskCannotReturnScene() throws {
        let compiled = try program("y=x")
        let finished = expectation(description: "cancelled")
        Task.detached {
            defer { finished.fulfill() }
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                _ = try AdaptivePlotSampler.sample(
                    program: compiled, xSpan: .standard, ySpan: .standard, parameters: [:],
                    pixelWidth: 120, pixelHeight: 80, quality: .settled
                )
                XCTFail("Published a cancelled result")
            } catch {
                XCTAssertTrue(error is CancellationError)
            }
        }
        wait(for: [finished], timeout: 2)
    }
}
