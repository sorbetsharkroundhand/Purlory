import AppKit
import Foundation
@testable import PurloryCore
@testable import PurloryFoundation
@testable import PurloryStorage
@testable import PurloryWorkspaceUI
import XCTest

@MainActor
final class VaultIntegrityReviewTests: XCTestCase {
    private var tempDirs: [URL] = []

    override func tearDown() async throws {
        for dir in tempDirs {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirs.removeAll()
        try await super.tearDown()
    }

    private func makeTempDir(_ label: String = #function) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purlory-vault-integrity-\(label)-\(UUID().uuidString)", isDirectory: true)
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
        let documentID: WritingDocumentID
        let defaults: UserDefaults
        let suite: String
    }

    private func makeSessionFixture(
        projectTitle: String = "검증 소설",
        documentTitle: String = "1장",
        body: String = "BASE\n"
    ) async throws -> SessionFixture {
        let root = try makeTempDir("fixture")
        let location = PurloryStorageLocation(rootDirectory: root)
        let store = ProjectStore(root: location.projectsDirectory)
        let suite = "purlory-vault-integrity-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let session = ProjectSession(store: store, defaults: defaults, autosaveDelay: .seconds(3600))
        let docID = WritingDocumentID()
        let doc = WritingDocument(id: docID, title: documentTitle, body: body, kind: .manuscript)
        let project = WritingProject(id: WritingProjectID(), title: projectTitle, mode: .fiction, documents: [doc])
        try await session.saveAndActivate(project)
        return SessionFixture(
            root: root,
            location: location,
            store: store,
            session: session,
            project: project,
            documentID: docID,
            defaults: defaults,
            suite: suite
        )
    }

    // MARK: - P0-1: CloudKit Sync Must Flush Dirty Edits & Protect Concurrent Edits During Await

    func testP0_1_SyncCloudKitFlushesDirtySessionBeforeSyncAndNeverClobbersUnsavedEdits() async throws {
        let fixture = try await makeSessionFixture(body: "BASE\n")
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let server = ReviewMockCloudKitServer()
        let runtime = VaultWorkspaceRuntime(
            storageLocation: fixture.location,
            cloudKitTransportFactory: { ReviewMockCloudKitTransport(server: server) }
        )
        let managedDest = fixture.location.vaultsDirectory.appendingPathComponent("ManagedSyncFlush", isDirectory: true)
        _ = try await runtime.migrateActiveProjectToVaultV2(
            session: fixture.session,
            destinationURL: managedDest
        )
        try runtime.updateSyncPolicy(.managedCloudKit(), session: fixture.session)

        // Baseline sync so Device has BASE on server
        await runtime.syncCloudKitNow(session: fixture.session)

        // User edits in editor BEFORE autosave flushes (session.savePhase == .dirty)
        let key = ProjectDocumentKey(projectID: fixture.project.id, documentID: fixture.documentID)
        try fixture.session.applyDocumentEdits([
            ProjectDocumentEdit(key: key, expectedBody: "BASE\n", body: "LOCAL_PENDING\n")
        ])
        XCTAssertEqual(fixture.session.savePhase, .dirty)

        // User immediately clicks "지금 동기화"
        await runtime.syncCloudKitNow(session: fixture.session)

        XCTAssertEqual(fixture.session.document(fixture.documentID)?.body, "LOCAL_PENDING\n")
        XCTAssertEqual(
            try String(contentsOf: managedDest.appendingPathComponent("1장.md"), encoding: .utf8),
            "LOCAL_PENDING\n"
        )
        let serverDocText = await server.documentText(for: fixture.documentID)
        XCTAssertEqual(serverDocText, "LOCAL_PENDING\n")
        runtime.detach()
    }

    func testP0_1b_SyncCloudKitProtectsConcurrentEditsTypedDuringInFlightSync() async throws {
        // Case A: Remote unchanged ("BASE") while user keeps typing during await fetchChanges
        do {
            let fixture = try await makeSessionFixture(body: "BASE\n")
            defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

            let server = ReviewMockCloudKitServer()
            let transport = ReviewSuspendableCloudKitTransport(server: server)
            let runtime = VaultWorkspaceRuntime(
                storageLocation: fixture.location,
                cloudKitTransportFactory: { transport }
            )
            let managedDest = fixture.location.vaultsDirectory.appendingPathComponent(
                "ManagedConcurrentA",
                isDirectory: true
            )
            _ = try await runtime.migrateActiveProjectToVaultV2(
                session: fixture.session,
                destinationURL: managedDest
            )
            try runtime.updateSyncPolicy(.managedCloudKit(), session: fixture.session)
            await runtime.syncCloudKitNow(session: fixture.session)

            await transport.pauseNextFetch()
            let syncTask = Task { @MainActor in
                await runtime.syncCloudKitNow(session: fixture.session)
            }
            await transport.waitUntilFetchPaused()

            // User continues typing while CloudKit network request is in flight!
            let key = ProjectDocumentKey(projectID: fixture.project.id, documentID: fixture.documentID)
            try fixture.session.applyDocumentEdits([
                ProjectDocumentEdit(key: key, expectedBody: "BASE\n", body: "TYPED_DURING_AWAIT\n")
            ])

            await transport.resumeFetch()
            await syncTask.value

            XCTAssertEqual(fixture.session.document(fixture.documentID)?.body, "TYPED_DURING_AWAIT\n")
            XCTAssertFalse(runtime.hasPendingConflicts)
            runtime.detach()
        }

        // Case B: Remote updated doc to "REMOTE_UPDATE" while user typed "TYPED_DURING_AWAIT" during await
        do {
            let fixture = try await makeSessionFixture(body: "BASE\n")
            defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

            let server = ReviewMockCloudKitServer()
            let transport = ReviewSuspendableCloudKitTransport(server: server)
            let runtime = VaultWorkspaceRuntime(
                storageLocation: fixture.location,
                cloudKitTransportFactory: { transport }
            )
            let managedDest = fixture.location.vaultsDirectory.appendingPathComponent(
                "ManagedConcurrentB",
                isDirectory: true
            )
            _ = try await runtime.migrateActiveProjectToVaultV2(
                session: fixture.session,
                destinationURL: managedDest
            )
            try runtime.updateSyncPolicy(.managedCloudKit(), session: fixture.session)
            await runtime.syncCloudKitNow(session: fixture.session)

            // Seed a remote update from Device B onto the mock CloudKit server
            let zoneName = "PurloryVault-\(fixture.project.id.rawValue.uuidString.lowercased())"
            let docRecordID = VaultCloudKitRecordID(
                zoneName: zoneName,
                recordName: "doc-\(fixture.documentID.rawValue.uuidString.lowercased())",
                recordType: .document
            )
            let remotePayload = Data("REMOTE_UPDATE\n".utf8)
            _ = await server.pushRemoteUpdateFromAnotherDevice(VaultCloudKitRecord(
                id: docRecordID,
                relativePath: "1장.md",
                documentID: fixture.documentID,
                title: "1장",
                documentKind: .manuscript,
                folderPath: "",
                payload: remotePayload,
                contentHash: ProjectDigest.hash(remotePayload),
                serverChangeTag: nil,
                originDeviceID: "mac-b"
            ))

            await transport.pauseNextFetch()
            let syncTask = Task { @MainActor in
                await runtime.syncCloudKitNow(session: fixture.session)
            }
            await transport.waitUntilFetchPaused()

            let key = ProjectDocumentKey(projectID: fixture.project.id, documentID: fixture.documentID)
            try fixture.session.applyDocumentEdits([
                ProjectDocumentEdit(key: key, expectedBody: "BASE\n", body: "TYPED_DURING_AWAIT\n")
            ])

            await transport.resumeFetch()
            await syncTask.value

            // In-flight typed prose MUST survive, and remote update MUST be surfaced as non-destructive conflict!
            XCTAssertEqual(fixture.session.document(fixture.documentID)?.body, "TYPED_DURING_AWAIT\n")
            XCTAssertTrue(runtime.hasPendingConflicts)
            XCTAssertTrue(
                runtime.externalChanges.pendingConflicts.contains { $0.externalDiskBody == "REMOTE_UPDATE\n" }
                    ||
                    (runtime.syncCoordinator?.cloudKitConflicts
                        .contains { $0.remoteText == "REMOTE_UPDATE\n" } ?? false)
            )
            runtime.detach()
        }
    }

    // MARK: - P0-2: Externally Created .md Files Must NEVER Be Implicitly Deleted on Rename/Save

    func testP0_2_ExternallyCreatedMarkdownFileSurvivesSubsequentMetadataSaveAndAppearsInSession() async throws {
        let fixture = try await makeSessionFixture(documentTitle: "OldTitle", body: "Initial scene\n")
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let externalDir = try makeTempDir("external-vault").appendingPathComponent("NovelFolder", isDirectory: true)
        let seedStore = VaultV2Store(vaultRoot: externalDir)
        _ = try await seedStore.save(fixture.project)

        let runtime = VaultWorkspaceRuntime(storageLocation: fixture.location)
        try await runtime.openVaultV2(at: externalDir, session: fixture.session)
        let store = try XCTUnwrap(runtime.activeVaultStore)
        let identity = try XCTUnwrap(fixture.session.runtimeIdentity)

        // 1. Add CreatedOutside.md externally on disk
        let outsideURL = externalDir.appendingPathComponent("CreatedOutside.md")
        let outsideBody = "외부 편집기에서 새로 만든 파일\n"
        try Data(outsideBody.utf8).write(to: outsideURL, options: .atomic)

        // 2. Reconcile external change & handle coordinator event
        let reconcile = try await store.reconcileExternalChanges(
            generation: identity.generation,
            editorBuffers: runtime.externalChanges.captureBufferStates(for: fixture.session)
        )
        XCTAssertTrue(reconcile.events.contains {
            if case .documentCreated(let created) = $0 {
                return created.relativePath == "CreatedOutside.md"
            }
            return false
        })
        for event in reconcile.events {
            runtime.externalChanges.handle(event, session: fixture.session)
        }

        // 3. Rename OldTitle -> NewTitle in Purlory and save
        let key = ProjectDocumentKey(projectID: fixture.project.id, documentID: fixture.documentID)
        fixture.session.renameDocument(key, to: "NewTitle")
        try await fixture.session.saveNow()
        await runtime.mirrorSavedProjectIfAttached(session: fixture.session)

        // CreatedOutside.md MUST still exist intact on disk AND be visible in session!
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: outsideURL.path),
            "Externally created .md file was deleted!"
        )
        XCTAssertEqual(try String(contentsOf: outsideURL, encoding: .utf8), outsideBody)
        XCTAssertTrue(
            fixture.session.activeProject?.documents
                .contains { $0.title == "CreatedOutside" && $0.body == outsideBody } ?? false,
            "Externally created .md file should be adopted into ProjectSession"
        )

