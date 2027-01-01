import AppKit
@testable import PurloryDocumentEngine
@testable import PurloryFoundation
@testable import PurloryStorage
@testable import PurloryWorkspaceUI
import XCTest

@MainActor
final class MathPlotCommitTests: XCTestCase {
    private let pin = "% plot: v=1, a=2"
    private let update = "% plot: v=1, x=[-8,8], a=3"

    private func makeEditor(_ markdown: String) -> (BlockTextView, NSWindow) {
        let storage = NSTextStorage(), layout = PurloryLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(containerSize: NSSize(width: 700, height: CGFloat.greatestFiniteMagnitude))
        layout.addTextContainer(container)
        let view = BlockTextView(frame: NSRect(x: 0, y: 0, width: 700, height: 900), textContainer: container)
        storage.delegate = view
        view.allowsUndo = true
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.makeFirstResponder(view)
        view.load(markdown: markdown)
        view.undoManager?.removeAllActions()
        return (view, window)
    }

    private func finishEvent(_ manager: UndoManager) {
        let deadline = Date().addingTimeInterval(1)
        while manager.groupingLevel > 0, Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.001))
        }
    }

    func testEachCommandUndoRedoRestoresExactMarkdownAndEquationSelection() throws {
        for suffix in ["", "\n", "\n$$y=x$$\n뒤🧶"] {
            let prefix = "앞😀\n$$y=x$$\n"
            let initial = prefix + "$$  y=ax  $$" + suffix
            let (view, window) = makeEditor(initial)
            defer { window.close() }
            let manager = try XCTUnwrap(view.undoManager)
            view.setSelectedRange((view.string as NSString).range(of: "ax"))
            for directive: String? in [pin, update, nil] {
                let before = view.serialize()
                let oldRange = view.selectedRange()
                XCTAssertTrue(view.commitMathPlot(directive))
                finishEvent(manager)
                let after = prefix + "$$\n" + (directive.map { $0 + "\n" } ?? "") + "  y=ax  \n$$" + suffix
                XCTAssertEqual(view.serialize(), after)
                let newRange = (view.string as NSString).range(of: "ax")
                XCTAssertEqual(view.selectedRange(), newRange)
                XCTAssertEqual(view.storageMathDelim(in: newRange), "mid")
                view.undo(nil)
                finishEvent(manager)
                XCTAssertEqual(view.serialize(), before)
                XCTAssertEqual(view.selectedRange(), oldRange)
                XCTAssertFalse(manager.canUndo)
                view.redo(nil)
                finishEvent(manager)
                XCTAssertEqual(view.serialize(), after)
                XCTAssertEqual(view.selectedRange(), newRange)
                XCTAssertFalse(manager.canRedo)
                manager.removeAllActions()
            }
        }
    }

    func testAttachedDelimitersBlankLinesAndReloadPreserveInnerText() {
        for (before, after) in [
            ("$$y=ax\n+1$$", "$$\n\(pin)\ny=ax\n+1$$"),
            ("$$\n\ny=ax\n\n$$", "$$\n\(pin)\n\ny=ax\n\n$$"),
            ("$$\n\n  % plot: a=3\ny=ax$$", "$$\n\n\(pin)\ny=ax$$"),
            ("$$% plot: a=3\ny=ax$$", "$$\(pin)\ny=ax$$")
        ] {
            let (view, window) = makeEditor(before)
            defer { window.close() }
            view.setSelectedRange((view.string as NSString).range(of: "ax"))
            XCTAssertTrue(view.commitMathPlot(pin))
            XCTAssertEqual(view.serialize(), after)
            XCTAssertEqual(view.selectedRange(), (view.string as NSString).range(of: "ax"))
            view.load(markdown: after, sourceMode: true)
            XCTAssertEqual(view.string, after)
            view.load(markdown: view.serialize())
            view.setSelectedRange((view.string as NSString).range(of: "ax"))
            XCTAssertFalse(view.commitMathPlot(pin))
            XCTAssertTrue(view.commitMathPlot(nil))
            let unpinned = after.replacingOccurrences(of: "$$" + pin, with: "$$")
                .replacingOccurrences(of: pin + "\n", with: "")
            XCTAssertEqual(view.serialize(), unpinned)
            XCTAssertEqual(view.selectedRange(), (view.string as NSString).range(of: "ax"))
        }
    }

    func testAmbiguousUnsupportedIncompleteAndReadOnlyTargetsStayUntouched() {
        for markdown in [
            "$$\n% plot: v=2\ny=ax\n$$", "$$\n% plot: x=bad\ny=ax\n$$",
            "$$\n\(pin)\n\(pin)\ny=ax\n$$", "$$\ny=ax", "y=ax"
        ] {
            let (view, window) = makeEditor(markdown)
            defer { window.close() }
            view.setSelectedRange((view.string as NSString).range(of: "ax"))
            XCTAssertFalse(view.commitMathPlot(pin))
            XCTAssertFalse(view.commitMathPlot(nil))
            XCTAssertEqual(view.serialize(), markdown)
            XCTAssertFalse(view.undoManager?.canUndo == true)
        }
        let markdown = "$$y=ax$$\n$$y=ax$$"
        let (view, window) = makeEditor(markdown)
        defer { window.close() }
        view.setSelectedRange(NSRange(location: 0, length: view.string.utf16.count))
        XCTAssertFalse(view.commitMathPlot(pin))
        view.setSelectedRange((view.string as NSString).range(of: "ax"))
        XCTAssertFalse(view.commitMathPlot(pin + "\nother"))
        XCTAssertFalse(view.commitMathPlot("% plot: a=nan"))
        view.isEditable = false
        XCTAssertFalse(view.commitMathPlot(pin))
        view.isEditable = true
        view.load(markdown: markdown, sourceMode: true)
        XCTAssertFalse(view.commitMathPlot(pin))
        XCTAssertEqual(view.serialize(), markdown)
    }

    func testPinRejectsAnOtherwiseUnownedHeaderThatWouldBecomeADuplicate() {
        let initial = "$$\ny=ax\n% plot: v=1, a=3\n$$"
        let (view, window) = makeEditor(initial)
        defer { window.close() }
        view.setSelectedRange((view.string as NSString).range(of: "ax"))
        XCTAssertFalse(view.commitMathPlot(pin))
        XCTAssertEqual(view.serialize(), initial)
    }

    func testCaretAtEOFAndOnAttachedOpenerMovesInsideEquation() {
        for (source, position, expected) in [("$$y=ax$$", 4, 4), ("$$y=ax\n+1$$", 0, 0)] {
            let (view, window) = makeEditor(source)
            defer { window.close() }
            view.setSelectedRange(NSRange(location: position, length: 0))
            XCTAssertTrue(view.commitMathPlot(pin))
            let start = (view.string as NSString).range(of: "y=ax").location
            XCTAssertEqual(view.selectedRange(), NSRange(location: start + expected, length: 0))
        }
    }

    func testStaleRevisionCannotPinAnIdenticalMovedEquation() async throws {
        let h = try await FramedWorkspaceHarness(width: 1280, reduceMotion: true, mode: .fiction)
        defer { h.close() }
        let session = h.fixture.session
        let initial = "$$y=ax$$\n한글"
        session.updateSelectedDocumentBody(initial)
        let view = try await h.editor()
        h.window.makeFirstResponder(view)
        view.setSelectedRange((view.string as NSString).range(of: "ax"))
        let newer = "한글\n$$y=ax$$"
        session.updateSelectedDocumentBody(newer)
        XCTAssertFalse(view.commitMathPlot(pin))
        XCTAssertEqual(session.selectedDocument?.body, newer)
        XCTAssertEqual(view.serialize(), initial)
    }

    private final class Veto: NSObject, NSTextViewDelegate {
        func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange,
                      replacementString: String?) -> Bool {
            false
        }
    }

    func testVetoAndHangulMarkedTextLeaveStorageUntouched() {
        let (view, window) = makeEditor("$$y=ax$$")
        defer { window.close() }
        let veto = Veto()
        view.delegate = veto
        view.setSelectedRange((view.string as NSString).range(of: "ax"))
        XCTAssertFalse(view.commitMathPlot(pin))
        XCTAssertEqual(view.serialize(), "$$y=ax$$")
        view.delegate = nil
        view.setMarkedText("ㅎ", selectedRange: NSRange(location: 1, length: 0),
                           replacementRange: NSRange(location: NSNotFound, length: 0))
        let composing = view.string
        XCTAssertTrue(view.hasMarkedText())
        XCTAssertFalse(view.commitMathPlot(pin))
        XCTAssertEqual(view.string, composing)
        XCTAssertTrue(view.hasMarkedText())
    }

    func testDualSplitCommitFlushUndoAndPeerCompositionGuard() async throws {
        let h = try await FramedWorkspaceHarness(width: 1280, reduceMotion: true, mode: .fiction)
        defer { h.close() }
        let session = h.fixture.session
        let model = try XCTUnwrap(h.requests.spatialWorkspace)
        let markdown = "$$y=ax$$\n한글"
        session.updateSelectedDocumentBody(markdown)
        await h.layout()
        let key = try XCTUnwrap(session.runtimeIdentity).key
        model.openBeside(key.documentID)
        await h.layout()
        let views = h.requests.peers(for: key)
        XCTAssertEqual(views.count, 2)
        let view = try XCTUnwrap(views.first), peer = try XCTUnwrap(views.last)
        h.window.makeFirstResponder(view)
        let beforeSelection = (view.string as NSString).range(of: "ax")
        view.setSelectedRange(beforeSelection)
        XCTAssertTrue(view.commitMathPlot(pin))
        let afterSelection = (view.string as NSString).range(of: "ax")
        let after = "$$\n\(pin)\ny=ax\n$$\n한글"
        XCTAssertEqual(session.selectedDocument?.body, after)
        XCTAssertEqual(peer.serialize(), after)
        try await session.flush()
        XCTAssertEqual(session.savePhase, .saved)
        view.undo(nil)
        XCTAssertEqual(session.selectedDocument?.body, markdown)
        XCTAssertEqual(peer.serialize(), markdown)
        XCTAssertEqual(view.selectedRange(), beforeSelection)
        view.redo(nil)
        XCTAssertEqual(view.selectedRange(), afterSelection)
        XCTAssertEqual(peer.serialize(), after)
        view.undo(nil)
        XCTAssertEqual(peer.serialize(), markdown)
        peer.setSelectedRange((peer.string as NSString).range(of: "한글"))
        peer.setMarkedText("ㅎ", selectedRange: NSRange(location: 1, length: 0),
                           replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(peer.hasMarkedText())
        XCTAssertFalse(view.commitMathPlot(pin))
        XCTAssertEqual(view.serialize(), markdown)
        XCTAssertTrue(peer.hasMarkedText())
    }
}
