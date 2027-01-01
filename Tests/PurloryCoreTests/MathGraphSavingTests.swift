import AppKit
@testable import PurloryDocumentEngine
@testable import PurloryWorkspaceUI
import XCTest

@MainActor
final class MathGraphSavingTests: XCTestCase {
    func testExplicitRangesSurviveSaveReloadUpdateAndUnpin() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true)
        defer { h.close() }
        let project = h.fixture.session
        let source = "$$y=ax$$\nAfter"
        project.updateSelectedDocumentBody(source)
        let view = try await h.editor()
        h.window.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: 2, length: 0))
        let graph = try await waitForGraph(in: view)
        graph.toggle()
        var draft = GraphSettingsDraft(graph)
        draft.rows[0].lower = "-8"
        draft.rows[0].upper = "12"
        draft.rows[1].upper = "40"
        draft.rows[2].lower = "10"
        draft.rows[2].upper = "30"
        draft.rows[2].value = "20.125"
        draft.grid = false
        XCTAssertTrue(graph.applySettings(try draft.validated()))
        XCTAssertEqual(view.serialize(), source)
        try await project.flush()
        XCTAssertEqual(view.serialize(), source)
        await h.layout()
        let button = try XCTUnwrap(h.element("purlory.math.graph.save") as? GraphControl.View)
        XCTAssertTrue(button.accessibilityPerformPress())
        let pinned = "$$\n% plot: v=1, x=[-8,12], y=[-5,40], grid=0, a=20.125[10,30]\ny=ax\n$$\nAfter"
        XCTAssertEqual(view.serialize(), pinned)
        try await project.flush()
        _ = try await waitForGraph(in: view)
        XCTAssertTrue(graph.isExpanded)
        XCTAssertFalse(graph.canSave)
        XCTAssertFalse(graph.gridEnabled)
        graph.setParameter("a", value: 24, quality: .settled)
        XCTAssertTrue(graph.canSave)
        graph.toggle()
        graph.toggle()
        XCTAssertEqual(graph.values["a"], 20.125)
        graph.setParameter("a", value: 25, quality: .moving)
        XCTAssertTrue(graph.savePlot())
        XCTAssertEqual(view.serialize(), pinned.replacingOccurrences(of: "20.125", with: "25"))
        view.setSelectedRange((view.string as NSString).range(of: "After"))
        view.refreshRenderedBlocks()
        view.setSelectedRange((view.string as NSString).range(of: "ax"))
        _ = try await waitForGraph(in: view)
        XCTAssertEqual(graph.values["a"], 25)
        XCTAssertEqual(graph.parameterSettings.first?.range, .init(lower: 10, upper: 30))
        XCTAssertTrue(graph.unpin())
        XCTAssertEqual(view.serialize(), "$$\ny=ax\n$$\nAfter")
    }

    func testInvalidFieldsDoNotClampOrModifySettings() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true)
        defer { h.close() }
        h.fixture.session.updateSelectedDocumentBody("$$y=ax$$\nAfter")
        let view = try await h.editor()
        h.window.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: 2, length: 0))
        let graph = try await waitForGraph(in: view)
        graph.toggle()
        for bad in ["nan", "5", "9", "1e-400", ""] {
            var draft = GraphSettingsDraft(graph)
            draft.rows[0].lower = bad
            XCTAssertThrowsError(try draft.validated(), bad)
        }
        var draft = GraphSettingsDraft(graph)
        draft.rows[2].value = "6"
        XCTAssertThrowsError(try draft.validated())
        XCTAssertEqual(graph.values["a"], 1)
        XCTAssertEqual(graph.xSpan, .standard)
        XCTAssertEqual(view.serialize(), "$$y=ax$$\nAfter")
    }
}

extension MathGraphSavingTests {
    func testSaveCommandAppliesTheFocusedRangeFormAndRestoresSavedGraph() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true)
        defer { h.close() }
        let project = h.fixture.session
        project.updateSelectedDocumentBody("$$y=ax$$\nAfter")
        let view = try await h.editor()
        h.window.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: 2, length: 0))
        let graph = try await waitForGraph(in: view)
        graph.toggle()
        graph.showSettings(true)
        await h.layout()
        let high = try XCTUnwrap(h.element("plot.range.a.1") as? NSTextField)
        high.stringValue = "15"
        let value = try XCTUnwrap(h.element("plot.range.a.2") as? NSTextField)
        XCTAssertTrue(h.window.makeFirstResponder(value))
        try XCTUnwrap(value.currentEditor()).string = "12.5"
        try await ProjectCommandActions.saveFocused(in: h.window, session: project)
        let reopened = try await h.fixture.store.activeProject()
        XCTAssertTrue(reopened?.documents.first?.body.contains("a=12.5[-5,15]") == true)
        _ = try await waitForGraph(in: view)
        XCTAssertTrue(graph.isExpanded)
        XCTAssertEqual(graph.values["a"], 12.5)
        view.setSelectedRange((view.string as NSString).range(of: "After"))
        view.refreshRenderedBlocks()
        await h.layout()
        XCTAssertEqual(view.mediaState.mathRenders.compactMap { $0.plot }.count, 1)
    }
}
