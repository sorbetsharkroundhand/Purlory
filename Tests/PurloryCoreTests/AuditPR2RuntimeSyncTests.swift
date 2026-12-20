import Foundation
import os
@testable import PurloryCore
@testable import PurloryFoundation
@testable import PurloryStorage
@testable import PurloryWorkspaceUI
import XCTest

@MainActor
final class AuditPR2RuntimeSyncTests: XCTestCase {
    private var tempDirs: [URL] = []
    private var chmodRestores: [(URL, Int)] = []

    override func tearDown() async throws {
        for (url, perms) in chmodRestores.reversed() {
            try? FileManager.default.setAttributes([.posixPermissions: perms], ofItemAtPath: url.path)
        }
        chmodRestores.removeAll()
        for dir in tempDirs {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirs.removeAll()
        try await super.tearDown()
    }

    private func makeTempDir(_ label: String = #function) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purlory-audit-pr2-\(label)-\(UUID().uuidString)", isDirectory: true)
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
        documents: [WritingDocument]? = nil
    ) async throws -> SessionFixture {
        let root = try makeTempDir("fixture")
        let location = PurloryStorageLocation(rootDirectory: root)
        let store = ProjectStore(root: location.projectsDirectory)
        let suite = "purlory-audit-pr2-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let session = ProjectSession(store: store, defaults: defaults, autosaveDelay: .seconds(3600))
        let docs = documents ?? [
            WritingDocument(id: WritingDocumentID(), title: "1장", body: "baseA\n", kind: .manuscript)
        ]
        let project = WritingProject(id: WritingProjectID(), title: "런타임 감사 소설", mode: .fiction, documents: docs)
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

    // MARK: - P0-7: Marked text committed during willTransition must not be lost on sync or reopen

    func testP0_7a_SyncStructuralReloadPreservesMarkedTextCommittedInWillTransition() async throws {
        let docA = WritingDocument(id: WritingDocumentID(), title: "1장", body: "baseA\n", kind: .manuscript)
        let docB = WritingDocument(id: WritingDocumentID(), title: "2장", body: "baseB\n", kind: .manuscript)
        let fixture = try await makeSessionFixture(documents: [docA, docB])
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let server = AuditPR2MockCloudKitServer()
        let runtime = VaultWorkspaceRuntime(
            storageLocation: fixture.location,
            cloudKitTransportFactory: { AuditPR2MockCloudKitTransport(server: server) }
        )
        let vaultDest = fixture.location.vaultsDirectory.appendingPathComponent("SyncIMEVault", isDirectory: true)
        _ = try await runtime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: vaultDest)
        try runtime.updateSyncPolicy(.managedCloudKit(), session: fixture.session)
        await runtime.syncCloudKitNow(session: fixture.session)

        // Device B deletes docB so Device A's next sync triggers a structural reload.
        let deviceBRoot = try makeTempDir("sync-ime-b").appendingPathComponent("VaultB", isDirectory: true)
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
            transportFactory: { AuditPR2MockCloudKitTransport(server: server) }
        )
        _ = try await engineB.syncNow()
        try await storeB.deleteDocument(id: docB.id, moveToTrash: false)
        _ = try await engineB.syncNow()

        // Simulate editor holding uncommitted Hangul IME marked text that commits on willTransition!
        var pendingMarkedText: String? = "마지막 조합\n"
        let keyA = ProjectDocumentKey(projectID: fixture.project.id, documentID: docA.id)
        fixture.session.willTransition = { [weak session = fixture.session] in
            guard let session, let committed = pendingMarkedText else { return }
            pendingMarkedText = nil
            try? session.applyDocumentEdits([
                ProjectDocumentEdit(key: keyA, expectedBody: "baseA\n", body: committed)
            ])
        }

        await runtime.syncCloudKitNow(session: fixture.session)

        XCTAssertEqual(
            fixture.session.document(docA.id)?.body,
            "마지막 조합\n",
            "Marked text committed in willTransition during sync reload must be preserved in session"
        )
        XCTAssertEqual(
            try String(contentsOf: vaultDest.appendingPathComponent("1장.md"), encoding: .utf8),
            "마지막 조합\n",
            "Marked text committed in willTransition during sync reload must be persisted on disk"
        )
        runtime.detach()
    }

