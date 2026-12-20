import Foundation
import os
@testable import PurloryCore
@testable import PurloryFoundation
@testable import PurloryStorage
@testable import PurloryWorkspaceUI
import XCTest

private final class PR396FaultFS: ProjectFileSystem, @unchecked Sendable {
    private let local = LocalProjectFileSystem()
    private let lock = NSLock()
    private var _beforeWrite: ((URL) throws -> Void)?
    var beforeWrite: ((URL) throws -> Void)? {
        get { lock.withLock { _beforeWrite } }
        set { lock.withLock { _beforeWrite = newValue } }
    }

    func createDirectory(at url: URL) throws {
        try local.createDirectory(at: url)
    }

    func read(_ url: URL) throws -> Data {
        try local.read(url)
    }

    func fileExists(at url: URL) -> Bool {
        local.fileExists(at: url)
    }

    func version(of url: URL) throws -> ProjectFileVersion? {
        try local.version(of: url)
    }

    func writeAtomically(_ data: Data, to url: URL) throws {
        if let hook = beforeWrite { try hook(url) }
        try local.writeAtomically(data, to: url)
    }
}

private actor PR396CKServer: VaultCloudKitSyncTransport {
    private var rows: [String: VaultCloudKitRecord] = [:]
    private var deleted: [String: VaultCloudKitRecordID] = [:]
    private var rejectNames = Set<String>()
    private var onFetch: (@Sendable () async throws -> Void)?
    private var onSend: (@Sendable () async throws -> Void)?
    private var seq = 0

    func scheduleOnFetch(_ hook: (@Sendable () async throws -> Void)?) {
        onFetch = hook
    }

    func scheduleOnSend(_ hook: (@Sendable () async throws -> Void)?) {
        onSend = hook
    }

    func revise(documentID: WritingDocumentID, body: String?, rejectNext: Bool = false) {
        let name = "doc-\(documentID.rawValue.uuidString.lowercased())"
        if let body {
            guard let existing = rows[name] else { return }
            seq += 1
            let data = Data(body.utf8)
            rows[name] = VaultCloudKitRecord(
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
                serverChangeTag: "t-\(seq)",
                modifiedAt: .now,
                originDeviceID: "peer",
                isDeleted: false
            )
            if rejectNext { rejectNames.insert(name) }
        } else if let existing = rows.removeValue(forKey: name) {
            deleted[name] = existing.id
            if rejectNext { rejectNames.insert(name) }
        }
    }

    func record(documentID: WritingDocumentID) -> VaultCloudKitRecord? {
        rows["doc-\(documentID.rawValue.uuidString.lowercased())"]
    }

    func sendChanges(_ changes: [VaultCloudKitPendingChange],
                     stateData: Data?) async throws -> VaultCloudKitSendBatchResult {
        if let hook = onSend {
            onSend = nil
            try await hook()
        }
        var saved: [VaultCloudKitRecord] = []
        var deletedIDs: [VaultCloudKitRecordID] = []
        var conflicts: [VaultCloudKitServerConflict] = []
        for change in changes {
            switch change.kind {
            case .save(var rec):
                if rejectNames.remove(rec.id.recordName) != nil {
                    if let remote = rows[rec.id.recordName] {
                        conflicts.append(VaultCloudKitServerConflict(
                            localRecord: rec,
                            serverRecord: remote,
                            ancestorContentHash: change.baseContentHash
                        ))
                    }
                    continue
                }
                seq += 1
                rec.serverChangeTag = "t-\(seq)"
                rows[rec.id.recordName] = rec
                deleted.removeValue(forKey: rec.id.recordName)
                saved.append(rec)
            case .delete(let id):
                rows.removeValue(forKey: id.recordName)
                deleted[id.recordName] = id
                deletedIDs.append(id)
            }
        }
        return VaultCloudKitSendBatchResult(
            savedRecords: saved,
            deletedRecordIDs: deletedIDs,
            conflicts: conflicts,
            failedRetryable: [],
            updatedStateData: Data("tok-\(seq)".utf8)
        )
    }

    func fetchChanges(stateData: Data?) async throws -> VaultCloudKitFetchChangesResult {
        if let hook = onFetch {
            onFetch = nil
            try await hook()
        }
        return VaultCloudKitFetchChangesResult(
            fetchedRecords: Array(rows.values),
            deletedRecordIDs: Array(deleted.values),
            updatedStateData: Data("tok-\(seq)".utf8)
        )
    }
}

