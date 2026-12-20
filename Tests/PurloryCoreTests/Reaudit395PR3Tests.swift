import Foundation
import os
@testable import PurloryCore
@testable import PurloryFoundation
@testable import PurloryStorage
@testable import PurloryWorkspaceUI
import XCTest

private final class PR398FaultFS: ProjectFileSystem, @unchecked Sendable {
    private let local = LocalProjectFileSystem()
    private let lock = NSLock()
    private var _beforeRead: ((URL) -> Void)?
    private var _beforeWrite: ((URL) throws -> Void)?

    var beforeRead: ((URL) -> Void)? {
        get { lock.withLock { _beforeRead } }
        set { lock.withLock { _beforeRead = newValue } }
    }

    var beforeWrite: ((URL) throws -> Void)? {
        get { lock.withLock { _beforeWrite } }
        set { lock.withLock { _beforeWrite = newValue } }
    }

    func createDirectory(at url: URL) throws {
        try local.createDirectory(at: url)
    }

    func read(_ url: URL) throws -> Data {
        if let hook = beforeRead { hook(url) }
        return try local.read(url)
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

private actor PR398CKServer: VaultCloudKitSyncTransport {
    private var rows: [String: VaultCloudKitRecord] = [:]
    private var deletedIDs: [String: VaultCloudKitRecordID] = [:]
    private var seq = 0
    private var onFetch: (@Sendable () async throws -> Void)?

    func scheduleOnFetch(_ hook: (@Sendable () async throws -> Void)?) {
        onFetch = hook
    }

    func record(documentID: WritingDocumentID) -> VaultCloudKitRecord? {
        rows["doc-\(documentID.rawValue.uuidString.lowercased())"]
    }

    func revise(documentID: WritingDocumentID, body: String) {
        let name = "doc-\(documentID.rawValue.uuidString.lowercased())"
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
    }

    func sendChanges(_ pending: [VaultCloudKitPendingChange],
                     stateData: Data?) async throws -> VaultCloudKitSendBatchResult {
        var saved: [VaultCloudKitRecord] = []
        var deleted: [VaultCloudKitRecordID] = []
        for item in pending {
            switch item.kind {
            case .save(let rec):
                seq += 1
                let stamped = VaultCloudKitRecord(
                    id: rec.id,
                    relativePath: rec.relativePath,
                    documentID: rec.documentID,
                    title: rec.title,
                    documentKind: rec.documentKind,
                    folderPath: rec.folderPath,
                    userDataKey: rec.userDataKey,
                    assetReference: rec.assetReference,
                    payload: rec.payload,
                    contentHash: rec.contentHash,
                    serverChangeTag: "t-\(seq)",
                    modifiedAt: rec.modifiedAt,
                    originDeviceID: rec.originDeviceID,
                    isDeleted: false
                )
                rows[rec.id.recordName] = stamped
                deletedIDs.removeValue(forKey: rec.id.recordName)
                saved.append(stamped)
            case .delete(let recID):
                rows.removeValue(forKey: recID.recordName)
                deletedIDs[recID.recordName] = recID
                deleted.append(recID)
            }
        }
        return VaultCloudKitSendBatchResult(
            savedRecords: saved,
            deletedRecordIDs: deleted,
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
            deletedRecordIDs: Array(deletedIDs.values),
            updatedStateData: Data("tok-\(seq)".utf8)
        )
    }
}

@MainActor
final class Reaudit395PR3Tests: XCTestCase {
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
        let fs: PR398FaultFS
        let vault: VaultV2Store
        let session: ProjectSession
        let runtime: VaultWorkspaceRuntime
        let server: PR398CKServer
        let engine: VaultCloudKitSyncEngine
        let project: WritingProject
        let suite: String
        let defaults: UserDefaults
    }

    private func makeFixture() async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("purlory-pr398-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        tempDirs.append(root)
        let fs = PR398FaultFS()
        let loc = PurloryStorageLocation(rootDirectory: root)
        let vault = VaultV2Store(
            vaultRoot: loc.vaultsDirectory.appendingPathComponent("Vault", isDirectory: true),
            fileSystem: fs
        )
        let store = ProjectStore(root: loc.projectsDirectory)
        let suite = "purlory-pr398-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let session = ProjectSession(store: store, defaults: defaults, autosaveDelay: .seconds(3600))
        let docs = [
            WritingDocument(id: WritingDocumentID(), title: "S0", body: "v0", kind: .manuscript),
            WritingDocument(id: WritingDocumentID(), title: "S1", body: "v1", kind: .manuscript),
            WritingDocument(id: WritingDocumentID(), title: "S2", body: "v2", kind: .manuscript)
        ]
        let project = WritingProject(id: WritingProjectID(), title: "PR398", mode: .fiction, documents: docs)
        let manifest = try await vault.save(project)
        let persistence = VaultV2ProjectPersistence(store: vault)
        await persistence.seedBaseline(project: project, manifest: manifest)
        try await session.adoptPersistence(persistence, project: project, catalog: vault.assetCatalog())
        try session.vaultRegistry.recordActiveVault(
            projectID: project.id,
            vaultURL: vault.vaultRoot,
            ownership: .purloryManaged
        )
        let server = PR398CKServer()
        let runtime = VaultWorkspaceRuntime(storageLocation: loc, cloudKitTransportFactory: { server })
        await runtime.attachIfAdopted(session: session)
        try runtime.updateSyncPolicy(.managedCloudKit(), session: session)
        let engine = VaultCloudKitSyncEngine(store: vault, policy: .managedCloudKit(), transportFactory: { server })
        return Fixture(
            root: root,
            fs: fs,
            vault: vault,
            session: session,
            runtime: runtime,
            server: server,
            engine: engine,
            project: project,
            suite: suite,
            defaults: defaults
        )
    }

    func testP0_4_WriteAheadIntentBlocksPreQueuedDeleteWhenRecordWriteFails() async throws {
        let f = try await makeFixture()
        defer { f.runtime.detach()
            f.defaults.removePersistentDomain(forName: f.suite)
        }
        _ = try await f.engine.syncNow()
        let docC = f.project.documents[2].id
        let fetchedRow = await f.server.record(documentID: docC)
        let remoteRow = try XCTUnwrap(fetchedRow)
        let s2 = f.vault.vaultRoot.appendingPathComponent("S2.md")
        let hookHit = OSAllocatedUnfairLock(initialState: false)
        f.fs.beforeWrite = { url in
            if url.lastPathComponent == "project.json" {
                try Data("first".utf8).write(to: s2, options: .atomic)
            }
            if url.lastPathComponent == "record.json" {
                hookHit.withLock { $0 = true }
                throw CocoaError(.fileWriteNoPermission)
            }
        }
        defer { f.fs.beforeWrite = nil }

        do {
            try await f.vault.deleteDocument(id: docC)
            XCTFail("Expected record.json write failure")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .fileWriteNoPermission)
        }
        XCTAssertTrue(hookHit.withLock { $0 })
        let recoveryState = try await f.vault.purgeRecoveryState()
        XCTAssertTrue(recoveryState.documentIDs.contains(docC))

        // Inject a pre-queued remote delete and verify sync defers it without deleting remote or discarding queue.
        try await f.vault.updateCloudKitStateAtomically { diskState in
            diskState.pendingChanges.append(
                VaultCloudKitPendingChange(kind: .delete(remoteRow.id), baseContentHash: remoteRow.contentHash)
            )
        }
        _ = try await f.engine.syncNow()
        let afterRemote = await f.server.record(documentID: docC)
        XCTAssertEqual(afterRemote?.payload, remoteRow.payload)
        let persisted = try await f.engine.persistedState()
        XCTAssertTrue(persisted.pendingChanges.contains(where: { $0.recordID == remoteRow.id }))
    }

