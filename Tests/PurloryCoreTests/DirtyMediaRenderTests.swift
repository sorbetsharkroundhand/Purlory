import AppKit
@testable import PurloryCore
@testable import PurloryDocumentEngine
@testable import PurloryIntelligence
@testable import PurloryWorkspaceUI
import XCTest

@MainActor
final class DirtyMediaRenderTests: XCTestCase {
    func testOrdinaryEditAndCursorRefreshDoNotWalkOffscreenParagraphs() {
        let view = makeEditor()
        view
            .load(markdown: (0 ..< 1000).map { $0 % 20 == 0 ? "$$x_\($0)^2$$" : "한글 paragraph \($0)." }
                .joined(separator: "\n"))
        XCTAssertGreaterThan(view.lastMediaRenderParagraphCount, 900, "Explicit load remains a full construction")
        view.setSelectedRange(NSRange(location: 15, length: 0))
        view.insertText("글", replacementRange: NSRange(location: 15, length: 0))
        XCTAssertLessThan(view.lastMediaRenderParagraphCount, 20, "Ordinary dirty refresh walked the whole manuscript")
        view.setSelectedRange(NSRange(location: 40, length: 0))
        view.refreshRenderedBlocks()
        XCTAssertLessThan(view.lastMediaRenderParagraphCount, 20)
        XCTAssertFalse(view.mathRenders.isEmpty)
    }

    func testRawInlineMathAtDistantDirtyScopeFoldsWithoutScanningUnrelatedText() {
        let view = makeEditor()
        view.load(markdown: (0 ..< 1000).map { "Paragraph \($0)." }.joined(separator: "\n"))
        view.textStorage?.replaceCharacters(
            in: NSRange(location: (view.string as NSString).length, length: 0),
            with: " 값 $y^2$임"
        )
        view.refreshRenderedBlocks()
        XCTAssertLessThan(view.lastMediaRenderParagraphCount, 20)
        XCTAssertTrue(view.serialize().hasSuffix("값 $y^2$임"))
        XCTAssertEqual(view.string.filter { $0 == "\u{FFFC}" }.count, 1)
    }

    func testDirtyGroupDissolutionRestoresProseAndKeepsUntouchedMedia() {
        let view = makeEditor()
        view.load(markdown: "$$\na+b\nc+d\n$$\nTail\n$$z^2$$")
        let first = (view.string as NSString).paragraphRange(for: NSRange(location: 0, length: 0))
        view.textStorage?.addAttribute(.purloryBlock, value: PurloryBlock.p.rawValue, range: first)
        view.refreshRenderedBlocks()
        let color = view.layoutManager?.temporaryAttribute(
            .foregroundColor,
            atCharacterIndex: 0,
            effectiveRange: nil
        ) as? NSColor
        XCTAssertNotEqual(color, .clear)
        let restored = view.textStorage?.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertEqual(restored?.alignment, .natural, "Group cleanup must restore the prose style")
        let remaining = view.textStorage?.attribute(
            .paragraphStyle,
            at: first.upperBound,
            effectiveRange: nil
        ) as? NSParagraphStyle
        XCTAssertGreaterThan(
            remaining?.minimumLineHeight ?? 0,
            0,
            "Cleanup cannot erase newly rendered single-math height"
        )
        XCTAssertTrue(view.mathRenders.contains { $0.range.location > first.upperBound })
        XCTAssertTrue(view.serialize().contains("z^2"))
    }

    func testSparseMathQueriesCannotJoinGroupsAcrossUnrelatedParagraphs() {
        let groups = BlockTextView.mathGroupRanges([
            (range: NSRange(location: 0, length: 3), block: .math, open: true, mid: false, close: false),
            (range: NSRange(location: 3, length: 3), block: .math, open: false, mid: true, close: false),
            (range: NSRange(location: 100, length: 3), block: .math, open: true, mid: false, close: false),
            (range: NSRange(location: 103, length: 3), block: .math, open: false, mid: false, close: true)
        ],
        requireContiguousRanges: true)
        XCTAssertEqual(groups, [NSRange(location: 0, length: 6), NSRange(location: 100, length: 6)])
    }

