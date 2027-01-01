import AppKit
@testable import PurloryCore
@testable import PurloryWorkspaceUI
import SwiftUI
import XCTest

@MainActor
final class MathGraphWindowTests: XCTestCase {
    /// The same window captures the selected source, its live preview and the following prose.
    func testGraphInFramedWorkspace() async throws {
        let output = ProcessInfo.processInfo.environment["PURLORY_GRAPH_CAPTURE_DIR"]
        if let output { try FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true) }
        for appearance in output == nil ? [ColorScheme.light] : [.light, .dark] {
            let h = try await FramedWorkspaceHarness(
                width: 1280, appearance: appearance, reduceMotion: true,
                projectTitle: "진동과 파동 강의 노트", mode: .fiction
            )
            defer { h.close() }
            h.window.setContentSize(NSSize(width: 1280, height: 1024))
            let session = h.fixture.session
            let spatial = try XCTUnwrap(h.requests.spatialWorkspace)
            let id = try XCTUnwrap(session.selectedDocumentID)
            session.renameSelectedDocument(to: "03. 감쇠 진동과 에너지 보존")
            let body = """
            계수 a가 변하면 두 곡선은 어떻게 달라질까?

            $$
            f(x)=x^3-3ax
            g(x)=3x^2-3a
            $$

            그래프를 접어도 수식은 그대로 남는다.
            """
            session.updateSelectedDocumentBody(body)
            h.window.orderFrontRegardless()
            await h.layout()

            func capture(_ suffix: String) async throws {
                guard let output else { return }
                await h.layout()
                try await Task.sleep(for: .milliseconds(250))
                let frame = try XCTUnwrap(h.window.contentView?.superview)
                let image = try XCTUnwrap(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
                frame.cacheDisplay(in: frame.bounds, to: image)
                let name = (appearance == .dark ? "dark-" : "light-") + suffix + ".png"
                try XCTUnwrap(image.representation(using: .png, properties: [:]))
                    .write(to: URL(fileURLWithPath: output).appendingPathComponent(name))
            }

            for split in [false, true] {
                if split {
                    let other = try XCTUnwrap(session.createDocument(title: "등장인물 메모", kind: .note))
                    session.updateSelectedDocumentBody("윤서진은 곡선의 기울기를 손끝으로 짚었다.")
                    let fourth = try XCTUnwrap(session.createDocument(title: "04. 새벽 첫차"))
                    // Let the workspace observe the added documents before returning to the original selection.
                    await h.layout()
                    session.selectDocument(id)
                    await h.layout()
                    spatial.open(fourth)
                    spatial.open(id)
                    spatial.openBeside(other)
                    spatial.open(id)
                    await h.layout()
                    let primary = try XCTUnwrap(spatial.layout.slot(containing: .document(id)))
                    XCTAssertTrue(primary.contains(.document(fourth)))
                    XCTAssertTrue(spatial.layout.contains(.document(other)))
                    XCTAssertFalse(primary.contains(.document(other)))
                }
                for mini in output == nil ? [false] : [false, true] {
                    if spatial.layout.contains(.navigator) == mini { spatial.toggle(.navigator) }
                    await h.layout()
                    let view = try await h.editor()
                    h.window.makeFirstResponder(view)
                    let start = (view.string as NSString).range(of: "f(x)").location
                    guard start != NSNotFound else { return XCTFail("Missing active math source") }
                    let selection = NSRange(location: start, length: 0)
                    view.setSelectedRange(selection)
                    // A detached hosting tree can still expose its toggle while the next
                    // selection compiles. Wait for the current editor's program first.
                    let graph = try await waitForGraph(in: view)
                    let name = (split ? "split" : "single") + (mini ? "-mini" : "-sidebar")
                    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
                    while h.element("purlory.math.graph.toggle") == nil, ContinuousClock.now < deadline {
                        try await Task.sleep(for: .milliseconds(40))
                    }
                    let host = try XCTUnwrap(view.mediaState.mathPreviewHost)
                    XCTAssertFalse(graph.isExpanded)
                    XCTAssertNil(graph.scene)
                    XCTAssertEqual(graph.program?.sharedParameters, ["a"])
                    let collapsed = host.frame.height
                    try await capture(name + "-collapsed")
                    let toggle = try XCTUnwrap(h.element("purlory.math.graph.toggle"))
                    XCTAssertTrue(toggle.accessibilityPerformPress())
                    let expanded = ContinuousClock.now.advanced(by: .seconds(2))
                    while (host.frame.height <= collapsed || graph.scene == nil), ContinuousClock.now < expanded {
                        try await Task.sleep(for: .milliseconds(30))
                    }
                    XCTAssertTrue(graph.isExpanded)
                    XCTAssertEqual(graph.scene?.curves.count, 2)
                    let equation = try XCTUnwrap(h.element("purlory.math.graph.equation"))
                    XCTAssertTrue(equation.accessibilityLabel()?.contains("f(x)") == true)
                    XCTAssertTrue(equation.accessibilityLabel()?.contains("g(x)") == true)
                    XCTAssertTrue(host === view.mediaState.mathPreviewHost)
                    try await capture(name)
                    XCTAssertGreaterThan(host.frame.height, collapsed)
                    if split { XCTAssertLessThan(host.frame.width, 580) }
                    XCTAssertLessThanOrEqual(host.frame.maxX, view.bounds.maxX + 1)
                    XCTAssertEqual(view.selectedRange(), selection)
                    XCTAssertEqual(view.serialize(), body)
                    let settings = try XCTUnwrap(h.element("purlory.math.graph.settings"))
                    XCTAssertTrue(settings.accessibilityPerformPress())
                    await h.layout()
                    XCTAssertTrue(graph.editingSettings)
                    let form = try XCTUnwrap(graph.settingsForm)
                    let value = try XCTUnwrap(h.element("plot.range.a.2") as? NSTextField)
                    XCTAssertTrue(h.window.makeFirstResponder(value))
                    XCTAssertTrue(view.ownsMathFocus)
                    XCTAssertTrue(MathGraphSession.focusedEditor(in: h.window) === view)
                    value.stringValue = "9"
                    XCTAssertFalse(form.apply())
                    XCTAssertEqual(view.serialize(), body)
                    value.stringValue = "2.75"
                    try await capture(name + "-settings")
                    XCTAssertTrue(form.apply())
                    await h.layout()
                    XCTAssertEqual(graph.values["a"], 2.75)
                    XCTAssertFalse(graph.editingSettings)
                    XCTAssertTrue(h.window.firstResponder === view)
                    XCTAssertEqual(view.serialize(), body)
                    view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
                    view.refreshRenderedBlocks()
                }
            }
        }
    }
}

extension MathGraphWindowTests {
    func testCurvesAreDistinguishableWithoutColorAcrossEveryHighContrastPreset() {
        for preset in PurloryThemePreset.allCases {
            for appearance in [ColorScheme.light, .dark] {
                let theme = PurloryTheme.of(appearance, preset: preset)
                let strokes = (0 ..< 4).map { GraphStroke(index: $0, theme: theme, contrast: true) }
                XCTAssertEqual(Set(strokes.map(\.dash)).count, strokes.count)
                XCTAssertEqual(Set(strokes.map(\.description)).count, strokes.count)
                for stroke in strokes {
                    let ratio = NSColor(stroke.color).contrastRatio(against: theme.editorSurface)
                    XCTAssertGreaterThanOrEqual(ratio, 3, "\(preset) \(appearance) \(stroke.description)")
                }
            }
        }
    }
}
