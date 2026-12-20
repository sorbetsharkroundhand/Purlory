import Foundation
@testable import PurloryCore
@testable import PurloryFoundation
@testable import PurloryStorage
@testable import PurloryWorkspaceUI
import XCTest

final class VaultSyncSeparationTests: XCTestCase {
    // MARK: - Deterministic In-Memory CloudKit Server & Transport

    private actor MockCloudKitServer {
        struct StoredEntry {
            var record: VaultCloudKitRecord
            var version: Int
        }

        private var records: [String: StoredEntry] = [:]
        private var deletedRecordIDs: [String: VaultCloudKitRecordID] = [:]
        private var changeLog: [(seq: Int, recordName: String)] = []
        private var sequenceNumber = 0
        var isOffline = false

        func setOffline(_ offline: Bool) {
            isOffline = offline
        }

        func sendChanges(
            _ changes: [VaultCloudKitPendingChange],
            stateData: Data?
        ) throws -> VaultCloudKitSendBatchResult {
            if isOffline {
                throw VaultSyncPolicyError.transportError("Simulated offline network")
            }

            var saved: [VaultCloudKitRecord] = []
            var deleted: [VaultCloudKitRecordID] = []
            var conflicts: [VaultCloudKitServerConflict] = []

            for change in changes {
                switch change.kind {
                case .save(let incoming):
                    let key = incoming.id.recordName
                    if let existing = records[key] {
                        let expectedTag = incoming.serverChangeTag
                        let serverTag = existing.record.serverChangeTag
                        if expectedTag != serverTag, existing.record.contentHash != incoming.contentHash {
                            conflicts.append(VaultCloudKitServerConflict(
                                localRecord: incoming,
                                serverRecord: existing.record,
                                ancestorContentHash: change.baseContentHash
                            ))
                            continue
                        }
                    }
                    sequenceNumber += 1
                    let nextVersion = (records[key]?.version ?? 0) + 1
                    var accepted = incoming
                    accepted.serverChangeTag = "etag-v\(nextVersion)-seq\(sequenceNumber)"
                    records[key] = StoredEntry(record: accepted, version: nextVersion)
                    deletedRecordIDs.removeValue(forKey: key)
                    changeLog.append((sequenceNumber, key))
                    saved.append(accepted)

                case .delete(let recordID):
                    sequenceNumber += 1
                    records.removeValue(forKey: recordID.recordName)
                    deletedRecordIDs[recordID.recordName] = recordID
                    changeLog.append((sequenceNumber, recordID.recordName))
                    deleted.append(recordID)
                }
            }

            let nextToken = Data("token-\(sequenceNumber)".utf8)
            return VaultCloudKitSendBatchResult(
                savedRecords: saved,
                deletedRecordIDs: deleted,
                conflicts: conflicts,
                failedRetryable: [],
                updatedStateData: nextToken
            )
        }

        func fetchChanges(stateData: Data?) throws -> VaultCloudKitFetchChangesResult {
            if isOffline {
                throw VaultSyncPolicyError.transportError("Simulated offline network")
            }
            let sinceSeq: Int = if let stateData,
                                   let text = String(bytes: stateData, encoding: .utf8),
                                   text.hasPrefix("token-"),
                                   let parsed = Int(text.dropFirst("token-".count)) {
                parsed
            } else {
                0
            }

            var changedNames = Set<String>()
            for entry in changeLog where entry.seq > sinceSeq {
                changedNames.insert(entry.recordName)
            }

            var fetched: [VaultCloudKitRecord] = []
            var deleted: [VaultCloudKitRecordID] = []
            for name in changedNames.sorted() {
                if let entry = records[name] {
                    fetched.append(entry.record)
                } else if let del = deletedRecordIDs[name] {
                    deleted.append(del)
                }
            }

            return VaultCloudKitFetchChangesResult(
                fetchedRecords: fetched,
                deletedRecordIDs: deleted,
                updatedStateData: Data("token-\(sequenceNumber)".utf8)
            )
        }

        func allStoredRecordPaths() -> [String] {
            records.values.map(\.record.relativePath).sorted()
        }
    }

    private final class MockCloudKitTransport: VaultCloudKitSyncTransport, @unchecked Sendable {
        let server: MockCloudKitServer
        private let lock = NSLock()
        private(set) var sendCallCount = 0
        private(set) var fetchCallCount = 0

        init(server: MockCloudKitServer) {
            self.server = server
        }

        func sendChanges(
            _ changes: [VaultCloudKitPendingChange],
            stateData: Data?
        ) async throws -> VaultCloudKitSendBatchResult {
            lock.withLock { sendCallCount += 1 }
            return try await server.sendChanges(changes, stateData: stateData)
        }

        func fetchChanges(stateData: Data?) async throws -> VaultCloudKitFetchChangesResult {
            lock.withLock { fetchCallCount += 1 }
            return try await server.fetchChanges(stateData: stateData)
        }
    }

    // MARK: - 1. Vault v2 Git v2 Snapshot, Diff, Restore & Derived Cache Exclusion

