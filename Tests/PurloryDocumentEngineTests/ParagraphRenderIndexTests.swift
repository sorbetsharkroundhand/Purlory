import Foundation
@testable import PurloryDocumentEngine
@testable import PurloryFoundation
import XCTest

final class ParagraphRenderIndexTests: XCTestCase {
    private typealias Record = ParagraphRenderIndex.Record

    func testUTF16LookupAndMathRunCrossingWindowEdges() {
        let records = [
            Record(length: "한글🙂\n".utf16.count, block: .p),
            Record(length: 5, block: .math, open: true),
            Record(length: 4, block: .math, close: true),
            Record(length: 2, block: .image)
        ]
        let index = ParagraphRenderIndex(records: records)
        let start = records[0].length
        let queried = index.paragraphs(in: NSRange(location: start + 1, length: 5))
        XCTAssertEqual(queried.map(\.record), Array(records[1 ... 2]))
        XCTAssertEqual(
            queried.map(\.range),
            [NSRange(location: start, length: 5), NSRange(location: start + 5, length: 4)]
        )
        XCTAssertEqual(index.mathRun(containing: start + 6), NSRange(location: start, length: 9))
        XCTAssertNil(index.mathRun(containing: 0))
        XCTAssertEqual(index.paragraphs(in: NSRange(location: start + 9, length: 0)).first?.record.block, .image)
    }

    func testLocalReplacementRebasesLaterLocationsAndRejectsUnalignedRange() {
        let index = ParagraphRenderIndex(records: [
            .init(length: 3, block: .p),
            .init(length: 5, block: .math),
            .init(length: 2, block: .image)
        ])
        XCTAssertFalse(index.replace(NSRange(location: 4, length: 1), with: [.init(length: 9, block: .code)]))
        XCTAssertTrue(index.replace(
            NSRange(location: 3, length: 5),
            with: [.init(length: 2, block: .code), .init(length: 4, block: .p)]
        ))
        XCTAssertEqual(index.utf16Length, 11)
        XCTAssertEqual(index.paragraphCount, 4)
        XCTAssertEqual(
            index.paragraphs(in: NSRange(location: 9, length: 2)).first?.range,
            NSRange(location: 9, length: 2)
        )
        XCTAssertEqual(index.paragraphs(in: NSRange(location: 11, length: 0)).first?.record.block, .image)
        XCTAssertTrue(index.replace(NSRange(location: 0, length: 11), with: []))
        XCTAssertTrue(index.paragraphs(in: NSRange(location: 0, length: 0)).isEmpty)
        XCTAssertTrue(index.replace(NSRange(location: 0, length: 0), with: [.init(length: 7, block: .p)]))
        XCTAssertTrue(index.replace(NSRange(location: 7, length: 0), with: [.init(length: 3, block: .image)]))
        XCTAssertEqual(index.utf16Length, 10)
    }

    func testRepeatedInsertDeleteMoveMatchesFlatParagraphOracle() {
        var oracle = (0 ..< 80).map { Record(length: $0 % 7 + 1, block: $0 % 9 == 0 ? .image : .p) }
        let index = ParagraphRenderIndex(records: oracle)
        for step in 0 ..< 160 {
            let first = step * 13 % oracle.count
            let removed = min(3, oracle.count - first)
            let start = oracle.prefix(first).reduce(0) { $0 + $1.length }
            let length = oracle[first ..< (first + removed)].reduce(0) { $0 + $1.length }
            var replacement = Array(oracle[first ..< (first + removed)].reversed())
            replacement[0].length += step % 3
            if step % 4 == 0 { replacement.append(.init(length: 4, block: .math, open: true)) }
            if step % 5 == 0, replacement.count > 1 { replacement.removeLast() }
            XCTAssertTrue(index.replace(NSRange(location: start, length: length), with: replacement))
            oracle.replaceSubrange(first ..< (first + removed), with: replacement)
            let all = index.paragraphs(in: NSRange(location: 0, length: index.utf16Length))
            XCTAssertEqual(all.map(\.record), oracle)
            var offset = 0
            for paragraph in all {
                XCTAssertEqual(paragraph.range, NSRange(location: offset, length: paragraph.record.length))
                offset += paragraph.record.length
            }
        }
    }

