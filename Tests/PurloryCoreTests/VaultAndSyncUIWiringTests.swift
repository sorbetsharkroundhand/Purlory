import AppKit
import Foundation
@testable import PurloryCore
@testable import PurloryFoundation
@testable import PurloryStorage
@testable import PurloryWorkspaceUI
import SwiftUI
import XCTest

@MainActor
final class VaultAndSyncUIWiringTests: XCTestCase {
    private var tempDirs: [URL] = []

    override func tearDown() async throws {
        for dir in tempDirs {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirs.removeAll()
        try await super.tearDown()
    }

    private func makeTempDir(_ label: String = #function) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purlory-vault-ui-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirs.append(dir)
        return dir
    }

    private struct Fixture {
        let root: URL
        let location: PurloryStorageLocation
        let store: ProjectStore
        let session: ProjectSession
        let project: WritingProject
        let defaults: UserDefaults
        let suite: String
    }

    private func makeFixture(
        projectTitle: String = "항구의 겨울",
        body: String = "# 1장\n\n찬 바람이 부두를 스쳤다.\n"
    ) async throws -> Fixture {
        let root = try makeTempDir("fixture")
        let location = PurloryStorageLocation(rootDirectory: root)
        let store = ProjectStore(root: location.projectsDirectory)
        let suite = "purlory-vault-ui-wiring-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let session = ProjectSession(store: store, defaults: defaults)
        let doc = WritingDocument(id: WritingDocumentID(), title: "1장", body: body, kind: .manuscript)
        let project = WritingProject(id: WritingProjectID(), title: projectTitle, mode: .fiction, documents: [doc])
        try await session.saveAndActivate(project)
        return Fixture(
            root: root,
            location: location,
            store: store,
            session: session,
            project: project,
            defaults: defaults,
            suite: suite
        )
    }

    func testMigrateActiveProjectToVaultV2VerifiesNonDestructivelyAndDefaultsToLocalOnly() async throws {
        let fixture = try await makeFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let runtime = VaultWorkspaceRuntime(storageLocation: fixture.location)
        let managedDest = fixture.location.vaultsDirectory.appendingPathComponent("HarborVault", isDirectory: true)

        let report = try await runtime.migrateActiveProjectToVaultV2(
            session: fixture.session,
            destinationURL: managedDest
        )

        XCTAssertEqual(report.projectID, fixture.project.id)
        XCTAssertEqual(report.documentCount, 1)
        XCTAssertEqual(runtime.activeVaultURL?.standardizedFileURL.path, report.destinationURL.standardizedFileURL.path)
        XCTAssertNotNil(runtime.activeVaultStore)
        XCTAssertEqual(runtime.ownership, .purloryManaged)
        XCTAssertEqual(runtime.syncCoordinator?.policy, .localOnly(ownership: .purloryManaged))
        XCTAssertEqual(runtime.syncCoordinator?.cloudKitStatus, .disabled)
        XCTAssertEqual(runtime.lastMigrationReport, report)

        // Human-readable .md exists and v1 project bundle remains completely intact.
        let mdURL = report.destinationURL.appendingPathComponent("1장.md")
        XCTAssertTrue(FileManager.default.fileExists(atPath: mdURL.path))
        XCTAssertEqual(try String(contentsOf: mdURL, encoding: .utf8), "# 1장\n\n찬 바람이 부두를 스쳤다.\n")

        let v1Reloaded = try await fixture.store.load(id: fixture.project.id)
        XCTAssertEqual(v1Reloaded.documents.first?.body, "# 1장\n\n찬 바람이 부두를 스쳤다.\n")

        runtime.detach()
    }

    func testFailedVaultV2MigrationPreservesPriorRuntimeStateAndUntouchedV1() async throws {
        let fixture = try await makeFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let runtime = VaultWorkspaceRuntime(storageLocation: fixture.location)
        let existingDir = try makeTempDir("existing-target")

        do {
            _ = try await runtime.migrateActiveProjectToVaultV2(
                session: fixture.session,
                destinationURL: existingDir
            )
            XCTFail("Expected migration to reject existing destination directory")
        } catch {
            XCTAssertNil(runtime.activeVaultURL)
            XCTAssertNil(runtime.activeVaultStore)
            XCTAssertNotNil(runtime.lastErrorMessage)
        }

        let v1Reloaded = try await fixture.store.load(id: fixture.project.id)
        XCTAssertEqual(v1Reloaded.documents.first?.body, "# 1장\n\n찬 바람이 부두를 스쳤다.\n")
    }

    func testOpenExternalVaultV2EnforcesMutualExclusionAndResolvesExternalConflictsNonDestructively() async throws {
        let fixture = try await makeFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let externalDir = try makeTempDir("external-vault").appendingPathComponent("ObsidianNovel", isDirectory: true)
        let externalDoc = WritingDocument(
            id: WritingDocumentID(),
            title: "외부초고",
            body: "외부에서 시작한 문장\n",
            kind: .manuscript
        )
        let externalProject = WritingProject(
            id: WritingProjectID(),
            title: "외부 소설",
            mode: .fiction,
            documents: [externalDoc]
        )
        let seedStore = VaultV2Store(vaultRoot: externalDir)
        _ = try await seedStore.save(externalProject)

        let runtime = VaultWorkspaceRuntime(storageLocation: fixture.location)
        try await runtime.openVaultV2(at: externalDir, session: fixture.session)

        XCTAssertEqual(fixture.session.activeProject?.id, externalProject.id)
        XCTAssertEqual(runtime.ownership, .externalFolder)
        XCTAssertEqual(runtime.syncCoordinator?.policy, .externalFolder())
        XCTAssertEqual(runtime.syncCoordinator?.cloudKitStatus, .disabled)

        // CloudKit MUST be rejected on external folders.
        XCTAssertThrowsError(try runtime.updateSyncPolicy(.managedCloudKit())) { error in
            XCTAssertEqual(error as? VaultSyncPolicyError, .cloudKitForbiddenForExternalFolder)
        }

        // Simulate dirty editor + external disk edit conflict via coordinator.
        let key = ProjectDocumentKey(projectID: externalProject.id, documentID: externalDoc.id)
        try fixture.session.applyDocumentEdits([
            ProjectDocumentEdit(key: key, expectedBody: nil, body: "앱에서 수정 중인 문장\n")
        ])
        let externalEditedBody = "외부 에디터에서 수정한 문장\n"
        let externalMD = externalDir.appendingPathComponent("외부초고.md")
        try Data(externalEditedBody.utf8).write(to: externalMD, options: .atomic)

        let identity = try XCTUnwrap(fixture.session.runtimeIdentity)
        let conflict = VaultV2Conflict(
            projectID: externalProject.id,
            generation: identity.generation,
            documentID: externalDoc.id,
            relativePath: "외부초고.md",
            localUnsavedBody: "앱에서 수정 중인 문장\n",
            externalDiskBody: externalEditedBody,
            baseContentHash: ProjectDigest.hash(Data("외부에서 시작한 문장\n".utf8)),
            externalContentHash: ProjectDigest.hash(Data(externalEditedBody.utf8))
        )
        runtime.externalChanges.bind(projectID: externalProject.id, generation: identity.generation)
        runtime.externalChanges.handle(.conflict(conflict), session: fixture.session)

        XCTAssertTrue(runtime.hasPendingConflicts)
        XCTAssertEqual(runtime.pendingExternalConflictCount, 1)

        try await runtime.resolveExternalConflict(
            conflict.id,
            resolution: .saveBothAsCopy(copyTitle: "외부초고 (외부 사본)"),
            session: fixture.session
        )

        XCTAssertFalse(runtime.hasPendingConflicts)
        XCTAssertEqual(fixture.session.document(externalDoc.id)?.body, "앱에서 수정 중인 문장\n")
        let copyDoc = fixture.session.activeProject?.documents.first { $0.title == "외부초고 (외부 사본)" }
        XCTAssertEqual(copyDoc?.body, externalEditedBody)

        runtime.detach()
    }

    func testManagedVaultCloudKitPolicyAndProjectSwitchDetachment() async throws {
        let fixture = try await makeFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let transport = InMemoryCloudKitSyncTransport()
        let runtime = VaultWorkspaceRuntime(
            storageLocation: fixture.location,
            cloudKitTransportFactory: { transport }
        )
        let managedDest = fixture.location.vaultsDirectory.appendingPathComponent("ManagedNovel", isDirectory: true)
        _ = try await runtime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: managedDest)

        // Default is strictly offline localOnly.
        XCTAssertEqual(runtime.syncCoordinator?.policy, .localOnly(ownership: .purloryManaged))
        await runtime.syncCloudKitNow(session: fixture.session)
        let fetchCountWhileDisabled = await transport.fetchCallCount
        XCTAssertEqual(fetchCountWhileDisabled, 0)

        // Explicitly opt into managedCloudKit -> sync runs against injected transport.
        try runtime.updateSyncPolicy(.managedCloudKit())
        await runtime.syncCloudKitNow(session: fixture.session)
        let fetchCountAfterOptIn = await transport.fetchCallCount
        XCTAssertGreaterThan(fetchCountAfterOptIn, 0)
        XCTAssertEqual(runtime.syncCoordinator?.cloudKitStatus, .idle)

        // Adding a new document inside the attached Vault v2 (e.g. from remote sync or conflict copy)
        // must preserve its exact persistent WritingDocumentID when reloaded into ProjectSession.
        let remoteDocID = WritingDocumentID()
        let remoteDoc = WritingDocument(id: remoteDocID, title: "2장", body: "다른 기기에서 추가된 장면\n", kind: .manuscript)
        _ = try await XCTUnwrap(runtime.activeVaultStore).createDocument(remoteDoc)
        await runtime.reloadFromAttachedVault(session: fixture.session)
        XCTAssertEqual(fixture.session.document(remoteDocID)?.body, "다른 기기에서 추가된 장면\n")
        XCTAssertEqual(fixture.session.activeProject?.documents.count, 2)

        // Switching to a completely different project detaches stale Vault v2 state cleanly.
        let otherProject = WritingProject(
            id: WritingProjectID(),
            title: "다른 작품",
            mode: .general,
            documents: [WritingDocument(id: WritingDocumentID(), title: "메모", body: "별개 문서\n", kind: .manuscript)]
        )
        try await fixture.session.saveAndActivate(otherProject)
        runtime.reconcileActiveProject(session: fixture.session)

        XCTAssertNil(runtime.activeVaultURL)
        XCTAssertNil(runtime.activeVaultStore)
        XCTAssertNil(runtime.syncCoordinator)
    }