        // 4. Even a stale direct VaultV2Store.save snapshot omitting CreatedOutside MUST NOT delete it!
        let createdDoc = try XCTUnwrap(fixture.session.activeProject?.documents.first { $0.title == "CreatedOutside" })
        let staleSnapshot = WritingProject(
            id: fixture.project.id,
            title: fixture.project.title,
            mode: fixture.project.mode,
            documents: [
                WritingDocument(
                    id: fixture.documentID,
                    title: "RenamedDirect",
                    body: "Initial scene\n",
                    kind: .manuscript
                )
            ]
        )
        let manifestAfterStaleSave = try await store.save(staleSnapshot)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: outsideURL.path),
            "Direct save(staleSnapshot) deleted unincluded .md!"
        )
        XCTAssertTrue(manifestAfterStaleSave.documents.contains { $0.id == createdDoc.id })
        runtime.detach()
    }

    // MARK: - P0-3: Optimistic Concurrency Blocks Unnotified External Overwrites on Autosave

    func testP0_3_AutosaveDetectsUnnotifiedExternalDiskEditViaOptimisticConcurrencyAndEmitsConflict() async throws {
        let fixture = try await makeSessionFixture(documentTitle: "Chapter1", body: "BASE\n")
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let externalDir = try makeTempDir("cas-vault").appendingPathComponent("CasNovel", isDirectory: true)
        _ = try await VaultV2Store(vaultRoot: externalDir).save(fixture.project)

        let runtime = VaultWorkspaceRuntime(storageLocation: fixture.location)
        try await runtime.openVaultV2(at: externalDir, session: fixture.session)

        // Edit locally in session
        let key = ProjectDocumentKey(projectID: fixture.project.id, documentID: fixture.documentID)
        try fixture.session.applyDocumentEdits([
            ProjectDocumentEdit(key: key, expectedBody: "BASE\n", body: "LOCAL\n")
        ])

        // External editor overwrites Chapter1.md BEFORE FSEvents / reconcile delivers any notification
        let chapterURL = externalDir.appendingPathComponent("Chapter1.md")
        try Data("EXTERNAL\n".utf8).write(to: chapterURL, options: .atomic)

        // Autosave / save fires now -> primary Vault v2 persistence refuses unnotified overwrite via CAS and raises
        // explicit conflict.
        do {
            try await fixture.session.saveNow()
            XCTFail("Expected VaultV2OptimisticConflictError when saving over unnotified external disk edit")
        } catch is VaultV2OptimisticConflictError {}
        await runtime.mirrorSavedProjectIfAttached(session: fixture.session)

        // External file MUST NOT be overwritten, local buffer preserved, explicit conflict raised!
        XCTAssertEqual(try String(contentsOf: chapterURL, encoding: .utf8), "EXTERNAL\n")
        XCTAssertEqual(fixture.session.document(fixture.documentID)?.body, "LOCAL\n")
        XCTAssertEqual(runtime.externalChanges.pendingConflicts.count, 1)
        let conflict = try XCTUnwrap(runtime.externalChanges.pendingConflicts.first)
        XCTAssertEqual(conflict.localUnsavedBody, "LOCAL\n")
        XCTAssertEqual(conflict.externalDiskBody, "EXTERNAL\n")
        runtime.detach()
    }

    // MARK: - P0-4: Public GitHub Repository Guard

    func testP0_4_PublicGitHubRepositoryRequiresExplicitConfirmationBeforeConnecting() async throws {
        let fixture = try await makeSessionFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let publicRepo = GitHubRepositorySummary(
            id: 901,
            name: "public-novel",
            fullName: "author/public-novel",
            cloneURL: "https://github.com/author/public-novel.git",
            defaultBranch: "main",
            isPrivate: false,
            canPush: true
        )
        let credStore = ReviewInMemoryCredentialStore()
        let defaults = fixture.defaults
        let oauthController = GitHubOAuthController(
            client: GitHubOAuthClient(transport: ReviewNoopHTTPTransport()),
            accountStore: ReviewInMemoryAccountStore(),
            defaults: defaults,
            bundle: Bundle(for: Self.self),
            environment: [:]
        )
        let backupController = ProjectRemoteBackupController(githubOAuth: oauthController)

        do {
            _ = try await backupController.connectWithGitHubOAuth(
                repository: publicRepo,
                branch: "main",
                accessToken: "gho_test_token",
                username: "author",
                autoBackupPolicy: .manual,
                session: fixture.session,
                verifyConnection: false,
                credentialStore: credStore
            )
            XCTFail("Expected connecting a public repository without explicit confirmation to throw")
        } catch let error as ProjectGitRemoteError {
            XCTAssertEqual(error, .publicRepositoryConfirmationRequired("author/public-novel"))
            XCTAssertNil(backupController.config)
        } catch {
            XCTFail("Expected ProjectGitRemoteError.publicRepositoryConfirmationRequired, got \(error)")
        }

        // Explicitly confirming public repository risk connects cleanly.
        let savedConfig = try await backupController.connectWithGitHubOAuth(
            repository: publicRepo,
            branch: "main",
            accessToken: "gho_test_token",
            username: "author",
            autoBackupPolicy: .manual,
            allowPublicRepository: true,
            session: fixture.session,
            verifyConnection: false,
            credentialStore: credStore
        )
        XCTAssertEqual(savedConfig.remoteURL, "https://github.com/author/public-novel.git")
        XCTAssertTrue(backupController.isConfigured)
    }

    // MARK: - P0-5: Watcher Startup Failure Must Surface Error Instead of try? Swallowing

    func testP0_5_WatcherStartupFailureSurfacesActionableErrorAndRetryState() async throws {
        let fixture = try await makeSessionFixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let workspace = try makeTempDir("watcher-fail")
        let outside = workspace.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)

        let externalDest = workspace.appendingPathComponent("WatcherFailExternalVault", isDirectory: true)
        let runtime = VaultWorkspaceRuntime(storageLocation: fixture.location)
        _ = try await runtime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: externalDest)
        XCTAssertEqual(runtime.ownership, .externalFolder)

        // Replace external vault root on disk with a symlink so VaultV2ExternalWatcher refuses to start
        let backupDir = workspace.appendingPathComponent("backup-vault", isDirectory: true)
        try FileManager.default.moveItem(at: externalDest, to: backupDir)
        try FileManager.default.createSymbolicLink(at: externalDest, withDestinationURL: outside)

        XCTAssertThrowsError(try runtime.updateSyncPolicy(.externalFolder(), session: fixture.session)) { error in
            guard case ProjectStoreError.unsafePath = error else {
                XCTFail("Expected ProjectStoreError.unsafePath from watcher startup, got \(error)")
                return
            }
        }
        XCTAssertNotNil(runtime.externalChanges.watcherErrorMessage)
        XCTAssertTrue(runtime.shouldShowConflictBanner)
        XCTAssertNotNil(runtime.lastErrorMessage)

        // Restore valid vault directory and retry watcher startup -> clears banner/error cleanly.
        try FileManager.default.removeItem(at: externalDest)
        try FileManager.default.moveItem(at: backupDir, to: externalDest)
        runtime.retryExternalWatcher(session: fixture.session)
        XCTAssertNil(runtime.externalChanges.watcherErrorMessage)
        XCTAssertFalse(runtime.shouldShowConflictBanner)
        runtime.detach()
    }

    // MARK: - Stage 4 (P0) Review Regressions (#372)

    func testStage4_1_RemoteDeletionDuringInFlightSyncPreservesLocalEditsAndEmitsDeletionConflict() async throws {
        let fixture = try await makeSessionFixture(body: "BASE\n")
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let server = ReviewMockCloudKitServer()
        let transport = ReviewSuspendableCloudKitTransport(server: server)
        let runtime = VaultWorkspaceRuntime(
            storageLocation: fixture.location,
            cloudKitTransportFactory: { transport }
        )
        let managedDest = fixture.location.vaultsDirectory.appendingPathComponent(
            "Stage4RemoteDelete",
            isDirectory: true
        )
        _ = try await runtime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: managedDest)
        try runtime.updateSyncPolicy(.managedCloudKit(), session: fixture.session)
        await runtime.syncCloudKitNow(session: fixture.session)

        // Another device permanently deletes the document on CloudKit.
        let zoneName = "PurloryVault-\(fixture.project.id.rawValue.uuidString.lowercased())"
        let docRecordID = VaultCloudKitRecordID(
            zoneName: zoneName,
            recordName: "doc-\(fixture.documentID.rawValue.uuidString.lowercased())",
            recordType: .document
        )
        await server.pushRemoteDeletionFromAnotherDevice(docRecordID)

        // Pause fetch in flight while the writer types new prose into the scene being deleted remotely.
        await transport.pauseNextFetch()
        let syncTask = Task { @MainActor in
            await runtime.syncCloudKitNow(session: fixture.session)
        }
        await transport.waitUntilFetchPaused()

        let key = ProjectDocumentKey(projectID: fixture.project.id, documentID: fixture.documentID)
        try fixture.session.applyDocumentEdits([
            ProjectDocumentEdit(key: key, expectedBody: "BASE\n", body: "TYPED_DURING_AWAIT\n")
        ])

        await transport.resumeFetch()
        await syncTask.value

        // Writer's new prose MUST NOT disappear silently and MUST raise an explicit deletion conflict.
        XCTAssertEqual(fixture.session.document(fixture.documentID)?.body, "TYPED_DURING_AWAIT\n")
        XCTAssertTrue(runtime.hasPendingConflicts)
        let conflict = try XCTUnwrap(runtime.externalChanges.pendingConflicts
            .first { $0.documentID == fixture.documentID })
        XCTAssertEqual(conflict.localUnsavedBody, "TYPED_DURING_AWAIT\n")
        XCTAssertEqual(conflict.externalDiskBody, "")
        XCTAssertTrue(conflict.isExternalDeletion)

        // Resolving with .keepLocal restores the deleted file back to disk cleanly.
        try await runtime.resolveExternalConflict(conflict.id, resolution: .keepLocal, session: fixture.session)
        XCTAssertFalse(runtime.hasPendingConflicts)
        XCTAssertEqual(
            try String(contentsOf: managedDest.appendingPathComponent("1장.md"), encoding: .utf8),
            "TYPED_DURING_AWAIT\n"
        )
        runtime.detach()
    }

    func testStage4_2_UnresolvedSyncConflictIsNeverOverwrittenBySubsequentSaveNowWhilePreservingSiblingSaves(
    ) async throws {
        let root = try makeTempDir("stage4-conflict-overwrite")
        let location = PurloryStorageLocation(rootDirectory: root)
        let store = ProjectStore(root: location.projectsDirectory)
        let suite = "purlory-stage4-2-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let session = ProjectSession(store: store, defaults: defaults, autosaveDelay: .seconds(3600))
        let doc1ID = WritingDocumentID()
        let doc2ID = WritingDocumentID()
        let project = WritingProject(
            id: WritingProjectID(),
            title: "충돌 보호 소설",
            mode: .fiction,
            documents: [
                WritingDocument(id: doc1ID, title: "1장", body: "BASE\n", kind: .manuscript),
                WritingDocument(id: doc2ID, title: "2장", body: "SIBLING_BASE\n", kind: .manuscript)
            ]
        )
        try await session.saveAndActivate(project)

        let server = ReviewMockCloudKitServer()
        let transport = ReviewSuspendableCloudKitTransport(server: server)
        let runtime = VaultWorkspaceRuntime(
            storageLocation: location,
            cloudKitTransportFactory: { transport }
        )
        let managedDest = location.vaultsDirectory.appendingPathComponent("Stage4ConflictVault", isDirectory: true)
        _ = try await runtime.migrateActiveProjectToVaultV2(session: session, destinationURL: managedDest)
        try runtime.updateSyncPolicy(.managedCloudKit(), session: session)
        await runtime.syncCloudKitNow(session: session)

        // Another device updates doc1 remotely.
        let zoneName = "PurloryVault-\(project.id.rawValue.uuidString.lowercased())"
        let remotePayload = Data("REMOTE_UPDATE\n".utf8)
        _ = await server.pushRemoteUpdateFromAnotherDevice(VaultCloudKitRecord(
            id: VaultCloudKitRecordID(
                zoneName: zoneName,
                recordName: "doc-\(doc1ID.rawValue.uuidString.lowercased())",
                recordType: .document
            ),
            relativePath: "1장.md",
            documentID: doc1ID,
            title: "1장",
            documentKind: .manuscript,
            folderPath: "",
            payload: remotePayload,
            contentHash: ProjectDigest.hash(remotePayload),
            serverChangeTag: nil,
            originDeviceID: "mac-b"
        ))

        await transport.pauseNextFetch()
        let syncTask = Task { @MainActor in
            await runtime.syncCloudKitNow(session: session)
        }
        await transport.waitUntilFetchPaused()

        let key1 = ProjectDocumentKey(projectID: project.id, documentID: doc1ID)
        try session.applyDocumentEdits([
            ProjectDocumentEdit(key: key1, expectedBody: "BASE\n", body: "TYPED_DURING_AWAIT\n")
        ])

        await transport.resumeFetch()
        await syncTask.value

        let chapter1URL = managedDest.appendingPathComponent("1장.md")
        let chapter2URL = managedDest.appendingPathComponent("2장.md")
        XCTAssertEqual(try String(contentsOf: chapter1URL, encoding: .utf8), "REMOTE_UPDATE\n")
        XCTAssertEqual(session.document(doc1ID)?.body, "TYPED_DURING_AWAIT\n")
        XCTAssertTrue(runtime.hasPendingConflicts)

        // Edit sibling doc2 and call saveNow() WITHOUT resolving doc1's conflict.
        let key2 = ProjectDocumentKey(projectID: project.id, documentID: doc2ID)
        try session.applyDocumentEdits([
            ProjectDocumentEdit(key: key2, expectedBody: "SIBLING_BASE\n", body: "SIBLING_EDITED\n")
        ])
        try await session.saveNow()

        // Remote doc1 on disk MUST NEVER be overwritten; local doc1 buffer stays intact; sibling doc2 saves cleanly.
        XCTAssertEqual(try String(contentsOf: chapter1URL, encoding: .utf8), "REMOTE_UPDATE\n")
        XCTAssertEqual(session.document(doc1ID)?.body, "TYPED_DURING_AWAIT\n")
        XCTAssertEqual(try String(contentsOf: chapter2URL, encoding: .utf8), "SIBLING_EDITED\n")
        XCTAssertEqual(runtime.externalChanges.pendingConflicts.count, 1)

        // Durable conflict sidecar preserves both sides across crash/restart.
        let durableConflictURL = managedDest.appendingPathComponent(".purlory/sync/external-conflicts.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: durableConflictURL.path))

        // Explicit resolution commits the writer's chosen version cleanly.
        let conflict = try XCTUnwrap(runtime.externalChanges.pendingConflicts.first)
        try await runtime.resolveExternalConflict(conflict.id, resolution: .keepLocal, session: session)
        XCTAssertEqual(try String(contentsOf: chapter1URL, encoding: .utf8), "TYPED_DURING_AWAIT\n")
        XCTAssertTrue(runtime.externalChanges.pendingConflicts.isEmpty)
        runtime.detach()
    }

    func testStage4_3_RemoteCloudKitUserDataAndAssetsSurviveSessionAdoptionAndSubsequentFullSave() async throws {
        let fixture = try await makeSessionFixture(body: "BASE\n")
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }

        let server = ReviewMockCloudKitServer()
        let transport = ReviewSuspendableCloudKitTransport(server: server)
        let runtime = VaultWorkspaceRuntime(
            storageLocation: fixture.location,
            cloudKitTransportFactory: { transport }
        )
        let managedDest = fixture.location.vaultsDirectory.appendingPathComponent(
            "Stage4UserDataVault",
            isDirectory: true
        )
        _ = try await runtime.migrateActiveProjectToVaultV2(session: fixture.session, destinationURL: managedDest)
        try runtime.updateSyncPolicy(.managedCloudKit(), session: fixture.session)
        await runtime.syncCloudKitNow(session: fixture.session)

        // Another device pushes a remote userData decision and a remote imported asset.
        let zoneName = "PurloryVault-\(fixture.project.id.rawValue.uuidString.lowercased())"
        let reviewData = Data("{\"decision\":\"keep\"}".utf8)
        let reviewKey = "review.json"
        let reviewHash = ProjectDigest.hash(reviewData)
        let reviewRelPath = try VaultV2Layout.userDataRelativePath(key: reviewKey, contentHash: reviewHash)
        _ = await server.pushRemoteUpdateFromAnotherDevice(VaultCloudKitRecord(
            id: VaultCloudKitRecordID(
                zoneName: zoneName,
                recordName: "userdata-\(ProjectDigest.hash(Data(reviewKey.utf8)).prefix(24))",
                recordType: .userData
            ),
            relativePath: reviewRelPath,
            userDataKey: reviewKey,
            payload: reviewData,
            contentHash: reviewHash,
            serverChangeTag: nil,
            originDeviceID: "mac-b"
        ))

        let assetBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let assetRef = "Assets/remote-map.png"
        let assetHash = ProjectDigest.hash(assetBytes)
        let assetRelPath = try VaultV2Layout.assetRelativePath(contentHash: assetHash)
        _ = await server.pushRemoteUpdateFromAnotherDevice(VaultCloudKitRecord(
            id: VaultCloudKitRecordID(
                zoneName: zoneName,
                recordName: "asset-\(ProjectDigest.hash(Data(assetRef.utf8)).prefix(24))",
                recordType: .asset
            ),
            relativePath: assetRelPath,
            assetReference: assetRef,
            payload: assetBytes,
            contentHash: assetHash,
            serverChangeTag: nil,
            originDeviceID: "mac-b"
        ))

        await runtime.syncCloudKitNow(session: fixture.session)

        XCTAssertEqual(fixture.session.activeProject?.userData[reviewKey], reviewData)
        XCTAssertEqual(fixture.session.assetCatalog?.data(for: assetRef), assetBytes)

        // Trigger a subsequent full save via title rename -> remote userData & asset MUST survive on disk!
        let key = ProjectDocumentKey(projectID: fixture.project.id, documentID: fixture.documentID)
        fixture.session.renameDocument(key, to: "1장 수정")
        try await fixture.session.saveNow()

        let vaultStore = try XCTUnwrap(runtime.activeVaultStore)
        let reloaded = try await vaultStore.loadStrict()
        XCTAssertEqual(reloaded.userData[reviewKey], reviewData)
        let diskAsset = try await vaultStore.assetData(reference: assetRef)
        XCTAssertEqual(diskAsset, assetBytes)

        // Concurrent 3-way userData merge during await: remote key + local key both survive!
        let remote2Data = Data("{\"from\":\"remote2\"}".utf8)
        let remote2Key = "remote2.json"
        let remote2Hash = ProjectDigest.hash(remote2Data)
        _ = await server.pushRemoteUpdateFromAnotherDevice(VaultCloudKitRecord(
            id: VaultCloudKitRecordID(
                zoneName: zoneName,
                recordName: "userdata-\(ProjectDigest.hash(Data(remote2Key.utf8)).prefix(24))",
                recordType: .userData
            ),
            relativePath: try VaultV2Layout.userDataRelativePath(key: remote2Key, contentHash: remote2Hash),
            userDataKey: remote2Key,
            payload: remote2Data,
            contentHash: remote2Hash,
            serverChangeTag: nil,
            originDeviceID: "mac-b"
        ))

        await transport.pauseNextFetch()
        let mergeTask = Task { @MainActor in
            await runtime.syncCloudKitNow(session: fixture.session)
        }
        await transport.waitUntilFetchPaused()

        let localData = Data("{\"from\":\"local\"}".utf8)
        try fixture.session.updateProjectUserData(["local.json": localData], projectID: fixture.project.id)

        await transport.resumeFetch()
        await mergeTask.value
        try await fixture.session.saveNow()

        let mergedReloaded = try await vaultStore.loadStrict()
        XCTAssertEqual(mergedReloaded.userData[reviewKey], reviewData)
        XCTAssertEqual(mergedReloaded.userData[remote2Key], remote2Data)
        XCTAssertEqual(mergedReloaded.userData["local.json"], localData)
        runtime.detach()
    }

    func testStage4_4_VaultV2StoreSaveFailsSafelyWhenExternalMarkdownSubdirectoryIsUnreadable() async throws {
        let vaultRoot = try makeTempDir("stage4-unreadable-scan").appendingPathComponent(
            "ProtectedVault",
            isDirectory: true
        )
        let store = VaultV2Store(vaultRoot: vaultRoot)
        let doc = WritingDocument(id: WritingDocumentID(), title: "1장", body: "본문\n", kind: .manuscript)
        var project = WritingProject(id: WritingProjectID(), title: "스캔 보호", mode: .fiction, documents: [doc])
        _ = try await store.save(project)

        let externalSubdir = vaultRoot.appendingPathComponent("ExternalNotes", isDirectory: true)
        try FileManager.default.createDirectory(at: externalSubdir, withIntermediateDirectories: true)
        try Data("외부 파일\n".utf8).write(to: externalSubdir.appendingPathComponent("Secret.md"), options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: externalSubdir.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: externalSubdir.path)
        }

        project.documents[0].title = "1장 이름변경"
        do {
            _ = try await store.save(project)
            XCTFail("Expected VaultV2Store.save to propagate unreadable external directory scan error")
        } catch {
            // Expected: save must abort safely rather than silently dropping external path collision protection.
        }
    }
}

