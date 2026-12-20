import AppKit
import CloudKit
import Foundation
@testable import PurloryCore
@testable import PurloryFoundation
@testable import PurloryStorage
@testable import PurloryWorkspaceUI
import XCTest

@MainActor
final class ProjectPersistenceUnificationTests: XCTestCase {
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
            .appendingPathComponent("purlory-persistence-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirs.append(dir)
        return dir
    }

    private struct SessionFixture {
        let root: URL
        let location: PurloryStorageLocation
        let store: ProjectStore
        let session: ProjectSession
        let project: WritingProject
        let defaults: UserDefaults
        let suite: String
    }

    private func makeSessionFixture(
        projectTitle: String = "단일 저장소 소설",
        documents: [WritingDocument]? = nil
    ) async throws -> SessionFixture {
        let root = try makeTempDir("fixture")
        let location = PurloryStorageLocation(rootDirectory: root)
        let store = ProjectStore(root: location.projectsDirectory)
        let suite = "purlory-persistence-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let session = ProjectSession(store: store, defaults: defaults, autosaveDelay: .seconds(3600))
        let docs = documents ?? [
            WritingDocument(id: WritingDocumentID(), title: "1장", body: "초기 본문\n", kind: .manuscript)
        ]
        let project = WritingProject(id: WritingProjectID(), title: projectTitle, mode: .fiction, documents: docs)
        try await session.saveAndActivate(project)
        return SessionFixture(
            root: root,
            location: location,
            store: store,
            session: session,
            project: project,
            defaults: defaults,
            suite: suite
        )
    }

    // MARK: - 1. Single Primary Persistence & Termination Flush Without SwiftUI Mirroring

    func testVaultV2ActsAsSinglePrimaryPersistenceForSessionSavesAndTerminationFlush() async throws {
        let fixture = try await makeSessionFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let runtime = VaultWorkspaceRuntime(storageLocation: fixture.location)
        let vaultDest = fixture.location.vaultsDirectory.appendingPathComponent("PrimaryVault", isDirectory: true)
        let report = try await runtime.migrateActiveProjectToVaultV2(
            session: fixture.session,
            destinationURL: vaultDest
        )
        XCTAssertEqual(report.documentCount, 1)
        let docID = try XCTUnwrap(fixture.project.documents.first?.id)
        let v1SnapshotBeforeEdits = try await fixture.store.load(id: fixture.project.id)

        // Edit in session and call session.saveNow() WITHOUT any SwiftUI WorkspaceSaveMirrorObservation.
        let key = ProjectDocumentKey(projectID: fixture.project.id, documentID: docID)
        try fixture.session.applyDocumentEdits([
            ProjectDocumentEdit(key: key, expectedBody: "초기 본문\n", body: "DIRECT_PRIMARY_SAVE\n")
        ])
        try await fixture.session.saveNow()

        // Vault v2 .md MUST be updated directly by session.saveNow(), while v1ProjectStore is NOT redundantly updated.
        let mdURL = vaultDest.appendingPathComponent("1장.md")
        XCTAssertEqual(try String(contentsOf: mdURL, encoding: .utf8), "DIRECT_PRIMARY_SAVE\n")
        let v1AfterPrimarySave = try await fixture.store.load(id: fixture.project.id)
        XCTAssertEqual(v1AfterPrimarySave.documents.first?.body, v1SnapshotBeforeEdits.documents.first?.body)

        // Leave unsaved edits dirty, then invoke ProjectTerminationCoordinator (simulating Cmd+Q before 800ms
        // autosave).
        try fixture.session.applyDocumentEdits([
            ProjectDocumentEdit(key: key, expectedBody: "DIRECT_PRIMARY_SAVE\n", body: "FINAL_LINE_BEFORE_QUIT\n")
        ])
        XCTAssertEqual(fixture.session.savePhase, .dirty)

        let coordinator = ProjectTerminationCoordinator(
            session: fixture.session,
            persistPositions: {},
            shutdown: {},
            drain: {}
        )
        let reply = await coordinator.prepareForTermination()
        XCTAssertEqual(reply, .terminateNow)
        XCTAssertEqual(try String(contentsOf: mdURL, encoding: .utf8), "FINAL_LINE_BEFORE_QUIT\n")
        runtime.detach()
    }

    func testTerminationFlushPreservesConflictCopyWithoutOverwritingExternalEdit() async throws {
        let fixture = try await makeSessionFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let runtime = VaultWorkspaceRuntime(storageLocation: fixture.location)
        let vaultDest = fixture.location.vaultsDirectory.appendingPathComponent(
            "TerminationConflictVault",
            isDirectory: true
        )
        _ = try await runtime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: vaultDest)
        let docID = try XCTUnwrap(fixture.project.documents.first?.id)
        let key = ProjectDocumentKey(projectID: fixture.project.id, documentID: docID)

        try fixture.session.applyDocumentEdits([
            ProjectDocumentEdit(key: key, expectedBody: "초기 본문\n", body: "로컬 종료 미저장 원고\n")
        ])
        XCTAssertEqual(fixture.session.savePhase, .dirty)

        // External tool edits the file on disk before Cmd+Q without notifying Purlory.
        let mdURL = vaultDest.appendingPathComponent("1장.md")
        try Data("외부에서 수정된 원고\n".utf8).write(to: mdURL, options: .atomic)

        let coordinator = ProjectTerminationCoordinator(
            session: fixture.session,
            persistPositions: {},
            shutdown: {},
            drain: {}
        )
        let reply = await coordinator.prepareForTermination()
        XCTAssertEqual(reply, .terminateNow, "Termination must preserve both versions instead of hanging or cancelling")
        XCTAssertEqual(try String(contentsOf: mdURL, encoding: .utf8), "외부에서 수정된 원고\n")

