import Foundation
@testable import PurloryCore
@testable import PurloryFoundation
@testable import PurloryStorage
@testable import PurloryWorkspaceUI
import XCTest

@MainActor
final class ReviewPR1JournalTests: XCTestCase {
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
        let server: PR1CKServer
        let project: WritingProject
        let defaults: UserDefaults
        let suite: String
    }

    private func makeFixture(fileSystem: (any ProjectFileSystem)? = nil) async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("purlory-pr1-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        tempDirs.append(root)
        let loc = PurloryStorageLocation(rootDirectory: root)
        let store = ProjectStore(root: loc.projectsDirectory)
        let suite = "purlory-pr1-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let session = ProjectSession(store: store, defaults: defaults, autosaveDelay: .seconds(3600))
        let docs = [
            WritingDocument(id: WritingDocumentID(), title: "S0", body: "v0", kind: .manuscript),
            WritingDocument(id: WritingDocumentID(), title: "S1", body: "v1", kind: .manuscript),
            WritingDocument(id: WritingDocumentID(), title: "S2", body: "v2", kind: .manuscript)
        ]
        let project = WritingProject(id: WritingProjectID(), title: "PR1", mode: .fiction, documents: docs)
        try await session.saveAndActivate(project)
        let vault = VaultV2Store(
            vaultRoot: loc.vaultsDirectory.appendingPathComponent("Vault", isDirectory: true),
            fileSystem: fileSystem ?? LocalProjectFileSystem()
        )
        let server = PR1CKServer()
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

    func testP0_01_JournalWriteFailureDuringSaveFirstFalseReloadKeepsDirtyAndRecoversOnRetry() async throws {
        let fs = PR1FaultFS()
        let f = try await makeFixture(fileSystem: fs)
        defer { f.runtime.detach()
            f.defaults.removePersistentDomain(forName: f.suite)
        }

        try f.runtime.updateSyncPolicy(.managedCloudKit(), session: f.session)
        await f.runtime.syncCloudKitNow(session: f.session)

        let docC = f.project.documents[2].id
        await f.server.revise(documentID: docC, body: nil)
        await f.server.scheduleOnFetch { [weak session = f.session] in
            guard let session else { return }
            try session.applyDocumentEdits([
                ProjectDocumentEdit(
                    key: ProjectDocumentKey(projectID: f.project.id, documentID: docC),
                    expectedBody: nil,
                    body: "my latest"
                )
            ])
            fs.beforeWrite = { url in
                if url.lastPathComponent == "external-conflicts.json" {
                    throw CocoaError(.fileWriteNoPermission)
                }
            }
        }

        await f.runtime.syncCloudKitNow(session: f.session)
        let diskBefore = try await f.vault.loadExternalConflicts()
        XCTAssertFalse(
            f.session.savePhase == .saved && diskBefore.isEmpty,
            "Must not report .saved when journal write failed"
        )
        XCTAssertEqual(f.session.savePhase, .failed)

        fs.beforeWrite = nil
        try await f.session.saveNow()
        let diskAfter = try await f.vault.loadExternalConflicts()
        XCTAssertEqual(diskAfter.count, 1)
        XCTAssertEqual(diskAfter.first?.localUnsavedBody, "my latest")

        let fresh = ProjectSession(store: f.store, defaults: f.defaults, autosaveDelay: .seconds(3600))
        try await fresh.bootstrap()
        XCTAssertEqual(fresh.document(docC)?.body, "my latest")
    }

    func testP0_02_CloudKitKeepLocalAndSaveBothAsCopyApplyLatestLocalDraftOntoDisk() async throws {
        for resolution in [VaultCloudKitConflictResolution.keepLocal, .saveBothAsCopy(copyTitle: "fork")] {
            let f = try await makeFixture()
            defer { f.runtime.detach()
                f.defaults.removePersistentDomain(forName: f.suite)
            }

            try f.runtime.updateSyncPolicy(.managedCloudKit(), session: f.session)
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
            let conflictID = try XCTUnwrap(f.runtime.syncCoordinator?.cloudKitConflicts.first?.id)

            try f.session.applyDocumentEdits([
                ProjectDocumentEdit(
                    key: ProjectDocumentKey(projectID: f.project.id, documentID: docA),
                    expectedBody: "prior",
                    body: "latest"
                )
            ])
            try await f.session.saveNow()

            try await f.runtime.resolveCloudKitConflict(conflictID, resolution: resolution, session: f.session)
            XCTAssertEqual(f.session.document(docA)?.body, "latest")

            await f.runtime.syncCloudKitNow(session: f.session)
            await f.runtime.syncCloudKitNow(session: f.session)
            let row = await f.server.record(documentID: docA)
            let disk = try await f.vault.load()
            XCTAssertEqual(disk.documents.first { $0.id == docA }?.body, "latest")
            XCTAssertEqual(row?.payload, Data("latest".utf8))
            XCTAssertEqual(f.runtime.syncCoordinator?.pendingCloudKitUploadCount, 0)

            let restarted = ProjectSession(store: f.store, defaults: f.defaults, autosaveDelay: .seconds(3600))
            try await restarted.bootstrap()
            XCTAssertEqual(restarted.document(docA)?.body, "latest")
            if case .saveBothAsCopy = resolution {
                XCTAssertEqual(disk.documents.filter { $0.body == "remote" }.count, 1)
            }
        }
    }

    func testP1_08_MissingCloudKitJournalFailsSaveEvenWhenExternalJournalHasSameDocumentID() async throws {
        let f = try await makeFixture()
        defer { f.runtime.detach()
            f.defaults.removePersistentDomain(forName: f.suite)
        }

        try f.runtime.updateSyncPolicy(.managedCloudKit(), session: f.session)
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
        try Data("external".utf8).write(to: f.vault.vaultRoot.appendingPathComponent("S0.md"), options: .atomic)
        f.runtime.detach()

        let restarted = ProjectSession(store: f.store, defaults: f.defaults, autosaveDelay: .seconds(3600))
        try await restarted.bootstrap()
        let server = f.server
        let reattached = VaultWorkspaceRuntime(storageLocation: f.location, cloudKitTransportFactory: { server })
        defer { reattached.detach() }
        await reattached.attachIfAdopted(session: restarted)
        XCTAssertEqual(reattached.pendingExternalConflictCount, 1)
        XCTAssertEqual(reattached.pendingCloudKitConflictCount, 1)

        try FileManager.default
            .removeItem(at: f.vault.vaultRoot.appendingPathComponent(".purlory/sync/cloudkit-state.json"))
        try restarted.applyDocumentEdits([
            ProjectDocumentEdit(
                key: ProjectDocumentKey(projectID: f.project.id, documentID: docA),
                expectedBody: nil,
                body: "newer"
            )
        ])
        do {
            try await restarted.saveNow()
            XCTFail("Expected save to fail when cloudkit-state.json is missing despite external conflict entry")
        } catch {}
        XCTAssertEqual(restarted.savePhase, .failed)
    }
}