    func testMirrorSavedEditsToAttachedVaultV2UpdatesPlainMarkdownFile() async throws {
        let fixture = try await makeFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let runtime = VaultWorkspaceRuntime(storageLocation: fixture.location)
        let managedDest = fixture.location.vaultsDirectory.appendingPathComponent("MirrorVault", isDirectory: true)
        let report = try await runtime.migrateActiveProjectToVaultV2(
            session: fixture.session,
            destinationURL: managedDest
        )

        let docID = try XCTUnwrap(fixture.project.documents.first?.id)
        let key = ProjectDocumentKey(projectID: fixture.project.id, documentID: docID)
        try fixture.session.applyDocumentEdits([
            ProjectDocumentEdit(key: key, expectedBody: nil, body: "# 1장\n\n등대에 불이 켜졌다.\n")
        ])
        try await fixture.session.saveNow()
        await runtime.mirrorSavedProjectIfAttached(session: fixture.session)

        let mdURL = report.destinationURL.appendingPathComponent("1장.md")
        XCTAssertEqual(try String(contentsOf: mdURL, encoding: .utf8), "# 1장\n\n등대에 불이 켜졌다.\n")
        XCTAssertFalse(runtime.hasPendingConflicts)
        runtime.detach()
    }

    func testSettingsViewExposesVaultAndBackupTabWhilePreservingExistingTabs() async throws {
        guard #available(macOS 15.0, *) else {
            throw XCTSkip("Grouped native tab navigation requires macOS 15")
        }
        let fixture = try await makeFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        _ = NSApplication.shared
        let settings = CompletionSettings(defaults: fixture.defaults)
        settings.setCompletionEnabled(false)
        let requests = ProjectEditorRequests()
        let runtime = VaultWorkspaceRuntime(storageLocation: fixture.location)

