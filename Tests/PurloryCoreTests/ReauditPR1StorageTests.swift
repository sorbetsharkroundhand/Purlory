import CloudKit
import Foundation
@testable import PurloryCore
@testable import PurloryFoundation
@testable import PurloryStorage
@testable import PurloryWorkspaceUI
import XCTest

@MainActor
final class ReauditPR1StorageTests: XCTestCase {
    private var tempDirs: [URL] = []
    private var chmodRestores: [(URL, Int)] = []

    override func tearDown() async throws {
        for (url, perms) in chmodRestores.reversed() {
            try? FileManager.default.setAttributes([.posixPermissions: perms], ofItemAtPath: url.path)
        }
        chmodRestores.removeAll()
        for dir in tempDirs {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirs.removeAll()
        try await super.tearDown()
    }

    private func makeTempDir(_ label: String = #function) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purlory-reaudit-pr1-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirs.append(dir)
        return dir
    }

    private struct SessionFixture {
        let root: URL
        let location: PurloryStorageLocation
        let store: ProjectStore
        let session: ProjectSession
        let project: WritingProject
        let defaults: UserDefaults
        let suite: String
    }

    private func makeSessionFixture(
        documents: [WritingDocument]? = nil
    ) async throws -> SessionFixture {
        let root = try makeTempDir("fixture")
        let location = PurloryStorageLocation(rootDirectory: root)
        let store = ProjectStore(root: location.projectsDirectory)
        let suite = "purlory-reaudit-pr1-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let session = ProjectSession(store: store, defaults: defaults, autosaveDelay: .seconds(3600))
        let docs = documents ?? [
            WritingDocument(id: WritingDocumentID(), title: "S0", body: "base\n", kind: .manuscript),
            WritingDocument(id: WritingDocumentID(), title: "S1", body: "sibling\n", kind: .manuscript)
        ]
        let project = WritingProject(id: WritingProjectID(), title: "재감사 소설", mode: .fiction, documents: docs)
        try await session.saveAndActivate(project)
        return SessionFixture(
            root: root,
            location: location,
            store: store,
            session: session,
            project: project,
            defaults: defaults,
            suite: suite
        )
    }

    // MARK: - P0-B: Directory / ancestor-symlink substitution never drops manifest or deletes CloudKit record

    func testP0_B_TrackedFileReplacedByDirectoryNeverPropagatesCloudKitDeletion() async throws {
        let fixture = try await makeSessionFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let server = ReauditMockCKServer()
        let runtime = VaultWorkspaceRuntime(
            storageLocation: fixture.location,
            cloudKitTransportFactory: { ReauditMockCKTransport(server: server) }
        )
        let vaultDest = fixture.location.vaultsDirectory.appendingPathComponent("ScanDirVault", isDirectory: true)
        _ = try await runtime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: vaultDest)
        try runtime.updateSyncPolicy(.managedCloudKit(), session: fixture.session)
        await runtime.syncCloudKitNow(session: fixture.session)
        runtime.detach()

        let docA = fixture.project.documents[0].id
        let mdURL = vaultDest.appendingPathComponent("S0.md")
        try FileManager.default.removeItem(at: mdURL)
        try FileManager.default.createDirectory(at: mdURL, withIntermediateDirectories: false)
        try Data("outsider\n".utf8).write(to: vaultDest.appendingPathComponent("outside.md"))

        let store = VaultV2Store(vaultRoot: vaultDest)
        do {
            _ = try await store.reconcileDiskBaselineOnOpen()
            XCTFail("Expected reconcileDiskBaselineOnOpen to reject tracked .md replaced by directory")
        } catch {
            // Expected failure
        }

        let manifest = try await store.manifest()
        XCTAssertTrue(
            manifest.documents.contains { $0.id == docA },
            "Tracked doc ID must survive directory substitution"
        )

        let engine = VaultCloudKitSyncEngine(
            store: store,
            policy: .managedCloudKit(),
            deviceID: "dev-a",
            transportFactory: { ReauditMockCKTransport(server: server) }
        )
        do { _ = try await engine.syncNow() } catch { /* Expected */ }
        let remote = await server.record(documentID: docA)
        XCTAssertEqual(remote?.payload, Data("base\n".utf8), "CloudKit remote record must NOT be deleted")
    }

