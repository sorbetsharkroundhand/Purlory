import AppKit
@testable import PurloryCore
@testable import PurloryDocumentEngine
@testable import PurloryWorkspaceUI
import XCTest

/// Regression coverage for GitHub Issue #321:
/// Canonical multiline display math (`$$...$$`) live editing lifecycle,
/// paste recognition, Enter/exit ergonomics, local delimiter reconciliation,
/// Undo/Redo atomicity, Hangul IME composition safety, and coexistence with
/// single-line `$$...$$` and inline `$...$`.
@MainActor
final class MultilineMathLifecycleTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func tearDown() async throws {
        for window in windows {
            window.contentView = nil
            window.close()
        }
        windows.removeAll()
        try await super.tearDown()
    }

    private func makeEditor() -> BlockTextView {
        let storage = NSTextStorage()
        let layoutManager = PurloryLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(
            containerSize: NSSize(width: 700, height: CGFloat.greatestFiniteMagnitude)
        )
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)
        let view = BlockTextView(
            frame: NSRect(x: 0, y: 0, width: 700, height: 900),
            textContainer: container
        )
        storage.delegate = view
        view.allowsUndo = true

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 900),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 760, height: 900))
        window.contentView?.addSubview(view)
        window.makeFirstResponder(view)
        windows.append(window)
        return view
    }

    private func drainUndoEvent(_ manager: UndoManager) {
        let deadline = Date().addingTimeInterval(1)
        while manager.groupingLevel > 0, Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.001))
        }
    }

    private func paragraphDescriptors(in view: BlockTextView) -> [(text: String, block: PurloryBlock, delim: String?)] {
        guard let storage = view.textStorage else { return [] }
        let ns = storage.string as NSString
        guard ns.length > 0 else { return [] }
        var result: [(String, PurloryBlock, String?)] = []
        var loc = 0
        while loc < ns.length {
            let para = ns.paragraphRange(for: NSRange(location: loc, length: 0))
            let info = view.storageBlockInfo(in: para)
            let delim = storage.attribute(.purloryMathDelim, at: para.location, effectiveRange: nil) as? String
            result.append((view.paragraphContent(para), info.block, delim))
            loc = para.upperBound
        }
        return result
    }

    private func allMathGroupRanges(in view: BlockTextView) -> [NSRange] {
        guard let storage = view.textStorage else { return [] }
        let ns = storage.string as NSString
        guard ns.length > 0 else { return [] }
        var paras: [(range: NSRange, block: PurloryBlock, open: Bool, mid: Bool, close: Bool)] = []
        var loc = 0
        while loc < ns.length {
            let para = ns.paragraphRange(for: NSRange(location: loc, length: 0))
            let info = view.storageBlockInfo(in: para)
            let delim = storage.attribute(.purloryMathDelim, at: para.location, effectiveRange: nil) as? String ?? ""
            paras.append((para, info.block, delim == "open", delim == "mid", delim == "close"))
            loc = para.upperBound
        }
        return BlockTextView.mathGroupRanges(paras, requireContiguousRanges: true)
    }

    private func typeText(_ text: String, into view: BlockTextView) {
        for ch in text {
            view.insertText(String(ch), replacementRange: view.selectedRange())
        }
    }

    private func makeCommandEnterEvent(for window: NSWindow) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "\r",
            charactersIgnoringModifiers: "\r",
            isARepeat: false,
            keyCode: 36
        )
    }

    // MARK: 1. Typing `$$` + Enter creation + body typing + clean exits

    func testTypingDoubleDollarAndEnterOpensMultilineMathAndExitsCleanlyViaClosingDelimiter() {
        let view = makeEditor()
        view.load(markdown: "")

        typeText("$$", into: view)
        view.insertNewline(nil)

        let afterOpen = paragraphDescriptors(in: view)
        XCTAssertEqual(
            afterOpen.map(\.text),
            ["$$", "", "$$"],
            "Typing $$ + Enter should create open/mid/close multiline math scaffold"
        )
        XCTAssertEqual(afterOpen.map(\.block), [.math, .math, .math])
        XCTAssertEqual(afterOpen.map(\.delim), ["open", "mid", "close"])
        XCTAssertEqual(allMathGroupRanges(in: view).count, 1)

        // Caret should be on the interior `mid` line.
        let nsAfterOpen = view.string as NSString
        let caretPara = nsAfterOpen.paragraphRange(for: view.selectedRange())
        XCTAssertEqual(caretPara.location, 3, "Caret should sit at the start of the interior body line")

        // Type multi-line body inside the math block.
        typeText("a + b", into: view)
        view.insertNewline(nil)
        typeText("c + d", into: view)
        view.insertNewline(nil)

        // Muscle-memory closing `$$` + Enter should close cleanly without duplicating `$$`.
        typeText("$$", into: view)
        view.insertNewline(nil)
        typeText("Body after math", into: view)

        let descriptors = paragraphDescriptors(in: view)
        XCTAssertEqual(descriptors.map(\.text), ["$$", "a + b", "c + d", "$$", "Body after math"])
        XCTAssertEqual(descriptors.map(\.block), [.math, .math, .math, .math, .p])
        XCTAssertEqual(descriptors.map(\.delim), ["open", "mid", "mid", "close", nil])
        XCTAssertEqual(allMathGroupRanges(in: view).count, 1)
        XCTAssertEqual(view.serialize(), "$$\na + b\nc + d\n$$\nBody after math")
    }

    func testTypingDoubleDollarAndEnterThenTrailingEmptyLineEnterExitsToProse() {
        let view = makeEditor()
        view.load(markdown: "")

        typeText("$$", into: view)
        view.insertNewline(nil)
        typeText("a + b", into: view)
        view.insertNewline(nil)
        // Second Enter on the trailing empty `mid` line right before closing `$$` exits to `.p`.
        view.insertNewline(nil)
        typeText("After", into: view)

        let descriptors = paragraphDescriptors(in: view)
        XCTAssertEqual(descriptors.map(\.text), ["$$", "a + b", "$$", "After"])
        XCTAssertEqual(descriptors.map(\.block), [.math, .math, .math, .p])
        XCTAssertEqual(descriptors.map(\.delim), ["open", "mid", "close", nil])
        XCTAssertEqual(view.serialize(), "$$\na + b\n$$\nAfter")
    }

    func testCommandEnterExitsMultilineMathFromMiddleLineToProse() throws {
        let view = makeEditor()
        view.load(markdown: "$$\na + b\nc + d\n$$")
        let window = try XCTUnwrap(view.window)
        let ns = view.string as NSString
        let aRange = ns.range(of: "a + b")
        view.setSelectedRange(NSRange(location: aRange.location + 2, length: 0))

        let event = try XCTUnwrap(makeCommandEnterEvent(for: window))
        view.keyDown(with: event)
        typeText("Prose below", into: view)

        let descriptors = paragraphDescriptors(in: view)
        XCTAssertEqual(descriptors.map(\.text), ["$$", "a + b", "c + d", "$$", "Prose below"])
        XCTAssertEqual(descriptors.map(\.block), [.math, .math, .math, .math, .p])
        XCTAssertEqual(descriptors.map(\.delim), ["open", "mid", "mid", "close", nil])
        XCTAssertEqual(view.serialize(), "$$\na + b\nc + d\n$$\nProse below")
    }

    func testDoubleDollarEnterInMiddleOfDocumentDoesNotSwallowFollowingProse() {
        let view = makeEditor()
        view.load(markdown: "Before\n\nAfter")
        let ns = view.string as NSString
        let emptyLineLoc = ns.range(of: "Before\n").upperBound
        view.setSelectedRange(NSRange(location: emptyLineLoc, length: 0))

        typeText("$$", into: view)
        view.insertNewline(nil)
        typeText("x^2 + y^2", into: view)

        let descriptors = paragraphDescriptors(in: view)
        XCTAssertEqual(descriptors.map(\.text), ["Before", "$$", "x^2 + y^2", "$$", "After"])
        XCTAssertEqual(descriptors.map(\.block), [.p, .math, .math, .math, .p])
        XCTAssertEqual(descriptors.map(\.delim), [nil, "open", "mid", "close", nil])
        XCTAssertEqual(view.serialize(), "Before\n$$\nx^2 + y^2\n$$\nAfter")
    }

    // MARK: 2. Multiline paste live recognition & round-trip

    func testPastingMultilineMathImmediatelyRecognizesAndGroupsWithoutReload() {
        let view = makeEditor()
        view.load(markdown: "")

        let pb = NSPasteboard.withUniqueName()
        pb.clearContents()
        pb.setString("$$\na + b\nc + d\n$$", forType: .string)

        XCTAssertTrue(view.readSelection(from: pb))

        let descriptors = paragraphDescriptors(in: view)
        XCTAssertEqual(descriptors.map(\.text), ["$$", "a + b", "c + d", "$$"])
        XCTAssertEqual(descriptors.map(\.block), [.math, .math, .math, .math])
        XCTAssertEqual(descriptors.map(\.delim), ["open", "mid", "mid", "close"])
        XCTAssertEqual(allMathGroupRanges(in: view).count, 1)
        XCTAssertEqual(view.serialize(), "$$\na + b\nc + d\n$$")

        // Round-trip stability after reload
        let serialized = view.serialize()
        view.load(markdown: serialized)
        XCTAssertEqual(view.serialize(), "$$\na + b\nc + d\n$$")
    }

    func testPastingMultilineMathWithSurroundingProseGroupsAndRendersImmediately() {
        let view = makeEditor()
        view.load(markdown: "")

        let pasted = "Intro $x$\n$$\na + b\nc + d\n$$\nOutro $y$"
        let pb = NSPasteboard.withUniqueName()
        pb.clearContents()
        pb.setString(pasted, forType: .string)

        XCTAssertTrue(view.readSelection(from: pb))

        let descriptors = paragraphDescriptors(in: view)
        XCTAssertEqual(descriptors.map(\.block), [.p, .math, .math, .math, .math, .p])
        XCTAssertEqual(descriptors.map(\.delim), [nil, "open", "mid", "mid", "close", nil])
        XCTAssertEqual(allMathGroupRanges(in: view).count, 1)
        XCTAssertEqual(
            view.mathRenders.count,
            1,
            "Caret landed on Outro, so pasted multiline math should render immediately"
        )
        XCTAssertEqual(view.serialize(), pasted)
    }

    func testPastingMultilineMathInsideCodeBlockRemainsCode() {
        let view = makeEditor()
        view.load(markdown: "```latex\n\n```")
        view.setSelectedRange(NSRange(location: 0, length: 0))

        let pb = NSPasteboard.withUniqueName()
        pb.clearContents()
        pb.setString("$$\na + b\n$$", forType: .string)

        XCTAssertTrue(view.readSelection(from: pb))

        let descriptors = paragraphDescriptors(in: view)
        XCTAssertTrue(descriptors.allSatisfy { $0.block == .code && $0.delim == nil })
        XCTAssertEqual(allMathGroupRanges(in: view), [])
    }

    // MARK: 3. Pressing Enter inside a multiline `.math` block

    func testPressingEnterInMiddleAndEndOfBodyLineKeepsMultilineMathGroupIntact() {
        let view = makeEditor()
        view.load(markdown: "$$\na + b\nc + d\n$$")

        // Enter in the middle of "a + b" -> "a + " and "b"
        let ns1 = view.string as NSString
        let midLoc = ns1.range(of: "a + ").upperBound
        view.setSelectedRange(NSRange(location: midLoc, length: 0))
        view.insertNewline(nil)

        // Enter at the end of "c + d" -> adds an interior body line
        let ns2 = view.string as NSString
        let endLoc = ns2.range(of: "c + d").upperBound
        view.setSelectedRange(NSRange(location: endLoc, length: 0))
        view.insertNewline(nil)
        typeText("e + f", into: view)

        let descriptors = paragraphDescriptors(in: view)
        XCTAssertEqual(descriptors.map(\.text), ["$$", "a + ", "b", "c + d", "e + f", "$$"])
        XCTAssertEqual(descriptors.map(\.block), [.math, .math, .math, .math, .math, .math])
        XCTAssertEqual(descriptors.map(\.delim), ["open", "mid", "mid", "mid", "mid", "close"])
        XCTAssertEqual(allMathGroupRanges(in: view).count, 1)
        XCTAssertEqual(view.serialize(), "$$\na + \nb\nc + d\ne + f\n$$")
    }

    func testPressingEnterAtEndOfClosingLineExitsToProseWithoutSplittingGroup() {
        let view = makeEditor()
        view.load(markdown: "$$\na + b\n$$")
        let ns = view.string as NSString
        view.setSelectedRange(NSRange(location: ns.length, length: 0))

        view.insertNewline(nil)
        typeText("Next paragraph", into: view)

        let descriptors = paragraphDescriptors(in: view)
        XCTAssertEqual(descriptors.map(\.text), ["$$", "a + b", "$$", "Next paragraph"])
        XCTAssertEqual(descriptors.map(\.block), [.math, .math, .math, .p])
        XCTAssertEqual(descriptors.map(\.delim), ["open", "mid", "close", nil])
        XCTAssertEqual(view.serialize(), "$$\na + b\n$$\nNext paragraph")
    }

    func testBackspaceAtStartOfMidLineMergesInsideMathGroupWithoutSplitting() {
        let view = makeEditor()
        view.load(markdown: "$$\na + b\nc + d\n$$")
        let ns = view.string as NSString
        let cStart = ns.range(of: "c + d").location
        view.setSelectedRange(NSRange(location: cStart, length: 0))

        view.deleteBackward(nil)

        let descriptors = paragraphDescriptors(in: view)
        XCTAssertEqual(descriptors.map(\.text), ["$$", "a + bc + d", "$$"])
        XCTAssertEqual(descriptors.map(\.block), [.math, .math, .math])
        XCTAssertEqual(descriptors.map(\.delim), ["open", "mid", "close"])
        XCTAssertEqual(allMathGroupRanges(in: view).count, 1)
        XCTAssertEqual(view.serialize(), "$$\na + bc + d\n$$")
    }

    // MARK: 4. Editing or deleting `$$` delimiters reconciles `.purloryMathDelim`

    func testDeletingCharacterFromOpeningDelimiterDissolvesGroupWithoutCorruption() {
        let view = makeEditor()
        view.load(markdown: "$$\na + b\nc + d\n$$")

        // Delete one `$` from the opening `$$` -> `$`
        view.setSelectedRange(NSRange(location: 2, length: 0))
        view.deleteBackward(nil)

        let descriptors = paragraphDescriptors(in: view)
        XCTAssertEqual(descriptors.map(\.text), ["$", "a + b", "c + d", "$$"])
        XCTAssertEqual(descriptors.map(\.block), [.p, .p, .p, .p])
        XCTAssertEqual(descriptors.map(\.delim), [nil, nil, nil, nil])
        XCTAssertEqual(allMathGroupRanges(in: view), [])
        XCTAssertEqual(view.serialize(), "$\na + b\nc + d\n$$")
        XCTAssertFalse(view.serialize().contains("$$$$$$"))

        // Re-typing `$` on the first line reconciles back into a valid multiline `.math` group.
        view.setSelectedRange(NSRange(location: 1, length: 0))
        typeText("$", into: view)

        let repaired = paragraphDescriptors(in: view)
        XCTAssertEqual(repaired.map(\.block), [.math, .math, .math, .math])
        XCTAssertEqual(repaired.map(\.delim), ["open", "mid", "mid", "close"])
        XCTAssertEqual(allMathGroupRanges(in: view).count, 1)
        XCTAssertEqual(view.serialize(), "$$\na + b\nc + d\n$$")
    }

    func testDeletingCharacterFromClosingDelimiterReconcilesRoleAndPreservesCleanSerialization() {
        let view = makeEditor()
        view.load(markdown: "$$\na + b\nc + d\n$$\nTail")
        let ns = view.string as NSString
        let closeRange = ns.range(of: "$$", options: .backwards)
        view.setSelectedRange(NSRange(location: closeRange.upperBound, length: 0))

        view.deleteBackward(nil)

        let descriptors = paragraphDescriptors(in: view)
        XCTAssertEqual(descriptors.map(\.text), ["$$", "a + b", "c + d", "$", "Tail"])
        XCTAssertEqual(descriptors.map(\.block), [.math, .math, .math, .math, .p])
        XCTAssertEqual(descriptors.map(\.delim), ["open", "mid", "mid", "mid", nil])
        XCTAssertEqual(view.serialize(), "$$\na + b\nc + d\n$\nTail")
        XCTAssertFalse(view.serialize().contains("$$$$$$"))

        // Re-typing `$` restores `"close"` immediately.
        typeText("$", into: view)
        let repaired = paragraphDescriptors(in: view)
        XCTAssertEqual(repaired.map(\.delim), ["open", "mid", "mid", "close", nil])
        XCTAssertEqual(view.serialize(), "$$\na + b\nc + d\n$$\nTail")
    }

    func testDeletingEntireOpeningLineDissolvesRemainingMathLinesCleanly() {
        let view = makeEditor()
        view.load(markdown: "$$\na + b\n$$")
        view.setSelectedRange(NSRange(location: 0, length: 3)) // "$$\n"
        view.deleteBackward(nil)

        let descriptors = paragraphDescriptors(in: view)
        XCTAssertEqual(descriptors.map(\.text), ["a + b", "$$"])
        XCTAssertEqual(descriptors.map(\.block), [.p, .p])
        XCTAssertEqual(descriptors.map(\.delim), [nil, nil])
        XCTAssertEqual(allMathGroupRanges(in: view), [])
        XCTAssertEqual(view.serialize(), "a + b\n$$")
        XCTAssertFalse(view.serialize().contains("$$$$$$"))
    }

    // MARK: 5. Multi-step Undo/Redo atomicity & Hangul IME marked-text guard

    func testMultiStepUndoRedoAtomicityAcrossCreateTypeExitAndDelimiterEdit() throws {
        let view = makeEditor()
        let manager = try XCTUnwrap(view.undoManager)
        let originalGroupsByEvent = manager.groupsByEvent
        manager.groupsByEvent = true
        defer { manager.groupsByEvent = originalGroupsByEvent }

        view.load(markdown: "")
        manager.removeAllActions()

        // Step 1: Type `$$`
        typeText("$$", into: view)
        drainUndoEvent(manager)
        let afterTypedOpen = view.serialize()
        XCTAssertEqual(afterTypedOpen, "$$")

        // Step 2: Press Enter to open multiline math block
        view.insertNewline(nil)
        drainUndoEvent(manager)
        XCTAssertEqual(view.serialize(), "$$\n\n$$")
        XCTAssertEqual(paragraphDescriptors(in: view).map(\.delim), ["open", "mid", "close"])
        let caretAfterOpen = view.selectedRange()

        // Step 3: Type body
        typeText("x^2", into: view)
        drainUndoEvent(manager)
        XCTAssertEqual(view.serialize(), "$$\nx^2\n$$")

        // Step 4: Exit via Command+Enter
        let window = try XCTUnwrap(view.window)
        let cmdEnter = try XCTUnwrap(makeCommandEnterEvent(for: window))
        view.keyDown(with: cmdEnter)
        drainUndoEvent(manager)
        XCTAssertEqual(view.serialize(), "$$\nx^2\n$$\n")

        // Undo Step 4 (exit)
        manager.undo()
        drainUndoEvent(manager)
        XCTAssertEqual(view.serialize(), "$$\nx^2\n$$")
        XCTAssertEqual(paragraphDescriptors(in: view).map(\.delim), ["open", "mid", "close"])

        // Undo Step 3 (body typing)
        manager.undo()
        drainUndoEvent(manager)
        XCTAssertEqual(view.serialize(), "$$\n\n$$")
        XCTAssertEqual(paragraphDescriptors(in: view).map(\.delim), ["open", "mid", "close"])

        // Undo Step 2 (`$$` + Enter scaffold)
        manager.undo()
        drainUndoEvent(manager)
        XCTAssertEqual(view.serialize(), "$$")
        XCTAssertEqual(paragraphDescriptors(in: view).map(\.block), [.p])
        XCTAssertEqual(paragraphDescriptors(in: view).map(\.delim), [nil])

        // Redo Step 2 -> back to scaffold with caret on interior line
        manager.redo()
        drainUndoEvent(manager)
        XCTAssertEqual(view.serialize(), "$$\n\n$$")
        XCTAssertEqual(paragraphDescriptors(in: view).map(\.delim), ["open", "mid", "close"])
        XCTAssertEqual(view.selectedRange(), caretAfterOpen)

        // Redo Step 3 & Step 4
        manager.redo()
        drainUndoEvent(manager)
        XCTAssertEqual(view.serialize(), "$$\nx^2\n$$")

        manager.redo()
        drainUndoEvent(manager)
        XCTAssertEqual(view.serialize(), "$$\nx^2\n$$\n")
    }

    func testUndoRedoAtomicityForDelimiterDissolution() throws {
        let view = makeEditor()
        let manager = try XCTUnwrap(view.undoManager)
        let originalGroupsByEvent = manager.groupsByEvent
        manager.groupsByEvent = true
        defer { manager.groupsByEvent = originalGroupsByEvent }

        view.load(markdown: "$$\na + b\n$$")
        manager.removeAllActions()

        view.setSelectedRange(NSRange(location: 2, length: 0))
        view.deleteBackward(nil)
        drainUndoEvent(manager)

        XCTAssertEqual(view.serialize(), "$\na + b\n$$")
        XCTAssertEqual(paragraphDescriptors(in: view).map(\.block), [.p, .p, .p])

        // Single undo restores both the deleted `$` and the `.math` open/mid/close attributes.
        manager.undo()
        drainUndoEvent(manager)
        XCTAssertEqual(view.serialize(), "$$\na + b\n$$")
        XCTAssertEqual(paragraphDescriptors(in: view).map(\.block), [.math, .math, .math])
        XCTAssertEqual(paragraphDescriptors(in: view).map(\.delim), ["open", "mid", "close"])

        // Single redo dissolves again cleanly.
        manager.redo()
        drainUndoEvent(manager)
        XCTAssertEqual(view.serialize(), "$\na + b\n$$")
        XCTAssertEqual(paragraphDescriptors(in: view).map(\.block), [.p, .p, .p])
        XCTAssertEqual(paragraphDescriptors(in: view).map(\.delim), [nil, nil, nil])
    }

    func testHangulMarkedTextGuardPreventsInterferenceDuringComposition() throws {
        let view = makeEditor()
        view.load(markdown: "$$\n\\text{}\n$$")
        let ns = view.string as NSString
        let insideBrace = ns.range(of: "\\text{").upperBound
        view.setSelectedRange(NSRange(location: insideBrace, length: 0))

        // Start Hangul composition inside multiline math.
        view.setMarkedText(
            "ㅎ",
            selectedRange: NSRange(location: 1, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        XCTAssertTrue(view.hasMarkedText())

        // Command+Enter must NOT intercept while Hangul composition is active.
        let window = try XCTUnwrap(view.window)
        let cmdEnter = try XCTUnwrap(makeCommandEnterEvent(for: window))
        XCTAssertFalse(
            view.handleMathEditingKey(cmdEnter),
            "Math editing keys must yield while Hangul marked text is active"
        )
        XCTAssertTrue(view.hasMarkedText())

        // Commit Hangul syllable.
        view.insertText("한", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertFalse(view.hasMarkedText())
        XCTAssertEqual(paragraphDescriptors(in: view).map(\.delim), ["open", "mid", "close"])
        XCTAssertEqual(view.serialize(), "$$\n\\text{한}\n$$")

        // Also verify marked text on a `.p` line where user typed `$$` is not transformed prematurely.
        view.load(markdown: "")
        typeText("$$", into: view)
        XCTAssertEqual(paragraphDescriptors(in: view).map(\.block), [.p])
        view.setMarkedText(
            "ㄱ",
            selectedRange: NSRange(location: 1, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        XCTAssertTrue(view.hasMarkedText())
        XCTAssertEqual(paragraphDescriptors(in: view).map(\.block), [.p])
        view.unmarkText()
    }

    func testRedoAfterCommandEnterAtEOFPreservesProseTypingAttributes() throws {
        let view = makeEditor()
        let manager = try XCTUnwrap(view.undoManager)
        let originalGroupsByEvent = manager.groupsByEvent
        manager.groupsByEvent = true
        defer { manager.groupsByEvent = originalGroupsByEvent }

        view.load(markdown: "$$\na + b\n$$")
        manager.removeAllActions()
        let ns = view.string as NSString
        view.setSelectedRange(NSRange(location: ns.range(of: "a + b").upperBound, length: 0))

        let window = try XCTUnwrap(view.window)
        let cmdEnter = try XCTUnwrap(makeCommandEnterEvent(for: window))
        view.keyDown(with: cmdEnter)
        drainUndoEvent(manager)

        manager.undo()
        drainUndoEvent(manager)
        XCTAssertEqual(view.serialize(), "$$\na + b\n$$")

        manager.redo()
        drainUndoEvent(manager)
        XCTAssertEqual(view.serialize(), "$$\na + b\n$$\n")

        typeText("After redo", into: view)
        drainUndoEvent(manager)
        let descriptors = paragraphDescriptors(in: view)
        XCTAssertEqual(descriptors.map(\.block), [.math, .math, .math, .p])
        XCTAssertEqual(descriptors.map(\.delim), ["open", "mid", "close", nil])
        XCTAssertEqual(view.serialize(), "$$\na + b\n$$\nAfter redo")
    }

    func testEnterAtStartOfOpeningLineInsertsProseAboveWithoutBreakingGroup() {
        let view = makeEditor()
        view.load(markdown: "$$\na + b\n$$")
        view.setSelectedRange(NSRange(location: 0, length: 0))
        view.insertNewline(nil)

        let descriptors = paragraphDescriptors(in: view)
        XCTAssertEqual(descriptors.map(\.text), ["", "$$", "a + b", "$$"])
        XCTAssertEqual(descriptors.map(\.block), [.p, .math, .math, .math])
        XCTAssertEqual(descriptors.map(\.delim), [nil, "open", "mid", "close"])
        XCTAssertEqual(allMathGroupRanges(in: view).count, 1)
        XCTAssertEqual(view.serialize(), "\n$$\na + b\n$$")
    }

    func testEarlyClosingDelimiterInsideMidLineReconcilesTailCleanly() {
        let view = makeEditor()
        view.load(markdown: "$$\na + b\nc + d\n$$")
        let ns = view.string as NSString
        let abEnd = ns.range(of: "a + b").upperBound
        view.setSelectedRange(NSRange(location: abEnd, length: 0))

        typeText("$$", into: view)

        let descriptors = paragraphDescriptors(in: view)
        XCTAssertEqual(descriptors.map(\.text), ["$$", "a + b$$", "c + d", "$$"])
        XCTAssertEqual(descriptors.map(\.block), [.math, .math, .p, .p])
        XCTAssertEqual(descriptors.map(\.delim), ["open", "close", nil, nil])
        XCTAssertEqual(allMathGroupRanges(in: view).count, 1)
        XCTAssertEqual(view.serialize(), "$$\na + b$$\nc + d\n$$")
        XCTAssertFalse(view.serialize().contains("$$$$$$"))
    }

    func testDeletingOpenerOfFirstAdjacentGroupPreservesSecondGroupIntact() {
        let view = makeEditor()
        view.load(markdown: "$$\na + b\n$$\n$$\nc + d\n$$")
        view.setSelectedRange(NSRange(location: 2, length: 0))
        view.deleteBackward(nil)

        let descriptors = paragraphDescriptors(in: view)
        XCTAssertEqual(descriptors.map(\.text), ["$", "a + b", "$$", "$$", "c + d", "$$"])
        XCTAssertEqual(descriptors.map(\.block), [.p, .p, .p, .math, .math, .math])
        XCTAssertEqual(descriptors.map(\.delim), [nil, nil, nil, "open", "mid", "close"])
        XCTAssertEqual(allMathGroupRanges(in: view).count, 1)
        XCTAssertEqual(view.serialize(), "$\na + b\n$$\n$$\nc + d\n$$")
    }

    func testPastingMultilineMathWithTrailingNewlineKeepsTrailingLineAsProse() {
        let view = makeEditor()
        view.load(markdown: "")

        let pb = NSPasteboard.withUniqueName()
        pb.clearContents()
        pb.setString("$$\na + b\n$$\n", forType: .string)
        XCTAssertTrue(view.readSelection(from: pb))

        typeText("Prose", into: view)
        let descriptors = paragraphDescriptors(in: view)
        XCTAssertEqual(descriptors.map(\.text), ["$$", "a + b", "$$", "Prose"])
        XCTAssertEqual(descriptors.map(\.block), [.math, .math, .math, .p])
        XCTAssertEqual(descriptors.map(\.delim), ["open", "mid", "close", nil])
        XCTAssertEqual(view.serialize(), "$$\na + b\n$$\nProse")
    }

    func testSourceModeDoesNotAutoCloseDoubleDollarEnter() {
        let view = makeEditor()
        view.load(markdown: "", sourceMode: true)

        typeText("$$", into: view)
        view.insertNewline(nil)
        typeText("a + b", into: view)

        XCTAssertEqual(view.string, "$$\na + b")
        XCTAssertEqual(view.serialize(), "$$\na + b")
    }

    // MARK: 6. Single-line `$$x^2$$` & inline `$x$` coexistence + #309 incremental locality

    func testSingleLineDisplayMathAndInlineMathCoexistWithMultilineMath() {
        let view = makeEditor()
        view.load(markdown: "Inline $x$ text\n$$y^2$$\n$$\na + b\n$$\nTail $z$")

        // Initial state: inline math atoms + standalone single-line math + multiline group.
        let initial = paragraphDescriptors(in: view)
        XCTAssertEqual(initial.map(\.block), [.p, .math, .math, .math, .math, .p])
        XCTAssertEqual(initial.map(\.delim), [nil, nil, "open", "mid", "close", nil])
        XCTAssertEqual(allMathGroupRanges(in: view).count, 1)

        // Pressing Enter inside the multiline block must NOT affect the adjacent single-line `$$y^2$$` or inline `$x$`
        // / `$z$`.
        let ns = view.string as NSString
        let abEnd = ns.range(of: "a + b").upperBound
        view.setSelectedRange(NSRange(location: abEnd, length: 0))
        view.insertNewline(nil)
        typeText("c + d", into: view)

        let updated = paragraphDescriptors(in: view)
        XCTAssertEqual(updated.map(\.block), [.p, .math, .math, .math, .math, .math, .p])
        XCTAssertEqual(updated.map(\.delim), [nil, nil, "open", "mid", "mid", "close", nil])
        XCTAssertEqual(allMathGroupRanges(in: view).count, 1)
        XCTAssertEqual(view.serialize(), "Inline $x$ text\n$$y^2$$\n$$\na + b\nc + d\n$$\nTail $z$")

        // Pressing Enter at the end of standalone single-line `$$y^2$$` still exits to `.p`.
        let nsAfter = view.string as NSString
        let yEnd = nsAfter.range(of: "y^2").upperBound
        view.setSelectedRange(NSRange(location: yEnd, length: 0))
        view.insertNewline(nil)
        typeText("Between", into: view)

        XCTAssertEqual(
            view.serialize(),
            "Inline $x$ text\n$$y^2$$\nBetween\n$$\na + b\nc + d\n$$\nTail $z$"
        )
    }

    func testMultilineMathTypingStaysIncrementalInLargeDocument() {
        let view = makeEditor()
        let prefix = (0 ..< 400).map { "Prose paragraph \($0)." }.joined(separator: "\n")
        let suffix = (400 ..< 800).map { "Prose paragraph \($0)." }.joined(separator: "\n")
        view.load(markdown: "\(prefix)\n$$\na + b\n$$\n\(suffix)")

        let ns = view.string as NSString
        let abEnd = ns.range(of: "a + b").upperBound
        view.setSelectedRange(NSRange(location: abEnd, length: 0))
        let buildsBefore = view.mediaIndexBuildCount

        view.insertNewline(nil)
        typeText("c + d", into: view)

        XCTAssertEqual(
            view.mediaIndexBuildCount,
            buildsBefore,
            "Multiline math editing must not rebuild the full paragraph index"
        )
        XCTAssertLessThan(
            view.lastMediaIndexUpdateParagraphs,
            12,
            "Paragraph index update must remain local to the math block"
        )
        XCTAssertLessThan(view.lastMediaRenderParagraphCount, 24, "Render refresh must stay bounded to the local scope")
    }
}