    func testVaultV2GitSnapshotDiffRestoreStrictlyExcludesDerivedCaches() async throws {
        let root = try makeTemporaryDirectory(prefix: "purlory-vault-git-")
        defer { try? FileManager.default.removeItem(at: root) }

        let store = VaultV2Store(vaultRoot: root)
        let doc1 = WritingDocument(
            id: WritingDocumentID(),
            title: "Chapter 1",
            body: "# Chapter 1\n\nOriginal opening.\n",
            kind: .manuscript
        )
        let note = WritingDocument(id: WritingDocumentID(), title: "Setting", body: "- Rainy harbor\n", kind: .note)
        let project = WritingProject(
            id: WritingProjectID(),
            title: "Git Separation Novel",
            mode: .fiction,
            documents: [doc1, note],
            userData: ["canon.json": Data("{\"city\":\"Busan\"}".utf8)]
        )
        try await store.save(
            project,
            folderPaths: [doc1.id: "Act 1"],
            importedAssets: ["images/harbor.png": Data([0x01, 0x02, 0x03])]
        )

        // Populate derived caches & lock/sync artifacts that MUST NEVER enter Git history
        let dbURL = try await store.knowledgeDatabaseURL()
        try Data("SQLITE-BYTES".utf8).write(to: dbURL)
        try Data("WAL-BYTES".utf8).write(to: root.appendingPathComponent(".purlory/knowledge.sqlite3-wal"))
        try Data("SHM-BYTES".utf8).write(to: root.appendingPathComponent(".purlory/knowledge.sqlite3-shm"))
        try await store.writeIntelligence(Data("{\"derived\":1}".utf8), documentID: doc1.id)
        let syncDir = root.appendingPathComponent(".purlory/sync", isDirectory: true)
        try FileManager.default.createDirectory(at: syncDir, withIntermediateDirectories: true)
        try Data("{\"token\":1}".utf8).write(to: syncDir.appendingPathComponent("cloudkit-state.json"))

        // Snapshot 1
        let snap1 = try await store.createVaultGitSnapshot(branch: "main", message: "Initial draft")
        XCTAssertTrue(snap1.includedPaths.contains("Act 1/Chapter 1.md"))
        XCTAssertTrue(snap1.includedPaths.contains("Notes/Setting.md"))
        XCTAssertTrue(snap1.includedPaths.contains(".purlory/project.json"))
        XCTAssertTrue(snap1.includedPaths.contains(where: { $0.hasPrefix(".purlory/user-data/") }))
        XCTAssertTrue(snap1.includedPaths.contains(where: { $0.hasPrefix(".purlory/assets/") }))
        XCTAssertFalse(snap1.includedPaths.contains(where: { $0.contains("knowledge.sqlite3") }))
        XCTAssertFalse(snap1.includedPaths.contains(where: { $0.hasPrefix(".purlory/cache/") }))
        XCTAssertFalse(snap1.includedPaths.contains(".purlory/.vault.lock"))
        XCTAssertFalse(snap1.includedPaths.contains(where: { $0.hasPrefix(".purlory/sync/") }))
        XCTAssertFalse(snap1.includedPaths.contains(where: { $0.hasPrefix(".git/") }))

        // Mutate manuscript + add Chapter 2 + mutate derived cache
        _ = try await store.updateDocument(id: doc1.id, body: "# Chapter 1\n\nRevised dramatic opening.\n")
        let doc2 = WritingDocument(
            id: WritingDocumentID(),
            title: "Chapter 2",
            body: "# Chapter 2\n\nNew chapter.\n",
            kind: .manuscript
        )
        _ = try await store.createDocument(doc2, inFolder: "Act 1")
        try await store.writeIntelligence(Data("{\"derived\":2}".utf8), documentID: doc1.id)

        // Snapshot 2
        let snap2 = try await store.createVaultGitSnapshot(branch: "main", message: "Added Chapter 2")
        XCTAssertEqual(snap2.commit.parentSHAs, [snap1.commit.sha])

        // History walk
        let history = try await store.listVaultGitSnapshots(branch: "main")
        XCTAssertEqual(history.map(\.sha), [snap2.commit.sha, snap1.commit.sha])

        // Diff v1 -> v2
        let diff = try await store.diffVaultGitSnapshots(from: snap1.commit.sha, to: snap2.commit.sha)
        XCTAssertTrue(diff.addedPaths.contains("Act 1/Chapter 2.md"))
        let ch1Change = try XCTUnwrap(diff.modifiedFiles.first(where: { $0.relativePath == "Act 1/Chapter 1.md" }))
        XCTAssertEqual(ch1Change.beforeText, "# Chapter 1\n\nOriginal opening.\n")
        XCTAssertEqual(ch1Change.afterText, "# Chapter 1\n\nRevised dramatic opening.\n")

        // Restore v1 (creating a safety snapshot of v2 first, without deleting derived cache files)
        let restoreResult = try await store.restoreVaultGitSnapshot(
            commitSHA: snap1.commit.sha,
            createSafetySnapshotFirst: true,
            branch: "main"
        )
        XCTAssertNotNil(restoreResult.safetySnapshot)
        XCTAssertEqual(restoreResult.restoredCommitSHA, snap1.commit.sha)

        let restoredProject = try await store.loadStrict()
        XCTAssertEqual(restoredProject.documents.count, 2)
        XCTAssertEqual(
            restoredProject.documents.first(where: { $0.id == doc1.id })?.body,
            "# Chapter 1\n\nOriginal opening.\n"
        )
        // Derived cache remains untouched (not wiped by Git restore)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dbURL.path))

        // Real git fsck verification
        _ = try runGit(["--git-dir", root.appendingPathComponent(".git").path, "fsck", "--full"])
    }

