import Darwin
import Foundation
import os
@testable import PurloryCore
@testable import PurloryFoundation
@testable import PurloryStorage
@testable import PurloryWorkspaceUI
import XCTest

private final class PR3FaultFS: ProjectFileSystem, @unchecked Sendable {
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

private actor PR3CKServer: VaultCloudKitSyncTransport {
    private var rows: [String: VaultCloudKitRecord] = [:]
    private var deleted: [String: VaultCloudKitRecordID] = [:]
    private var rejectNames = Set<String>()
    private var seq = 0

    func revise(recordName: String, body: String?, rejectNext: Bool = false) {
        if let body {
            guard let existing = rows[recordName] else { return }
            seq += 1
            let data = Data(body.utf8)
            rows[recordName] = VaultCloudKitRecord(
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
            if rejectNext { rejectNames.insert(recordName) }
        } else if let existing = rows.removeValue(forKey: recordName) {
            deleted[recordName] = existing.id
            if rejectNext { rejectNames.insert(recordName) }
        }
    }

    func sendChanges(_ changes: [VaultCloudKitPendingChange],
                     stateData: Data?) async throws -> VaultCloudKitSendBatchResult {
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
        VaultCloudKitFetchChangesResult(
            fetchedRecords: Array(rows.values),
            deletedRecordIDs: Array(deleted.values),
            updatedStateData: Data("tok-\(seq)".utf8)
        )
    }
}

@MainActor
final class ReviewPR3ResolutionTests: XCTestCase {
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
        let vault: VaultV2Store
        let session: ProjectSession
        let runtime: VaultWorkspaceRuntime
        let server: PR3CKServer
        let engine: VaultCloudKitSyncEngine
        let project: WritingProject
        let defaults: UserDefaults
        let suite: String
    }

    private func makeFixture(fileSystem: (any ProjectFileSystem)? = nil) async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("purlory-pr3-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        tempDirs.append(root)
        let loc = PurloryStorageLocation(rootDirectory: root)
        let store = ProjectStore(root: loc.projectsDirectory)
        let suite = "purlory-pr3-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let session = ProjectSession(store: store, defaults: defaults, autosaveDelay: .seconds(3600))
        let docs = [
            WritingDocument(id: WritingDocumentID(), title: "S0", body: "v0", kind: .manuscript),
            WritingDocument(id: WritingDocumentID(), title: "S1", body: "v1", kind: .manuscript),
            WritingDocument(id: WritingDocumentID(), title: "S2", body: "v2", kind: .manuscript)
        ]
        let project = WritingProject(id: WritingProjectID(), title: "PR3", mode: .fiction, documents: docs)
        try await session.saveAndActivate(project)
        let vault = VaultV2Store(
            vaultRoot: loc.vaultsDirectory.appendingPathComponent("Vault", isDirectory: true),
            fileSystem: fileSystem ?? LocalProjectFileSystem()
        )
        let server = PR3CKServer()
        let runtime = VaultWorkspaceRuntime(
            storageLocation: loc,
            cloudKitTransportFactory: { server }
        )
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
        let engine = VaultCloudKitSyncEngine(
            store: vault,
            policy: .managedCloudKit(),
            transportFactory: { server }
        )
        return Fixture(
            root: root,
            vault: vault,
            session: session,
            runtime: runtime,
            server: server,
            engine: engine,
            project: project,
            defaults: defaults,
            suite: suite
        )
    }

    private func createDocumentConflict(
        in f: Fixture,
        docIndex: Int = 0,
        remoteBody: String? = "peer edit"
    ) async throws -> UUID {
        _ = try await f.engine.syncNow()
        let doc = f.project.documents[docIndex]
        let recName = "doc-\(doc.id.rawValue.uuidString.lowercased())"
        await f.server.revise(recordName: recName, body: remoteBody, rejectNext: true)
        _ = try await f.vault.updateDocument(id: doc.id, body: "local changed")
        _ = try await f.engine.syncNow()
        let conflicts = await f.engine.unresolvedConflicts()
        return try XCTUnwrap(conflicts.first { $0.documentID == doc.id }?.id)
    }

    func testP0_05_AcceptRemoteAndRollbackNeverOverwriteExternalEdit() async throws {
        let fs = PR3FaultFS()
        let f = try await makeFixture(fileSystem: fs)
        defer { f.runtime.detach()
            f.defaults.removePersistentDomain(forName: f.suite)
        }

        let conflictID = try await createDocumentConflict(in: f, docIndex: 0, remoteBody: "peer edit")
        let s0 = f.vault.vaultRoot.appendingPathComponent("S0.md")
        try Data("external after conflict".utf8).write(to: s0, options: .atomic)
        do {
            try await f.engine.resolveConflict(id: conflictID, resolution: .acceptRemote)
            XCTFail("Expected CAS failure preserving external edit")
        } catch {}
        XCTAssertEqual(try String(contentsOf: s0, encoding: .utf8), "external after conflict")
        let remaining = await f.engine.unresolvedConflicts()
        XCTAssertEqual(remaining.first?.id, conflictID)

        // Restore disk baseline and inject external edit right when cloudkit-state.json write fails during rollback.
        try Data("local changed".utf8).write(to: s0, options: .atomic)
        let injected = OSAllocatedUnfairLock(initialState: false)
        fs.beforeWrite = { url in
            if url.lastPathComponent == "cloudkit-state.json" {
                try Data("new external prose".utf8).write(to: s0, options: .atomic)
                injected.withLock { $0 = true }
                throw CocoaError(.fileWriteUnknown)
            }
        }
        do {
            try await f.engine.resolveConflict(id: conflictID, resolution: .acceptRemote)
            XCTFail("Expected rollback conflict error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Rollback issues"))
        }
        XCTAssertTrue(injected.withLock { $0 })
        XCTAssertEqual(try String(contentsOf: s0, encoding: .utf8), "new external prose")
    }