    func testGroupDissolutionRetainsStoredParagraphPreferences() {
        let view = makeEditor()
        view.load(markdown: "$$\na+b\nc+d\n$$\nTail")
        let first = (view.string as NSString).paragraphRange(for: NSRange(location: 0, length: 0))
        view.textStorage?.addAttributes([
            .purloryBlock: PurloryBlock.p.rawValue,
            .purloryAlign: "right"
        ], range: first)
        view.refreshRenderedBlocks()
        let style = view.textStorage?.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertEqual(style?.alignment, .right)
        XCTAssertEqual(style?.minimumLineHeight, 0)
    }

    func testGlobalRestylePreservesFocusedMathEditingAndSelection() {
        let view = makeEditor()
        view.load(markdown: "$$x^2$$\nTail")
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        window.makeFirstResponder(view)
        let selection = NSRange(location: 1, length: 0)
        view.setSelectedRange(selection)
        view.refreshRenderedBlocks()
        XCTAssertTrue(view.mathRenders.isEmpty)
        view.restyleAll()
        XCTAssertTrue(view.mathRenders.isEmpty, "A full style refresh must retain source editing")
        XCTAssertEqual(view.selectedRange(), selection)
        XCTAssertTrue(window.firstResponder === view)
    }

    func testPlanningLargeSelectionLooksUpOnlyTheEdges() {
        let view = makeEditor()
        view.load(markdown: Array(repeating: "$$\nx\n$$", count: 100).joined(separator: "\n"))
        let entireDocument = NSRange(location: 0, length: view.string.utf16.count)
        view.setSelectedRange(NSRange(location: 1, length: entireDocument.length - 2))
        let recorder = EditorInputTraceRecorder()
        view.inputTraceRecorder = recorder
        XCTAssertEqual(view.mediaRenderWorkRanges(full: false), [entireDocument])
        XCTAssertLessThanOrEqual(recorder.mathWork.examinedRecords, 6)
        XCTAssertGreaterThan(recorder.mathWork.ownerVisits, 0)
    }

    func testOpenerOnlyViewportIncludesEntireGroup() {
        let view = makeEditor()
        view.load(markdown: "$$\na + b\n$$\n$$\nc + d\n$$")
        let scan = view.mediaRenderScanRange(for: NSRange(location: 1, length: 1))
        XCTAssertEqual(scan, NSRange(location: 0, length: "$$\na + b\n$$\n".utf16.count))
    }

    func testUnclosedGroupNeverAbsorbsUnmarkedStandaloneAfterClosingLineRemoval() throws {
        let view = makeEditor()
        view.load(markdown: "$$\na\n$$\n$$b$$")
        let storage = try XCTUnwrap(view.textStorage)
        let unclosed = NSRange(location: 0, length: "$$\na\n".utf16.count)
        storage.replaceCharacters(in: NSRange(location: unclosed.upperBound, length: 3), with: "")
        view.reconcileMultilineMath(around: unclosed)
        view.refreshRenderedBlocks()
        XCTAssertNil(storage.attribute(.purloryMathDelim, at: unclosed.upperBound, effectiveRange: nil))
        XCTAssertEqual(view.mathGroup(containing: 0), unclosed)
        XCTAssertNil(view.mathGroup(containing: unclosed.upperBound))
        XCTAssertEqual(view.mathRenders.map(\.range), [unclosed, NSRange(location: unclosed.upperBound, length: 1)])
    }

    func testMathWorkRoundTripsAndEmptyTracesRemainCompatible() throws {
        let empty = try JSONEncoder().encode(EditorInputTraceRecorder().finish())
        XCTAssertFalse(try XCTUnwrap(String(data: empty, encoding: .utf8)).contains("mathWork"))
        XCTAssertNil(try JSONDecoder().decode(EditorInputTrace.self, from: empty).mathWork)

        let view = makeEditor()
        view.load(markdown: "$$\nx\n$$")
        let recorder = EditorInputTraceRecorder()
        view.inputTraceRecorder = recorder
        view.reconcileMultilineMath(around: NSRange(location: 3, length: 1))
        XCTAssertNotNil(view.mathGroup(containing: 3))
        let encoded = try JSONEncoder().encode(recorder.finish())
        let work = try XCTUnwrap(JSONDecoder().decode(EditorInputTrace.self, from: encoded).mathWork)
        XCTAssertEqual(work, recorder.mathWork)
        XCTAssertGreaterThan(work.ownerVisits, 0)
        XCTAssertGreaterThan(work.rangeVisits, 0)
        XCTAssertEqual(work.examinedRecords, 3)
        XCTAssertGreaterThanOrEqual(work.repairRecords, 3)
    }