    // MARK: - 2. Sync Policy Mutual Exclusion & Local-Only Zero-Network Invariant

    func testSyncPolicyEnforcesMutualExclusionAndLocalOnlyMakesZeroNetworkCalls() async throws {
        // Mutual exclusion validation
        XCTAssertThrowsError(
            try VaultSyncPolicy(ownership: .externalFolder, mode: .managedCloudKit).validate()
        ) { error in
            XCTAssertEqual(error as? VaultSyncPolicyError, .cloudKitForbiddenForExternalFolder)
        }
        XCTAssertThrowsError(
            try VaultSyncPolicy(ownership: .purloryManaged, mode: .externalFolder).validate()
        ) { error in
            XCTAssertEqual(error as? VaultSyncPolicyError, .externalFolderModeRequiresExternalVault)
        }
        XCTAssertNoThrow(try VaultSyncPolicy.localOnly(ownership: .purloryManaged).validate())
        XCTAssertNoThrow(try VaultSyncPolicy.localOnly(ownership: .externalFolder).validate())
        XCTAssertNoThrow(try VaultSyncPolicy.managedCloudKit().validate())
        XCTAssertNoThrow(try VaultSyncPolicy.externalFolder().validate())

        let root = try makeTemporaryDirectory(prefix: "purlory-local-only-")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = VaultV2Store(vaultRoot: root)
        let doc = WritingDocument(
            id: WritingDocumentID(),
            title: "Offline Draft",
            body: "100% local prose.\n",
            kind: .manuscript
        )
        try await store.save(WritingProject(
            id: WritingProjectID(),
            title: "Offline Book",
            mode: .fiction,
            documents: [doc]
        ))

        final class Counter: @unchecked Sendable {
            let lock = NSLock()
            var factoryCalls = 0
        }
        let counter = Counter()
        let server = MockCloudKitServer()

        // Local-only mode: zero transport instantiation, zero network calls, local Git snapshots still work!
        let localEngine = VaultCloudKitSyncEngine(
            store: store,
            policy: .localOnly(ownership: .purloryManaged),
            deviceID: "mac-local",
            transportFactory: {
                counter.lock.withLock { counter.factoryCalls += 1 }
                return MockCloudKitTransport(server: server)
            }
        )
        let localOutcome = try await localEngine.syncNow()
        XCTAssertEqual(localOutcome, .disabledLocalOnly)
        XCTAssertEqual(counter.lock.withLock { counter.factoryCalls }, 0)

        let localSnap = try await store.createVaultGitSnapshot(message: "Offline snapshot")
        XCTAssertEqual(localSnap.commit.sha.count, 40)

        // External-folder vault MUST refuse CloudKit sync completely with zero transport instantiation!
        let externalEngine = VaultCloudKitSyncEngine(
            store: store,
            policy: .externalFolder(),
            deviceID: "mac-external",
            transportFactory: {
                counter.lock.withLock { counter.factoryCalls += 1 }
                return MockCloudKitTransport(server: server)
            }
        )
        do {
            _ = try await externalEngine.syncNow()
            XCTFail("Expected cloudKitForbiddenForExternalFolder")
        } catch let error as VaultSyncPolicyError {
            XCTAssertEqual(error, .cloudKitForbiddenForExternalFolder)
        }
        XCTAssertEqual(counter.lock.withLock { counter.factoryCalls }, 0)
    }

    // MARK: - 3. CloudKit Payload Exclusion Guard

