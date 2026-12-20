import Foundation
@testable import PurloryCore
@testable import PurloryFoundation
@testable import PurloryStorage
@testable import PurloryWorkspaceUI
import XCTest

@MainActor
final class ReauditPR2RuntimeTests: XCTestCase {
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
            .appendingPathComponent("purlory-reaudit-pr2-\(label)-\(UUID().uuidString)", isDirectory: true)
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
        let suite = "purlory-reaudit-pr2-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let session = ProjectSession(store: store, defaults: defaults, autosaveDelay: .seconds(3600))
        let docs = documents ?? [
            WritingDocument(id: WritingDocumentID(), title: "1장", body: "baseA\n", kind: .manuscript),
            WritingDocument(id: WritingDocumentID(), title: "2장", body: "baseB\n", kind: .manuscript)
        ]
        let project = WritingProject(id: WritingProjectID(), title: "재감사 런타임", mode: .fiction, documents: docs)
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

    // MARK: - P0-A: Local purge racing with remote edit must never delete remote edit

    func testP0_A_LocalPurgeVsRemoteEditPreservesRemoteAndBlocksCloudKitDeletion() async throws {
        let docA = WritingDocument(id: WritingDocumentID(), title: "1장", body: "baseA\n", kind: .manuscript)
        let docB = WritingDocument(id: WritingDocumentID(), title: "2장", body: "baseB\n", kind: .manuscript)
        let fixture = try await makeSessionFixture(documents: [docA, docB])
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let server = ReauditPR2CKServer()
        let fetchGate = ReauditPR2Gate()
        let runtime = VaultWorkspaceRuntime(
            storageLocation: fixture.location,
            cloudKitTransportFactory: { ReauditPR2CKTransport(server: server, fetchGate: fetchGate) }
        )
        let vaultDest = fixture.location.vaultsDirectory.appendingPathComponent("PurgeVsEditVault", isDirectory: true)
        _ = try await runtime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: vaultDest)
        try runtime.updateSyncPolicy(.managedCloudKit(), session: fixture.session)
        await runtime.syncCloudKitNow(session: fixture.session)