    func testSparseRefreshSkipsUntouchedLayoutGroupsBetweenEndpoints() {
        let view = makeEditor()
        let equations = String(repeating: "$$\ny=x\n$$\n", count: 512)
        view.load(markdown: "First\n" + equations + "Last")
        let original = view.mediaState.previousMathGroups
        XCTAssertEqual(original.count, 512)
        let recorder = EditorInputTraceRecorder()
        view.inputTraceRecorder = recorder
        view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
        view.refreshRenderedBlocks()
        XCTAssertLessThan(recorder.mathWork.cleanupChecks, 100)
        XCTAssertEqual(view.mediaState.previousMathGroups, original)

        let before = recorder.mathWork
        view.mediaState.dirtyRanges = [original[0], original[511]]
        view.refreshRenderedBlocks()
        XCTAssertLessThan(recorder.mathWork.cleanupChecks - before.cleanupChecks, 150)
        XCTAssertGreaterThan(recorder.mathWork.examinedRecords, before.examinedRecords)
        XCTAssertEqual(view.mediaState.previousMathGroups, original)
        XCTAssertEqual(view.mathRenders.count, 512)
    }

    func testDistantDissolutionRestoresHeightAndAccountsForGroupListReplacement() throws {
        let setup = makeScrolledEditor()
        defer { setup.window.close() }
        let view = setup.view
        let equations = String(repeating: "$$\ny=x\n$$\n", count: 256)
        view.load(markdown: "Start\n" + equations + "End")
        setup.scrollView.contentView.scroll(to: .zero)
        setup.scrollView.reflectScrolledClipView(setup.scrollView.contentView)
        let groups = view.mediaState.previousMathGroups
        let last = try XCTUnwrap(groups.last)
        let viewport = try XCTUnwrap(view.visibleTextRange())
        XCTAssertLessThan(viewport.upperBound, last.location)
        let storage = try XCTUnwrap(view.textStorage)
        func height() throws -> CGFloat {
            try XCTUnwrap(storage.attribute(.paragraphStyle, at: last.location, effectiveRange: nil)
                as? NSParagraphStyle).minimumLineHeight
        }
        XCTAssertGreaterThan(try height(), 0)
        let recorder = EditorInputTraceRecorder()
        view.inputTraceRecorder = recorder
        let opener = NSRange(location: last.location, length: 3)
        storage.addAttribute(.purloryBlock, value: PurloryBlock.p.rawValue, range: opener)
        view.refreshRenderedBlocks()
        XCTAssertEqual(try height(), 0)
        XCTAssertEqual(view.mediaState.previousMathGroups, Array(groups.dropLast()))
        XCTAssertLessThan(recorder.mathWork.examinedRecords, 100)
        XCTAssertGreaterThanOrEqual(recorder.mathWork.cleanupChecks, groups.count)
    }

    func testRepeatedRefreshUsesLinearCleanupAndAccumulatesUntilRecorderDetaches() {
        let view = makeEditor()
        let groups = 100
        view.load(markdown: Array(repeating: "$$\na + b\n$$", count: groups).joined(separator: "\n"))
        XCTAssertEqual(view.lastExaminedMathRecordsForTesting, 0)
        let recorder = EditorInputTraceRecorder()
        view.inputTraceRecorder = recorder
        for pass in 1 ... 2 {
            view.refreshRenderedBlocks(forceRender: true)
            XCTAssertEqual(view.mathRenders.count, groups)
            XCTAssertEqual(view.lastExaminedMathRecordsForTesting, pass * groups * 3)
            XCTAssertGreaterThanOrEqual(recorder.mathWork.cleanupChecks, pass * groups * 3)
            XCTAssertLessThanOrEqual(recorder.mathWork.cleanupChecks, pass * groups * 6)
        }
        let work = recorder.mathWork
        view.inputTraceRecorder = nil
        view.refreshRenderedBlocks(forceRender: true)
        XCTAssertEqual(recorder.mathWork, work)
        XCTAssertEqual(view.lastExaminedMathRecordsForTesting, 0)
    }

