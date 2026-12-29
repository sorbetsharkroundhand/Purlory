import AppKit
@testable import PurloryCore
@testable import PurloryIntelligence
@_spi(Benchmark) @testable import PurloryInference
@testable import PurloryStorage
@testable import PurloryWorkspaceUI
import SwiftUI
import XCTest

@MainActor
final class MainWindowLifecycleTests: XCTestCase {
    func testRelaunchWaitsAtHomeForExplicitResumeEvenWithoutRecentPreferences() async throws {
        let fixture = try await LegacyBoundaryFixture()
        defer { fixture.cleanUp() }
        fixture.defaults.removeObject(forKey: "purlory.recentProjects")
        let session = ProjectSession(store: fixture.store, defaults: fixture.defaults)
        let scene = LaunchScene(fixture: fixture, session: session)
        defer { scene.close() }
        await waitUntil { session.hasLoadedActiveProject && !session.isTransitioning }
        XCTAssertEqual(ContentViewRoute.resolve(session.phase), .firstRun)
        XCTAssertNil(session.activeProject)
        XCTAssertEqual(scene.flow.recentProjects.first?.id, fixture.project.id)
        let marker = try await fixture.store.activeProjectID()
        XCTAssertEqual(marker, fixture.project.id)
        try await scene.flow.openProject(id: fixture.project.id)
        XCTAssertEqual(ContentViewRoute.resolve(session.phase), .workspace)
        XCTAssertEqual(session.selectedDocument?.body, "original project")
    }

    func testHomeResumesRegisteredVaultRatherThanAnOlderLocalCopy() async throws {
        let fixture = try await LegacyBoundaryFixture()
        defer { fixture.cleanUp() }
        let vaultURL = fixture.root.appendingPathComponent("Vault")
        var latest = fixture.project
        latest.documents[0].body = "Saved in Vault"
        _ = try await VaultV2Store(vaultRoot: vaultURL).save(latest)
        let session = ProjectSession(store: fixture.store, defaults: fixture.defaults)
        try session.vaultRegistry.recordActiveVault(
            projectID: latest.id,
            vaultURL: vaultURL,
            ownership: .externalFolder
        )
        let scene = LaunchScene(fixture: fixture, session: session)
        defer { scene.close() }
        await waitUntil { session.hasLoadedActiveProject && !session.isTransitioning }
        XCTAssertEqual(session.phase, .needsProject)
        XCTAssertNil(session.activeProject)
        try await scene.flow.openProject(id: latest.id)
        XCTAssertEqual(session.selectedDocument?.body, "Saved in Vault")
        let untouched = try await fixture.store.load(id: latest.id)
        XCTAssertEqual(untouched.documents[0].body, "original project")
    }

    func testDamagedActiveMarkerStillShowsRecoveryInsteadOfAnUnrelatedRecentProject() async throws {
        let fixture = try await LegacyBoundaryFixture()
        defer { fixture.cleanUp() }
        let marker = fixture.root.appendingPathComponent("Projects/active-project.json")
        let damaged = Data("invalid".utf8)
        try damaged.write(to: marker)
        let session = ProjectSession(store: fixture.store, defaults: fixture.defaults)
        let scene = LaunchScene(fixture: fixture, session: session)
        defer { scene.close() }
        await waitUntil { session.phase != .loading }
        XCTAssertEqual(ContentViewRoute.resolve(session.phase), .error)
        XCTAssertNil(session.activeProject)
        XCTAssertEqual(try Data(contentsOf: marker), damaged)
    }

    func testRedButtonAsksAndCancelLeavesCurrentEditorAndSelectionIntact() async throws {
        let fixture = try await LegacyBoundaryFixture()
        defer { fixture.cleanUp() }
        let scene = LaunchScene(fixture: fixture, session: fixture.session)
        defer { scene.close() }
        await waitUntil { scene.requests.nativeEditor != nil }
        let editor = try XCTUnwrap(scene.requests.nativeEditor)
        scene.window.makeFirstResponder(editor)
        let range = NSRange(location: 0, length: 3)
        editor.setSelectedRange(range)
        let close = try XCTUnwrap(scene.window.standardWindowButton(.closeButton))
        close.performClick(nil)
        let sheet = try XCTUnwrap(scene.window.attachedSheet)
        XCTAssertTrue(scene.window.isVisible)
        scene.window.endSheet(sheet, returnCode: .alertSecondButtonReturn)
        await waitUntil { scene.window.attachedSheet == nil }
        XCTAssertTrue(scene.window.isVisible)
        XCTAssertTrue(scene.requests.nativeEditor === editor)
        XCTAssertEqual(editor.selectedRange(), range)
        XCTAssertEqual(fixture.session.phase, .ready)
    }
}

@MainActor
private final class LaunchScene {
    let window: NSWindow
    let requests = ProjectEditorRequests()
    let completion: CompletionController
    let indexer: BackgroundIndexer
    let flow: FirstRunFlow

    init(fixture: LegacyBoundaryFixture, session: ProjectSession) {
        let settings = CompletionSettings(defaults: fixture.defaults)
        completion = CompletionController(settings: settings)
        indexer = BackgroundIndexer(engine: CompletionEngine(), settings: settings)
        flow = FirstRunFlow(session: session, store: fixture.store, editorRequests: requests)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 750),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ContentView(
            projectSession: session,
            startup: ProjectStartupCoordinator(session: session, store: fixture.store,
                                               storageLocation: .init(rootDirectory: fixture.legacyRoot)),
            editorRequests: requests, completion: completion, indexer: indexer, livingMargin: LivingMarginModel(),
            firstRunFlow: flow, positionStore: WritingPositionStore(defaults: fixture.defaults)
        ).defaultAppStorage(fixture.defaults))
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        if let sheet = window.attachedSheet { window.endSheet(sheet, returnCode: .alertSecondButtonReturn) }
        window.contentView = nil
        window.close()
        completion.shutdown()
        indexer.shutdown()
    }
}
