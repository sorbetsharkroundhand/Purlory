import Foundation
import os
@testable import PurloryCore
@testable import PurloryFoundation
@testable import PurloryStorage
@testable import PurloryWorkspaceUI
import XCTest

private final class PR397FaultFS: ProjectFileSystem, @unchecked Sendable {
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

private actor PR397CKServer: VaultCloudKitSyncTransport {
    private var rows: [String: VaultCloudKitRecord] = [:]
    private var seq = 0

    func seed(_ record: VaultCloudKitRecord) {
        rows[record.id.recordName] = record
    }

    func sendChanges(_ pending: [VaultCloudKitPendingChange],
                     stateData: Data?) async throws -> VaultCloudKitSendBatchResult {
        var saved: [VaultCloudKitRecord] = []
        for item in pending {
            if case .save(let rec) = item.kind {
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
                saved.append(stamped)
            }
        }
        return VaultCloudKitSendBatchResult(
            savedRecords: saved,
            deletedRecordIDs: [],
            conflicts: [],
            failedRetryable: [],
            updatedStateData: Data("tok".utf8)
        )
    }

    func fetchChanges(stateData: Data?) async throws -> VaultCloudKitFetchChangesResult {
        VaultCloudKitFetchChangesResult(fetchedRecords: [], deletedRecordIDs: [], updatedStateData: Data("tok".utf8))
    }
}

@MainActor
final class Reaudit395PR2Tests: XCTestCase {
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
        let fs: PR397FaultFS
        let vault: VaultV2Store
        let session: ProjectSession
        let engine: VaultCloudKitSyncEngine
        let project: WritingProject
        let suite: String
        let defaults: UserDefaults
    }

    private func makeFixture() async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("purlory-pr397-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        tempDirs.append(root)
        let fs = PR397FaultFS()
        let loc = PurloryStorageLocation(rootDirectory: root)
        let vault = VaultV2Store(
            vaultRoot: loc.vaultsDirectory.appendingPathComponent("Vault", isDirectory: true),
            fileSystem: fs
        )
        let store = ProjectStore(root: loc.projectsDirectory)
        let suite = "purlory-pr397-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let session = ProjectSession(store: store, defaults: defaults, autosaveDelay: .seconds(3600))
        let docs = [
            WritingDocument(id: WritingDocumentID(), title: "S0", body: "v0", kind: .manuscript),
            WritingDocument(id: WritingDocumentID(), title: "S1", body: "v1", kind: .manuscript),
            WritingDocument(id: WritingDocumentID(), title: "S2", body: "v2", kind: .manuscript)
        ]
        let project = WritingProject(id: WritingProjectID(), title: "PR397", mode: .fiction, documents: docs)
        let manifest = try await vault.save(project)
        let persistence = VaultV2ProjectPersistence(store: vault)
        await persistence.seedBaseline(project: project, manifest: manifest)
        try await session.adoptPersistence(persistence, project: project, catalog: vault.assetCatalog())
        let server = PR397CKServer()
        let engine = VaultCloudKitSyncEngine(store: vault, policy: .managedCloudKit(), transportFactory: { server })
        return Fixture(
            root: root,
            fs: fs,
            vault: vault,
            session: session,
            engine: engine,
            project: project,
            suite: suite,
            defaults: defaults
        )
    }

    private func injectDocumentConflict(vault: VaultV2Store, doc: WritingDocument) async throws -> UUID {
        let conflictID = UUID()
        let localData = Data(doc.body.utf8)
        let remoteData = Data("peer edit".utf8)
        let state = VaultCloudKitStateSerialization(
            unresolvedConflicts: [
                VaultCloudKitConflict(
                    id: conflictID,
                    recordID: VaultCloudKitRecordID(
                        zoneName: "PurloryVault",
                        recordName: "doc-\(doc.id.rawValue.uuidString.lowercased())",
                        recordType: .document
                    ),
                    documentID: doc.id,
                    relativePath: "S0.md",
                    title: doc.title,
                    folderPath: "",
                    documentKind: doc.kind,
                    localData: localData,
                    remoteData: remoteData,
                    localContentHash: ProjectDigest.hash(localData),
                    remoteContentHash: ProjectDigest.hash(remoteData),
                    baseContentHash: ProjectDigest.hash(localData),
                    remoteChangeTag: "t-remote",
                    remoteDeviceID: "peer",
                    isRemoteDeletion: false,
                    diskBaselineHash: ProjectDigest.hash(localData)
                )
            ]
        )
        try await vault.updateCloudKitStateAtomically { diskState in
            diskState = state
        }
        return conflictID
    }