    func testP0_7b_SameVaultReopenPreservesMarkedTextCommittedInWillTransitionWithoutCASConflict() async throws {
        let fixture = try await makeSessionFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let runtime = VaultWorkspaceRuntime(storageLocation: fixture.location)
        let vaultDest = fixture.location.vaultsDirectory.appendingPathComponent("ReopenIMEVault", isDirectory: true)
        _ = try await runtime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: vaultDest)

        let docID = try XCTUnwrap(fixture.project.documents.first?.id)
        let key = ProjectDocumentKey(projectID: fixture.project.id, documentID: docID)
        XCTAssertEqual(fixture.session.savePhase, .saved)

        // Editor holds uncommitted marked text while session.savePhase is still .saved!
        var pendingMarkedText: String? = "재열기 조합\n"
        fixture.session.willTransition = { [weak session = fixture.session] in
            guard let session, let committed = pendingMarkedText else { return }
            pendingMarkedText = nil
            try? session.applyDocumentEdits([
                ProjectDocumentEdit(key: key, expectedBody: "baseA\n", body: committed)
            ])
        }

        try await runtime.openVaultV2(at: vaultDest, session: fixture.session)

        XCTAssertEqual(
            fixture.session.document(docID)?.body,
            "재열기 조합\n",
            "Reopening the same Vault must commit and preserve uncommitted editor marked text"
        )
        XCTAssertEqual(
            try String(contentsOf: vaultDest.appendingPathComponent("1장.md"), encoding: .utf8),
            "재열기 조합\n"
        )

