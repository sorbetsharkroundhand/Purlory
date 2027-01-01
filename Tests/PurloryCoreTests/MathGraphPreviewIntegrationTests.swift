import AppKit
@testable import PurloryCore
@testable import PurloryDocumentEngine
@testable import PurloryWorkspaceUI
import XCTest

@MainActor
func waitForGraph(in view: BlockTextView) async throws -> MathGraphSession {
    view.refreshRenderedBlocks()
    let graph = view.mediaState.graphSession
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while graph.program == nil, graph.diagnostic == nil, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertTrue(graph.program != nil || graph.diagnostic != nil)
    return graph
}

@MainActor
final class MathGraphPreviewIntegrationTests: XCTestCase {
    func testExplorationIsTemporaryAndResetIsIndependentFromToggling() async throws {
        let h = try await SourceNavigationHarness(short: true)
        defer { h.close() }
        let project = h.fixture.session
        let body = "$$y=a\\sin(bx)$$\nAfter"
        project.updateSelectedDocumentBody(body)
        let view = try await h.editor()
        view.window?.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: 3, length: 0))
        let graph = try await waitForGraph(in: view)
        XCTAssertEqual(graph.parameterSettings.map(\.name), ["a", "b"])
        try await project.flush()
        let manager = try XCTUnwrap(view.undoManager)
        manager.removeAllActions()
        var saves = 0
        project.didCommitPersistence = { _, _ in saves += 1 }
        let generation = view.storageEditGeneration
        graph.toggle()
        graph.setParameter("a", value: 2.5, quality: .moving)
        graph.setParameter("b", value: 3, quality: .settled)
        graph.zoom(by: 2, anchor: CGPoint(x: 0.25, y: 0.75))
        XCTAssertEqual(graph.xSpan, .init(lower: -3.75, upper: 1.25))
        XCTAssertEqual(graph.ySpan, .init(lower: -3.75, upper: 1.25))
        graph.pan(dx: 0.25, dy: -0.25)
        let span = graph.xSpan
        XCTAssertEqual(span, .init(lower: -5, upper: 0))
        graph.toggle()
        XCTAssertFalse(graph.isExpanded)
        graph.toggle()
        XCTAssertEqual(graph.xSpan, span)
        XCTAssertEqual(graph.values, ["a": 2.5, "b": 3])
        graph.reset()
        XCTAssertEqual(graph.xSpan, .standard)
        XCTAssertEqual(graph.values, ["a": 1, "b": 1])
        XCTAssertEqual(view.storageEditGeneration, generation)
        XCTAssertEqual(view.serialize(), body)
        XCTAssertFalse(manager.canUndo)
        XCTAssertEqual(project.savePhase, .saved)
        try await project.flush()
        XCTAssertEqual(saves, 0)
    }

    func testUnsupportedTokenExplanationIsOptInAndSheetReturnRestoresEligibility() async throws {
        let h = try await SourceNavigationHarness(short: true)
        defer { h.close() }
        h.fixture.session.updateSelectedDocumentBody("$$y=\\sum x$$\nAfter")
        let view = try await h.editor()
        let window = try XCTUnwrap(view.window)
        window.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: 3, length: 0))
        let graph = try await waitForGraph(in: view)
        let host = try XCTUnwrap(view.mediaState.mathPreviewHost)
        let collapsed = host.frame
        XCTAssertFalse(graph.explaining)
        graph.toggle()
        XCTAssertTrue(graph.explaining)
        XCTAssertTrue(graph.diagnostic?.contains("\\sum") == true)
        XCTAssertGreaterThan(host.frame.height, collapsed.height)
        XCTAssertFalse(graph.isExpanded)
        NotificationCenter.default.post(name: NSWindow.willBeginSheetNotification, object: window)
        XCTAssertNil(graph.diagnostic)
        XCTAssertNil(host.rootView.explanation)
        NotificationCenter.default.post(name: NSWindow.didEndSheetNotification, object: window)
        _ = try await waitForGraph(in: view)
        XCTAssertNotNil(graph.diagnostic)
        XCTAssertFalse(graph.explaining)
    }
}