        // Device B modifies docB and pushes.
        let deviceBRoot = try makeTempDir("purge-b").appendingPathComponent("VaultB", isDirectory: true)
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
            transportFactory: { ReauditPR2CKTransport(server: server) }
        )
        _ = try await engineB.syncNow()
        _ = try await storeB.updateDocument(id: docB.id, body: "remote\n")
        _ = try await engineB.syncNow()

        // Device A starts sync, pauses fetch, trashes and permanently purges docB.
        await fetchGate.arm()
        let syncTask = Task { @MainActor in
            await runtime.syncCloudKitNow(session: fixture.session)
        }
        await fetchGate.waitUntilEntered()
        try fixture.session.applyNavigation(.trash(.document(docB.id)), projectID: fixture.project.id)
        try fixture.session.applyNavigation(.purge(.document(docB.id)), projectID: fixture.project.id)
        await fetchGate.release()
        await syncTask.value

        XCTAssertEqual(
            fixture.session.document(docB.id)?.body,
            "remote\n",
            "Remote edit must be preserved on purge-vs-edit race"
        )
        XCTAssertTrue(runtime.hasPendingConflicts, "Purge-vs-edit race must raise a non-destructive conflict")

        try await fixture.session.saveNow()
        let afterSave = try await runtime.activeVaultStore?.load()
        XCTAssertTrue(afterSave?.documents.contains(where: { $0.id == docB.id && $0.body == "remote\n" }) == true)

        await runtime.syncCloudKitNow(session: fixture.session)
        let remoteAfter = await server.record(documentID: docB.id)
        XCTAssertEqual(remoteAfter?.payload, Data("remote\n".utf8), "CloudKit remote edit must survive subsequent sync")
        runtime.detach()
    }

    // MARK: - P0-C: Attaching runtime after restart preserves post-edit on CloudKit conflict

    func testP0_C_AttachedRuntimePreservesCloudKitConflictEditsAcrossSuspendResume() async throws {
        let fixture = try await makeSessionFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let server = ReauditPR2CKServer()
        let runtime = VaultWorkspaceRuntime(
            storageLocation: fixture.location,
            cloudKitTransportFactory: { ReauditPR2CKTransport(server: server) }
        )
        let vaultDest = fixture.location.vaultsDirectory.appendingPathComponent("CKAttachVault", isDirectory: true)
        _ = try await runtime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: vaultDest)
        try runtime.updateSyncPolicy(.managedCloudKit(), session: fixture.session)
        await runtime.syncCloudKitNow(session: fixture.session)

        let docA = fixture.project.documents[0].id
        let docB = fixture.project.documents[1].id
        let keyA = ProjectDocumentKey(projectID: fixture.project.id, documentID: docA)
        let keyB = ProjectDocumentKey(projectID: fixture.project.id, documentID: docB)

        await server.simulateRemoteRevision(documentID: docA, body: "peer\n")
        try fixture.session.applyDocumentEdits([ProjectDocumentEdit(
            key: keyA,
            expectedBody: "baseA\n",
            body: "local\n"
        )])
        await runtime.syncCloudKitNow(session: fixture.session)
        XCTAssertEqual(runtime.pendingCloudKitConflictCount, 1)
        runtime.detach()

        let restarted = ProjectSession(store: fixture.store, defaults: fixture.defaults, autosaveDelay: .seconds(3600))
        try await restarted.bootstrap()
        XCTAssertEqual(restarted.document(docA)?.body, "local\n")

        let reattached = VaultWorkspaceRuntime(
            storageLocation: fixture.location,
            cloudKitTransportFactory: { ReauditPR2CKTransport(server: server) }
        )
        await reattached.attachIfAdopted(session: restarted)
        XCTAssertEqual(
            reattached.pendingCloudKitConflictCount,
            1,
            "attachIfAdopted must restore CloudKit conflicts from disk"
        )

        try restarted.applyDocumentEdits([
            ProjectDocumentEdit(key: keyA, expectedBody: "local\n", body: "local-2\n"),
            ProjectDocumentEdit(key: keyB, expectedBody: "baseB\n", body: "sibling-2\n")
        ])
        try await restarted.saveNow()
        try await restarted.suspend()
        try await restarted.resume()

        XCTAssertEqual(
            restarted.document(docA)?.body,
            "local-2\n",
            "Conflict edit after attach must survive suspend/resume"
        )
        XCTAssertEqual(restarted.document(docB)?.body, "sibling-2\n")

        let verify = ProjectSession(store: fixture.store, defaults: fixture.defaults, autosaveDelay: .seconds(3600))
        try await verify.bootstrap()
        XCTAssertEqual(verify.document(docA)?.body, "local-2\n")
        XCTAssertEqual(verify.document(docB)?.body, "sibling-2\n")
        reattached.detach()
    }

    // MARK: - P0-E: Switching projects never contaminates Project B with Project A's remote config

    func testP0_E_UpdateAutoBackupPolicyAfterProjectSwitchNeverContaminatesProjectB() async throws {
        let fixture = try await makeSessionFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let projectB = WritingProject(
            id: WritingProjectID(),
            title: "비밀 원고 B",
            mode: .fiction,
            documents: [WritingDocument(id: WritingDocumentID(), title: "B1", body: "b\n", kind: .manuscript)]
        )
        try await fixture.store.save(projectB)

        let credStore = ReauditInMemoryCredStore()
        let transport = ReauditFakeGitHTTPTransport()
        let runtime = VaultWorkspaceRuntime(storageLocation: fixture.location)
        _ = try await runtime.remoteBackup.connectAndSave(
            remoteURL: "https://github.com/author/novel-a.git",
            branch: "main",
            token: "ghp_secret_a",
            autoBackupPolicy: .manual,
            session: fixture.session,
            credentialStore: credStore,
            transport: transport
        )

        // Switch active project to B (with and without reconcileActiveProject).
        try await fixture.session.activateProject(id: projectB.id)
        runtime.reconcileActiveProject(session: fixture.session)

        await runtime.remoteBackup.updateAutoBackupPolicy(.onClose, session: fixture.session)
        XCTAssertNil(
            fixture.session.activeProject?.userData[ProjectGitRemoteConfig.userDataKey],
            "Project A's remote backup config must NEVER be written onto Project B"
        )
        runtime.detach()
    }

    // MARK: - P0-F: Same-Vault reopen preserves IME text committed in second willTransition

    func testP0_F_SameVaultReopenPreservesSecondWillTransitionIMEWithoutCASConflict() async throws {
        let fixture = try await makeSessionFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let runtime = VaultWorkspaceRuntime(storageLocation: fixture.location)
        let vaultDest = fixture.location.vaultsDirectory.appendingPathComponent("ReopenIME2Vault", isDirectory: true)
        _ = try await runtime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: vaultDest)

        let docA = fixture.project.documents[0].id
        let keyA = ProjectDocumentKey(projectID: fixture.project.id, documentID: docA)
        var transitionCount = 0
        fixture.session.willTransition = { [weak session = fixture.session] in
            transitionCount += 1
            if let session {
                try? session.applyDocumentEdits([
                    ProjectDocumentEdit(key: keyA, expectedBody: "baseA\n", body: "조합완료\n")
                ])
            }
        }

        try await runtime.openVaultV2(at: vaultDest, session: fixture.session)
        XCTAssertEqual(
            transitionCount,
            1,
            "openVaultV2 must execute exactly ONE willTransition so no stale snapshot gap exists"
        )
        XCTAssertEqual(fixture.session.document(docA)?.body, "조합완료\n", "willTransition IME commit must be adopted")
        XCTAssertEqual(try String(contentsOf: vaultDest.appendingPathComponent("1장.md"), encoding: .utf8), "조합완료\n")

        try fixture.session.applyDocumentEdits([
            ProjectDocumentEdit(key: keyA, expectedBody: "조합완료\n", body: "후속\n")
        ])
        try await fixture.session.saveNow()
        XCTAssertEqual(try String(contentsOf: vaultDest.appendingPathComponent("1장.md"), encoding: .utf8), "후속\n")
        runtime.detach()
    }

    // MARK: - P1: Local restore from trash vs remote permanent delete preserves restore intent & conflict

    func testP1_LocalRestoreVsRemoteDeletePreservesRestoreIntentAndConflict() async throws {
        let docA = WritingDocument(id: WritingDocumentID(), title: "1장", body: "baseA\n", kind: .manuscript)
        let docB = WritingDocument(id: WritingDocumentID(), title: "2장", body: "baseB\n", kind: .manuscript)
        let fixture = try await makeSessionFixture(documents: [docA, docB])
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let server = ReauditPR2CKServer()
        let fetchGate = ReauditPR2Gate()
        let runtime = VaultWorkspaceRuntime(
            storageLocation: fixture.location,
            cloudKitTransportFactory: { ReauditPR2CKTransport(server: server, fetchGate: fetchGate) }
        )
        let vaultDest = fixture.location.vaultsDirectory.appendingPathComponent(
            "RestoreVsDeleteVault",
            isDirectory: true
        )
        _ = try await runtime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: vaultDest)
        try runtime.updateSyncPolicy(.managedCloudKit(), session: fixture.session)

        // Start with docB in trash synced to both devices.
        try fixture.session.applyNavigation(.trash(.document(docB.id)), projectID: fixture.project.id)
        try await fixture.session.saveNow()
        await runtime.syncCloudKitNow(session: fixture.session)

        let deviceBRoot = try makeTempDir("restore-b").appendingPathComponent("VaultB", isDirectory: true)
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
            transportFactory: { ReauditPR2CKTransport(server: server) }
        )
        _ = try await engineB.syncNow()
        try await storeB.deleteDocument(id: docB.id, moveToTrash: false)
        _ = try await engineB.syncNow()

        await fetchGate.arm()
        let syncTask = Task { @MainActor in
            await runtime.syncCloudKitNow(session: fixture.session)
        }
        await fetchGate.waitUntilEntered()
        // Device A restores docB from trash while Device B permanently deleted it.
        try fixture.session.applyNavigation(.restore(.document(docB.id)), projectID: fixture.project.id)
        await fetchGate.release()
        await syncTask.value

        XCTAssertNotNil(
            fixture.session.document(docB.id),
            "Restored document must be preserved on restore-vs-delete race"
        )
        XCTAssertFalse(fixture.session.activeProject?.trashedDocumentIDs.contains(docB.id) == true)
        XCTAssertTrue(runtime.hasPendingConflicts, "Restore-vs-delete race must emit a deletion conflict")
        runtime.detach()
    }

    // MARK: - P1: loadCredentials epoch check prevents stale HTTP + saveCredentials rollback on stale transition

    func testP1_LoadCredentialsEpochGuardAndSaveCredentialsRollback() async throws {
        // Case A: Switching project during loadCredentials aborts BEFORE making any HTTP request.
        do {
            let fixture = try await makeSessionFixture()
            defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

            let projectA = fixture.project
            let projectB = WritingProject(
                id: WritingProjectID(),
                title: "B",
                mode: .fiction,
                documents: [WritingDocument(id: WritingDocumentID(), title: "B1", body: "b\n", kind: .manuscript)]
            )
            try await fixture.store.save(projectB)

            let loadGate = ReauditPR2Gate()
            let credStore = ReauditGatedCredStore(loadGate: loadGate)
            try await credStore.saveCredentials(
                ProjectGitRemoteCredentials(username: "x-access-token", token: "old-a"),
                for: projectA.id
            )
            let transport = ReauditFakeGitHTTPTransport()
            let controller = ProjectRemoteBackupController()

            await loadGate.arm()
            let task = Task { @MainActor in
                try await controller.connectAndSave(
                    remoteURL: "https://github.com/author/novel-a.git",
                    branch: "main",
                    token: nil,
                    autoBackupPolicy: .onClose,
                    session: fixture.session,
                    credentialStore: credStore,
                    transport: transport
                )
            }
            await loadGate.waitUntilEntered()
            try await fixture.session.activateProject(id: projectB.id)
            await loadGate.release()

            do {
                _ = try await task.value
                XCTFail("Expected staleRuntime after project switch during loadCredentials")
            } catch let error as ProjectSessionError {
                XCTAssertEqual(error, .staleRuntime)
            }
            let sentCount = await transport.requestCount()
            XCTAssertEqual(
                sentCount,
                0,
                "Stale connectAndSave must send ZERO HTTP requests after loadCredentials switch"
            )
        }

        // Case B: Reactivating same project (epoch bump) during saveCredentials rolls back previous token.
        do {
            let fixture = try await makeSessionFixture()
            defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

            let projectA = fixture.project
            let saveGate = ReauditPR2Gate()
            let credStore = ReauditGatedCredStore(saveGate: saveGate)
            try await credStore.saveCredentials(
                ProjectGitRemoteCredentials(username: "x-access-token", token: "old-a"),
                for: projectA.id
            )
            let transport = ReauditFakeGitHTTPTransport()
            let controller = ProjectRemoteBackupController()

            await saveGate.arm()
            let task = Task { @MainActor in
                try await controller.connectAndSave(
                    remoteURL: "https://github.com/author/novel-a.git",
                    branch: "main",
                    token: "new-token-a",
                    autoBackupPolicy: .onClose,
                    session: fixture.session,
                    credentialStore: credStore,
                    transport: transport
                )
            }
            await saveGate.waitUntilEntered()
            // Re-activate the same project ID so activationEpoch advances.
            try await fixture.session.activateProject(id: projectA.id)
            await saveGate.release()

            do {
                _ = try await task.value
                XCTFail("Expected staleRuntime after epoch bump during saveCredentials")
            } catch let error as ProjectSessionError {
                XCTAssertEqual(error, .staleRuntime)
            }
            let afterCreds = try await credStore.loadCredentials(for: projectA.id)
            XCTAssertEqual(afterCreds?.token, "old-a", "Previous credential token must be rolled back on staleRuntime")
        }
    }
}