    func testFixedViewportAndSingleEditExamineOnlyIntersectingAdjacentMathGroups() throws {
        let setup = makeScrolledEditor()
        defer { setup.window.close() }
        let view = setup.view
        let groupCount = 120
        let markdown = (0 ..< groupCount)
            .map { "$$\nx_\($0) + 1\ny_\($0) + 2\n$$" }
            .joined(separator: "\n")
        view.load(markdown: markdown)
        let totalParagraphs = groupCount * 4
        XCTAssertEqual(view.lastMediaRenderParagraphCount, totalParagraphs)
        XCTAssertEqual(view.lastExaminedMathRecordsForTesting, 0)
        XCTAssertEqual(view.mathRenders.count, groupCount)

        setup.scrollView.contentView.scroll(to: NSPoint(x: 0, y: 0))
        setup.scrollView.reflectScrolledClipView(setup.scrollView.contentView)
        setup.window.makeFirstResponder(view)

        let ns = view.string as NSString
        let targetOffset = ns.range(of: "x_2 + 1").location
        let recorder = EditorInputTraceRecorder()
        view.inputTraceRecorder = recorder
        let owner = try XCTUnwrap(view.mathGroup(containing: targetOffset))
        XCTAssertGreaterThan(recorder.mathWork.ownerVisits, 0)
        XCTAssertLessThan(recorder.mathWork.ownerVisits, 160)
        XCTAssertEqual(view.lastExaminedMathRecordsForTesting, 4)
        XCTAssertTrue((view.string as NSString).substring(with: owner).contains("x_2 + 1"))
        XCTAssertFalse((view.string as NSString).substring(with: owner).contains("x_1 + 1"))
        XCTAssertFalse((view.string as NSString).substring(with: owner).contains("x_3 + 1"))

        let editAt = targetOffset + "x_2 + 1".utf16.count
        view.setSelectedRange(NSRange(location: editAt, length: 0))
        let beforeEdit = recorder.mathWork
        view.insertText("0", replacementRange: view.selectedRange())
        let afterEdit = recorder.mathWork
        XCTAssertGreaterThan(afterEdit.ownerVisits, beforeEdit.ownerVisits)
        XCTAssertGreaterThan(afterEdit.examinedRecords, beforeEdit.examinedRecords)
        XCTAssertGreaterThan(afterEdit.cleanupChecks, beforeEdit.cleanupChecks)
        XCTAssertGreaterThan(afterEdit.repairRecords, beforeEdit.repairRecords)
        XCTAssertLessThan(afterEdit.repairRecords - beforeEdit.repairRecords, 10)
        XCTAssertTrue(view.serialize().contains("x_2 + 10"))
        view.refreshRenderedBlocks()
        XCTAssertGreaterThanOrEqual(view.lastExaminedMathRecordsForTesting, afterEdit.examinedRecords)
        XCTAssertLessThan(
            view.lastExaminedMathRecordsForTesting,
            80,
            "Single edit in fixed viewport must not examine all \(totalParagraphs) adjacent math records"
        )
        XCTAssertLessThan(view.lastMediaRenderParagraphCount, 80)
        XCTAssertGreaterThan(view.mathRenders.count, 100, "Offscreen adjacent math renders must remain intact")
    }