extension MathGraphPreviewIntegrationTests {
    func testGraphKeyboardNavigationAndNumericEscapePreservePriorTypingUndo() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true)
        defer { h.close() }
        let original = "$$y=x$$\nAfter"
        h.fixture.session.updateSelectedDocumentBody(original)
        let view = try await h.editor()
        h.window.makeKeyAndOrderFront(nil)
        h.window.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: 2, length: 0))
        view.insertText("a", replacementRange: view.selectedRange())
        view.breakUndoCoalescing()
        let selection = view.selectedRange()
        let graph = try await waitForGraph(in: view)
        await h.layout()
        func key(_ code: UInt16, _ chars: String, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 1,
                                           windowNumber: h.window.windowNumber, context: nil, characters: chars,
                                           charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code))
        }
        let shortcut = try key(5, "g", [.command, .option])
        XCTAssertTrue(view.performKeyEquivalent(with: shortcut))
        await h.layout()
        XCTAssertTrue(graph.isExpanded)
        let toggle = try XCTUnwrap(h.element("purlory.math.graph.toggle") as? GraphControl.View)
        XCTAssertTrue(h.window.firstResponder === toggle)
        XCTAssertTrue(view.isEditingMath)
        let slider = try XCTUnwrap(h.element("purlory.math.graph.slider.a") as? GraphControl.View)
        XCTAssertTrue(slider.refusesFirstResponder)
        XCTAssertNotNil(h.element("purlory.math.graph.axes"))
        XCTAssertNotNil(h.element("purlory.math.graph.equation"))
        for _ in 0 ..< 8 {
            if h.window.firstResponder === slider { break }
            h.window.firstResponder?.keyDown(with: try key(48, "\t"))
        }
        XCTAssertTrue(h.window.firstResponder === slider)
        await h.layout()
        XCTAssertTrue(toggle.refusesFirstResponder)
        slider.keyDown(with: try key(124, "\u{F703}"))
        XCTAssertEqual(graph.values["a"], 1.05)
        slider.keyDown(with: try key(48, "\t"))
        let field = try XCTUnwrap(h.element("purlory.math.graph.value.a") as? NSTextField)
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        XCTAssertTrue(view.isEditingMath)
        view.refreshRenderedBlocks()
        XCTAssertTrue(graph.isExpanded)
        editor.string = "4"
        editor.keyDown(with: try key(53, "\u{1b}"))
        XCTAssertTrue(h.window.firstResponder === view)
        XCTAssertEqual(graph.values["a"], 1.05)
        await h.layout()
        XCTAssertNil(field.currentEditor())
        XCTAssertTrue(field.refusesFirstResponder)
        XCTAssertTrue(graph.isExpanded)
        XCTAssertEqual(selection, view.selectedRange())
        XCTAssertEqual(view.serialize(), "$$y=ax$$\nAfter")
        view.undo(nil)
        XCTAssertEqual(view.serialize(), original)
        view.setMarkedText("ㅎ", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
        XCTAssertFalse(view.performKeyEquivalent(with: shortcut))
        XCTAssertTrue(view.hasMarkedText())
        XCTAssertFalse(graph.isExpanded)
        view.unmarkText()
    }

    func testNumericEntryValidationAndExternalBlurReleaseGraphOwnership() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true)
        defer { h.close() }
        let body = "$$y=ax$$\nAfter"
        h.fixture.session.updateSelectedDocumentBody(body)
        let view = try await h.editor()
        h.window.makeKeyAndOrderFront(nil)
        h.window.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: 3, length: 0))
        let graph = try await waitForGraph(in: view)
        graph.toggle()
        await h.layout()
        let slider = try XCTUnwrap(h.element("purlory.math.graph.slider.a") as? GraphControl.View)
        let field = try XCTUnwrap(h.element("purlory.math.graph.value.a") as? NSTextField)
        for input in ["2.75", "nan", "9", "inf", "oops"] {
            graph.focusControl(after: slider)
            let entry = try XCTUnwrap(field.currentEditor())
            XCTAssertTrue(view.isEditingMath)
            entry.string = input
            XCTAssertTrue(h.window.makeFirstResponder(view))
            await h.layout()
            XCTAssertEqual(graph.values["a"], 2.75, input)
            XCTAssertEqual(field.stringValue, "2.75", input)
            XCTAssertTrue(field.refusesFirstResponder)
        }
        graph.setParameter("a", value: 1.23456, quality: .settled)
        await h.layout()
        graph.focusControl(after: slider)
        XCTAssertNotNil(field.currentEditor())
        XCTAssertTrue(h.window.makeFirstResponder(view))
        XCTAssertEqual(graph.values["a"], 1.23456, "Tabbing through the rounded readout must preserve precision")
        graph.focusControl(after: slider)
        XCTAssertNotNil(field.currentEditor())
        XCTAssertTrue(h.window.makeFirstResponder(nil))
        await h.layout()
        XCTAssertFalse(view.ownsMathFocus)
        XCTAssertFalse(graph.isExpanded)
        XCTAssertNil(graph.program)
        XCTAssertTrue(graph.values.isEmpty)
        XCTAssertNil(view.mediaState.mathPreviewHost?.superview)
        XCTAssertEqual(view.serialize(), body)
    }

    func testCollapsingWithKeyboardFocusAndLeavingTheBlockRestoreTheManuscript() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true)
        defer { h.close() }
        let body = "$$y=ax$$\nAfter"
        h.fixture.session.updateSelectedDocumentBody(body)
        let view = try await h.editor()
        h.window.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: 3, length: 0))
        let graph = try await waitForGraph(in: view)
        graph.toggle()
        await h.layout()
        let slider = try XCTUnwrap(h.element("purlory.math.graph.slider.a") as? GraphControl.View)
        graph.focusControl(after: slider)
        XCTAssertTrue(view.ownsMathFocus)
        XCTAssertFalse(h.window.firstResponder === view)
        graph.toggle()
        await h.layout()
        XCTAssertFalse(graph.isExpanded)
        XCTAssertTrue(h.window.firstResponder === view)
        XCTAssertNotNil(graph.program)
        graph.toggle()
        graph.focusControl()
        await h.layout()
        XCTAssertTrue(view.ownsMathFocus)
        XCTAssertFalse(h.window.firstResponder === view)
        let prose = (view.string as NSString).range(of: "After")
        view.setSelectedRange(prose)
        view.refreshRenderedBlocks()
        await h.layout()
        XCTAssertNil(graph.program)
        XCTAssertFalse(slider.accessibilityPerformIncrement())
        XCTAssertTrue(h.window.firstResponder === view)
        XCTAssertEqual(view.selectedRange(), prose)
        XCTAssertEqual(view.serialize(), body)
    }

    func testPointerDragAndAccessibleControlsKeepSelection() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true)
        defer { h.close() }
        let body = "$$\nf(x)=x^3-3ax\ng(x)=3x^2-3a\n$$\nAfter"
        h.fixture.session.updateSelectedDocumentBody(body)
        let view = try await h.editor()
        h.window.makeFirstResponder(view)
        let selection = (view.string as NSString).range(of: "3ax")
        view.setSelectedRange(selection)
        let graph = try await waitForGraph(in: view)
        graph.toggle()
        await h.layout()
        func control(_ name: String) throws -> GraphControl.View {
            try XCTUnwrap(h.element("purlory.math.graph." + name) as? GraphControl.View)
        }
        let slider = try control("slider.a")
        let axes = try control("axes")
        func assertAxes(_ expected: String) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while graph.scene?.xSpan != graph.xSpan || graph.scene?.ySpan != graph.ySpan {
                guard ContinuousClock.now < deadline else { return XCTFail("Viewport did not settle") }
                try await Task.sleep(for: .milliseconds(20))
            }
            await h.layout()
            XCTAssertEqual(try control("axes").accessibilityValue() as? String, expected)
        }
        XCTAssertTrue(try control("zoomIn").accessibilityPerformPress())
        try await assertAxes("x -4 … 4, y -4 … 4")
        XCTAssertTrue(try control("fit").accessibilityPerformPress())
        try await assertAxes("x -5 … 5, y -5 … 5")
        XCTAssertEqual(slider.accessibilityRole(), .slider)
        XCTAssertEqual(h.elements().filter { $0.accessibilityIdentifier() == "purlory.math.graph.slider.a" }.count, 1)
        for index in 0 ... 1 {
            let legend = try XCTUnwrap(h.element("purlory.math.graph.legend.\(index)"))
            XCTAssertTrue(legend.accessibilityLabel()?.contains(index == 0 ? "실선" : "파선") == true)
        }
        func drag(_ control: NSControl, count: Int) throws {
            func event(_ type: NSEvent.EventType, _ x: Double) throws -> NSEvent {
                let point = control.convert(NSPoint(x: x * control.bounds.width, y: control.bounds.midY), to: nil)
                return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 1,
                                                        windowNumber: h.window.windowNumber, context: nil,
                                                        eventNumber: 1, clickCount: 1, pressure: 1))
            }
            control.mouseDown(with: try event(.leftMouseDown, 0.1))
            for index in 1 ... count {
                control.mouseDragged(with: try event(.leftMouseDragged, 0.1 + Double(index) / Double(count) * 0.7))
            }
            control.mouseUp(with: try event(.leftMouseUp, 0.8))
        }
        let field = try XCTUnwrap(h.element("purlory.math.graph.value.a") as? NSTextField)
        let point = field.convert(NSPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil)
        func click(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 1,
                                             windowNumber: h.window.windowNumber, context: nil,
                                             eventNumber: 2, clickCount: 1, pressure: 1))
        }
        NSApp.postEvent(try click(.leftMouseUp), atStart: true)
        field.mouseDown(with: try click(.leftMouseDown))
        _ = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true)
        // A click in a numeric control must not trim a subsequent programmatic
        // selection of a complete line, including the math opening delimiter.
        view.setSelectedRange(NSRange(location: 0, length: 3))
        XCTAssertEqual(view.selectedRange(), NSRange(location: 0, length: 3))
        view.setSelectedRange(selection)
        XCTAssertTrue(field.refusesFirstResponder)
        XCTAssertNil(field.currentEditor())
        XCTAssertTrue(h.window.firstResponder === view)
        try drag(slider, count: 100)
        XCTAssertGreaterThan(try XCTUnwrap(graph.values["a"]), 2)
        try drag(axes, count: 2)
        XCTAssertNotEqual(graph.xSpan, .standard)
        XCTAssertTrue(try control("fit").accessibilityPerformPress())
        XCTAssertEqual(graph.xSpan, .standard)
        XCTAssertTrue(try control("reset").accessibilityPerformPress())
        XCTAssertEqual(graph.values["a"], 1)
        XCTAssertEqual(view.selectedRange(), selection)
        XCTAssertTrue(h.window.firstResponder === view)
        XCTAssertEqual(view.serialize(), body)
    }
}