    func testLongDocumentLookupAndSpliceDoNotWalkEveryLaterParagraph() {
        let index = ParagraphRenderIndex(records: (0 ..< 20000).map { _ in .init(length: 16, block: .p) })
        XCTAssertTrue(index.replace(NSRange(location: 16, length: 16), with: [.init(length: 18, block: .p)]))
        XCTAssertLessThan(index.lastMutationVisits, 200, "An early edit must not shift 20k later records")
        let result = index.paragraphs(in: NSRange(location: 250_002, length: 20))
        XCTAssertEqual(result.count, 2)
        XCTAssertLessThan(index.lastLookupVisits, 150, "Viewport query must not walk all paragraphs")
        XCTAssertEqual(index.utf16Length, 320_002)
    }

    func testOwningMathGroupBoundsVisitsAcrossThousandAdjacentGroups() {
        for groupCount in [1, 10, 1000] {
            var records: [Record] = []
            records.reserveCapacity(groupCount * 3)
            for _ in 0 ..< groupCount {
                records.append(Record(length: 3, block: .math, open: true))
                records.append(Record(length: 4, block: .math, mid: true))
                records.append(Record(length: 3, block: .math, close: true))
            }
            let index = ParagraphRenderIndex(records: records)
            let targetGroup = groupCount / 2
            let interiorOffset = targetGroup * 10 + 4
            let owner = index.owningMathGroup(containing: interiorOffset)
            XCTAssertEqual(owner, NSRange(location: targetGroup * 10, length: 10), "groupCount=\(groupCount)")
            XCTAssertLessThan(
                index.lastLookupVisits,
                160,
                "Delimiter-aware lookup must scale with tree depth plus owning group size, not \(groupCount * 3) paragraphs"
            )
        }
    }

    func testOwningMathGroupVisitsLongGroupOnceFromOpenerBodyAndCloser() {
        let records = [Record(length: 3, block: .math, open: true)]
            + Array(repeating: Record(length: 4, block: .math, mid: true), count: 1200)
            + [Record(length: 3, block: .math, close: true)]
        let index = ParagraphRenderIndex(records: records)
        let entireGroup = NSRange(location: 0, length: index.utf16Length)
        for offset in [0, 2404, entireGroup.upperBound - 1] {
            XCTAssertEqual(index.owningMathGroup(containing: offset), entireGroup, "offset=\(offset)")
            XCTAssertLessThan(index.lastLookupVisits, records.count + 160)
        }
    }

    func testOwningMathGroupStopsBeforeStandaloneEvenAfterUnclosedGroup() {
        let records = [Record(length: 3, block: .math, open: true), Record(length: 4, block: .math, mid: true)]
            + Array(repeating: Record(length: 5, block: .math), count: 1000)
        let index = ParagraphRenderIndex(records: records)
        XCTAssertEqual(index.owningMathGroup(containing: 0), NSRange(location: 0, length: 7))
        XCTAssertEqual(index.owningMathGroup(containing: 7), NSRange(location: 7, length: 5))
        XCTAssertEqual(index.owningMathGroup(containing: 4507), NSRange(location: 4507, length: 5))
        XCTAssertLessThan(index.lastLookupVisits, 160)
    }

