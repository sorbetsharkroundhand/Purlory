import AppKit
@testable import PurloryCore
@testable import PurloryIntelligence
@testable import PurloryWorkspaceUI
import XCTest

@MainActor final class SpatialManilaTests: XCTestCase {
    func testAnnotationDisplaysPaperAndScrollMarkersWithoutChangingSource() async throws {
        let h = try await FramedWorkspaceHarness(width: 1280, reduceMotion: true)
        defer { h.close() }
        let session = h.fixture.session
        let identity = try XCTUnwrap(session.runtimeIdentity)
        let editor = try XCTUnwrap(h.requests.editor(for: identity.key))
        let source = try XCTUnwrap(session.selectedDocument?.body)
        let range = (source as NSString).range(of: "original")
        let note = WriterAnnotation(id: UUID(), quote: "original", body: "메모", location: range.location,
                                    length: range.length, line: 1, detached: false)
        try session.saveAnnotation(note, replacing: nil, identity: identity)
        await h.layout()
        XCTAssertEqual(session.selectedDocument?.body, source)
        XCTAssertNotNil(find("purlory.annotation.dot", in: editor))
        let scroll = try XCTUnwrap(editor.enclosingScrollView)
        XCTAssertNotNil(find("purlory.annotation.pip", in: scroll))
        XCTAssertThrowsError(try session.saveAnnotation(note, replacing: nil, identity: identity))
    }

