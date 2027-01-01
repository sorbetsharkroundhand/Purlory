import Foundation
@testable import PurloryDocumentEngine
import XCTest

final class EngineeringLanguageTests: XCTestCase {
    private func program(_ source: String) throws -> MathCompiledProgram {
        switch MathExpressionCompiler.compileGraph(source) {
        case .compiled(let program): return program
        case .unsupported(let reason): throw reason
        }
    }

    func testCoordinateInputsAndCoefficientsStayDistinct() throws {
        for source in [
            #"(a\cos(t),a\sin(t))"#,
            "x(t)=a*cos(t)\ny(t)=a*sin(t)",
            "z(t)=a*(cos(t)+i*sin(t))",
            "z(t)=a*exp(i*t)"
        ] {
            let p = try program(source)
            XCTAssertEqual(p.sharedParameters, ["a"])
            XCTAssertEqual(p.rows.count, 2)
            let values = p.rows.map { $0.evaluate(x: .pi / 2, parameters: ["a": 3]) }
            XCTAssertEqual(values.first ?? .nan, 0, accuracy: 1e-12)
            XCTAssertEqual(values.last ?? .nan, 3, accuracy: 1e-12)
        }
        for source in ["r(θ)=a*cos(2θ)", #"r(\theta)=a\cos(2\theta)"#, "r(t)=a*cos(2t)"] {
            let p = try program(source)
            XCTAssertEqual(p.sharedParameters, ["a"])
            XCTAssertEqual(p.rows.first?.evaluate(x: .pi / 2, parameters: ["a": 3]), -3)
        }
    }

    func testPlaneFunctionsAndRowMajorMatrix() throws {
        for source in ["F(x,y)=(-ay,ax)", #"\vec{F}(x,y)=(-ay,ax)"#] {
            let p = try program(source)
            XCTAssertEqual(p.sharedParameters, ["a"])
            XCTAssertEqual(p.rows.map { $0.evaluate(x: 3, parameters: ["a": 2, "y": 4]) }, [-8, 6])
        }
        let surface = try program("z=sin(x)cos(y)")
        XCTAssertEqual(surface.sharedParameters, [])
        XCTAssertEqual(surface.rows.first?.evaluate(x: .pi / 2, parameters: ["y": 0]), 1)
        for source in ["A=[[1,a],[3,4]]", #"A=\begin{bmatrix}1&a\\3&4\end{bmatrix}"#] {
            let p = try program(source)
            XCTAssertEqual(p.sharedParameters, ["a"])
            XCTAssertEqual(p.rows.map { $0.evaluate(x: 9, parameters: ["a": 2]) }, [1, 2, 3, 4])
        }
    }

    func testAmbiguousOrMixedInputDoesNotProducePartialGraphs() {
        for source in [
            "(1,2)",
            "(x,t)",
            "(t,y)",
            "(t,t,t)",
            "(t,,t)",
            "(t,t)\ny=x",
            "x(t)=t",
            "z=x+y+z",
            "r(t)=θ",
            "z(t)=i*x",
            "F(x,y)=(t,x)",
            "A=[[1,x],[3,4]]",
            "A=[[1,2],[3,4,5]]",
            "A=[[1,2,3],[4]]",
            "r(t)=abcdefghijkl",
            "z=sin(x)+",
            "z=" + String(
                repeating: "x",
                count: 4096
            )
        ] {
            XCTAssertThrowsError(try program(source), source)
        }
    }

