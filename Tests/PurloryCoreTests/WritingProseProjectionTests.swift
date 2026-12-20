import Foundation
@testable import PurloryCore
@testable import PurloryDocumentEngine
@testable import PurloryIntelligence
@testable import PurloryWorkspaceUI
import XCTest

final class WritingProseProjectionTests: XCTestCase {
    func testProseExclusionsAndReversibleOffsets() throws {
        let source = """
        # 제목
        - 할**수** 있다. `제외코드` [보이는 말](https://excluded.invalid)
        <p align="center"><font color="#FF0000" size="18">붉은 *문장*</font></p>
        ```
        제외펜스
        ```
        ![제외그림](image.png)
        앞 $제외수식$ 뒤
        $$
        제외표시수식
        $$
        """
        let index = WritingProjectionIndex()
        index.reset(source: source)
        let windows = Array(index.windows(intersecting: .init(location: 0, length: source.utf16.count)))
        let prose = windows.map(\.text).joined()
        for expected in ["제목", "할수 있다.", "보이는 말", "붉은 문장", "앞", "뒤"] {
            XCTAssertTrue(prose.contains(expected), expected)
        }
        for excluded in ["제외", "https://", "image.png", "font", "align", "**"] {
            XCTAssertFalse(prose.contains(excluded), excluded)
        }
        let window = try XCTUnwrap(windows.first)
        let formatted = (window.text as NSString).range(of: "할수")
        let ranges = try XCTUnwrap(index.sourceRanges(for: .init(formatted), in: window))
        XCTAssertEqual(ranges.map { (source as NSString).substring(with: $0.nsRange) }, ["할", "수"])
        XCTAssertNil(window.contiguousSourceRange(for: .init(formatted)))
        let label = (window.text as NSString).range(of: "보이는 말")
        let labelRange = try XCTUnwrap(window.contiguousSourceRange(for: .init(label)))
        XCTAssertEqual((source as NSString).substring(with: labelRange.nsRange), "보이는 말")
    }

    func testDuplicateFormattedAndEmojiSpans() throws {
        let source = "**같은 말** 🙂한\n같은 말 🙂한"
        let index = WritingProjectionIndex()
        index.reset(source: source)
        let window = try XCTUnwrap(index.windows(intersecting: .init(location: 0, length: source.utf16.count)).first)
        let ns = window.text as NSString
        let first = ns.range(of: "같은 말")
        let second = ns.range(
            of: "같은 말",
            range: NSRange(location: NSMaxRange(first), length: ns.length - NSMaxRange(first))
        )
        let a = try XCTUnwrap(window.contiguousSourceRange(for: .init(first)))
        let b = try XCTUnwrap(window.contiguousSourceRange(for: .init(second)))
        XCTAssertNotEqual(a.location, b.location)
        XCTAssertEqual(a.location, 2)
        XCTAssertEqual(b.location, (source as NSString).range(of: "\n").location + 1)
        let emoji = ns.range(of: "🙂한")
        let mapped = try XCTUnwrap(window.contiguousSourceRange(for: .init(emoji)))
        XCTAssertEqual((source as NSString).substring(with: mapped.nsRange), "🙂한")
        XCTAssertNil(window.contiguousSourceRange(for: .init(location: ns.length, length: 1)))
    }

    func testSharedInlineScannerPreservesNestedFontAndCodeSemantics() {
        let source = "<font size=\"18\" color=\"#ab12ef\">***굵게*** `*코드*`</font> 끝"
        let spans = MarkdownInlineScanner.scan(source)
        let parsed = InlineMarkdown.parse(source)
        XCTAssertEqual(spans.map(\.text), parsed.map(\.text))
        XCTAssertEqual(spans.map(\.text).joined(), "굵게 *코드* 끝")
        XCTAssertEqual(spans.first?.style.color, "AB12EF")
        XCTAssertTrue(spans.first?.style.bold == true)
        XCTAssertTrue(spans.first?.style.italic == true)
        XCTAssertEqual(spans.first?.style.fontSize, 18)
        XCTAssertEqual(spans.first { $0.style.code }?.text, "*코드*")
        for span in spans {
            XCTAssertEqual((source as NSString).substring(with: span.sourceRange), span.text)
        }
    }