        let content = SettingsView(
            settings: settings,
            projectSession: fixture.session,
            editorRequests: requests,
            vaultRuntime: runtime
        )
        .defaultAppStorage(fixture.defaults)
        .tabViewStyle(.grouped)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 560),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let controller = NSHostingController(rootView: content)
        window.contentViewController = controller
        window.makeKeyAndOrderFront(nil)
        defer {
            window.contentViewController = nil
            window.close()
        }

        for _ in 0 ..< 25 {
            controller.view.layoutSubtreeIfNeeded()
            await Task.yield()
        }

        func findTabView(_ view: NSView) -> NSTabView? {
            (view as? NSTabView) ?? view.subviews.compactMap(findTabView).first
        }

        let tabView = try XCTUnwrap(findTabView(controller.view))
        let labels = tabView.tabViewItems.map(\.label)
        XCTAssertEqual(labels.first, "글쓰기", "Initial Settings pane must remain Writing")
        for expected in ["글쓰기", "모양", "자동완성", "보관함·백업", "사용 방법", "고급"] {
            XCTAssertTrue(labels.contains(expected), "Missing Settings tab: \(expected)")
        }

        let syncTab = try XCTUnwrap(tabView.tabViewItems.first { $0.label == "보관함·백업" })
        tabView.selectTabViewItem(syncTab)
        for _ in 0 ..< 20 {
            controller.view.layoutSubtreeIfNeeded()
            await Task.yield()
        }

        XCTAssertFalse(runtime.remoteBackup.isConfigured)
        XCTAssertNil(runtime.syncCoordinator)
    }

    func testVaultConflictBannerVisibilityAndManuscriptVersionsRemoteEntry() async throws {
        let fixture = try await makeFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let runtime = VaultWorkspaceRuntime(storageLocation: fixture.location)
        XCTAssertFalse(runtime.shouldShowConflictBanner)

        let requests = ProjectEditorRequests()
        var openedRemote = false
        let versionsView = ManuscriptVersionsView(
            session: fixture.session,
            requests: requests,
            theme: .light,
            close: {},
            remoteBackup: runtime.remoteBackup,
            openRemoteBackup: { openedRemote = true }
        )
        XCTAssertNotNil(versionsView.body)
        XCTAssertFalse(openedRemote)
    }
}