        let copyURL = vaultDest.appendingPathComponent("1장 (종료 시 로컬 보존본).md")
        XCTAssertTrue(FileManager.default.fileExists(atPath: copyURL.path))
        XCTAssertEqual(try String(contentsOf: copyURL, encoding: .utf8), "로컬 종료 미저장 원고\n")
        runtime.detach()
    }

    // MARK: - 2. Vault v2 Asset Import & CloudKit .asset Sync

    func testImportAssetInVaultV2PersistsDirectlyToVaultAssetsAndSyncsViaCloudKit() async throws {
        let fixture = try await makeSessionFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let server = P1MockCloudKitServer()
        let runtime = VaultWorkspaceRuntime(
            storageLocation: fixture.location,
            cloudKitTransportFactory: { P1MockCloudKitTransport(server: server) }
        )
        let vaultDest = fixture.location.vaultsDirectory.appendingPathComponent("AssetVault", isDirectory: true)
        _ = try await runtime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: vaultDest)
        try runtime.updateSyncPolicy(.managedCloudKit(), session: fixture.session)

        let identity = try XCTUnwrap(fixture.session.runtimeIdentity)
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02])
        let importedRef = try await fixture.session.importAsset(
            data: pngBytes,
            reference: "Assets/diagram.png",
            for: identity
        )
        XCTAssertEqual(importedRef, "Assets/diagram.png")
        XCTAssertEqual(fixture.session.assetCatalog?.data(for: "Assets/diagram.png"), pngBytes)

        let vaultStore = try XCTUnwrap(runtime.activeVaultStore)
        let storedInVault = try await vaultStore.assetData(reference: "Assets/diagram.png")
        XCTAssertEqual(storedInVault, pngBytes, "Vault v2 must persist imported assets in .purlory/assets/")

        // Sync to server and materialize on Device B
        await runtime.syncCloudKitNow(session: fixture.session)

        let deviceBRoot = try makeTempDir("device-b").appendingPathComponent("VaultB", isDirectory: true)
        let storeB = VaultV2Store(vaultRoot: deviceBRoot)
        _ = try await storeB.save(WritingProject(
            id: fixture.project.id,
            title: fixture.project.title,
            mode: .fiction,
            documents: []
        ))
        let engineB = VaultCloudKitSyncEngine(
            store: storeB,
            policy: .managedCloudKit(),
            deviceID: "mac-b",
            transportFactory: { P1MockCloudKitTransport(server: server) }
        )
        _ = try await engineB.syncNow()

        let remoteAsset = try await storeB.assetData(reference: "Assets/diagram.png")
        XCTAssertEqual(remoteAsset, pngBytes)
        runtime.detach()
    }

    // MARK: - 3. CloudKit Metadata, Kind, Order Sync Without Body Edit & Unified UUID Zone

    func testCloudKitSyncsDocumentMetadataAndSceneOrderingWithoutBodyChangeAndUnifiesUUIDZoneName() async throws {
        let workspace = try makeTempDir("ck-metadata-order")
        let rootA = workspace.appendingPathComponent("FolderAlpha", isDirectory: true)
        let rootB = workspace.appendingPathComponent("CompletelyDifferentFolderName", isDirectory: true)

        let doc1 = WritingDocument(id: WritingDocumentID(), title: "1장", body: "첫 장면 본문.\n", kind: .manuscript)
        let doc2 = WritingDocument(id: WritingDocumentID(), title: "2장", body: "둘째 장면 본문.\n", kind: .manuscript)
        let projectID = WritingProjectID()
        let initial = WritingProject(
            id: projectID,
            title: "연대기",
            mode: .fiction,
            documents: [doc1, doc2]
        )

        let storeA = VaultV2Store(vaultRoot: rootA)
        let storeB = VaultV2Store(vaultRoot: rootB)
        _ = try await storeA.save(initial)
        _ = try await storeB.save(WritingProject(id: projectID, title: "연대기", mode: .fiction, documents: []))

        let server = P1MockCloudKitServer()
        let engineA = VaultCloudKitSyncEngine(
            store: storeA,
            policy: .managedCloudKit(),
            deviceID: "mac-a",
            transportFactory: { P1MockCloudKitTransport(server: server) }
        )
        let engineB = VaultCloudKitSyncEngine(
            store: storeB,
            policy: .managedCloudKit(),
            deviceID: "mac-b",
            transportFactory: { P1MockCloudKitTransport(server: server) }
        )

        let zoneA = try await engineA.resolvedZoneName()
        let zoneB = try await engineB.resolvedZoneName()
        XCTAssertEqual(zoneA, "PurloryVault-\(projectID.rawValue.uuidString.lowercased())")
        XCTAssertEqual(zoneA, zoneB)

        _ = try await engineA.syncNow()
        _ = try await engineB.syncNow()

        // Device A changes title, kind, folderPath, AND reorders [doc2, doc1] WITHOUT touching any body text.
        let editedA = WritingProject(
            id: projectID,
            title: "연대기",
            mode: .fiction,
            documents: [
                WritingDocument(id: doc2.id, title: doc2.title, body: doc2.body, kind: .note),
                WritingDocument(id: doc1.id, title: "1장 수정", body: doc1.body, kind: .manuscript)
            ]
        )
        _ = try await storeA.save(editedA, folderPaths: [doc1.id: "Part 1", doc2.id: "Notes"])

        _ = try await engineA.syncNow()
        _ = try await engineB.syncNow()

        let loadedB = try await storeB.loadStrict()
        XCTAssertEqual(loadedB.documents.map(\.id), [doc2.id, doc1.id], "CloudKit must sync scene ordering")
        let bDoc1 = try XCTUnwrap(loadedB.documents.first { $0.id == doc1.id })
        let bDoc2 = try XCTUnwrap(loadedB.documents.first { $0.id == doc2.id })
        XCTAssertEqual(bDoc1.title, "1장 수정", "CloudKit must sync title changes without body changes")
        XCTAssertEqual(bDoc2.kind, .note, "CloudKit must sync document kind changes without body changes")

        let manifestB = try await storeB.manifest()
        XCTAssertEqual(manifestB.documents.first(where: { $0.id == doc1.id })?.folderPath, "Part 1")
    }

    // MARK: - 4. Entitlement Probe Guards Live CKSyncEngine Transport Without Crashing

    func testUnentitledProcessRefusesLiveAppleCKSyncEngineGracefullyWithoutCrashing() async throws {
        let containerID = "iCloud.app.purlory"
        XCTAssertFalse(
            VaultCloudKitEntitlementProbe.hasCloudKitContainerEntitlement(containerIdentifier: containerID),
            "Ad-hoc test runner without embedded iCloud entitlements must safely report missing entitlement"
        )
        let transport = AppleCKSyncEngineTransport(
            containerIdentifier: containerID,
            zoneName: "PurloryVault-\(UUID().uuidString.lowercased())"
        )
        do {
            _ = try await transport.fetchChanges(stateData: nil)
            XCTFail("Expected VaultSyncPolicyError.cloudKitEntitlementMissing")
        } catch let error as VaultSyncPolicyError {
            XCTAssertEqual(error, .cloudKitEntitlementMissing(containerID))
        }
    }

    // MARK: - 5a. Git Remote Push Uses VaultV2GitRepository for Vault Projects

    func testGitRemoteBackupUsesVaultV2GitRepositoryForVaultProjects() async throws {
        let fixture = try await makeSessionFixture(
            documents: [WritingDocument(id: WritingDocumentID(), title: "프롤로그", body: "항구로 가는 길.\n", kind: .manuscript)]
        )
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let runtime = VaultWorkspaceRuntime(storageLocation: fixture.location)
        let vaultDest = fixture.location.vaultsDirectory.appendingPathComponent("GitVault", isDirectory: true)
        _ = try await runtime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: vaultDest)

        let credStore = P1InMemoryCredentialStore()
        let config = ProjectGitRemoteConfig(
            remoteURL: "https://github.com/author/git-vault-backup.git",
            branch: "main",
            username: "author",
            autoBackupPolicy: .manual,
            authMethod: .oauth
        )
        _ = try await ManuscriptVersionActions.saveRemoteConfig(
            config,
            token: "gho_vault_test_token",
            session: fixture.session,
            credentialStore: credStore
        )

        let smartTransport = P1SmartHTTPReceivePackTransport()
        let requests = ProjectEditorRequests()
        let pushResult = try await ManuscriptVersionActions.pushToRemote(
            message: "Vault v2 push",
            conflictPolicy: .failIfDiverged,
            session: fixture.session,
            requests: requests,
            credentialStore: credStore,
            transport: smartTransport
        )
        guard case .pushed = pushResult else {
            return XCTFail("Expected .pushed from Vault v2 remote push, got \(pushResult)")
        }

        // Verify commit was created inside Vault v2's `.git` containing human-readable `프롤로그.md` +
        // `.purlory/project.json`.
        let vaultStore = try XCTUnwrap(runtime.activeVaultStore)
        let snapshots = try await vaultStore.listVaultGitSnapshots(branch: "remote-sync/main", limit: 10)
        XCTAssertFalse(snapshots.isEmpty, "Vault v2 git repo should record commit on remote push")
        if let sha = snapshots.first?.sha {
            let files = try await vaultStore.readVaultGitSnapshotFiles(commitSHA: sha)
            XCTAssertNotNil(files["프롤로그.md"])
            XCTAssertNotNil(files[VaultV2Layout.manifestRelativePath])
        }
        runtime.detach()
    }

    // MARK: - 5b. Bounded `.onClose` Git Backup & Non-Blocking Offline Termination

    func testOnCloseAutoBackupPushesWithinBoundAndNeverBlocksOfflineTermination() async throws {
        // 1. Online responsive remote completes backup during termination.
        let onlineFixture = try await makeSessionFixture(
            documents: [WritingDocument(id: WritingDocumentID(), title: "종료백업", body: "본문 저장.\n", kind: .manuscript)]
        )
        defer { onlineFixture.defaults.removePersistentDomain(forName: onlineFixture.suite) }

        let onlineRuntime = VaultWorkspaceRuntime(storageLocation: onlineFixture.location)
        let onlineVault = onlineFixture.location.vaultsDirectory.appendingPathComponent(
            "OnCloseOnlineVault",
            isDirectory: true
        )
        _ = try await onlineRuntime.migrateActiveProjectToVaultV2(
            session: onlineFixture.session,
            destinationURL: onlineVault
        )

        let credStore = P1InMemoryCredentialStore()
        let onCloseConfig = ProjectGitRemoteConfig(
            remoteURL: "https://github.com/author/onclose-vault.git",
            branch: "main",
            username: "author",
            autoBackupPolicy: .onClose,
            authMethod: .oauth
        )
        _ = try await ManuscriptVersionActions.saveRemoteConfig(
            onCloseConfig,
            token: "gho_onclose_token",
            session: onlineFixture.session,
            credentialStore: credStore
        )
        let smartTransport = P1SmartHTTPReceivePackTransport()
        let requests = ProjectEditorRequests()

        let onlineCoordinator = ProjectTerminationCoordinator(
            session: onlineFixture.session,
            persistPositions: {},
            beforeShutdown: {
                await onlineRuntime.remoteBackup.performBoundedCloseBackup(
                    session: onlineFixture.session,
                    requests: requests,
                    timeout: .seconds(3),
                    credentialStore: credStore,
                    transport: smartTransport
                )
            },
            shutdown: {},
            drain: {}
        )
        let onlineReply = await onlineCoordinator.prepareForTermination()
        XCTAssertEqual(onlineReply, .terminateNow)
        let onlineStore = try XCTUnwrap(onlineRuntime.activeVaultStore)
        let onlineSnapshots = try await onlineStore.listVaultGitSnapshots(branch: "remote-sync/main", limit: 10)
        XCTAssertFalse(onlineSnapshots.isEmpty, ".onClose termination hook must push Vault v2 Git backup when online")
        onlineRuntime.detach()

        // 2. Hanging offline remote cancels cleanly within the bounded timeout without blocking quit.
        let offlineFixture = try await makeSessionFixture(
            documents: [WritingDocument(id: WritingDocumentID(), title: "오프라인종료", body: "초기.\n", kind: .manuscript)]
        )
        defer { offlineFixture.defaults.removePersistentDomain(forName: offlineFixture.suite) }

        let offlineRuntime = VaultWorkspaceRuntime(storageLocation: offlineFixture.location)
        let offlineVault = offlineFixture.location.vaultsDirectory.appendingPathComponent(
            "OnCloseOfflineVault",
            isDirectory: true
        )
        _ = try await offlineRuntime.migrateActiveProjectToVaultV2(
            session: offlineFixture.session,
            destinationURL: offlineVault
        )

        let offlineCreds = P1InMemoryCredentialStore()
        _ = try await ManuscriptVersionActions.saveRemoteConfig(
            onCloseConfig,
            token: "gho_offline_token",
            session: offlineFixture.session,
            credentialStore: offlineCreds
        )
        let docID = try XCTUnwrap(offlineFixture.project.documents.first?.id)
        let key = ProjectDocumentKey(projectID: offlineFixture.project.id, documentID: docID)
        try offlineFixture.session.applyDocumentEdits([
            ProjectDocumentEdit(key: key, expectedBody: "초기.\n", body: "오프라인 종료 저장.\n")
        ])

        let hangingTransport = P1HangingHTTPTransport()
        let startedAt = ContinuousClock.now
        let offlineCoordinator = ProjectTerminationCoordinator(
            session: offlineFixture.session,
            persistPositions: {},
            beforeShutdown: {
                await offlineRuntime.remoteBackup.performBoundedCloseBackup(
                    session: offlineFixture.session,
                    requests: requests,
                    timeout: .milliseconds(150),
                    credentialStore: offlineCreds,
                    transport: hangingTransport
                )
            },
            shutdown: {},
            drain: {}
        )
        let offlineReply = await offlineCoordinator.prepareForTermination()
        let elapsed = ContinuousClock.now - startedAt
        XCTAssertEqual(offlineReply, .terminateNow)
        XCTAssertLessThan(elapsed, .seconds(2), "Hanging remote must cancel quickly without blocking termination")
        XCTAssertEqual(
            try String(contentsOf: offlineVault.appendingPathComponent("오프라인종료.md"), encoding: .utf8),
            "오프라인 종료 저장.\n"
        )
        offlineRuntime.detach()
    }

    // MARK: - Stage 5 & 6 Regressions (#376)

    func testStage5_4_AppRestartAndRecentSwitchReloadVaultV2InsteadOfLegacyV1() async throws {
        let fixture = try await makeSessionFixture(
            documents: [WritingDocument(id: WritingDocumentID(), title: "1장", body: "BASE\n", kind: .manuscript)]
        )
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let runtime = VaultWorkspaceRuntime(storageLocation: fixture.location)
        let vaultDest = fixture.location.vaultsDirectory.appendingPathComponent("RestartVault", isDirectory: true)
        _ = try await runtime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: vaultDest)

        let docID = try XCTUnwrap(fixture.project.documents.first?.id)
        let key = ProjectDocumentKey(projectID: fixture.project.id, documentID: docID)
        try fixture.session.applyDocumentEdits([
            ProjectDocumentEdit(key: key, expectedBody: "BASE\n", body: "LATEST\n")
        ])
        try await fixture.session.saveNow()
        runtime.detach()

        // 1. Cold restart: brand-new ProjectSession must reload Vault v2 ("LATEST"), not stale v1 ("BASE").
        let restarted = ProjectSession(store: fixture.store, defaults: fixture.defaults, autosaveDelay: .seconds(3600))
        try await restarted.loadActiveProject()
        XCTAssertEqual(
            restarted.activeProject?.documents.first?.body,
            "LATEST\n",
            "App restart must reload active Vault v2 instead of stale legacy v1"
        )
        if case .vaultV2(let activeURL) = restarted.activePersistence.kind {
            XCTAssertEqual(
                activeURL.standardizedFileURL.resolvingSymlinksInPath().path,
                vaultDest.standardizedFileURL.resolvingSymlinksInPath().path
            )
        } else {
            XCTFail("Expected Vault v2 activePersistence after restart, got \(restarted.activePersistence.kind)")
        }

        // Edits after restart must write directly into Vault v2.
        try restarted.applyDocumentEdits([
            ProjectDocumentEdit(key: key, expectedBody: "LATEST\n", body: "AFTER_RESTART\n")
        ])
        try await restarted.saveNow()
        XCTAssertEqual(
            try String(contentsOf: vaultDest.appendingPathComponent("1장.md"), encoding: .utf8),
            "AFTER_RESTART\n"
        )

        // 2. Switching to another v1 project and switching back via activateProject(id:) must return to Vault v2.
        let otherV1 = WritingProject(
            id: WritingProjectID(),
            title: "다른 v1 프로젝트",
            mode: .fiction,
            documents: [WritingDocument(id: WritingDocumentID(), title: "서막", body: "OTHER\n", kind: .manuscript)]
        )
        try await restarted.saveAndActivate(otherV1)
        XCTAssertEqual(restarted.activePersistence.kind, .legacyProjectStore)

        try await restarted.activateProject(id: fixture.project.id)
        XCTAssertEqual(
            restarted.activeProject?.documents.first?.body,
            "AFTER_RESTART\n",
            "Switching back to a migrated project via recent projects must open Vault v2"
        )

        // 3. Standalone external Vault (no v1 bundle in store.root) must survive cold restart & recent list.
        let externalVaultDir = try makeTempDir("external-vault").appendingPathComponent(
            "ExternalNovel",
            isDirectory: true
        )
        let externalProject = WritingProject(
            id: WritingProjectID(),
            title: "외부 보관함 소설",
            mode: .fiction,
            documents: [WritingDocument(
                id: WritingDocumentID(),
                title: "프롤로그",
                body: "EXTERNAL_ONLY\n",
                kind: .manuscript
            )]
        )
        let externalStore = VaultV2Store(vaultRoot: externalVaultDir)
        _ = try await externalStore.save(externalProject)

        let extRuntime = VaultWorkspaceRuntime(storageLocation: fixture.location)
        try await extRuntime.openVaultV2(at: externalVaultDir, session: restarted)
        extRuntime.detach()

        let restartedExternal = ProjectSession(
            store: fixture.store,
            defaults: fixture.defaults,
            autosaveDelay: .seconds(3600)
        )
        try await restartedExternal.loadActiveProject()
        XCTAssertEqual(restartedExternal.activeProject?.id, externalProject.id)
        XCTAssertEqual(restartedExternal.activeProject?.documents.first?.body, "EXTERNAL_ONLY\n")
        XCTAssertTrue(
            restartedExternal.recentProjects.contains(where: { $0.id == externalProject.id }),
            "Standalone external Vault should appear in resolved recentProjects"
        )
    }

    func testStage5_5_ReopeningSameVaultFlushesPendingEditsWithoutRevertingToStaleDisk() async throws {
        let fixture = try await makeSessionFixture(
            documents: [WritingDocument(id: WritingDocumentID(), title: "1장", body: "BASE\n", kind: .manuscript)]
        )
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let runtime = VaultWorkspaceRuntime(storageLocation: fixture.location)
        let vaultDest = fixture.location.vaultsDirectory.appendingPathComponent("SameReopenVault", isDirectory: true)
        _ = try await runtime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: vaultDest)

        let docID = try XCTUnwrap(fixture.project.documents.first?.id)
        let key = ProjectDocumentKey(projectID: fixture.project.id, documentID: docID)
        try fixture.session.applyDocumentEdits([
            ProjectDocumentEdit(key: key, expectedBody: "BASE\n", body: "LATEST_UNSAVED\n")
        ])
        XCTAssertEqual(fixture.session.savePhase, .dirty)

        // Reopen the exact same Vault while edits are unsaved.
        try await runtime.openVaultV2(at: vaultDest, session: fixture.session)

        XCTAssertEqual(
            fixture.session.activeProject?.documents.first?.body,
            "LATEST_UNSAVED\n",
            "Reopening the same Vault must flush pending edits instead of reverting to stale disk content"
        )
        XCTAssertEqual(
            try String(contentsOf: vaultDest.appendingPathComponent("1장.md"), encoding: .utf8),
            "LATEST_UNSAVED\n"
        )
        runtime.detach()
    }

    func testStage5_6_OfflineExternalEditBeforeOpenAllowsFirstSaveWithoutFalseConflict() async throws {
        let fixture = try await makeSessionFixture(
            documents: [WritingDocument(id: WritingDocumentID(), title: "1장", body: "BASE\n", kind: .manuscript)]
        )
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let runtime = VaultWorkspaceRuntime(storageLocation: fixture.location)
        let vaultDest = fixture.location.vaultsDirectory.appendingPathComponent("OfflineEditVault", isDirectory: true)
        _ = try await runtime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: vaultDest)
        let docID = try XCTUnwrap(fixture.project.documents.first?.id)
        runtime.detach()

        // Simulate external editor modifying .md while Purlory is closed.
        let mdURL = vaultDest.appendingPathComponent("1장.md")
        try Data("OFFLINE_EXTERNAL_EDIT\n".utf8).write(to: mdURL, options: .atomic)

        // Reopen Vault with fresh runtime and session.
        let freshSession = ProjectSession(
            store: fixture.store,
            defaults: fixture.defaults,
            autosaveDelay: .seconds(3600)
        )
        let freshRuntime = VaultWorkspaceRuntime(storageLocation: fixture.location)
        try await freshRuntime.openVaultV2(at: vaultDest, session: freshSession)

        XCTAssertEqual(freshSession.activeProject?.documents.first?.body, "OFFLINE_EXTERNAL_EDIT\n")

        // First local edit + saveNow() MUST succeed without VaultV2OptimisticConflictError.
        let key = ProjectDocumentKey(projectID: fixture.project.id, documentID: docID)
        try freshSession.applyDocumentEdits([
            ProjectDocumentEdit(
                key: key,
                expectedBody: "OFFLINE_EXTERNAL_EDIT\n",
                body: "OFFLINE_EXTERNAL_EDIT\nLOCAL_FOLLOWUP\n"
            )
        ])
        try await freshSession.saveNow()

        XCTAssertEqual(freshSession.savePhase, .saved)
        XCTAssertFalse(freshRuntime.hasPendingConflicts)
        XCTAssertEqual(try String(contentsOf: mdURL, encoding: .utf8), "OFFLINE_EXTERNAL_EDIT\nLOCAL_FOLLOWUP\n")
        freshRuntime.detach()
    }

    func testStage5_7_LocalGitManuscriptVersionCaptureWorksOnVaultCreatedSceneWithoutPollutingWorkingTree(
    ) async throws {
        let fixture = try await makeSessionFixture(
            documents: [WritingDocument(id: WritingDocumentID(), title: "1장", body: "첫 장.\n", kind: .manuscript)]
        )
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let runtime = VaultWorkspaceRuntime(storageLocation: fixture.location)
        let vaultDest = fixture.location.vaultsDirectory.appendingPathComponent("VaultGitVersion", isDirectory: true)
        _ = try await runtime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: vaultDest)

        let vaultStore = try XCTUnwrap(runtime.activeVaultStore)
        let mainSnapshot = try await vaultStore.createVaultGitSnapshot(branch: "main", message: "초기 스냅샷")

        // Create a brand-new scene ONLY in Vault v2 (does not exist in legacy v1 manifest).
        let newDocID = try XCTUnwrap(fixture.session.createDocument(title: "2장", kind: .manuscript))
        let key = ProjectDocumentKey(projectID: fixture.project.id, documentID: newDocID)
        try fixture.session.applyDocumentEdits([
            ProjectDocumentEdit(key: key, expectedBody: "", body: "새로 만든 장면 원고.\n")
        ])
        try await fixture.session.saveNow()

        let requests = ProjectEditorRequests()
        let captured = try await ManuscriptVersionActions.capture(
            session: fixture.session,
            requests: requests,
            label: "2장 초고"
        )
        let commitSHA = try XCTUnwrap(
            captured.gitCommitSHA,
            "Captured Vault scene version must record a Git commit SHA"
        )

        // Must NOT create a stray `Manuscripts/` folder inside the plain-text Vault working tree.
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: vaultDest.appendingPathComponent("Manuscripts").path),
            "Vault v2 manuscript Git commits must not pollute the plain-text working tree with Manuscripts/"
        )

        // Must NOT overwrite `.git/refs/heads/main` snapshot tip.
        let mainAfter = try await vaultStore.listVaultGitSnapshots(branch: "main", limit: 5)
        XCTAssertEqual(mainAfter.first?.sha, mainSnapshot.commit.sha)

        // Must be recorded under Vault `.git/refs/heads/manuscripts/<doc-id>/` and readable via activePersistence.
        let refsDir = vaultDest
            .appendingPathComponent(
                ".git/refs/heads/manuscripts/\(newDocID.rawValue.uuidString.lowercased())",
                isDirectory: true
            )
        let refEntries = (try? FileManager.default.contentsOfDirectory(atPath: refsDir.path)) ?? []
        XCTAssertFalse(refEntries.isEmpty, "Vault v2 git repo must record manuscript branch ref for \(commitSHA)")
        let blobText = try await fixture.session.activePersistence.readManuscriptGitBlob(
            projectID: fixture.project.id,
            commitSHA: commitSHA,
            documentID: newDocID
        )
        XCTAssertEqual(blobText, "새로 만든 장면 원고.\n")
        runtime.detach()
    }

    func testStage6_1_ManualRemoteConnectRefusesPublicGitHubRepoUnlessConfirmed() async throws {
        let fixture = try await makeSessionFixture(
            documents: [WritingDocument(id: WritingDocumentID(), title: "비공개원고", body: "초고.\n", kind: .manuscript)]
        )
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let credStore = P1InMemoryCredentialStore()
        let transport = P1PublicGitHubRepoHTTPTransport(isPrivate: false, fullName: "author/public-novel")
        let controller = ProjectRemoteBackupController()

        do {
            _ = try await controller.connectAndSave(
                remoteURL: "https://github.com/author/public-novel.git",
                branch: "main",
                token: "ghp_manual_secret_token",
                autoBackupPolicy: .manual,
                session: fixture.session,
                credentialStore: credStore,
                transport: transport
            )
            XCTFail("Expected ProjectGitRemoteError.publicRepositoryConfirmationRequired for public GitHub repo")
        } catch let error as ProjectGitRemoteError {
            XCTAssertEqual(error, .publicRepositoryConfirmationRequired("author/public-novel"))
        }

        // Credentials and config must NOT be persisted when confirmation was not granted.
        XCTAssertNil(controller.config)
        let savedCreds = try await credStore.loadCredentials(for: fixture.project.id)
        XCTAssertNil(savedCreds)

        // Explicit confirmation (`allowPublicRepository: true`) permits connecting and saving.
        let status = try await controller.connectAndSave(
            remoteURL: "https://github.com/author/public-novel.git",
            branch: "main",
            token: "ghp_manual_secret_token",
            autoBackupPolicy: .manual,
            allowPublicRepository: true,
            session: fixture.session,
            credentialStore: credStore,
            transport: transport
        )
        XCTAssertEqual(status.branch, "main")
        XCTAssertEqual(controller.config?.remoteURL, "https://github.com/author/public-novel.git")
    }

    func testStage6_2_OnCloseBackupStrictlyRespectsWallClockTimeoutForUncooperativeTransport() async throws {
        let fixture = try await makeSessionFixture(
            documents: [WritingDocument(id: WritingDocumentID(), title: "종료타임아웃", body: "초기.\n", kind: .manuscript)]
        )
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let runtime = VaultWorkspaceRuntime(storageLocation: fixture.location)
        let vaultDest = fixture.location.vaultsDirectory.appendingPathComponent(
            "UncooperativeCloseVault",
            isDirectory: true
        )
        _ = try await runtime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: vaultDest)

        let credStore = P1InMemoryCredentialStore()
        let config = ProjectGitRemoteConfig(
            remoteURL: "https://github.com/author/uncooperative-close.git",
            branch: "main",
            username: "author",
            autoBackupPolicy: .onClose,
            authMethod: .oauth
        )
        _ = try await ManuscriptVersionActions.saveRemoteConfig(
            config,
            token: "gho_uncooperative_token",
            session: fixture.session,
            credentialStore: credStore
        )

        let transport = P1UncooperativeBlockingHTTPTransport(blockSeconds: 2.5)
        let started = ContinuousClock.now
        await runtime.remoteBackup.performBoundedCloseBackup(
            session: fixture.session,
            requests: ProjectEditorRequests(),
            timeout: .milliseconds(150),
            credentialStore: credStore,
            transport: transport
        )
        let elapsed = ContinuousClock.now - started
        XCTAssertLessThan(
            elapsed,
            .seconds(1),
            "performBoundedCloseBackup must enforce strict wall-clock bound even when transport ignores cancellation (took \(elapsed))"
        )
        runtime.detach()
    }

    func testStage6_3_AppleCKSyncEngineTransportSystemFieldsEnvelopePreservesRecordMetadata() {
        let zoneID = CKRecordZone.ID(zoneName: "PurloryVault-test-zone", ownerName: CKCurrentUserDefaultName)
        let ckID = CKRecord.ID(recordName: "doc-sample-1", zoneID: zoneID)
        let original = CKRecord(recordType: VaultCloudKitRecordType.document.rawValue, recordID: ckID)
        original["relativePath"] = "1장.md" as CKRecordValue
        original["contentHash"] = "old-hash" as CKRecordValue
        original["payload"] = Data("이전 본문".utf8) as CKRecordValue
        original["originDeviceID"] = "mac-a" as CKRecordValue
        original["title"] = "기존 제목" as CKRecordValue

        let archivedFields = AppleCKSyncEngineTransport.archiveSystemFields(of: original)
        XCTAssertFalse(archivedFields.isEmpty)

        // Envelope round-trips both CKSyncEngine state bytes and cached per-record system fields.
        let fakeEngineState = Data(#"{"fakeEngineToken":1}"#.utf8)
        let encodedEnvelope = AppleCKSyncEngineTransport.encodeTransportState(
            engineStateData: fakeEngineState,
            systemFields: [ckID.recordName: archivedFields]
        )
        let decodedEnvelope = AppleCKSyncEngineTransport.decodeTransportState(encodedEnvelope)
        XCTAssertEqual(decodedEnvelope.engineStateData, fakeEngineState)
        XCTAssertEqual(decodedEnvelope.systemFields[ckID.recordName], archivedFields)

        // Legacy raw CKSyncEngine state bytes remain backward-compatible.
        let legacyDecoded = AppleCKSyncEngineTransport.decodeTransportState(fakeEngineState)
        XCTAssertEqual(legacyDecoded.engineStateData, fakeEngineState)
        XCTAssertTrue(legacyDecoded.systemFields.isEmpty)

        // Re-encoding an updated VaultCloudKitRecord reuses restored CKRecord system fields
        // and updates fields cleanly (including clearing removed optional fields).
        let updatedRecord = VaultCloudKitRecord(
            id: VaultCloudKitRecordID(
                zoneName: zoneID.zoneName,
                recordName: ckID.recordName,
                recordType: .document
            ),
            relativePath: "1장.md",
            documentID: WritingDocumentID(),
            title: nil,
            documentKind: .manuscript,
            folderPath: "",
            payload: Data("수정 본문".utf8),
            contentHash: "new-hash",
            originDeviceID: "mac-b"
        )
        let rebuilt = AppleCKSyncEngineTransport.encodeCKRecord(
            updatedRecord,
            ckID: ckID,
            cachedSystemFields: decodedEnvelope.systemFields[ckID.recordName]
        )
        XCTAssertEqual(rebuilt.recordID, ckID)
        XCTAssertEqual(rebuilt.recordType, VaultCloudKitRecordType.document.rawValue)
        XCTAssertEqual(rebuilt["contentHash"] as? String, "new-hash")
        XCTAssertEqual(rebuilt["payload"] as? Data, Data("수정 본문".utf8))
        XCTAssertNil(rebuilt["title"], "Restored CKRecord must clear nil optional fields on update")
    }

    func testStage6_5_VaultV2ProjectPersistenceUsesDirtyHintWithoutMetadataSignatureAllocation() async throws {
        var docs: [WritingDocument] = []
        for idx in 0 ..< 20 {
            docs.append(WritingDocument(
                id: WritingDocumentID(),
                title: "장면 \(idx + 1)",
                body: "초기 본문 \(idx + 1)\n",
                kind: .manuscript
            ))
        }
        let fixture = try await makeSessionFixture(documents: docs)
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let runtime = VaultWorkspaceRuntime(storageLocation: fixture.location)
        let vaultDest = fixture.location.vaultsDirectory.appendingPathComponent("DirtyHintVault", isDirectory: true)
        _ = try await runtime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: vaultDest)

        let persistence = try XCTUnwrap(runtime.activePersistence)
        let beforeBuilds = await persistence.metadataSignatureBuildCount

        // Pure body edit on 1 of 20 scenes must use the O(|dirty|) fast path without allocating MetadataSignature.
        let targetDoc = docs[7]
        let key = ProjectDocumentKey(projectID: fixture.project.id, documentID: targetDoc.id)
        try fixture.session.applyDocumentEdits([
            ProjectDocumentEdit(key: key, expectedBody: "초기 본문 8\n", body: "증분 본문 8\n")
        ])
        try await fixture.session.saveNow()

        let afterBodyBuilds = await persistence.metadataSignatureBuildCount
        XCTAssertEqual(
            afterBodyBuilds,
            beforeBuilds,
            "Pure body-only save must skip MetadataSignature allocation via ProjectPersistenceDirtyHint"
        )
        XCTAssertEqual(
            try String(contentsOf: vaultDest.appendingPathComponent("장면 8.md"), encoding: .utf8),
            "증분 본문 8\n"
        )

        // Structural edit (rename) must fall back to full metadata save cleanly.
        fixture.session.renameDocument(key, to: "장면 8 수정")
        try await fixture.session.saveNow()
        let afterStructuralBuilds = await persistence.metadataSignatureBuildCount
        XCTAssertGreaterThan(afterStructuralBuilds, afterBodyBuilds)
        XCTAssertEqual(
            try String(contentsOf: vaultDest.appendingPathComponent("장면 8 수정.md"), encoding: .utf8),
            "증분 본문 8\n"
        )
        runtime.detach()
    }

    func testStage5_4_VaultWorkspaceRuntimeAttachIfAdoptedRestoresPersistedConflictsOnRestart() async throws {
        let fixture = try await makeSessionFixture(
            documents: [WritingDocument(id: WritingDocumentID(), title: "1장", body: "BASE\n", kind: .manuscript)]
        )
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let runtime = VaultWorkspaceRuntime(storageLocation: fixture.location)
        let vaultDest = fixture.location.vaultsDirectory.appendingPathComponent(
            "RestartConflictVault",
            isDirectory: true
        )
        _ = try await runtime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: vaultDest)

        let docID = try XCTUnwrap(fixture.project.documents.first?.id)
        let vaultStore = try XCTUnwrap(runtime.activeVaultStore)
        let baseHash = ProjectDigest.hash(Data("BASE\n".utf8))
        let remoteHash = ProjectDigest.hash(Data("REMOTE_DISK\n".utf8))
        let mdURL = vaultDest.appendingPathComponent("1장.md")
        try Data("REMOTE_DISK\n".utf8).write(to: mdURL, options: .atomic)
        let persisted = VaultV2Conflict(
            projectID: fixture.project.id,
            generation: 1,
            documentID: docID,
            relativePath: "1장.md",
            localUnsavedBody: "LOCAL_UNRESOLVED\n",
            externalDiskBody: "REMOTE_DISK\n",
            baseContentHash: baseHash,
            externalContentHash: remoteHash
        )
        try await vaultStore.saveExternalConflicts([persisted])
        runtime.detach()

        // Cold restart: bootstrap reloads Vault, attachIfAdopted restores persisted conflict,
        // and subsequent saves still refuse to clobber REMOTE_DISK on disk.
        let restartedSession = ProjectSession(
            store: fixture.store,
            defaults: fixture.defaults,
            autosaveDelay: .seconds(3600)
        )
        try await restartedSession.loadActiveProject()
        let restartedRuntime = VaultWorkspaceRuntime(storageLocation: fixture.location)
        await restartedRuntime.attachIfAdopted(session: restartedSession)

        XCTAssertTrue(restartedRuntime.hasPendingConflicts)
        XCTAssertEqual(restartedRuntime.externalChanges.pendingConflicts.count, 1)
        XCTAssertEqual(restartedSession.activeProject?.documents.first?.body, "LOCAL_UNRESOLVED\n")

        // Creating a sibling document and saving must NOT overwrite the conflicted file on disk.
        _ = restartedSession.createDocument(title: "2장", kind: .manuscript)
        try await restartedSession.saveNow()
        XCTAssertEqual(try String(contentsOf: mdURL, encoding: .utf8), "REMOTE_DISK\n")
        restartedRuntime.detach()
    }
}