        // Subsequent edit + saveNow() must succeed with ZERO CAS conflict!
        try fixture.session.applyDocumentEdits([
            ProjectDocumentEdit(key: key, expectedBody: "재열기 조합\n", body: "재열기 조합 이후\n")
        ])
        try await fixture.session.saveNow()
        XCTAssertEqual(
            try String(contentsOf: vaultDest.appendingPathComponent("1장.md"), encoding: .utf8),
            "재열기 조합 이후\n"
        )
        runtime.detach()
    }

    // MARK: - P0-8: PAT connection during project switch must not write credentials or config to new project

    func testP0_8_PATConnectionAbortsWithoutWritingCredentialsOrConfigWhenProjectSwitchesMidFlight() async throws {
        let fixture = try await makeSessionFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let projectA = fixture.project
        let projectB = WritingProject(
            id: WritingProjectID(),
            title: "다른 비밀 원고 B",
            mode: .fiction,
            documents: [WritingDocument(id: WritingDocumentID(), title: "B1", body: "secretB\n", kind: .manuscript)]
        )
        try await fixture.store.save(projectB)

        let credStore = AuditPR2InMemoryCredentialStore()
        let httpGate = AuditPR2AsyncGate()
        let transport = AuditPR2GatedGitHTTPTransport(gate: httpGate)
        let controller = ProjectRemoteBackupController()

        let connectTask = Task { @MainActor in
            try await controller.connectAndSave(
                remoteURL: "https://github.com/author/novel-a.git",
                branch: "main",
                token: "ghp_secret_for_A_only",
                autoBackupPolicy: .onClose,
                session: fixture.session,
                credentialStore: credStore,
                transport: transport
            )
        }

        await httpGate.waitUntilEntered()
        // Switch active project from A to B while A's network call is in flight!
        try await fixture.session.activateProject(id: projectB.id)
        XCTAssertEqual(fixture.session.activeProject?.id, projectB.id)

        await httpGate.release()

        do {
            _ = try await connectTask.value
            XCTFail("connectAndSave must fail with staleRuntime after switching projects mid-flight")
        } catch let error as ProjectSessionError {
            XCTAssertEqual(error, .staleRuntime)
        }

        let credsB = try await credStore.loadCredentials(for: projectB.id)
        XCTAssertNil(credsB, "Credentials entered for Project A must NEVER be stored on Project B")
        let configB = ManuscriptVersionActions.loadRemoteConfig(in: fixture.session.activeProject?.userData ?? [:])
        XCTAssertNil(configB, "Remote config for Project A must NEVER be written to Project B")
        XCTAssertFalse(controller.shouldBackupOnClose(session: fixture.session))
        let reloadedA = try await fixture.store.load(id: projectA.id)
        XCTAssertNil(ManuscriptVersionActions.loadRemoteConfig(in: reloadedA.userData))
    }

    // MARK: - P1-1: Structural edits (rename, reorder, trash) during in-flight CloudKit sync must survive

    func testP1_1_InFlightCloudKitSyncPreservesConcurrentRenameReorderAndTrash() async throws {
        let doc1 = WritingDocument(id: WritingDocumentID(), title: "1장", body: "one\n", kind: .manuscript)
        let doc2 = WritingDocument(id: WritingDocumentID(), title: "2장", body: "two\n", kind: .manuscript)
        let doc3 = WritingDocument(id: WritingDocumentID(), title: "3장", body: "three\n", kind: .manuscript)
        let fixture = try await makeSessionFixture(documents: [doc1, doc2, doc3])
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let server = AuditPR2MockCloudKitServer()
        let fetchGate = AuditPR2AsyncGate()
        let runtime = VaultWorkspaceRuntime(
            storageLocation: fixture.location,
            cloudKitTransportFactory: { AuditPR2MockCloudKitTransport(server: server, fetchGate: fetchGate) }
        )
        let vaultDest = fixture.location.vaultsDirectory.appendingPathComponent(
            "StructuralSyncVault",
            isDirectory: true
        )
        _ = try await runtime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: vaultDest)
        try runtime.updateSyncPolicy(.managedCloudKit(), session: fixture.session)
        await runtime.syncCloudKitNow(session: fixture.session)

        // Arm fetch gate so we can perform concurrent structural edits while sync is awaiting fetchChanges.
        await fetchGate.arm()
        let syncTask = Task { @MainActor in
            await runtime.syncCloudKitNow(session: fixture.session)
        }
        await fetchGate.waitUntilEntered()

        // Perform 3 concurrent structural edits: rename doc1, reorder [doc2, doc1, doc3], trash doc3.
        let key1 = ProjectDocumentKey(projectID: fixture.project.id, documentID: doc1.id)
        fixture.session.renameDocument(key1, to: "1장 수정")
        fixture.session.reorderDocuments([doc2.id, doc1.id, doc3.id], projectID: fixture.project.id)
        try fixture.session.applyNavigation(.trash(.document(doc3.id)), projectID: fixture.project.id)

        await fetchGate.release()
        await syncTask.value

        let finalProject = try XCTUnwrap(fixture.session.activeProject)
        XCTAssertEqual(
            finalProject.documents.first(where: { $0.id == doc1.id })?.title,
            "1장 수정",
            "Concurrent rename during sync must not be reverted"
        )
        XCTAssertEqual(
            finalProject.documents.map(\.id),
            [doc2.id, doc1.id, doc3.id],
            "Concurrent document reorder during sync must not be reverted"
        )
        XCTAssertTrue(
            finalProject.trashedDocumentIDs.contains(doc3.id),
            "Concurrent trash during sync must not be reverted"
        )
        runtime.detach()
    }

    // MARK: - P1-4: resume() after offline edit must re-attach fresh persistence without false CAS conflict

    func testP1_4_ResumeAfterOfflineEditReattachesFreshPersistenceWithoutFalseCASConflict() async throws {
        let fixture = try await makeSessionFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let runtime = VaultWorkspaceRuntime(storageLocation: fixture.location)
        let vaultDest = fixture.location.vaultsDirectory.appendingPathComponent("ResumeOfflineVault", isDirectory: true)
        _ = try await runtime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: vaultDest)

        let docID = try XCTUnwrap(fixture.project.documents.first?.id)
        let mdURL = vaultDest.appendingPathComponent("1장.md")

        try await fixture.session.suspend()
        // External edit while suspended
        try Data("offlineDuringSuspend\n".utf8).write(to: mdURL, options: .atomic)
        try await fixture.session.resume()

        // Reconcile / attach runtime after resume (same URL, new persistence instance & activationEpoch!)
        await runtime.attachIfAdopted(session: fixture.session)
        XCTAssertEqual(fixture.session.document(docID)?.body, "offlineDuringSuspend\n")

        let key = ProjectDocumentKey(projectID: fixture.project.id, documentID: docID)
        try fixture.session.applyDocumentEdits([
            ProjectDocumentEdit(key: key, expectedBody: "offlineDuringSuspend\n", body: "afterResumeEdit\n")
        ])
        try await fixture.session.saveNow()

        XCTAssertEqual(fixture.session.savePhase, .saved)
        XCTAssertEqual(try String(contentsOf: mdURL, encoding: .utf8), "afterResumeEdit\n")
        runtime.detach()
    }

    // MARK: - P1-5: Delayed attachIfAdopted must not re-attach old Vault after switching to v1 project

    func testP1_5_DelayedAttachIfAdoptedDoesNotReattachOldVaultAfterSwitchToV1() async throws {
        let fixture = try await makeSessionFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let vaultDest = fixture.location.vaultsDirectory.appendingPathComponent("DelayedAttachVault", isDirectory: true)
        let setupRuntime = VaultWorkspaceRuntime(storageLocation: fixture.location)
        _ = try await setupRuntime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: vaultDest)
        let docID = try XCTUnwrap(fixture.project.documents.first?.id)
        let setupStore = try XCTUnwrap(setupRuntime.activeVaultStore)
        // Write a valid empty/1-item external conflicts file so attachIfAdopted reads external-conflicts.json!
        try await setupStore.saveExternalConflicts([
            VaultV2Conflict(
                projectID: fixture.project.id,
                generation: 1,
                documentID: docID,
                relativePath: "1장.md",
                localUnsavedBody: "baseA\n",
                externalDiskBody: "baseA\n",
                baseContentHash: ProjectDigest.hash(Data("baseA\n".utf8)),
                externalContentHash: ProjectDigest.hash(Data("baseA\n".utf8))
            )
        ])
        setupRuntime.detach()

        // Prepare a second v1 project to switch to mid-attach.
        let v1Project = WritingProject(
            id: WritingProjectID(),
            title: "V1 프로젝트",
            mode: .fiction,
            documents: [WritingDocument(id: WritingDocumentID(), title: "V1장", body: "v1Body\n", kind: .manuscript)]
        )
        try await fixture.store.save(v1Project)

        // Adopt a VaultV2ProjectPersistence whose file system pauses when reading external-conflicts.json!
        let readGate = AuditPR2BlockingReadGate()
        let gatedFS = AuditPR2GatedReadFileSystem(
            matchFilename: "external-conflicts.json",
            gate: readGate
        )
        let gatedStore = VaultV2Store(vaultRoot: vaultDest, fileSystem: gatedFS)
        let manifest = try await VaultV2Store(vaultRoot: vaultDest).manifest()
        let loaded = try await VaultV2Store(vaultRoot: vaultDest).load()
        let gatedPersistence = VaultV2ProjectPersistence(store: gatedStore)
        await gatedPersistence.seedBaseline(project: loaded, manifest: manifest)
        let catalog = try await VaultV2Store(vaultRoot: vaultDest).assetCatalog()

        let session = ProjectSession(store: fixture.store, defaults: fixture.defaults, autosaveDelay: .seconds(3600))
        try await session.adoptPersistence(gatedPersistence, project: loaded, catalog: catalog)

        let runtime = VaultWorkspaceRuntime(storageLocation: fixture.location)
        readGate.arm()
        let attachTask = Task { @MainActor in
            await runtime.attachIfAdopted(session: session)
        }
        await readGate.waitUntilEntered()

        // Switch session to v1Project while attachIfAdopted is paused reading external-conflicts.json!
        try await session.activateProject(id: v1Project.id)
        runtime.reconcileActiveProject(session: session)
        readGate.release()
        await attachTask.value

        XCTAssertNil(
            runtime.activeVaultStore,
            "Delayed attachIfAdopted must NOT re-attach old Vault after switching to v1"
        )
        XCTAssertEqual(runtime.boundProjectID, v1Project.id)
        runtime.detach()
    }

    // MARK: - P1-6: Registry write failure during openVaultV2 must keep previous active project intact

    func testP1_6_RegistryWriteFailureDuringOpenVaultPreservesPreviousActiveProject() async throws {
        let fixture = try await makeSessionFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let projectAID = fixture.project.id
        // Create an independent Vault B
        let vaultBDir = try makeTempDir("reg-fail-b").appendingPathComponent("VaultB", isDirectory: true)
        let projectB = WritingProject(
            id: WritingProjectID(),
            title: "외부 Vault B",
            mode: .fiction,
            documents: [WritingDocument(id: WritingDocumentID(), title: "B1", body: "bodyB\n", kind: .manuscript)]
        )
        let storeB = VaultV2Store(vaultRoot: vaultBDir)
        _ = try await storeB.save(projectB)

        // Make store.root (where vault-registry.json is written) read-only!
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o555],
            ofItemAtPath: fixture.location.projectsDirectory.path
        )
        chmodRestores.append((fixture.location.projectsDirectory, 0o755))

        let runtime = VaultWorkspaceRuntime(storageLocation: fixture.location)
        do {
            try await runtime.openVaultV2(at: vaultBDir, session: fixture.session)
            XCTFail("Expected registry write error when projectsDirectory is read-only")
        } catch {
            // Expected failure
        }

        XCTAssertEqual(
            fixture.session.activeProject?.id,
            projectAID,
            "Failed vault-registry.json write must NOT leave session switched to Vault B"
        )
        XCTAssertEqual(fixture.session.activePersistence.kind, .legacyProjectStore)
        runtime.detach()
    }

    // MARK: - P0-7c: Marked text typed DURING CloudKit fetch await must survive structural reload

    func testP0_7c_InFlightMarkedTextDuringCloudKitAwaitSurvivesStructuralReload() async throws {
        let docA = WritingDocument(id: WritingDocumentID(), title: "1장", body: "baseA\n", kind: .manuscript)
        let docB = WritingDocument(id: WritingDocumentID(), title: "2장", body: "baseB\n", kind: .manuscript)
        let fixture = try await makeSessionFixture(documents: [docA, docB])
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let server = AuditPR2MockCloudKitServer()
        let fetchGate = AuditPR2AsyncGate()
        let runtime = VaultWorkspaceRuntime(
            storageLocation: fixture.location,
            cloudKitTransportFactory: { AuditPR2MockCloudKitTransport(server: server, fetchGate: fetchGate) }
        )
        let vaultDest = fixture.location.vaultsDirectory.appendingPathComponent("InFlightIMEVault", isDirectory: true)
        _ = try await runtime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: vaultDest)
        try runtime.updateSyncPolicy(.managedCloudKit(), session: fixture.session)
        await runtime.syncCloudKitNow(session: fixture.session)

        // Device B deletes docB so Device A's sync triggers a structural reload.
        let deviceBRoot = try makeTempDir("inflight-ime-b").appendingPathComponent("VaultB", isDirectory: true)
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
            transportFactory: { AuditPR2MockCloudKitTransport(server: server) }
        )
        _ = try await engineB.syncNow()
        try await storeB.deleteDocument(id: docB.id, moveToTrash: false)
        _ = try await engineB.syncNow()

        // Pause sync mid-fetch; only AFTER pre-sync saveNow() completes does user begin Hangul IME composition.
        await fetchGate.arm()
        var pendingMarkedText: String? = nil
        let keyA = ProjectDocumentKey(projectID: fixture.project.id, documentID: docA.id)
        fixture.session.willTransition = { [weak session = fixture.session] in
            guard let session, let committed = pendingMarkedText else { return }
            pendingMarkedText = nil
            try? session.applyDocumentEdits([
                ProjectDocumentEdit(key: keyA, expectedBody: "baseA\n", body: committed)
            ])
        }

        let syncTask = Task { @MainActor in
            await runtime.syncCloudKitNow(session: fixture.session)
        }
        await fetchGate.waitUntilEntered()
        // User starts typing Hangul marked text while CloudKit fetch is awaiting network.
        pendingMarkedText = "동기화 중 조합\n"
        await fetchGate.release()
        await syncTask.value

        XCTAssertEqual(
            fixture.session.document(docA.id)?.body,
            "동기화 중 조합\n",
            "Marked text typed during CloudKit await must be committed BEFORE 3-way merge"
        )
        XCTAssertEqual(
            try String(contentsOf: vaultDest.appendingPathComponent("1장.md"), encoding: .utf8),
            "동기화 중 조합\n"
        )
        runtime.detach()
    }

    // MARK: - P2-2: Body-only incremental save must stay O(|dirty|) in didCommitPersistence

    func testP2_2_IncrementalBodyOnlySaveUpdatesOnlyDirtyDocumentHashesWithoutRebuildingFullMirroredBaseline(
    ) async throws {
        let docs = (1 ... 20).map { i in
            WritingDocument(id: WritingDocumentID(), title: "장면 \(i)", body: "본문 \(i)\n", kind: .manuscript)
        }
        let fixture = try await makeSessionFixture(documents: docs)
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let runtime = VaultWorkspaceRuntime(storageLocation: fixture.location)
        let vaultDest = fixture.location.vaultsDirectory.appendingPathComponent("IncrementalO1Vault", isDirectory: true)
        _ = try await runtime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: vaultDest)

        let persistence = try XCTUnwrap(runtime.activePersistence)
        let baselineMetaBuildsBefore = await persistence.metadataSignatureBuildCount
        let runtimeMirroredBuildsBefore = runtime.mirroredBaselineBuildCount
        let incrementalCountBefore = runtime.incrementalMirrorCount

        let targetDoc = docs[7]
        let key = ProjectDocumentKey(projectID: fixture.project.id, documentID: targetDoc.id)
        try fixture.session.applyDocumentEdits([
            ProjectDocumentEdit(key: key, expectedBody: "본문 8\n", body: "본문 8 수정\n")
        ])
        try await fixture.session.saveNow()

        let baselineMetaBuildsAfter = await persistence.metadataSignatureBuildCount
        XCTAssertEqual(
            baselineMetaBuildsAfter,
            baselineMetaBuildsBefore,
            "Body-only save must skip MetadataSignature rebuild"
        )
        XCTAssertEqual(
            runtime.mirroredBaselineBuildCount,
            runtimeMirroredBuildsBefore,
            "didCommitPersistence incremental branch must NOT rebuild full MirroredMetadataSignature"
        )
        XCTAssertEqual(runtime.incrementalMirrorCount, incrementalCountBefore + 1)
        XCTAssertEqual(
            runtime.lastIncrementalUpdatedHashCount,
            1,
            "didCommitPersistence must update only the 1 dirty document hash, not all 20"
        )
        runtime.detach()
    }
}