    func testDelimiterRemovalUndoRedoRestoresHeightsWithoutJoiningAdjacentOrUnclosedEOFGroups() throws {
        let setup = makeScrolledEditor()
        defer { setup.window.close() }
        let view = setup.view
        view.allowsUndo = true
        let manager = try XCTUnwrap(view.undoManager)
        let originalGroupsByEvent = manager.groupsByEvent
        manager.groupsByEvent = true
        defer { manager.groupsByEvent = originalGroupsByEvent }

        let initial = "Prose\n$$\na + b\n$$\n$$\nc + d\n$$\n$$\ne + f"
        view.load(markdown: initial)
        manager.removeAllActions()
        setup.window.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: 0, length: 0))
        view.refreshRenderedBlocks()

        XCTAssertEqual(view.mathRenders.count, 3, "Closed neighbors and unclosed EOF group must stay separate")
        let firstGroupLoc = ("Prose\n" as NSString).length
        let renderedStyle = try XCTUnwrap(
            view.textStorage?.attribute(.paragraphStyle, at: firstGroupLoc, effectiveRange: nil) as? NSParagraphStyle
        )
        XCTAssertGreaterThan(renderedStyle.minimumLineHeight, 0)
        XCTAssertEqual(
            view.layoutManager?.temporaryAttribute(
                .foregroundColor,
                atCharacterIndex: firstGroupLoc,
                effectiveRange: nil
            )
                as? NSColor,
            .clear
        )

        // Delete one `$` from Group 1's opening `$$`.
        view.setSelectedRange(NSRange(location: firstGroupLoc + 2, length: 0))
        let recorder = EditorInputTraceRecorder()
        view.inputTraceRecorder = recorder
        view.deleteBackward(nil)
        XCTAssertGreaterThan(recorder.mathWork.repairRecords, 3)
        drainUndoEvent(manager)

        XCTAssertEqual(view.serialize(), "Prose\n$\na + b\n$$\n$$\nc + d\n$$\n$$\ne + f")
        XCTAssertEqual(view.mathRenders.count, 2, "Second closed group and unclosed EOF group must not join")
        let dissolvedStyle = try XCTUnwrap(
            view.textStorage?.attribute(.paragraphStyle, at: firstGroupLoc, effectiveRange: nil) as? NSParagraphStyle
        )
        XCTAssertEqual(dissolvedStyle.minimumLineHeight, 0)
        XCTAssertNotEqual(
            view.layoutManager?.temporaryAttribute(
                .foregroundColor,
                atCharacterIndex: firstGroupLoc,
                effectiveRange: nil
            )
                as? NSColor,
            .clear
        )

        // Undo restores Group 1's delimiter, group membership, collapsed height, and hidden source glyphs.
        view.undo(nil)
        drainUndoEvent(manager)
        XCTAssertEqual(view.serialize(), initial)
        view.setSelectedRange(NSRange(location: 0, length: 0))
        view.refreshRenderedBlocks()
        XCTAssertEqual(view.mathRenders.count, 3)
        let undoStyle = try XCTUnwrap(
            view.textStorage?.attribute(.paragraphStyle, at: firstGroupLoc, effectiveRange: nil) as? NSParagraphStyle
        )
        XCTAssertGreaterThan(undoStyle.minimumLineHeight, 0)
        XCTAssertEqual(
            view.layoutManager?.temporaryAttribute(
                .foregroundColor,
                atCharacterIndex: firstGroupLoc,
                effectiveRange: nil
            )
                as? NSColor,
            .clear
        )

        // Redo dissolves Group 1 again cleanly without joining Group 2 and the EOF unclosed group.
        view.redo(nil)
        drainUndoEvent(manager)
        XCTAssertEqual(view.serialize(), "Prose\n$\na + b\n$$\n$$\nc + d\n$$\n$$\ne + f")
        view.setSelectedRange(NSRange(location: 0, length: 0))
        view.refreshRenderedBlocks()
        XCTAssertEqual(view.mathRenders.count, 2)
        let redoStyle = try XCTUnwrap(
            view.textStorage?.attribute(.paragraphStyle, at: firstGroupLoc, effectiveRange: nil) as? NSParagraphStyle
        )
        XCTAssertEqual(redoStyle.minimumLineHeight, 0)
    }

    func testProseTypingHangulIMECaretMovesAndLiveReflowScheduleZeroGraphPhases() throws {
        let setup = makeScrolledEditor()
        defer { setup.window.close() }
        let view = setup.view
        let prose = (0 ..< 40).map { "서사 문단 \($0) — 고요한 책상 위 원고." }.joined(separator: "\n")
        let equations = (0 ..< 20).map { "$$\ny = \($0)x + 1\n$$" }.joined(separator: "\n")
        view.load(markdown: prose + "\n" + equations)
        setup.window.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: 4, length: 0))
        view.refreshRenderedBlocks()

        let recorder = EditorInputTraceRecorder()
        view.inputTraceRecorder = recorder

        // 1. Ordinary prose input
        view.insertText("A", replacementRange: view.selectedRange())

        // 2. Hangul IME marked text composition + commit
        view.setMarkedText("ㅎ", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
        XCTAssertTrue(view.hasMarkedText())
        XCTAssertEqual(view.lastExaminedMathRecordsForTesting, 0)
        view.setMarkedText("한", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.markedRange())
        view.insertText("한", replacementRange: view.markedRange())

        // 3. Caret move across prose
        view.setSelectedRange(NSRange(location: 18, length: 0))
        view.refreshRenderedBlocks()

        view.inputTraceRecorder = nil
        let trace = recorder.finish()

        // 4. Mid-flight 120Hz reflow frames defer line re-wrap and schedule zero math group scans
        view.commitDeferredTextContainerWidth()
        let container = try XCTUnwrap(view.textContainer)
        let widthBeforeReflow = container.size.width
        let reflowRecorder = EditorInputTraceRecorder()
        view.inputTraceRecorder = reflowRecorder
        view.isLiveReflowAnimating = true
        for width in [CGFloat(620), 660, 700] {
            view.setFrameSize(NSSize(width: width, height: 800))
            XCTAssertEqual(container.size.width, widthBeforeReflow, accuracy: 0.5)
        }
        view.inputTraceRecorder = nil
        let reflowTrace = reflowRecorder.finish()
        XCTAssertTrue(
            reflowTrace.samples.isEmpty,
            "Mid-flight 120Hz reflow frames must schedule zero adjacent-math scans or graph phases"
        )

        let forbiddenGraphPhases: [EditorInputTraceRecorder.Phase] = [
            .graphCompile,
            .graphSample,
            .graphSnapshot,
            .footerWrite,
            .forcedTextLayout
        ]
        for phase in forbiddenGraphPhases {
            XCTAssertFalse(
                trace.samples.contains { $0.kind == "phase.begin.\(phase.rawValue)" },
                "Unexpected \(phase.rawValue) phase during prose/IME/caret hot path"
            )
        }

        // Settling reflow commits the final container width once.
        view.isLiveReflowAnimating = false
        let expectedSettledWidth = 700 - view.textContainerInset.width * 2
        XCTAssertGreaterThan(container.size.width, widthBeforeReflow)
        XCTAssertEqual(container.size.width, expectedSettledWidth, accuracy: 0.5)
    }

    func testMultiOccurrenceEditorsIsolateExaminedMathRecordCounters() {
        let primary = makeEditor()
        let peer = makeEditor()
        let markdown = (0 ..< 30).map { "$$\na_\($0) + b_\($0)\n$$" }.joined(separator: "\n")
        primary.load(markdown: markdown)
        peer.load(markdown: markdown)

        primary.inputTraceRecorder = EditorInputTraceRecorder()
        peer.inputTraceRecorder = EditorInputTraceRecorder()
        let ns = primary.string as NSString
        let target = ns.range(of: "a_15").location
        XCTAssertNotNil(primary.mathGroup(containing: target))
        XCTAssertEqual(primary.lastExaminedMathRecordsForTesting, 3)
        XCTAssertEqual(
            peer.lastExaminedMathRecordsForTesting,
            0,
            "Lookup on primary editor occurrence must not overwrite passive peer counter"
        )
    }

    func testMathLookupFooterReservationAndForcedLayoutEmitOptInTracePhases() throws {
        let setup = makeScrolledEditor()
        defer { setup.window.close() }
        let view = setup.view
        view.load(markdown: "$$\ny = x^2 + 1\n$$\nAfter")
        setup.window.makeFirstResponder(view)

        let recorder = EditorInputTraceRecorder()
        view.inputTraceRecorder = recorder

        let bodyLoc = (view.string as NSString).range(of: "y = x^2").location
        view.setSelectedRange(NSRange(location: bodyLoc, length: 0))
        let group = try XCTUnwrap(view.mathGroup(containing: bodyLoc))
        view.presentMathPreview(source: "y = x^2 + 1", in: group)
        view.hideMathPreview()

        // Exercise standalone recorder round-trip for graph worker phases as well.
        for phase in [
            EditorInputTraceRecorder.Phase.graphCompile,
            .graphSample,
            .graphSnapshot
        ] {
            let token = recorder.beginPhase(phase)
            recorder.endPhase(token)
        }

        view.inputTraceRecorder = nil
        let trace = recorder.finish()
        let expectedPhases: [EditorInputTraceRecorder.Phase] = [
            .mathGroupLookup,
            .footerWrite,
            .forcedTextLayout,
            .graphCompile,
            .graphSample,
            .graphSnapshot
        ]
        for phase in expectedPhases {
            XCTAssertTrue(trace.samples.contains { $0.kind == "phase.begin.\(phase.rawValue)" }, phase.rawValue)
            XCTAssertTrue(trace.samples.contains { $0.kind == "phase.end.\(phase.rawValue)" }, phase.rawValue)
        }
    }

    private func makeEditor() -> BlockTextView {
        let view = BlockTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 800))
        view.textStorage?.delegate = view
        return view
    }

    private func makeScrolledEditor() -> (view: BlockTextView, scrollView: NSScrollView, window: NSWindow) {
        let storage = NSTextStorage()
        let layoutManager = PurloryLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(
            containerSize: NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude)
        )
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)
        let view = BlockTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 800), textContainer: container)
        storage.delegate = view

        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 600, height: 600))
        scrollView.documentView = view
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = scrollView
        scrollView.layoutSubtreeIfNeeded()
        return (view, scrollView, window)
    }

    private func drainUndoEvent(_ manager: UndoManager) {
        let deadline = Date().addingTimeInterval(1)
        while manager.groupingLevel > 0, Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.001))
        }
    }
}