private final class PR1FaultFS: ProjectFileSystem, @unchecked Sendable {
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

private actor PR1CKServer: VaultCloudKitSyncTransport {
    private var rows: [String: VaultCloudKitRecord] = [:]
    private var deleted: [String: VaultCloudKitRecordID] = [:]
    private var rejectNames = Set<String>()
    private var onFetch: (@MainActor () throws -> Void)?
    private var seq = 0

    func scheduleOnFetch(_ hook: @escaping @MainActor () throws -> Void) {
        onFetch = hook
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
        }
    }

    func record(documentID: WritingDocumentID) -> VaultCloudKitRecord? {
        rows["doc-\(documentID.rawValue.uuidString.lowercased())"]
    }

    func sendChanges(_ changes: [VaultCloudKitPendingChange],
                     stateData: Data?) async throws -> VaultCloudKitSendBatchResult {
        var saved: [VaultCloudKitRecord] = []
        var deletedIDs: [VaultCloudKitRecordID] = []
        var conflicts: [VaultCloudKitServerConflict] = []
        for change in changes {
            switch change.kind {
            case .save(var rec):
                if rejectNames.remove(rec.id.recordName) != nil, let remote = rows[rec.id.recordName] {
                    conflicts.append(VaultCloudKitServerConflict(
                        localRecord: rec,
                        serverRecord: remote,
                        ancestorContentHash: change.baseContentHash
                    ))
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
            try await MainActor.run { try hook() }
        }
        return VaultCloudKitFetchChangesResult(
            fetchedRecords: Array(rows.values),
            deletedRecordIDs: Array(deleted.values),
            updatedStateData: Data("tok-\(seq)".utf8)
        )
    }
}