// MARK: - Deterministic Gates & Mocks

private actor AuditPR2AsyncGate {
    private var armed = false
    private var entered = false
    private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func arm() {
        armed = true
        entered = false
    }

    func waitUntilEntered() async {
        if entered { return }
        await withCheckedContinuation { continuation in
            enteredWaiters.append(continuation)
        }
    }

    func pauseIfArmed() async {
        guard armed else { return }
        armed = false
        entered = true
        for waiter in enteredWaiters {
            waiter.resume()
        }
        enteredWaiters.removeAll()
        await withCheckedContinuation { continuation in
            releaseWaiters.append(continuation)
        }
    }

    func release() {
        for waiter in releaseWaiters {
            waiter.resume()
        }
        releaseWaiters.removeAll()
    }
}

private final class AuditPR2BlockingReadGate: @unchecked Sendable {
    private let lock = NSLock()
    private var armed = false
    private var entered = false
    private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
    private let semaphore = DispatchSemaphore(value: 0)

    func arm() {
        lock.lock()
        armed = true
        entered = false
        lock.unlock()
    }

    func waitUntilEntered() async {
        let already: Bool = lock.withLock { entered }
        if already { return }
        await withCheckedContinuation { continuation in
            lock.lock()
            if entered {
                lock.unlock()
                continuation.resume()
            } else {
                enteredWaiters.append(continuation)
                lock.unlock()
            }
        }
    }