@MainActor
final class Reaudit395PR1Tests: XCTestCase {
    private var tempDirs: [URL] = []

    override func tearDown() async throws {
        for dir in tempDirs {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirs.removeAll()
        try await super.tearDown()
    }

    private struct Fixture {
        let root: URL
        let location: PurloryStorageLocation
        let store: ProjectStore
        let vault: VaultV2Store
        let session: ProjectSession
        let runtime: VaultWorkspaceRuntime
        let server: PR396CKServer
        let project: WritingProject
        let defaults: UserDefaults
        let suite: String
    }

    private func makeFixture(fileSystem: (any ProjectFileSystem)? = nil) async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("purlory-pr396-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        tempDirs.append(root)
        let loc = PurloryStorageLocation(rootDirectory: root)
        let store = ProjectStore(root: loc.projectsDirectory)
        let suite = "purlory-pr396-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let session = ProjectSession(store: store, defaults: defaults, autosaveDelay: .seconds(3600))
        let docs = [
            WritingDocument(id: WritingDocumentID(), title: "S0", body: "v0", kind: .manuscript),
            WritingDocument(id: WritingDocumentID(), title: "S1", body: "v1", kind: .manuscript),
            WritingDocument(id: WritingDocumentID(), title: "S2", body: "v2", kind: .manuscript)
        ]
        let project = WritingProject(id: WritingProjectID(), title: "PR396", mode: .fiction, documents: docs)
        try await session.saveAndActivate(project)
        let vault = VaultV2Store(
            vaultRoot: loc.vaultsDirectory.appendingPathComponent("Vault", isDirectory: true),
            fileSystem: fileSystem ?? LocalProjectFileSystem()
        )
        let server = PR396CKServer()
        let runtime = VaultWorkspaceRuntime(storageLocation: loc, cloudKitTransportFactory: { server })
        let manifest = try await vault.save(project)
        let persistence = VaultV2ProjectPersistence(store: vault)
        await persistence.seedBaseline(project: project, manifest: manifest)
        try await session.adoptPersistence(persistence, project: project, catalog: vault.assetCatalog())
        try session.vaultRegistry.recordActiveVault(
            projectID: project.id,
            vaultURL: vault.vaultRoot,
            ownership: .purloryManaged
        )
        await runtime.attachIfAdopted(session: session)
        try runtime.updateSyncPolicy(.managedCloudKit(), session: session)
        return Fixture(
            root: root,
            location: loc,
            store: store,
            vault: vault,
            session: session,
            runtime: runtime,
            server: server,
            project: project,
            defaults: defaults,
            suite: suite
        )
    }

    private func triggerServerClash(in f: Fixture) async throws -> UUID {
        await f.runtime.syncCloudKitNow(session: f.session)
        let docA = f.project.documents[0].id
        await f.server.revise(documentID: docA, body: "remote", rejectNext: true)
        try f.session.applyDocumentEdits([
            ProjectDocumentEdit(
                key: ProjectDocumentKey(projectID: f.project.id, documentID: docA),
                expectedBody: nil,
                body: "prior"
            )
        ])
        await f.runtime.syncCloudKitNow(session: f.session)
        return try XCTUnwrap(f.runtime.syncCoordinator?.cloudKitConflicts.first?.id)
    }

    func testP0_1_UnifiedRuntimeResolveBothAndKeepPreserveUnsavedDraft() async throws {
        // .saveBothAsCopy
        let f1 = try await makeFixture()
        defer { f1.runtime.detach()
            f1.defaults.removePersistentDomain(forName: f1.suite)
        }
        let id1 = try await triggerServerClash(in: f1)
        let docA1 = f1.project.documents[0].id
        try f1.session.applyDocumentEdits([
            ProjectDocumentEdit(
                key: ProjectDocumentKey(projectID: f1.project.id, documentID: docA1),
                expectedBody: nil,
                body: "after clash"
            )
        ])
        try await f1.runtime.resolveCloudKitConflict(
            id1,
            resolution: .saveBothAsCopy(copyTitle: "S0 copy"),
            session: f1.session
        )
        XCTAssertEqual(f1.session.document(docA1)?.body, "after clash")
        XCTAssertEqual(
            try String(contentsOf: f1.vault.vaultRoot.appendingPathComponent("S0.md"), encoding: .utf8),
            "after clash"
        )
        XCTAssertEqual(f1.runtime.pendingExternalConflictCount, 0)
        await f1.runtime.syncCloudKitNow(session: f1.session)
        let remote1 = await f1.server.record(documentID: docA1)
        XCTAssertEqual(remote1?.payload, Data("after clash".utf8))

        // .keepLocal
        let f2 = try await makeFixture()
        defer { f2.runtime.detach()
            f2.defaults.removePersistentDomain(forName: f2.suite)
        }
        let id2 = try await triggerServerClash(in: f2)
        let docA2 = f2.project.documents[0].id
        try f2.session.applyDocumentEdits([
            ProjectDocumentEdit(
                key: ProjectDocumentKey(projectID: f2.project.id, documentID: docA2),
                expectedBody: nil,
                body: "after clash keep"
            )
        ])
        try await f2.runtime.resolveCloudKitConflict(id2, resolution: .keepLocal, session: f2.session)
        XCTAssertEqual(f2.session.document(docA2)?.body, "after clash keep")
        XCTAssertEqual(f2.runtime.pendingExternalConflictCount, 0)
        await f2.runtime.syncCloudKitNow(session: f2.session)
        let remote2 = await f2.server.record(documentID: docA2)
        XCTAssertEqual(remote2?.payload, Data("after clash keep".utf8))
    }

    func testP0_3_ConcurrentSyncFetchAndRemoteRefreshPreserveLatestJournalDraft() async throws {
        let f = try await makeFixture()
        defer { f.runtime.detach()
            f.defaults.removePersistentDomain(forName: f.suite)
        }
        _ = try await triggerServerClash(in: f)
        let docA = f.project.documents[0].id
        let server = f.server
        let engine = VaultCloudKitSyncEngine(store: f.vault, policy: .managedCloudKit(), transportFactory: { server })
        let vault = f.vault
        await f.server.scheduleOnFetch {
            try await vault.updatePersistedConflictLocalBodies([docA: "latest mid-fetch"])
        }
        _ = try await engine.syncNow()
        var conflicts = await engine.unresolvedConflicts()
        XCTAssertEqual(conflicts.first?.localText, "latest mid-fetch")

        // Subsequent remote-only refresh must keep "latest mid-fetch" intact.
        await f.server.revise(documentID: docA, body: "remote2")
        _ = try await engine.syncNow()
        conflicts = await engine.unresolvedConflicts()
        XCTAssertEqual(conflicts.first?.localText, "latest mid-fetch")
        XCTAssertEqual(conflicts.first?.remoteText, "remote2")
    }

    func testP1_1_PreAttachMissingJournalFailsSaveAndDualWriteRollsBackFirstFile() async throws {
        let fs = PR396FaultFS()
        let f = try await makeFixture(fileSystem: fs)
        defer { f.runtime.detach()
            f.defaults.removePersistentDomain(forName: f.suite)
        }
        _ = try await triggerServerClash(in: f)
        let docA = f.project.documents[0].id
        let s0 = f.vault.vaultRoot.appendingPathComponent("S0.md")
        try Data("external".utf8).write(to: s0, options: .atomic)
        f.runtime.detach()

        let restarted = ProjectSession(store: f.store, defaults: f.defaults, autosaveDelay: .seconds(3600))
        try await restarted.bootstrap()

        // Delete CloudKit journal BEFORE attaching runtime -> save must fail!
        let ckURL = f.vault.vaultRoot.appendingPathComponent(".purlory/sync/cloudkit-state.json")
        let ckBackup = try Data(contentsOf: ckURL)
        try FileManager.default.removeItem(at: ckURL)
        try restarted.applyDocumentEdits([
            ProjectDocumentEdit(
                key: ProjectDocumentKey(projectID: f.project.id, documentID: docA),
                expectedBody: nil,
                body: "during fail"
            )
        ])
        do {
            try await restarted.saveNow()
            XCTFail("Expected missing CloudKit journal error before attach")
        } catch let error as VaultSyncPolicyError {
            XCTAssertTrue(error.localizedDescription.contains("Missing persisted conflict journal entries"))
        }

        // Restore ckURL and fail second write (cloudkit-state.json) via the injected fs -> external-conflicts.json must
        // roll back!
        try ckBackup.write(to: ckURL, options: .atomic)
        let extURL = f.vault.vaultRoot.appendingPathComponent(".purlory/sync/external-conflicts.json")
        let extBefore = try Data(contentsOf: extURL)
        let required = try await f.vault.loadRequiredConflictJournalEntries()
        XCTAssertFalse(required.isEmpty)
        fs.beforeWrite = { url in
            if url.lastPathComponent == "cloudkit-state.json" {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        defer { fs.beforeWrite = nil }
        do {
            try await f.vault.updatePersistedConflictLocalBodies(
                [docA: "during fail"],
                requiredEntries: required
            )
            XCTFail("Expected dual-write second failure")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .fileWriteUnknown)
        }
        let extAfter = try Data(contentsOf: extURL)
        XCTAssertEqual(extAfter, extBefore, "First journal must roll back when second write fails")
    }

    func testP1_2_PendingJournalCommitFromProjectADoesNotLeakIntoProjectB() async throws {
        let fs = PR396FaultFS()
        let f = try await makeFixture(fileSystem: fs)
        defer { f.runtime.detach()
            f.defaults.removePersistentDomain(forName: f.suite)
        }
        await f.runtime.syncCloudKitNow(session: f.session)
        let docC = f.project.documents[2].id
        await f.server.revise(documentID: docC, body: nil)
        let session = f.session
        let projectID = f.project.id
        await f.server.scheduleOnFetch {
            try await MainActor.run {
                try session.applyDocumentEdits([
                    ProjectDocumentEdit(
                        key: ProjectDocumentKey(projectID: projectID, documentID: docC),
                        expectedBody: nil,
                        body: "draft A"
                    )
                ])
            }
            fs.beforeWrite = { url in
                if url.lastPathComponent == "external-conflicts.json" {
                    throw CocoaError(.fileWriteNoPermission)
                }
            }
        }
        await f.runtime.syncCloudKitNow(session: f.session)
        XCTAssertEqual(f.session.savePhase, .failed)

        // Activate a separate Project B through another session and bootstrap into the original session.
        let otherSession = ProjectSession(store: f.store, defaults: f.defaults, autosaveDelay: .seconds(3600))
        let docB = WritingDocument(id: WritingDocumentID(), title: "B0", body: "bodyB", kind: .manuscript)
        let projectB = WritingProject(id: WritingProjectID(), title: "ProjectB", mode: .fiction, documents: [docB])
        try await otherSession.saveAndActivate(projectB)
        f.runtime.detach()

        try await f.session.loadActiveProject()
        XCTAssertEqual(f.session.activeProject?.id, projectB.id)
        try f.session.applyDocumentEdits([
            ProjectDocumentEdit(
                key: ProjectDocumentKey(projectID: projectB.id, documentID: docB.id),
                expectedBody: nil,
                body: "bodyB2"
            )
        ])
        try await f.session.saveNow()
        XCTAssertEqual(f.session.savePhase, .saved)
        fs.beforeWrite = nil
    }

    func testP1_3_RestartKeepLocalAllowsImmediateSiblingSave() async throws {
        let f = try await makeFixture()
        defer { f.runtime.detach()
            f.defaults.removePersistentDomain(forName: f.suite)
        }
        _ = try await triggerServerClash(in: f)
        let docA = f.project.documents[0].id
        let docB = f.project.documents[1].id
        try f.session.applyDocumentEdits([
            ProjectDocumentEdit(
                key: ProjectDocumentKey(projectID: f.project.id, documentID: docA),
                expectedBody: nil,
                body: "latest restart"
            )
        ])
        try await f.session.saveNow()
        f.runtime.detach()

        let restarted = ProjectSession(store: f.store, defaults: f.defaults, autosaveDelay: .seconds(3600))
        try await restarted.bootstrap()
        let server = f.server
        let reattached = VaultWorkspaceRuntime(storageLocation: f.location, cloudKitTransportFactory: { server })
        defer { reattached.detach() }
        await reattached.attachIfAdopted(session: restarted)
        try reattached.updateSyncPolicy(.managedCloudKit(), session: restarted)
        let conflictID = try XCTUnwrap(reattached.syncCoordinator?.cloudKitConflicts.first?.id)
        try await reattached.resolveCloudKitConflict(conflictID, resolution: .keepLocal, session: restarted)

        try restarted.applyDocumentEdits([
            ProjectDocumentEdit(
                key: ProjectDocumentKey(projectID: f.project.id, documentID: docB),
                expectedBody: nil,
                body: "sibling ok"
            )
        ])
        try await restarted.saveNow()
        XCTAssertEqual(restarted.savePhase, .saved)
    }

    func testP1_4_RebaselineInspectAndConfirmPreventsSilentOverwriteAndAllowsRecovery() async throws {
        let f = try await makeFixture()
        defer { f.runtime.detach()
            f.defaults.removePersistentDomain(forName: f.suite)
        }
        let conflictID = try await triggerServerClash(in: f)
        let stateURL = f.vault.vaultRoot.appendingPathComponent(".purlory/sync/cloudkit-state.json")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as? [String: Any])
        var list = try XCTUnwrap(json["unresolvedConflicts"] as? [[String: Any]])
        list[0].removeValue(forKey: "diskBaselineHash")
        json["unresolvedConflicts"] = list
        try JSONSerialization.data(withJSONObject: json).write(to: stateURL, options: .atomic)

        let preview = try await f.runtime.inspectCloudKitConflictForRebaseline(id: conflictID)
        XCTAssertEqual(preview.localDraftText, "prior")
        XCTAssertEqual(preview.remoteText, "remote")
        XCTAssertNotNil(preview.currentDiskHash)

        // Mutate disk after preview -> confirm must reject without overwriting!
        let s0 = f.vault.vaultRoot.appendingPathComponent("S0.md")
        try Data("typed during review".utf8).write(to: s0, options: .atomic)
        do {
            try await f.runtime.confirmCloudKitRebaselineAndResolve(
                id: conflictID,
                confirmedDiskHash: preview.currentDiskHash,
                resolution: .acceptRemote,
                session: f.session
            )
            XCTFail("Expected mismatch error when disk changed during review")
        } catch let error as VaultSyncPolicyError {
            XCTAssertTrue(error.localizedDescription.contains("changed while reviewing"))
        }
        XCTAssertEqual(try String(contentsOf: s0, encoding: .utf8), "typed during review")

        // Re-inspect and confirm with the fresh hash -> resolves cleanly.
        let freshPreview = try await f.runtime.inspectCloudKitConflictForRebaseline(id: conflictID)
        XCTAssertEqual(freshPreview.currentDiskText, "typed during review")
        try await f.runtime.confirmCloudKitRebaselineAndResolve(
            id: conflictID,
            confirmedDiskHash: freshPreview.currentDiskHash,
            resolution: .keepLocal,
            session: f.session
        )
        XCTAssertEqual(f.runtime.pendingCloudKitConflictCount, 0)
    }
}