    func testP0_B_TrackedParentDirectoryReplacedBySymlinkNeverPropagatesCloudKitDeletion() async throws {
        let fixture = try await makeSessionFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let server = ReauditMockCKServer()
        let runtime = VaultWorkspaceRuntime(
            storageLocation: fixture.location,
            cloudKitTransportFactory: { ReauditMockCKTransport(server: server) }
        )
        let vaultDest = fixture.location.vaultsDirectory.appendingPathComponent("ScanParentVault", isDirectory: true)
        _ = try await runtime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: vaultDest)
        let docA = fixture.project.documents[0].id
        let vaultStore = try XCTUnwrap(runtime.activeVaultStore)
        _ = try await vaultStore.moveDocument(id: docA, toFolder: "part")
        try runtime.updateSyncPolicy(.managedCloudKit(), session: fixture.session)
        await runtime.syncCloudKitNow(session: fixture.session)
        runtime.detach()

        let outside = try makeTempDir("outside-target")
        try Data("escaped\n".utf8).write(to: outside.appendingPathComponent("S0.md"))
        let partDir = vaultDest.appendingPathComponent("part")
        try FileManager.default.removeItem(at: partDir)
        try FileManager.default.createSymbolicLink(at: partDir, withDestinationURL: outside)
        try Data("outsider\n".utf8).write(to: vaultDest.appendingPathComponent("outside.md"))

        let store = VaultV2Store(vaultRoot: vaultDest)
        do {
            _ = try await store.reconcileDiskBaselineOnOpen()
            XCTFail("Expected reconcileDiskBaselineOnOpen to reject ancestor symlink substitution")
        } catch {
            // Expected failure
        }

        let manifest = try await store.manifest()
        XCTAssertTrue(
            manifest.documents.contains { $0.id == docA },
            "Tracked doc ID under symlinked folder must survive"
        )