// MARK: - Offline Mocks

private actor P1MockCloudKitServer {
    private var records: [String: VaultCloudKitRecord] = [:]
    private var seq = 0
    private var log: [(Int, String)] = []

    func sendChanges(_ changes: [VaultCloudKitPendingChange]) -> VaultCloudKitSendBatchResult {
        var saved: [VaultCloudKitRecord] = []
        var deleted: [VaultCloudKitRecordID] = []
        var conflicts: [VaultCloudKitServerConflict] = []
        for change in changes {
            switch change.kind {
            case .save(var record):
                let name = record.id.recordName
                if let existing = records[name],
                   existing.serverChangeTag != record.serverChangeTag,
                   existing.contentHash != record.contentHash {
                    conflicts.append(VaultCloudKitServerConflict(
                        localRecord: record,
                        serverRecord: existing,
                        ancestorContentHash: change.baseContentHash
                    ))
                    continue
                }
                seq += 1
                record.serverChangeTag = "p1-seq-\(seq)"
                records[name] = record
                log.append((seq, name))
                saved.append(record)
            case .delete(let id):
                seq += 1
                records.removeValue(forKey: id.recordName)
                log.append((seq, id.recordName))
                deleted.append(id)
            }
        }
        return VaultCloudKitSendBatchResult(
            savedRecords: saved,
            deletedRecordIDs: deleted,
            conflicts: conflicts,
            failedRetryable: [],
            updatedStateData: Data("tok-\(seq)".utf8)
        )
    }

    func fetchChanges(stateData: Data?) -> VaultCloudKitFetchChangesResult {
        let since: Int = {
            guard let stateData,
                  let text = String(bytes: stateData, encoding: .utf8),
                  text.hasPrefix("tok-"),
                  let n = Int(text.dropFirst(4))
            else { return 0 }
            return n
        }()
        let changed = Set(log.filter { $0.0 > since }.map(\.1))
        let fetched = changed.sorted().compactMap { records[$0] }
        return VaultCloudKitFetchChangesResult(
            fetchedRecords: fetched,
            deletedRecordIDs: [],
            updatedStateData: Data("tok-\(seq)".utf8)
        )
    }
}

