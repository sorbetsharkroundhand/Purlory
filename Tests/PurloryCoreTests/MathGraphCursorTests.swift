import AppKit
@testable import PurloryCore
@testable import PurloryWorkspaceUI
import XCTest

@MainActor
final class MathGraphCursorTests: XCTestCase {
    private func event(_ type: NSEvent.EventType, over view: NSView, at point: NSPoint? = nil) throws -> NSEvent {
        let point = point ?? NSPoint(x: view.bounds.midX, y: view.bounds.midY)
        let window = try XCTUnwrap(view.window)
        return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil),
                                                modifierFlags: [], timestamp: 1, windowNumber: window.windowNumber,
                                                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    }

    func testGraphCursorFollowsTopmostControlAndPanWithoutMovingTheCaret() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true)
        let initial = NSCursor.current
        defer { h.close()
            initial.set()
        }
        let body = "$$y=ax$$\nAfter"
        h.fixture.session.updateSelectedDocumentBody(body)
        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        let selection = NSRange(location: 3, length: 0)
        editor.setSelectedRange(selection)
        let graph = try await waitForGraph(in: editor)
        graph.toggle()
        await h.layout()

        func element(_ name: String) throws -> NSView {
            try XCTUnwrap(h.element("purlory.math.graph." + name) as? NSView)
        }
        func check(_ view: NSView, _ cursor: NSCursor, line: UInt = #line) throws {
            let move = try event(.mouseMoved, over: view)
            (cursor === NSCursor.iBeam ? NSCursor.arrow : NSCursor.iBeam).set()
            editor.mouseMoved(with: move)
            XCTAssertEqual(NSCursor.current, cursor, view.accessibilityIdentifier(), line: line)
        }
        let axes = try element("axes")
        let host = try XCTUnwrap(editor.mediaState.mathPreviewHost as? MathPreviewHost)
        try check(axes, .openHand)
        NSCursor.iBeam.set()
        host.cursorUpdate(with: try event(.mouseMoved, over: axes))
        XCTAssertEqual(NSCursor.current, .openHand)
        for id in ["toggle", "reset", "settings", "save", "slider.a", "zoomIn", "zoomOut", "fit"] {
            try check(element(id), .pointingHand)
        }
        try check(element("equation"), .arrow)
        let save = try XCTUnwrap(try element("save") as? NSControl)
        save.isEnabled = false
        try check(save, .arrow)

        axes.mouseDown(with: try event(.leftMouseDown, over: axes))
        XCTAssertEqual(NSCursor.current, .closedHand)
        let zoom = try element("zoomIn")
        axes.mouseDragged(with: try event(.leftMouseDragged, over: zoom))
        XCTAssertEqual(NSCursor.current, .closedHand)
        axes.mouseUp(with: try event(.leftMouseUp, over: zoom))
        XCTAssertEqual(NSCursor.current, .pointingHand)
        axes.mouseDown(with: try event(.leftMouseDown, over: axes))
        axes.mouseUp(with: try event(.leftMouseUp, over: axes))
        XCTAssertEqual(NSCursor.current, .openHand)

        let prose = NSPoint(x: host.frame.midX, y: host.frame.minY - 8)
        let release = try event(.leftMouseUp, over: editor, at: prose)
        XCTAssertNil(editor.graphCursor(at: release.locationInWindow))
        axes.mouseDown(with: try event(.leftMouseDown, over: axes))
        axes.mouseUp(with: release)
        XCTAssertEqual(NSCursor.current, .iBeam)

        graph.showSettings(true)
        await h.layout()
        try check(try XCTUnwrap(h.element("plot.range.a.2") as? NSView), .iBeam)
        let form = try XCTUnwrap(graph.settingsForm)
        let buttons = form.subviews.compactMap { $0 as? NSButton }
        XCTAssertFalse(buttons.isEmpty)
        for button in buttons where !button.visibleRect.isEmpty {
            try check(button, .pointingHand)
        }
        XCTAssertTrue(h.window.firstResponder === editor)
        XCTAssertEqual(editor.selectedRange(), selection)
        XCTAssertEqual(editor.serialize(), body)
    }

    func testSavedPlotHoverFollowsClickEligibility() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true)
        let initial = NSCursor.current
        defer { h.close()
            initial.set()
        }
        let body = "Intro\n$$\n% plot: a=2\ny=ax\n$$\nAfter"
        h.fixture.session.updateSelectedDocumentBody(body)
        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        editor.refreshRenderedBlocks()
        await h.layout()
        let render = try XCTUnwrap(editor.mediaState.savedPlots.visible.first)
        let rect = try XCTUnwrap(editor.plotDrawnRect(forParagraphAt: render.range.location))
        let point = NSPoint(x: rect.midX, y: rect.midY)
        let move = try event(.mouseMoved, over: editor, at: point)
        NSCursor.iBeam.set()
        editor.mouseMoved(with: move)
        XCTAssertEqual(NSCursor.current, .pointingHand)
        editor.isEditable = false
        NSCursor.iBeam.set()
        editor.mouseMoved(with: move)
        XCTAssertNotEqual(NSCursor.current, .pointingHand)
        XCTAssertFalse(editor.activateSavedPlot(at: point))
        XCTAssertEqual(editor.serialize(), body)
    }
}