// MARK: - Isolated Offline Mocks

private actor ReviewMockCloudKitServer {
    private var records: [String: VaultCloudKitRecord] = [:]
    private var seq = 0
    private var log: [(Int, String)] = []
    private var deletionLog: [(Int, VaultCloudKitRecordID)] = []

    func pushRemoteUpdateFromAnotherDevice(_ record: VaultCloudKitRecord) -> VaultCloudKitRecord {
        seq += 1
        var updated = record
        updated.serverChangeTag = "remote-seq-\(seq)"
        records[record.id.recordName] = updated
        log.append((seq, record.id.recordName))
        return updated
    }

    func pushRemoteDeletionFromAnotherDevice(_ id: VaultCloudKitRecordID) {
        seq += 1
        records.removeValue(forKey: id.recordName)
        deletionLog.append((seq, id))
    }

    func documentText(for documentID: WritingDocumentID) -> String? {
        let key = "doc-\(documentID.rawValue.uuidString.lowercased())"
        return records[key].flatMap { String(bytes: $0.payload, encoding: .utf8) }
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
                record.serverChangeTag = "seq-\(seq)"
                records[name] = record
                log.append((seq, name))
                saved.append(record)
            case .delete(let id):
                seq += 1
                records.removeValue(forKey: id.recordName)
                log.append((seq, id.recordName))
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
        let changed = Set(log.filter { $0.0 > since }.map(\.1))
        let fetched = changed.sorted().compactMap { records[$0] }
        let deleted = deletionLog.filter { $0.0 > since && records[$0.1.recordName] == nil }.map(\.1)
        return VaultCloudKitFetchChangesResult(
            fetchedRecords: fetched,
            deletedRecordIDs: deleted,
            updatedStateData: Data("tok-\(seq)".utf8)
        )
    }
}