    func blockIfArmed() {
        let shouldBlock: Bool = lock.withLock {
            guard armed else { return false }
            armed = false
            entered = true
            let waiters = enteredWaiters
            enteredWaiters.removeAll()
            for waiter in waiters {
                waiter.resume()
            }
            return true
        }
        if shouldBlock {
            _ = semaphore.wait(timeout: .now() + .seconds(5))
        }
    }

    func release() {
        semaphore.signal()
    }
}

private final class AuditPR2GatedReadFileSystem: ProjectFileSystem, @unchecked Sendable {
    private let local = LocalProjectFileSystem()
    private let matchFilename: String
    private let gate: AuditPR2BlockingReadGate

    init(matchFilename: String, gate: AuditPR2BlockingReadGate) {
        self.matchFilename = matchFilename
        self.gate = gate
    }

    func createDirectory(at url: URL) throws {
        try local.createDirectory(at: url)
    }

    func writeAtomically(_ data: Data, to url: URL) throws {
        try local.writeAtomically(data, to: url)
    }

    func fileExists(at url: URL) -> Bool {
        local.fileExists(at: url)
    }

    func version(of url: URL) throws -> ProjectFileVersion? {
        try local.version(of: url)
    }

    func read(_ url: URL) throws -> Data {
        if url.lastPathComponent == matchFilename {
            gate.blockIfArmed()
        }
        return try local.read(url)
    }
}