extension MathGraphPreviewIntegrationTests {
    func testEditorExposesGraphToAccessibilityOnlyWhilePreviewIsAttached() async throws {
        let h = try await SourceNavigationHarness(short: true)
        defer { h.close() }
        h.fixture.session.updateSelectedDocumentBody("$$y=a\\sin(bx)$$\nAfter")
        let view = try await h.editor()
        h.window.makeFirstResponder(view)
        let end = NSRange(location: view.string.utf16.count, length: 0)
        view.setSelectedRange(end)
        view.setSelectedRange(NSRange(location: 2, length: 0))
        let graph = view.mediaState.graphSession
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while graph.program == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        await h.layout()
        XCTAssertNotNil(graph.program)
        func graphIDs() -> [String] {
            func visit(_ node: Any) -> [String] {
                guard let element = node as? NSAccessibilityProtocol else { return [] }
                let children = (element.accessibilityChildren() ?? []).flatMap(visit)
                guard let id = element.accessibilityIdentifier(), id.hasPrefix("purlory.math.graph.") else {
                    return children
                }
                return [id] + children
            }
            return (view.accessibilityChildren() ?? []).flatMap(visit)
        }
        XCTAssertTrue(graphIDs().contains("purlory.math.graph.toggle"))
        graph.toggle()
        await h.layout()
        let ids = graphIDs()
        for name in ["toggle", "equation", "legend.0", "axes", "slider.a", "slider.b", "value.a", "value.b"] {
            XCTAssertEqual(ids.filter { $0 == "purlory.math.graph." + name }.count, 1, name)
        }
        let host = try XCTUnwrap(view.mediaState.mathPreviewHost)
        let roles = [
            "equation": NSAccessibility.Role.image,
            "legend.0": .staticText,
            "slider.a": .slider,
            "value.a": .textField,
            "toggle": .button
        ]
        let controls = (host.accessibilityChildren() ?? []).compactMap { $0 as? NSView }
        for (name, expected) in roles {
            let control = try XCTUnwrap(controls.first { $0.accessibilityIdentifier() == "purlory.math.graph." + name })
            XCTAssertEqual(control.accessibilityRole(), expected, name)
        }

        // Querying a SwiftUI descendant's identifier while AppKit is already responding
        // to AXChildren can make the entire request fail for an external client.
        final class Probe: NSView {
            var reads = 0
            override func accessibilityIdentifier() -> String {
                reads += 1
                return super.accessibilityIdentifier()
            }
        }
        let probe = Probe()
        host.addSubview(probe)
        probe.reads = 0
        _ = host.accessibilityChildren()
        _ = host.accessibilityChildrenInNavigationOrder()
        XCTAssertEqual(probe.reads, 0)
        probe.removeFromSuperview()
        graph.toggle()
        await h.layout()
        XCTAssertFalse(graphIDs().contains("purlory.math.graph.slider.a"))
        XCTAssertTrue(graphIDs().contains("purlory.math.graph.toggle"))
        view.setSelectedRange(end)
        await h.layout()
        XCTAssertTrue(graphIDs().isEmpty)
    }
}

extension MathGraphPreviewIntegrationTests {
    func testGraphNavigationOrderSurvivesParameterScrolling() async throws {
        let h = try await SourceNavigationHarness(short: true)
        defer { h.close() }
        h.fixture.session.updateSelectedDocumentBody("$$y=z+a+b+c+d+g$$\nAfter")
        let view = try await h.editor()
        h.window.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: 2, length: 0))
        let graph = try await waitForGraph(in: view)
        graph.toggle()
        await h.layout()
        let host = try XCTUnwrap(view.mediaState.mathPreviewHost)
        func elements() -> [NSView] {
            (host.accessibilityChildrenInNavigationOrder() ?? []).compactMap { $0 as? NSView }
        }
        let first = elements()
        let last = try XCTUnwrap(first.first { $0.accessibilityIdentifier() == "purlory.math.graph.value.g" })
        let start = last.convert(last.bounds, to: host).midY
        last.scrollToVisible(last.bounds)
        await h.layout()
        XCTAssertLessThan(last.convert(last.bounds, to: host).midY, start)
        XCTAssertEqual(elements().map { $0.accessibilityIdentifier() }, first.map { $0.accessibilityIdentifier() })
    }
}
