import AppKit
@testable import PurloryDocumentEngine
@testable import PurloryFoundation
@testable import PurloryIntelligence
@testable import PurloryStorage
import PurloryStorageTestSupport
@testable import PurloryWorkspaceUI
import XCTest

final class MathPlotProjectionTests: XCTestCase {
    func testDisplayAndMathMLUseEquationOnlyWhileInlineStaysVerbatim() throws {
        for header in ["% plot: a=1.5", "% plot: v=1, a=2", "% plot: v=2, kind=surface", "% plot: a=nan"] {
            let source = header + "\ny=a\\sin(x)"
            XCTAssertEqual(MathRenderer.renderingSource(source), #"y=a\sin(x)"#)
            XCTAssertEqual(MathRenderer.renderingSource(source, labelMode: .text), source)
            let html = try XCTUnwrap(EpubExporter.mathML(source))
            XCTAssertFalse(html.contains("plot:"), html)
            XCTAssertTrue(html.contains(#"alttext="LaTeX: y=a\sin(x)""#), html)
            XCTAssertTrue(try XCTUnwrap(EpubExporter.mathML(source, display: false)).contains("plot:"))
        }
    }

    @MainActor func testSettingChangesReuseEquationBitmap() throws {
        MathRenderer._testResetCache()
        let plain = try XCTUnwrap(MathRenderer.image(latex: "y=x", color: .black, fontSize: 18))
        let pinned = try XCTUnwrap(MathRenderer.image(latex: "% plot: a=2\ny=x", color: .black, fontSize: 18))
        let changed = try XCTUnwrap(MathRenderer.image(latex: "% plot: a=3\ny=x", color: .black, fontSize: 18))
        XCTAssertTrue(plain === pinned)
        XCTAssertTrue(plain === changed)
    }

    func testEPUBOnlyConsumesSettingsOfClosedDisplayBlocks() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        for (body, shouldHide) in [
            ("$$\n% plot: a=2\ny=x\n$$", true),
            ("  $$\n% plot: a=2\ny=x\n  $$", true),
            ("$$% plot: a=2\ny=x$$", true),
            ("$$\n% plot: a=2\ny=x", false),
            ("```latex\n$$\n% plot: a=2\ny=x\n$$\n```", false),
            ("$% plot: a=2$", false),
            ("% plot: a=2\nBody", false),
            ("가격 $5, % plot: a=2", false),
            ("$$\r\n% plot: v=1, a=2\r\ny=x\r\n$$", true)
        ] {
            var images: [String] = [], missing: [String] = []
            let chapters = EpubExporter.makeChapters(from: JournalEntry(title: "Math", body: body),
                                                     copyingImagesInto: directory, collected: &images,
                                                     missing: &missing,
                                                     assetURLs: [:])
            let html = chapters.map(\.html).joined()
            XCTAssertEqual(html.contains("plot:"), !shouldHide, body + "\n" + html)
            XCTAssertTrue(images.isEmpty)
            XCTAssertTrue(missing.isEmpty)
        }
    }

    @MainActor func testRenderingPreservesManuscriptCopySourceSelectionAndUndo() throws {
        let fixtures = [
            "$$\n% plot: x=[-4,4], y=[-3,3], a=1.5\ny=a\\sin(x)\n$$\n\n한글🧵",
            "$$\n\n  % plot: v=1, a=2\ny=x\n$$\n$$z=x$$",
            "$$% plot: v=17\ny=x$$",
            "$$\n% plot: a=nan\ny=x\n$$"
        ]
        for markdown in fixtures {
            let (view, window) = makeEditor()
            defer { window.close() }
            view.load(markdown: markdown)
            view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
            let selection = view.selectedRange(), canUndo = view.undoManager?.canUndo
            view.refreshRenderedBlocks(forceRender: true)
            XCTAssertEqual(view.serialize(), markdown)
            XCTAssertEqual(view.selectedRange(), selection)
            XCTAssertEqual(view.undoManager?.canUndo, canUndo)
            XCTAssertFalse(view.mediaState.mathRenders.isEmpty)
            XCTAssertTrue(try XCTUnwrap(view.mathSource(at: 0)).contains("% plot:"))
            view.load(markdown: view.serialize())
            XCTAssertEqual(view.serialize(), markdown)
        }
    }

    @MainActor func testCopyPreservesBothExampleHeadersAndConsumedSingleLine() {
        let (view, window) = makeEditor()
        defer { window.close() }
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let headers = [
            "% plot: v=1, x=[-4,4], y=[-3,3], a=1.5, b=2",
            "% plot: x=[-4,4], y=[-3,3], a=1.5, b=2"
        ]
        for body in headers.map({ $0 + "\ny = a\\sin(bx)" }) + ["y=ax"] {
            let markdown = body.contains("\n") ? "$$\n\(body)\n$$" : "$$\(body)$$"
            view.load(markdown: markdown)
            view.refreshRenderedBlocks(forceRender: true)
            view.mediaState.mathActionLocation = 0
            view.copyMathLatex(to: pasteboard)
            XCTAssertEqual(pasteboard.string(forType: .string), body)
            XCTAssertEqual(view.serialize(), markdown)
        }
    }

    @MainActor func testLiveGroupKeepsAttachedContentAndUnclosedDisplayState() throws {
        let (view, window) = makeEditor()
        defer { window.close() }
        let interior = "  % plot: v=1, a=2\ny=ax  "
        for closed in [true, false] {
            let markdown = "$$" + interior + (closed ? "$$" : "")
            view.load(markdown: markdown)
            let location = (view.string as NSString).range(of: "y=ax").location
            view.setSelectedRange(NSRange(location: location, length: 0))
            view.refreshRenderedBlocks()
            let pending = try XCTUnwrap(view.mediaState.mathPreviewPending)
            XCTAssertEqual(pending.source.rawSource, markdown)
            XCTAssertEqual(pending.source.delimiterForm, .multiline)
            XCTAssertEqual(pending.source.isCompleteDisplay, closed)
            XCTAssertEqual(pending.source.equationSource, closed ? "y=ax  " : interior)
            XCTAssertEqual(view.mathSource(at: location), interior)
            XCTAssertEqual(view.serialize(), markdown)
            view.presentMathPreview(source: pending.source, in: pending.para)
            let image = try XCTUnwrap(view.mediaState.mathPreviewHost?.rootView.image)
            view.refreshRenderedBlocks(forceRender: true)
            XCTAssertTrue(view.mediaState.mathRenders.first?.image === image)
            XCTAssertTrue(MathRenderer.image(latex: interior, color: view.palette.ink, fontSize: view.mathFontSize,
                                             isCompleteDisplay: closed) === image)
        }
    }

    @MainActor func testInvalidSettingsExposeDiagnosticAlongsideValidEquation() throws {
        let (view, window) = makeEditor()
        defer { window.close() }
        let markdown = "$$\n% plot: a=nan\ny=x\n$$"
        view.load(markdown: markdown)
        let location = (view.string as NSString).range(of: "y=x").location
        view.setSelectedRange(NSRange(location: location, length: 0))
        let group = try XCTUnwrap(view.mathGroup(containing: location))
        view.presentMathPreview(source: "% plot: a=nan\ny=x", in: group)
        let preview = try XCTUnwrap(view.mediaState.mathPreviewHost?.rootView)
        XCTAssertNotNil(preview.image)
        XCTAssertNotNil(preview.message)
        XCTAssertTrue(preview.isError)
        XCTAssertEqual(view.serialize(), markdown)
    }

    func testProjectionPrecedesNewlineAndMultilineNormalization() {
        for equation in [
            "x=1\ny=2", "x=1\\\ny=2", "\\frac{\na\n}{\nb\n}",
            "\\begin{aligned}\na&=x\\\\\nb&=y\n\\end{aligned}", "\\begin{cases}\na\\\\\nb\n\\end{cases}"
        ] {
            XCTAssertEqual(MathRenderer.renderingSource("% plot: a=1\n" + equation),
                           MathRenderer.renderingSource(equation))
        }
    }

    @MainActor func testEmptyFormulaPreservesVisibleSource() {
        let (view, window) = makeEditor()
        defer { window.close() }
        for markdown in ["$$\n% plot: v=1\n$$", "$$% plot: v=1$$"] {
            view.load(markdown: markdown)
            view.refreshRenderedBlocks(forceRender: true)
            XCTAssertTrue(view.mediaState.mathRenders.isEmpty)
            XCTAssertEqual(view.serialize(), markdown)
            XCTAssertNil(EpubExporter.mathML("% plot: v=1"))
        }
    }

    @MainActor func testManuscriptSnapshotPreservesPlotSourceBytes() async throws {
        let root = try temporaryProjectRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = ProjectSession(store: ProjectStore(root: root),
                                     defaults: try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString)))
        let body = "$$\r\n  % plot: v=9, kind=test\r\ny=x\r\n$$"
        let doc = WritingDocument(id: .init(), title: "Math", body: body, kind: .manuscript)
        try await session.saveAndActivate(WritingProject(id: .init(), title: "Book", mode: .fiction, documents: [doc]))
        let snapshot = try ManuscriptExportSnapshot(session: session, documentID: doc.id, whole: false, author: "")
        XCTAssertEqual(try Data(snapshot.render().document.body.utf8), Data(body.utf8))
    }

    @MainActor private func makeEditor() -> (BlockTextView, NSWindow) {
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
        return (view, window)
    }
}