// MARK: - Deterministic Helpers

private actor ReauditPR2Gate {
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
        await withCheckedContinuation { enteredWaiters.append($0) }
    }

    func pauseIfArmed() async {
        guard armed else { return }
        armed = false
        entered = true
        let waiters = enteredWaiters
        enteredWaiters.removeAll()
        for w in waiters {
            w.resume()
        }
        await withCheckedContinuation { releaseWaiters.append($0) }
    }

    func release() {
        let waiters = releaseWaiters
        releaseWaiters.removeAll()
        for w in waiters {
            w.resume()
        }
    }
}

private actor ReauditPR2CKServer {
    private var records: [String: VaultCloudKitRecord] = [:]
    private var deletedIDs: [String: VaultCloudKitRecordID] = [:]
    private var seq = 0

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
                record.serverChangeTag = "tag-\(seq)"
                records[name] = record
                deletedIDs.removeValue(forKey: name)
                saved.append(record)
            case .delete(let id):
                records.removeValue(forKey: id.recordName)
                deletedIDs[id.recordName] = id
                deleted.append(id)
            }
        }
        return VaultCloudKitSendBatchResult(
            savedRecords: saved,
            deletedRecordIDs: deleted,
            conflicts: conflicts,
            failedRetryable: [],
            updatedStateData: Data()
        )
    }

    func fetchChanges() -> VaultCloudKitFetchChangesResult {
        VaultCloudKitFetchChangesResult(
            fetchedRecords: Array(records.values),
            deletedRecordIDs: Array(deletedIDs.values),
            updatedStateData: Data("tok-\(seq)".utf8)
        )
    }

    func simulateRemoteRevision(documentID: WritingDocumentID, body: String) {
        let name = "doc-\(documentID.rawValue.uuidString.lowercased())"
        guard let existing = records[name] else { return }
        seq += 1
        let data = Data(body.utf8)
        records[name] = VaultCloudKitRecord(
            id: existing.id,
            relativePath: existing.relativePath,
            documentID: existing.documentID,
            title: existing.title,
            documentKind: existing.documentKind,
            folderPath: existing.folderPath,
            userDataKey: existing.userDataKey,
            assetReference: existing.assetReference,
            payload: data,
            contentHash: ProjectDigest.hash(data),
            serverChangeTag: "tag-\(seq)",
            modifiedAt: .now,
            originDeviceID: "remote",
            isDeleted: false
        )
    }

    func record(documentID: WritingDocumentID) -> VaultCloudKitRecord? {
        records["doc-\(documentID.rawValue.uuidString.lowercased())"]
    }
}