    func testP0_05_LegacyConflictWithoutDiskBaselineIsRejectedSafely() async throws {
        let f = try await makeFixture()
        defer { f.runtime.detach()
            f.defaults.removePersistentDomain(forName: f.suite)
        }

        let conflictID = try await createDocumentConflict(in: f, docIndex: 0)
        let stateURL = f.vault.vaultRoot.appendingPathComponent(".purlory/sync/cloudkit-state.json")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as? [String: Any])
        var list = try XCTUnwrap(json["unresolvedConflicts"] as? [[String: Any]])
        list[0].removeValue(forKey: "diskBaselineHash")
        json["unresolvedConflicts"] = list
        try JSONSerialization.data(withJSONObject: json).write(to: stateURL, options: .atomic)

        do {
            try await f.engine.resolveConflict(id: conflictID, resolution: .acceptRemote)
            XCTFail("Legacy conflict without diskBaselineHash must require manual re-inspection")
        } catch let error as VaultSyncPolicyError {
            XCTAssertTrue(error.localizedDescription.contains("disk baseline"))
        }
    }

    func testP0_05_SaveBothAsCopyRollbackPreservesExternallyEditedCopy() async throws {
        let fs = PR3FaultFS()
        let f = try await makeFixture(fileSystem: fs)
        defer { f.runtime.detach()
            f.defaults.removePersistentDomain(forName: f.suite)
        }

        let conflictID = try await createDocumentConflict(in: f, docIndex: 0)
        let forkURL = f.vault.vaultRoot.appendingPathComponent("fork.md")
        fs.beforeWrite = { url in
            if url.lastPathComponent == "cloudkit-state.json" {
                try Data("edited copy prose".utf8).write(to: forkURL, options: .atomic)
                throw CocoaError(.fileWriteUnknown)
            }
        }
        do {
            try await f.engine.resolveConflict(id: conflictID, resolution: .saveBothAsCopy(copyTitle: "fork"))
            XCTFail("Expected state write failure")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Rollback issues"))
        }
        XCTAssertEqual(try String(contentsOf: forkURL, encoding: .utf8), "edited copy prose")
    }

    func testP0_06_ExternalEditedCopyRollbackPreservesCopyAndOriginal() async throws {
        let fs = PR3FaultFS()
        let f = try await makeFixture(fileSystem: fs)
        defer { f.runtime.detach()
            f.defaults.removePersistentDomain(forName: f.suite)
        }

        let docA = f.project.documents[0].id
        let s0 = f.vault.vaultRoot.appendingPathComponent("S0.md")
        try Data("peer".utf8).write(to: s0, options: .atomic)
        let conflict = VaultV2Conflict(
            projectID: f.project.id,
            generation: 0,
            documentID: docA,
            relativePath: "S0.md",
            localUnsavedBody: "local",
            externalDiskBody: "peer",
            baseContentHash: ProjectDigest.hash(Data("v0".utf8)),
            externalContentHash: ProjectDigest.hash(Data("peer".utf8)),
            isExternalDeletion: false
        )
        try await f.vault.saveExternalConflicts([conflict])
        f.runtime.externalChanges.recordConflict(conflict)

        let forkURL = f.vault.vaultRoot.appendingPathComponent("fork.md")
        fs.beforeWrite = { url in
            if url.lastPathComponent == "S0.md" {
                try Data("unsaved external".utf8).write(to: forkURL, options: .atomic)
                throw CocoaError(.fileWriteUnknown)
            }
        }
        do {
            try await f.runtime.resolveExternalConflict(
                conflict.id,
                resolution: .saveBothAsCopy(copyTitle: "fork"),
                session: f.session
            )
            XCTFail("Expected S0 write failure")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Rollback issues"))
        }
        XCTAssertEqual(try String(contentsOf: s0, encoding: .utf8), "peer")
        XCTAssertEqual(try String(contentsOf: forkURL, encoding: .utf8), "unsaved external")
    }

    func testP1_09_SyncFolderReadOnlyPreventsOriginalAndCopyMutation() async throws {
        let f = try await makeFixture()
        defer { f.runtime.detach()
            f.defaults.removePersistentDomain(forName: f.suite)
        }

        let docA = f.project.documents[0].id
        let s0 = f.vault.vaultRoot.appendingPathComponent("S0.md")
        try Data("peer".utf8).write(to: s0, options: .atomic)
        let conflict = VaultV2Conflict(
            projectID: f.project.id,
            generation: 0,
            documentID: docA,
            relativePath: "S0.md",
            localUnsavedBody: "local",
            externalDiskBody: "peer",
            baseContentHash: ProjectDigest.hash(Data("v0".utf8)),
            externalContentHash: ProjectDigest.hash(Data("peer".utf8)),
            isExternalDeletion: false
        )
        try await f.vault.saveExternalConflicts([conflict])
        f.runtime.externalChanges.recordConflict(conflict)

        let syncDir = f.vault.vaultRoot.appendingPathComponent(".purlory/sync")
        chmod(syncDir.path, 0o555)
        defer { chmod(syncDir.path, 0o755) }

        do {
            try await f.runtime.resolveExternalConflict(
                conflict.id,
                resolution: .saveBothAsCopy(copyTitle: "fork"),
                session: f.session
            )
            XCTFail("Expected failure with read-only sync directory")
        } catch {}
        XCTAssertEqual(try String(contentsOf: s0, encoding: .utf8), "peer")
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.vault.vaultRoot.appendingPathComponent("fork.md").path))
        chmod(syncDir.path, 0o755)
        let persisted = try await f.vault.loadExternalConflicts()
        XCTAssertEqual(persisted.first?.id, conflict.id)
    }

    func testP1_10_DeletionRollbackRestoresExactOrderAndTrashMembership() async throws {
        let fs = PR3FaultFS()
        let f = try await makeFixture(fileSystem: fs)
        defer { f.runtime.detach()
            f.defaults.removePersistentDomain(forName: f.suite)
        }

        let docB = f.project.documents[1].id
        try f.session.applyNavigation(.trash(.document(docB)), projectID: f.project.id)
        try await f.session.saveNow()
        let conflictID = try await createDocumentConflict(in: f, docIndex: 1, remoteBody: nil)
        let before = try await f.vault.loadStrict()

        fs.beforeWrite = { url in
            if url.lastPathComponent == "cloudkit-state.json" {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        do {
            try await f.engine.resolveConflict(id: conflictID, resolution: .acceptRemote)
            XCTFail("Expected state write failure")
        } catch {}
        fs.beforeWrite = nil

        let rolled = try await f.vault.loadStrict()
        XCTAssertEqual(rolled.documents.map(\.id), before.documents.map(\.id))
        XCTAssertEqual(rolled.trashedDocumentIDs, before.trashedDocumentIDs)
        let remaining = await f.engine.unresolvedConflicts()
        XCTAssertEqual(remaining.first?.id, conflictID)
    }

    func testP1_11_InterruptedCopyRetryReusesDeterministicCopyWithoutDuplicating() async throws {
        let fs = PR3FaultFS()
        let f = try await makeFixture(fileSystem: fs)
        defer { f.runtime.detach()
            f.defaults.removePersistentDomain(forName: f.suite)
        }

        let conflictID = try await createDocumentConflict(in: f, docIndex: 0, remoteBody: "peer edit")
        let armed = OSAllocatedUnfairLock(initialState: false)
        fs.beforeWrite = { url in
            if url.lastPathComponent == "cloudkit-state.json" {
                armed.withLock { $0 = true }
                throw CocoaError(.fileWriteUnknown)
            }
            if url.lastPathComponent == "project.json", armed.withLock({ $0 }) {
                throw CocoaError(.fileWriteNoPermission)
            }
        }
        do {
            try await f.engine.resolveConflict(id: conflictID, resolution: .saveBothAsCopy(copyTitle: "fork"))
            XCTFail("Expected double fault")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Rollback issues"))
        }
        fs.beforeWrite = nil
        try await f.engine.resolveConflict(id: conflictID, resolution: .saveBothAsCopy(copyTitle: "fork"))
        let after = try await f.vault.loadStrict()
        XCTAssertEqual(after.documents.filter { $0.body == "peer edit" }.count, 1)
    }

    func testP1_12_UserDataCopyKeyCollisionAllocatesUniqueKeyWithoutOverwriting() async throws {
        let f = try await makeFixture()
        defer { f.runtime.detach()
            f.defaults.removePersistentDomain(forName: f.suite)
        }

        _ = try await f.engine.syncNow()
        var project = try await f.vault.load()
        project.userData["decision.json"] = Data("local".utf8)
        _ = try await f.vault.save(project)

        let conflictID = UUID()
        let collidingKey = "decision.json.conflict-\(String(conflictID.uuidString.prefix(8)).lowercased())"
        project.userData[collidingKey] = Data("earlier decision".utf8)
        _ = try await f.vault.save(project)

        let zone = "PurloryVault-\(f.project.id.rawValue.uuidString.lowercased())"
        let recID = VaultCloudKitRecordID(zoneName: zone, recordName: "userdata-decision", recordType: .userData)
        let conflict = VaultCloudKitConflict(
            id: conflictID,
            recordID: recID,
            relativePath: ".purlory/user-data/decision.json",
            title: "decision.json",
            userDataKey: "decision.json",
            localData: Data("local".utf8),
            remoteData: Data("remote".utf8),
            localContentHash: ProjectDigest.hash(Data("local".utf8)),
            remoteContentHash: ProjectDigest.hash(Data("remote".utf8)),
            baseContentHash: ProjectDigest.hash(Data("base".utf8)),
            remoteDeviceID: "peer",
            diskBaselineHash: ProjectDigest.hash(Data("local".utf8))
        )
        let stateURL = f.vault.vaultRoot.appendingPathComponent(".purlory/sync/cloudkit-state.json")
        var state = try JSONDecoder().decode(VaultCloudKitStateSerialization.self, from: Data(contentsOf: stateURL))
        state.unresolvedConflicts.append(conflict)
        try JSONEncoder().encode(state).write(to: stateURL, options: .atomic)

        try await f.engine.resolveConflict(id: conflictID, resolution: .saveBothAsCopy(copyTitle: nil))
        let after = try await f.vault.loadStrict()
        XCTAssertEqual(after.userData["decision.json"], Data("local".utf8))
        XCTAssertEqual(after.userData[collidingKey], Data("earlier decision".utf8))
        XCTAssertTrue(after.userData.values.contains(Data("remote".utf8)))
    }

    func testProjectMetadataSaveBothAsCopyIsExplicitlyRejected() async throws {
        let f = try await makeFixture()
        defer { f.runtime.detach()
            f.defaults.removePersistentDomain(forName: f.suite)
        }

        _ = try await f.engine.syncNow()
        let zone = "PurloryVault-\(f.project.id.rawValue.uuidString.lowercased())"
        let metaID = VaultCloudKitRecordID(
            zoneName: zone,
            recordName: "meta-\(f.project.id.rawValue.uuidString.lowercased())",
            recordType: .projectMetadata
        )
        let conflict = VaultCloudKitConflict(
            id: UUID(),
            recordID: metaID,
            relativePath: ".purlory/project.json",
            title: "PR3",
            localData: Data("{}".utf8),
            remoteData: Data("{}".utf8),
            localContentHash: ProjectDigest.hash(Data("{}".utf8)),
            remoteContentHash: ProjectDigest.hash(Data("{}".utf8)),
            remoteDeviceID: "peer"
        )
        let stateURL = f.vault.vaultRoot.appendingPathComponent(".purlory/sync/cloudkit-state.json")
        var state = try JSONDecoder().decode(VaultCloudKitStateSerialization.self, from: Data(contentsOf: stateURL))
        state.unresolvedConflicts.append(conflict)
        try JSONEncoder().encode(state).write(to: stateURL, options: .atomic)

        do {
            try await f.engine.resolveConflict(id: conflict.id, resolution: .saveBothAsCopy(copyTitle: nil))
            XCTFail("Expected explicit error for projectMetadata saveBothAsCopy")
        } catch let error as VaultSyncPolicyError {
            XCTAssertTrue(error.localizedDescription.contains("unsupported"))
        }
    }
}