    func testMixedMarkupMapsAreExactAndSourceIsRetained() throws {
        let fragments = [
            "일반 문장🙂한 ",
            "할**수** 있다. ",
            "`코드` ",
            "[**말**](https://example.invalid) ",
            "$x_y$ ",
            "![그림](asset.png) ",
            "<font size=\"18\">가 *나*</font> ",
            "\n```\n코드\n```\n",
            "\n$$\nx\n$$\n"
        ]
        var seed: UInt64 = 42
        for _ in 0 ..< 20 {
            let source = (0 ..< 100).map { _ in
                seed = seed &* 6_364_136_223_846_793_005 &+ 1
                return fragments[Int(seed % UInt64(fragments.count))]
            }.joined()
            let blocks = WritingProseProjection.blocks(source: source)
            XCTAssertEqual(blocks.map(\.sourceText).joined(), source)
            XCTAssertTrue(blocks.allSatisfy(\.hasValidMap))
            let index = WritingProjectionIndex()
            index.reset(source: source)
            for window in index.windows(intersecting: .init(location: 0, length: source.utf16.count)) {
                for segment in window.segments where segment.eligible {
                    let mapped = try XCTUnwrap(window.contiguousSourceRange(for: .init(segment.prose)))
                    XCTAssertEqual(Array((source as NSString).substring(with: mapped.nsRange).utf16),
                                   Array((window.text as NSString).substring(with: segment.prose).utf16))
                }
            }
        }
    }

    func testProjectionSharesMathAndBlockDelimiterSemantics() {
        let source = ">literal\n$$$\n이어지는 문장\n  $$\n숨긴수식\n$$\n달러 \\$x\\$ 와 $5와 $10. $x$ 뒷문장"
        let index = WritingProjectionIndex()
        index.reset(source: source)
        let prose = index.windows(intersecting: .init(location: 0, length: source.utf16.count)).map(\.text).joined()
        XCTAssertTrue(prose.contains(">literal"))
        XCTAssertTrue(prose.contains("이어지는 문장"))
        XCTAssertFalse(prose.contains("숨긴수식"))
        XCTAssertTrue(prose.contains("\\$x\\$"))
        XCTAssertTrue(prose.contains("$5와 $10"))
        XCTAssertTrue(prose.contains("뒷문장"))
        let sourceMath = (source as NSString).range(of: "$x$", options: .backwards)
        for window in index.windows(intersecting: .init(location: 0, length: source.utf16.count)) {
            XCTAssertFalse(window.segments
                .contains { $0.eligible && NSIntersectionRange($0.source, sourceMath).length > 0 })
        }
    }

    func testBalancedLinkAndImageDestinationsNeverBecomeProse() {
        for source in [
            "[보이는 말](https://example.invalid/(x)/비밀주소 \"비밀제목\") 끝",
            "[보이는 말](<https://example.invalid/비밀주소>) 끝",
            "![비밀설명](folder/(x)/비밀주소.png){width=120} 끝"
        ] {
            let index = WritingProjectionIndex()
            index.reset(source: source)
            let prose = index.windows(intersecting: .init(location: 0, length: source.utf16.count)).map(\.text).joined()
            XCTAssertTrue(prose.contains("끝"))
            XCTAssertFalse(prose.contains("비밀"))
            XCTAssertFalse(prose.contains("width"))
            if !source.hasPrefix("!") { XCTAssertTrue(prose.contains("보이는 말")) }
        }
        for malformed in ["[말\\", "[말](주소\\", "[말](주소 \"제목\\"] {
            let blocks = WritingProseProjection.blocks(source: malformed)
            XCTAssertEqual(blocks.map(\.sourceText).joined(), malformed)
            XCTAssertTrue(blocks.allSatisfy(\.hasValidMap))
        }
    }

    func testSharedReferenceScannersRejectTrailingEscapes() {
        let label = "말\\"[...], destination = "주소\\"[...], title = "\"제목\\"[...]
        XCTAssertNil(ImageReferenceParser.scanAlt(label, from: label.startIndex))
        XCTAssertNil(ImageReferenceParser.scanPlainDestination(destination, from: destination.startIndex))
        XCTAssertNil(ImageReferenceParser.scanUntilUnescaped(
            destination,
            from: destination.startIndex,
            stoppingAt: ">"
        ))
        XCTAssertNil(ImageReferenceParser.scanTitle(title, from: title.startIndex))
    }

