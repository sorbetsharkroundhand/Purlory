import Foundation
@testable import PurloryDocumentEngine
import XCTest

final class MathExpressionCompilerTests: XCTestCase {
    private func program(_ source: String) throws -> MathCompiledProgram {
        switch MathExpressionCompiler.compileCartesian(source) {
        case .compiled(let program): return program
        case .unsupported(let reason): throw reason
        }
    }

    @discardableResult
    private func reject(_ source: String, file: StaticString = #filePath,
                        line: UInt = #line) throws -> MathCompileDiagnostic {
        guard case .unsupported(let reason) = MathExpressionCompiler.compileCartesian(source) else {
            XCTFail("Unexpectedly compiled \(source)", file: file, line: line)
            struct UnexpectedCompilation: Error {}
            throw UnexpectedCompilation()
        }
        XCTAssertTrue(
            reason.range.location >= 0 && NSMaxRange(reason.range) <= source.utf16.count,
            file: file,
            line: line
        )
        XCTAssertFalse(reason.localizedDescription.isEmpty, file: file, line: line)
        return reason
    }

    func testSlidersChangeEvaluationWithoutRecompilation() throws {
        let p = try program(#"y = a\sin(bx)"#)
        XCTAssertEqual(p.sharedParameters, ["a", "b"])
        let row = try XCTUnwrap(p.rows.first)
        XCTAssertEqual(row.label, "y")
        XCTAssertEqual(row.expressionSource, #"a\sin(bx)"#)
        XCTAssertEqual(row.evaluate(x: .pi / 6, parameters: ["a": 2, "b": 3]), 2, accuracy: 1e-12)
        XCTAssertEqual(row.evaluate(x: .pi / 6, parameters: ["a": 6, "b": 1]), 3, accuracy: 1e-12)
        XCTAssertTrue(row.evaluate(x: 1, parameters: ["a": 1]).isNaN)
    }

    func testCubicAndDerivativeShareParametersInSourceOrder() throws {
        let p = try program("f(x) = x^3 - 3ax\r\ng(x) = 3x^2 - 3a")
        XCTAssertEqual(p.rows.map(\.label), ["f", "g"])
        XCTAssertEqual(p.sharedParameters, ["a"])
        XCTAssertEqual(p.rows.map { $0.evaluate(x: 1, parameters: ["a": 1]) }, [-2, 0])
        let multiple = try program("\n y=bx+ab\ny=cx+b\n\ny=d\ny=x\n")
        XCTAssertEqual(multiple.sharedParameters, ["b", "a", "c", "d"])
        XCTAssertEqual(multiple.rows.map(\.parameterNames), [["b", "a"], ["c", "b"], ["d"], []])
    }

    func testPrecedenceAndRealFunctions() throws {
        let fixtures: [(String, Double, Double)] = [
            ("-x^2", 2, -4), ("(-x)^2", 2, 4), ("2ax", 2, 12), ("x^{2^3}", 2, 256),
            ("-2+3*4/2+x", 1, 5), ("2.5x+.25", 2, 5.25), ("|x-a|", -1, 4),
            (#"2\cdot x\times(-3)"#, 1, -6), (#"\sin^2 x"#, .pi / 2, 1),
            (#"\sin^2(x)+\cos^2(x)"#, 1, 1), (#"\frac{1}{x}"#, -2, -0.5),
            (#"\sqrt{1-x^2}"#, 0, 1), (#"\pi"#, 1, .pi), ("e^{-x}", 1, 0.36787944117144233),
            (#"\arcsin(x)+\arccos(x)"#, 0.2, .pi / 2), (#"\arctan(\tan(x))"#, 1, 1),
            (#"\ln(\exp(x))+\log(100)"#, 3, 5), (#"\left(2\,x\right)^2"#, 2, 16),
            ("\\frac{\nx+1\n}{2}", 3, 2), ("(-x)^{-3}", 2, -0.125)
        ]
        for (expression, x, result) in fixtures {
            let row = try XCTUnwrap(program("y=" + expression).rows.first, expression)
            XCTAssertEqual(row.evaluate(x: x, parameters: ["a": 3]), result, accuracy: 1e-12, expression)
        }
    }

    func testHolesPropagateThroughAnOtherwiseDefinedOuterOperation() throws {
        for expression in [
            "1/x", "(1/x)^0", "x^0", "x^{-1}", "(-1)^{0.5}", #"\tan(\pi/2)"#,
            #"\sqrt{-1}"#, #"\arccos(2)"#, #"\arcsin(-2)"#, #"\ln(x)"#, #"\log(-1)"#, #"\exp(9999)"#
        ] {
            let row = try XCTUnwrap(program("y=" + expression).rows.first)
            XCTAssertTrue(row.evaluate(x: 0, parameters: [:]).isNaN, expression)
        }
        let row = try XCTUnwrap(program("y=1/(x-0.13)^2").rows.first)
        XCTAssertEqual(row.instructions, [.constant(1), .x, .constant(0.13), .subtract, .constant(2), .power, .divide])
    }

    func testRejectsUnsupportedOrAmbiguousEquationsAsAWhole() throws {
        for source in [
            "", "x", "y=", "y=x+", "a=x", "x^2+y^2=1", "x(x)=1", "y=y", "y=t", "y=x_2", "y=x₂",
            #"y \le x"#, #"y=\oint f"#, #"y=\begin{bmatrix}1\end{bmatrix}"#, "y=x%comment",
            #"y=x\\y=2"#, "y=x\ny=x\ny=x\ny=x\ny=x", "f(x)=x\nf(x)=1", "f(x)=f(x)",
            "f(x)=x\ny=f(x)", "y=g\ng(x)=x", "y=x\ny=x+", "y=ab\n2", "y=1=2",
            "y=x^2^3", "y=1/2x", "y=x/2/3", "y=1..2", "y=1 2", "y=()", "y=|x", "y=x)",
            "y=sin(x)", "y=cos x", "y=foo(x)", #"y=\sin bx"#, #"y=\log_2(x)"#, #"y=\sinx"#,
            #"y=\left(x)"#, #"y=\right(x)"#, #"y=\sqrt x"#, #"y=\frac{x}{1"#, #"y=\frac{1}{x}!"#
        ] {
            try reject(source)
        }
    }

    func testBareFunctionsCannotBecomeSliderProducts() {
        for source in ["y=exp x", "y=max(x)", "y=arcsin(x)", "y=asin(x)", "y=sin x", "y=sin(x)"] {
            guard case .unsupported = MathExpressionCompiler.compileCartesian(source) else {
                XCTFail("Unexpectedly compiled \(source)")
                continue
            }
        }
    }

    func testDeeplyNestedSumsProductsAndPowersStayWithinTheEvaluationStack() throws {
        let source = "y=" + String(repeating: "1+2*1^{", count: 32) + "x" + String(repeating: "}", count: 32)
        let row = try XCTUnwrap(program(source).rows.first)
        XCTAssertEqual(row.evaluate(x: 1, parameters: [:]), 3)
        XCTAssertEqual(try reject("y=" + String(repeating: "\\sqrt{", count: 33) + "x" +
                String(repeating: "}", count: 33)).code, .depth)
    }

    func testBareFunctionArgumentsStopBeforeAmbiguousExplicitProductsAndDivision() throws {
        for source in [#"y=\sin x/2"#, #"y=\sin 2\cdot x"#, #"y=\sin^2 x*2"#, #"y=\cos x\times a"#] {
            guard case .unsupported(let diagnostic) = MathExpressionCompiler.compileCartesian(source) else {
                XCTFail("Ambiguous argument compiled \(source)")
                continue
            }
            XCTAssertEqual(diagnostic.code, .functionArgument)
        }
        for (source, expected) in [
            (#"y=\sin(x/2)"#, 1.0), (#"y=\sin(x)/2"#, 0), (#"y=\sin(2\cdot x)"#, 0),
            (#"y=\sin(2)\cdot x"#, 2.856642116043664)
        ] {
            let row = try XCTUnwrap(program(source).rows.first)
            XCTAssertEqual(row.evaluate(x: .pi, parameters: [:]), expected, accuracy: 1e-12, source)
        }
    }

    func testThinSpaceCannotConsumeARequiredTeXArgument() throws {
        for source in [
            #"y=x^\,2"#,
            #"y=\sin^\,2 x"#,
            #"y=\frac\,{1}{x}"#,
            #"y=\frac{1}\,{x}"#,
            #"y=\sqrt\,{x}"#,
            #"y=\left\,(x\right)"#,
            #"y=x\,^2"#
        ] {
            guard case .unsupported(let diagnostic) = MathExpressionCompiler.compileCartesian(source) else {
                XCTFail("Unexpectedly dropped spacing in \(source)")
                continue
            }
            XCTAssertEqual((source as NSString).substring(with: diagnostic.range), #"\,"#)
        }
        let row = try XCTUnwrap(program(#"y=2\,x+\sin\,x"#).rows.first)
        XCTAssertEqual(row.evaluate(x: .pi / 2, parameters: [:]), .pi + 1, accuracy: 1e-12)
    }

    func testHigherTangentPolesAndTheirNearestFiniteNeighbors() throws {
        let row = try XCTUnwrap(program(#"y=\tan(x)"#).rows.first)
        for n in [-101.0, -17, -11, -1, 1, 11, 17, 101] {
            let pole = n * .pi / 2
            XCTAssertTrue(row.evaluate(x: pole, parameters: [:]).isNaN, "\(n)")
            XCTAssertTrue(row.evaluate(x: pole.nextDown, parameters: [:]).isFinite)
            XCTAssertTrue(row.evaluate(x: pole.nextUp, parameters: [:]).isFinite)
        }
        let constant = try XCTUnwrap(program(#"y=\tan(11\pi/2)"#).rows.first)
        XCTAssertTrue(constant.evaluate(x: 0, parameters: [:]).isNaN)
    }

    func testLimitDiagnosticsContainWholeSurrogatePairs() throws {
        for count in [4095, 4096, 512] {
            let source = "y=" + String(repeating: "x", count: count - 2) + "🧶"
            let diagnostic = try reject(source)
            XCTAssertEqual(diagnostic.code, count == 512 ? .tokenCount : .sourceLength)
            XCTAssertEqual(diagnostic.range, NSRange(location: count, length: 2))
            let range = try XCTUnwrap(Range(diagnostic.range, in: source))
            XCTAssertEqual(source[range], "🧶")
        }
    }

    func testDiagnosticsReferenceOriginalUTF16() throws {
        let bad = try reject("y=x\r\ny=2🧶")
        XCTAssertEqual(bad.range, NSRange(location: 8, length: 2))
        let subscriptError = try reject("  y = x_2")
        XCTAssertEqual(subscriptError.range, NSRange(location: 7, length: 1))
        let inverse = try reject(#"y=\sin^{-1}x"#)
        XCTAssertTrue(inverse.localizedDescription.contains(#"\arcsin(x)"#))
        XCTAssertTrue(try reject("y={x+1}^2").localizedDescription.contains("괄호"))
    }

    func testResourceBoundariesAndMalformedPrefixes() throws {
        _ = try program("y=abcdfg")
        try reject("y=abcdfgh")
        _ = try program("y=x" + String(repeating: " ", count: 4093))
        try reject("y=x" + String(repeating: " ", count: 4094))
        let tokens = "y=" + String(repeating: "x", count: 510)
        _ = try program(tokens)
        try reject(tokens + "x")
        for n in [1, 8, 32, 33, 120] {
            let nested = "y=" + String(repeating: "(", count: n) + "x" + String(repeating: ")", count: n)
            if n <= 32 { _ = try program(nested) } else { try reject(nested) }
            try reject(String(nested.dropLast()))
            try reject("y=" + String(repeating: "-", count: n + 33) + "x")
        }
        for space in ["", " ", "\t", " \t "] {
            let full = "y" + space + "=\\frac{1" + space + "}{\\sqrt{x}}"
            for end in full.indices {
                try reject(String(full[..<end]))
            }
            _ = try program(full)
        }
    }

    func testCacheStoresSuccessAndFailureSeparatelyWithExactTextAndBoundedEviction() {
        var cache = MathExpressionCache(capacity: 2)
        let good = cache.compileCartesian("y=x")
        let bad = cache.compileCartesian("y=é")
        XCTAssertEqual(cache.cachedResult(for: "y=x"), good)
        XCTAssertEqual(cache.cachedResult(for: "y=é"), bad)
        XCTAssertNil(cache.cachedResult(for: "y=e\u{301}"))
        XCTAssertNil(cache.cachedResult(for: "y = x"))
        XCTAssertEqual(cache.compileCartesian("y=x"), good)
        _ = cache.compileCartesian("y=1")
        XCTAssertNil(cache.cachedResult(for: "y=é"))
        XCTAssertEqual(cache.cachedResult(for: "y=x"), good)
    }
}