    func testCloudKitSyncStrictlyExcludesGitInternalsDerivedCachesAndLockFiles() async throws {
        let forbiddenPaths = [
            ".git/HEAD",
            ".git/objects/ab/cdef1234",
            ".purlory/knowledge.sqlite3",
            ".purlory/knowledge.sqlite3-wal",
            ".purlory/knowledge.sqlite3-shm",
            ".purlory/knowledge.sqlite3-journal",
            ".purlory/cache/doc-1.knowledge.json",
            ".purlory/.vault.lock",
            ".purlory/sync/cloudkit-state.json"
        ]
        for path in forbiddenPaths {
            XCTAssertTrue(
                VaultSyncExclusionRules.isExcludedFromCloudKit(path),
                "Expected CloudKit exclusion for \(path)"
            )
            XCTAssertTrue(VaultSyncExclusionRules.isExcludedFromGit(path), "Expected Git exclusion for \(path)")
            XCTAssertThrowsError(try VaultSyncExclusionRules.validateCloudKitSyncPath(path)) { error in
                XCTAssertEqual(error as? VaultSyncPolicyError, .excludedSyncPath(path))
            }
        }

        let root = try makeTemporaryDirectory(prefix: "purlory-ck-filter-")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = VaultV2Store(vaultRoot: root)
        let doc = WritingDocument(
            id: WritingDocumentID(),
            title: "Prologue",
            body: "Durable prose.\n",
            kind: .manuscript
        )
        let project = WritingProject(
            id: WritingProjectID(),
            title: "Filtered Sync",
            mode: .fiction,
            documents: [doc],
            userData: ["decisions.json": Data("{\"keep\":true}".utf8)]
        )
        try await store.save(project, importedAssets: ["images/sigil.png": Data([0xAA, 0xBB])])

        // Create Git repository + derived caches inside the same managed vault
        _ = try await store.createVaultGitSnapshot(message: "Local git commit")
        let dbURL = try await store.knowledgeDatabaseURL()
        try Data("SQLITE".utf8).write(to: dbURL)
        try await store.writeIntelligence(Data("{\"derived\":true}".utf8), documentID: doc.id)

        let server = MockCloudKitServer()
        let engine = VaultCloudKitSyncEngine(
            store: store,
            policy: .managedCloudKit(),
            deviceID: "mac-a",
            transportFactory: { MockCloudKitTransport(server: server) }
        )

        let outcome = try await engine.syncNow()
        guard case .synced(let summary) = outcome else {
            return XCTFail("Expected synced outcome, got \(outcome)")
        }
        XCTAssertGreaterThanOrEqual(summary.pushedRecordCount, 3)

        let syncedPaths = await server.allStoredRecordPaths()
        XCTAssertTrue(syncedPaths.contains("Prologue.md"))
        XCTAssertTrue(syncedPaths.contains(".purlory/project.json"))
        XCTAssertTrue(syncedPaths.contains(where: { $0.hasPrefix(".purlory/user-data/") }))
        XCTAssertTrue(syncedPaths.contains(where: { $0.hasPrefix(".purlory/assets/") }))
        XCTAssertFalse(syncedPaths.contains(where: { $0.hasPrefix(".git/") }))
        XCTAssertFalse(syncedPaths.contains(where: { $0.contains("knowledge.sqlite3") }))
        XCTAssertFalse(syncedPaths.contains(where: { $0.hasPrefix(".purlory/cache/") }))
        XCTAssertFalse(syncedPaths.contains(".purlory/.vault.lock"))
        XCTAssertFalse(syncedPaths.contains(where: { $0.hasPrefix(".purlory/sync/") }))
    }

    // MARK: - 4. Offline Queue Durability, Reconnect Flush & State Serialization Round-Trip

    func testOfflineEditsQueueDurablyAndFlushOnReconnectAcrossEngineRestart() async throws {
        let rootA = try makeTemporaryDirectory(prefix: "purlory-ck-devA-")
        let rootB = try makeTemporaryDirectory(prefix: "purlory-ck-devB-")
        defer {
            try? FileManager.default.removeItem(at: rootA)
            try? FileManager.default.removeItem(at: rootB)
        }

        let storeA = VaultV2Store(vaultRoot: rootA)
        let projectID = WritingProjectID()
        let docID = WritingDocumentID()
        let doc = WritingDocument(
            id: docID,
            title: "Chapter 1",
            body: "Written while offline on Mac A.\n",
            kind: .manuscript
        )
        try await storeA.save(WritingProject(
            id: projectID,
            title: "Multi-Device Book",
            mode: .fiction,
            documents: [doc]
        ))

        let server = MockCloudKitServer()
        await server.setOffline(true)

        let engineA1 = VaultCloudKitSyncEngine(
            store: storeA,
            policy: .managedCloudKit(),
            deviceID: "mac-a",
            transportFactory: { MockCloudKitTransport(server: server) }
        )

        // Offline sync queues local changes durably and surfaces retryable failure without dropping queue.
        do {
            _ = try await engineA1.syncNow()
            XCTFail("Expected offline transport error")
        } catch let error as VaultSyncPolicyError {
            guard case .transportError = error else {
                return XCTFail("Expected transportError, got \(error)")
            }
        }
        let queuedCountBeforeRestart = await engineA1.pendingChangeCount()
        XCTAssertGreaterThan(queuedCountBeforeRestart, 0)

        // Simulate app restart & reconnect with a brand-new engine instance reading persisted state.
        await server.setOffline(false)
        let engineA2 = VaultCloudKitSyncEngine(
            store: storeA,
            policy: .managedCloudKit(),
            deviceID: "mac-a",
            transportFactory: { MockCloudKitTransport(server: server) }
        )
        let reloadedPending = await engineA2.pendingChangeCount()
        XCTAssertEqual(reloadedPending, queuedCountBeforeRestart)

        let reconnectOutcome = try await engineA2.syncNow()
        guard case .synced(let pushSummary) = reconnectOutcome else {
            return XCTFail("Expected synced after reconnect, got \(reconnectOutcome)")
        }
        XCTAssertGreaterThan(pushSummary.pushedRecordCount, 0)
        let remainingPending = await engineA2.pendingChangeCount()
        XCTAssertEqual(remainingPending, 0)

        let serializedState = try await engineA2.persistedState()
        XCTAssertFalse(serializedState.engineStateData.isEmpty)
        XCTAssertNotNil(serializedState.lastSyncDate)

        // Device B initializes with the same project shell and pulls Device A's prose cleanly.
        let storeB = VaultV2Store(vaultRoot: rootB)
        try await storeB.save(WritingProject(id: projectID, title: "Multi-Device Book", mode: .fiction, documents: []))
        let engineB = VaultCloudKitSyncEngine(
            store: storeB,
            policy: .managedCloudKit(),
            deviceID: "mac-b",
            transportFactory: { MockCloudKitTransport(server: server) }
        )

        let pullOutcome = try await engineB.syncNow()
        guard case .synced(let pullSummary) = pullOutcome else {
            return XCTFail("Expected synced on Device B, got \(pullOutcome)")
        }
        XCTAssertGreaterThan(pullSummary.fetchedRecordCount, 0)

        let loadedB = try await storeB.loadStrict()
        XCTAssertEqual(loadedB.documents.first(where: { $0.id == docID })?.body, "Written while offline on Mac A.\n")
    }