private final class ReauditPR2CKTransport: VaultCloudKitSyncTransport, @unchecked Sendable {
    let server: ReauditPR2CKServer
    let fetchGate: ReauditPR2Gate?

    init(server: ReauditPR2CKServer, fetchGate: ReauditPR2Gate? = nil) {
        self.server = server
        self.fetchGate = fetchGate
    }

    func sendChanges(_ changes: [VaultCloudKitPendingChange],
                     stateData: Data?) async throws -> VaultCloudKitSendBatchResult {
        await server.sendChanges(changes)
    }

    func fetchChanges(stateData: Data?) async throws -> VaultCloudKitFetchChangesResult {
        await fetchGate?.pauseIfArmed()
        return await server.fetchChanges()
    }
}

private actor ReauditInMemoryCredStore: ProjectGitCredentialStore {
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

private actor ReauditGatedCredStore: ProjectGitCredentialStore {
    private var storage: [WritingProjectID: ProjectGitRemoteCredentials] = [:]
    private let loadGate: ReauditPR2Gate?
    private let saveGate: ReauditPR2Gate?

    init(loadGate: ReauditPR2Gate? = nil, saveGate: ReauditPR2Gate? = nil) {
        self.loadGate = loadGate
        self.saveGate = saveGate
    }

    func loadCredentials(for projectID: WritingProjectID) async throws -> ProjectGitRemoteCredentials? {
        await loadGate?.pauseIfArmed()
        return storage[projectID]
    }

    func saveCredentials(_ credentials: ProjectGitRemoteCredentials, for projectID: WritingProjectID) async throws {
        await saveGate?.pauseIfArmed()
        storage[projectID] = credentials
    }

    func deleteCredentials(for projectID: WritingProjectID) async throws {
        storage[projectID] = nil
    }
}

private actor ReauditFakeGitHTTPTransport: ProjectGitHTTPTransport {
    private var count = 0

    func requestCount() -> Int {
        count
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        count += 1
        let url = request.url!
        if url.host == "api.github.com" {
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
