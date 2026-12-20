import CloudKit
import Foundation
import os
@testable import PurloryCore
@testable import PurloryFoundation
@testable import PurloryStorage
@testable import PurloryWorkspaceUI
import XCTest

@MainActor
final class AuditPR1StorageHardeningTests: XCTestCase {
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
            .appendingPathComponent("purlory-audit-pr1-\(label)-\(UUID().uuidString)", isDirectory: true)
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
        let suite = "purlory-audit-pr1-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let session = ProjectSession(store: store, defaults: defaults, autosaveDelay: .seconds(3600))
        let docs = documents ?? [
            WritingDocument(id: WritingDocumentID(), title: "1장", body: "baseA\n", kind: .manuscript)
        ]
        let project = WritingProject(id: WritingProjectID(), title: "감사 소설", mode: .fiction, documents: docs)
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

    // MARK: - P0-1: Overlapping flush + first failure must not lose prose

    func testP0_1_OverlappingFlushAndFirstFailureNeverDropsProse() async throws {
        let fixture = try await makeSessionFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let vaultDest = fixture.location.vaultsDirectory.appendingPathComponent("OverlapFlushVault", isDirectory: true)
        let vaultStore = VaultV2Store(vaultRoot: vaultDest)
        let manifest = try await vaultStore.save(fixture.project)
        let basePersistence = VaultV2ProjectPersistence(store: vaultStore)
        await basePersistence.seedBaseline(project: fixture.project, manifest: manifest)

        let gate = AuditPR1SaveGate()
        let gatedPersistence = AuditPR1GatedPersistence(wrapping: basePersistence, gate: gate)
        let catalog = try await vaultStore.assetCatalog()
        try await fixture.session.adoptPersistence(gatedPersistence, project: fixture.project, catalog: catalog)

        let docID = try XCTUnwrap(fixture.project.documents.first?.id)
        let key = ProjectDocumentKey(projectID: fixture.project.id, documentID: docID)
        try fixture.session.applyDocumentEdits([
            ProjectDocumentEdit(key: key, expectedBody: "baseA\n", body: "one\n")
        ])

        await gate.armFirstSavePauseAndFail()

        let firstFlushTask = Task { @MainActor in
            try await fixture.session.flush()
        }
        await gate.waitUntilFirstSaveEntered()

        // Invoke overlapping saveNow() while the first flush is still in flight.
        let secondSaveTask = Task { @MainActor in
            try await fixture.session.saveNow()
        }
        try await Task.sleep(for: .milliseconds(30))

        // Inject failure on the first save.
        await gate.releaseFirstSaveWithFailure()

        do {
            try await firstFlushTask.value
            XCTFail("First flush should have failed")
        } catch {
            // Expected injected failure
        }
        // Second save joining the failed flush must also fail (never falsely succeed and clear dirtyGeneration).
        do {
            try await secondSaveTask.value
            XCTFail("Overlapping saveNow() must not succeed when the underlying write failed")
        } catch {
            // Expected propagated failure
        }

        // Retry saveNow() MUST persist "one\n" to disk.
        try await fixture.session.saveNow()
        let mdURL = vaultDest.appendingPathComponent("1장.md")
        XCTAssertEqual(try String(contentsOf: mdURL, encoding: .utf8), "one\n")
    }

    // MARK: - P0-2: Non-UTF-8 .md must never remove document from manifest or CloudKit

    func testP0_2_NonUTF8MarkdownNeverDeletesDocumentFromManifestOrCloudKit() async throws {
        let fixture = try await makeSessionFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let server = AuditPR1MockCloudKitServer()
        let runtime = VaultWorkspaceRuntime(
            storageLocation: fixture.location,
            cloudKitTransportFactory: { AuditPR1MockCloudKitTransport(server: server) }
        )
        let vaultDest = fixture.location.vaultsDirectory.appendingPathComponent("BadUTF8Vault", isDirectory: true)
        _ = try await runtime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: vaultDest)
        try runtime.updateSyncPolicy(.managedCloudKit(), session: fixture.session)
        await runtime.syncCloudKitNow(session: fixture.session)

        let docID = try XCTUnwrap(fixture.project.documents.first?.id)
        let recordName = "doc-\(docID.rawValue.uuidString.lowercased())"
        let initialRemoteBody = await server.documentBody(recordName: recordName)
        XCTAssertEqual(initialRemoteBody, "baseA\n")
        runtime.detach()

        // Corrupt the .md file with invalid UTF-8 bytes while app is closed.
        let mdURL = vaultDest.appendingPathComponent("1장.md")
        try Data([0xFF, 0xFE, 0x80, 0xC0]).write(to: mdURL, options: .atomic)

        // Reopen must report an encoding/damaged-file error instead of dropping the document.
        let reopenedSession = ProjectSession(
            store: fixture.store,
            defaults: fixture.defaults,
            autosaveDelay: .seconds(3600)
        )
        let reopenedRuntime = VaultWorkspaceRuntime(
            storageLocation: fixture.location,
            cloudKitTransportFactory: { AuditPR1MockCloudKitTransport(server: server) }
        )
        do {
            try await reopenedRuntime.openVaultV2(at: vaultDest, session: reopenedSession)
            XCTFail("Opening a Vault with a non-UTF-8 tracked .md must throw an encoding/damaged-file error")
        } catch {
            // Expected error
        }