private actor AuditPR2InMemoryCredentialStore: ProjectGitCredentialStore {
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

private final class AuditPR2GatedGitHTTPTransport: ProjectGitHTTPTransport, @unchecked Sendable {
    let gate: AuditPR2AsyncGate

    init(gate: AuditPR2AsyncGate) {
        self.gate = gate
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        if url.host == "api.github.com" {
            await gate.arm()
            await gate.pauseIfArmed()
            let json = #"{"full_name":"author/novel-a","private":true}"#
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

private actor AuditPR2MockCloudKitServer {
    private var records: [String: VaultCloudKitRecord] = [:]
    private var deletedIDs: [String: VaultCloudKitRecordID] = [:]
    private var seq = 0
    private var log: [(Int, String, Bool)] = []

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
                record.serverChangeTag = "pr2-seq-\(seq)"
                records[name] = record
                deletedIDs.removeValue(forKey: name)
                log.append((seq, name, false))
                saved.append(record)
            case .delete(let id):
                seq += 1
                records.removeValue(forKey: id.recordName)
                deletedIDs[id.recordName] = id
                log.append((seq, id.recordName, true))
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
        var latestByName: [String: Bool] = [:]
        for entry in log where entry.0 > since {
            latestByName[entry.1] = entry.2
        }
        var fetched: [VaultCloudKitRecord] = []
        var deletes: [VaultCloudKitRecordID] = []
        for name in latestByName.keys.sorted() {
            if latestByName[name] == true {
                if let id = deletedIDs[name] { deletes.append(id) }
            } else if let record = records[name] {
                fetched.append(record)
            }
        }
        return VaultCloudKitFetchChangesResult(
            fetchedRecords: fetched,
            deletedRecordIDs: deletes,
            updatedStateData: Data("tok-\(seq)".utf8)
        )
    }
}

private struct AuditPR2MockCloudKitTransport: VaultCloudKitSyncTransport {
    let server: AuditPR2MockCloudKitServer
    let fetchGate: AuditPR2AsyncGate?

    init(server: AuditPR2MockCloudKitServer, fetchGate: AuditPR2AsyncGate? = nil) {
        self.server = server
        self.fetchGate = fetchGate
    }

    func sendChanges(_ changes: [VaultCloudKitPendingChange],
                     stateData: Data?) async throws -> VaultCloudKitSendBatchResult {
        await server.sendChanges(changes)
    }

    func fetchChanges(stateData: Data?) async throws -> VaultCloudKitFetchChangesResult {
        if let fetchGate {
            await fetchGate.pauseIfArmed()
        }
        return await server.fetchChanges(stateData: stateData)
    }
}
