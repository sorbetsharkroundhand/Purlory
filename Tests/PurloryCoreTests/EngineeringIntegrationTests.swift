import AppKit
@testable import PurloryDocumentEngine
@testable import PurloryWorkspaceUI
import XCTest

@MainActor
final class EngineeringIntegrationTests: XCTestCase {
    func testSavedEngineeringFiguresAndCamera() throws {
        let formulas = [
            ("surface", #"z=\sin(x)\cos(y)"#),
            ("vector", "F(x,y)=(-y,x)"),
            ("matrix", "A=[[1,2],[0,1]]"),
            ("polar", #"r(\theta)=2\cos(3\theta)"#),
            ("parametric", #"(\cos(t),\sin(t))"#),
            ("complex", #"z(t)=\cos(t)+i\sin(t)"#),
            ("data", "csv\nx,y\n0,0\n1,1\n2,3")
        ]
        for (kind, formula) in formulas {
            let source = MathGraphSource.extract(rawSource: "% plot: v=2, kind=\(kind)\n\(formula)",
                                                 isCompleteDisplay: true)
            let plot = try XCTUnwrap(SavedMathPlot(source), kind)
            let png = try XCTUnwrap(plot.publicationPNG(), kind)
            XCTAssertGreaterThan(png.count, 3000, kind)
            if kind == "surface" {
                let changed = MathGraphSource.extract(
                    rawSource: "% plot: v=2, kind=surface, camera=[105,45,1.2]\n\(formula)", isCompleteDisplay: true
                )
                let rotated = try XCTUnwrap(SavedMathPlot(changed))
                XCTAssertNotEqual(try rotated.publicationPNG(), png)
            }
        }
    }
}

extension EngineeringIntegrationTests {
    func testRotateSurfaceAndPersistFromEditor() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true)
        defer { h.close() }
        h.fixture.session.updateSelectedDocumentBody("$$\nz=x+y\n$$\nAfter")
        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        editor.setSelectedRange(NSRange(location: 4, length: 0))
        let graph = try await waitForGraph(in: editor)
        graph.toggle()
        await h.layout()
        graph.pan(dx: 0.25, dy: 0)
        graph.zoom(by: 1.5)
        XCTAssertEqual(graph.options.yaw, 125)
        XCTAssertEqual(graph.options.zoom, 1.5)
        if let output = ProcessInfo.processInfo.environment["PURLORY_GRAPH_CAPTURE_DIR"] {
            try FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true)
            h.window.orderFrontRegardless()
            await h.layout()
            try await Task.sleep(for: .milliseconds(300))
            let frame = try XCTUnwrap(h.window.contentView?.superview)
            let image = try XCTUnwrap(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
            frame.cacheDisplay(in: frame.bounds, to: image)
            try XCTUnwrap(image.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: output).appendingPathComponent("surface.png"))
        }
        graph.showSettings(true)
        await h.layout()
        let field = try XCTUnwrap(h.element("plot.camera.pitch") as? NSTextField)
        field.stringValue = "40"
        try XCTUnwrap(h.element("plot.point.x") as? NSTextField).stringValue = "1"
        XCTAssertTrue(try XCTUnwrap(graph.settingsForm).apply())
        XCTAssertTrue(graph.savePlot())
        XCTAssertTrue(editor.serialize().contains("camera=[125,40,1.5]"))
        XCTAssertTrue(editor.serialize().contains("point=[1,0]"))
    }

    func testApplyIntegralAndSave() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true)
        defer { h.close() }
        h.fixture.session.updateSelectedDocumentBody("$$y=x^2$$\nAfter")
        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        editor.setSelectedRange(NSRange(location: 3, length: 0))
        let graph = try await waitForGraph(in: editor)
        graph.toggle()
        graph.showSettings(true)
        await h.layout()
        let menu = try XCTUnwrap(h.element("plot.analysis") as? NSPopUpButton)
        menu.selectItem(withTitle: "정적분")
        let upper = try XCTUnwrap(h.element("plot.upper") as? NSTextField)
        upper.stringValue = "3"
        XCTAssertTrue(try XCTUnwrap(graph.settingsForm).apply())
        XCTAssertTrue(graph.savePlot())
        XCTAssertTrue(editor.serialize().contains("analysis=integral"))
        XCTAssertTrue(editor.serialize().contains("bounds=[0,3]"))
    }
}

extension EngineeringIntegrationTests {
    func testLegacyDomainPublishesAndPanUsesDisplayedUnits() async throws {
        let raw = "% plot: v=1, t=[0,7]\n(t,t)"
        let plot = try XCTUnwrap(SavedMathPlot(.extract(rawSource: raw, isCompleteDisplay: true)))
        XCTAssertNotNil(try plot.publicationPNG())
        let h = try await FramedWorkspaceHarness(reduceMotion: true)
        defer { h.close() }
        h.fixture.session.updateSelectedDocumentBody("$$\n(t,t)\n$$\nAfter")
        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        editor.setSelectedRange(NSRange(location: 4, length: 0))
        let graph = try await waitForGraph(in: editor)
        graph.open(pixelWidth: 800, pixelHeight: 400)
        graph.pan(dx: 0.5, dy: 0)
        XCTAssertEqual(graph.xSpan.lower, -15, accuracy: 1e-8)
        graph.zoom(by: 2, anchor: .init(x: 1, y: 0.5))
        XCTAssertEqual(graph.xSpan.upper, -2.5, accuracy: 1e-8)
    }
}