        let engine = VaultCloudKitSyncEngine(
            store: store,
            policy: .managedCloudKit(),
            deviceID: "dev-a",
            transportFactory: { ReauditMockCKTransport(server: server) }
        )
        do { _ = try await engine.syncNow() } catch { /* Expected */ }
        let remote = await server.record(documentID: docA)
        XCTAssertEqual(
            remote?.payload,
            Data("base\n".utf8),
            "CloudKit remote record under symlinked folder must NOT be deleted"
        )
    }

    // MARK: - P0-D: Missing or empty conflict journals fail saves instead of reporting .saved

    func testP0_D_MissingOrEmptyExternalAndCloudKitJournalsFailSave() async throws {
        // Case 1: External conflict journal removed or replaced with "[]"
        for mutation in ["delete", "empty"] {
            let fixture = try await makeSessionFixture()
            defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

            let runtime = VaultWorkspaceRuntime(storageLocation: fixture.location)
            let vaultDest = fixture.location.vaultsDirectory.appendingPathComponent(
                "ExtJournal-\(mutation)",
                isDirectory: true
            )
            _ = try await runtime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: vaultDest)

            let docA = fixture.project.documents[0].id
            let keyA = ProjectDocumentKey(projectID: fixture.project.id, documentID: docA)
            try Data("peer\n".utf8).write(to: vaultDest.appendingPathComponent("S0.md"), options: .atomic)
            try fixture.session.applyDocumentEdits([ProjectDocumentEdit(
                key: keyA,
                expectedBody: "base\n",
                body: "local\n"
            )])
            do { try await fixture.session.saveNow() } catch {}
            XCTAssertEqual(runtime.pendingExternalConflictCount, 1)
            runtime.detach()

            let restarted = ProjectSession(
                store: fixture.store,
                defaults: fixture.defaults,
                autosaveDelay: .seconds(3600)
            )
            try await restarted.loadActiveProject()
            try restarted.applyDocumentEdits([ProjectDocumentEdit(key: keyA, expectedBody: nil, body: "local-2\n")])

            let journalURL = vaultDest.appendingPathComponent(".purlory/sync/external-conflicts.json")
            if mutation == "delete" {
                try FileManager.default.removeItem(at: journalURL)
            } else {
                try Data("[]".utf8).write(to: journalURL)
            }

            do {
                try await restarted.saveNow()
                let verify = ProjectSession(
                    store: fixture.store,
                    defaults: fixture.defaults,
                    autosaveDelay: .seconds(3600)
                )
                try await verify.loadActiveProject()
                XCTAssertEqual(
                    verify.document(docA)?.body,
                    "local-2\n",
                    "External \(mutation): must not report saved if lost"
                )
            } catch {
                XCTAssertEqual(restarted.savePhase, .failed)
            }
        }

        // Case 2: CloudKit conflict journal removed or replaced with "{}"
        for mutation in ["delete", "empty"] {
            let fixture = try await makeSessionFixture()
            defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

            let server = ReauditMockCKServer()
            let runtime = VaultWorkspaceRuntime(
                storageLocation: fixture.location,
                cloudKitTransportFactory: { ReauditMockCKTransport(server: server) }
            )
            let vaultDest = fixture.location.vaultsDirectory.appendingPathComponent(
                "CKJournal-\(mutation)",
                isDirectory: true
            )
            _ = try await runtime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: vaultDest)
            try runtime.updateSyncPolicy(.managedCloudKit(), session: fixture.session)
            await runtime.syncCloudKitNow(session: fixture.session)

            let docA = fixture.project.documents[0].id
            let keyA = ProjectDocumentKey(projectID: fixture.project.id, documentID: docA)
            await server.simulateRemoteRevision(documentID: docA, body: "peer\n")
            try fixture.session.applyDocumentEdits([ProjectDocumentEdit(
                key: keyA,
                expectedBody: "base\n",
                body: "local\n"
            )])
            await runtime.syncCloudKitNow(session: fixture.session)
            XCTAssertEqual(runtime.pendingCloudKitConflictCount, 1)
            runtime.detach()

            let restarted = ProjectSession(
                store: fixture.store,
                defaults: fixture.defaults,
                autosaveDelay: .seconds(3600)
            )
            try await restarted.loadActiveProject()
            try restarted.applyDocumentEdits([ProjectDocumentEdit(key: keyA, expectedBody: nil, body: "local-2\n")])

            let ckURL = vaultDest.appendingPathComponent(".purlory/sync/cloudkit-state.json")
            if mutation == "delete" {
                try FileManager.default.removeItem(at: ckURL)
            } else {
                try Data("{}".utf8).write(to: ckURL)
            }

            do {
                try await restarted.saveNow()
                let verify = ProjectSession(
                    store: fixture.store,
                    defaults: fixture.defaults,
                    autosaveDelay: .seconds(3600)
                )
                try await verify.loadActiveProject()
                XCTAssertEqual(
                    verify.document(docA)?.body,
                    "local-2\n",
                    "CloudKit \(mutation): must not report saved if lost"
                )
            } catch {
                XCTAssertEqual(restarted.savePhase, .failed)
            }
        }
    }

    // MARK: - P0-G & P1: Atomic conflict resolution, rollback, deletion restore, and empty-vs-gone

    func testP0_G_SaveBothAsCopyCleansUpOnConcurrentEditAndManifestFailure() async throws {
        // 1. Concurrent external edit during Twin.md creation must leave peer-v2 intact and remove Twin.md.
        do {
            let root = try makeTempDir("atomic-interleave")
            let vaultURL = root.appendingPathComponent("Vault", isDirectory: true)
            let originalURL = vaultURL.appendingPathComponent("S0.md")
            let twinURL = vaultURL.appendingPathComponent("Twin.md")
            let fs = ReauditFaultFileSystem()
            let store = VaultV2Store(vaultRoot: vaultURL, fileSystem: fs)
            let docA = WritingDocument(id: WritingDocumentID(), title: "S0", body: "base\n", kind: .manuscript)
            let project = WritingProject(id: WritingProjectID(), title: "원자성", mode: .fiction, documents: [docA])
            let manifest = try await store.save(project)

            let loc = PurloryStorageLocation(rootDirectory: root.appendingPathComponent("app", isDirectory: true))
            let session = ProjectSession(
                store: ProjectStore(root: loc.projectsDirectory),
                defaults: try XCTUnwrap(UserDefaults(suiteName: "p-\(UUID())")),
                autosaveDelay: .seconds(3600)
            )
            try await session.adoptPersistence(
                VaultV2ProjectPersistence(store: store),
                project: project,
                catalog: ProjectAssetCatalog(projectID: project.id, verifiedAssets: [:])
            )

            try Data("peer\n".utf8).write(to: originalURL, options: .atomic)
            let conflict = VaultV2Conflict(
                projectID: project.id,
                generation: 1,
                documentID: docA.id,
                relativePath: "S0.md",
                localUnsavedBody: "local\n",
                externalDiskBody: "peer\n",
                baseContentHash: manifest.documents[0].contentHash,
                externalContentHash: ProjectDigest.hash(Data("peer\n".utf8))
            )
            try await store.saveExternalConflicts([conflict])
            let coord = VaultExternalChangeCoordinator()
            coord.recordConflict(conflict)

            fs.beforeWrite = { url in
                if url.lastPathComponent == "Twin.md" {
                    try Data("peer-v2\n".utf8).write(to: originalURL)
                }
            }
            do {
                try await coord.resolveConflict(
                    conflict.id,
                    resolution: .saveBothAsCopy(copyTitle: "Twin"),
                    vaultStore: store,
                    session: session
                )
                XCTFail("Expected conflict error during concurrent edit")
            } catch {}
            fs.beforeWrite = nil

            XCTAssertEqual(coord.pendingConflicts.count, 1)
            XCTAssertEqual(try String(contentsOf: originalURL, encoding: .utf8), "peer-v2\n")
            XCTAssertFalse(FileManager.default.fileExists(atPath: twinURL.path), "Orphan Twin.md must be cleaned up")
        }

        // 2. project.json write failure after original rewrite must roll back original to peer and remove Twin.md.
        do {
            let root = try makeTempDir("atomic-metadata")
            let vaultURL = root.appendingPathComponent("Vault", isDirectory: true)
            let originalURL = vaultURL.appendingPathComponent("S0.md")
            let twinURL = vaultURL.appendingPathComponent("Twin.md")
            let fs = ReauditFaultFileSystem()
            let store = VaultV2Store(vaultRoot: vaultURL, fileSystem: fs)
            let docA = WritingDocument(id: WritingDocumentID(), title: "S0", body: "base\n", kind: .manuscript)
            let project = WritingProject(id: WritingProjectID(), title: "원자성2", mode: .fiction, documents: [docA])
            let manifest = try await store.save(project)

            let loc = PurloryStorageLocation(rootDirectory: root.appendingPathComponent("app", isDirectory: true))
            let session = ProjectSession(
                store: ProjectStore(root: loc.projectsDirectory),
                defaults: try XCTUnwrap(UserDefaults(suiteName: "p-\(UUID())")),
                autosaveDelay: .seconds(3600)
            )
            try await session.adoptPersistence(
                VaultV2ProjectPersistence(store: store),
                project: project,
                catalog: ProjectAssetCatalog(projectID: project.id, verifiedAssets: [:])
            )

            try session.applyDocumentEdits([
                ProjectDocumentEdit(
                    key: ProjectDocumentKey(projectID: project.id, documentID: docA.id),
                    expectedBody: "base\n",
                    body: "local\n"
                )
            ])
            try Data("peer\n".utf8).write(to: originalURL, options: .atomic)
            let conflict = VaultV2Conflict(
                projectID: project.id,
                generation: 1,
                documentID: docA.id,
                relativePath: "S0.md",
                localUnsavedBody: "local\n",
                externalDiskBody: "peer\n",
                baseContentHash: manifest.documents[0].contentHash,
                externalContentHash: ProjectDigest.hash(Data("peer\n".utf8))
            )
            try await store.saveExternalConflicts([conflict])
            let coord = VaultExternalChangeCoordinator()
            coord.recordConflict(conflict)

            var injectedManifestFailure = false
            fs.beforeWrite = { url in
                if url.lastPathComponent == "project.json",
                   (try? Data(contentsOf: originalURL)) == Data("local\n".utf8) {
                    injectedManifestFailure = true
                    throw CocoaError(.fileWriteUnknown)
                }
            }
            do {
                try await coord.resolveConflict(
                    conflict.id,
                    resolution: .saveBothAsCopy(copyTitle: "Twin"),
                    vaultStore: store,
                    session: session
                )
                XCTFail("Expected manifest write failure")
            } catch {}
            fs.beforeWrite = nil

            XCTAssertTrue(injectedManifestFailure, "Fault hook must actually fire on project.json after S0.md rewrite")
            XCTAssertEqual(coord.pendingConflicts.count, 1)
            XCTAssertEqual(
                try String(contentsOf: originalURL, encoding: .utf8),
                "peer\n",
                "Original must roll back to peer"
            )
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: twinURL.path),
                "Copy must be removed after verified rollback"
            )
        }
    }

    func testP1_KeepLocalAndSaveBothAsCopyRestoreExternallyDeletedTrackedDocument() async throws {
        for resolution in [VaultV2ConflictResolution.keepLocal, .saveBothAsCopy(copyTitle: "Twin")] {
            let root = try makeTempDir("restore-del")
            let vaultURL = root.appendingPathComponent("Vault", isDirectory: true)
            let originalURL = vaultURL.appendingPathComponent("S0.md")
            let store = VaultV2Store(vaultRoot: vaultURL)
            let docA = WritingDocument(id: WritingDocumentID(), title: "S0", body: "base\n", kind: .manuscript)
            let project = WritingProject(id: WritingProjectID(), title: "삭제복원", mode: .fiction, documents: [docA])
            let manifest = try await store.save(project)

            let loc = PurloryStorageLocation(rootDirectory: root.appendingPathComponent("app", isDirectory: true))
            let session = ProjectSession(
                store: ProjectStore(root: loc.projectsDirectory),
                defaults: try XCTUnwrap(UserDefaults(suiteName: "p-\(UUID())")),
                autosaveDelay: .seconds(3600)
            )
            try await session.adoptPersistence(
                VaultV2ProjectPersistence(store: store),
                project: project,
                catalog: ProjectAssetCatalog(projectID: project.id, verifiedAssets: [:])
            )

            let keyA = ProjectDocumentKey(projectID: project.id, documentID: docA.id)
            try session.applyDocumentEdits([ProjectDocumentEdit(key: keyA, expectedBody: "base\n", body: "local\n")])
            try FileManager.default.removeItem(at: originalURL)

            let conflict = VaultV2Conflict(
                projectID: project.id,
                generation: 1,
                documentID: docA.id,
                relativePath: "S0.md",
                localUnsavedBody: "local\n",
                externalDiskBody: "",
                baseContentHash: manifest.documents[0].contentHash,
                externalContentHash: ProjectDigest.hash(Data()),
                isExternalDeletion: true
            )
            try await store.saveExternalConflicts([conflict])
            let coord = VaultExternalChangeCoordinator()
            coord.recordConflict(conflict)

            try await coord.resolveConflict(conflict.id, resolution: resolution, vaultStore: store, session: session)
            XCTAssertEqual(coord.pendingConflicts.count, 0)
            XCTAssertEqual(try String(contentsOf: originalURL, encoding: .utf8), "local\n")
        }
    }

    func testP1_AcceptExternalRejectsEmptyFileConflictAfterExternalDeletion() async throws {
        let root = try makeTempDir("empty-gone")
        let vaultURL = root.appendingPathComponent("Vault", isDirectory: true)
        let originalURL = vaultURL.appendingPathComponent("S0.md")
        let store = VaultV2Store(vaultRoot: vaultURL)
        let docA = WritingDocument(id: WritingDocumentID(), title: "S0", body: "base\n", kind: .manuscript)
        let project = WritingProject(id: WritingProjectID(), title: "빈파일삭제", mode: .fiction, documents: [docA])
        let manifest = try await store.save(project)

        let loc = PurloryStorageLocation(rootDirectory: root.appendingPathComponent("app", isDirectory: true))
        let session = ProjectSession(
            store: ProjectStore(root: loc.projectsDirectory),
            defaults: try XCTUnwrap(UserDefaults(suiteName: "p-\(UUID())")),
            autosaveDelay: .seconds(3600)
        )
        try await session.adoptPersistence(
            VaultV2ProjectPersistence(store: store),
            project: project,
            catalog: ProjectAssetCatalog(projectID: project.id, verifiedAssets: [:])
        )

        let keyA = ProjectDocumentKey(projectID: project.id, documentID: docA.id)
        try session.applyDocumentEdits([ProjectDocumentEdit(key: keyA, expectedBody: "base\n", body: "local\n")])
        // Conflict was recorded for an EMPTY file (not a deletion!).
        let conflict = VaultV2Conflict(
            projectID: project.id,
            generation: 1,
            documentID: docA.id,
            relativePath: "S0.md",
            localUnsavedBody: "local\n",
            externalDiskBody: "",
            baseContentHash: manifest.documents[0].contentHash,
            externalContentHash: ProjectDigest.hash(Data()),
            isExternalDeletion: false
        )
        try await store.saveExternalConflicts([conflict])
        let coord = VaultExternalChangeCoordinator()
        coord.recordConflict(conflict)

        // Now external editor deletes the file completely!
        try FileManager.default.removeItem(at: originalURL)
        do {
            try await coord.resolveConflict(
                conflict.id,
                resolution: .acceptExternal,
                vaultStore: store,
                session: session
            )
            XCTFail("acceptExternal for an empty-file conflict must NOT accept external deletion")
        } catch {}
        XCTAssertEqual(coord.pendingConflicts.count, 1)
        XCTAssertEqual(session.document(docA.id)?.body, "local\n")
    }

    func testP1_CloudKitResolveAcceptRemoteRollsBackLocalFileOnStateWriteFailure() async throws {
        let root = try makeTempDir("ck-resolve-denied")
        let vaultURL = root.appendingPathComponent("Vault", isDirectory: true)
        let fs = ReauditFaultFileSystem()
        let store = VaultV2Store(vaultRoot: vaultURL, fileSystem: fs)
        let docA = WritingDocument(id: WritingDocumentID(), title: "S0", body: "base\n", kind: .manuscript)
        let project = WritingProject(id: WritingProjectID(), title: "CK롤백", mode: .fiction, documents: [docA])
        _ = try await store.save(project)

        let server = ReauditMockCKServer()
        let engine = VaultCloudKitSyncEngine(
            store: store,
            policy: .managedCloudKit(),
            deviceID: "dev-a",
            transportFactory: { ReauditMockCKTransport(server: server) }
        )
        _ = try await engine.syncNow()

        await server.simulateRemoteRevision(documentID: docA.id, body: "peer\n")
        _ = try await store.updateDocument(id: docA.id, body: "local\n")
        _ = try await engine.syncNow()
        let conflicts = await engine.unresolvedConflicts()
        let conflictID = try XCTUnwrap(conflicts.first?.id)

        fs.beforeWrite = { url in
            if url.lastPathComponent == "cloudkit-state.json" {
                throw CocoaError(.fileWriteNoPermission)
            }
        }
        do {
            try await engine.resolveConflict(id: conflictID, resolution: .acceptRemote)
            XCTFail("Expected state write failure")
        } catch {}
        fs.beforeWrite = nil

        XCTAssertEqual(try String(contentsOf: vaultURL.appendingPathComponent("S0.md"), encoding: .utf8), "local\n")
        let remaining = await engine.unresolvedConflicts()
        XCTAssertEqual(remaining.count, 1)
    }

    func testP1_UpdateDocumentRollsBackOnManifestFailurePreventingSelfConflict() async throws {
        let root = try makeTempDir("retry-manifest")
        let vaultURL = root.appendingPathComponent("Vault", isDirectory: true)
        let originalURL = vaultURL.appendingPathComponent("S0.md")
        let fs = ReauditFaultFileSystem()
        let store = VaultV2Store(vaultRoot: vaultURL, fileSystem: fs)
        let docA = WritingDocument(id: WritingDocumentID(), title: "S0", body: "base\n", kind: .manuscript)
        let project = WritingProject(id: WritingProjectID(), title: "재시도", mode: .fiction, documents: [docA])
        let manifest = try await store.save(project)

        let persistence = VaultV2ProjectPersistence(store: store)
        await persistence.seedBaseline(project: project, manifest: manifest)
        let loc = PurloryStorageLocation(rootDirectory: root.appendingPathComponent("app", isDirectory: true))
        let session = ProjectSession(
            store: ProjectStore(root: loc.projectsDirectory),
            defaults: try XCTUnwrap(UserDefaults(suiteName: "p-\(UUID())")),
            autosaveDelay: .seconds(3600)
        )
        try await session.adoptPersistence(
            persistence,
            project: project,
            catalog: ProjectAssetCatalog(projectID: project.id, verifiedAssets: [:])
        )

        let keyA = ProjectDocumentKey(projectID: project.id, documentID: docA.id)
        try session.applyDocumentEdits([ProjectDocumentEdit(key: keyA, expectedBody: "base\n", body: "first\n")])

        fs.beforeWrite = { url in
            if url.lastPathComponent == "project.json" {
                throw CocoaError(.fileWriteNoPermission)
            }
        }
        do {
            try await session.saveNow()
            XCTFail("Expected manifest write failure")
        } catch {}
        fs.beforeWrite = nil

        XCTAssertEqual(
            try String(contentsOf: originalURL, encoding: .utf8),
            "base\n",
            "Failed manifest commit must roll back .md"
        )
        try session.applyDocumentEdits([ProjectDocumentEdit(key: keyA, expectedBody: "first\n", body: "second\n")])
        try await session.saveNow()
        XCTAssertEqual(session.savePhase, .saved)
        XCTAssertEqual(try String(contentsOf: originalURL, encoding: .utf8), "second\n")
    }

    // MARK: - P2: Deleted record system fields must not resurrect when fetch fails after delete send

    func testP2_AppleCKSyncEngineDeletedFieldsStayStrippedAcrossRestartWhenFetchFails() async throws {
        let root = try makeTempDir("cache-reboot")
        let vaultURL = root.appendingPathComponent("Vault", isDirectory: true)
        let store = VaultV2Store(vaultRoot: vaultURL)
        let docA = WritingDocument(id: WritingDocumentID(), title: "S0", body: "base\n", kind: .manuscript)
        let project = WritingProject(id: WritingProjectID(), title: "캐시재시작", mode: .fiction, documents: [docA])
        _ = try await store.save(project)

        let docRecordName = "doc-\(docA.id.rawValue.uuidString.lowercased())"
        let zoneName = "PurloryVault-\(project.id.rawValue.uuidString.lowercased())"
        let zoneID = CKRecordZone.ID(zoneName: zoneName, ownerName: CKCurrentUserDefaultName)
        let ckID = CKRecord.ID(recordName: docRecordName, zoneID: zoneID)
        let seeded = CKRecord(recordType: VaultCloudKitRecordType.document.rawValue, recordID: ckID)
        let stateWithSystemFields = AppleCKSyncEngineTransport.encodeTransportState(
            engineStateData: Data("token-v1".utf8),
            systemFields: [docRecordName: AppleCKSyncEngineTransport.archiveSystemFields(of: seeded)]
        )

        let transport = ReauditDeleteThenFailFetchTransport(initialStateData: stateWithSystemFields)
        let engine = VaultCloudKitSyncEngine(
            store: store,
            policy: .managedCloudKit(),
            deviceID: "dev-a",
            transportFactory: { transport }
        )
        _ = try await engine.syncNow()

        // Delete docA locally, send deletion successfully, then fail fetchChanges.
        try await store.deleteDocument(id: docA.id, moveToTrash: false)
        await transport.setFailNextFetch(true)
        do {
            _ = try await engine.syncNow()
            XCTFail("Expected fetch failure after successful deletion")
        } catch {}

        // Simulate app restart with a brand-new transport hydrating persisted state.
        let persisted = try await engine.persistedState()
        let decoded = AppleCKSyncEngineTransport.decodeTransportState(persisted.engineStateData)
        XCTAssertEqual(decoded.engineStateData, Data("token-v1".utf8), "Fetch token must remain intact")

        let rebooted = AppleCKSyncEngineTransport(zoneName: zoneName)
        rebooted.simulateHydrate(initialStateData: persisted.engineStateData)
        XCTAssertFalse(
            rebooted.cachedSystemFieldRecordNames().contains(docRecordName),
            "Deleted record system fields must not resurrect after restart when fetch fails"
        )
    }

    // MARK: - P3: Read-only load() and foreign-project open must not recreate .vault.lock

    func testP3_ReadOnlyLoadAndForeignOpenDoNotRecreateVaultLock() async throws {
        let root = try makeTempDir("nolock")
        let vaultURL = root.appendingPathComponent("Vault", isDirectory: true)
        let store = VaultV2Store(vaultRoot: vaultURL)
        let docA = WritingDocument(id: WritingDocumentID(), title: "S0", body: "base\n", kind: .manuscript)
        let project = WritingProject(id: WritingProjectID(), title: "잠금없음", mode: .fiction, documents: [docA])
        _ = try await store.save(project)

        let lockURL = vaultURL.appendingPathComponent(".purlory/.vault.lock")
        let manifestURL = vaultURL.appendingPathComponent(".purlory/project.json")
        let beforeManifest = try Data(contentsOf: manifestURL)
        try FileManager.default.removeItem(at: lockURL)

        _ = try await store.load()
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: lockURL.path),
            "Read-only load() must not recreate .vault.lock"
        )

        try Data("stray\n".utf8).write(to: vaultURL.appendingPathComponent("stray.md"))
        do {
            _ = try await store.reconcileDiskBaselineOnOpen(expectedProjectID: WritingProjectID())
            XCTFail("Expected invalidManifest for foreign projectID")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: manifestURL), beforeManifest)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: lockURL.path),
            "Rejected foreign open must not recreate .vault.lock"
        )
    }

    // MARK: - P2: Conflict-bearing saves visit only excluded document IDs (O(|conflicts|))

    func testP2_ConflictBodyRefreshVisitsOnlyExcludedDocuments() async throws {
        let docs = (0 ..< 200).map { i in
            WritingDocument(id: WritingDocumentID(), title: "S\(i)", body: "body-\(i)\n", kind: .manuscript)
        }
        let fixture = try await makeSessionFixture(documents: docs)
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let runtime = VaultWorkspaceRuntime(storageLocation: fixture.location)
        let vaultDest = fixture.location.vaultsDirectory.appendingPathComponent("ConflictO1Vault", isDirectory: true)
        _ = try await runtime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: vaultDest)

        let conflictDoc = docs[42]
        let siblingDoc = docs[150]
        let conflictKey = ProjectDocumentKey(projectID: fixture.project.id, documentID: conflictDoc.id)
        let siblingKey = ProjectDocumentKey(projectID: fixture.project.id, documentID: siblingDoc.id)

        try Data("external-42\n".utf8).write(to: vaultDest.appendingPathComponent("S42.md"), options: .atomic)
        try fixture.session.applyDocumentEdits([ProjectDocumentEdit(
            key: conflictKey,
            expectedBody: "body-42\n",
            body: "local-42\n"
        )])
        do { try await fixture.session.saveNow() } catch {}
        XCTAssertEqual(runtime.pendingExternalConflictCount, 1)

        try fixture.session.applyDocumentEdits([
            ProjectDocumentEdit(key: conflictKey, expectedBody: "local-42\n", body: "local-42-next\n"),
            ProjectDocumentEdit(key: siblingKey, expectedBody: "body-150\n", body: "sibling-150-next\n")
        ])
        try await fixture.session.saveNow()

        let persistence = try XCTUnwrap(runtime.activePersistence)
        let visited = await persistence.lastConflictBodyVisitCount
        XCTAssertEqual(visited, 1, "Conflict body refresh must visit only the 1 conflicted document, not all 200")
        runtime.detach()
    }
}