private struct ReviewMockCloudKitTransport: VaultCloudKitSyncTransport {
    let server: ReviewMockCloudKitServer

    func sendChanges(_ changes: [VaultCloudKitPendingChange],
                     stateData: Data?) async throws -> VaultCloudKitSendBatchResult {
        await server.sendChanges(changes)
    }

    func fetchChanges(stateData: Data?) async throws -> VaultCloudKitFetchChangesResult {
        await server.fetchChanges(stateData: stateData)
    }
}

private actor ReviewSuspendableCloudKitTransport: VaultCloudKitSyncTransport {
    private let server: ReviewMockCloudKitServer
    private var shouldPauseNextFetch = false
    private var fetchPausedWaiters: [CheckedContinuation<Void, Never>] = []
    private var resumeFetchContinuation: CheckedContinuation<Void, Never>?

    init(server: ReviewMockCloudKitServer) {
        self.server = server
    }

    func pauseNextFetch() {
        shouldPauseNextFetch = true
    }

    func waitUntilFetchPaused() async {
        if resumeFetchContinuation != nil { return }
        await withCheckedContinuation { continuation in
            fetchPausedWaiters.append(continuation)
        }
    }

    func resumeFetch() {
        resumeFetchContinuation?.resume()
        resumeFetchContinuation = nil
    }

    func sendChanges(_ changes: [VaultCloudKitPendingChange],
                     stateData: Data?) async throws -> VaultCloudKitSendBatchResult {
        await server.sendChanges(changes)
    }

    func fetchChanges(stateData: Data?) async throws -> VaultCloudKitFetchChangesResult {
        if shouldPauseNextFetch {
            shouldPauseNextFetch = false
            await withCheckedContinuation { continuation in
                resumeFetchContinuation = continuation
                for waiter in fetchPausedWaiters {
                    waiter.resume()
                }
                fetchPausedWaiters.removeAll()
            }
        }
        return await server.fetchChanges(stateData: stateData)
    }
}

private struct ReviewNoopHTTPTransport: ProjectGitHTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        (Data(), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

private actor ReviewInMemoryCredentialStore: ProjectGitCredentialStore {
    private var storage: [WritingProjectID: ProjectGitRemoteCredentials] = [:]
    func loadCredentials(for projectID: WritingProjectID) async throws
        -> ProjectGitRemoteCredentials? {
        storage[projectID]
    }

    func saveCredentials(_ credentials: ProjectGitRemoteCredentials, for projectID: WritingProjectID) async throws {
        storage[projectID] = credentials
    }

    func deleteCredentials(for projectID: WritingProjectID) async throws {
        storage[projectID] = nil
    }
}

private actor ReviewInMemoryAccountStore: GitHubAccountStore {
    var stored: GitHubAccountSession?
    func loadAccount() async throws -> GitHubAccountSession? {
        stored
    }

    func saveAccount(_ session: GitHubAccountSession) async throws {
        stored = session
    }

    func deleteAccount() async throws {
        stored = nil
    }
}
