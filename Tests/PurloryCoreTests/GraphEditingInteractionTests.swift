import AppKit
@testable import PurloryWorkspaceUI
import XCTest

@MainActor
final class GraphEditingInteractionTests: XCTestCase {
    private let source = "Intro\n$$\n% plot: v=1, a=2\ny=ax\n$$\nAfter"

    func testPointerCanToggleGridAndApplyAndCancelStyles() async throws {
        let h = try await FramedWorkspaceHarness(width: 1280, reduceMotion: true)
        defer { h.close() }
        h.window.setContentSize(.init(width: 1280, height: 1024))
        h.fixture.session.updateSelectedDocumentBody(source)
        let editor = try await h.editor()
        h.window.makeKeyAndOrderFront(nil)
        h.window.makeFirstResponder(editor)
        let selection = NSRange(location: (editor.string as NSString).range(of: "y=ax").location, length: 0)
        editor.setSelectedRange(selection)
        let graph = try await waitForGraph(in: editor)
        if !graph.isExpanded { graph.toggle() }
        await h.layout()
        graph.showSettings(true)
        await h.layout()
        func click(_ name: String) throws {
            let form = try XCTUnwrap(graph.settingsForm)
            let button = try XCTUnwrap(form.subviews.compactMap { $0 as? NSButton }.first { $0.title == name })
            let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            let root = try XCTUnwrap(h.window.contentView?.superview)
            let hit = root.hitTest(point)
            XCTAssertTrue(hit === button, "HIT \(name) \(String(describing: hit)) \(point) \(button.visibleRect)")
            guard hit === button else { return }
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: h.window.windowNumber, context: nil,
                                                 eventNumber: 10, clickCount: 1, pressure: 1))
            }
            NSApp.postEvent(try event(.leftMouseUp), atStart: true)
            NSApp.sendEvent(try event(.leftMouseDown))
        }
        let color = try XCTUnwrap(h.element("plot.curve.0.color") as? NSPopUpButton)
        let pattern = try XCTUnwrap(h.element("plot.curve.0.pattern") as? NSPopUpButton)
        color.selectItem(at: 2)
        pattern.selectItem(at: 1)
        try click("격자 표시")
        try click("적용")
        await h.layout()
        XCTAssertFalse(graph.editingSettings)
        XCTAssertFalse(graph.gridEnabled)
        XCTAssertEqual(graph.curveStyles[0]?.hue, .orange)
        XCTAssertEqual(graph.curveStyles[0]?.pattern, .dashed)
        graph.showSettings(true)
        await h.layout()
        try click("격자 표시")
        try click("취소")
        await h.layout()
        XCTAssertFalse(graph.editingSettings)
        XCTAssertFalse(graph.gridEnabled)
        XCTAssertEqual(editor.selectedRange(), selection)
        XCTAssertEqual(editor.serialize(), source)
    }

    func testEditingShowsEquationWithoutDisplayingOrRemovingPlotSyntax() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true)
        defer { h.close() }
        h.fixture.session.updateSelectedDocumentBody(source)
        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        let text = editor.string as NSString
        let body = text.range(of: "y=ax")
        editor.setSelectedRange(.init(location: body.location + 1, length: 0))
        _ = try await waitForGraph(in: editor)
        if let output = ProcessInfo.processInfo.environment["PURLORY_GRAPH_CAPTURE_DIR"] {
            try FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true)
            await h.layout()
            try await Task.sleep(for: .milliseconds(250))
            let frame = try XCTUnwrap(h.window.contentView?.superview)
            let image = try XCTUnwrap(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
            frame.cacheDisplay(in: frame.bounds, to: image)
            try XCTUnwrap(image.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: output).appendingPathComponent("saved-equation.png"))
        }
        let layout = try XCTUnwrap(editor.layoutManager)
        func hidden(_ loc: Int) -> Bool {
            let color = layout.temporaryAttribute(
                .foregroundColor,
                atCharacterIndex: loc,
                effectiveRange: nil
            ) as? NSColor
            return color?.alphaComponent == 0
        }
        XCTAssertTrue(hidden(text.range(of: "$$").location))
        XCTAssertTrue(hidden(text.range(of: "% plot:").location))
        XCTAssertTrue(hidden(text.range(of: "$$", options: .backwards).location))
        XCTAssertFalse(hidden(body.location))
        XCTAssertLessThan(
            try XCTUnwrap(editor.mathSourceRectInView(try XCTUnwrap(editor.mathGroup(containing: body.location))))
                .height,
            55
        )
        editor.setSelectedRange(NSRange(location: body.location, length: 0))
        editor.deleteBackward(nil)
        XCTAssertEqual(editor.serialize(), source)
        editor.setSelectedRange(NSRange(location: body.upperBound, length: 0))
        editor.deleteForward(nil)
        XCTAssertEqual(editor.serialize(), source)
        editor.insertText("+1", replacementRange: editor.selectedRange())
        XCTAssertEqual(editor.serialize(), source.replacingOccurrences(of: "y=ax", with: "y=ax+1"))
        editor.undo(nil)
        XCTAssertEqual(editor.serialize(), source)
        editor.setSourceMode(true)
        XCTAssertEqual(editor.string, source)
        XCTAssertFalse(hidden(text.range(of: "% plot:").location))
        XCTAssertFalse(hidden(text.range(of: "$$").location))
    }

    func testArrowsSkipHiddenPlotHeaderAndFences() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true)
        defer { h.close() }
        h.fixture.session.updateSelectedDocumentBody(source)
        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        let text = editor.string as NSString
        let body = text.range(of: "y=ax")
        editor.setSelectedRange(NSRange(location: body.location, length: 0))
        _ = try await waitForGraph(in: editor)
        editor.moveLeft(nil)
        XCTAssertEqual(editor.selectedRange().location, text.range(of: "Intro").upperBound)
        editor.moveRight(nil)
        XCTAssertEqual(editor.selectedRange().location, body.location)
        editor.setSelectedRange(NSRange(location: body.upperBound, length: 0))
        _ = try await waitForGraph(in: editor)
        editor.moveRight(nil)
        XCTAssertEqual(editor.selectedRange().location, text.range(of: "After").location)
        editor.moveLeft(nil)
        XCTAssertEqual(editor.selectedRange().location, body.upperBound)
        XCTAssertEqual(editor.serialize(), source)
    }
}