    // MARK: - 5. Concurrent Multi-Device Conflict Detection & Non-Destructive Resolution

    func testMultiDeviceConcurrentConflictsResolveWithoutDataLossForAllStrategies() async throws {
        // Test all three explicit conflict resolution strategies: .keepLocal, .acceptRemote, .saveBothAsCopy
        for strategy in [
            VaultCloudKitConflictResolution.keepLocal,
            VaultCloudKitConflictResolution.acceptRemote,
            VaultCloudKitConflictResolution.saveBothAsCopy(copyTitle: "Chapter 1 (Mac B 사본)")
        ] {
            let rootA = try makeTemporaryDirectory(prefix: "purlory-ck-conflictA-")
            let rootB = try makeTemporaryDirectory(prefix: "purlory-ck-conflictB-")
            defer {
                try? FileManager.default.removeItem(at: rootA)
                try? FileManager.default.removeItem(at: rootB)
            }

            let projectID = WritingProjectID()
            let docID = WritingDocumentID()
            let baseBody = "Shared base paragraph.\n"
            let initialProject = WritingProject(
                id: projectID,
                title: "Conflict Novel",
                mode: .fiction,
                documents: [WritingDocument(id: docID, title: "Chapter 1", body: baseBody, kind: .manuscript)]
            )

            let storeA = VaultV2Store(vaultRoot: rootA)
            let storeB = VaultV2Store(vaultRoot: rootB)
            try await storeA.save(initialProject)
            try await storeB.save(initialProject)

            let server = MockCloudKitServer()
            let engineA = VaultCloudKitSyncEngine(
                store: storeA,
                policy: .managedCloudKit(),
                deviceID: "mac-a",
                transportFactory: { MockCloudKitTransport(server: server) }
            )
            let engineB = VaultCloudKitSyncEngine(
                store: storeB,
                policy: .managedCloudKit(),
                deviceID: "mac-b",
                transportFactory: { MockCloudKitTransport(server: server) }
            )

            // Establish common synced baseline on both devices
            _ = try await engineA.syncNow()
            _ = try await engineB.syncNow()

            // Divergent offline edits on both devices
            let bodyA = "Device A edited this scene carefully.\n"
            let bodyB = "Device B wrote an alternate twist.\n"
            _ = try await storeA.updateDocument(id: docID, body: bodyA)
            _ = try await storeB.updateDocument(id: docID, body: bodyB)

            // Device B pushes first
            let syncB = try await engineB.syncNow()
            guard case .synced = syncB else {
                return XCTFail("Expected Device B push to succeed")
            }

            // Device A syncs next -> conflict detected non-destructively!
            let syncA = try await engineA.syncNow()
            guard case .syncedWithConflicts(let summary) = syncA else {
                return XCTFail("Expected syncedWithConflicts on Device A, got \(syncA)")
            }
            XCTAssertEqual(summary.conflictCount, 1)

            let conflicts = await engineA.unresolvedConflicts()
            XCTAssertEqual(conflicts.count, 1)
            let conflict = try XCTUnwrap(conflicts.first)
            XCTAssertEqual(conflict.documentID, docID)
            XCTAssertEqual(conflict.localText, bodyA)
            XCTAssertEqual(conflict.remoteText, bodyB)

            // Local file MUST still hold Device A's prose until user explicitly resolves.
            let beforeResolve = try await storeA.load()
            XCTAssertEqual(beforeResolve.documents.first(where: { $0.id == docID })?.body, bodyA)

            // Resolve using the strategy under test
            try await engineA.resolveConflict(id: conflict.id, resolution: strategy)
            let remainingConflicts = await engineA.unresolvedConflicts()
            XCTAssertTrue(remainingConflicts.isEmpty)

            let afterResolve = try await storeA.loadStrict()
            switch strategy {
            case .keepLocal:
                XCTAssertEqual(afterResolve.documents.first(where: { $0.id == docID })?.body, bodyA)
                // Follow-up sync pushes local choice cleanly without conflict
                let followUp = try await engineA.syncNow()
                guard case .synced = followUp else {
                    return XCTFail("Expected clean follow-up sync after keepLocal, got \(followUp)")
                }

            case .acceptRemote:
                XCTAssertEqual(afterResolve.documents.first(where: { $0.id == docID })?.body, bodyB)

            case .saveBothAsCopy(let copyTitle):
                XCTAssertEqual(afterResolve.documents.count, 2)
                XCTAssertEqual(afterResolve.documents.first(where: { $0.id == docID })?.body, bodyA)
                let copyDoc = try XCTUnwrap(afterResolve.documents.first(where: { $0.id != docID }))
                XCTAssertEqual(copyDoc.title, copyTitle)
                XCTAssertEqual(copyDoc.body, bodyB)
            }
        }
    }

