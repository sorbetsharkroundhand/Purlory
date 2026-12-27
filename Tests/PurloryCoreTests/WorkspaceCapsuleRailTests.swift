import AppKit
@testable import PurloryWorkspaceUI
import XCTest

@MainActor final class WorkspaceCapsuleRailTests: XCTestCase {
    func testVisibleWorkspaceUsesInternalSidebarAndMiniRailWithoutDetachedPanels() async throws {
        let h = try await FramedWorkspaceHarness(width: 860, reduceMotion: true)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)
        await h.layout()
        h.requests.pouch?.syncAttachment()
        XCTAssertNil(h.window.childWindows?.first {
            $0.contentView?.accessibilityIdentifier() == "purlory.workspace.pouch.index"
                || $0.contentView?.accessibilityIdentifier() == "purlory.workspace.rail.panel"
        })
        let spatial = try XCTUnwrap(h.requests.spatialWorkspace)
        spatial.toggle(.navigator)
        await h.layout()
        let miniRail = try XCTUnwrap(h.element("purlory.workspace.mini-rail") as? NSView)
        XCTAssertEqual(miniRail.bounds.width, WorkspaceMiniRailView.width, accuracy: 0.5)
    }

    func testRailActionsPreserveEditorCompositionAndWindowLifecycle() async throws {
        let h = try await FramedWorkspaceHarness(width: 860, reduceMotion: true)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)
        await h.layout()
        h.requests.pouch?.syncAttachment()
        let editor = try await h.editor(), pouch = try XCTUnwrap(h.requests.pouch)
        let spatial = try XCTUnwrap(h.requests.spatialWorkspace)
        h.window.makeFirstResponder(editor)
        let undo = try XCTUnwrap(editor.undoManager)
        undo.beginUndoGrouping()
        defer {
            while undo.groupingLevel > 0 {
                undo.endUndoGrouping()
            }
        }
        editor.setMarkedText(
            "한",
            selectedRange: NSRange(location: 1, length: 0),
            replacementRange: NSRange(location: 0, length: 0)
        )
        let selection = editor.selectedRange(), text = editor.string
        let tiles = spatial.canvas?.geometry.tiles
        let grip = try XCTUnwrap(h.element("purlory.writer-tools.compatibility") as? NSButton)
        XCTAssertNotNil(grip.image, "The capsule rail compatibility trigger must have a visible symbol")
        grip.performClick(nil)
        await h.layout()
        XCTAssertEqual(spatial.pouchSection, .overview)
        XCTAssertEqual(spatial.canvas?.geometry.tiles, tiles)
        let envButton = try XCTUnwrap(h.element("purlory.workspace.pouch.index.environment") as? NSButton)
        XCTAssertNotNil(envButton.image)
        XCTAssertGreaterThan(envButton.bounds.width, 0)
        // Toggle closed then reopen via environment button while preserving Hangul IME marked text and undo manager.
        envButton.performClick(nil)
        await h.layout()
        XCTAssertNil(spatial.pouchSection)
        envButton.performClick(nil)
        await h.layout()
        XCTAssertEqual(spatial.pouchSection, .overview)
        XCTAssertTrue(h.window.firstResponder === editor)
        XCTAssertTrue(editor.hasMarkedText())
        XCTAssertEqual(editor.string, text)
        XCTAssertEqual(editor.selectedRange(), selection)
        XCTAssertTrue(editor.undoManager === undo)
        XCTAssertNotNil(h.element("purlory.workspace.pouch.more"))
        pouch.collapse()
        XCTAssertTrue(pouch.isCollapsed)
        pouch.restore()
        await h.layout()
        XCTAssertFalse(pouch.isCollapsed)
        pouch.detach()
        editor.unmarkText()
    }
}
