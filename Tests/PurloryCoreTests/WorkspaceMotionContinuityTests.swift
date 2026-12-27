import AppKit
@testable import PurloryCore
@testable import PurloryWorkspaceUI
import XCTest

@MainActor final class WorkspaceMotionContinuityTests: XCTestCase {
    func testCollapsedPouchTracksEachPointerMoveAtItsGrabOffset() async throws {
        for reduced in [false, true] {
            let h = try await FramedWorkspaceHarness(reduceMotion: true)
            defer { h.close() }
            h.window.makeKeyAndOrderFront(nil)
            let pouch = try XCTUnwrap(h.requests.pouch)
            pouch.collapse()
            pouch.reduceMotion = reduced
            let panel = try XCTUnwrap(pouch.panel)
            let screen = try XCTUnwrap(h.window.screen ?? NSScreen.main).visibleFrame
            let start = CGPoint(x: panel.frame.minX + 8, y: panel.frame.minY + 11)
            pouch.beginDrag(at: start)
            for delta in [CGFloat(0), CGFloat(37)] {
                let pointer = CGPoint(x: screen.midX.rounded() + delta, y: screen.midY.rounded() - delta)
                pouch.updateDrag(to: pointer)
                XCTAssertEqual(panel.frame.minX, pointer.x - 8, accuracy: 0.1)
                XCTAssertEqual(panel.frame.minY, pointer.y - 11, accuracy: 0.1)
            }
            _ = pouch.endDrag(at: CGPoint(x: screen.midX.rounded() + 37, y: screen.midY.rounded() - 37))
        }
    }

    func testNativeChromeButtonShowsPressBeforeActionAndClearsOnCancel() {
        let button = WorkspaceHTMLButton(frame: CGRect(x: 0, y: 0, width: 28, height: 28))
        button.refresh()
        let resting = button.layer?.backgroundColor
        button.highlight(true)
        XCTAssertNotEqual(button.layer?.backgroundColor, resting)
        button.highlight(false)
        XCTAssertEqual(button.layer?.backgroundColor, resting)
    }

