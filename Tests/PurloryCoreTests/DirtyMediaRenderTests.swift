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
            (range: NSRange(location: 0, length: 3), block: .math, open: true, close: false),
            (range: NSRange(location: 3, length: 3), block: .math, open: false, close: false),
            (range: NSRange(location: 100, length: 3), block: .math, open: true, close: false),
            (range: NSRange(location: 103, length: 3), block: .math, open: false, close: true)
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
        XCTAssertEqual(view.lastExaminedMathRecordsForTesting, totalParagraphs)
        XCTAssertEqual(view.mathRenders.count, groupCount)

        setup.scrollView.contentView.scroll(to: NSPoint(x: 0, y: 0))
        setup.scrollView.reflectScrolledClipView(setup.scrollView.contentView)
        setup.window.makeFirstResponder(view)

        let ns = view.string as NSString
        let targetOffset = ns.range(of: "x_2 + 1").location
        let owner = try XCTUnwrap(view.mathGroup(containing: targetOffset))
        XCTAssertEqual(view.lastExaminedMathRecordsForTesting, 4)
        XCTAssertTrue((view.string as NSString).substring(with: owner).contains("x_2 + 1"))
        XCTAssertFalse((view.string as NSString).substring(with: owner).contains("x_1 + 1"))
        XCTAssertFalse((view.string as NSString).substring(with: owner).contains("x_3 + 1"))

        let editAt = targetOffset + "x_2 + 1".utf16.count
        view.setSelectedRange(NSRange(location: editAt, length: 0))
        view.insertText("0", replacementRange: view.selectedRange())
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
        view.deleteBackward(nil)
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

        let ns = primary.string as NSString
        let target = ns.range(of: "a_15").location
        XCTAssertNotNil(primary.mathGroup(containing: target))
        XCTAssertEqual(primary.lastExaminedMathRecordsForTesting, 3)
        XCTAssertEqual(
            peer.lastExaminedMathRecordsForTesting,
            90,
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
