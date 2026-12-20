import Darwin
import Foundation
import os
@testable import PurloryCore
@testable import PurloryFoundation
@testable import PurloryStorage
@testable import PurloryWorkspaceUI
import XCTest

private final class PR2FaultFS: ProjectFileSystem, @unchecked Sendable {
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

private actor PR2CKServer: VaultCloudKitSyncTransport {
    private var rows: [String: VaultCloudKitRecord] = [:]
    private var deleted: [String: VaultCloudKitRecordID] = [:]
    private var onFetch: (@Sendable () async throws -> Void)?
    private var seq = 0

    func scheduleOnFetch(_ hook: @escaping @Sendable () async throws -> Void) {
        onFetch = hook
    }

    func revise(documentID: WritingDocumentID, body: String?) {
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
        } else if let existing = rows.removeValue(forKey: name) {
            deleted[name] = existing.id
        }
    }

    func record(documentID: WritingDocumentID) -> VaultCloudKitRecord? {
        rows["doc-\(documentID.rawValue.uuidString.lowercased())"]
    }

    func sendChanges(_ changes: [VaultCloudKitPendingChange],
                     stateData: Data?) async throws -> VaultCloudKitSendBatchResult {
        var saved: [VaultCloudKitRecord] = []
        var deletedIDs: [VaultCloudKitRecordID] = []
        for change in changes {
            switch change.kind {
            case .save(var rec):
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
            conflicts: [],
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
final class ReviewPR2DeleteScanTests: XCTestCase {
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
        let server: PR2CKServer
        let project: WritingProject
        let defaults: UserDefaults
        let suite: String
    }

    private func makeFixture(fileSystem: (any ProjectFileSystem)? = nil) async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("purlory-pr2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        tempDirs.append(root)
        let loc = PurloryStorageLocation(rootDirectory: root)
        let store = ProjectStore(root: loc.projectsDirectory)
        let suite = "purlory-pr2-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let session = ProjectSession(store: store, defaults: defaults, autosaveDelay: .seconds(3600))
        let docs = [
            WritingDocument(id: WritingDocumentID(), title: "S0", body: "v0", kind: .manuscript),
            WritingDocument(id: WritingDocumentID(), title: "S1", body: "v1", kind: .manuscript),
            WritingDocument(id: WritingDocumentID(), title: "S2", body: "v2", kind: .manuscript)
        ]
        let project = WritingProject(id: WritingProjectID(), title: "PR2", mode: .fiction, documents: docs)
        try await session.saveAndActivate(project)
        let vault = VaultV2Store(
            vaultRoot: loc.vaultsDirectory.appendingPathComponent("Vault", isDirectory: true),
            fileSystem: fileSystem ?? LocalProjectFileSystem()
        )
        let server = PR2CKServer()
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
        return Fixture(
            root: root,
            vault: vault,
            session: session,
            runtime: runtime,
            server: server,
            project: project,
            defaults: defaults,
            suite: suite
        )
    }

    func testP0_03_PurgePreservesExternalEditWrittenDuringManifestCommitAndBlocksRemoteDelete() async throws {
        let fs = PR2FaultFS()
        let f = try await makeFixture(fileSystem: fs)
        defer { f.runtime.detach()
            f.defaults.removePersistentDomain(forName: f.suite)
        }

        await f.runtime.syncCloudKitNow(session: f.session)
        let docC = f.project.documents[2].id
        let url = f.vault.vaultRoot.appendingPathComponent("S2.md")
        try f.session.applyNavigation(.trash(.document(docC)), projectID: f.project.id)
        try f.session.applyNavigation(.purge(.document(docC)), projectID: f.project.id)

        let injected = OSAllocatedUnfairLock(initialState: false)
        fs.beforeWrite = { file in
            if file.lastPathComponent == "project.json" {
                try Data("new during commit".utf8).write(to: url, options: .atomic)
                injected.withLock { $0 = true }
            }
        }
        do {
            try await f.session.saveNow()
            XCTFail("Expected conflict error when external edit arrived during purge commit")
        } catch is VaultV2OptimisticConflictError {}

        XCTAssertTrue(injected.withLock { $0 })
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "new during commit")
        let conflicts = try await f.vault.loadExternalConflicts()
        XCTAssertEqual(conflicts.first?.documentID, docC)
        XCTAssertEqual(conflicts.first?.externalDiskBody, "new during commit")

        // Sync must not push a deletion while conflict remains unresolved.
        fs.beforeWrite = nil
        let server = f.server
        let engine = VaultCloudKitSyncEngine(
            store: f.vault,
            policy: .managedCloudKit(),
            transportFactory: { server }
        )
        _ = try await engine.syncNow()
        let remote = await f.server.record(documentID: docC)
        XCTAssertEqual(remote?.payload, Data("v2".utf8))
    }

    func testP0_03_PurgeRejectsSymlinkReplacementAtCommitWithoutDeletingTarget() async throws {
        let fs = PR2FaultFS()
        let f = try await makeFixture(fileSystem: fs)
        defer { f.runtime.detach()
            f.defaults.removePersistentDomain(forName: f.suite)
        }

        let outside = f.root.appendingPathComponent("outside.txt")
        try Data("precious outside".utf8).write(to: outside)
        let docC = f.project.documents[2].id
        let url = f.vault.vaultRoot.appendingPathComponent("S2.md")
        try f.session.applyNavigation(.trash(.document(docC)), projectID: f.project.id)
        try f.session.applyNavigation(.purge(.document(docC)), projectID: f.project.id)

        fs.beforeWrite = { file in
            if file.lastPathComponent == "project.json" {
                try FileManager.default.removeItem(at: url)
                try FileManager.default.createSymbolicLink(at: url, withDestinationURL: outside)
            }
        }
        do {
            try await f.session.saveNow()
            XCTFail("Expected unsafe symlink error")
        } catch ProjectStoreError.unsafePath {
            // Expected: symlink replacement rejected before any unlink.
        } catch is VaultV2OptimisticConflictError {
            // Also acceptable if detected at lstat check.
        }

        XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "precious outside")
    }

    func testP0_04_ParentDirectoryReplacedByRegularFileBlocksDeletionOnDirectSyncAndReopen() async throws {
        let f = try await makeFixture()
        defer { f.runtime.detach()
            f.defaults.removePersistentDomain(forName: f.suite)
        }

        let docA = f.project.documents[0].id
        _ = try await f.vault.moveDocument(id: docA, toFolder: "part")
        await f.runtime.syncCloudKitNow(session: f.session)

        let folder = f.vault.vaultRoot.appendingPathComponent("part")
        let moved = f.root.appendingPathComponent("moved-part")
        try FileManager.default.moveItem(at: folder, to: moved)
        try Data("blocking regular file".utf8).write(to: folder)

        let server = f.server
        let engine = VaultCloudKitSyncEngine(
            store: f.vault,
            policy: .managedCloudKit(),
            transportFactory: { server }
        )
        do {
            _ = try await engine.syncNow()
            XCTFail("Expected direct sync to fail when parent dir is a regular file")
        } catch {}
        let firstRemote = await f.server.record(documentID: docA)
        XCTAssertEqual(firstRemote?.payload, Data("v0".utf8))

        do {
            _ = try await f.vault.reconcileDiskBaselineOnOpen()
            XCTFail("Expected reopen preflight to reject non-directory parent")
        } catch {}
        do {
            _ = try await engine.syncNow()
        } catch {}
        let manifest = try await f.vault.manifest()
        XCTAssertTrue(manifest.documents.contains { $0.id == docA })
        let secondRemote = await f.server.record(documentID: docA)
        XCTAssertEqual(secondRemote?.payload, Data("v0".utf8))

        // Control: restoring the folder reconnects cleanly under the original document ID.
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.moveItem(at: moved, to: folder)
        let reconciled = try await f.vault.reconcileDiskBaselineOnOpen()
        XCTAssertTrue(reconciled.manifest.documents.contains { $0.id == docA })
    }

    func testP0_04_GenuinelyDeletedParentDirectoryStillReconcilesDeletion() async throws {
        let f = try await makeFixture()
        defer { f.runtime.detach()
            f.defaults.removePersistentDomain(forName: f.suite)
        }

        let docA = f.project.documents[0].id
        _ = try await f.vault.moveDocument(id: docA, toFolder: "gone")
        try FileManager.default.removeItem(at: f.vault.vaultRoot.appendingPathComponent("gone"))
        let reconciled = try await f.vault.reconcileExternalChanges(generation: 1)
        XCTAssertFalse(reconciled.manifest.documents.contains { $0.id == docA })
    }

    func testP1_07_PurgeThenMidFetchAutosaveStillDetectsRemoteEditConflict() async throws {
        let f = try await makeFixture()
        defer { f.runtime.detach()
            f.defaults.removePersistentDomain(forName: f.suite)
        }

        let docC = f.project.documents[2].id
        await f.runtime.syncCloudKitNow(session: f.session)
        await f.server.revise(documentID: docC, body: "remote")
        let session = f.session
        let projectID = f.project.id
        await f.server.scheduleOnFetch {
            try await MainActor.run {
                try session.applyNavigation(.trash(.document(docC)), projectID: projectID)
                try session.applyNavigation(.purge(.document(docC)), projectID: projectID)
            }
            try await session.flush()
        }
        await f.runtime.syncCloudKitNow(session: f.session)
        let diagDocs = f.session.activeProject?.documents.map { "\($0.title):\($0.body)" } ?? []
        let diagErr = f.runtime.lastErrorMessage ?? "none"
        let diagConflicts = try await f.vault.loadExternalConflicts().count
        let diagCK = f.runtime.pendingCloudKitConflictCount
        let diagDisk = try await f.vault.load().documents.map { "\($0.title):\($0.body)" }
        XCTAssertEqual(
            f.session.document(docC)?.body,
            "remote",
            "docs=\(diagDocs) disk=\(diagDisk) err=\(diagErr) ext=\(diagConflicts) ck=\(diagCK)"
        )
        XCTAssertTrue(f.runtime.hasPendingConflicts)
        XCTAssertFalse(f.session.snapshotPendingPurgedDocumentIDs().contains(docC))

        await f.runtime.syncCloudKitNow(session: f.session)
        let remote = await f.server.record(documentID: docC)
        XCTAssertEqual(remote?.payload, Data("remote".utf8))
    }

    func testP1_07_SiblingSaveFailureDuringMergeStillRevokesPurgeQueueAndKeepsConflict() async throws {
        let fs = PR2FaultFS()
        let f = try await makeFixture(fileSystem: fs)
        defer { f.runtime.detach()
            f.defaults.removePersistentDomain(forName: f.suite)
        }

        let docA = f.project.documents[0].id
        let docC = f.project.documents[2].id
        await f.runtime.syncCloudKitNow(session: f.session)
        await f.server.revise(documentID: docC, body: "remote")
        let session = f.session
        let projectID = f.project.id
        await f.server.scheduleOnFetch {
            try await MainActor.run {
                try session.applyNavigation(.trash(.document(docC)), projectID: projectID)
                try session.applyNavigation(.purge(.document(docC)), projectID: projectID)
                try session.applyDocumentEdits([
                    ProjectDocumentEdit(
                        key: ProjectDocumentKey(projectID: projectID, documentID: docA),
                        expectedBody: nil,
                        body: "local new"
                    )
                ])
            }
            fs.beforeWrite = { url in
                if url.lastPathComponent == "S0.md" {
                    throw CocoaError(.fileWriteUnknown)
                }
            }
        }
        await f.runtime.syncCloudKitNow(session: f.session)
        let journal = try await f.vault.loadExternalConflicts()
        let queued = f.session.snapshotPendingPurgedDocumentIDs().contains(docC)
        XCTAssertTrue(journal.contains { $0.documentID == docC })
        XCTAssertFalse(queued)
        XCTAssertEqual(f.runtime.pendingExternalConflictCount, 1)

        fs.beforeWrite = nil
        try await f.session.flush()
        let loaded = try await f.vault.load()
        XCTAssertEqual(loaded.documents.first { $0.id == docC }?.body, "remote")
        XCTAssertFalse(f.session.snapshotPendingPurgedDocumentIDs().contains(docC))
    }
}
