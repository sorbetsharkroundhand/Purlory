import Foundation
import os
@testable import PurloryCore
@testable import PurloryFoundation
@testable import PurloryStorage
@testable import PurloryWorkspaceUI
import XCTest

private final class PR399FaultFS: ProjectFileSystem, @unchecked Sendable {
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

private actor PR399CKServer: VaultCloudKitSyncTransport {
    func sendChanges(_ pending: [VaultCloudKitPendingChange],
                     stateData: Data?) async throws -> VaultCloudKitSendBatchResult {
        VaultCloudKitSendBatchResult(
            savedRecords: [],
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

private actor PR399CredentialStore: ProjectGitCredentialStore {
    private var stored: ProjectGitRemoteCredentials?
    var throwOnDeleteAfterDeleting = false
    var supersedingOnDelete: ProjectGitRemoteCredentials?
    var deleteHit = false

    init(initial: ProjectGitRemoteCredentials?) {
        stored = initial
    }

    func current() -> ProjectGitRemoteCredentials? {
        stored
    }

    func setThrowOnDeleteAfterDeleting(_ value: Bool, superseding: ProjectGitRemoteCredentials? = nil) {
        throwOnDeleteAfterDeleting = value
        supersedingOnDelete = superseding
    }

    func loadCredentials(for projectID: WritingProjectID) async throws -> ProjectGitRemoteCredentials? {
        stored
    }

    func saveCredentials(_ credentials: ProjectGitRemoteCredentials, for projectID: WritingProjectID) async throws {
        stored = credentials
    }

    func deleteCredentials(for projectID: WritingProjectID) async throws {
        deleteHit = true
        stored = supersedingOnDelete
        if throwOnDeleteAfterDeleting {
            throw CocoaError(.fileWriteUnknown)
        }
    }
}

@MainActor
final class Reaudit395PR4Tests: XCTestCase {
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
        let fs: PR399FaultFS
        let vault: VaultV2Store
        let session: ProjectSession
        let runtime: VaultWorkspaceRuntime
        let engine: VaultCloudKitSyncEngine
        let project: WritingProject
        let suite: String
        let defaults: UserDefaults
    }

    private func makeFixture() async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("purlory-pr399-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        tempDirs.append(root)
        let fs = PR399FaultFS()
        let loc = PurloryStorageLocation(rootDirectory: root)
        let vault = VaultV2Store(
            vaultRoot: loc.vaultsDirectory.appendingPathComponent("Vault", isDirectory: true),
            fileSystem: fs
        )
        let store = ProjectStore(root: loc.projectsDirectory)
        let suite = "purlory-pr399-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let session = ProjectSession(store: store, defaults: defaults, autosaveDelay: .seconds(3600))
        let doc = WritingDocument(id: WritingDocumentID(), title: "S0", body: "v0", kind: .manuscript)
        let project = WritingProject(
            id: WritingProjectID(),
            title: "PR399",
            mode: .fiction,
            documents: [doc],
            userData: ["first": Data("local".utf8)]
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
        let server = PR399CKServer()
        let runtime = VaultWorkspaceRuntime(storageLocation: loc, cloudKitTransportFactory: { server })
        await runtime.attachIfAdopted(session: session)
        let engine = VaultCloudKitSyncEngine(store: vault, policy: .managedCloudKit(), transportFactory: { server })
        return Fixture(
            root: root,
            fs: fs,
            vault: vault,
            session: session,
            runtime: runtime,
            engine: engine,
            project: project,
            suite: suite,
            defaults: defaults
        )
    }

    func testP1_5_UserDataAndAssetCopyIntentPersistedBeforeCreationPreventsDuplicates() async throws {
        // userData
        let f1 = try await makeFixture()
        defer { f1.runtime.detach()
            f1.defaults.removePersistentDomain(forName: f1.suite)
        }
        let userConflictID = UUID()
        let baseKey = "first.conflict-\(String(userConflictID.uuidString.prefix(8)).lowercased())"
        var p1 = try await f1.vault.load()
        p1.userData[baseKey] = Data("earlier".utf8)
        p1.userData["\(baseKey)-2"] = Data("earlier2".utf8)
        _ = try await f1.vault.save(p1)
        try await f1.vault.updateCloudKitStateAtomically { diskState in
            diskState.unresolvedConflicts = [
                VaultCloudKitConflict(
                    id: userConflictID,
                    recordID: VaultCloudKitRecordID(
                        zoneName: "PurloryVault",
                        recordName: "userdata-first",
                        recordType: .userData
                    ),
                    relativePath: ".purlory/user-data/first",
                    title: "first",
                    userDataKey: "first",
                    localData: Data("local".utf8),
                    remoteData: Data("remote".utf8),
                    localContentHash: ProjectDigest.hash(Data("local".utf8)),
                    remoteContentHash: ProjectDigest.hash(Data("remote".utf8)),
                    baseContentHash: ProjectDigest.hash(Data("base".utf8)),
                    remoteChangeTag: "t-1",
                    remoteDeviceID: "peer",
                    isRemoteDeletion: false,
                    diskBaselineHash: ProjectDigest.hash(Data("local".utf8))
                )
            ]
        }
        let hookHit1 = OSAllocatedUnfairLock(initialState: false)
        f1.fs.beforeWrite = { url in
            if url.lastPathComponent == "cloudkit-state.json" {
                hookHit1.withLock { $0 = true }
                throw CocoaError(.fileWriteNoPermission)
            }
        }
        do {
            try await f1.engine.resolveConflict(id: userConflictID, resolution: .saveBothAsCopy(copyTitle: nil))
            XCTFail("Expected state write failure before creating userData copy")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .fileWriteNoPermission)
        }
        XCTAssertTrue(hookHit1.withLock { $0 })
        let afterFail1 = try await f1.vault.load()
        XCTAssertNil(
            afterFail1.userData["\(baseKey)-3"],
            "No duplicate userData copy may be created when intent write fails"
        )
        f1.fs.beforeWrite = nil
        try await f1.engine.resolveConflict(id: userConflictID, resolution: .saveBothAsCopy(copyTitle: nil))
        let resolved1 = try await f1.vault.load()
        XCTAssertEqual(resolved1.userData["\(baseKey)-3"], Data("remote".utf8))
        XCTAssertNil(resolved1.userData["\(baseKey)-4"])

        // asset
        let f2 = try await makeFixture()
        defer { f2.runtime.detach()
            f2.defaults.removePersistentDomain(forName: f2.suite)
        }
        try await f2.vault.addAsset(Data("peer edit".utf8), reference: "shared.bin")
        let assetConflictID = UUID()
        try await f2.vault.updateCloudKitStateAtomically { diskState in
            diskState.unresolvedConflicts = [
                VaultCloudKitConflict(
                    id: assetConflictID,
                    recordID: VaultCloudKitRecordID(
                        zoneName: "PurloryVault",
                        recordName: "asset-shared",
                        recordType: .asset
                    ),
                    relativePath: ".purlory/assets/shared.bin",
                    title: "shared.bin",
                    assetReference: "shared.bin",
                    localData: Data("local bin".utf8),
                    remoteData: Data("remote bin".utf8),
                    localContentHash: ProjectDigest.hash(Data("local bin".utf8)),
                    remoteContentHash: ProjectDigest.hash(Data("remote bin".utf8)),
                    baseContentHash: ProjectDigest.hash(Data("base bin".utf8)),
                    remoteChangeTag: "t-1",
                    remoteDeviceID: "peer",
                    isRemoteDeletion: false,
                    diskBaselineHash: ProjectDigest.hash(Data("local bin".utf8))
                )
            ]
        }
        let hookHit2 = OSAllocatedUnfairLock(initialState: false)
        f2.fs.beforeWrite = { url in
            if url.lastPathComponent == "cloudkit-state.json" {
                hookHit2.withLock { $0 = true }
                throw CocoaError(.fileWriteNoPermission)
            }
        }
        do {
            try await f2.engine.resolveConflict(id: assetConflictID, resolution: .saveBothAsCopy(copyTitle: nil))
            XCTFail("Expected state write failure before creating asset copy")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .fileWriteNoPermission)
        }
        XCTAssertTrue(hookHit2.withLock { $0 })
        let assetsAfterFail = try await f2.vault.manifest().assets
        XCTAssertEqual(assetsAfterFail.count, 1)
        f2.fs.beforeWrite = nil
        try await f2.engine.resolveConflict(id: assetConflictID, resolution: .saveBothAsCopy(copyTitle: nil))
        let assetsResolved = try await f2.vault.manifest().assets
        XCTAssertEqual(assetsResolved.count, 2)
    }

    func testP1_6_ExternalLateJournalFailureRollsBackOriginalAndCopy() async throws {
        let f = try await makeFixture()
        defer { f.runtime.detach()
            f.defaults.removePersistentDomain(forName: f.suite)
        }
        let docID = f.project.documents[0].id
        let s0 = f.vault.vaultRoot.appendingPathComponent("S0.md")
        let fork = f.vault.vaultRoot.appendingPathComponent("fork.md")
        let extURL = f.vault.vaultRoot.appendingPathComponent(".purlory/sync/external-conflicts.json")
        let syncDir = extURL.deletingLastPathComponent()

        try Data("external".utf8).write(to: s0, options: .atomic)
        let clash = VaultV2Conflict(
            projectID: f.project.id,
            generation: 1,
            documentID: docID,
            relativePath: "S0.md",
            localUnsavedBody: "local",
            externalDiskBody: "external",
            baseContentHash: ProjectDigest.hash(Data("v0".utf8)),
            externalContentHash: ProjectDigest.hash(Data("external".utf8)),
            isExternalDeletion: false
        )
        try await f.vault.saveExternalConflicts([clash])
        let extBefore = try Data(contentsOf: extURL)

        let hookHit = OSAllocatedUnfairLock(initialState: false)
        f.fs.beforeWrite = { url in
            if url.lastPathComponent == "S0.md" {
                hookHit.withLock { $0 = true }
                chmod(syncDir.path, 0o555)
            }
        }
        defer { chmod(syncDir.path, 0o755)
            f.fs.beforeWrite = nil
        }

        let coordinator = VaultExternalChangeCoordinator()
        coordinator.bind(projectID: f.project.id, generation: f.session.activationEpoch)
        coordinator.recordConflict(clash)
        do {
            try await coordinator.resolveConflict(
                clash.id,
                resolution: .saveBothAsCopy(copyTitle: "fork"),
                vaultStore: f.vault,
                session: f.session
            )
            XCTFail("Expected late journal removal failure when sync/ is read-only")
        } catch {
            // Expected POSIX/Cocoa permission failure from read-only sync directory.
            let nsError = error as NSError
            XCTAssertTrue(
                nsError.domain == NSCocoaErrorDomain || nsError.domain == NSPOSIXErrorDomain,
                "Unexpected error: \(error)"
            )
        }
        chmod(syncDir.path, 0o755)
        XCTAssertTrue(hookHit.withLock { $0 })
        XCTAssertEqual(try String(contentsOf: s0, encoding: .utf8), "external")
        XCTAssertFalse(FileManager.default.fileExists(atPath: fork.path))
        XCTAssertEqual(try Data(contentsOf: extURL), extBefore)
    }

    func testP1_7_DisconnectRemoteLateDeleteErrorRestoresOnlyIfEmpty() async throws {
        let f = try await makeFixture()
        defer { f.runtime.detach()
            f.defaults.removePersistentDomain(forName: f.suite)
        }
        let config = ProjectGitRemoteConfig(
            remoteURL: "https://github.com/example/repo.git",
            branch: "main",
            username: "writer",
            autoBackupPolicy: .manual
        )
        let oldCreds = ProjectGitRemoteCredentials(username: "writer", token: "old-token")
        let store1 = PR399CredentialStore(initial: oldCreds)
        _ = try await ManuscriptVersionActions.saveRemoteConfig(
            config,
            token: "old-token",
            session: f.session,
            credentialStore: store1
        )

        await store1.setThrowOnDeleteAfterDeleting(true)
        do {
            try await ManuscriptVersionActions.disconnectRemote(session: f.session, credentialStore: store1)
            XCTFail("Expected deleteCredentials error")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .fileWriteUnknown)
        }
        let restored = await store1.current()
        XCTAssertEqual(restored, oldCreds)

        // When a superseding credential arrived during delete failure, keep the superseding one.
        let superseding = ProjectGitRemoteCredentials(username: "writer", token: "new-token")
        await store1.setThrowOnDeleteAfterDeleting(true, superseding: superseding)
        do {
            try await ManuscriptVersionActions.disconnectRemote(session: f.session, credentialStore: store1)
            XCTFail("Expected deleteCredentials error")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .fileWriteUnknown)
        }
        let kept = await store1.current()
        XCTAssertEqual(kept, superseding)
    }
}