    func testP0_4_CorruptOrOpaqueSlotBlocksRemoteDocumentDeletion() async throws {
        let f = try await makeFixture()
        defer { f.runtime.detach()
            f.defaults.removePersistentDomain(forName: f.suite)
        }
        _ = try await f.engine.syncNow()
        let docC = f.project.documents[2].id
        let fetchedRow = await f.server.record(documentID: docC)
        let remoteRow = try XCTUnwrap(fetchedRow)
        try await f.vault.deleteDocument(id: docC)

        // Create an opaque slot containing only a staged file (no record.json or intent.json).
        let opaqueSlot = f.vault.vaultRoot.appendingPathComponent(
            ".purlory/sync/purge-recovery/\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: opaqueSlot, withIntermediateDirectories: true)
        try Data("orphan".utf8).write(to: opaqueSlot.appendingPathComponent("S2.md"), options: .atomic)

        let recoveryState = try await f.vault.purgeRecoveryState()
        XCTAssertTrue(recoveryState.hasOpaqueRecoverySlot)
        try await f.vault.updateCloudKitStateAtomically { diskState in
            diskState.pendingChanges.append(
                VaultCloudKitPendingChange(kind: .delete(remoteRow.id), baseContentHash: remoteRow.contentHash)
            )
        }
        _ = try await f.engine.syncNow()
        let afterRemote = await f.server.record(documentID: docC)
        XCTAssertEqual(afterRemote?.payload, remoteRow.payload)
    }

    func testP0_4_ReplacementAppearingAfterRenameTriggersConflictAndBlocksRemoteDelete() async throws {
        let f = try await makeFixture()
        defer { f.runtime.detach()
            f.defaults.removePersistentDomain(forName: f.suite)
        }
        _ = try await f.engine.syncNow()
        let docC = f.project.documents[2].id
        let s2 = f.vault.vaultRoot.appendingPathComponent("S2.md")
        let hookHit = OSAllocatedUnfairLock(initialState: false)
        f.fs.beforeRead = { url in
            if url.path.contains("/purge-recovery/"), url.lastPathComponent == "S2.md" {
                do {
                    try Data("after move".utf8).write(to: s2, options: .atomic)
                    hookHit.withLock { $0 = true }
                } catch {
                    XCTFail("Failed to inject replacement edit: \(error)")
                }
            }
        }
        defer { f.fs.beforeRead = nil }

        try f.session.applyNavigation(.trash(.document(docC)), projectID: f.project.id)
        try f.session.applyNavigation(.purge(.document(docC)), projectID: f.project.id)
        do {
            try await f.session.flush()
            XCTFail("Expected post-move replacement conflict")
        } catch is VaultV2OptimisticConflictError {
            // Expected
        }
        XCTAssertTrue(hookHit.withLock { $0 })
        XCTAssertEqual(try String(contentsOf: s2, encoding: .utf8), "after move")
        _ = try await f.engine.syncNow()
        let remote = await f.server.record(documentID: docC)
        XCTAssertNotNil(remote)
    }

    func testP0_5_PreQueuedDeleteDeferredForExternalConflict() async throws {
        let f = try await makeFixture()
        defer { f.runtime.detach()
            f.defaults.removePersistentDomain(forName: f.suite)
        }
        _ = try await f.engine.syncNow()
        let docA = f.project.documents[0].id
        let fetchedRow = await f.server.record(documentID: docA)
        let remoteRow = try XCTUnwrap(fetchedRow)
        try await f.vault.deleteDocument(id: docA)
        try await f.vault.updateCloudKitStateAtomically { diskState in
            diskState.pendingChanges.append(
                VaultCloudKitPendingChange(kind: .delete(remoteRow.id), baseContentHash: remoteRow.contentHash)
            )
        }
        let clash = VaultV2Conflict(
            projectID: f.project.id,
            generation: 1,
            documentID: docA,
            relativePath: "S0.md",
            localUnsavedBody: "local",
            externalDiskBody: "peer",
            baseContentHash: remoteRow.contentHash,
            externalContentHash: ProjectDigest.hash(Data("peer".utf8)),
            isExternalDeletion: false
        )
        try await f.vault.saveExternalConflicts([clash])
        _ = try await f.engine.syncNow()
        let afterRemote = await f.server.record(documentID: docA)
        XCTAssertEqual(afterRemote?.payload, remoteRow.payload)
    }

    func testP0_5_ConcurrentRuntimeSyncCoalescesAndProtectsPurgedRemoteEdit() async throws {
        let f = try await makeFixture()
        defer { f.runtime.detach()
            f.defaults.removePersistentDomain(forName: f.suite)
        }
        await f.runtime.syncCloudKitNow(session: f.session)
        let docC = f.project.documents[2].id
        await f.server.revise(documentID: docC, body: "remote changed")

        let firstReached = OSAllocatedUnfairLock(initialState: false)
        let releaseFirst = OSAllocatedUnfairLock(initialState: false)
        let session = f.session
        let projectID = f.project.id
        await f.server.scheduleOnFetch {
            try await MainActor.run {
                try session.applyNavigation(.trash(.document(docC)), projectID: projectID)
                try session.applyNavigation(.purge(.document(docC)), projectID: projectID)
            }
            try await session.flush()
            firstReached.withLock { $0 = true }
            while !releaseFirst.withLock({ $0 }) {
                await Task.yield()
            }
        }

        let t1 = Task { @MainActor in await f.runtime.syncCloudKitNow(session: f.session) }
        for _ in 0 ..< 200 {
            if firstReached.withLock({ $0 }) { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(firstReached.withLock { $0 })
        let t2 = Task { @MainActor in await f.runtime.syncCloudKitNow(session: f.session) }
        try await Task.sleep(for: .milliseconds(100))
        releaseFirst.withLock { $0 = true }
        await t1.value
        await t2.value

        let remote = await f.server.record(documentID: docC)
        XCTAssertEqual(remote?.payload, Data("remote changed".utf8))
        XCTAssertTrue(f.runtime.hasPendingConflicts)
    }
}
