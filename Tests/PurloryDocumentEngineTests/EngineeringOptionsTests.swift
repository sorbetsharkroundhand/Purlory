@testable import PurloryDocumentEngine
import XCTest

final class EngineeringOptionsTests: XCTestCase {
    func testCameraAndDomainRoundTrip() {
        let source = MathGraphSource.extract(
            rawSource: "% plot: v=2, kind=surface, z=[-2,2], camera=[45,20,1.5]\nz=x+y",
            isCompleteDisplay: true
        )
        guard case .supported(let settings) = source.status else { return XCTFail("Expected surface settings") }
        XCTAssertTrue(settings.encodedDirective().contains("camera=[45,20,1.5]"))
        let pair = MathGraphSource.extract(rawSource: "% plot: v=1, t=[0,7]\n(t,t)", isCompleteDisplay: true)
        guard case .supported(let options) = pair.status else { return XCTFail("Expected parameter domain") }
        XCTAssertTrue(options.encodedDirective().contains("t=[0,7]"))
    }
}

extension EngineeringOptionsTests {
    func testLogRenderingUsesDecadesAndRejectsNonpositiveLimits() throws {
        guard case .compiled(let program) = MathExpressionCompiler.compileCartesian("y=x^2")
        else { return XCTFail("Expected a quadratic program") }
        var options = EngineeringOptions()
        options.logX = true
        options.logY = true
        XCTAssertFalse(options.valid(x: .standard, y: .standard))
        let scene = try options.sample(program: program, x: .init(lower: 1, upper: 100),
                                       y: .init(lower: 1, upper: 10000), parameters: [:], width: 800,
                                       height: 400, quality: .settled)
        XCTAssertEqual(scene.xSpan.upper, 2)
        XCTAssertEqual(scene.ySpan.upper, 4)
        XCTAssertFalse(scene.curves[0].segments.isEmpty)
        for point in scene.curves[0].segments.joined() {
            XCTAssertEqual(point.y, 2 * point.x, accuracy: 1e-8)
        }
    }
}

extension EngineeringOptionsTests {
    func testCameraLimitsAndProbeSurviveReopen() throws {
        for camera in ["[30,86,1]", "[0,30,0.1]", "[0,30,10]"] {
            let raw = "% plot: v=2, kind=surface, camera=" + camera + "\nz=x*y"
            if case .supported = MathGraphSource.extract(rawSource: raw, isCompleteDisplay: true).status {
                XCTFail("Out of range camera accepted")
            }
        }
        let raw = "% plot: v=2, kind=surface, point=[1,2]\nz=x*y"
        let source = MathGraphSource.extract(rawSource: raw, isCompleteDisplay: true)
        guard case .supported(let parsed) = source.status else { return XCTFail("Missing probe") }
        XCTAssertTrue(parsed.encodedDirective().contains("point=[1,2]"))
        guard case .compiled(let program) = MathExpressionCompiler.compileGraph(source.equationSource)
        else { return XCTFail("Expected a surface program") }
        let scene = try parsed.options.sample(program: program, x: .standard, y: .standard,
                                              parameters: [:], width: 400, height: 250, quality: .settled)
        XCTAssertEqual(scene.annotations.last?.text, "(1, 2, 2)")
    }
}

extension EngineeringOptionsTests {
    func testVersionDoesNotConsumeVariableV() {
        let source = MathGraphSource.extract(rawSource: "% plot: v=1, param.v=3\ny=v*x", isCompleteDisplay: true)
        guard case .supported(let options) = source.status else { return XCTFail("Expected parameter v") }
        XCTAssertEqual(options.parameters.first?.name, "v")
        XCTAssertTrue(options.encodedDirective().contains("param.v=3"))
    }
}

extension EngineeringOptionsTests {
    func testParametricReadoutUsesSpecifiedTime() throws {
        let text = "% plot: v=2, kind=parametric, t=[0,4], probe=1.5\n(2t,t^2)"
        let source = MathGraphSource.extract(rawSource: text, isCompleteDisplay: true)
        guard case .supported(let parsed) = source.status,
              case .compiled(let program) = MathExpressionCompiler.compileGraph(source.equationSource)
        else { return XCTFail("Expected a parametric program") }
        let scene = try parsed.options.sample(program: program, x: .standard, y: .standard, parameters: [:],
                                              width: 600, height: 300, quality: .settled)
        XCTAssertEqual(scene.annotations.first?.point, .init(x: 3, y: 2.25))
        XCTAssertTrue(scene.summary.contains("1.5"))
    }
}