    // MARK: - 6. VaultSyncCoordinator Policy Separation & Conflict Boundaries

    @MainActor
    func testVaultSyncCoordinatorSeparatesCloudKitAndExternalFolderModes() async throws {
        let root = try makeTemporaryDirectory(prefix: "purlory-sync-coord-")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = VaultV2Store(vaultRoot: root)
        let project = WritingProject(
            id: WritingProjectID(),
            title: "Coordinator Test",
            mode: .fiction,
            documents: [WritingDocument(id: WritingDocumentID(), title: "Scene 1", body: "Hello\n", kind: .manuscript)]
        )
        try await store.save(project)

        let server = MockCloudKitServer()
        let coordinator = VaultSyncCoordinator(
            store: store,
            policy: .localOnly(ownership: .purloryManaged),
            cloudKitTransportFactory: { MockCloudKitTransport(server: server) }
        )

        XCTAssertEqual(coordinator.policy.mode, .localOnly)
        XCTAssertEqual(coordinator.cloudKitStatus, .disabled)

        // Switching a Purlory-managed vault to .managedCloudKit succeeds and syncs cleanly.
        try coordinator.updatePolicy(.managedCloudKit())
        await coordinator.syncCloudKitNow()
        XCTAssertEqual(coordinator.cloudKitStatus, .idle)
        XCTAssertNil(coordinator.lastErrorMessage)

        // An external-folder coordinator MUST reject switching to .managedCloudKit.
        let externalCoord = VaultSyncCoordinator(
            store: store,
            policy: .externalFolder(),
            cloudKitTransportFactory: { MockCloudKitTransport(server: server) }
        )
        XCTAssertThrowsError(try externalCoord.updatePolicy(
            VaultSyncPolicy(ownership: .externalFolder, mode: .managedCloudKit)
        )) { error in
            XCTAssertEqual(error as? VaultSyncPolicyError, .cloudKitForbiddenForExternalFolder)
        }
    }

    // MARK: - 7. Audit Regression: First-Sync (baseHash == nil) & Unresolved Conflict Protection (P1)

    func testInitialSyncDualDeviceCollisionWithNoBaseHashPreservesLocalAsConflictWithoutOverwrite() async throws {
        let rootA = try makeTemporaryDirectory(prefix: "purlory-ck-initA-")
        let rootB = try makeTemporaryDirectory(prefix: "purlory-ck-initB-")
        defer {
            try? FileManager.default.removeItem(at: rootA)
            try? FileManager.default.removeItem(at: rootB)
        }

        let projectID = WritingProjectID()
        let docID = WritingDocumentID()
        let bodyA = "Device A initial independent draft.\n"
        let bodyB = "Device B initial independent draft.\n"

        let storeA = VaultV2Store(vaultRoot: rootA)
        let storeB = VaultV2Store(vaultRoot: rootB)
        try await storeA.save(WritingProject(
            id: projectID,
            title: "Book Title A",
            mode: .fiction,
            documents: [WritingDocument(id: docID, title: "Chapter 1", body: bodyA, kind: .manuscript)],
            userData: ["canon.json": Data("{\"v\":\"A\"}".utf8)]
        ))
        try await storeB.save(WritingProject(
            id: projectID,
            title: "Book Title B",
            mode: .fiction,
            documents: [WritingDocument(id: docID, title: "Chapter 1", body: bodyB, kind: .manuscript)],
            userData: ["canon.json": Data("{\"v\":\"B\"}".utf8)]
        ))

        let server = MockCloudKitServer()
        let engineA = VaultCloudKitSyncEngine(
            store: storeA,
            policy: .managedCloudKit(),
            deviceID: "mac-a",
            transportFactory: { MockCloudKitTransport(server: server) }
        )
        let engineB = VaultCloudKitSyncEngine(
            store: storeB,
            policy: .managedCloudKit(),
            deviceID: "mac-b",
            transportFactory: { MockCloudKitTransport(server: server) }
        )

        // Device A syncs first, populating server with A's records.
        let outcomeA = try await engineA.syncNow()
        guard case .synced = outcomeA else {
            return XCTFail("Expected Device A initial sync to succeed, got \(outcomeA)")
        }

        // Device B syncs for the VERY FIRST TIME (baseHash == nil for every record).
        // Step 4 receives send conflicts AND Step 5 fetches Device A's records.
        // Local bytes on Device B MUST NEVER be silently overwritten!
        let outcomeB = try await engineB.syncNow()
        guard case .syncedWithConflicts(let summaryB) = outcomeB else {
            return XCTFail("Expected syncedWithConflicts on Device B first sync, got \(outcomeB)")
        }
        XCTAssertGreaterThanOrEqual(summaryB.conflictCount, 1)

        let projectBAfterSync = try await storeB.load()
        XCTAssertEqual(projectBAfterSync.documents.first(where: { $0.id == docID })?.body, bodyB)
        XCTAssertEqual(projectBAfterSync.userData["canon.json"], Data("{\"v\":\"B\"}".utf8))

        let conflictsB = await engineB.unresolvedConflicts()
        let docConflict = try XCTUnwrap(conflictsB.first(where: { $0.documentID == docID }))
        XCTAssertNil(docConflict.baseContentHash)
        XCTAssertEqual(docConflict.localText, bodyB)
        XCTAssertEqual(docConflict.remoteText, bodyA)
        XCTAssertFalse(docConflict.isRemoteDeletion)

        // A second sync while conflict remains unresolved MUST STILL preserve Device B's local bytes.
        let secondOutcomeB = try await engineB.syncNow()
        guard case .syncedWithConflicts = secondOutcomeB else {
            return XCTFail("Expected unresolved conflict to remain until resolved, got \(secondOutcomeB)")
        }
        let projectBAfterSecondSync = try await storeB.load()
        XCTAssertEqual(projectBAfterSecondSync.documents.first(where: { $0.id == docID })?.body, bodyB)
    }

