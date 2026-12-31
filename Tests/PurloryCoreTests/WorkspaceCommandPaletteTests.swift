import AppKit
@testable import PurloryCore
@testable import PurloryIntelligence
@testable import PurloryWorkspaceUI
import XCTest

@MainActor final class WorkspaceCommandPaletteTests: XCTestCase {
    private func escapeEvent(in window: NSWindow, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53
        ))
    }

    func testEscapeDismissesSearchAndRestoresOriginalEditorSelection() async throws {
        let h = try await FramedWorkspaceHarness(width: 1280, reduceMotion: true)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)
        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        let selection = NSRange(location: 2, length: 3)
        editor.setSelectedRange(selection)
        let model = try XCTUnwrap(h.requests.spatialWorkspace)
        model.openSearch(scope: .document, query: "needle")
        await h.layout()
        let field = try XCTUnwrap(h.element("purlory.workspace.search.query") as? NSSearchField)
        XCTAssertTrue(h.window.makeFirstResponder(field))
        NSApp.sendEvent(try escapeEvent(in: h.window))
        await h.layout()
        XCTAssertFalse(model.layout.contains(.search))
        XCTAssertTrue(h.window.firstResponder === editor)
        XCTAssertEqual(editor.selectedRange(), selection)
        XCTAssertTrue(h.window.isVisible)
    }

    func testEscapeTargetsOnlyTheSelectedToolOutsideTheSearchField() async throws {
        let h = try await FramedWorkspaceHarness(width: 1440, reduceMotion: true)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)
        let model = try XCTUnwrap(h.requests.spatialWorkspace)
        let document = try XCTUnwrap(model.activeDocumentID)
        model.toggle(.characters)
        model.openSearch()
        await h.layout()
        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        let canvas = try XCTUnwrap(model.canvas)
        model.selectTile(.document(document))
        XCTAssertFalse(canvas.handleEscape(try escapeEvent(in: h.window)))
        XCTAssertTrue(model.layout.contains(.search))
        XCTAssertTrue(model.layout.contains(.document(document)))
        XCTAssertFalse(model.layout.contains(.characters))
        XCTAssertTrue(model.layout.contains(.search))
        model.selectTile(.search)
        NSApp.sendEvent(try escapeEvent(in: h.window))
        await h.layout()
        XCTAssertFalse(model.layout.contains(.search))
        XCTAssertTrue(model.layout.contains(.document(document)))
    }

    func testEscapePreservesMarkedTextAndGivesAnOpenMenuPriority() async throws {
        let h = try await FramedWorkspaceHarness(width: 1280, reduceMotion: true)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)
        let model = try XCTUnwrap(h.requests.spatialWorkspace)
        let canvas = try XCTUnwrap(model.canvas)
        model.openSearch()
        await h.layout()
        let field = try XCTUnwrap(h.element("purlory.workspace.search.query") as? NSSearchField)
        XCTAssertTrue(h.window.makeFirstResponder(field))
        let text = try XCTUnwrap(field.currentEditor() as? NSTextView)
        text.setMarkedText("한", selectedRange: NSRange(location: 1, length: 0),
                           replacementRange: NSRange(location: 0, length: 0))
        XCTAssertTrue(text.hasMarkedText())
        XCTAssertFalse(canvas.handleEscape(try escapeEvent(in: h.window)))
        XCTAssertTrue(text.hasMarkedText())
        XCTAssertTrue(model.layout.contains(.search))
        text.unmarkText()
        XCTAssertFalse(canvas.handleEscape(try escapeEvent(in: h.window, flags: [.command])))
        model.inlineDocumentMenu = try XCTUnwrap(model.activeDocumentID)
        NSApp.sendEvent(try escapeEvent(in: h.window))
        XCTAssertNil(model.inlineDocumentMenu)
        XCTAssertTrue(model.layout.contains(.search))
    }

    func testEscapeClosesFloatingSearchWhenTheFieldIsNotFocused() async throws {
        let h = try await FramedWorkspaceHarness()
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)
        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        let panel = try XCTUnwrap(WorkspaceQuickCommandPanel.present(session: h.fixture.session, requests: h.requests,
                                                                     theme: .light, toggleTheme: {}))
        defer { panel.close() }
        let window = try XCTUnwrap(panel.window)
        window.makeFirstResponder(nil)
        NSApp.sendEvent(try escapeEvent(in: window))
        await h.layout()
        XCTAssertFalse(window.isVisible)
        XCTAssertTrue(h.window.isVisible)
    }

    func testOriginalSearchExcludesCodeAndMathBlockContents() {
        let document = WritingDocument(id: WritingDocumentID(), title: "Draft",
                                       body: "```swift\nneedle in code\n```\n$$\nneedle in math\n$$\nVisible needle.",
                                       kind: .manuscript)
        let project = WritingProject(id: WritingProjectID(), title: "Search", mode: .general, documents: [document])
        let results = WorkspaceCommandSearch.items(in: project, query: "needle", typewriter: false, focus: false)
        XCTAssertEqual(results.filter { $0.kind == .source }.map(\.title), ["Visible needle."])
    }

    func testTitleDoesNotSearchAndPouchOpensEmbeddedSearch() async throws {
        let h = try await FramedWorkspaceHarness()
        defer { h.close() }
        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        let title = try XCTUnwrap(h.element("purlory.workspace.chrome.title") as? NSTextField)
        XCTAssertFalse(title.accessibilityPerformPress())
        XCTAssertTrue(h.window.firstResponder === editor)
        let pouch = try XCTUnwrap(h.requests.pouch)
        let search = try XCTUnwrap(pouch.actions.first { $0.id == "purlory.source-search.show" })
        search.perform()
        await h.layout()
        XCTAssertTrue(h.requests.spatialWorkspace?.layout.contains(.search) == true)
        XCTAssertNotNil(h.element("purlory.workspace.search.query"))
        XCTAssertTrue(h.requests.nativeEditor === editor)
    }

    func testCommandsFilesCharactersAndOriginalsUseTheNineResultLimit() throws {
        let a = WritingDocument(id: WritingDocumentID(), title: "Chapter", body: "한도경은 바람을 들었다.\n", kind: .manuscript)
        var project = WritingProject(id: WritingProjectID(), title: "Commands", mode: .fiction, documents: [a])
        let writer = WriterDocumentData(documentID: a.id, characters: [CharacterCard(name: "한도경", note: "등대지기")])
        project.userData[WriterDocumentData.key(for: a.id)] = try writer.encoded()
        let empty = WorkspaceCommandSearch.items(in: project, query: "", typewriter: false, focus: false)
        XCTAssertTrue(empty.contains { $0.kind == .command && $0.title.contains("타자기") })
        XCTAssertTrue(empty.contains { $0.kind == .file })
        XCTAssertTrue(empty.contains { $0.kind == .character })
        XCTAssertTrue(empty.contains { $0.kind == .source })
        XCTAssertTrue(WorkspaceCommandSearch.items(in: project, query: "원문", typewriter: false, focus: false)
            .contains { $0.kind == .source })
        let matches = WorkspaceCommandSearch.items(in: project, query: "한도경", typewriter: false, focus: false)
        XCTAssertTrue(matches.contains { $0.kind == .character })
        let source = try XCTUnwrap(matches.first { $0.kind == .source })
        guard case .source(let reference) = source.action else { return XCTFail("Missing exact source reference") }
        XCTAssertTrue(reference.matchesSource(a.body))
        for index in 0 ..< 20 {
            project.documents.append(WritingDocument(
                id: WritingDocumentID(),
                title: "File \(index)",
                body: "Body",
                kind: .note
            ))
        }
        XCTAssertEqual(WorkspaceCommandSearch.items(in: project, query: "", typewriter: true, focus: true).count, 9)
        XCTAssertTrue(WorkspaceCommandSearch
            .items(in: project, query: "does not exist", typewriter: false, focus: false).isEmpty)
    }

    func testNativePaletteOpensAClosedSourceTileAtTheExactOriginal() async throws {
        let h = try await FramedWorkspaceHarness(width: 1440, reduceMotion: true)
        defer { h.close() }
        let a = try XCTUnwrap(h.fixture.session.selectedDocumentID)
        let b = try XCTUnwrap(h.fixture.session.createDocument(title: "Closed target"))
        h.fixture.session.updateSelectedDocumentBody("Before\n\nExact original needle🙂\nAfter")
        await h.layout()
        _ = h.fixture.session.createDocument(title: "Third retained tile")
        await h.layout()
        h.fixture.session.selectDocument(a)
        await h.layout()
        let originalEditor = try XCTUnwrap(h.requests.nativeEditor)
        h.window.makeFirstResponder(originalEditor)
        _ = h.requests.spatialWorkspace?.close(.document(b))
        await h.layout()
        let panel = try XCTUnwrap(WorkspaceQuickCommandPanel.present(session: h.fixture.session, requests: h.requests,
                                                                     theme: .light, toggleTheme: {}))
        defer { panel.close() }
        panel.searchField.stringValue = "needle"
        panel.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: panel.searchField))
        XCTAssertTrue(panel.control(
            panel.searchField,
            textView: NSTextView(),
            doCommandBy: #selector(NSResponder.insertNewline(_:))
        ))
        await h.layout()
        XCTAssertEqual(h.fixture.session.selectedDocumentID, b)
        XCTAssertEqual(h.requests.nativeEditorKey?.documentID, b)
        let editor = try XCTUnwrap(h.requests.nativeEditor)
        XCTAssertFalse(editor === originalEditor)
        XCTAssertTrue(h.requests.spatialWorkspace?.layout.openDocuments.contains(a) == true)
        let selected = editor.selectedRange()
        XCTAssertGreaterThan(selected.location, 0)
        XCTAssertTrue((editor.string as NSString).substring(with: selected).contains("needle"))
    }
}