private struct P1MockCloudKitTransport: VaultCloudKitSyncTransport {
    let server: P1MockCloudKitServer

    func sendChanges(_ changes: [VaultCloudKitPendingChange],
                     stateData: Data?) async throws -> VaultCloudKitSendBatchResult {
        await server.sendChanges(changes)
    }

    func fetchChanges(stateData: Data?) async throws -> VaultCloudKitFetchChangesResult {
        await server.fetchChanges(stateData: stateData)
    }
}

private actor P1InMemoryCredentialStore: ProjectGitCredentialStore {
    private var storage: [WritingProjectID: ProjectGitRemoteCredentials] = [:]
    func loadCredentials(for projectID: WritingProjectID) async throws
        -> ProjectGitRemoteCredentials? {
        storage[projectID]
    }

    func saveCredentials(_ credentials: ProjectGitRemoteCredentials, for projectID: WritingProjectID) async throws {
        storage[projectID] = credentials
    }

    func deleteCredentials(for projectID: WritingProjectID) async throws {
        storage[projectID] = nil
    }
}

private final class P1SmartHTTPReceivePackTransport: ProjectGitHTTPTransport, @unchecked Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        if url.path.hasSuffix("/info/refs") {
            var data = Data()
            let header = "# service=git-receive-pack\n"
            data.append(Data(String(format: "%04x", header.utf8.count + 4).utf8))
            data.append(Data(header.utf8))
            data.append(Data("0000".utf8))
            let caps = "0000000000000000000000000000000000000000 capabilities^{}\0report-status side-band-64k\n"
            data.append(Data(String(format: "%04x", caps.utf8.count + 4).utf8))
            data.append(Data(caps.utf8))
            data.append(Data("0000".utf8))
            return (
                data,
                HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/x-git-receive-pack-advertisement"]
                )!
            )
        }
        /// Respond to POST /git-receive-pack with clean report-status unpack ok + ref ok
        func pkt(_ line: String) -> Data {
            Data(String(format: "%04x", line.utf8.count + 4).utf8) + Data(line.utf8)
        }
        var report = Data()
        report.append(pkt("unpack ok\n"))
        report.append(pkt("ok refs/heads/main\n"))
        report.append(Data("0000".utf8))

        var band = Data([0x01])
        band.append(report)
        var framed = Data()
        framed.append(Data(String(format: "%04x", band.count + 4).utf8))
        framed.append(band)
        framed.append(Data("0000".utf8))
        return (
            framed,
            HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/x-git-receive-pack-result"]
            )!
        )
    }
}

