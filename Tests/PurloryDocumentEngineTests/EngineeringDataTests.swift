@testable import PurloryDocumentEngine
import XCTest

final class EngineeringDataTests: XCTestCase {
    func testLinearRegressionIncludesResidualsAndErrorAcrossAllPoints() throws {
        guard case .compiled(let program) = MathExpressionCompiler.compileGraph("csv\r\nx,y\r\n0,1\r\n1,4\r\n2,5")
        else {
            return XCTFail("Embedded CSV should compile")
        }
        let scene = try EngineeringData.sample(program: program, xSpan: .standard, ySpan: .standard)
        XCTAssertEqual(scene.annotations.map(\.point.y), [1, 4, 5])
        let residuals = try XCTUnwrap(scene.curves.first?.segments)
        XCTAssertEqual(residuals.count, 3)
        XCTAssertEqual(try XCTUnwrap(residuals[1].last?.y), 10.0 / 3, accuracy: 1e-10)
        XCTAssertTrue(scene.summary.contains("RMSE 0.4714"), scene.summary)
        XCTAssertTrue(scene.summary.contains("R² 0.923"), scene.summary)
    }

    func testFitRetainsMeanBetweenAdjacentRepresentableValues() throws {
        let csv = "csv\n1,0\n1.0000000000000002,2"
        guard case .compiled(let program) = MathExpressionCompiler.compileGraph(csv) else {
            return XCTFail("Adjacent inputs should compile")
        }
        let scene = try EngineeringData.sample(program: program, xSpan: .standard, ySpan: .standard)
        let slope = graphNumber(2 / Double.ulpOfOne)
        XCTAssertTrue(scene.summary.contains("y = \(slope)x − \(slope)"), scene.summary)
        XCTAssertTrue(scene.summary.hasSuffix("R² 1 · RMSE 0"), scene.summary)
        XCTAssertEqual(scene.curves.first?.segments.compactMap { $0.last?.y }, [0, 2])
    }

    func testResidualsUseUnroundedOffsetsForAdjacentResponses() throws {
        let csv = "csv\n0,1\n1,1.0000000000000002\n2,1"
        guard case .compiled(let program) = MathExpressionCompiler.compileGraph(csv) else {
            return XCTFail("Adjacent responses should compile")
        }
        let scene = try EngineeringData.sample(program: program, xSpan: .standard, ySpan: .standard)
        let rmse = Double.ulpOfOne * sqrt(2.0) / 3
        XCTAssertTrue(scene.summary.hasSuffix("R² 0 · RMSE \(graphNumber(rmse))"), scene.summary)
    }

    func testSingularInputPreservesSamplesWithoutInventingAFit() throws {
        guard case .compiled(let program) = MathExpressionCompiler.compileGraph("csv\n1,2\n1,4") else {
            return XCTFail("Vertical data should still plot")
        }
        let scene = try EngineeringData.sample(program: program, xSpan: .standard, ySpan: .standard)
        XCTAssertEqual(scene.annotations.count, 2)
        XCTAssertTrue(scene.curves.allSatisfy { $0.segments.isEmpty })
        XCTAssertFalse(scene.summary.contains("RMSE"))
    }

    func testRejectsCorruptOrIncompleteRowsWithoutSilentlyDroppingThem() {
        for bad in [
            "1,2",
            "1,2\n2,3,4",
            "1,2\n2,nan",
            "2,2\ninf,3",
            "1,2\n,1",
            "1,1\n=1+1,3",
            "1,2\n2,1e-999",
            "1,2\n0x10,3"
        ] {
            guard case .unsupported(let reason) = MathExpressionCompiler.compileGraph("csv\n" + bad) else {
                return XCTFail(bad)
            }
            XCTAssertEqual(reason.code, .invalidCSV)
        }
    }

    func testFitClippedToViewportButUsesOffscreenSamples() throws {
        guard case .compiled(let program) = MathExpressionCompiler.compileGraph("csv\n0,0\n1,9\n2,18") else {
            return XCTFail("Embedded numeric data rejected")
        }
        let scene = try EngineeringData.sample(program: program, xSpan: .standard, ySpan: .standard)
        XCTAssertEqual(scene.annotations.count, 1)
        let line = try XCTUnwrap(scene.curves.last?.segments.first)
        XCTAssertEqual(line.last?.y, 5)
        XCTAssertEqual(try XCTUnwrap(line.last?.x), 5 / 9.0, accuracy: 1e-12)
        XCTAssertTrue(scene.summary.contains("RMSE 0"))
    }
}