    func testOwningMathGroupDistinguishesStandaloneNeighborsAndUnclosedTail() {
        let koreanPrefix = "서문🙂\n".utf16.count
        let records: [Record] = [
            Record(length: koreanPrefix, block: .p),
            Record(length: 8, block: .math), // standalone single-line display math
            Record(length: 3, block: .math, open: true),
            Record(length: 5, block: .math, mid: true),
            Record(length: 3, block: .math, close: true),
            Record(length: 3, block: .math, open: true), // unclosed tail at EOF
            Record(length: 4, block: .math, mid: true)
        ]
        let index = ParagraphRenderIndex(records: records)
        XCTAssertNil(index.owningMathGroup(containing: 0))
        XCTAssertEqual(index.owningMathGroup(containing: koreanPrefix + 2), NSRange(location: koreanPrefix, length: 8))
        let groupStart = koreanPrefix + 8
        XCTAssertEqual(index.owningMathGroup(containing: groupStart + 4), NSRange(location: groupStart, length: 11))
        let unclosedStart = groupStart + 11
        XCTAssertEqual(
            index.owningMathGroup(containing: unclosedStart + 4),
            NSRange(location: unclosedStart, length: 7)
        )
    }

    func testOwningMathGroupHandlesClippedEdgesAndKoreanEmojiReplacements() {
        let initialProse = "첫 문단🙂🚀\n".utf16.count
        let records: [Record] = [
            Record(length: initialProse, block: .p),
            Record(length: 3, block: .math, open: true),
            Record(length: 4, block: .math, mid: true),
            Record(length: 3, block: .math, close: true),
            Record(length: 3, block: .math, open: true),
            Record(length: 6, block: .math, mid: true),
            Record(length: 3, block: .math, close: true),
            Record(length: 7, block: .math),
            Record(length: 3, block: .math, open: true),
            Record(length: 5, block: .math, mid: true)
        ]
        let index = ParagraphRenderIndex(records: records)

        XCTAssertNil(index.owningMathGroup(containing: -1))
        XCTAssertNil(index.owningMathGroup(containing: index.utf16Length))

        let firstGroup = NSRange(location: initialProse, length: 10)
        let secondGroup = NSRange(location: initialProse + 10, length: 12)
        let standalone = NSRange(location: initialProse + 22, length: 7)
        let unclosedTail = NSRange(location: initialProse + 29, length: 8)

        // Exact clipped opener/closer boundaries must resolve to their own group, never a neighbor.
        XCTAssertEqual(index.owningMathGroup(containing: firstGroup.location), firstGroup)
        XCTAssertEqual(index.owningMathGroup(containing: firstGroup.upperBound - 1), firstGroup)
        XCTAssertEqual(index.owningMathGroup(containing: secondGroup.location), secondGroup)
        XCTAssertEqual(index.owningMathGroup(containing: secondGroup.upperBound - 1), secondGroup)
        XCTAssertEqual(index.owningMathGroup(containing: standalone.location), standalone)
        XCTAssertEqual(index.owningMathGroup(containing: unclosedTail.upperBound - 1), unclosedTail)

        // Broader contiguous `mathRun` semantics remain intact for delimiter repair callers.
        XCTAssertEqual(index.mathRun(containing: secondGroup.location + 4), NSRange(location: initialProse, length: 37))

        // Splice Korean + multi-scalar emoji prose and verify rebased UTF-16 group offsets.
        let updatedProse = "수정된 한글 문단🇰🇷✨🧪\n".utf16.count
        let delta = updatedProse - initialProse
        XCTAssertTrue(index.replace(
            NSRange(location: 0, length: initialProse),
            with: [Record(length: updatedProse, block: .p)]
        ))
        XCTAssertEqual(
            index.owningMathGroup(containing: secondGroup.location + delta + 5),
            NSRange(location: secondGroup.location + delta, length: secondGroup.length)
        )
        XCTAssertEqual(
            index.owningMathGroup(containing: standalone.location + delta + 2),
            NSRange(location: standalone.location + delta, length: standalone.length)
        )
        XCTAssertEqual(
            index.owningMathGroup(containing: unclosedTail.location + delta),
            NSRange(location: unclosedTail.location + delta, length: unclosedTail.length)
        )
    }
}