private final class P1HangingHTTPTransport: ProjectGitHTTPTransport, @unchecked Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await Task.sleep(for: .seconds(60))
        throw URLError(.timedOut)
    }
}

private final class P1PublicGitHubRepoHTTPTransport: ProjectGitHTTPTransport, @unchecked Sendable {
    let isPrivate: Bool
    let fullName: String

    init(isPrivate: Bool, fullName: String) {
        self.isPrivate = isPrivate
        self.fullName = fullName
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        if url.host == "api.github.com" {
            let json = #"{"full_name":"\#(fullName)","private":\#(isPrivate ? "true" : "false")}"#
            return (
                Data(json.utf8),
                HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                )!
            )
        }
        var data = Data()
        let header = "# service=git-receive-pack\n"
        data.append(Data(String(format: "%04x", header.utf8.count + 4).utf8))
        data.append(Data(header.utf8))
        data.append(Data("0000".utf8))
        let caps = "0000000000000000000000000000000000000000 capabilities^{}\0report-status side-band-64k\n"
        data.append(Data(String(format: "%04x", caps.utf8.count + 4).utf8))
        data.append(Data(caps.utf8))
        data.append(Data("0000".utf8))
        return (
            data,
            HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/x-git-receive-pack-advertisement"]
            )!
        )
    }
}

private final class P1UncooperativeBlockingHTTPTransport: ProjectGitHTTPTransport, @unchecked Sendable {
    let blockSeconds: TimeInterval

    init(blockSeconds: TimeInterval) {
        self.blockSeconds = blockSeconds
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let delay = blockSeconds
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                Thread.sleep(forTimeInterval: delay)
                continuation.resume(throwing: URLError(.timedOut))
            }
        }
    }
}