    func testFontChangesWaitUntilHangulIsCommitted() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true)
        defer { h.close() }
        let editor = try await h.editor()
        let initial = editor.baseFontSize
        editor.setMarkedText("ㅎ", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        for size in [18.0, 19.0, 20.0] {
            h.completion.settings.editorFontSize = size
            await h.layout()
            XCTAssertTrue(editor.hasMarkedText())
            XCTAssertEqual(editor.baseFontSize, initial)
        }
        editor.unmarkText()
        await h.layout()
        XCTAssertEqual(editor.baseFontSize, 20)
    }

    func testViewPositionsPersistSeparatelyInSameDocument() async throws {
        let h = try await FramedWorkspaceHarness(width: 1280, reduceMotion: true)
        defer { h.close() }
        let key = try XCTUnwrap(h.fixture.session.runtimeIdentity?.key)
        let model = try XCTUnwrap(h.requests.spatialWorkspace)
        model.openBeside(key.documentID)
        await h.layout()
        let views = h.requests.peers(for: key).compactMap { $0.delegate as? PurloryBlockEditor.Coordinator }
        XCTAssertEqual(views.count, 2)
        let store = WritingPositionStore(defaults: h.fixture.defaults)
        for (index, view) in views.enumerated() {
            view.recordPosition((index + 1, 0, "", "", false), for: .project(key), in: store)
        }
        store.persistNow()
        let reopened = WritingPositionStore(defaults: h.fixture.defaults)
        for (index, view) in views.enumerated() {
            XCTAssertEqual(view.restorePosition(for: .project(key), body: "original project",
                                                in: reopened)?.location, index + 1)
        }
    }

    func testReturnToWritingRestoresTheCapturedOccurrenceOnly() async throws {
        let h = try await FramedWorkspaceHarness(width: 1280, reduceMotion: true)
        defer { h.close() }
        let session = h.fixture.session
        let key = try XCTUnwrap(session.runtimeIdentity?.key)
        let model = try XCTUnwrap(h.requests.spatialWorkspace)
        let first = try await h.editor()
        model.openBeside(key.documentID)
        await h.layout()
        let mirror = try XCTUnwrap(h.requests.peers(for: key).first { $0 !== first })
        h.window.makeFirstResponder(mirror)
        await h.layout()
        let origin = try XCTUnwrap(model.activeView)
        XCTAssertNotNil(origin.viewID)
        let selected = NSRange(location: 2, length: 3)
        mirror.setSelectedRange(selected)
        h.requests.sourceReturnPoint = try XCTUnwrap(h.requests.captureSourcePosition(in: session))
        mirror.setSelectedRange(NSRange(location: 8, length: 0))
        h.window.makeFirstResponder(first)
        let untouched = NSRange(location: 4, length: 1)
        first.setSelectedRange(untouched)
        await h.layout()
        XCTAssertEqual(model.activeView, .document(key.documentID))
        XCTAssertTrue(h.requests.returnToWriting(in: session))
        await h.layout()
        XCTAssertEqual(model.activeView, origin)
        XCTAssertTrue(h.window.firstResponder === mirror)
        XCTAssertEqual(mirror.selectedRange(), selected)
        XCTAssertEqual(first.selectedRange(), untouched)
        h.requests.sourceReturnPoint = try XCTUnwrap(h.requests.captureSourcePosition(in: session))
        XCTAssertTrue(model.close(origin))
        await h.layout()
        XCTAssertFalse(h.requests.returnToWriting(in: session))
        XCTAssertNil(h.requests.sourceReturnPoint)
        h.requests.sourceReturnPoint = try XCTUnwrap(h.requests.captureSourcePosition(in: session))
        first.setSelectedRange(NSRange(location: 0, length: 0))
        XCTAssertTrue(h.requests.returnToWriting(in: session))
        await h.layout()
        XCTAssertEqual(first.selectedRange(), untouched)
    }

    func testMarkedPeerBlocksEditsAndStaleBindingCannotOverwrite() async throws {
        let h = try await FramedWorkspaceHarness(width: 1280, reduceMotion: true)
        defer { h.close() }
        let session = h.fixture.session
        let key = try XCTUnwrap(session.runtimeIdentity?.key)
        let model = try XCTUnwrap(h.requests.spatialWorkspace)
        model.openBeside(key.documentID)
        await h.layout()
        let peers = h.requests.peers(for: key)
        guard peers.count == 2 else { return XCTFail("Expected two editors") }
        let first = peers[0], second = peers[1]
        h.window.makeFirstResponder(first)
        first.setMarkedText("ㅎ", selectedRange: NSRange(location: 1, length: 0),
                            replacementRange: NSRange(location: 0, length: 0))
        XCTAssertTrue(first.hasMarkedText())
        XCTAssertFalse(second.shouldChangeText(in: NSRange(location: 0, length: 0), replacementString: "X"))
        first.unmarkText()
        first.didChangeText()
        session.updateDocumentBody("다른 창에서 확정", for: key)
        second.didChangeText()
        XCTAssertEqual(session.document(key.documentID)?.body, "다른 창에서 확정")
    }

    func testUndoSurvivesClosingOriginView() async throws {
        let h = try await FramedWorkspaceHarness(width: 1280, reduceMotion: true)
        defer { h.close() }
        let session = h.fixture.session
        let key = try XCTUnwrap(session.runtimeIdentity?.key)
        let model = try XCTUnwrap(h.requests.spatialWorkspace)
        model.openBeside(key.documentID)
        await h.layout()
        let origin = try await h.editor()
        h.window.makeFirstResponder(origin)
        let tile = try XCTUnwrap(model.activeView)
        let initial = origin.string
        origin.insertText("두 창", replacementRange: NSRange(location: 0, length: 0))
        await h.layout()
        XCTAssertTrue(model.close(tile))
        await h.layout()
        let remaining = try await h.editor()
        XCTAssertFalse(remaining === origin)
        XCTAssertEqual(remaining.string, "두 창" + initial)
        remaining.undoManager?.undo()
        await h.layout()
        XCTAssertEqual(remaining.string, initial)
        XCTAssertEqual(session.document(key.documentID)?.body, initial)
    }

    func testDeletedSelectionLeavesAccessibleWriterNoteInMargin() async throws {
        let h = try await FramedWorkspaceHarness(width: 1280, reduceMotion: true)
        defer { h.close() }
        let session = h.fixture.session
        let identity = try XCTUnwrap(session.runtimeIdentity)
        let note = WriterAnnotation(id: UUID(), quote: "original", body: "메모", location: 0,
                                    length: 8, line: 1, detached: false)
        try session.saveAnnotation(note, replacing: nil, identity: identity)
        session.updateSelectedDocumentBody("New")
        let model = try XCTUnwrap(h.requests.spatialWorkspace)
        model.toggle(.margin)
        await h.layout()
        let name = AnnotationStore.key(identity.key.documentID)
        XCTAssertTrue(try XCTUnwrap(AnnotationStore.read(session.activeProject?.userData[name],
                                                         for: identity.key.documentID).notes.first).detached)
        XCTAssertNotNil(h.element("purlory.living-margin"))
        let toggle = try XCTUnwrap(h.element("purlory.annotation.detached") as? NSButton)
        XCTAssertTrue(toggle.refusesFirstResponder)
        toggle.performClick(nil)
        await h.layout()
        XCTAssertTrue(toggle.accessibilityLabel()?.contains("접기") == true)
    }

    func testWorkspaceResyncRetainsMarkdownMode() async throws {
        let h = try await FramedWorkspaceHarness(width: 1280, reduceMotion: true)
        defer { h.close() }
        let editor = try await h.editor()
        let coordinator = try XCTUnwrap(editor.delegate as? PurloryBlockEditor.Coordinator)
        editor.load(markdown: "**one**", sourceMode: true)
        coordinator.resync(DocumentSource("**two**"), editor: editor)
        XCTAssertTrue(editor.isSourceMode)
        XCTAssertEqual(editor.string, "**two**")
    }

    func testTwoEditorsShareCommittedTextAndUndo() async throws {
        let h = try await FramedWorkspaceHarness(width: 1280, reduceMotion: true)
        defer { h.close() }
        let key = try XCTUnwrap(h.fixture.session.runtimeIdentity?.key)
        let model = try XCTUnwrap(h.requests.spatialWorkspace)
        model.openBeside(key.documentID)
        await h.layout()
        let peers = h.requests.peers(for: key)
        XCTAssertEqual(peers.count, 2)
        guard peers.count == 2 else { return }
        let first = peers[0], second = peers[1]
        let original = first.string
        XCTAssertTrue(first.undoManager === second.undoManager)
        h.window.makeFirstResponder(first)
        XCTAssertFalse(first.allowsUndo)
        first.insertText("한글", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertEqual(second.string, "한글" + original)
        await h.layout()
        h.window.makeFirstResponder(second)
        XCTAssertFalse(second.allowsUndo)
        second.undoManager?.undo()
        await h.layout()
        XCTAssertEqual(second.string, original)
        XCTAssertEqual(first.string, original)
        first.undoManager?.redo()
        await h.layout()
        XCTAssertEqual(second.string, "한글" + original)
        XCTAssertEqual(first.string, second.string)
    }

    func testTabPressThroughWindowSplitsDocumentWithoutMovingWindow() async throws {
        let h = try await FramedWorkspaceHarness(width: 1200, reduceMotion: true)
        defer { h.close() }
        let a = try XCTUnwrap(h.fixture.session.selectedDocumentID)
        let b = try XCTUnwrap(h.fixture.session.createDocument(title: "Second"))
        await h.layout()
        let model = try XCTUnwrap(h.requests.spatialWorkspace)
        let canvas = try XCTUnwrap(model.canvas)
        let host = try XCTUnwrap(canvas.hosts[.document(b)])
        let tab = try XCTUnwrap(find("purlory.binder.tab.\(b.rawValue.uuidString)", in: host))
        let start = tab.convert(CGPoint(x: tab.bounds.midX, y: tab.bounds.midY), to: nil)
        let parent = try XCTUnwrap(h.host.superview)
        let hit = try XCTUnwrap(h.host.hitTest(parent.convert(start, from: nil)))
        XCTAssertTrue(hit === tab, "Header intercepted by \(hit)")
        let initial = h.window.frame
        XCTAssertFalse(h.window.isMovable)
        let end = host.convert(CGPoint(x: host.bounds.maxX - 50, y: host.bounds.midY), to: nil)
        func event(_ type: NSEvent.EventType, _ p: CGPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: p, modifierFlags: [],
                                             timestamp: 1, windowNumber: h.window.windowNumber, context: nil,
                                             eventNumber: 1, clickCount: 1, pressure: 1))
        }
        hit.mouseDown(with: try event(.leftMouseDown, start))
        XCTAssertFalse(h.window.isMovable, "The transparent macOS title bar must not claim the drag")
        hit.mouseDragged(with: try event(.leftMouseDragged, end))
        hit.mouseUp(with: try event(.leftMouseUp, end))
        await h.layout()
        XCTAssertNil(h.window.lastDragEvent)
        XCTAssertEqual(h.window.frame, initial)
        XCTAssertFalse(h.window.isMovable)
        XCTAssertEqual(model.layout.slot(containing: .document(a))?.tabs, [a])
        XCTAssertEqual(model.layout.slot(containing: .document(b))?.tabs, [b])
    }

    func testStitchDocumentHeaderAndMenuPersistAcrossTabChanges() async throws {
        let h = try await FramedWorkspaceHarness(width: 1280, reduceMotion: true, mode: .fiction)
        defer { h.close() }
        let model = try XCTUnwrap(h.requests.spatialWorkspace)
        XCTAssertEqual(model.layout.columns.first?.width, 254)
        XCTAssertEqual(h.completion.settings.editorFontSize, 17)
        for i in 1 ... 2 {
            if i == 2 { _ = h.fixture.session.createDocument(title: "Second") }
            await h.layout()
            let activeID = try XCTUnwrap(model.activeDocumentID)
            XCTAssertNotNil(h.element("purlory.document.title"))
            let host = try XCTUnwrap(model.canvas?.hosts[.document(activeID)])
            let tab = try XCTUnwrap(find("purlory.binder.tab.\(activeID.rawValue.uuidString)", in: host))
            let plus = try XCTUnwrap(find("purlory.binder.new", in: host))
            let point = plus.convert(CGPoint(x: plus.bounds.midX, y: plus.bounds.midY), to: h.host.superview)
            XCTAssertTrue(h.host.hitTest(point) === plus)
            XCTAssertEqual(tab.frame.height, SpatialManilaTabBarView.pillHeight, accuracy: 0.5)
            let editor = try await h.editor()
            XCTAssertEqual(editor.proseLayout, .manuscript)
            let paragraph = try XCTUnwrap(editor
                .styleAttributes(for: .p, checked: false)[.paragraphStyle] as? NSParagraphStyle)
            XCTAssertEqual(paragraph.firstLineHeadIndent, 0)
            XCTAssertEqual(paragraph.paragraphSpacing, 0)
        }
    }

    func testStitchMenuSeparatesTabsAndTitleEditsOnlyMetadata() async throws {
        let h = try await FramedWorkspaceHarness(width: 1280, reduceMotion: true)
        defer { h.close() }
        let session = h.fixture.session
        let first = try XCTUnwrap(session.selectedDocumentID)
        let second = try XCTUnwrap(session.createDocument(title: "Second"))
        session.updateSelectedDocumentBody("Body text")
        await h.layout()
        let model = try XCTUnwrap(h.requests.spatialWorkspace)
        let host = try XCTUnwrap(model.canvas?.hosts[.document(second)])
        let field = try XCTUnwrap(find("purlory.document.title", in: host) as? NSTextField)
        XCTAssertEqual(field.stringValue, "Second")
        field.selectText(nil)
        let fieldEditor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        fieldEditor.insertText("New title", replacementRange: NSRange(location: 0, length: 6))
        h.window.makeFirstResponder(nil)
        await h.layout()
        XCTAssertEqual(session.selectedDocument?.title, "New title")
        XCTAssertEqual(session.selectedDocument?.body, "Body text")
        model.openBeside(second)
        await h.layout()
        XCTAssertEqual(model.layout.tiles.compactMap(\.documentID), [second, second])
        let mirror = try XCTUnwrap(model.activeView)
        XCTAssertTrue(model.close(mirror))
        model.open(first)
        model.openBeside(second)
        await h.layout()
        let rightHost = try XCTUnwrap(model.canvas?.hosts[.document(second)])
        let splitToggle = try XCTUnwrap(find("purlory.sheet.split-toggle", in: rightHost))
        let closeSheet = try XCTUnwrap(find("purlory.sheet.close", in: rightHost))
        XCTAssertFalse(splitToggle.isHidden)
        XCTAssertFalse(closeSheet.isHidden)
        let leftHost = try XCTUnwrap(model.canvas?.hosts[.document(first)])
        XCTAssertTrue(find("purlory.sheet.split-toggle", in: leftHost)?.isHidden ?? true)
        XCTAssertTrue(find("purlory.sheet.close", in: leftHost)?.isHidden ?? true)
    }

    func testOpenBesideProvidesIndependentOccurrenceAndRestoresWindowPolicyOnDetach() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true)
        defer { h.close() }
        let first = try XCTUnwrap(h.fixture.session.selectedDocumentID)
        let second = try XCTUnwrap(h.fixture.session.createDocument(title: "Second"))
        await h.layout()
        let model = try XCTUnwrap(h.requests.spatialWorkspace)
        XCTAssertTrue(model.close(.document(first)))
        await h.layout()
        model.openBeside(second)
        XCTAssertEqual(model.layout.openDocuments, [second], "Do not silently choose another document")
        XCTAssertEqual(model.layout.tiles.compactMap(\.documentID), [second, second])
        XCTAssertTrue(model.close(try XCTUnwrap(model.activeView)))
        model.openBeside(first)
        XCTAssertEqual(model.layout.tiles.compactMap(\.documentID), [second, first])
        XCTAssertFalse(h.window.isMovable)
        h.window.contentView = nil
        XCTAssertTrue(h.window.isMovable)
    }

    func testSingleDocumentBreadcrumbProvidesNativeDragTarget() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true)
        defer { h.close() }
        let id = try XCTUnwrap(h.fixture.session.selectedDocumentID)
        let model = try XCTUnwrap(h.requests.spatialWorkspace)
        model.setLayout(SpatialWorkspaceLayout(documents: [id], selected: id, navigatorVisible: false))
        await h.layout()
        let host = try XCTUnwrap(model.canvas?.hosts[.document(id)])
        let button = try XCTUnwrap(find(
            "purlory.binder.tab.\(id.rawValue.uuidString)",
            in: host
        ) as? SpatialManilaTabButton)
        XCTAssertEqual(button.documentID, id)
        XCTAssertFalse(button.mouseDownCanMoveWindow)
        XCTAssertGreaterThan(button.bounds.width, 0)
        let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: h.host.superview)
        XCTAssertTrue(h.host.hitTest(point) === button)
    }

    func testTabSwitchRetainsEditorSelectionScrollAndUndo() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true)
        defer { h.close() }
        h.fixture.session
            .updateSelectedDocumentBody((0 ..< 100).map { "Paragraph \($0) keeps its writing position." }
                .joined(separator: "\n"))
        let first = try await h.editor()
        let a = try XCTUnwrap(h.fixture.session.selectedDocumentID)
        let manager = try XCTUnwrap(first.undoManager)
        manager.beginUndoGrouping()
        first.insertText("!", replacementRange: NSRange(location: 0, length: 0))
        manager.endUndoGrouping()
        first.setSelectedRange(NSRange(location: 1500, length: 4))
        first.enclosingScrollView?.contentView.scroll(to: CGPoint(x: 0, y: 200))
        let scroll = try XCTUnwrap(first.enclosingScrollView?.contentView.bounds.origin)
        let b = try XCTUnwrap(h.fixture.session.createDocument(title: "Second"))
        await h.layout()
        let second = try await h.editor()
        let model = try XCTUnwrap(h.requests.spatialWorkspace)
        let canvas = try XCTUnwrap(model.canvas)
        XCTAssertEqual(model.layout.columns.filter { $0.slots.contains { $0.tile.documentID != nil } }.count, 1)
        XCTAssertNotNil(canvas.hosts[.document(a)])
        XCTAssertTrue(canvas.hosts[.document(a)]?.isHidden == true)
        let frame = try XCTUnwrap(canvas.hosts[.document(b)]?.frame)
        model.open(a)
        await h.layout()
        let returned = try await h.editor()
        XCTAssertTrue(returned === first)
        XCTAssertTrue(returned.undoManager === manager)
        XCTAssertEqual(returned.selectedRange(), NSRange(location: 1500, length: 4))
        XCTAssertEqual(returned.enclosingScrollView?.contentView.bounds.origin.y ?? -1, scroll.y, accuracy: 0.5)
        XCTAssertEqual(canvas.hosts[.document(a)]?.frame, frame)
        model.open(b)
        await h.layout()
        let again = try await h.editor()
        XCTAssertTrue(again === second)
        XCTAssertTrue(model.close(.document(b)))
        await h.layout()
        XCTAssertEqual(h.fixture.session.selectedDocumentID, a)
        XCTAssertFalse(model.close(.document(a)))
        XCTAssertNotNil(model.toast)
    }

    func testTabControlsCreateSelectCloseAndQuietWithoutHidingActiveTab() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true)
        defer { h.close() }
        let model = try XCTUnwrap(h.requests.spatialWorkspace)
        let a = try XCTUnwrap(h.fixture.session.selectedDocumentID)
        let seed = try XCTUnwrap(h.fixture.session.createDocument(title: "Second"))
        await h.layout()
        let plus = try XCTUnwrap(h.element("purlory.binder.new") as? NSButton)
        plus.performClick(nil)
        await h.layout()
        let b = try XCTUnwrap(h.fixture.session.selectedDocumentID)
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(model.layout.slot(containing: .document(b))?.tabs, [a, seed, b])
        let activeHost = try XCTUnwrap(model.canvas?.hosts[.document(b)])
        let firstTab = try XCTUnwrap(find("purlory.binder.tab.\(a.rawValue.uuidString)", in: activeHost) as? NSButton)
        model.noteTyping(at: .zero)
        await h.layout()
        XCTAssertEqual(firstTab.alphaValue, 1, accuracy: 0.01)
        let activeTab = try XCTUnwrap(find("purlory.binder.tab.\(b.rawValue.uuidString)", in: activeHost) as? NSButton)
        XCTAssertEqual(activeTab.alphaValue, 1)
        firstTab.performClick(nil)
        await h.layout()
        XCTAssertEqual(h.fixture.session.selectedDocumentID, a)
        let current = try XCTUnwrap(model.canvas?.hosts[.document(a)])
        let close = try XCTUnwrap(find("purlory.binder.close.\(b.rawValue.uuidString)", in: current) as? NSButton)
        close.performClick(nil)
        await h.layout()
        XCTAssertEqual(model.layout.openDocuments, [a, seed])
        XCTAssertNotNil(h.fixture.session.document(b), "Closing a tab must not trash its manuscript")
    }

    func testTabDragReordersTearsOffAndMergesWithRetainedHosts() async throws {
        let h = try await FramedWorkspaceHarness(width: 1200, reduceMotion: true)
        defer { h.close() }
        let a = try XCTUnwrap(h.fixture.session.selectedDocumentID)
        let b = try XCTUnwrap(h.fixture.session.createDocument(title: "Second"))
        await h.layout()
        let c = try XCTUnwrap(h.fixture.session.createDocument(title: "Third"))
        await h.layout()
        let model = try XCTUnwrap(h.requests.spatialWorkspace), canvas = try XCTUnwrap(model.canvas)
        model.open(a)
        await h.layout()
        let original = try XCTUnwrap(canvas.hosts[.document(a)])
        func event(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil), modifierFlags: [],
                                             timestamp: 1, windowNumber: h.window.windowNumber, context: nil,
                                             eventNumber: 1, clickCount: 1, pressure: 1))
        }
        func drag(_ id: WritingDocumentID, from start: CGPoint, to end: CGPoint) throws {
            canvas.beginPanelDrag(.document(id), event: try event(.leftMouseDown, start))
            canvas.continuePanelDrag(try event(.leftMouseDragged, end))
            canvas.finishPanelDrag(try event(.leftMouseUp, end))
        }
        let rect = try XCTUnwrap(canvas.geometry.tiles[.document(a)])
        try drag(a, from: CGPoint(x: rect.minX + 30, y: rect.minY + 16),
                 to: CGPoint(x: rect.maxX - 70, y: rect.minY + 16))
        await h.layout()
        XCTAssertEqual(model.layout.slot(containing: .document(a))?.tabs, [b, c, a])
        XCTAssertEqual(model.layout.columns.count, 2, "Reordering must not create a split")
        try drag(a, from: CGPoint(x: rect.minX + 250, y: rect.minY + 16),
                 to: CGPoint(x: rect.maxX - 60, y: rect.midY))
        await h.layout()
        XCTAssertEqual(model.layout.columns.count, 3)
        XCTAssertEqual(model.layout.slot(containing: .document(a))?.tabs, [a])
        let destination = try XCTUnwrap(canvas.geometry
            .tiles[try XCTUnwrap(model.layout.slot(containing: .document(b))?.tile)])
        let source = try XCTUnwrap(canvas.geometry.tiles[.document(a)])
        try drag(a, from: CGPoint(x: source.minX + 30, y: source.minY + 16),
                 to: CGPoint(x: destination.minX + 20, y: destination.minY + 16))
        await h.layout()
        XCTAssertEqual(model.layout.columns.count, 2)
        XCTAssertEqual(model.layout.slot(containing: .document(a))?.tabs, [a, b, c])
        XCTAssertTrue(canvas.hosts[.document(a)] === original)
        XCTAssertEqual(Set(model.layout.openDocuments), [a, b, c])
    }

    func testFirstRevealOfHiddenTabKeepsTheBinderFrameWithMotionEnabled() async throws {
        let h = try await SourceNavigationHarness()
        defer { h.close() }
        let model = try XCTUnwrap(h.requests.spatialWorkspace), canvas = try XCTUnwrap(model.canvas)
        canvas.reduceMotion = false
        let a = try XCTUnwrap(h.fixture.session.selectedDocumentID)
        let b = try XCTUnwrap(model.layout.openDocuments.first { $0 != a })
        let frame = try XCTUnwrap(canvas.geometry.tiles[.document(a)])
        model.open(b)
        await h.layout()
        XCTAssertEqual(canvas.hosts[.document(b)]?.frame, frame,
                       "A tab switch must not animate a previously hidden editor from a zero-size frame")
    }

    func testNativeTabDragMergesOverInactiveLabelAfterSpatialPreview() async throws {
        let h = try await FramedWorkspaceHarness(width: 1400, reduceMotion: true)
        defer { h.close() }
        let a = try XCTUnwrap(h.fixture.session.selectedDocumentID)
        let b = try XCTUnwrap(h.fixture.session.createDocument(title: "Second"))
        await h.layout()
        let c = try XCTUnwrap(h.fixture.session.createDocument(title: "Third"))
        await h.layout()
        let model = try XCTUnwrap(h.requests.spatialWorkspace), canvas = try XCTUnwrap(model.canvas)
        var split = model.layout
        split.move(.document(c), to: .end)
        model.setLayout(split)
        model.open(a)
        await h.layout()
        let originalHost = try XCTUnwrap(canvas.hosts[.document(c)])
        func event(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil), modifierFlags: [],
                                             timestamp: 1, windowNumber: h.window.windowNumber, context: nil,
                                             eventNumber: 1, clickCount: 1, pressure: 1))
        }
        let source = try XCTUnwrap(find(
            "purlory.binder.tab.\(c.rawValue.uuidString)",
            in: originalHost
        ) as? SpatialManilaTabButton)
        source.mouseDown(with: try event(.leftMouseDown, canvas.convert(CGPoint(x: 35, y: 16), from: source)))
        let body = try XCTUnwrap(canvas.geometry.tiles[.document(a)])
        canvas.continuePanelDrag(try event(.leftMouseDragged, CGPoint(x: body.minX + 30, y: body.midY)))
        await h.layout()
        XCTAssertTrue(model.isDragging)
        let destination = try XCTUnwrap(canvas.hosts[.document(a)])
        let label = try XCTUnwrap(find("purlory.binder.tab.\(b.rawValue.uuidString)", in: destination))
        let point = canvas.convert(CGPoint(x: label.bounds.midX - 10, y: 16), from: label)
        canvas.continuePanelDrag(try event(.leftMouseDragged, point))
        await h.layout()
        XCTAssertTrue(model.isTabDrop)
        canvas.finishPanelDrag(try event(.leftMouseUp, point))
        await h.layout()
        XCTAssertEqual(model.layout.slot(containing: .document(a))?.tabs, [a, c, b])
        XCTAssertEqual(model.layout.columns.count, 2)
        XCTAssertEqual(h.fixture.session.selectedDocumentID, c)
        XCTAssertTrue(canvas.hosts[.document(c)] === originalHost)
    }

    func testDraggingTabToDocumentListClosesOnlyItsPresentationAndCanBeCancelled() async throws {
        let h = try await FramedWorkspaceHarness(width: 1200, reduceMotion: true)
        defer { h.close() }
        let a = try XCTUnwrap(h.fixture.session.selectedDocumentID)
        let b = try XCTUnwrap(h.fixture.session.createDocument(title: "Return to list"))
        await h.layout()
        h.fixture.session.updateSelectedDocumentBody("Keep this manuscript intact.")
        let model = try XCTUnwrap(h.requests.spatialWorkspace), canvas = try XCTUnwrap(model.canvas)
        var split = model.layout
        split.move(.document(b), to: .end)
        model.setLayout(split)
        await h.layout()
        let original = model.layout
        let documents = try XCTUnwrap(h.fixture.session.activeProject).documents
        var reorderCount = 0
        model.onTileReorder = { _ in reorderCount += 1 }
        func event(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil), modifierFlags: [],
                                             timestamp: 1, windowNumber: h.window.windowNumber, context: nil,
                                             eventNumber: 1, clickCount: 1, pressure: 1))
        }
        func begin(_ id: WritingDocumentID) throws {
            let host = try XCTUnwrap(canvas.hosts[.document(id)])
            if let tab = find(
                "purlory.binder.tab.\(id.rawValue.uuidString)",
                in: host
            ) as? SpatialManilaTabButton {
                let point = canvas.convert(CGPoint(x: 35, y: 16), from: tab)
                tab.mouseDown(with: try event(.leftMouseDown, point))
            } else {
                let rect = try XCTUnwrap(canvas.geometry.tiles[.document(id)])
                let point = CGPoint(x: rect.minX + 35, y: rect.minY + 16)
                canvas.beginPanelDrag(.document(id), event: try event(.leftMouseDown, point))
            }
        }
        let list = try XCTUnwrap(canvas.geometry.tiles[.navigator])
        let destination = CGPoint(x: list.midX, y: list.maxY - 40)
        try begin(b)
        canvas.continuePanelDrag(try event(.leftMouseDragged, destination))
        XCTAssertEqual(model.presentationLayout, original, "A list return must not open a spatial insertion gap")
        canvas.cancelInteraction()
        await h.layout()
        XCTAssertEqual(model.layout, original)

        try begin(b)
        canvas.continuePanelDrag(try event(.leftMouseDragged, destination))
        canvas.finishPanelDrag(try event(.leftMouseUp, destination))
        await h.layout()
        XCTAssertFalse(model.layout.contains(.document(b)))
        XCTAssertEqual(model.layout.columns.count, original.columns.count - 1)
        XCTAssertEqual(h.fixture.session.selectedDocumentID, a)
        XCTAssertEqual(h.fixture.session.activeProject?.documents, documents)
        XCTAssertFalse(h.fixture.session.activeProject?.trashedDocumentIDs.contains(b) ?? true)
        XCTAssertEqual(reorderCount, 0, "Returning to the list must not change manuscript order")

        model.open(b)
        await h.layout()
        XCTAssertEqual(model.layout.slot(containing: .document(a))?.tabs, [a, b])
        XCTAssertEqual(h.fixture.session.document(b)?.body, "Keep this manuscript intact.")
        XCTAssertTrue(model.close(.document(b)))
        await h.layout()
        // Remove any other initially opened fixture documents, keeping the last-tab guard explicit.
        for id in model.layout.openDocuments where id != a {
            _ = model.close(.document(id))
        }
        await h.layout()
        try begin(a)
        canvas.continuePanelDrag(try event(.leftMouseDragged, destination))
        canvas.finishPanelDrag(try event(.leftMouseUp, destination))
        await h.layout()
        XCTAssertEqual(model.layout.openDocuments, [a])
        XCTAssertNotNil(model.toast)
    }

    func testCollapsedNavigatorLeadingInsetClearsTrafficLightsInMultiTabBar() throws {
        let bar = SpatialManilaTabBarView(frame: CGRect(x: 0, y: 0, width: 640, height: SpatialManilaTabBarView.height))
        let docs = [
            WritingDocument(id: WritingDocumentID(), title: "1화", body: "", kind: .manuscript),
            WritingDocument(id: WritingDocumentID(), title: "2화", body: "", kind: .manuscript)
        ]
        var reopened = false
        bar.configure(
            documents: docs,
            active: docs[0].id,
            theme: .dark,
            typewriter: false,
            focus: false,
            canCreate: true,
            leadingInset: 86,
            showNavigator: { reopened = true },
            activate: { _ in },
            close: { _ in },
            create: {},
            toggleTypewriter: {},
            toggleFocus: {}
        )
        bar.layoutSubtreeIfNeeded()
        let reopen = try XCTUnwrap(find("purlory.binder.show-navigator", in: bar))
        XCTAssertFalse(reopen.isHidden)
        XCTAssertGreaterThanOrEqual(reopen.frame.minX, 86)
        let firstTab = try XCTUnwrap(bar.tabs.first)
        let tabOriginInBar = firstTab.convert(firstTab.bounds.origin, to: bar)
        XCTAssertGreaterThanOrEqual(tabOriginInBar.x, reopen.frame.maxX)
        (reopen as? NSButton)?.performClick(nil)
        XCTAssertTrue(reopened)
    }

    func testNarrowStripScrollsSelectedTabIntoViewAndMiddleClickClosesIt() throws {
        for theme in [PurloryTheme.light, .dark] {
            let bar = SpatialManilaTabBarView(frame: CGRect(
                x: 0,
                y: 0,
                width: 320,
                height: SpatialManilaTabBarView.height
            ))
            let documents = (1 ... 8).map { WritingDocument(
                id: WritingDocumentID(),
                title: "\($0)화. 바람이 머무는 자리",
                body: "",
                kind: .manuscript
            ) }
            var closed: WritingDocumentID?
            bar.configure(documents: documents, active: documents[7].id, theme: theme, quiet: false,
                          typewriter: false, focus: false, canCreate: true, activate: { _ in }, close: { closed = $0 },
                          create: {}, toggleTypewriter: {}, toggleFocus: {})
            bar.layoutSubtreeIfNeeded()
            let tab = try XCTUnwrap(bar.tabs.last)
            XCTAssertGreaterThan(tab.visibleRect.width, 90)
            let plus = try XCTUnwrap(find("purlory.binder.new", in: bar))
            XCTAssertGreaterThan(plus.frame.minX, tab.frame.maxX)
            XCTAssertTrue(bar.bounds.contains(bar.convert(plus.frame, from: plus.superview)))
            let cgEvent = try XCTUnwrap(CGEvent(
                mouseEventSource: nil,
                mouseType: .otherMouseUp,
                mouseCursorPosition: .zero,
                mouseButton: .center
            ))
            tab.otherMouseUp(with: try XCTUnwrap(NSEvent(cgEvent: cgEvent)))
            XCTAssertEqual(closed, documents[7].id)
            if let directory = ProcessInfo.processInfo.environment["PURLORY_MANILA_CAPTURE_DIR"] {
                let bitmap = try XCTUnwrap(bar.bitmapImageRepForCachingDisplay(in: bar.bounds))
                bar.cacheDisplay(in: bar.bounds, to: bitmap)
                let name = theme == .light ? "light" : "dark"
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                    .write(to: URL(fileURLWithPath: directory + "/manila-\(name).png"))
                bar.frame.size.width = 740
                bar.configure(
                    documents: Array(documents.prefix(3)),
                    active: documents[2].id,
                    theme: theme,
                    quiet: false,
                    typewriter: false,
                    focus: false,
                    canCreate: true,
                    activate: { _ in },
                    close: { _ in },
                    create: {},
                    toggleTypewriter: {},
                    toggleFocus: {}
                )
                bar.layoutSubtreeIfNeeded()
                let wide = try XCTUnwrap(bar.bitmapImageRepForCachingDisplay(in: bar.bounds))
                bar.cacheDisplay(in: bar.bounds, to: wide)
                try XCTUnwrap(wide.representation(using: .png, properties: [:]))
                    .write(to: URL(fileURLWithPath: directory + "/tabs-\(name).png"))
            }
        }
    }

    private func find(_ id: String, in view: NSView) -> NSView? {
        if view.accessibilityIdentifier() == id { return view }
        return view.subviews.lazy.compactMap { self.find(id, in: $0) }.first
    }
}