    private func assertCASGapPreservesNewerExternalEdit(
        resolution: VaultCloudKitConflictResolution
    ) async throws {
        let f = try await makeFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suite) }
        _ = try await f.engine.syncNow()
        let conflictID = try await injectDocumentConflict(vault: f.vault, doc: f.project.documents[0])
        let s0 = f.vault.vaultRoot.appendingPathComponent("S0.md")
        let readCount = OSAllocatedUnfairLock(initialState: 0)
        let hookHit = OSAllocatedUnfairLock(initialState: false)
        f.fs.beforeRead = { url in
            if url == s0, readCount.withLock({ $0 += 1
                return $0 == 2 }) {
                do {
                    try Data("newer".utf8).write(to: url, options: .atomic)
                    hookHit.withLock { $0 = true }
                } catch {
                    XCTFail("Failed to inject external edit: \(error)")
                }
            }
        }
        defer { f.fs.beforeRead = nil }

        do {
            try await f.engine.resolveConflict(id: conflictID, resolution: resolution)
            XCTFail("Expected VaultV2OptimisticConflictError when disk changed between check and write")
        } catch is VaultV2OptimisticConflictError {
            // Expected exact atomic CAS rejection.
        }
        XCTAssertTrue(hookHit.withLock { $0 }, "Gap injection hook must execute")
        XCTAssertEqual(try String(contentsOf: s0, encoding: .utf8), "newer")
        let remaining = await f.engine.unresolvedConflicts()
        XCTAssertEqual(remaining.first?.id, conflictID)
    }

    func testP0_2_CASGapKeepLocalPreservesExternalEdit() async throws {
        try await assertCASGapPreservesNewerExternalEdit(resolution: .keepLocal)
    }

    func testP0_2_CASGapAcceptRemotePreservesExternalEdit() async throws {
        try await assertCASGapPreservesNewerExternalEdit(resolution: .acceptRemote)
    }

    func testP0_2_CASGapSaveBothPreservesExternalEdit() async throws {
        try await assertCASGapPreservesNewerExternalEdit(resolution: .saveBothAsCopy(copyTitle: "fork"))
    }

    func testP0_6_PostCommitRetirementFailureKeepsSiblingConsistentWithManifest() async throws {
        let f = try await makeFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suite) }
        let docA = f.project.documents[0].id
        let docC = f.project.documents[2].id
        let s0 = f.vault.vaultRoot.appendingPathComponent("S0.md")
        let s2 = f.vault.vaultRoot.appendingPathComponent("S2.md")
        try f.session.applyDocumentEdits([
            ProjectDocumentEdit(
                key: ProjectDocumentKey(projectID: f.project.id, documentID: docA),
                expectedBody: nil,
                body: "edited sibling"
            )
        ])
        try f.session.applyNavigation(.trash(.document(docC)), projectID: f.project.id)
        try f.session.applyNavigation(.purge(.document(docC)), projectID: f.project.id)

        let hookHit = OSAllocatedUnfairLock(initialState: false)
        f.fs.beforeWrite = { url in
            if url.lastPathComponent == "project.json" {
                try Data("racing".utf8).write(to: s2, options: .atomic)
                hookHit.withLock { $0 = true }
            }
        }
        defer { f.fs.beforeWrite = nil }

        do {
            try await f.session.saveNow()
            XCTFail("Expected post-commit retirement conflict on S2.md")
        } catch let error as VaultV2OptimisticConflictError {
            XCTAssertEqual(error.documentID, docC)
        }
        XCTAssertTrue(hookHit.withLock { $0 })
        XCTAssertEqual(try String(contentsOf: s0, encoding: .utf8), "edited sibling")
        XCTAssertEqual(try String(contentsOf: s2, encoding: .utf8), "racing")
        // Committed manifest and sibling S0.md MUST remain strictly consistent immediately after failure.
        let loadedStrict = try await f.vault.loadStrict()
        XCTAssertEqual(loadedStrict.documents.first(where: { $0.id == docA })?.body, "edited sibling")
    }
}