    // MARK: - 8. Audit Regression: Remote Deletion Conflict Semantics (P2)

    func testRemoteDeletionConflictResolutionDeletesOnAcceptRemoteAndSkipsEmptyCopyOnSaveBoth() async throws {
        // Backward-compatible decoding: legacy conflict JSON without `isRemoteDeletion` defaults to false.
        let legacyRecordID = VaultCloudKitRecordID(zoneName: "Z", recordName: "doc-1", recordType: .document)
        let legacyConflict = VaultCloudKitConflict(
            recordID: legacyRecordID,
            relativePath: "Ch1.md",
            title: "Ch1",
            localData: Data("local".utf8),
            remoteData: Data("remote".utf8),
            localContentHash: ProjectDigest.hash(Data("local".utf8)),
            remoteContentHash: ProjectDigest.hash(Data("remote".utf8)),
            remoteDeviceID: "mac-b"
        )
        let encodedFull = try JSONEncoder().encode(legacyConflict)
        var jsonObject = try XCTUnwrap(try JSONSerialization.jsonObject(with: encodedFull) as? [String: Any])
        jsonObject.removeValue(forKey: "isRemoteDeletion")
        let strippedJSON = try JSONSerialization.data(withJSONObject: jsonObject)
        let decodedLegacy = try JSONDecoder().decode(VaultCloudKitConflict.self, from: strippedJSON)
        XCTAssertFalse(decodedLegacy.isRemoteDeletion)

        for resolution in [
            VaultCloudKitConflictResolution.acceptRemote,
            VaultCloudKitConflictResolution.saveBothAsCopy(copyTitle: "Should Not Be Created")
        ] {
            let rootA = try makeTemporaryDirectory(prefix: "purlory-ck-delA-")
            let rootB = try makeTemporaryDirectory(prefix: "purlory-ck-delB-")
            defer {
                try? FileManager.default.removeItem(at: rootA)
                try? FileManager.default.removeItem(at: rootB)
            }

            let projectID = WritingProjectID()
            let docID = WritingDocumentID()
            let keepDocID = WritingDocumentID()
            let initial = WritingProject(
                id: projectID,
                title: "Deletion Conflict Book",
                mode: .fiction,
                documents: [
                    WritingDocument(id: docID, title: "Ephemeral Scene", body: "Base text.\n", kind: .manuscript),
                    WritingDocument(id: keepDocID, title: "Main Chapter", body: "Always stays.\n", kind: .manuscript)
                ]
            )

            let storeA = VaultV2Store(vaultRoot: rootA)
            let storeB = VaultV2Store(vaultRoot: rootB)
            try await storeA.save(initial)
            try await storeB.save(initial)

            let server = MockCloudKitServer()
            let engineA = VaultCloudKitSyncEngine(
                store: storeA,
                policy: .managedCloudKit(),
                deviceID: "mac-a",
                transportFactory: { MockCloudKitTransport(server: server) }
            )
            let engineB = VaultCloudKitSyncEngine(
                store: storeB,
                policy: .managedCloudKit(),
                deviceID: "mac-b",
                transportFactory: { MockCloudKitTransport(server: server) }
            )

            // Sync baseline on both devices
            _ = try await engineA.syncNow()
            _ = try await engineB.syncNow()

            // Device B deletes `docID` and syncs deletion to server; Device A edits `docID` offline
            try await storeB.deleteDocument(id: docID, moveToTrash: false)
            _ = try await engineB.syncNow()

            let localEditedBody = "Device A saved important prose before seeing remote delete.\n"
            _ = try await storeA.updateDocument(id: docID, body: localEditedBody)

            // Device A pulls deletion -> remote deletion conflict!
            // Note: simulate fetch-only or stale-push conflict by keeping docID unpushed via offline edit on A
            // Wait: in MockCloudKitServer, Device A pushing a record whose server entry was deleted would recreate it
            // unless we test fetch-side deletion detection directly (server deleted record while A had local edit).
            let fetchOnlyTransport = FetchOnlyDeletionTransport(
                deletedRecordID: VaultCloudKitRecordID(
                    zoneName: "PurloryVault-\(projectID.rawValue.uuidString.lowercased())",
                    recordName: "doc-\(docID.rawValue.uuidString.lowercased())",
                    recordType: .document
                )
            )
            let engineADelete = VaultCloudKitSyncEngine(
                store: storeA,
                policy: .managedCloudKit(),
                deviceID: "mac-a",
                transportFactory: { fetchOnlyTransport }
            )

            let outcome = try await engineADelete.syncNow()
            guard case .syncedWithConflicts = outcome else {
                return XCTFail("Expected syncedWithConflicts on remote deletion vs local edit, got \(outcome)")
            }

            let conflicts = await engineADelete.unresolvedConflicts()
            let conflict = try XCTUnwrap(conflicts.first(where: { $0.documentID == docID }))
            XCTAssertTrue(conflict.isRemoteDeletion)
            XCTAssertEqual(conflict.localText, localEditedBody)

            try await engineADelete.resolveConflict(id: conflict.id, resolution: resolution)
            let afterConflicts = await engineADelete.unresolvedConflicts()
            XCTAssertTrue(afterConflicts.isEmpty)

            let loaded = try await storeA.loadStrict()
            switch resolution {
            case .acceptRemote:
                // Document MUST be deleted, NOT rewritten as an empty `.md` file!
                XCTAssertNil(loaded.documents.first(where: { $0.id == docID }))
                XCTAssertEqual(loaded.documents.count, 1)

            case .saveBothAsCopy:
                // Local document MUST be preserved intact, and NO empty conflict copy document may be created!
                XCTAssertEqual(loaded.documents.count, 2)
                XCTAssertEqual(loaded.documents.first(where: { $0.id == docID })?.body, localEditedBody)

            case .keepLocal:
                break
            }
        }
    }

