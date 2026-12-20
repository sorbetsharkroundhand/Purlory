import Foundation
@testable import PurloryCore
@testable import PurloryFoundation
@testable import PurloryStorage
@testable import PurloryWorkspaceUI
import XCTest

@MainActor
final class ReviewPR5ConflictPerfTests: XCTestCase {
    private var tempDirs: [URL] = []

    override func tearDown() async throws {
        for dir in tempDirs {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirs.removeAll()
        try await super.tearDown()
    }

    private func verifyConstantLookupCost(documentCount: Int, conflictIndex: Int) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "purlory-pr5-\(documentCount)-\(conflictIndex)-\(UUID().uuidString)",
                isDirectory: true
            )
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        tempDirs.append(root)
        let loc = PurloryStorageLocation(rootDirectory: root)
        let store = ProjectStore(root: loc.projectsDirectory)
        let suite = "purlory-pr5-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let session = ProjectSession(store: store, defaults: defaults, autosaveDelay: .seconds(3600))
        let docs = (0 ..< documentCount).map {
            WritingDocument(id: WritingDocumentID(), title: "S\($0)", body: "v\($0)", kind: .manuscript)
        }
        let project = WritingProject(
            id: WritingProjectID(),
            title: "Perf-\(documentCount)",
            mode: .fiction,
            documents: docs
        )
        try await session.saveAndActivate(project)

        let vault = VaultV2Store(vaultRoot: loc.vaultsDirectory.appendingPathComponent("Vault", isDirectory: true))
        let runtime = VaultWorkspaceRuntime(storageLocation: loc)
        defer { runtime.detach() }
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

        // Trigger a conflict on the target document (first, middle, or last).
        let targetDoc = docs[conflictIndex]
        try session.applyDocumentEdits([
            ProjectDocumentEdit(
                key: ProjectDocumentKey(projectID: project.id, documentID: targetDoc.id),
                expectedBody: nil,
                body: "local-draft"
            )
        ])
        try Data("external-edit".utf8).write(
            to: vault.vaultRoot.appendingPathComponent("S\(conflictIndex).md"),
            options: .atomic
        )
        do {
            try await session.flush()
            XCTFail("Expected conflict error")
        } catch is VaultV2OptimisticConflictError {}
        XCTAssertEqual(runtime.pendingExternalConflictCount, 1)

        // One baseline flush after conflict establishes the index cleanly.
        try await session.flush()

        // Edit an unrelated document (opposite end from conflictIndex) and verify O(1) lookup across both layers.
        let siblingIndex = conflictIndex == 0 ? documentCount - 1 : 0
        let siblingID = docs[siblingIndex].id
        let prevMetaBuilds = await persistence.metadataSignatureBuildCount
        try session.applyDocumentEdits([
            ProjectDocumentEdit(
                key: ProjectDocumentKey(projectID: project.id, documentID: siblingID),
                expectedBody: nil,
                body: "sibling-updated"
            )
        ])
        try await session.flush()

        let visits = await persistence.lastConflictBodyVisitCount
        let rebuilds = await persistence.lastConflictBodyIndexRebuildCount
        let metaBuilds = await persistence.metadataSignatureBuildCount
        XCTAssertEqual(visits, 1, "docCount=\(documentCount) conflictIndex=\(conflictIndex)")
        XCTAssertEqual(rebuilds, 0, "docCount=\(documentCount) conflictIndex=\(conflictIndex)")
        XCTAssertEqual(metaBuilds, prevMetaBuilds, "docCount=\(documentCount) conflictIndex=\(conflictIndex)")
        XCTAssertEqual(
            runtime.lastRuntimeConflictLookupCount,
            1,
            "docCount=\(documentCount) conflictIndex=\(conflictIndex)"
        )
        XCTAssertEqual(runtime.externalChanges.pendingConflicts.first?.localUnsavedBody, "local-draft")

        // Edit the conflicted document itself and verify the refreshed body propagates into runtime memory without
        // scanning.
        try session.applyDocumentEdits([
            ProjectDocumentEdit(
                key: ProjectDocumentKey(projectID: project.id, documentID: targetDoc.id),
                expectedBody: nil,
                body: "local-draft-v2"
            )
        ])
        try await session.flush()
        let visits2 = await persistence.lastConflictBodyVisitCount
        let rebuilds2 = await persistence.lastConflictBodyIndexRebuildCount
        XCTAssertEqual(visits2, 1)
        XCTAssertEqual(rebuilds2, 0)
        XCTAssertEqual(runtime.lastRuntimeConflictLookupCount, 1)
        XCTAssertEqual(runtime.externalChanges.pendingConflicts.first?.localUnsavedBody, "local-draft-v2")
    }

    func testP2_16_ConflictSaveAndRuntimeRefreshStayConstantAcross20_200_2000Docs() async throws {
        for count in [20, 200, 2000] {
            for position in [0, count / 2, count - 1] {
                try await verifyConstantLookupCost(documentCount: count, conflictIndex: position)
            }
        }
    }
}
