@testable import PurloryDocumentEngine
import XCTest

final class GraphAnalysisTests: XCTestCase {
    private func analyze(
        _ source: String,
        _ mode: PlotAnalysis,
        probe: Double = 0,
        lower: Double = -1,
        upper: Double = 1,
        a: Double = 1,
        width: Int = 600
    ) throws -> MathSampledScene {
        guard case .compiled(let program) = MathExpressionCompiler.compileCartesian(source) else {
            throw MathPlotDiagnostic.malformed
        }
        let values = ["a": a]
        let scene = try AdaptivePlotSampler.sample(
            program: program,
            xSpan: .standard,
            ySpan: .standard,
            parameters: values,
            pixelWidth: width,
            pixelHeight: 300,
            quality: .settled
        )
        return try GraphAnalysis.apply(
            mode,
            to: scene,
            program: program,
            parameters: values,
            lower: lower,
            upper: upper,
            probe: probe
        )
    }

    func testDerivativeProbeUsesChainRuleAndCurrentParameters() throws {
        for (expression, x, slope) in [
            ("x^3-3ax", -1.0, 0.0), ("x^3-3ax", 0, -3), ("x^x", 2, 4 * (log(2) + 1)),
            (#"x\sin(x)"#, 1, sin(1.0) + cos(1.0)), (#"\sin(x^2)"#, 1, 2 * cos(1.0)), (#"\ln(x)"#, 2, 0.5)
        ] {
            let scene = try analyze("f(x)=" + expression, .derivative, probe: x)
            XCTAssertEqual(scene.curves.count, 2)
            XCTAssertEqual(try XCTUnwrap(scene.annotations.last?.point.y), slope, accuracy: 1e-10, expression)
        }
        XCTAssertEqual(try analyze("f(x)=x^3-3ax", .derivative, a: -1).annotations.last?.point.y, 3)
    }

    func testDerivativePreservesPointAtCuspAndSplitsAtPoles() throws {
        for expression in ["y=|x|", #"y=\sqrt{x}"#] {
            let scene = try analyze(expression, .derivative)
            XCTAssertEqual(scene.annotations.map(\.point.y), [0])
        }
        let scene = try analyze("y=1/(x-0.13)", .derivative)
        let segments = try XCTUnwrap(scene.curves.last?.segments)
        XCTAssertGreaterThanOrEqual(segments.count, 2)
        for segment in segments {
            XCTAssertTrue(segment.allSatisfy { $0.x < 0.13 } || segment.allSatisfy { $0.x > 0.13 })
        }
    }

    func testSignedIntegralIndependentOfResolutionAndWithSeparateLobes() throws {
        let square = try analyze("y=x^2", .integral, lower: 0)
        XCTAssertTrue(square.summary.contains("0.333333"), square.summary)
        XCTAssertEqual(try analyze("y=x^2", .integral, lower: 0, width: 100).summary, square.summary)
        XCTAssertTrue(try analyze("y=x^2", .integral, lower: 1, upper: 0).summary.contains("-0.333333"))
        XCTAssertTrue(try analyze(#"y=\sin(x)"#, .integral, lower: 0, upper: .pi).summary.contains("≈ 2"))
        XCTAssertTrue(try analyze("y=x", .integral, lower: 1, upper: 1).summary.contains("≈ 0"))
        let signed = try analyze("y=x", .integral)
        XCTAssertEqual(Set(signed.faces.map(\.shade)).count, 2)
        XCTAssertTrue(signed.summary.contains("≈ 0"))
    }

    func testIntegralRefinesNarrowPeakBetweenSimpsonProbes() throws {
        let scene = try analyze(#"y=\exp(-100000000(x-0.123)^2)"#, .integral, lower: 0, upper: 1)
        let estimate = try XCTUnwrap(scene.summary.components(separatedBy: "≈ ").dropFirst().first?
            .split(separator: " ").first.flatMap { Double($0) }, scene.summary)
        XCTAssertEqual(estimate, sqrt(Double.pi) / 10000, accuracy: 1e-9)
        XCTAssertFalse(scene.faces.isEmpty)
    }

    func testPolesDomainGapsAndAliasingCannotProduceVerifiedEstimate() throws {
        for formula in ["y=1/x", "y=(x-0.13)/(x-0.13)", #"y=\sqrt{x}"#, #"y=\sin(1000000x)"#] {
            let scene = try analyze(formula, .integral)
            XCTAssertFalse(scene.summary.contains("≈"), formula)
            XCTAssertTrue(scene.faces.isEmpty)
        }
    }

    func testExtremaRequireChangeOfDirectionAndTraceEvaluatesEachCurve() throws {
        XCTAssertTrue(try analyze("y=x^3", .extrema).annotations.isEmpty)
        let extrema = try analyze("f(x)=x^3-3ax", .extrema)
        XCTAssertEqual(extrema.annotations.count, 2)
        XCTAssertEqual(try XCTUnwrap(extrema.annotations.first?.point.x), -1, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(extrema.annotations.last?.point.y), -2, accuracy: 1e-6)
        let probe = try analyze("f(x)=ax\ng(x)=x^2", .trace, probe: 0.25, a: 2)
        XCTAssertEqual(probe.annotations.map(\.point.y), [0.5, 0.0625])
    }

    func testIntersectionsRejectPolesAndIncludeOffGridTangencies() throws {
        XCTAssertTrue(try analyze("f(x)=1/(x-0.13)\ng(x)=0", .intersections).annotations.isEmpty)
        let tangent = try analyze("f(x)=(x-0.13)^2\ng(x)=0", .intersections)
        XCTAssertEqual(try XCTUnwrap(tangent.annotations.first?.point.x), 0.13, accuracy: 1e-6)
        let crossed = try analyze("f(x)=x^2\ng(x)=1", .intersections)
        XCTAssertEqual(crossed.annotations.count, 2)
    }

    func testTinyPositiveSeparationIsNotATangency() throws {
        let near = try analyze("f(x)=(x-0.13)^2+0.0000000001\ng(x)=0", .intersections)
        XCTAssertTrue(near.annotations.isEmpty)
    }

    func testRegionAndDerivativeClipToBoundsButEstimateIncludesOffscreenPortion() throws {
        let integral = try analyze("y=x", .integral, lower: 0, upper: 20)
        XCTAssertTrue(integral.summary.contains("≈ 200"))
        XCTAssertTrue(integral.faces.flatMap(\.points).allSatisfy { $0.x <= 5 && $0.y <= 5 })
        XCTAssertEqual(integral.faces.last?.points.last?.x, 5)
        let derivative = try analyze("y=7x^2", .derivative)
        let segment = try XCTUnwrap(derivative.curves.last?.segments.first)
        XCTAssertEqual(segment.first?.y, -5)
        XCTAssertEqual(segment.last?.y, 5)
    }

    func testVisibleIntersectionsAtAndNearViewportEdges() throws {
        let edges = try analyze("f(x)=x^2\ng(x)=25", .intersections)
        XCTAssertTrue(edges.annotations.isEmpty)
        let visible = try analyze("f(x)=x^2-25\ng(x)=0", .intersections)
        XCTAssertEqual(visible.annotations.map(\.point.x), [-5, 5])
        let near = try analyze("f(x)=x+4.99\ng(x)=0", .intersections)
        XCTAssertEqual(try XCTUnwrap(near.annotations.first?.point.x), -4.99, accuracy: 1e-8)
    }
}