extension DirtyMediaRenderTests {
    func testSavedPlotsOnlyRenderBufferedPinsAndReuseWarmSnapshots() async throws {
        let (view, scroll, window) = makeScrolledEditor()
        defer { window.close() }
        let snapshots = view.mediaState.savedPlots
        view.load(markdown: "Intro\n" + (0 ..< 1000).map {
            "$$\n% plot: a=1.5\ny=ax+\($0 < 3 ? 0 : $0)\n$$"
        }.joined(separator: "\n"))
        let visible = try XCTUnwrap(view.visibleTextRange())
        let buffered = view.mathRenders.filter { NSIntersectionRange($0.range, visible).length > 0 }
        XCTAssertEqual(view.mathRenders.count, 1000)
        XCTAssertGreaterThan(buffered.count, 1)
        XCTAssertLessThan(buffered.count, 10)
        XCTAssertNil(view.mediaState.mathPreviewHost)
        let first = try XCTUnwrap(buffered.first)
        let initial = try XCTUnwrap(view.plotDrawnRect(forParagraphAt: first.range.location))
        try await waitForSnapshots(snapshots)
        let starts = snapshots.started
        XCTAssertGreaterThan(starts, 0)
        XCTAssertLessThan(starts, buffered.count)
        XCTAssertGreaterThan(snapshots.cache.bytes, 0)
        XCTAssertLessThanOrEqual(snapshots.cache.bytes, 32 * 1024 * 1024)
        XCTAssertEqual(initial, view.plotDrawnRect(forParagraphAt: first.range.location))
        view.refreshVisibleBlocks()
        try await waitForSnapshots(snapshots)
        XCTAssertEqual(starts, snapshots.started)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: initial.maxY - 30))
        view.refreshVisibleBlocks()
        XCTAssertEqual(initial, view.plotDrawnRect(forParagraphAt: first.range.location))
        XCTAssertLessThan(view.lastMediaRenderParagraphCount, 40)
        scroll.contentView.scroll(to: .zero)
        view.refreshVisibleBlocks()
        try await waitForSnapshots(snapshots)
        XCTAssertEqual(initial, view.plotDrawnRect(forParagraphAt: first.range.location))
        let original = snapshots.started
        view.palette = .dark
        view.refreshVisibleBlocks()
        try await waitForSnapshots(snapshots)
        XCTAssertGreaterThan(snapshots.started, original)
        XCTAssertEqual(initial, view.plotDrawnRect(forParagraphAt: first.range.location))
        snapshots.cache.removeAll()
        XCTAssertEqual(snapshots.cache.bytes, 0)
    }

    private func waitForSnapshots(_ snapshots: SavedPlotSnapshots) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while snapshots.isBusy, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(snapshots.isBusy)
    }
}