    func testDragPillTracksTheNextEventWithoutSpringLag() async throws {
        let h = try await FramedWorkspaceHarness(width: 1440, reduceMotion: false)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)
        let model = try XCTUnwrap(h.requests.spatialWorkspace), canvas = try XCTUnwrap(model.canvas)
        let id = try XCTUnwrap(h.fixture.session.selectedDocumentID)
        let rect = try XCTUnwrap(canvas.hosts[.document(id)]?.frame)
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
        canvas.beginPanelDrag(.document(id), event: try event(.leftMouseDown, in: canvas,
                                                              at: CGPoint(x: rect.midX, y: rect.minY + 16)))
        canvas.continuePanelDrag(try event(.leftMouseDragged, in: canvas,
                                           at: CGPoint(x: rect.midX, y: rect.minY + 100)))
        let pill = try XCTUnwrap(NSApp.windows.compactMap { $0 as? NSPanel }.first {
            !existing.contains(ObjectIdentifier($0)) && $0.contentView is NSVisualEffectView
        })
        let next = CGPoint(x: rect.midX + 100, y: rect.minY + 140)
        canvas.continuePanelDrag(try event(.leftMouseDragged, in: canvas, at: next))
        let pointer = h.window.convertPoint(toScreen: canvas.convert(next, to: nil))
        XCTAssertEqual(pill.frame.minX, pointer.x + 12, accuracy: 0.1)
        XCTAssertEqual(pill.frame.minY, pointer.y - 18, accuracy: 0.1)
        canvas.cancelInteraction()
    }

    func testGrabbingReflowKeepsVisibleFramesAndClickReleaseResumesLayout() async throws {
        let h = try await FramedWorkspaceHarness(width: 1440, reduceMotion: false)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)
        let model = try XCTUnwrap(h.requests.spatialWorkspace), canvas = try XCTUnwrap(model.canvas)
        let id = try XCTUnwrap(h.fixture.session.selectedDocumentID)
        let editor = try await h.editor()
        var time = 0.0
        canvas.frameAnimationTime = { time }
        model.toggle(.characters)
        await h.layout()
        let host = try XCTUnwrap(canvas.hosts[.document(id)])
        let destination = try XCTUnwrap(canvas.geometry.tiles[.document(id)])
        time = 0.04
        canvas.stepFrames()
        let visible = host.frame
        XCTAssertNotEqual(visible, destination)
        let point = CGPoint(x: visible.minX + 40, y: visible.minY + 16)
        canvas.beginPanelDrag(.document(id), event: try event(.leftMouseDown, in: canvas, at: point))
        await h.layout()
        XCTAssertEqual(host.frame, visible, "Pointer-down must freeze the visible frame, not finish the reflow")
        XCTAssertEqual(model.baseDragGeometry?.tiles[.document(id)], visible)
        let column = try XCTUnwrap(model.layout.columns.firstIndex { $0.slots.contains { $0.tile == .document(id) } })
        XCTAssertEqual(model.baseDragGeometry?.columns[column], visible,
                       "Column drop boundaries must follow the same visible frame as their tile")
        canvas.finishPanelDrag(try event(.leftMouseUp, in: canvas, at: point))
        time = 1
        canvas.stepFrames()
        await h.layout()
        XCTAssertEqual(host.frame, destination)
        let retained = try await h.editor()
        XCTAssertTrue(retained === editor)
    }

    func testReversingReflowCarriesItsVisibleVelocity() async throws {
        let h = try await FramedWorkspaceHarness(width: 1440, reduceMotion: false)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)
        let model = try XCTUnwrap(h.requests.spatialWorkspace), canvas = try XCTUnwrap(model.canvas)
        let id = try XCTUnwrap(h.fixture.session.selectedDocumentID)
        let host = try XCTUnwrap(canvas.hosts[.document(id)])
        let original = host.frame
        var time = 0.0
        canvas.frameAnimationTime = { time }
        model.toggle(.characters)
        await h.layout()
        time = 0.04
        canvas.stepFrames()
        let previousWidth = host.frame.width
        time = 0.05
        canvas.stepFrames()
        let reversing = host.frame
        XCTAssertLessThan(reversing.width, previousWidth)
        model.toggle(.characters)
        await h.layout()
        XCTAssertEqual(host.frame, reversing)
        time = 0.051
        canvas.stepFrames()
        XCTAssertLessThan(host.frame.width, reversing.width,
                          "Retargeting must carry the current velocity before gently reversing")
        time = 1
        canvas.stepFrames()
        XCTAssertEqual(host.frame, original)
    }

    func testSidebarCollapseGlidesSmoothlyAcrossMiniRailViewportSteps() async throws {
        let h = try await FramedWorkspaceHarness(width: 1440, reduceMotion: false, mode: .fiction)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)
        let model = try XCTUnwrap(h.requests.spatialWorkspace)
        let canvas = try XCTUnwrap(model.canvas)
        let id = try XCTUnwrap(h.fixture.session.selectedDocumentID)
        let editor = try await h.editor()
        let docHost = try XCTUnwrap(canvas.hosts[.document(id)])
        let navHost = try XCTUnwrap(canvas.hosts[.navigator])
        let expandedNavWidth = navHost.frame.width
        let expandedDocMinX = docHost.frame.minX
        XCTAssertGreaterThan(expandedNavWidth, 200)
        XCTAssertGreaterThan(expandedDocMinX, 200)

        var time = 0.0
        canvas.frameAnimationTime = { time }
        model.toggle(.navigator)
        await h.layout()

        // Mid-flight at 60ms: sidebar narrows smoothly, paper glides smoothly, and editor defers text re-wrap.
        time = 0.06
        canvas.stepFrames()
        let midNavWidth = navHost.frame.width
        let midDocMinX = docHost.frame.minX
        XCTAssertTrue(
            editor.isLiveReflowAnimating,
            "Editor must defer 230k-char line re-wrapping while reflow animates"
        )
        XCTAssertFalse(navHost.isHidden, "Sidebar must glide closed over 240ms instead of vanishing on frame 1")
        XCTAssertGreaterThan(midNavWidth, 0.5)
        XCTAssertLessThan(midNavWidth, expandedNavWidth)
        XCTAssertGreaterThan(midDocMinX, WorkspaceMiniRailView.totalReserve + 1)
        XCTAssertLessThan(midDocMinX, expandedDocMinX)

        // Simulate viewport step mid-animation: must NOT abort the transition.
        canvas.viewport = CGSize(width: canvas.viewport.width - 24, height: canvas.viewport.height)
        canvas.layoutTiles()
        XCTAssertFalse(navHost.isHidden, "Viewport step must not kill in-flight sidebar collapse")
        XCTAssertGreaterThan(docHost.frame.minX, WorkspaceMiniRailView.totalReserve + 1,
                             "Viewport step must not snap paper sheet to destination")

        // After Stitch 260ms sidebar translate duration: sidebar hidden, mini-rail at 56pt reserve, reflow flag
        // cleared.
        time = 0.30
        canvas.stepFrames()
        XCTAssertTrue(navHost.isHidden)
        XCTAssertFalse(editor.isLiveReflowAnimating, "Editor must commit final text container width once glide settles")
        XCTAssertEqual(docHost.frame, canvas.geometry.tiles[.document(id)])
        XCTAssertEqual(docHost.frame.minX, WorkspaceMiniRailView.totalReserve, accuracy: 0.5)
    }

    func testEnablingReducedMotionFinishesAnActiveReflow() async throws {
        let h = try await FramedWorkspaceHarness(width: 1440, reduceMotion: false)
        defer { h.close() }
        let model = try XCTUnwrap(h.requests.spatialWorkspace), canvas = try XCTUnwrap(model.canvas)
        let id = try XCTUnwrap(h.fixture.session.selectedDocumentID)
        var time = 0.0
        canvas.frameAnimationTime = { time }
        model.toggle(.characters)
        await h.layout()
        time = 0.04
        canvas.stepFrames()
        canvas.reduceMotion = true
        canvas.stepFrames()
        XCTAssertEqual(canvas.hosts[.document(id)]?.frame, canvas.geometry.tiles[.document(id)])
    }

    func testReflowPreservesTheLiveManuscriptViewport() async throws {
        let h = try await FramedWorkspaceHarness(width: 1440, reduceMotion: false)
        defer { h.close() }
        h.fixture.session.updateSelectedDocumentBody(String(repeating: "A short manuscript paragraph.\n", count: 120))
        h.window.makeKeyAndOrderFront(nil)
        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        await h.layout()
        let scroll = try XCTUnwrap(editor.enclosingScrollView)
        scroll.contentView.scroll(to: CGPoint(x: 0, y: 180))
        let model = try XCTUnwrap(h.requests.spatialWorkspace), canvas = try XCTUnwrap(model.canvas)
        var time = 0.0
        canvas.frameAnimationTime = { time }
        model.toggle(.characters)
        await h.layout()
        time = 0.04
        canvas.stepFrames()
        await h.layout()
        XCTAssertEqual(scroll.contentView.bounds.minY, 180, accuracy: 0.1)
        scroll.contentView.scroll(to: CGPoint(x: 0, y: 260))
        time = 0.08
        canvas.stepFrames()
        await h.layout()
        XCTAssertEqual(scroll.contentView.bounds.minY, 260, accuracy: 0.1,
                       "Reflow must preserve a reader's newer scroll input, not a stale starting offset")
        time = 1
        canvas.stepFrames()
        await h.layout()
        XCTAssertEqual(scroll.contentView.bounds.minY, 260, accuracy: 0.1)
    }

    func testOldSnapshotCompletionCannotBrightenANewerDrag() async throws {
        let h = try await FramedWorkspaceHarness(width: 1440, reduceMotion: false)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)
        let model = try XCTUnwrap(h.requests.spatialWorkspace), canvas = try XCTUnwrap(model.canvas)
        let id = try XCTUnwrap(h.fixture.session.selectedDocumentID)
        let host = try XCTUnwrap(canvas.hosts[.document(id)])
        func beginDrag() throws -> CGPoint {
            let frame = host.frame
            let start = CGPoint(x: frame.midX, y: frame.minY + 16)
            let end = CGPoint(x: frame.midX, y: frame.midY)
            canvas.beginPanelDrag(.document(id), event: try event(.leftMouseDown, in: canvas, at: start))
            canvas.continuePanelDrag(try event(.leftMouseDragged, in: canvas, at: end))
            XCTAssertTrue(model.isDragging)
            XCTAssertFalse(model.isTabDrop)
            return end
        }
        let firstEnd = try beginDrag()
        canvas.finishPanelDrag(try event(.leftMouseUp, in: canvas, at: firstEnd))
        await h.layout()
        _ = try beginDrag()
        XCTAssertEqual(host.alphaValue, 0.35, accuracy: 0.01)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(model.isDragging)
        XCTAssertEqual(host.alphaValue, 0.35, accuracy: 0.01,
                       "Canceled snapshot completion must not overwrite the next gesture's appearance")
        canvas.cancelInteraction()
        XCTAssertEqual(host.alphaValue, 1)
    }

    func testParagraphTargetingDoesNotChangeRichTextOrLayout() async throws {
        let h = try await FramedWorkspaceHarness(width: 1440, reduceMotion: false)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)
        let a = try XCTUnwrap(h.fixture.session.selectedDocumentID)
        h.fixture.session.updateSelectedDocumentBody("First\n**이동🙂** $x$\nLast\n")
        let b = try XCTUnwrap(h.fixture.session.createDocument(title: "Target"))
        h.fixture.session.updateSelectedDocumentBody("> Target\nAnother paragraph\n")
        let model = try XCTUnwrap(h.requests.spatialWorkspace)
        var split = model.layout
        split.move(.document(b), to: .after(.document(a)))
        model.setLayout(split)
        await h.layout()
        let project = try XCTUnwrap(h.fixture.session.activeProject?.id)
        let source = try XCTUnwrap(h.requests.editor(for: .init(projectID: project, documentID: a)))
        let target = try XCTUnwrap(h.requests.editor(for: .init(projectID: project, documentID: b)))
        let interaction = try XCTUnwrap(source.workspaceInteraction as? WorkspaceEditorInteraction)
        let targetInteraction = try XCTUnwrap(target.workspaceInteraction as? WorkspaceEditorInteraction)
        let original = NSAttributedString(attributedString: try XCTUnwrap(target.textStorage))
        let rect = try XCTUnwrap(targetInteraction.paragraphRect(at: 0))
        let offset = (source.string as NSString).range(of: "이동🙂").location
        let grip = try XCTUnwrap(interaction.paragraphGrip(at: offset))
        XCTAssertTrue(interaction.mouseDown(try event(.leftMouseDown, in: source,
                                                      at: CGPoint(x: grip.midX, y: grip.midY), modifiers: [.option])))
        for y in [rect.minY + 1, rect.maxY - 1] {
            XCTAssertTrue(interaction.mouseDragged(try event(.leftMouseDragged, in: target,
                                                             at: CGPoint(x: rect.midX, y: y), modifiers: [.option])))
            try await Task.sleep(for: .milliseconds(60))
            XCTAssertTrue(try XCTUnwrap(target.textStorage).isEqual(to: original),
                          "Insertion feedback must not rewrite manuscript paragraph attributes")
            XCTAssertEqual(targetInteraction.paragraphRect(at: 0), rect)
        }
        interaction.detach()
        XCTAssertTrue(try XCTUnwrap(target.textStorage).isEqual(to: original))
        XCTAssertEqual(h.fixture.session.document(b)?.body, "> Target\nAnother paragraph\n")
    }

    private func event(_ type: NSEvent.EventType, in view: NSView, at point: CGPoint,
                       modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil),
                                         modifierFlags: modifiers, timestamp: 1,
                                         windowNumber: try XCTUnwrap(view.window).windowNumber,
                                         context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    }
}