// MARK: - Deterministic Helpers

private final class ReauditFaultFileSystem: ProjectFileSystem, @unchecked Sendable {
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
        if let hook = beforeWrite {
            try hook(url)
        }
        try local.writeAtomically(data, to: url)
    }
}

private actor ReauditMockCKServer {
    private var records: [String: VaultCloudKitRecord] = [:]
    private var deletedIDs: [String: VaultCloudKitRecordID] = [:]
    private var seq = 0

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
                record.serverChangeTag = "tag-\(seq)"
                records[name] = record
                deletedIDs.removeValue(forKey: name)
                saved.append(record)
            case .delete(let id):
                records.removeValue(forKey: id.recordName)
                deletedIDs[id.recordName] = id
                deleted.append(id)
            }
        }
        return VaultCloudKitSendBatchResult(
            savedRecords: saved,
            deletedRecordIDs: deleted,
            conflicts: conflicts,
            failedRetryable: [],
            updatedStateData: Data()
        )
    }

    func fetchChanges() -> VaultCloudKitFetchChangesResult {
        VaultCloudKitFetchChangesResult(
            fetchedRecords: Array(records.values),
            deletedRecordIDs: Array(deletedIDs.values),
            updatedStateData: Data("tok-\(seq)".utf8)
        )
    }

    func simulateRemoteRevision(documentID: WritingDocumentID, body: String) {
        let name = "doc-\(documentID.rawValue.uuidString.lowercased())"
        guard let existing = records[name] else { return }
        seq += 1
        let data = Data(body.utf8)
        records[name] = VaultCloudKitRecord(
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
            serverChangeTag: "tag-\(seq)",
            modifiedAt: .now,
            originDeviceID: "remote",
            isDeleted: false
        )
    }

    func record(documentID: WritingDocumentID) -> VaultCloudKitRecord? {
        let name = "doc-\(documentID.rawValue.uuidString.lowercased())"
        return records[name]
    }
}

