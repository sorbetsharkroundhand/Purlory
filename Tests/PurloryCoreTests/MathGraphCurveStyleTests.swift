import AppKit
@testable import PurloryDocumentEngine
@testable import PurloryWorkspaceUI
import XCTest

@MainActor
final class MathGraphCurveStyleTests: XCTestCase {
    func testCurveControlsApplyIndependentlyAndPersistOnlyOnSave() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true)
        defer { h.close() }
        let body = "$$\nf(x)=x\ng(x)=-x\n$$\nAfter"
        h.fixture.session.updateSelectedDocumentBody(body)
        let view = try await h.editor()
        h.window.makeFirstResponder(view)
        view.setSelectedRange((view.string as NSString).range(of: "f(x)"))
        let graph = try await waitForGraph(in: view)
        graph.toggle()
        graph.showSettings(true)
        await h.layout()
        let color = try XCTUnwrap(h.element("plot.curve.0.color") as? NSPopUpButton)
        let pattern = try XCTUnwrap(h.element("plot.curve.1.pattern") as? NSPopUpButton)
        XCTAssertTrue(color.refusesFirstResponder && pattern.refusesFirstResponder)
        XCTAssertEqual(color.titleOfSelectedItem, "테마색")
        XCTAssertEqual(pattern.titleOfSelectedItem, "파선")
        color.selectItem(withTitle: "청록")
        pattern.selectItem(withTitle: "점선")
        XCTAssertTrue(try XCTUnwrap(graph.settingsForm).apply())
        await h.layout()
        XCTAssertTrue(h.window.firstResponder === view)
        XCTAssertEqual(view.serialize(), body)
        XCTAssertTrue(h.element("purlory.math.graph.legend.0")?.accessibilityLabel()?.contains("청록 실선") == true)
        XCTAssertTrue(h.element("purlory.math.graph.legend.1")?.accessibilityLabel()?.contains("주황 점선") == true)
        XCTAssertTrue(graph.savePlot())
        XCTAssertTrue(view.serialize().contains("curve1=teal.solid, curve2=orange.dotted"))
        _ = try await waitForGraph(in: view)
        XCTAssertFalse(graph.canSave)
        graph.showSettings(true)
        await h.layout()
        let reopened = try XCTUnwrap(h.element("plot.curve.1.pattern") as? NSPopUpButton)
        XCTAssertEqual(reopened.titleOfSelectedItem, "점선")
        reopened.selectItem(withTitle: "일점쇄선")
        XCTAssertTrue(try XCTUnwrap(graph.settingsForm).apply())
        XCTAssertTrue(graph.canSave)
        graph.reset()
        XCTAssertFalse(graph.canSave)
        XCTAssertTrue(view.serialize().contains("curve2=orange.dotted"))
    }

    func testTabReachesBothCurveMenusAndEscapeDiscardsChanges() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true)
        defer { h.close() }
        let body = "$$y=x$$\nAfter"
        h.fixture.session.updateSelectedDocumentBody(body)
        let view = try await h.editor()
        h.window.makeFirstResponder(view)
        let selection = NSRange(location: 2, length: 0)
        view.setSelectedRange(selection)
        let graph = try await waitForGraph(in: view)
        graph.toggle()
        await h.layout()
        let settings = try XCTUnwrap(h.element("purlory.math.graph.settings") as? GraphControl.View)
        settings.refusesFirstResponder = false
        XCTAssertTrue(h.window.makeFirstResponder(settings))
        XCTAssertTrue(settings.accessibilityPerformPress())
        await h.layout()
        let first = try XCTUnwrap(h.element("plot.range.x.0") as? NSTextField)
        let editor = try XCTUnwrap(first.currentEditor() as? NSTextView)
        let form = try XCTUnwrap(graph.settingsForm)
        XCTAssertTrue(form.control(first, textView: editor, doCommandBy: #selector(NSResponder.insertBacktab(_:))))
        let pattern = try XCTUnwrap(h.element("plot.curve.0.pattern") as? NSPopUpButton)
        XCTAssertTrue(h.window.firstResponder === pattern)
        pattern.selectItem(withTitle: "점선")
        func key(_ code: UInt16, _ chars: String, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 1,
                                           windowNumber: h.window.windowNumber, context: nil, characters: chars,
                                           charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code))
        }
        pattern.keyDown(with: try key(48, "\t", [.shift]))
        let color = try XCTUnwrap(h.element("plot.curve.0.color") as? NSPopUpButton)
        XCTAssertTrue(h.window.firstResponder === color)
        color.keyDown(with: try key(53, "\u{1B}"))
        XCTAssertTrue(h.window.firstResponder === view)
        XCTAssertTrue(graph.curveStyles.isEmpty)
        XCTAssertEqual(view.selectedRange(), selection)
        XCTAssertEqual(view.serialize(), body)
    }

    func testStyleChangesAffectReadingAndPublicationKeysAndPixels() throws {
        let palette = MathPlotPalette(theme: .of(.light), contrast: false)
        var savedKeys = Set<SavedPlotKey>()
        var publicationKeys = Set<String>()
        var savedBitmaps = Set<Data>()
        var publicationBitmaps = Set<Data>()
        let styles = ["", ", curve1=blue.solid", ", curve1=teal.solid", ", curve1=teal.dotted"]
        for field in styles {
            let source = MathGraphSource.extract(rawSource: "% plot: v=1\(field)\ny=x", isCompleteDisplay: true)
            let saved = try XCTUnwrap(SavedPlot(source: source, width: 400))
            savedKeys.insert(try XCTUnwrap(SavedPlotKey(saved, palette: palette, scale: 1)))
            let plot = try XCTUnwrap(SavedMathPlot(source))
            publicationKeys.insert(plot.publicationKey)
            let image = try XCTUnwrap(MathPlotRasterizer.render(plot, width: 400, height: 160, palette: palette))
            savedBitmaps.insert(try XCTUnwrap(image.dataProvider?.data) as Data)
            publicationBitmaps.insert(try XCTUnwrap(plot.publicationPNG()))
        }
        XCTAssertEqual(savedKeys.count, styles.count)
        XCTAssertEqual(publicationKeys.count, styles.count)
        XCTAssertEqual(savedBitmaps.count, styles.count)
        XCTAssertEqual(publicationBitmaps.count, styles.count)
    }

    func testInvalidStyleCannotProduceASavedPlot() {
        for field in [
            "curve1=blue",
            "curve1=blue.unknown",
            "curve1=unknown.dashed",
            "curve1=blue..solid",
            "curve01=blue.solid",
            "curve5=blue.solid",
            "curve0=blue.solid",
            "curve2=orange.dashed",
            "curve1=teal.dashed, curve1=purple.solid"
        ] {
            let source = MathGraphSource.extract(rawSource: "% plot: v=1, \(field)\ny=x", isCompleteDisplay: true)
            XCTAssertNil(SavedMathPlot(source), field)
            XCTAssertEqual(source.equationSource, "y=x")
        }
    }
}
