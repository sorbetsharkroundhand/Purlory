import AppKit
import Foundation
import XCTest
@testable import PurloryCore
@testable import PurloryFoundation
@testable import PurloryStorage
@testable import PurloryWorkspaceUI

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

    private func makeSessionFixture(
        projectTitle: String = "단일 저장소 소설",
        documents: [WritingDocument]? = nil
    ) async throws -> (
        root: URL,
        location: PurloryStorageLocation,
        store: ProjectStore,
        session: ProjectSession,
        project: WritingProject,
        defaults: UserDefaults,
        suite: String
    ) {
        let root = try makeTempDir("fixture")
        let location = PurloryStorageLocation(rootDirectory: root)
        let store = ProjectStore(root: location.projectsDirectory)
        let suite = "purlory-persistence-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let session = ProjectSession(store: store, defaults: defaults, autosaveDelay: .seconds(3600))
        let docs = documents ?? [
            WritingDocument(id: WritingDocumentID(), title: "1장", body: "초기 본문\n", kind: .manuscript),
        ]
        let project = WritingProject(id: WritingProjectID(), title: projectTitle, mode: .fiction, documents: docs)
        try await session.saveAndActivate(project)
        return (root, location, store, session, project, defaults, suite)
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
            ProjectDocumentEdit(key: key, expectedBody: "초기 본문\n", body: "DIRECT_PRIMARY_SAVE\n"),
        ])
        try await fixture.session.saveNow()

        // Vault v2 .md MUST be updated directly by session.saveNow(), while v1ProjectStore is NOT redundantly updated.
        let mdURL = vaultDest.appendingPathComponent("1장.md")
        XCTAssertEqual(try String(contentsOf: mdURL, encoding: .utf8), "DIRECT_PRIMARY_SAVE\n")
        let v1AfterPrimarySave = try await fixture.store.load(id: fixture.project.id)
        XCTAssertEqual(v1AfterPrimarySave.documents.first?.body, v1SnapshotBeforeEdits.documents.first?.body)

        // Leave unsaved edits dirty, then invoke ProjectTerminationCoordinator (simulating Cmd+Q before 800ms autosave).
        try fixture.session.applyDocumentEdits([
            ProjectDocumentEdit(key: key, expectedBody: "DIRECT_PRIMARY_SAVE\n", body: "FINAL_LINE_BEFORE_QUIT\n"),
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
        let vaultDest = fixture.location.vaultsDirectory.appendingPathComponent("TerminationConflictVault", isDirectory: true)
        _ = try await runtime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: vaultDest)
        let docID = try XCTUnwrap(fixture.project.documents.first?.id)
        let key = ProjectDocumentKey(projectID: fixture.project.id, documentID: docID)

        try fixture.session.applyDocumentEdits([
            ProjectDocumentEdit(key: key, expectedBody: "초기 본문\n", body: "로컬 종료 미저장 원고\n"),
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
        _ = try await storeB.save(WritingProject(id: fixture.project.id, title: fixture.project.title, mode: .fiction, documents: []))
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
                WritingDocument(id: doc1.id, title: "1장 수정", body: doc1.body, kind: .manuscript),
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

        // Verify commit was created inside Vault v2's `.git` containing human-readable `프롤로그.md` + `.purlory/project.json`.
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
        let onlineVault = onlineFixture.location.vaultsDirectory.appendingPathComponent("OnCloseOnlineVault", isDirectory: true)
        _ = try await onlineRuntime.migrateActiveProjectToVaultV2(session: onlineFixture.session, destinationURL: onlineVault)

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
        let offlineVault = offlineFixture.location.vaultsDirectory.appendingPathComponent("OnCloseOfflineVault", isDirectory: true)
        _ = try await offlineRuntime.migrateActiveProjectToVaultV2(session: offlineFixture.session, destinationURL: offlineVault)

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
            ProjectDocumentEdit(key: key, expectedBody: "초기.\n", body: "오프라인 종료 저장.\n"),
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
                  let text = String(data: stateData, encoding: .utf8),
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

    func sendChanges(_ changes: [VaultCloudKitPendingChange], stateData: Data?) async throws -> VaultCloudKitSendBatchResult {
        await server.sendChanges(changes)
    }

    func fetchChanges(stateData: Data?) async throws -> VaultCloudKitFetchChangesResult {
        await server.fetchChanges(stateData: stateData)
    }
}

private actor P1InMemoryCredentialStore: ProjectGitCredentialStore {
    private var storage: [WritingProjectID: ProjectGitRemoteCredentials] = [:]
    func loadCredentials(for projectID: WritingProjectID) async throws -> ProjectGitRemoteCredentials? { storage[projectID] }
    func saveCredentials(_ credentials: ProjectGitRemoteCredentials, for projectID: WritingProjectID) async throws { storage[projectID] = credentials }
    func deleteCredentials(for projectID: WritingProjectID) async throws { storage[projectID] = nil }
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
            return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/x-git-receive-pack-advertisement"])!)
        }
        // Respond to POST /git-receive-pack with clean report-status unpack ok + ref ok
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
        return (framed, HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/x-git-receive-pack-result"])!)
    }
}

private final class P1HangingHTTPTransport: ProjectGitHTTPTransport, @unchecked Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await Task.sleep(for: .seconds(60))
        throw URLError(.timedOut)
    }
}