extension DirtyMediaRenderTests {
    func testSavedPlotLRUEvictsAndRejectsOversizedBitmaps() throws {
        let source = MathGraphSource.extract(rawSource: "% plot: v=1\ny=x", isCompleteDisplay: true)
        let plot = try XCTUnwrap(SavedPlot(source: source, width: 192))
        let first = try XCTUnwrap(SavedPlotKey(plot, palette: .publication, scale: 1))
        XCTAssertEqual(first.grammar, MathExpressionCompiler.grammarVersion)
        XCTAssertEqual(first.renderer, 1)
        let doubled = try XCTUnwrap(SavedPlotKey(plot, palette: .publication, scale: 2))
        let third = try XCTUnwrap(SavedPlotKey(plot, palette: .publication, scale: 3))
        let image = try XCTUnwrap(MathPlotRasterizer.render(source: source, width: first.width, height: first.height,
                                                            palette: .publication))
        let bytes = image.bytesPerRow * image.height
        let cache = SavedPlotCache(budget: bytes * 2)
        cache.insert(image, for: first)
        cache.insert(image, for: doubled)
        XCTAssertNotNil(cache.lookup(first))
        cache.insert(image, for: third)
        XCTAssertNil(cache.lookup(doubled))
        XCTAssertEqual(cache.bytes, bytes * 2)
        let oversized = try XCTUnwrap(MathPlotRasterizer.render(source: source, width: doubled.width,
                                                                height: doubled.height, palette: .publication))
        cache.insert(oversized, for: doubled)
        XCTAssertEqual(cache.bytes, bytes * 2)
        guard case .unavailable = cache.lookup(doubled) else { return XCTFail("Oversize bitmap retained") }
    }