    func testMathScannerIgnoresZeroLengthSkipsAndAsymmetricDisplaySkipStaysLinear() {
        let singleZero = MathScanner.regions(in: "$$x$$", skipping: [NSRange(location: 4, length: 0)])
        XCTAssertEqual(singleZero.count, 1)
        XCTAssertEqual(singleZero.first?.range, NSRange(location: 0, length: 5))

        let multiZero = MathScanner.regions(
            in: "$$x$$ a",
            skipping: [NSRange(location: 4, length: 0), NSRange(location: 6, length: 1)]
        )
        XCTAssertEqual(multiZero.count, 1)
        XCTAssertEqual(multiZero.first?.range, NSRange(location: 0, length: 5))

        let repeatedDollars = String(repeating: "$$", count: 2048)
        let asymmetricSkips = (0 ..< 2048).map { NSRange(location: $0 * 2 + 1, length: 1) }
        let start = ContinuousClock.now
        let regions = MathScanner.regions(in: repeatedDollars, skipping: asymmetricSkips)
        let elapsed = start.duration(to: .now)
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        XCTAssertTrue(regions.isEmpty)
        XCTAssertLessThan(seconds, 0.1, "Asymmetric display skip ranges must stay linear (took \(seconds)s)")
    }

    func testLinkDestinationsIsolateInlineDelimitersWhilePreservingWrappedAndLabelFormatting() {
        let successive = [
            "[첫째](https://a/$1) 사이 [둘째](https://b/$2)",
            "[첫째](https://a/`1) 사이 [둘째](https://b/`2)",
            "[첫째](https://a/*1) 사이 [둘째](https://b/*2)",
            "[첫째](https://a/**1**) 사이 [둘째](https://b/~~2~~)",
            "[첫째](https://a/1 '<font color=\"#112233\">') 사이 [둘째](https://b/2 '</font>')",
            "[첫째](https://a/1 \"title $1\") 사이 [둘째](https://b/2 \"title $2\")",
            "[첫째](https://a/1 \"title `1\") 사이 [둘째](https://b/2 \"title `2\")"
        ]
        for line in successive {
            let spans = MarkdownInlineScanner.scan(line)
            XCTAssertEqual(spans.map(\.text).joined(), line, "Delimiters inside URLs must not strip markers in \(line)")
            XCTAssertTrue(
                spans
                    .allSatisfy {
                        !$0.style.code && !$0.style.italic && !$0.style.bold && !$0.style.strikethrough && $0.style
                            .color == nil
                    },
                line
            )

            let index = WritingProjectionIndex()
            index.reset(source: line)
            let prose = index.windows(intersecting: .init(location: 0, length: line.utf16.count)).map(\.text).joined()
            XCTAssertTrue(prose.contains("첫째"), line)
            XCTAssertTrue(prose.contains("사이"), line)
            XCTAssertTrue(prose.contains("둘째"), line)
            XCTAssertFalse(prose.contains("https://"), line)
        }

        // Bold wrapping a complete link must keep round-trip styling and prose eligibility.
        let wrapped = "**[보이는 말](https://a/$1)** 끝"
        let wrappedSpans = MarkdownInlineScanner.scan(wrapped)
        XCTAssertEqual(wrappedSpans.first?.style.bold, true)
        XCTAssertEqual(wrappedSpans.first?.text, "[보이는 말](https://a/$1)")
        let wrappedIndex = WritingProjectionIndex()
        wrappedIndex.reset(source: wrapped)
        let wrappedProse = wrappedIndex.windows(intersecting: .init(location: 0, length: wrapped.utf16.count))
            .map(\.text).joined()
        XCTAssertTrue(wrappedProse.contains("보이는 말"))
        XCTAssertTrue(wrappedProse.contains("끝"))
        XCTAssertFalse(wrappedProse.contains("https://"))

        // Parenthetical inline code/math containing link openers must stay protected.
        for parenthetical in ["(예: `[a](url`) 다음 문장", "(예: $[a](url$) 다음 문장"] {
            let index = WritingProjectionIndex()
            index.reset(source: parenthetical)
            let prose = index.windows(intersecting: .init(location: 0, length: parenthetical.utf16.count)).map(\.text)
                .joined()
            XCTAssertTrue(prose.contains("다음 문장"), parenthetical)
            XCTAssertFalse(prose.contains("url"), parenthetical)
        }
    }