private actor InMemoryCloudKitSyncTransport: VaultCloudKitSyncTransport {
    private(set) var fetchCallCount = 0
    private var records: [VaultCloudKitRecordID: VaultCloudKitRecord] = [:]
    private var deletedIDs: Set<VaultCloudKitRecordID> = []
    private var tokenCounter = 0

    func fetchChanges(stateData: Data?) async throws -> VaultCloudKitFetchChangesResult {
        fetchCallCount += 1
        tokenCounter += 1
        return VaultCloudKitFetchChangesResult(
            fetchedRecords: Array(records.values),
            deletedRecordIDs: Array(deletedIDs),
            updatedStateData: Data("tok-\(tokenCounter)".utf8)
        )
    }

    func sendChanges(
        _ changes: [VaultCloudKitPendingChange],
        stateData: Data?
    ) async throws -> VaultCloudKitSendBatchResult {
        var saved: [VaultCloudKitRecord] = []
        var deleted: [VaultCloudKitRecordID] = []
        for change in changes {
            switch change.kind {
            case .save(var record):
                tokenCounter += 1
                record.serverChangeTag = "tag-\(tokenCounter)"
                records[record.id] = record
                deletedIDs.remove(record.id)
                saved.append(record)
            case .delete(let id):
                records.removeValue(forKey: id)
                deletedIDs.insert(id)
                deleted.append(id)
            }
        }
        return VaultCloudKitSendBatchResult(
            savedRecords: saved,
            deletedRecordIDs: deleted,
            conflicts: [],
            failedRetryable: [],
            updatedStateData: Data("tok-\(tokenCounter)".utf8)
        )
    }
}
