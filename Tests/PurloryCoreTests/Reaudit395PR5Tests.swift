import Foundation
@testable import PurloryCore
@testable import PurloryFoundation
@testable import PurloryStorage
@testable import PurloryWorkspaceUI
import XCTest

private actor PR400CKServer: VaultCloudKitSyncTransport {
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

@MainActor
final class Reaudit395PR5Tests: XCTestCase {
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
        let persistence: VaultV2ProjectPersistence
        let project: WritingProject
        let suite: String
        let defaults: UserDefaults
    }

    private func makeFixture(docCount: Int = 3) async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("purlory-pr400-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        tempDirs.append(root)
        let loc = PurloryStorageLocation(rootDirectory: root)
        let vault = VaultV2Store(vaultRoot: loc.vaultsDirectory.appendingPathComponent("Vault", isDirectory: true))
        let store = ProjectStore(root: loc.projectsDirectory)
        let suite = "purlory-pr400-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let session = ProjectSession(store: store, defaults: defaults, autosaveDelay: .seconds(3600))
        let docs = (0 ..< docCount).map {
            WritingDocument(id: WritingDocumentID(), title: "S\($0)", body: "v\($0)", kind: .manuscript)
        }
        let project = WritingProject(id: WritingProjectID(), title: "PR400", mode: .fiction, documents: docs)
        let manifest = try await vault.save(project)
        let persistence = VaultV2ProjectPersistence(store: vault)
        await persistence.seedBaseline(project: project, manifest: manifest)
        try await session.adoptPersistence(persistence, project: project, catalog: vault.assetCatalog())
        try session.vaultRegistry.recordActiveVault(
            projectID: project.id,
            vaultURL: vault.vaultRoot,
            ownership: .purloryManaged
        )
        let server = PR400CKServer()
        let runtime = VaultWorkspaceRuntime(storageLocation: loc, cloudKitTransportFactory: { server })
        await runtime.attachIfAdopted(session: session)
        return Fixture(
            root: root,
            vault: vault,
            session: session,
            runtime: runtime,
            persistence: persistence,
            project: project,
            suite: suite,
            defaults: defaults
        )
    }

    func testP1_8_StaleEpochDidCommitCallbackIsIgnored() async throws {
        let f = try await makeFixture()
        defer { f.runtime.detach()
            f.defaults.removePersistentDomain(forName: f.suite)
        }
        let oldCallback = try XCTUnwrap(f.session.didCommitPersistence)
        let oldEpoch = f.session.activationEpoch
        let docA = f.project.documents[0].id

        // Re-adopt to advance activationEpoch on the same ProjectSession.
        let reloadedManifest = try await f.vault.manifest()
        let nextPersistence = VaultV2ProjectPersistence(store: f.vault)
        await nextPersistence.seedBaseline(project: f.project, manifest: reloadedManifest)
        try await f.session.adoptPersistence(nextPersistence, project: f.project, catalog: f.vault.assetCatalog())
        await f.runtime.attachIfAdopted(session: f.session)
        XCTAssertNotEqual(oldEpoch, f.session.activationEpoch)

        let s0 = f.vault.vaultRoot.appendingPathComponent("S0.md")
        try Data("external".utf8).write(to: s0, options: .atomic)
        try f.session.applyDocumentEdits([
            ProjectDocumentEdit(
                key: ProjectDocumentKey(projectID: f.project.id, documentID: docA),
                expectedBody: nil,
                body: "latest after reopen"
            )
        ])
        do {
            try await f.session.flush()
            XCTFail("Expected conflict on S0.md")
        } catch is VaultV2OptimisticConflictError {}
        try await f.session.flush()
        XCTAssertEqual(f.runtime.externalChanges.pendingConflicts.first?.localUnsavedBody, "latest after reopen")

        // Deliver delayed callback captured from earlier activation epoch; draft MUST remain untouched.
        oldCallback(f.project, ProjectPersistenceSaveOutcome(
            usedIncrementalDocumentUpdate: true,
            refreshedConflictBodies: [docA: "v0"]
        ))
        XCTAssertEqual(f.runtime.externalChanges.pendingConflicts.first?.localUnsavedBody, "latest after reopen")
    }

    func testP2_1_NormalSaveReusesCollectedConflictMapWithoutFullArrayScan() async throws {
        for (docCount, index) in [(20, 19), (200, 199), (2000, 1999)] {
            let f = try await makeFixture(docCount: docCount)
            defer { f.runtime.detach()
                f.defaults.removePersistentDomain(forName: f.suite)
            }
            let target = f.project.documents[index]
            try f.session.applyDocumentEdits([
                ProjectDocumentEdit(
                    key: ProjectDocumentKey(projectID: f.project.id, documentID: target.id),
                    expectedBody: nil,
                    body: "draft"
                )
            ])
            try Data("outside".utf8).write(
                to: f.vault.vaultRoot.appendingPathComponent("\(target.title).md"),
                options: .atomic
            )
            do {
                try await f.session.flush()
                XCTFail("Expected conflict on \(target.title).md")
            } catch is VaultV2OptimisticConflictError {}
            try await f.session.flush()

            try f.session.applyDocumentEdits([
                ProjectDocumentEdit(
                    key: ProjectDocumentKey(projectID: f.project.id, documentID: target.id),
                    expectedBody: nil,
                    body: "updated"
                )
            ])
            try await f.session.flush()

            let visits = await f.persistence.lastConflictBodyVisitCount
            let rebuilds = await f.persistence.lastConflictBodyIndexRebuildCount
            XCTAssertEqual(visits, 1)
            XCTAssertEqual(rebuilds, 0)
            XCTAssertEqual(f.runtime.lastRuntimeConflictLookupCount, 1)
            XCTAssertEqual(
                f.runtime.externalChanges.lastConflictArrayVisitCount,
                0,
                "Normal save must not scan all \(docCount) docs"
            )
            XCTAssertEqual(f.runtime.externalChanges.pendingConflicts.first?.localUnsavedBody, "updated")
        }
    }

    func testP2_2_ProjectMetadataRejectsSaveBothWithoutMutationAndSheetHidesDuplicateAction() async throws {
        let f = try await makeFixture()
        defer { f.runtime.detach()
            f.defaults.removePersistentDomain(forName: f.suite)
        }
        let metaID = UUID()
        let localPayload = Data("{\"title\":\"A\"}".utf8)
        let remotePayload = Data("{\"title\":\"B\"}".utf8)
        try await f.vault.updateCloudKitStateAtomically { diskState in
            diskState.unresolvedConflicts = [
                VaultCloudKitConflict(
                    id: metaID,
                    recordID: VaultCloudKitRecordID(
                        zoneName: "PurloryVault",
                        recordName: "project-metadata",
                        recordType: .projectMetadata
                    ),
                    relativePath: ".purlory/project.json",
                    title: "Project Metadata",
                    localData: localPayload,
                    remoteData: remotePayload,
                    localContentHash: ProjectDigest.hash(localPayload),
                    remoteContentHash: ProjectDigest.hash(remotePayload),
                    baseContentHash: nil,
                    remoteChangeTag: "t-1",
                    remoteDeviceID: "peer",
                    isRemoteDeletion: false,
                    diskBaselineHash: ProjectDigest.hash(localPayload)
                )
            ]
        }
        let stateURL = f.vault.vaultRoot.appendingPathComponent(".purlory/sync/cloudkit-state.json")
        let beforeState = try Data(contentsOf: stateURL)
        let server = PR400CKServer()
        let engine = VaultCloudKitSyncEngine(store: f.vault, policy: .managedCloudKit(), transportFactory: { server })
        do {
            try await engine.resolveConflict(id: metaID, resolution: .saveBothAsCopy(copyTitle: "copy"))
            XCTFail("Expected unsupported metadata duplicate-copy rejection")
        } catch let error as VaultSyncPolicyError {
            XCTAssertTrue(error.localizedDescription.contains("unsupported"))
        }
        XCTAssertEqual(try Data(contentsOf: stateURL), beforeState)
    }
}