    func testMultiSpanLabelAndBracketedNotesPreserveLinksSyncAsyncParityAndLinearity() async throws {
        struct Case {
            let line: String
            let expectedLinks: [String]
            let expectedCode: [String]
            let expectedMath: [String]
            let eligible: [String]
            let excluded: [String]
        }
        let cases: [Case] = [
            Case(
                line: "[show `x](target) [LITERAL` and `]` here](url) NORMAL `after` END",
                expectedLinks: ["[show `x](target) [LITERAL` and `]` here](url)"],
                expectedCode: ["x](target) [LITERAL", "]", "after"],
                expectedMath: [],
                eligible: ["show", "and", "here", "NORMAL", "END"],
                excluded: ["LITERAL", "url", "after"]
            ),
            Case(
                line: "[show $x](target) [LITERAL$ and $]$ here](url) NORMAL $after$ END",
                expectedLinks: ["[show $x](target) [LITERAL$ and $]$ here](url)"],
                expectedCode: [],
                expectedMath: ["x](target) [LITERAL", "]", "after"],
                eligible: ["show", "and", "here", "NORMAL", "END"],
                excluded: ["LITERAL", "url", "after"]
            ),
            Case(
                line: "[show `[` and `x](target) [LITERAL` and `]` here](url) NORMAL `after` END",
                expectedLinks: ["[show `[` and `x](target) [LITERAL` and `]` here](url)"],
                expectedCode: ["[", "x](target) [LITERAL", "]", "after"],
                expectedMath: [],
                eligible: ["show", "and", "here", "NORMAL", "END"],
                excluded: ["LITERAL", "url", "after"]
            ),
            Case(
                line: "[show `]` and c`d](https://a/`1) NORMAL",
                expectedLinks: ["[show `]` and c`d](https://a/`1)"],
                expectedCode: ["]"],
                expectedMath: [],
                eligible: ["show", "and", "c`d", "NORMAL"],
                excluded: ["https://a/`1"]
            ),
            Case(
                line: "[show `]` and c`d](https://a) NORMAL [둘째](https://b/`2)",
                expectedLinks: ["[show `]` and c`d](https://a)", "[둘째](https://b/`2)"],
                expectedCode: ["]"],
                expectedMath: [],
                eligible: ["show", "and", "c`d", "NORMAL", "둘째"],
                excluded: ["https://a", "https://b/`2"]
            ),
            Case(
                line: "[참고: `foo](bar)` 를 보세요] NORMAL `after` END",
                expectedLinks: [],
                expectedCode: ["foo](bar)", "after"],
                expectedMath: [],
                eligible: ["참고:", "를 보세요]", "NORMAL", "END"],
                excluded: ["foo](bar)", "after"]
            ),
            Case(
                line: "[첫`째](https://a/`1) NORMAL `after` END",
                expectedLinks: ["[첫`째](https://a/`1)"],
                expectedCode: ["after"],
                expectedMath: [],
                eligible: ["첫`째", "NORMAL", "END"],
                excluded: ["https://a/`1", "after"]
            ),
            Case(
                line: "![사`진](img.png){custom=`p} NORMAL [둘째](https://b/`2)",
                expectedLinks: ["![사`진](img.png){custom=`p}", "[둘째](https://b/`2)"],
                expectedCode: [],
                expectedMath: [],
                eligible: ["NORMAL", "둘째"],
                excluded: ["사`진", "custom=`p", "https://b/`2"]
            ),
            Case(
                line: "[첫`째](https://a) NORMAL ![사진](img.png){custom=`p}",
                expectedLinks: ["[첫`째](https://a)", "![사진](img.png){custom=`p}"],
                expectedCode: [],
                expectedMath: [],
                eligible: ["첫`째", "NORMAL"],
                excluded: ["https://a", "사진", "custom=`p"]
            ),
            Case(
                line: "[show `x](target) [LITERAL` and `]` here](https://a/`1) NORMAL [둘째](https://b/`2) `after` END",
                expectedLinks: ["[show `x](target) [LITERAL` and `]` here](https://a/`1)", "[둘째](https://b/`2)"],
                expectedCode: ["x](target) [LITERAL", "]", "after"],
                expectedMath: [],
                eligible: ["show", "and", "here", "NORMAL", "둘째", "END"],
                excluded: ["LITERAL", "https://a/`1", "https://b/`2", "after"]
            )
        ]

        for testCase in cases {
            let ns = testCase.line as NSString
            let syncLinks = MarkdownLinkScanner.links(in: testCase.line)
            let asyncScan = await MarkdownLinkScanner.scan(
                in: testCase.line,
                trackUnclosed: false,
                checkpoint: { true }
            )
            let asyncLinks = try XCTUnwrap(asyncScan?.links)
            XCTAssertEqual(syncLinks, asyncLinks, "Sync/async links must match for \(testCase.line)")
            XCTAssertEqual(
                syncLinks.map { ns.substring(with: $0.source) },
                testCase.expectedLinks,
                "Links mismatch for \(testCase.line)"
            )

            let inlineSpans = MarkdownInlineScanner.scan(testCase.line, links: syncLinks)
            XCTAssertEqual(
                inlineSpans.filter(\.style.code).map(\.text),
                testCase.expectedCode,
                "Code spans mismatch for \(testCase.line)"
            )

            let mathSkips = inlineSpans.filter(\.style.code).map(\.sourceRange) + syncLinks.map(\.opaqueRange)
            let mathRegions = MathScanner.regions(in: testCase.line, skipping: mathSkips)
            XCTAssertEqual(
                mathRegions.map(\.latex),
                testCase.expectedMath,
                "Math regions mismatch for \(testCase.line)"
            )

            let syncRuns = WritingProseProjection.inlineRuns(testCase.line, offset: 0)
            let rawAsyncRuns = await WritingProseProjection.deferredLineRuns(in: testCase.line, checkpoint: { true })
            let asyncRuns = try XCTUnwrap(rawAsyncRuns)
            XCTAssertEqual(
                syncRuns.filter(\.eligible).map(\.source),
                asyncRuns.filter(\.eligible).map(\.source),
                "Sync/async eligible runs must match for \(testCase.line)"
            )
            let prose = syncRuns.filter(\.eligible).map { ns.substring(with: $0.source) }.joined()
            for token in testCase.eligible {
                XCTAssertTrue(prose.contains(token), "Expected '\(token)' eligible in \(testCase.line), got: \(prose)")
            }
            for token in testCase.excluded {
                XCTAssertFalse(prose.contains(token), "Expected '\(token)' excluded in \(testCase.line), got: \(prose)")
            }
        }

        // Linearity & cooperative yielding check on repeated multi-code-span labels with delimiter-bearing URLs.
        let unit = "[show `x](target) [LITERAL` and `]` here](https://a/`1) NORMAL `after` "
        let longLine = String(repeating: unit, count: 400)
        var yields = 0
        let start = ContinuousClock.now
        let rawLongAsyncRuns = await WritingProseProjection.deferredLineRuns(in: longLine, checkpoint: {
            yields += 1
            await Task.yield()
            return true
        })
        let asyncRuns = try XCTUnwrap(rawLongAsyncRuns)
        let elapsed = start.duration(to: .now)
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        XCTAssertGreaterThan(yields, 0, "Long multi-code-span label line must cooperatively yield")
        XCTAssertLessThan(seconds, 0.5, "Repeated multi-code-span labels must stay linear (took \(seconds)s)")
        let syncRuns = WritingProseProjection.inlineRuns(longLine, offset: 0)
        XCTAssertEqual(asyncRuns.filter(\.eligible).map(\.source), syncRuns.filter(\.eligible).map(\.source))
        let longNS = longLine as NSString
        let eligibleText = syncRuns.filter(\.eligible).map { longNS.substring(with: $0.source) }.joined()
        XCTAssertEqual(eligibleText.components(separatedBy: "NORMAL").count - 1, 400)
        XCTAssertFalse(eligibleText.contains("LITERAL"))
        XCTAssertFalse(eligibleText.contains("https://"))
    }
}