    func testExtendedCacheCannotChangeLegacyGrammar() throws {
        var cache = MathExpressionCache()
        let source = "(t,t)"
        let extended = cache.compileGraph(source)
        XCTAssertEqual(extended, .compiled(try program(source)))
        guard case .unsupported = cache.compileCartesian(source) else { return XCTFail("Legacy cache pollution") }
        XCTAssertEqual(cache.compileGraph(source), extended)
        XCTAssertEqual(try program(#"y=a\sin(bx)"#).kind, .cartesian)
    }

    private func scene(_ source: String, domain: MathAxisSpan, width: Int = 700,
                       height: Int = 240, quality: SamplingQuality = .settled) throws -> MathSampledScene {
        try ParametricSampler.sample(program: program(source), domain: domain, xSpan: .standard, ySpan: .standard,
                                     parameters: [:], pixelWidth: width, pixelHeight: height, quality: quality)
    }

    func testHalfCircleTraversesTopArcOnceWithoutClosingInAllThreeForms() throws {
        for source in ["(cos(t),sin(t))", "r(θ)=1", #"z(t)=e^{it}"#] {
            for (width, height) in [(700, 240), (240, 700)] {
                let result = try scene(source, domain: .init(lower: 0, upper: .pi), width: width, height: height)
                XCTAssertFalse(result.isTruncated)
                XCTAssertEqual(result.curves.map(\.id), [0])
                let curve = try XCTUnwrap(result.curves.first)
                XCTAssertEqual(curve.segments.count, 1)
                let points = try XCTUnwrap(curve.segments.first)
                XCTAssertEqual(points.first?.x, 1)
                XCTAssertEqual(points.last?.x, -1)
                XCTAssertTrue(points.allSatisfy { $0.y >= 0 && abs(hypot($0.x, $0.y) - 1) < 1e-12 })
                XCTAssertEqual(points.map(\.y).max() ?? 0, 1, accuracy: 1e-12)
            }
        }
    }

    func testFigureEightPreservesPathOrderAndClipHandlesDescendingX() throws {
        let figure = try scene("(sin(t),sin(2t))", domain: .init(lower: 0, upper: 2 * .pi))
        let path = try XCTUnwrap(figure.curves.first?.segments.first)
        XCTAssertEqual(path.filter { hypot($0.x, $0.y) < 1e-12 }.count, 3)
        let clipped = try scene("(-t,2t)", domain: .init(lower: -10, upper: 10))
        let line = try XCTUnwrap(clipped.curves.first?.segments.first)
        XCTAssertEqual(line.first, .init(x: 2.5, y: -5))
        XCTAssertEqual(line.last, .init(x: -2.5, y: 5))
    }

    func testOffGridPolesSplitEitherComponentAndFrequencyCannotExceedBudget() throws {
        for source in ["(1/(t-0.1234),t)", "(t,1/(t-0.1234))"] {
            let result = try scene(source, domain: .standard)
            let segments = try XCTUnwrap(result.curves.first?.segments)
            XCTAssertEqual(segments.count, 2)
            XCTAssertTrue(segments.joined().allSatisfy { abs($0.x) <= 5 && abs($0.y) <= 5 })
        }
        let dense = try scene("(cos(99999t),sin(99999t))", domain: .standard, width: Int.max, quality: .moving)
        XCTAssertTrue(dense.isTruncated)
        XCTAssertLessThanOrEqual(dense.evaluationsUsed, 8192)
        XCTAssertLessThanOrEqual(dense.instructionsUsed, 8192 * 32)
    }

    func testComplexPlaneArithmeticAndCoordinateReadout() throws {
        let quarter = try program("z(t)=e^(i*t)")
        let point = try XCTUnwrap(quarter.point(at: .pi / 2, parameters: [:]))
        XCTAssertEqual(point.x, 0, accuracy: 1e-12)
        XCTAssertEqual(point.y, 1, accuracy: 1e-12)
        let transform = try program("z(t)=(t+i)/(t-i)")
        XCTAssertEqual(transform.point(at: 1, parameters: [:]), .init(x: 0, y: 1))
        let square = try program("z(t)=(t+i)^2")
        XCTAssertEqual(square.point(at: 2, parameters: [:]), .init(x: 3, y: 4))
        let pole = try program("z(t)=1/(i*t)")
        XCTAssertNil(pole.point(at: 0, parameters: [:]))
    }

    func testNewComponentErrorsKeepOriginalUTF16OffsetsAndGlobalLimits() throws {
        let source = " \r\n  (t, \\,🧶) "
        guard case .unsupported(let error) = MathExpressionCompiler.compileGraph(source)
        else { return XCTFail("Expected rejection") }
        XCTAssertEqual((source as NSString).substring(with: error.range), "🧶")
        for source in [
            "(" + String(repeating: "t", count: 256) + "," + String(repeating: "t", count: 257) + ")",
            "(abct,dfgh)",
            "z=(x+y)^2\nz=x",
            "r(t)=cos(t) = 2",
            "z(t)=" + String(repeating: "(", count: 33) + "i*t" + String(
                repeating: ")",
                count: 33
            )
        ] {
            XCTAssertThrowsError(try program(source))
        }
        let field = try program("F(x,y)=(abcx,dfgy)")
        XCTAssertEqual(field.sharedParameters, ["a", "b", "c", "d", "f", "g"])
    }

    func testCancelledTraversalCannotPublish() throws {
        let compiled = try program("r(t)=1")
        let finished = expectation(description: "cancelled")
        Task.detached {
            defer { finished.fulfill() }
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                _ = try ParametricSampler.sample(
                    program: compiled, domain: .standard, xSpan: .standard, ySpan: .standard, parameters: [:],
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