    func testSavedPlotSourceChangeAndDeletionRejectOldAccessibilityTargetAndRestoreOnUndo() throws {
        let (view, _, window) = makeScrolledEditor()
        defer { window.close() }
        view.allowsUndo = true
        let body = "Intro\n$$\n% plot: a=2\ny=ax\n$$\nTail"
        view.load(markdown: body)
        let first = try XCTUnwrap(view.mathRenders.first)
        let before = try XCTUnwrap(view.plotDrawnRect(forParagraphAt: first.range.location))
        let old = try XCTUnwrap(view.savedPlotAccessibilityChildren().first)
        XCTAssertEqual(old.accessibilityFrame(), window.convertToScreen(view.convert(before, to: nil)))
        let edit = (view.string as NSString).range(of: "2")
        view.textStorage?.replaceCharacters(in: edit, with: "3")
        view.refreshRenderedBlocks()
        XCTAssertFalse(old.accessibilityPerformPress())
        let target = try XCTUnwrap(view.savedPlotAccessibilityChildren().first)
        XCTAssertTrue(target.accessibilityPerformPress())
        view.setSelectedRange(.init(location: 0, length: 0))
        view.refreshRenderedBlocks()
        let manager = try XCTUnwrap(view.undoManager)
        manager.removeAllActions()
        view.deleteMathParagraph(first.range)
        XCTAssertNil(view.plotDrawnRect(forParagraphAt: first.range.location))
        drainUndoEvent(manager)
        manager.undo()
        view.setSelectedRange(.init(location: 0, length: 0))
        view.refreshRenderedBlocks()
        XCTAssertEqual(view.plotDrawnRect(forParagraphAt: first.range.location), before)
        XCTAssertEqual(view.serialize(), body.replacingOccurrences(of: "2", with: "3"))
    }
}

extension DirtyMediaRenderTests {
    func testSavedPlotOffscreenFootprintMovesOnlyAtReflowSettle() throws {
        let (view, _, window) = makeScrolledEditor()
        defer { window.close() }
        view.load(markdown: "Intro\n" + Array(repeating: "$$\n% plot: v=1\ny=x\n$$", count: 20).joined(separator: "\n"))
        let last = try XCTUnwrap(view.mathRenders.last)
        let storage = try XCTUnwrap(view.textStorage)
        func height() throws -> CGFloat {
            try XCTUnwrap(storage.attribute(.paragraphStyle, at: last.range.upperBound - 1,
                                            effectiveRange: nil) as? NSParagraphStyle).minimumLineHeight
        }
        let initial = try height()
        view.refreshVisibleBlocks()
        view.isLiveReflowAnimating = true
        view.setFrameSize(NSSize(width: 420, height: 800))
        view.refreshVisibleBlocks()
        XCTAssertEqual(try height(), initial)
        view.isLiveReflowAnimating = false
        view.refreshVisibleBlocks()
        XCTAssertLessThan(try height(), initial)
        XCTAssertLessThan(view.lastMediaRenderParagraphCount, 40)
    }
}
