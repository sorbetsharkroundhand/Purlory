import Foundation
@testable import PurloryCore
@testable import PurloryIntelligence
@testable import PurloryStorage
import PurloryStorageTestSupport
@testable import PurloryWorkspaceUI
import XCTest

@MainActor
final class FirstRunStateTests: XCTestCase {
    private func root() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("Purlory-FirstRun-\(UUID().uuidString)", isDirectory: true)
    }

    private func defaults() -> (UserDefaults, String) {
        let name = "Purlory.FirstRunTests.\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    func testConfirmedModeRoundTripPreservesDocumentKindsAndWriterData() async throws {
        let url = root()
        defer { try? FileManager.default.removeItem(at: url) }
        let (defaults, suite) = defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ProjectStore(root: url)
        let session = ProjectSession(store: store, defaults: defaults)
        var project = projectFixture()
        project.mode = .fiction
        project.userData["notes.json"] = Data("원고 메모".utf8)
        try await session.saveAndActivate(project)
        let selection = session.selectedDocumentID
        XCTAssertThrowsError(try session.changeWritingMode(to: .general, for: WritingProjectID()))
        XCTAssertEqual(session.activeProject, project)
        session.willTransition = { [weak session] in session?.updateSelectedDocumentBody("첫 문장") }
        try session.changeWritingMode(to: .general, for: project.id)
        session.willTransition = nil
        project.mode = .general
        let index = try XCTUnwrap(project.documents.firstIndex { $0.id == selection })
        project.documents[index].body = "첫 문장"
        try await session.flush()
        let general = try await store.load(id: project.id)
        XCTAssertEqual(general, project)
        XCTAssertEqual(session.recentProjects.first?.mode, .general)
        XCTAssertEqual(session.selectedDocumentID, selection)
        try session.changeWritingMode(to: .fiction, for: project.id)
        try await session.flush()
        project.mode = .fiction
        let restored = try await store.load(id: project.id)
        XCTAssertEqual(restored, project)
    }

    func testReplacedVaultCannotExposeAnotherProjectInRecents() async throws {
        let url = root()
        defer { try? FileManager.default.removeItem(at: url) }
        let (defaults, suite) = defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let vault = url.appendingPathComponent("external")
        let unrelated = projectFixture()
        _ = try await VaultV2Store(vaultRoot: vault).save(unrelated)
        let store = ProjectStore(root: url.appendingPathComponent("store"))
        let session = ProjectSession(store: store, defaults: defaults)
        let missing = WritingProjectID()
        try session.vaultRegistry.recordActiveVault(projectID: missing, vaultURL: vault, ownership: .externalFolder)
        try session.vaultRegistry.markLegacyProjectActive()
        defaults.set([missing.rawValue.uuidString], forKey: "purlory.recentProjects")
        try await session.bootstrap()
        XCTAssertTrue(session.recentProjects.isEmpty)
        XCTAssertNil(session.activeProject)
    }

    func testUnlistedProjectWithSameTitleCannotOpenFromRecents() async throws {
        let url = root()
        defer { try? FileManager.default.removeItem(at: url) }
        let (defaults, suite) = defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ProjectStore(root: url)
        let session = ProjectSession(store: store, defaults: defaults)
        let requests = ProjectEditorRequests()
        let flow = FirstRunFlow(session: session, store: store, editorRequests: requests)
        try await flow.createProject(mode: .fiction)
        var hidden = try XCTUnwrap(session.activeProject)
        hidden.id = WritingProjectID()
        try await store.save(hidden)
        let visible = try XCTUnwrap(flow.recentProjects.first)
        XCTAssertEqual(visible.title, hidden.title)
        do {
            try await flow.openProject(id: hidden.id)
            XCTFail("An unlisted identity was accepted")
        } catch {}
        XCTAssertEqual(session.activeProject?.id, visible.id)
    }

    func testRecentExcerptRequiresCurrentAccessAndNeverPersistsText() async throws {
        let url = root()
        defer { try? FileManager.default.removeItem(at: url) }
        let (defaults, suite) = defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ProjectStore(root: url)
        let session = ProjectSession(store: store, defaults: defaults)
        let flow = FirstRunFlow(session: session, store: store, editorRequests: ProjectEditorRequests())
        try await flow.createProject(mode: .fiction)
        session.updateSelectedDocumentBody("원고의 마지막 문장")
        try await session.flush()
        let id = try XCTUnwrap(flow.recentProjects.first?.id)
        let visible = await flow.recentExcerpt(for: id)
        XCTAssertEqual(visible, "원고의 마지막 문장")
        defaults.set(true, forKey: "purlory.hideRecentExcerpt")
        let hidden = await flow.recentExcerpt(for: id)
        XCTAssertNil(hidden)
        XCTAssertFalse(String(describing: defaults.persistentDomain(forName: suite)).contains("원고의 마지막 문장"))
        defaults.set(false, forKey: "purlory.hideRecentExcerpt")
        try FileManager.default.removeItem(at: url)
        let revoked = await flow.recentExcerpt(for: id)
        XCTAssertNil(revoked)
    }

    func testNoProjectShowsFirstRun() async throws {
        let url = root()
        defer { try? FileManager.default.removeItem(at: url) }
        let store = ProjectStore(root: url)

        let state = try await FirstRunStateResolver.resolve(using: store)

        XCTAssertEqual(state, .needsProject)
    }

    func testBlankProjectCreationNeedsNoCompletionModelAndCompletesFirstRun() async throws {
        let url = root()
        defer { try? FileManager.default.removeItem(at: url) }
        let (defaults, suite) = defaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = ProjectStore(root: url)
        let session = ProjectSession(store: store, defaults: defaults)
        let coordinator = ProjectCreationCoordinator(session: session)

        let result = try await coordinator.createProject(title: "", mode: .general)
        let active = try XCTUnwrap(session.activeProject)

        XCTAssertEqual(active.id, result.projectID)
        XCTAssertEqual(active.mode, .general)
        XCTAssertEqual(active.title, "Untitled")
        XCTAssertEqual(active.documents.count, 1)
        XCTAssertEqual(active.documents[0].id, result.documentID)
        XCTAssertEqual(active.documents[0].body, "")
        XCTAssertEqual(session.workspaceMode, .write)
        let stateAfterCreation = try await FirstRunStateResolver.resolve(using: store)
        XCTAssertEqual(stateAfterCreation, .ready(result.projectID))
    }

    func testExistingActiveProjectSkipsFirstRunAfterRelaunch() async throws {
        let url = root()
        defer { try? FileManager.default.removeItem(at: url) }
        let (defaults, suite) = defaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = ProjectStore(root: url)
        let session = ProjectSession(store: store, defaults: defaults)
        let result = try await ProjectCreationCoordinator(session: session)
            .createProject(title: "Novel", mode: .fiction)

        let relaunchedSession = ProjectSession(store: store, defaults: defaults)
        try await relaunchedSession.loadActiveProject()

        XCTAssertEqual(relaunchedSession.activeProject?.id, result.projectID)
        let stateAfterRelaunch = try await FirstRunStateResolver.resolve(using: store)
        XCTAssertEqual(stateAfterRelaunch, .ready(result.projectID))
    }

    func testContentRouteFollowsBootstrapAndProjectCreation() async throws {
        let url = root()
        defer { try? FileManager.default.removeItem(at: url) }
        let (defaults, suite) = defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ProjectStore(root: url)
        let session = ProjectSession(store: store, defaults: defaults)

        XCTAssertEqual(ContentViewRoute.resolve(session.phase), .progress)

        try await session.bootstrap()
        XCTAssertEqual(session.phase, .needsProject)
        XCTAssertEqual(ContentViewRoute.resolve(session.phase), .firstRun)

        let flow = FirstRunFlow(
            session: session,
            store: store,
            editorRequests: ProjectEditorRequests()
        )
        try await flow.createProject(mode: .fiction)

        XCTAssertEqual(session.phase, .ready)
        XCTAssertEqual(ContentViewRoute.resolve(session.phase), .workspace)
    }

    func testCancelledProjectFolderPanelHasNoCoordinatorSideEffect() async throws {
        let url = root()
        defer { try? FileManager.default.removeItem(at: url) }
        let (defaults, suite) = defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ProjectStore(root: url)
        let session = ProjectSession(store: store, defaults: defaults)
        try await session.bootstrap()
        let flow = FirstRunFlow(
            session: session,
            store: store,
            editorRequests: ProjectEditorRequests()
        )

        try await flow.importFolder(selection: nil)

        XCTAssertEqual(session.phase, .needsProject)
        XCTAssertNil(session.activeProject)
        let durableActive = try await store.activeProject()
        XCTAssertNil(durableActive)
    }

    func testNonReadyPhasesNeverRouteToWorkspace() {
        XCTAssertEqual(ContentViewRoute.resolve(.loading), .progress)
        XCTAssertEqual(ContentViewRoute.resolve(.suspended), .progress)
        XCTAssertEqual(ContentViewRoute.resolve(.failed), .error)
        XCTAssertEqual(ContentViewRoute.resolve(.needsProject), .firstRun)
        XCTAssertEqual(ContentViewRoute.resolve(.ready), .workspace)
    }
}