        // Manifest MUST still retain the original document ID.
        let vaultStore = VaultV2Store(vaultRoot: vaultDest)
        let manifestAfter = try await vaultStore.manifest()
        XCTAssertTrue(
            manifestAfter.documents.contains(where: { $0.id == docID }),
            "Non-UTF-8 file must never remove tracked document ID from Vault manifest"
        )

        // Running CloudKit sync directly against the store must fail instead of propagating deletion to CloudKit.
        let engine = VaultCloudKitSyncEngine(
            store: vaultStore,
            policy: .managedCloudKit(),
            deviceID: "mac-a",
            transportFactory: { AuditPR1MockCloudKitTransport(server: server) }
        )
        do {
            _ = try await engine.syncNow()
            XCTFail("CloudKit sync must fail when a tracked .md cannot be decoded as UTF-8")
        } catch {
            // Expected error
        }
        let remoteBodyAfter = await server.documentBody(recordName: recordName)
        XCTAssertEqual(
            remoteBodyAfter,
            "baseA\n",
            "Remote CloudKit document must NOT be deleted when local file has invalid UTF-8"
        )
        reopenedRuntime.detach()
    }

    // MARK: - P0-3: Pre-attach edits on restored conflict must persist across restart

    func testP0_3_PreAttachEditsOnRestoredConflictPersistAcrossSecondRestart() async throws {
        let fixture = try await makeSessionFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let runtime = VaultWorkspaceRuntime(storageLocation: fixture.location)
        let vaultDest = fixture.location.vaultsDirectory.appendingPathComponent(
            "PreAttachConflictVault",
            isDirectory: true
        )
        _ = try await runtime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: vaultDest)

        let docID = try XCTUnwrap(fixture.project.documents.first?.id)
        let mdURL = vaultDest.appendingPathComponent("1장.md")
        try Data("remote1\n".utf8).write(to: mdURL, options: .atomic)
        let vaultStore = try XCTUnwrap(runtime.activeVaultStore)
        try await vaultStore.saveExternalConflicts([
            VaultV2Conflict(
                projectID: fixture.project.id,
                generation: 1,
                documentID: docID,
                relativePath: "1장.md",
                localUnsavedBody: "local1\n",
                externalDiskBody: "remote1\n",
                baseContentHash: ProjectDigest.hash(Data("baseA\n".utf8)),
                externalContentHash: ProjectDigest.hash(Data("remote1\n".utf8))
            )
        ])
        runtime.detach()

        // Restart WITHOUT calling VaultWorkspaceRuntime.attachIfAdopted(session:).
        let restarted = ProjectSession(store: fixture.store, defaults: fixture.defaults, autosaveDelay: .seconds(3600))
        try await restarted.loadActiveProject()
        XCTAssertEqual(restarted.activeProject?.documents.first?.body, "local1\n")

        let key = ProjectDocumentKey(projectID: fixture.project.id, documentID: docID)
        try restarted.applyDocumentEdits([
            ProjectDocumentEdit(key: key, expectedBody: "local1\n", body: "beforeAttach\n")
        ])
        try await restarted.saveNow()

        // Remote .md on disk must remain untouched, AND post-restart edit must survive a second restart!
        XCTAssertEqual(try String(contentsOf: mdURL, encoding: .utf8), "remote1\n")

        let restartedAgain = ProjectSession(
            store: fixture.store,
            defaults: fixture.defaults,
            autosaveDelay: .seconds(3600)
        )
        try await restartedAgain.loadActiveProject()
        XCTAssertEqual(
            restartedAgain.activeProject?.documents.first?.body,
            "beforeAttach\n",
            "Edits to a conflicted document before runtime attach must persist durably"
        )
    }

    // MARK: - P0-4: Post-conflict edits during CloudKit server conflict must survive suspend/resume

    func testP0_4_CloudKitServerConflictPostEditsSurviveSuspendResume() async throws {
        let fixture = try await makeSessionFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let server = AuditPR1MockCloudKitServer()
        let runtime = VaultWorkspaceRuntime(
            storageLocation: fixture.location,
            cloudKitTransportFactory: { AuditPR1MockCloudKitTransport(server: server) }
        )
        let vaultDest = fixture.location.vaultsDirectory.appendingPathComponent(
            "CKConflictPostEditVault",
            isDirectory: true
        )
        _ = try await runtime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: vaultDest)
        try runtime.updateSyncPolicy(.managedCloudKit(), session: fixture.session)
        await runtime.syncCloudKitNow(session: fixture.session)

        let docID = try XCTUnwrap(fixture.project.documents.first?.id)
        let key = ProjectDocumentKey(projectID: fixture.project.id, documentID: docID)

        // Device B updates the same document on server.
        let deviceBRoot = try makeTempDir("ck-post-b").appendingPathComponent("VaultB", isDirectory: true)
        let storeB = VaultV2Store(vaultRoot: deviceBRoot)
        _ = try await storeB.save(WritingProject(
            id: fixture.project.id,
            title: fixture.project.title,
            mode: .fiction,
            documents: []
        ))
        let engineB = VaultCloudKitSyncEngine(
            store: storeB,
            policy: .managedCloudKit(),
            deviceID: "mac-b",
            transportFactory: { AuditPR1MockCloudKitTransport(server: server) }
        )
        _ = try await engineB.syncNow()
        _ = try await storeB.updateDocument(id: docID, body: "remoteFromB\n")
        _ = try await engineB.syncNow()

        // Device A edits locally to "localBefore\n" and syncs -> triggers real CloudKit server conflict!
        try fixture.session.applyDocumentEdits([
            ProjectDocumentEdit(key: key, expectedBody: "baseA\n", body: "localBefore\n")
        ])
        await runtime.syncCloudKitNow(session: fixture.session)
        XCTAssertGreaterThan(runtime.pendingCloudKitConflictCount, 0, "Expected CloudKit server conflict")

        // User continues writing after conflict ("localAfter\n") and saves.
        try fixture.session.applyDocumentEdits([
            ProjectDocumentEdit(key: key, expectedBody: "localBefore\n", body: "localAfter\n")
        ])
        try await fixture.session.saveNow()

        // Suspend and resume session -> post-conflict writing MUST survive!
        try await fixture.session.suspend()
        try await fixture.session.resume()
        XCTAssertEqual(
            fixture.session.activeProject?.documents.first?.body,
            "localAfter\n",
            "Writing added after a CloudKit server conflict must survive suspend/resume"
        )
        runtime.detach()
    }

    // MARK: - P0-5: Conflict journal write/delete/corrupt failures must never be swallowed

    func testP0_5_ConflictJournalWriteDeleteAndCorruptErrorsAreNeverSwallowed() async throws {
        let fixture = try await makeSessionFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let vaultDest = fixture.location.vaultsDirectory.appendingPathComponent(
            "ConflictJournalFailVault",
            isDirectory: true
        )
        let runtime = VaultWorkspaceRuntime(storageLocation: fixture.location)
        _ = try await runtime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: vaultDest)

        let docID = try XCTUnwrap(fixture.project.documents.first?.id)
        let mdURL = vaultDest.appendingPathComponent("1장.md")
        try Data("remoteDisk\n".utf8).write(to: mdURL, options: .atomic)
        let vaultStore = try XCTUnwrap(runtime.activeVaultStore)
        let conflict = VaultV2Conflict(
            projectID: fixture.project.id,
            generation: 1,
            documentID: docID,
            relativePath: "1장.md",
            localUnsavedBody: "localInitial\n",
            externalDiskBody: "remoteDisk\n",
            baseContentHash: ProjectDigest.hash(Data("baseA\n".utf8)),
            externalContentHash: ProjectDigest.hash(Data("remoteDisk\n".utf8))
        )
        try await vaultStore.saveExternalConflicts([conflict])
        runtime.externalChanges.recordConflict(conflict)

        // (a) Unwritable .purlory/sync directory must cause saveNow() to FAIL rather than reporting .saved!
        let syncDir = vaultDest.appendingPathComponent(".purlory/sync", isDirectory: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: syncDir.path)
        chmodRestores.append((syncDir, 0o755))

        let key = ProjectDocumentKey(projectID: fixture.project.id, documentID: docID)
        try fixture.session.applyDocumentEdits([
            ProjectDocumentEdit(key: key, expectedBody: "baseA\n", body: "localUpdatedUnwritable\n")
        ])
        do {
            try await fixture.session.saveNow()
            XCTFail("saveNow() must fail when persisting updated conflict prose fails")
        } catch {
            XCTAssertEqual(fixture.session.savePhase, .failed)
        }

        // (b) Failed conflict journal deletion during resolveConflict must throw instead of silently succeeding.
        do {
            try await runtime.externalChanges.resolveConflict(
                conflict.id,
                resolution: .acceptExternal,
                vaultStore: vaultStore,
                session: fixture.session
            )
            XCTFail("resolveConflict must throw when updating/deleting external-conflicts.json fails")
        } catch {
            // Expected error
        }

        // Restore write permission, then corrupt external-conflicts.json -> opening MUST fail, not silently drop
        // conflicts.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: syncDir.path)
        let conflictsFile = vaultDest.appendingPathComponent(VaultV2Layout.externalConflictsRelativePath)
        try Data("{corrupt-json".utf8).write(to: conflictsFile, options: .atomic)
        runtime.detach()

        let reopenedSession = ProjectSession(
            store: fixture.store,
            defaults: fixture.defaults,
            autosaveDelay: .seconds(3600)
        )
        do {
            try await reopenedSession.loadActiveProject()
            XCTFail(
                "Opening a Vault with corrupt external-conflicts.json must throw instead of silently discarding conflicts"
            )
        } catch {
            // Expected error
        }
    }

    // MARK: - P0-6: Second external edit guard & atomic copy-first in conflict resolution

    func testP0_6_ConflictResolutionGuardsSecondExternalEditAndCopiesAtomicallyBeforeMutatingOriginal() async throws {
        // (a) Second external edit after conflict must block .keepLocal and refresh conflict instead of overwriting.
        let fixture = try await makeSessionFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let vaultDest = fixture.location.vaultsDirectory.appendingPathComponent(
            "SecondEditGuardVault",
            isDirectory: true
        )
        let faultFS = AuditPR1FaultFileSystem()
        let vaultStore = VaultV2Store(vaultRoot: vaultDest, fileSystem: faultFS)
        let manifest = try await vaultStore.save(fixture.project)
        let persistence = VaultV2ProjectPersistence(store: vaultStore)
        await persistence.seedBaseline(project: fixture.project, manifest: manifest)
        let catalog = try await vaultStore.assetCatalog()
        try await fixture.session.adoptPersistence(persistence, project: fixture.project, catalog: catalog)

        let docID = try XCTUnwrap(fixture.project.documents.first?.id)
        let key = ProjectDocumentKey(projectID: fixture.project.id, documentID: docID)
        try fixture.session.applyDocumentEdits([
            ProjectDocumentEdit(key: key, expectedBody: "baseA\n", body: "localDraft\n")
        ])

        let mdURL = vaultDest.appendingPathComponent("1장.md")
        try Data("external1\n".utf8).write(to: mdURL, options: .atomic)

        let coordinator = VaultExternalChangeCoordinator()
        coordinator.bind(projectID: fixture.project.id, generation: 1)
        let conflict = VaultV2Conflict(
            projectID: fixture.project.id,
            generation: 1,
            documentID: docID,
            relativePath: "1장.md",
            localUnsavedBody: "localDraft\n",
            externalDiskBody: "external1\n",
            baseContentHash: ProjectDigest.hash(Data("baseA\n".utf8)),
            externalContentHash: ProjectDigest.hash(Data("external1\n".utf8))
        )
        coordinator.recordConflict(conflict)
        try await vaultStore.saveExternalConflicts(coordinator.pendingConflicts)

        // Second external edit lands BEFORE user chooses .keepLocal!
        try Data("external2\n".utf8).write(to: mdURL, options: .atomic)

        do {
            try await coordinator.resolveConflict(
                conflict.id,
                resolution: .keepLocal,
                vaultStore: vaultStore,
                session: fixture.session
            )
            XCTFail(".keepLocal must refuse to overwrite unseen second external edit")
        } catch {
            // Expected CAS conflict
        }
        XCTAssertEqual(try String(contentsOf: mdURL, encoding: .utf8), "external2\n")
        XCTAssertEqual(coordinator.pendingConflicts.first?.externalDiskBody, "external2\n")

        // (b) Third external edit before .saveBothAsCopy must also refuse to overwrite unseen disk edit!
        let updatedConflictID = try XCTUnwrap(coordinator.pendingConflicts.first?.id)
        try Data("external3\n".utf8).write(to: mdURL, options: .atomic)
        do {
            try await coordinator.resolveConflict(
                updatedConflictID,
                resolution: .saveBothAsCopy(copyTitle: "1장 사본"),
                vaultStore: vaultStore,
                session: fixture.session
            )
            XCTFail(".saveBothAsCopy must refuse to overwrite unseen external edit")
        } catch {
            // Expected CAS conflict
        }
        XCTAssertEqual(try String(contentsOf: mdURL, encoding: .utf8), "external3\n")
        XCTAssertEqual(coordinator.pendingConflicts.first?.externalDiskBody, "external3\n")

        // (c) Mid-copy write failure during .saveBothAsCopy MUST leave original file untouched!
        let currentConflictID = try XCTUnwrap(coordinator.pendingConflicts.first?.id)
        faultFS.failWriteMatching = { url in url.lastPathComponent.contains("실패사본") }
        do {
            try await coordinator.resolveConflict(
                currentConflictID,
                resolution: .saveBothAsCopy(copyTitle: "실패사본"),
                vaultStore: vaultStore,
                session: fixture.session
            )
            XCTFail("Expected injected write failure while creating conflict copy")
        } catch {
            // Expected failure
        }
        faultFS.failWriteMatching = nil
        XCTAssertEqual(
            try String(contentsOf: mdURL, encoding: .utf8),
            "external3\n",
            "Failed conflict copy creation must NOT have mutated the original .md file"
        )
        XCTAssertEqual(coordinator.pendingConflicts.count, 1)
    }

    // MARK: - P1-2: CloudKit remote userData deletion must propagate without resurrection

    func testP1_2_CloudKitRemoteUserDataDeletionPropagatesAndNeverResurrects() async throws {
        let workspace = try makeTempDir("ck-userdata-del")
        let rootA = workspace.appendingPathComponent("VaultA", isDirectory: true)
        let rootB = workspace.appendingPathComponent("VaultB", isDirectory: true)
        let projectID = WritingProjectID()
        let doc = WritingDocument(id: WritingDocumentID(), title: "1장", body: "본문\n", kind: .manuscript)
        let initial = WritingProject(
            id: projectID,
            title: "연대기",
            mode: .fiction,
            documents: [doc],
            userData: [
                "key-a": Data("val-a".utf8),
                "key-d": Data("val-d".utf8)
            ]
        )

        let storeA = VaultV2Store(vaultRoot: rootA)
        let storeB = VaultV2Store(vaultRoot: rootB)
        _ = try await storeA.save(initial)
        _ = try await storeB.save(WritingProject(id: projectID, title: "연대기", mode: .fiction, documents: []))

        let server = AuditPR1MockCloudKitServer()
        let engineA = VaultCloudKitSyncEngine(
            store: storeA,
            policy: .managedCloudKit(),
            deviceID: "mac-a",
            transportFactory: { AuditPR1MockCloudKitTransport(server: server) }
        )
        let engineB = VaultCloudKitSyncEngine(
            store: storeB,
            policy: .managedCloudKit(),
            deviceID: "mac-b",
            transportFactory: { AuditPR1MockCloudKitTransport(server: server) }
        )

        _ = try await engineA.syncNow()
        _ = try await engineB.syncNow()
        let loadedBInitial = try await storeB.load()
        XCTAssertEqual(loadedBInitial.userData["key-d"], Data("val-d".utf8))

        // Device B deletes userData["key-d"] and syncs.
        var projectB = try await storeB.load()
        projectB.userData.removeValue(forKey: "key-d")
        _ = try await storeB.save(projectB)
        _ = try await engineB.syncNow()

        // Device A syncs -> key-d MUST be deleted locally and NOT resurrected on a subsequent sync!
        _ = try await engineA.syncNow()
        let loadedAAfterDelete = try await storeA.load()
        XCTAssertNil(
            loadedAAfterDelete.userData["key-d"],
            "Remote CloudKit userData deletion must delete the key locally"
        )
        _ = try await engineA.syncNow()
        _ = try await engineB.syncNow()
        let loadedBAfterSecondSync = try await storeB.load()
        XCTAssertNil(loadedBAfterSecondSync.userData["key-d"], "Deleted userData key must not resurrect on next sync")
    }

    // MARK: - P1-3: Partial multi-doc incremental save failure must not cause false CAS conflict on next edit

    func testP1_3_PartialMultiDocumentIncrementalSaveFailureDoesNotCauseFalseCASConflictOnNextEdit() async throws {
        let docA = WritingDocument(id: WritingDocumentID(), title: "장A", body: "baseA\n", kind: .manuscript)
        let docB = WritingDocument(id: WritingDocumentID(), title: "장B", body: "baseB\n", kind: .manuscript)
        let fixture = try await makeSessionFixture(documents: [docA, docB])
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let faultFS = AuditPR1FaultFileSystem()
        let vaultDest = fixture.location.vaultsDirectory.appendingPathComponent(
            "PartialMultiDocVault",
            isDirectory: true
        )
        let vaultStore = VaultV2Store(vaultRoot: vaultDest, fileSystem: faultFS)
        let manifest = try await vaultStore.save(fixture.project)
        let persistence = VaultV2ProjectPersistence(store: vaultStore)
        await persistence.seedBaseline(project: fixture.project, manifest: manifest)
        let catalog = try await vaultStore.assetCatalog()
        try await fixture.session.adoptPersistence(persistence, project: fixture.project, catalog: catalog)

        let keyA = ProjectDocumentKey(projectID: fixture.project.id, documentID: docA.id)
        let keyB = ProjectDocumentKey(projectID: fixture.project.id, documentID: docB.id)
        try fixture.session.applyDocumentEdits([
            ProjectDocumentEdit(key: keyA, expectedBody: "baseA\n", body: "editA1\n"),
            ProjectDocumentEdit(key: keyB, expectedBody: "baseB\n", body: "editB1\n")
        ])

        // Fail ONLY the write to 장B.md while 장A.md succeeds!
        faultFS.failWriteMatching = { url in url.lastPathComponent == "장B.md" }
        do {
            try await fixture.session.saveNow()
            XCTFail("Expected injected write failure on 장B.md")
        } catch {
            // Expected failure
        }
        faultFS.failWriteMatching = nil

        // Retry saveNow() completes 장B.md.
        try await fixture.session.saveNow()

        // Subsequent edit on 장A MUST NOT hit a false VaultV2OptimisticConflictError!
        try fixture.session.applyDocumentEdits([
            ProjectDocumentEdit(key: keyA, expectedBody: "editA1\n", body: "editA2\n")
        ])
        try await fixture.session.saveNow()
        XCTAssertEqual(try String(contentsOf: vaultDest.appendingPathComponent("장A.md"), encoding: .utf8), "editA2\n")
        XCTAssertEqual(try String(contentsOf: vaultDest.appendingPathComponent("장B.md"), encoding: .utf8), "editB1\n")
    }

    // MARK: - P1-7: Ancestor directory replaced by symlink must be rejected

    func testP1_7_RegisteredVaultAncestorReplacedBySymlinkIsStrictlyRejected() async throws {
        let fixture = try await makeSessionFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let parentContainer = try makeTempDir("ancestor-symlink")
        let realParent = parentContainer.appendingPathComponent("RealParent", isDirectory: true)
        let cloneParent = parentContainer.appendingPathComponent("CloneParent", isDirectory: true)
        try FileManager.default.createDirectory(at: realParent, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cloneParent, withIntermediateDirectories: true)

        let vaultDest = realParent.appendingPathComponent("MyVault", isDirectory: true)
        let runtime = VaultWorkspaceRuntime(storageLocation: fixture.location)
        _ = try await runtime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: vaultDest)
        runtime.detach()

        // Copy Vault to CloneParent, then replace RealParent with a symlink pointing to CloneParent!
        let cloneVault = cloneParent.appendingPathComponent("MyVault", isDirectory: true)
        try FileManager.default.copyItem(at: vaultDest, to: cloneVault)
        try FileManager.default.removeItem(at: realParent)
        try FileManager.default.createSymbolicLink(at: realParent, withDestinationURL: cloneParent)

        let restarted = ProjectSession(store: fixture.store, defaults: fixture.defaults, autosaveDelay: .seconds(3600))
        do {
            try await restarted.loadActiveProject()
            XCTFail("Registered Vault whose ancestor directory became a symlink MUST be rejected")
        } catch {
            // Expected security rejection
        }
    }

    // MARK: - P1-8: Foreign Vault with different project ID must be rejected BEFORE mutating manifest

    func testP1_8_ForeignVaultWithDifferentProjectIDIsRejectedBeforeMutatingManifest() async throws {
        let fixture = try await makeSessionFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let vaultDest = fixture.location.vaultsDirectory.appendingPathComponent("SwappedVault", isDirectory: true)
        let runtime = VaultWorkspaceRuntime(storageLocation: fixture.location)
        _ = try await runtime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: vaultDest)
        runtime.detach()

        // Replace vaultDest with a foreign Vault belonging to a DIFFERENT project ID (3 docs + 1 untracked .md).
        try FileManager.default.removeItem(at: vaultDest)
        let foreignProject = WritingProject(
            id: WritingProjectID(),
            title: "남의 프로젝트",
            mode: .fiction,
            documents: [
                WritingDocument(id: WritingDocumentID(), title: "외부1", body: "a\n", kind: .manuscript),
                WritingDocument(id: WritingDocumentID(), title: "외부2", body: "b\n", kind: .manuscript),
                WritingDocument(id: WritingDocumentID(), title: "외부3", body: "c\n", kind: .manuscript)
            ]
        )
        let foreignStore = VaultV2Store(vaultRoot: vaultDest)
        _ = try await foreignStore.save(foreignProject)
        try Data("untracked external note\n".utf8).write(
            to: vaultDest.appendingPathComponent("미추적.md"),
            options: .atomic
        )

        let restarted = ProjectSession(store: fixture.store, defaults: fixture.defaults, autosaveDelay: .seconds(3600))
        do {
            try await restarted.loadActiveProject()
            XCTFail("Expected ProjectStoreError.invalidManifest when Vault project ID does not match registry")
        } catch {
            // Expected rejection
        }

        let foreignManifestAfter = try await foreignStore.manifest()
        XCTAssertEqual(
            foreignManifestAfter.documents.count,
            3,
            "Rejected foreign Vault's manifest must NOT be mutated before ID verification"
        )
    }

    // MARK: - P3-1: Opening a missing registered Vault must not recreate an empty directory or lock file

    func testP3_1_OpeningMissingRegisteredVaultDoesNotCreateEmptyDirectoryOrLockFile() async throws {
        let fixture = try await makeSessionFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let vaultDest = fixture.location.vaultsDirectory.appendingPathComponent("DeletedVault", isDirectory: true)
        let runtime = VaultWorkspaceRuntime(storageLocation: fixture.location)
        _ = try await runtime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: vaultDest)
        runtime.detach()

        try FileManager.default.removeItem(at: vaultDest)
        XCTAssertFalse(FileManager.default.fileExists(atPath: vaultDest.path))

        let restarted = ProjectSession(store: fixture.store, defaults: fixture.defaults, autosaveDelay: .seconds(3600))
        do {
            try await restarted.loadActiveProject()
            XCTFail("Expected error opening deleted Vault")
        } catch {
            // Expected error
        }

        XCTAssertFalse(
            FileManager.default.fileExists(atPath: vaultDest.path),
            "Failed read/open of a missing Vault must NOT recreate an empty directory or .vault.lock"
        )
    }

    // MARK: - P2-1: CloudKit deleted record system fields must not be re-injected from pre-send state

    func testP2_1_AppleCKSyncEngineDeletedRecordFieldsAreNotReinjectedFromPreSendState() {
        let zoneID = CKRecordZone.ID(zoneName: "PurloryVault-p2-1", ownerName: CKCurrentUserDefaultName)
        let ckID = CKRecord.ID(recordName: "doc-deleted-1", zoneID: zoneID)
        let record = CKRecord(recordType: VaultCloudKitRecordType.document.rawValue, recordID: ckID)
        record["relativePath"] = "삭제장.md" as CKRecordValue
        record["contentHash"] = "hash-1" as CKRecordValue
        record["payload"] = Data("본문".utf8) as CKRecordValue
        record["originDeviceID"] = "mac-a" as CKRecordValue

        let transport = AppleCKSyncEngineTransport(
            containerIdentifier: "iCloud.app.purlory",
            zoneName: zoneID.zoneName
        )
        transport.simulateSeedRecord(record)
        let preSendStateData = transport.currentPersistedStateData()
        XCTAssertEqual(transport.cachedSystemFieldRecordNames(), ["doc-deleted-1"])

        // Initial hydration captures state once.
        transport.simulateHydrate(initialStateData: preSendStateData)
        XCTAssertEqual(transport.cachedSystemFieldRecordNames(), ["doc-deleted-1"])

        // Sent deletion clears cached system fields.
        transport.simulateSentDeletion(recordName: "doc-deleted-1")
        XCTAssertTrue(transport.cachedSystemFieldRecordNames().isEmpty)

        // Subsequent fetch prepared with pre-send token MUST NOT re-inject the deleted record's system fields!
        transport.simulateHydrate(initialStateData: preSendStateData)
        XCTAssertTrue(
            transport.cachedSystemFieldRecordNames().isEmpty,
            "Deleted record's cached system fields must not be re-injected from pre-send stateData"
        )
    }

    // MARK: - P2-3: Re-acquiring security-scoped URL for the same URL must still release prior scope

    func testP2_3_ReplaceSecurityScopedURLReleasesPreviousScopeOnSameURL() async throws {
        let fixture = try await makeSessionFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        var stoppedURLs: [URL] = []
        fixture.session.securityScopeStopHandler = { url in
            stoppedURLs.append(url)
        }
        let vaultURL = fixture.root.appendingPathComponent("SameScopedVault", isDirectory: true)

        fixture.session.replaceSecurityScopedURL(vaultURL)
        XCTAssertEqual(stoppedURLs.count, 0)

        // Re-acquiring the exact same URL MUST stop the previous acquisition so refcount stays balanced.
        fixture.session.replaceSecurityScopedURL(vaultURL)
        XCTAssertEqual(stoppedURLs, [vaultURL])

        fixture.session.replaceSecurityScopedURL(nil)
        XCTAssertEqual(stoppedURLs, [vaultURL, vaultURL])
    }
}