    private final class FetchOnlyDeletionTransport: VaultCloudKitSyncTransport, @unchecked Sendable {
        let deletedRecordID: VaultCloudKitRecordID

        init(deletedRecordID: VaultCloudKitRecordID) {
            self.deletedRecordID = deletedRecordID
        }

        func sendChanges(
            _ changes: [VaultCloudKitPendingChange],
            stateData: Data?
        ) async throws -> VaultCloudKitSendBatchResult {
            // Simulate retryable defer so local edit remains unpushed while fetch delivers remote deletion.
            VaultCloudKitSendBatchResult(
                savedRecords: [],
                deletedRecordIDs: [],
                conflicts: [],
                failedRetryable: changes,
                updatedStateData: stateData ?? Data("tok-1".utf8)
            )
        }

        func fetchChanges(stateData: Data?) async throws -> VaultCloudKitFetchChangesResult {
            VaultCloudKitFetchChangesResult(
                fetchedRecords: [],
                deletedRecordIDs: [deletedRecordID],
                updatedStateData: Data("tok-2".utf8)
            )
        }
    }

    // MARK: - 9. Audit Regression: External Conflict Removal by ID After Await (P3)

    @MainActor
    func testExternalConflictResolutionRelocatesByIDAfterAwait() async throws {
        let root = try makeTemporaryDirectory(prefix: "purlory-ext-conflict-id-")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = VaultV2Store(vaultRoot: root)
        let doc1 = WritingDocument(id: WritingDocumentID(), title: "First", body: "Base 1\n", kind: .manuscript)
        let doc2 = WritingDocument(id: WritingDocumentID(), title: "Second", body: "Base 2\n", kind: .manuscript)
        let project = WritingProject(
            id: WritingProjectID(),
            title: "Ext Conflict",
            mode: .fiction,
            documents: [doc1, doc2]
        )
        try await store.save(project)

        let coordinator = VaultSyncCoordinator(store: store, policy: .externalFolder())
        let c1 = VaultV2Conflict(
            projectID: project.id,
            generation: 1,
            documentID: doc1.id,
            relativePath: "First.md",
            localUnsavedBody: "Local 1\n",
            externalDiskBody: "Ext 1\n",
            baseContentHash: ProjectDigest.hash(Data("Base 1\n".utf8)),
            externalContentHash: ProjectDigest.hash(Data("Ext 1\n".utf8))
        )
        let c2 = VaultV2Conflict(
            projectID: project.id,
            generation: 1,
            documentID: doc2.id,
            relativePath: "Second.md",
            localUnsavedBody: "Local 2\n",
            externalDiskBody: "Ext 2\n",
            baseContentHash: ProjectDigest.hash(Data("Base 2\n".utf8)),
            externalContentHash: ProjectDigest.hash(Data("Ext 2\n".utf8))
        )
        coordinator.seedExternalConflictsForTesting([c1, c2])

        // Concurrently resolve both conflicts; pre-await index for c2 (index 1) would go out-of-bounds
        // once c1 finishes first if resolveExternalConflict used a stale index.
        async let r1: Void = coordinator.resolveExternalConflict(id: c1.id, resolution: .keepLocal)
        async let r2: Void = coordinator.resolveExternalConflict(id: c2.id, resolution: .keepLocal)
        _ = try await (r1, r2)

        XCTAssertTrue(coordinator.externalConflicts.isEmpty)
        let loaded = try await store.loadStrict()
        XCTAssertEqual(loaded.documents.first(where: { $0.id == doc1.id })?.body, "Local 1\n")
        XCTAssertEqual(loaded.documents.first(where: { $0.id == doc2.id })?.body, "Local 2\n")
    }

    // MARK: - Helpers

    private func makeTemporaryDirectory(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @discardableResult
    private func runGit(_ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        try process.run()
        process.waitUntilExit()
        let stdout = String(bytes: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let stderr = String(bytes: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "GitCLI", code: Int(process.terminationStatus),
                          userInfo: [
                              NSLocalizedDescriptionKey: "git \(arguments.joined(separator: " ")) failed: \(stderr)"
                          ])
        }
        return stdout
    }
}