extension WorkspaceCommandPaletteTests {
    func testEscapeFromGraphControlsLeavesSelectedToolOpen() async throws {
        let h = try await FramedWorkspaceHarness(width: 1440, reduceMotion: true, mode: .fiction)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)
        let model = try XCTUnwrap(h.requests.spatialWorkspace)
        h.fixture.session.updateSelectedDocumentBody("$$y=ax$$\nAfter")
        model.toggle(.characters)
        await h.layout()
        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        let selected = NSRange(location: 3, length: 0)
        editor.setSelectedRange(selected)
        let graph = try await waitForGraph(in: editor)
        graph.toggle()
        await h.layout()
        let toggle = try XCTUnwrap(h.element("purlory.math.graph.toggle") as? GraphControl.View)
        let slider = try XCTUnwrap(h.element("purlory.math.graph.slider.a") as? GraphControl.View)
        let field = try XCTUnwrap(h.element("purlory.math.graph.value.a") as? NSTextField)
        for target: NSControl in [toggle, slider, field] {
            if target === field {
                graph.focusControl(after: slider)
                let numberEditor = try XCTUnwrap(field.currentEditor())
                XCTAssertTrue(h.window.firstResponder === numberEditor)
                numberEditor.string = "4"
            } else {
                if target === slider {
                    graph.focusControl(after: field, backwards: true)
                } else {
                    graph.focusControl()
                }
                XCTAssertTrue(h.window.firstResponder === target)
            }
            XCTAssertTrue(editor.ownsMathFocus)
            model.selectTile(.characters)
            XCTAssertTrue(model.layout.contains(.characters))
            NSApp.sendEvent(try escapeEvent(in: h.window))
            await h.layout()
            XCTAssertTrue(model.layout.contains(.characters))
            XCTAssertTrue(h.window.firstResponder === editor)
            XCTAssertEqual(editor.selectedRange(), selected)
            XCTAssertEqual(graph.values["a"], 1)
            XCTAssertTrue(graph.isExpanded)
        }
    }
}
