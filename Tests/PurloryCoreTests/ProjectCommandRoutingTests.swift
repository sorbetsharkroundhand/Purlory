import AppKit
@testable import PurloryCore
@testable import PurloryIntelligence
@testable import PurloryStorage
@testable import PurloryWorkspaceUI
import XCTest

@MainActor
final class ProjectCommandRoutingTests: XCTestCase {
    func testFindKeepsMarkedInputAndOnlyTheFocusedRendererCanOpenSearch() async throws {
        let h = try await FramedWorkspaceHarness(width: 1280, reduceMotion: true)
        defer { h.close() }
        let editor = try await h.editor()
        let spatial = try XCTUnwrap(h.requests.spatialWorkspace)
        let initial = spatial.searchRequest.sequence
        let find = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                  timestamp: 0, windowNumber: h.window.windowNumber, context: nil,
                                                  characters: "ㄹ", charactersIgnoringModifiers: "ㄹ", isARepeat: false,
                                                  keyCode: 3))
        editor.setMarkedText("ㅎ", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertFalse(editor.performKeyEquivalent(with: find))
        editor.purloryFindInDocument(nil)
        XCTAssertEqual(spatial.searchRequest.sequence, initial)
        XCTAssertTrue(editor.hasMarkedText())
        editor.unmarkText()
        let title = NSTextField()
        h.window.contentView?.addSubview(title)
        defer { title.removeFromSuperview() }
        h.window.makeFirstResponder(title)
        XCTAssertFalse(editor.performKeyEquivalent(with: find))
        editor.purloryFindInDocument(nil)
        XCTAssertEqual(spatial.searchRequest.sequence, initial)
        h.window.makeFirstResponder(editor)
        XCTAssertTrue(editor.performKeyEquivalent(with: find))
        XCTAssertEqual(spatial.searchRequest.sequence, initial + 1)
    }

    func testMenuKeysAreUniqueAndHelpTracksTheirBindings() {
        let shortcuts = CommandCatalog.Shortcut.allCases.map(\.label)
        XCTAssertEqual(Set(shortcuts).count, shortcuts.count)
        XCTAssertEqual(CommandCatalog.Shortcut.find.label, "⌘F")
        XCTAssertEqual(CommandCatalog.Shortcut.paragraphUp.label, "⌥⌘↑")
        XCTAssertEqual(CommandCatalog.Shortcut.paragraphDown.label, "⌥⌘↓")
        for (category, _, rows) in CommandCatalog.groups where category != .ghost {
            for (keys, _) in rows {
                for key in keys.components(separatedBy: " / ") {
                    XCTAssertTrue(shortcuts.contains(key.replacingOccurrences(of: "~6", with: "")), key)
                }
            }
        }
    }

    func testPaletteAlsoFindsTheCanonicalDocumentSearchShortcut() async throws {
        let h = try await FramedWorkspaceHarness(width: 1280, reduceMotion: true)
        defer { h.close() }
        let project = try XCTUnwrap(h.fixture.session.activeProject)
        let hits = WorkspaceCommandSearch.search(in: project, query: "⌘F", includeSources: false)
        XCTAssertEqual(hits.filter { $0.id == "tool.search" }.count, 1)
    }

    private func root() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("Purlory-ProjectCommands-\(UUID().uuidString)", isDirectory: true)
    }

    private func defaults() -> (UserDefaults, String) {
        let name = "Purlory.ProjectCommandRoutingTests.\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    func testNewDocumentCommandMutatesTheActiveSessionProject() async throws {
        let url = root()
        defer { try? FileManager.default.removeItem(at: url) }
        let (defaults, suite) = defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = ProjectSession(store: ProjectStore(root: url), defaults: defaults)
        try await ProjectCreationCoordinator(session: session)
            .createProject(title: "Draft", mode: .general)
        let before = try XCTUnwrap(session.activeProject?.documents.count)

        ProjectCommandActions(session: session).newDocument(.note)

        XCTAssertEqual(session.activeProject?.documents.count, before + 1)
        XCTAssertEqual(session.selectedDocument?.kind, .note)
    }

    func testRenameAndTrashCommandsTargetOnlyTheSelectedProjectDocument() async throws {
        let url = root()
        defer { try? FileManager.default.removeItem(at: url) }
        let (defaults, suite) = defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = ProjectSession(store: ProjectStore(root: url), defaults: defaults)
        try await ProjectCreationCoordinator(session: session)
            .createProject(title: "Draft", mode: .fiction)
        let originalID = try XCTUnwrap(session.selectedDocumentID)
        let actions = ProjectCommandActions(session: session)

        actions.renameDocument("Opening")
        actions.newDocument(.manuscript)
        let selectedID = try XCTUnwrap(session.selectedDocumentID)
        actions.trashDocument()

        XCTAssertEqual(
            session.activeProject?.documents.first(where: { $0.id == originalID })?.title,
            "Opening"
        )
        XCTAssertTrue(session.activeProject?.trashedDocumentIDs.contains(selectedID) == true)
        XCTAssertEqual(session.selectedDocumentID, originalID)
    }

    func testSearchResultSelectionTargetsDocumentBeforeIssuingNeutralJump() async throws {
        let url = root()
        defer { try? FileManager.default.removeItem(at: url) }
        let (defaults, suite) = defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = ProjectSession(store: ProjectStore(root: url), defaults: defaults)
        try await ProjectCreationCoordinator(session: session)
            .createProject(title: "Draft", mode: .general)
        let firstID = try XCTUnwrap(session.selectedDocumentID)
        let secondID = try XCTUnwrap(session.createDocument(title: "Second"))
        session.selectDocument(firstID)
        let projectID = try XCTUnwrap(session.activeProject?.id)
        let result = ProjectSearchResult(
            projectID: projectID,
            documentID: secondID,
            title: "Second",
            snippet: "A needle appears.",
            query: "needle"
        )
        let requests = ProjectEditorRequests()

        requests.jump(to: result, in: session)

        XCTAssertEqual(session.selectedDocumentID, secondID)
        XCTAssertEqual(
            requests.searchJump,
            EditorSearchJump(documentID: secondID, query: "needle", sequence: 1)
        )
        XCTAssertEqual(requests.editorFocusRequest, 1)
    }

    func testSaveCommandFlushesTheActiveSessionProject() async throws {
        let url = root()
        defer { try? FileManager.default.removeItem(at: url) }
        let (defaults, suite) = defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ProjectStore(root: url)
        let session = ProjectSession(
            store: store, defaults: defaults, autosaveDelay: .seconds(60)
        )
        try await ProjectCreationCoordinator(session: session)
            .createProject(title: "Draft", mode: .general)
        session.updateSelectedDocumentBody("Saved through command")

        try await ProjectCommandActions(session: session).save()

        let projectID = try XCTUnwrap(session.activeProject?.id)
        let reopened = try await store.load(id: projectID)
        XCTAssertEqual(reopened.documents[0].body, "Saved through command")
    }

    func testSaveCommandCommitsPendingEditorTextBeforeSavingAndReopensEditing() async throws {
        let fixture = try await LegacyBoundaryFixture()
        defer { fixture.cleanUp() }
        fixture.session.willTransition = { fixture.session.updateSelectedDocumentBody("accepted composition 한") }
        try await ProjectCommandActions(session: fixture.session).save()
        let reopened = try await fixture.store.activeProject()
        XCTAssertEqual(reopened?.documents[0].body, "accepted composition 한")
        XCTAssertFalse(fixture.session.isTransitioning)
        XCTAssertTrue(fixture.session.isEditorEditable)
    }

    func testRecentProjectPickerRejectsMissingProjectWithoutLeavingCurrent() async throws {
        let url = root()
        defer { try? FileManager.default.removeItem(at: url) }
        let (defaults, suite) = defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = ProjectSession(store: ProjectStore(root: url), defaults: defaults)
        try await ProjectCreationCoordinator(session: session)
            .createProject(title: "Current", mode: .general)
        let currentID = session.activeProject?.id

        do {
            try await session.activateProject(id: WritingProjectID())
            XCTFail("Missing project unexpectedly activated")
        } catch {}

        XCTAssertEqual(session.activeProject?.id, currentID)
        XCTAssertNotNil(session.lastErrorMessage)
    }
}