// MARK: - Deterministic Fault Injection & Mock Helpers

private actor AuditPR1SaveGate {
    private var armed = false
    private var entered = false
    private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseContinuation: CheckedContinuation<Void, any Error>?

    func armFirstSavePauseAndFail() {
        armed = true
        entered = false
    }

    func waitUntilFirstSaveEntered() async {
        if entered { return }
        await withCheckedContinuation { continuation in
            enteredWaiters.append(continuation)
        }
    }

    func interceptSaveIfArmed() async throws {
        guard armed else { return }
        armed = false
        entered = true
        for waiter in enteredWaiters {
            waiter.resume()
        }
        enteredWaiters.removeAll()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            releaseContinuation = continuation
        }
    }

    func releaseFirstSaveWithFailure() {
        releaseContinuation?.resume(throwing: CocoaError(.fileWriteUnknown))
        releaseContinuation = nil
    }
}

private actor AuditPR1GatedPersistence: ProjectPersistence {
    nonisolated let kind: ProjectPersistenceKind
    private let wrapped: VaultV2ProjectPersistence
    private let gate: AuditPR1SaveGate

    init(wrapping wrapped: VaultV2ProjectPersistence, gate: AuditPR1SaveGate) {
        self.wrapped = wrapped
        kind = wrapped.kind
        self.gate = gate
    }

    func load(projectID: WritingProjectID) async throws -> WritingProject {
        try await wrapped.load(projectID: projectID)
    }

    func save(
        _ project: WritingProject,
        expectedDocumentHashes: [WritingDocumentID: String]?,
        allowDocumentRemovalIDs: Set<WritingDocumentID>,
        excludedConflictedDocumentIDs: Set<WritingDocumentID>,
        dirtyHint: ProjectPersistenceDirtyHint?
    ) async throws -> ProjectPersistenceSaveOutcome {
        try await gate.interceptSaveIfArmed()
        return try await wrapped.save(
            project,
            expectedDocumentHashes: expectedDocumentHashes,
            allowDocumentRemovalIDs: allowDocumentRemovalIDs,
            excludedConflictedDocumentIDs: excludedConflictedDocumentIDs,
            dirtyHint: dirtyHint
        )
    }

    func addAsset(_ data: Data, reference: String, projectID: WritingProjectID) async throws {
        try await wrapped.addAsset(data, reference: reference, projectID: projectID)
    }

    func assetData(reference: String, projectID: WritingProjectID) async throws -> Data? {
        try await wrapped.assetData(reference: reference, projectID: projectID)
    }

    func assetCatalog(projectID: WritingProjectID) async throws -> ProjectAssetCatalog {
        try await wrapped.assetCatalog(projectID: projectID)
    }

    func withIntelligenceFile<Result: Sendable>(
        projectID: WritingProjectID,
        documentID: WritingDocumentID?,
        name: String,
        companions: [String],
        operation: @Sendable (URL) throws -> Result
    ) async throws -> Result {
        try await wrapped.withIntelligenceFile(
            projectID: projectID,
            documentID: documentID,
            name: name,
            companions: companions,
            operation: operation
        )
    }

    func commitManuscriptGitVersion(
        projectID: WritingProjectID,
        documentID: WritingDocumentID,
        branch: String,
        message: String,
        text: String,
        parentSHAs: [String],
        timestamp: Date
    ) async throws -> ProjectGitCommitRecord {
        try await wrapped.commitManuscriptGitVersion(
            projectID: projectID,
            documentID: documentID,
            branch: branch,
            message: message,
            text: text,
            parentSHAs: parentSHAs,
            timestamp: timestamp
        )
    }

    func readManuscriptGitBlob(
        projectID: WritingProjectID,
        commitSHA: String,
        documentID: WritingDocumentID
    ) async throws -> String {
        try await wrapped.readManuscriptGitBlob(projectID: projectID, commitSHA: commitSHA, documentID: documentID)
    }

    func testGitRemoteConnection(
        config: ProjectGitRemoteConfig,
        credentials: ProjectGitRemoteCredentials,
        transport: any ProjectGitHTTPTransport
    ) async throws -> ProjectGitRemoteConnectionStatus {
        try await wrapped.testGitRemoteConnection(config: config, credentials: credentials, transport: transport)
    }

    func pushToGitRemote(
        projectID: WritingProjectID,
        config: ProjectGitRemoteConfig,
        credentials: ProjectGitRemoteCredentials,
        message: String,
        conflictPolicy: ProjectGitPushConflictPolicy,
        transport: any ProjectGitHTTPTransport
    ) async throws -> ProjectGitPushResult {
        try await wrapped.pushToGitRemote(
            projectID: projectID,
            config: config,
            credentials: credentials,
            message: message,
            conflictPolicy: conflictPolicy,
            transport: transport
        )
    }

    func preserveConflictCopyOnTermination(
        for conflict: VaultV2OptimisticConflictError,
        in project: WritingProject
    ) async throws {
        try await wrapped.preserveConflictCopyOnTermination(for: conflict, in: project)
    }

    func preserveUnresolvedConflictCopiesOnTermination(
        for conflictedDocumentIDs: Set<WritingDocumentID>,
        in project: WritingProject
    ) async throws {
        try await wrapped.preserveUnresolvedConflictCopiesOnTermination(for: conflictedDocumentIDs, in: project)
    }
}