private final class ReauditMockCKTransport: VaultCloudKitSyncTransport, @unchecked Sendable {
    let server: ReauditMockCKServer
    init(server: ReauditMockCKServer) {
        self.server = server
    }

    func sendChanges(_ changes: [VaultCloudKitPendingChange],
                     stateData: Data?) async throws -> VaultCloudKitSendBatchResult {
        await server.sendChanges(changes)
    }

    func fetchChanges(stateData: Data?) async throws -> VaultCloudKitFetchChangesResult {
        await server.fetchChanges()
    }
}

private actor ReauditDeleteThenFailFetchTransport: VaultCloudKitSyncTransport {
    private let initialStateData: Data
    private var failNextFetch = false

    init(initialStateData: Data) {
        self.initialStateData = initialStateData
    }

    func setFailNextFetch(_ value: Bool) {
        failNextFetch = value
    }

    func sendChanges(_ changes: [VaultCloudKitPendingChange],
                     stateData: Data?) async throws -> VaultCloudKitSendBatchResult {
        var saved: [VaultCloudKitRecord] = []
        var deleted: [VaultCloudKitRecordID] = []
        for change in changes {
            switch change.kind {
            case .save(var rec):
                rec.serverChangeTag = "t1"
                saved.append(rec)
            case .delete(let id):
                deleted.append(id)
            }
        }
        return VaultCloudKitSendBatchResult(
            savedRecords: saved,
            deletedRecordIDs: deleted,
            conflicts: [],
            failedRetryable: [],
            updatedStateData: initialStateData
        )
    }

    func fetchChanges(stateData: Data?) async throws -> VaultCloudKitFetchChangesResult {
        if failNextFetch {
            throw VaultSyncPolicyError.transportError("Simulated fetch failure after delete")
        }
        return VaultCloudKitFetchChangesResult(
            fetchedRecords: [],
            deletedRecordIDs: [],
            updatedStateData: initialStateData
        )
    }
}
