import Foundation
@testable import PurloryDocumentEngine
import XCTest

final class MathGraphSourceTests: XCTestCase {
    func testParsesVersionedAndUnversionedV1HeadersWithExactRawUTF16Range() throws {
        let raw = "\n  % plot: v=1, x=[-4,4], y=[-3,3], b=2, a=1.5[-3,3], grid=0\ny = a\\sin(bx)\n"
        let projected = MathGraphSource.extract(rawSource: raw, isCompleteDisplay: true)
        XCTAssertEqual(projected.rawSource, raw)
        XCTAssertEqual(projected.equationSource.trimmingCharacters(in: .whitespacesAndNewlines), "y = a\\sin(bx)")
        let directiveRange = try XCTUnwrap(projected.directiveRange)
        XCTAssertEqual(
            (raw as NSString).substring(with: directiveRange),
            "  % plot: v=1, x=[-4,4], y=[-3,3], b=2, a=1.5[-3,3], grid=0"
        )
        guard case .supported(let settings) = projected.status else {
            return XCTFail("Expected supported settings, got \(projected.status)")
        }
        XCTAssertEqual(settings.xSpan, MathAxisSpan(lower: -4, upper: 4))
        XCTAssertEqual(settings.ySpan, MathAxisSpan(lower: -3, upper: 3))
        XCTAssertFalse(settings.gridEnabled)
        XCTAssertEqual(
            settings.encodedDirective(),
            "% plot: v=1, x=[-4,4], y=[-3,3], grid=0, a=1.5[-3,3], b=2"
        )
    }

    func testRejectsFutureVersionsDuplicatesMalformedNumbersAndIncompleteBlocksSafely() {
        let future = MathGraphSource.extract(
            rawSource: "% plot: v=9, kind=hypermesh\ny = x",
            isCompleteDisplay: true
        )
        if case .unsupportedVersion(let v) = future.status {
            XCTAssertEqual(v, 9)
        } else {
            XCTFail("Expected unsupportedVersion, got \(future.status)")
        }
        XCTAssertEqual(future.equationSource.trimmingCharacters(in: .whitespacesAndNewlines), "y = x")

        let duplicate = MathGraphSource.extract(
            rawSource: "% plot: v=1, a=1, a=2\ny = ax",
            isCompleteDisplay: true
        )
        if case .invalid = duplicate.status {} else { XCTFail("Expected invalid on duplicate key") }

        let incomplete = MathGraphSource.extract(
            rawSource: "% plot: v=1, x=[-4,4]\ny = x",
            isCompleteDisplay: false
        )
        XCTAssertEqual(incomplete.status, .absent)
        XCTAssertEqual(incomplete.equationSource, "% plot: v=1, x=[-4,4]\ny = x")

        let escapedPercent = MathGraphSource.extract(
            rawSource: "\\% plot: v=1\ny = x",
            isCompleteDisplay: true
        )
        XCTAssertEqual(escapedPercent.status, .absent)
    }

    func testUnversionedBindingUsesParameterOrderAndPreservesExplicitRanges() throws {
        let raw = "% plot: b=+2e+0, a=-1.5E-1[-5,5]\r\ny=ax+b"
        let source = MathGraphSource.extract(rawSource: raw, isCompleteDisplay: true)
        XCTAssertEqual(source.equationSource, "y=ax+b")
        XCTAssertEqual(source.delimiterForm, .consumed)
        guard case .supported(let settings) = source.status else { return XCTFail("Expected v1") }
        XCTAssertEqual(settings.version, 1)
        XCTAssertTrue(settings.gridEnabled)
        XCTAssertEqual(settings.parameters.map(\.name), ["a", "b"])
        XCTAssertEqual(settings.encodedDirective(), "% plot: v=1, x=[-5,5], y=[-5,5], a=-0.15[-5,5], b=2")
        let bound = try settings.binding(to: ["b", "a", "c"]).get()
        XCTAssertEqual(bound.map(\.name), ["b", "a", "c"])
        XCTAssertEqual(bound.map(\.hasCustomRange), [false, true, false])
        XCTAssertEqual(bound.map(\.value), [2, -0.15, 1])
        XCTAssertEqual(bound.last?.range, MathAxisSpan(lower: -5, upper: 5))
        XCTAssertEqual(settings.binding(to: ["a"]), .failure(.unknownParameter("b")))
    }