private final class AuditPR1FaultFileSystem: ProjectFileSystem, @unchecked Sendable {
    private let local = LocalProjectFileSystem()
    private let lock = OSAllocatedUnfairLock<(@Sendable (URL) -> Bool)?>(initialState: nil)

    var failWriteMatching: (@Sendable (URL) -> Bool)? {
        get { lock.withLock { $0 } }
        set { lock.withLock { $0 = newValue } }
    }

    func createDirectory(at url: URL) throws {
        try local.createDirectory(at: url)
    }

    func writeAtomically(_ data: Data, to url: URL) throws {
        if let matcher = failWriteMatching, matcher(url) {
            throw CocoaError(.fileWriteNoPermission)
        }
        try local.writeAtomically(data, to: url)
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
}

private actor AuditPR1MockCloudKitServer {
    private var records: [String: VaultCloudKitRecord] = [:]
    private var deletedIDs: [String: VaultCloudKitRecordID] = [:]
    private var seq = 0
    private var log: [(Int, String, Bool)] = []

    func documentBody(recordName: String) -> String? {
        guard let record = records[recordName] else { return nil }
        return String(bytes: record.payload, encoding: .utf8)
    }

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
                record.serverChangeTag = "audit-seq-\(seq)"
                records[name] = record
                deletedIDs.removeValue(forKey: name)
                log.append((seq, name, false))
                saved.append(record)
            case .delete(let id):
                seq += 1
                records.removeValue(forKey: id.recordName)
                deletedIDs[id.recordName] = id
                log.append((seq, id.recordName, true))
                deleted.append(id)
            }
        }
        return VaultCloudKitSendBatchResult(
            savedRecords: saved,
            deletedRecordIDs: deleted,
            conflicts: conflicts,
            failedRetryable: [],
            updatedStateData: Data("tok-\(seq)".utf8)
        )
    }

    func fetchChanges(stateData: Data?) -> VaultCloudKitFetchChangesResult {
        let since: Int = {
            guard let stateData,
                  let text = String(bytes: stateData, encoding: .utf8),
                  text.hasPrefix("tok-"),
                  let n = Int(text.dropFirst(4))
            else { return 0 }
            return n
        }()
        var latestByName: [String: Bool] = [:]
        for entry in log where entry.0 > since {
            latestByName[entry.1] = entry.2
        }
        var fetched: [VaultCloudKitRecord] = []
        var deletes: [VaultCloudKitRecordID] = []
        for name in latestByName.keys.sorted() {
            if latestByName[name] == true {
                if let id = deletedIDs[name] { deletes.append(id) }
            } else if let record = records[name] {
                fetched.append(record)
            }
        }
        return VaultCloudKitFetchChangesResult(
            fetchedRecords: fetched,
            deletedRecordIDs: deletes,
            updatedStateData: Data("tok-\(seq)".utf8)
        )
    }
}

private struct AuditPR1MockCloudKitTransport: VaultCloudKitSyncTransport {
    let server: AuditPR1MockCloudKitServer

    func sendChanges(_ changes: [VaultCloudKitPendingChange],
                     stateData: Data?) async throws -> VaultCloudKitSendBatchResult {
        await server.sendChanges(changes)
    }

    func fetchChanges(stateData: Data?) async throws -> VaultCloudKitFetchChangesResult {
        await server.fetchChanges(stateData: stateData)
    }
}