    func testReservedHeaderBoundariesAndDuplicates() throws {
        for raw in ["a=1\n% plot: a=1", "% ordinary\n% plot: a=2", "% Plot: a=1", "x = 1 % plot: a=2"] {
            let source = MathGraphSource.extract(rawSource: raw, isCompleteDisplay: true)
            XCTAssertEqual(source.status, .absent)
            XCTAssertEqual(source.equationSource, raw)
            XCTAssertNil(source.directiveRange)
        }
        let raw = "$$\r\n\r\n  % plot: a=1\r\ny=x\r\n% plot: a=2\r\n$$"
        let source = MathGraphSource.extract(rawSource: raw, isCompleteDisplay: true, delimiterForm: .multiline)
        XCTAssertEqual(source.status, .invalid("중복된 % plot 헤더가 있습니다"))
        XCTAssertEqual(source.rawSource, raw)
        XCTAssertEqual(source.delimiterForm, .multiline)
        XCTAssertTrue(source.isCompleteDisplay)
        XCTAssertEqual((raw as NSString).substring(with: try XCTUnwrap(source.directiveRange)), "  % plot: a=1")
        XCTAssertEqual(source.equationSource.trimmingCharacters(in: .whitespacesAndNewlines), "y=x")
    }

    func testBoundsAndGrammarRejectLossyInput() {
        for payload in [
            "",
            "grid=2",
            "v=1,",
            "v=1, v=1",
            "kind=cartesian",
            "a=1=2",
            "a=1.",
            "a=.1",
            "a=1e-999",
            "a=1e999",
            "a=NaN",
            "a=-inf",
            "a=١",
            "a=1garbage",
            "a=6",
            "a=6[1,5]",
            "x=[2,1]",
            "x=[0,0]",
            "x=[0,1e-9]",
            "x=[0,1e7]",
            "y=[-1e308,1e308]",
            "x=[[0,1]]",
            "x=[1,2",
            "x=1,2]",
            "y=[1,2]extra",
            "x=[1,2,3]"
        ] {
            let raw = "% plot: " + payload + "\ny=x"
            let projection = MathGraphSource.extract(rawSource: raw, isCompleteDisplay: true)
            XCTAssertEqual(projection.rawSource, raw)
            XCTAssertEqual(projection.equationSource, "y=x")
            guard case .invalid = projection.status else { return XCTFail(payload) }
        }
        let line = "% plot: v=1"
        let maximum = String(repeating: " ", count: 1024 - line.utf8.count) + line
        guard case .supported = MathGraphSource.extract(rawSource: maximum, isCompleteDisplay: true).status,
              case .invalid = MathGraphSource.extract(rawSource: maximum + " ", isCompleteDisplay: true).status
        else { return XCTFail("The 1 KiB limit includes indentation and trailing whitespace") }
    }
}

extension MathGraphSourceTests {
    func testEditableInteriorUsesUTF16AndExcludesSyntaxOnlyWhenComplete() throws {
        for (raw, expected) in [
            ("$$\n% plot: a=2\ny=ax\n$$", "y=ax"),
            ("$$  % plot: a=2\ny=ax  $$", "y=ax  "),
            ("$$\r\n% plot: a=1\r\n한글 🧵\r\n$$", "한글 🧵"),
            ("$$\nf(x)=1\ng(x)=2\n$$", "f(x)=1\ng(x)=2"),
            ("$$\n\n$$", "")
        ] {
            let projection = MathGraphSource.extract(rawSource: raw, isCompleteDisplay: true, delimiterForm: .multiline)
            let range = try XCTUnwrap(projection.equationRange)
            XCTAssertEqual((raw as NSString).substring(with: range), expected)
            XCTAssertNil(MathGraphSource.extract(rawSource: raw, isCompleteDisplay: false, delimiterForm: .multiline)
                .equationRange)
        }
    }
}
