@testable import PurloryCore
@testable import PurloryFoundation
@testable import PurloryStorage
import PurloryStorageTestSupport
@testable import PurloryWorkspaceUI
import XCTest

final class VaultV2StorageTests: XCTestCase {
    // MARK: - 1. Vault v2 CRUD, Folder Hierarchy & Pure CommonMark Round-Trip

    func testVaultV2CRUDAndPureCommonMarkRoundTrip() async throws {
        let root = try makeTemporaryDirectory(prefix: "purlory-vault-crud-")
        defer { try? FileManager.default.removeItem(at: root) }

        let store = VaultV2Store(vaultRoot: root)
        let doc1 = WritingDocument(
            id: WritingDocumentID(),
            title: "Chapter 1: Rain",
            body: "# Chapter 1\r\n\r\n**한글** \u{1100}\u{1161}\u{11BC} 👩🏽‍💻\n\n![cover](images/cover.png)\n\n$$\nE = mc^2\n$$\n",
            kind: .manuscript
        )
        let doc2 = WritingDocument(
            id: WritingDocumentID(),
            title: "Chapter 1: Rain", // Intentional duplicate title for collision disambiguation
            body: "Second scene with identical title.\n",
            kind: .manuscript
        )
        let note = WritingDocument(
            id: WritingDocumentID(),
            title: "Character Sheet",
            body: "- Lead character notes\n",
            kind: .note
        )
        let reference = WritingDocument(
            id: WritingDocumentID(),
            title: "Timeline",
            body: "1999 -> 2026\n",
            kind: .reference
        )
        let trashed = WritingDocument(
            id: WritingDocumentID(),
            title: "Cut Scene",
            body: "Deleted draft preserved in trash.\n",
            kind: .manuscript
        )

        var project = WritingProject(
            id: WritingProjectID(),
            title: "Rain Novel",
            mode: .fiction,
            documents: [doc1, doc2, note, reference, trashed],
            trashedDocumentIDs: [trashed.id],
            userData: ["writer-decision.json": Data("{\"canon\":true}".utf8)]
        )

        let manifest = try await store.save(
            project,
            folderPaths: [
                doc1.id: "Part 1",
                doc2.id: "Part 1"
            ],
            importedAssets: ["images/cover.png": Data([0x89, 0x50, 0x4E, 0x47])]
        )

        let entry1 = try XCTUnwrap(manifest.documents.first { $0.id == doc1.id })
        let entry2 = try XCTUnwrap(manifest.documents.first { $0.id == doc2.id })
        let noteEntry = try XCTUnwrap(manifest.documents.first { $0.id == note.id })
        let refEntry = try XCTUnwrap(manifest.documents.first { $0.id == reference.id })
        let trashEntry = try XCTUnwrap(manifest.documents.first { $0.id == trashed.id })

        XCTAssertEqual(entry1.relativePath, "Part 1/Chapter 1- Rain.md")
        XCTAssertEqual(entry2.relativePath, "Part 1/Chapter 1- Rain (2).md")
        XCTAssertEqual(noteEntry.relativePath, "Notes/Character Sheet.md")
        XCTAssertEqual(refEntry.relativePath, "References/Timeline.md")
        XCTAssertTrue(trashEntry.relativePath.hasPrefix(".purlory/trash/"))

        // Pure CommonMark invariant: bytes on disk match body byte-for-byte with zero injected frontmatter
        let diskBytes1 = try Data(contentsOf: root.appendingPathComponent(entry1.relativePath))
        XCTAssertEqual(diskBytes1, Data(doc1.body.utf8))
        XCTAssertFalse(try XCTUnwrap(String(bytes: diskBytes1, encoding: .utf8)).contains(doc1.id.rawValue.uuidString))

        // Sidecar manifest exists under .purlory/
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent(".purlory/project.json").path))

        // Round-trip load
        let loaded = try await store.loadStrict()
        XCTAssertEqual(loaded, project)
        let coverAsset = try await store.assetData(reference: "images/cover.png")
        XCTAssertEqual(coverAsset, Data([0x89, 0x50, 0x4E, 0x47]))

        // Create, Update, Move, Delete CRUD operations
        let createdDoc = WritingDocument(
            id: WritingDocumentID(),
            title: "Epilogue",
            body: "The end.\n",
            kind: .manuscript
        )
        let createdEntry = try await store.createDocument(createdDoc, inFolder: "Part 2")
        XCTAssertEqual(createdEntry.relativePath, "Part 2/Epilogue.md")
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Part 2/Epilogue.md")), Data("The end.\n".utf8))

        let updatedEntry = try await store.updateDocument(
            id: createdDoc.id,
            title: "Final Epilogue",
            body: "Revised ending.\n",
            folderPath: "Part 2"
        )
        XCTAssertEqual(updatedEntry.relativePath, "Part 2/Final Epilogue.md")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Part 2/Epilogue.md").path))
        XCTAssertEqual(
            try Data(contentsOf: root.appendingPathComponent("Part 2/Final Epilogue.md")),
            Data("Revised ending.\n".utf8)
        )

        let movedEntry = try await store.moveDocument(id: createdDoc.id, toFolder: "Part 3/Closing", newTitle: nil)
        XCTAssertEqual(movedEntry.id, createdDoc.id)
        XCTAssertEqual(movedEntry.relativePath, "Part 3/Closing/Final Epilogue.md")
        XCTAssertFalse(FileManager.default
            .fileExists(atPath: root.appendingPathComponent("Part 2/Final Epilogue.md").path))

        try await store.deleteDocument(id: createdDoc.id, moveToTrash: false)
        XCTAssertFalse(FileManager.default
            .fileExists(atPath: root.appendingPathComponent("Part 3/Closing/Final Epilogue.md").path))
        let afterDelete = try await store.loadStrict()
        XCTAssertEqual(afterDelete.documents.map(\.id), project.documents.map(\.id))

        // Case-insensitive collision handling
        let docLower = WritingDocument(
            id: WritingDocumentID(),
            title: "chapter 1: rain",
            body: "Lowercase collision",
            kind: .manuscript
        )
        project.documents.append(docLower)
        let updatedManifest = try await store.save(
            project,
            folderPaths: [doc1.id: "Part 1", doc2.id: "Part 1", docLower.id: "Part 1"]
        )
        let lowerEntry = try XCTUnwrap(updatedManifest.documents.first { $0.id == docLower.id })
        XCTAssertEqual(lowerEntry.relativePath.lowercased(), "part 1/chapter 1- rain (3).md")
    }

    // MARK: - 2. External Rename / Move Identity Preservation

    func testExternalRenameAndMovePreservesPersistentDocumentIDDistinctFromContentHash() async throws {
        let root = try makeTemporaryDirectory(prefix: "purlory-vault-rename-")
        defer { try? FileManager.default.removeItem(at: root) }

        let store = VaultV2Store(vaultRoot: root)
        let docID = WritingDocumentID()
        let originalBody = "Opening paragraph with unique prose.\n"
        let project = WritingProject(
            id: WritingProjectID(),
            title: "Identity Novel",
            mode: .fiction,
            documents: [WritingDocument(id: docID, title: "Scene One", body: originalBody, kind: .manuscript)]
        )
        let initialManifest = try await store.save(project)
        let initialEntry = try XCTUnwrap(initialManifest.documents.first)
        let initialHash = initialEntry.contentHash

        // Externally move & rename in filesystem (preserves inode on APFS/macOS)
        let act2 = root.appendingPathComponent("Act 2", isDirectory: true)
        try FileManager.default.createDirectory(at: act2, withIntermediateDirectories: true)
        let oldURL = root.appendingPathComponent(initialEntry.relativePath)
        let newURL = act2.appendingPathComponent("Scene One Rewritten.md")
        try FileManager.default.moveItem(at: oldURL, to: newURL)

        // Also modify content after rename to prove persistent ID stays distinct from contentHash
        let editedBody = "Opening paragraph edited externally after move.\n"
        try Data(editedBody.utf8).write(to: newURL) // in-place write keeps same inode

        let result = try await store.reconcileExternalChanges(
            generation: 1,
            editorBuffers: [docID: .clean(knownContentHash: initialHash)]
        )

        XCTAssertEqual(result.project.documents.count, 1)
        let reconciledDoc = try XCTUnwrap(result.project.documents.first)
        XCTAssertEqual(reconciledDoc.id, docID)
        XCTAssertEqual(reconciledDoc.body, editedBody)
        XCTAssertEqual(reconciledDoc.title, "Scene One Rewritten")

        let reconciledEntry = try XCTUnwrap(result.manifest.documents.first)
        XCTAssertEqual(reconciledEntry.id, docID)
        XCTAssertEqual(reconciledEntry.relativePath, "Act 2/Scene One Rewritten.md")
        XCTAssertNotEqual(reconciledEntry.contentHash, initialHash)
        XCTAssertNotEqual(reconciledEntry.contentHash, docID.rawValue.uuidString)
        XCTAssertTrue(result.events.contains { event in
            if case .documentMoved(let moved) = event {
                return moved.documentID == docID
                    && moved.oldRelativePath == "Scene One.md"
                    && moved.newRelativePath == "Act 2/Scene One Rewritten.md"
            }
            return false
        })

        // Also test atomic rewrite + move (new inode, same content hash fallback)
        let fallbackURL = root.appendingPathComponent("Act 3/Copied Move.md")
        try FileManager.default.createDirectory(
            at: fallbackURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(editedBody.utf8).write(to: fallbackURL, options: .atomic)
        try FileManager.default.removeItem(at: newURL)

        let secondResult = try await store.reconcileExternalChanges(
            generation: 2,
            editorBuffers: [docID: .clean(knownContentHash: reconciledEntry.contentHash)]
        )
        XCTAssertEqual(secondResult.project.documents.count, 1)
        XCTAssertEqual(secondResult.project.documents[0].id, docID)
        XCTAssertEqual(secondResult.manifest.documents[0].relativePath, "Act 3/Copied Move.md")
    }

    // MARK: - 3. FSEvents External Edit Detection, Self-Write Suppression & Conflict Protocol

    func testFSEventsWatcherSuppressesSelfWritesAndReloadsCleanExternalEdits() async throws {
        let root = try makeTemporaryDirectory(prefix: "purlory-vault-fs-clean-")
        defer { try? FileManager.default.removeItem(at: root) }

        let store = VaultV2Store(vaultRoot: root)
        let docID = WritingDocumentID()
        let project = WritingProject(
            id: WritingProjectID(),
            title: "Watcher Test",
            mode: .general,
            documents: [WritingDocument(id: docID, title: "Draft", body: "Initial text\n", kind: .manuscript)]
        )
        let manifest = try await store.save(project)
        let initialHash = try XCTUnwrap(manifest.documents.first?.contentHash)

        let bufferBox = LockedBufferState([docID: .clean(knownContentHash: initialHash)])
        let watcher = try VaultV2ExternalWatcher(
            store: store,
            projectID: project.id,
            generation: 7,
            debounceInterval: .milliseconds(40),
            bufferStatesProvider: { bufferBox.snapshot() }
        )
        defer { watcher.stop() }
        try watcher.start()

        // Wait briefly for FSEvents stream startup
        try await Task.sleep(for: .milliseconds(120))

        // 1. Purlory's own save must be suppressed (no spurious external reload)
        let selfUpdated = try await store.updateDocument(id: docID, body: "Purlory internal save\n")
        bufferBox.set(docID, .clean(knownContentHash: selfUpdated.contentHash))

        let spurious = await collectEvents(from: watcher.events, timeout: .milliseconds(350), maxCount: 1)
        XCTAssertTrue(spurious.isEmpty, "Self-write should be suppressed, but got: \(spurious)")

        // 2. External edit on disk while buffer is clean -> emits .autoReload
        let docURL = root.appendingPathComponent("Draft.md")
        try Data("Edited in external editor\n".utf8).write(to: docURL, options: .atomic)

        let reloadEvents = await collectEvents(from: watcher.events, timeout: .seconds(3), maxCount: 1)
        guard let first = reloadEvents.first, case .autoReload(let payload) = first else {
            XCTFail("Expected .autoReload event, got: \(reloadEvents)")
            return
        }
        XCTAssertEqual(payload.projectID, project.id)
        XCTAssertEqual(payload.generation, 7)
        XCTAssertEqual(payload.documentID, docID)
        XCTAssertEqual(payload.body, "Edited in external editor\n")
    }

    func testFSEventsWatcherEmitsNonDestructiveConflictWhenEditorBufferIsDirty() async throws {
        let root = try makeTemporaryDirectory(prefix: "purlory-vault-fs-dirty-")
        defer { try? FileManager.default.removeItem(at: root) }

        let store = VaultV2Store(vaultRoot: root)
        let docID = WritingDocumentID()
        let project = WritingProject(
            id: WritingProjectID(),
            title: "Conflict Test",
            mode: .general,
            documents: [WritingDocument(id: docID, title: "Chapter", body: "Base version\n", kind: .manuscript)]
        )
        let manifest = try await store.save(project)
        let baseHash = try XCTUnwrap(manifest.documents.first?.contentHash)

        let unsavedLocal = "Unsaved writer edits in editor buffer\n"
        let bufferBox = LockedBufferState([
            docID: .dirty(unsavedBody: unsavedLocal, baseContentHash: baseHash)
        ])
        let watcher = try VaultV2ExternalWatcher(
            store: store,
            projectID: project.id,
            generation: 3,
            debounceInterval: .milliseconds(40),
            bufferStatesProvider: { bufferBox.snapshot() }
        )
        defer { watcher.stop() }
        try watcher.start()
        try await Task.sleep(for: .milliseconds(120))

        // External modification arrives while editor has unsaved edits
        let externalDiskText = "External Obsidian modification\n"
        let docURL = root.appendingPathComponent("Chapter.md")
        try Data(externalDiskText.utf8).write(to: docURL, options: .atomic)

        let events = await collectEvents(from: watcher.events, timeout: .seconds(3), maxCount: 1)
        guard let first = events.first, case .conflict(let conflict) = first else {
            XCTFail("Expected .conflict event, got: \(events)")
            return
        }
        XCTAssertEqual(conflict.projectID, project.id)
        XCTAssertEqual(conflict.generation, 3)
        XCTAssertEqual(conflict.documentID, docID)
        XCTAssertEqual(conflict.localUnsavedBody, unsavedLocal)
        XCTAssertEqual(conflict.externalDiskBody, externalDiskText)

        // Verify disk file was NOT overwritten by conflict detection
        XCTAssertEqual(try String(contentsOf: docURL, encoding: .utf8), externalDiskText)
    }

    func testFSEventsWatcherDetectsExternalCreateDeleteAndSymlinkViolation() async throws {
        let root = try makeTemporaryDirectory(prefix: "purlory-vault-fs-create-")
        let outside = try makeTemporaryDirectory(prefix: "purlory-vault-outside-")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }

        let store = VaultV2Store(vaultRoot: root)
        let docID = WritingDocumentID()
        let project = WritingProject(
            id: WritingProjectID(),
            title: "Lifecycle Test",
            mode: .general,
            documents: [WritingDocument(id: docID, title: "Existing", body: "Keep me\n", kind: .manuscript)]
        )
        let manifest = try await store.save(project)
        let existingHash = try XCTUnwrap(manifest.documents.first?.contentHash)

        let bufferBox = LockedBufferState([docID: .clean(knownContentHash: existingHash)])
        let watcher = try VaultV2ExternalWatcher(
            store: store,
            projectID: project.id,
            generation: 1,
            debounceInterval: .milliseconds(40),
            bufferStatesProvider: { bufferBox.snapshot() }
        )
        defer { watcher.stop() }
        try watcher.start()
        try await Task.sleep(for: .milliseconds(120))

        // External file creation
        let newFile = root.appendingPathComponent("Added Externally.md")
        try Data("# Brand New\n".utf8).write(to: newFile, options: .atomic)

        let createEvents = await collectEvents(from: watcher.events, timeout: .seconds(3), maxCount: 1)
        guard let createdEvent = createEvents.first, case .documentCreated(let created) = createdEvent else {
            XCTFail("Expected .documentCreated, got: \(createEvents)")
            return
        }
        XCTAssertEqual(created.relativePath, "Added Externally.md")
        XCTAssertEqual(created.body, "# Brand New\n")
        bufferBox.set(created.documentID, .clean(knownContentHash: created.contentHash))

        // External file deletion
        try FileManager.default.removeItem(at: newFile)
        let deleteEvents = await collectEvents(from: watcher.events, timeout: .seconds(3), maxCount: 1)
        guard let deletedEvent = deleteEvents.first, case .documentDeleted(let deleted) = deletedEvent else {
            XCTFail("Expected .documentDeleted, got: \(deleteEvents)")
            return
        }
        XCTAssertEqual(deleted.documentID, created.documentID)
        XCTAssertEqual(deleted.relativePath, "Added Externally.md")

        // External rename via FSEvents preserves persistent WritingDocumentID
        let oldExistingURL = root.appendingPathComponent("Existing.md")
        let renamedURL = root.appendingPathComponent("Renamed Externally.md")
        try FileManager.default.moveItem(at: oldExistingURL, to: renamedURL)
        let moveEvents = await collectEvents(from: watcher.events, timeout: .seconds(3), maxCount: 1)
        guard let movedEvent = moveEvents.first, case .documentMoved(let moved) = movedEvent else {
            XCTFail("Expected .documentMoved, got: \(moveEvents)")
            return
        }
        XCTAssertEqual(moved.documentID, docID)
        XCTAssertEqual(moved.oldRelativePath, "Existing.md")
        XCTAssertEqual(moved.newRelativePath, "Renamed Externally.md")

        // External symlink escape dropped inside vault
        let secret = outside.appendingPathComponent("secret.md")
        try Data("TOP SECRET".utf8).write(to: secret)
        let escapeLink = root.appendingPathComponent("escape.md")
        try FileManager.default.createSymbolicLink(at: escapeLink, withDestinationURL: secret)

        let secEvents = await collectEvents(from: watcher.events, timeout: .seconds(3), maxCount: 1)
        guard let secEvent = secEvents.first, case .securityViolation(let path, _) = secEvent else {
            XCTFail("Expected .securityViolation, got: \(secEvents)")
            return
        }
        XCTAssertTrue(path.contains("escape.md"))
        let loaded = try await store.load()
        XCTAssertFalse(loaded.documents.contains { $0.body.contains("TOP SECRET") })
    }

    // MARK: - 4. Security Boundaries & Cache Cleanup Preserving User Data

    func testSecurityBoundariesRejectSymlinksAndTraversalAndCacheCleanupPreservesUserData() async throws {
        let root = try makeTemporaryDirectory(prefix: "purlory-vault-sec-")
        let outside = try makeTemporaryDirectory(prefix: "purlory-vault-sec-outside-")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }

        let store = VaultV2Store(vaultRoot: root)
        let docID = WritingDocumentID()
        let project = WritingProject(
            id: WritingProjectID(),
            title: "Secure Vault",
            mode: .fiction,
            documents: [WritingDocument(id: docID, title: "Chapter 1", body: "User manuscript\n", kind: .manuscript)],
            userData: ["canon.json": Data("{\"hero\":\"Jisu\"}".utf8)]
        )
        try await store.save(
            project,
            importedAssets: ["images/map.png": Data([1, 2, 3, 4])],
            legacySource: Data("{\"entries\":[]}".utf8)
        )

        // Write derived intelligence & sqlite sidecar caches
        try await store.writeIntelligence(Data("{\"cached\":true}".utf8), documentID: docID)
        let dbURL = try await store.knowledgeDatabaseURL()
        try Data("sqlite-cache".utf8).write(to: dbURL)
        try Data("wal-cache".utf8).write(to: URL(fileURLWithPath: dbURL.path + "-wal"))
        try Data("shm-cache".utf8).write(to: URL(fileURLWithPath: dbURL.path + "-shm"))

        // Clean derived caches: MUST remove knowledge.sqlite3* and cache/* while keeping ALL durable user files
        let cleanup = try await store.cleanDerivedCaches()
        XCTAssertGreaterThanOrEqual(cleanup.removedItemCount, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dbURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dbURL.path + "-wal"))
        let clearedIntel = try await store.readIntelligence(documentID: docID)
        XCTAssertNil(clearedIntel)

        // Durable manuscript, userData, assets, legacySource remain 100% intact!
        let reloaded = try await store.loadStrict()
        XCTAssertEqual(reloaded, project)
        let mapAsset = try await store.assetData(reference: "images/map.png")
        let legacyArchive = try await store.legacySource()
        XCTAssertEqual(mapAsset, Data([1, 2, 3, 4]))
        XCTAssertEqual(legacyArchive, Data("{\"entries\":[]}".utf8))

        // Tampered manifest with traversal path must be rejected
        let manifestURL = root.appendingPathComponent(".purlory/project.json")
        let goodManifestData = try Data(contentsOf: manifestURL)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: goodManifestData) as? [String: Any])
        var docs = try XCTUnwrap(json["documents"] as? [[String: Any]])
        docs[0]["relativePath"] = "../outside.md"
        json["documents"] = docs
        try JSONSerialization.data(withJSONObject: json).write(to: manifestURL)

        do {
            _ = try await store.loadStrict()
            XCTFail("Traversal path in manifest should have been rejected")
        } catch ProjectStoreError.unsafePath {
        } catch ProjectStoreError.invalidManifest {}

        // Restore valid manifest, then replace .md file with symlink outside vault -> MUST reject
        try goodManifestData.write(to: manifestURL)
        let outsideSecret = outside.appendingPathComponent("secret.md")
        try Data("outside secret".utf8).write(to: outsideSecret)
        let docURL = root.appendingPathComponent("Chapter 1.md")
        try FileManager.default.removeItem(at: docURL)
        try FileManager.default.createSymbolicLink(at: docURL, withDestinationURL: outsideSecret)

        do {
            _ = try await store.loadStrict()
            XCTFail("Symlink document should have been rejected")
        } catch ProjectStoreError.unsafePath {}

        // Replace .purlory/cache with a symlink pointing outside -> cleanDerivedCaches MUST refuse without touching
        // outside
        let outsideCacheVictim = outside.appendingPathComponent("keep-me.txt")
        try Data("important".utf8).write(to: outsideCacheVictim)
        let cacheDir = root.appendingPathComponent(".purlory/cache")
        try? FileManager.default.removeItem(at: cacheDir)
        try FileManager.default.createSymbolicLink(at: cacheDir, withDestinationURL: outside)
        do {
            _ = try await store.cleanDerivedCaches()
            XCTFail("Symlink cache directory should have been rejected")
        } catch ProjectStoreError.unsafePath {}
        XCTAssertTrue(FileManager.default.fileExists(atPath: outsideCacheVictim.path))
    }

    // MARK: - 5. Non-Destructive v1 -> v2 Migration & Rollback on Failure

    func testNonDestructiveMigrationFromV1VerifiesIntegrityAndLeavesV1Untouched() async throws {
        let workspace = try makeTemporaryDirectory(prefix: "purlory-migrate-v1v2-")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let v1Root = workspace.appendingPathComponent("v1-projects", isDirectory: true)
        let legacyEntriesURL = workspace.appendingPathComponent("entries.json")
        let legacyEntriesBytes = Data("{\"entries\":[{\"id\":\"legacy\"}]}".utf8)
        try legacyEntriesBytes.write(to: legacyEntriesURL)

        let v1Store = ProjectStore(root: v1Root)
        let folderID = UUID()
        let doc1 = WritingDocument(
            id: WritingDocumentID(),
            title: "Prologue",
            body: "# Prologue\nFirst lines.\n",
            kind: .manuscript
        )
        let doc2 = WritingDocument(
            id: WritingDocumentID(),
            title: "Chapter 1",
            body: "# Chapter 1\nMain story.\n",
            kind: .manuscript
        )
        let note = WritingDocument(id: WritingDocumentID(), title: "World Note", body: "Magic rules.\n", kind: .note)
        let trashDoc = WritingDocument(
            id: WritingDocumentID(),
            title: "Old Draft",
            body: "Archived.\n",
            kind: .manuscript
        )

        var project = WritingProject(
            id: WritingProjectID(),
            title: "My V1 Novel",
            mode: .fiction,
            documents: [doc1, doc2, note, trashDoc],
            trashedDocumentIDs: [trashDoc.id],
            userData: ["custom-canon.json": Data("{\"world\":\"Astra\"}".utf8)]
        )
        var nav = ProjectNavigation()
        nav.folders = [ProjectFolder(id: folderID, name: "Act 1", parentID: nil)]
        nav.documentFolders[doc2.id] = folderID
        try nav.write(to: &project)

        try await v1Store.save(project)
        try await v1Store.addAsset(Data([0xAA, 0xBB, 0xCC]), reference: "images/crest.png", to: project.id)
        try await v1Store.activate(id: project.id)

        // Snapshot v1 directory bytes before migration
        let v1ProjectDir = v1Root.appendingPathComponent(project.id.rawValue.uuidString)
        let v1BeforeInventory = try snapshotDirectoryBytes(v1ProjectDir)

        let vaultDestination = workspace.appendingPathComponent("Vaults/My V1 Novel", isDirectory: true)
        let activationRegistry = workspace.appendingPathComponent("active-vault.json")

        let report = try await VaultV2Migrator.migrate(
            projectID: project.id,
            from: v1Store,
            to: vaultDestination,
            activationRegistryURL: activationRegistry
        )

        XCTAssertEqual(report.projectID, project.id)
        XCTAssertEqual(report.documentCount, 4)
        XCTAssertEqual(report.assetCount, 1)

        // Verify v2 contents
        let v2Store = VaultV2Store(vaultRoot: vaultDestination)
        let migratedProject = try await v2Store.loadStrict()
        XCTAssertEqual(migratedProject, project)
        XCTAssertEqual(migratedProject.documents.map(\.id), project.documents.map(\.id))
        let migratedAsset = try await v2Store.assetData(reference: "images/crest.png")
        XCTAssertEqual(migratedAsset, Data([0xAA, 0xBB, 0xCC]))

        // Verify human-readable folder hierarchy came from document-navigation.json
        XCTAssertTrue(FileManager.default
            .fileExists(atPath: vaultDestination.appendingPathComponent("Prologue.md").path))
        XCTAssertTrue(FileManager.default
            .fileExists(atPath: vaultDestination.appendingPathComponent("Act 1/Chapter 1.md").path))
        XCTAssertTrue(FileManager.default
            .fileExists(atPath: vaultDestination.appendingPathComponent("Notes/World Note.md").path))

        // Verify activation registry written
        let activation = try JSONDecoder().decode(
            VaultV2ActivationRecord.self,
            from: Data(contentsOf: activationRegistry)
        )
        XCTAssertEqual(activation.projectID, project.id)
        XCTAssertEqual(activation.manifestFingerprint, report.manifestFingerprint)

        // CRITICAL: v1 project directory & legacy entries.json MUST be 100% untouched
        let v1AfterInventory = try snapshotDirectoryBytes(v1ProjectDir)
        XCTAssertEqual(v1BeforeInventory, v1AfterInventory)
        XCTAssertEqual(try Data(contentsOf: legacyEntriesURL), legacyEntriesBytes)
        let v1Active = try await v1Store.activeProject()
        XCTAssertEqual(v1Active, project)
    }

    func testMigrationRollbackOnInjectedWriteOrVerificationFailurePreservesPriorState() async throws {
        let workspace = try makeTemporaryDirectory(prefix: "purlory-migrate-rollback-")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let v1Root = workspace.appendingPathComponent("v1-projects", isDirectory: true)
        let v1Store = ProjectStore(root: v1Root)
        let project = WritingProject(
            id: WritingProjectID(),
            title: "Rollback Novel",
            mode: .fiction,
            documents: [
                WritingDocument(id: WritingDocumentID(), title: "Ch 1", body: "Content A\n", kind: .manuscript),
                WritingDocument(id: WritingDocumentID(), title: "Ch 2", body: "Content B\n", kind: .manuscript)
            ]
        )
        try await v1Store.save(project)
        try await v1Store.activate(id: project.id)

        let v1ProjectDir = v1Root.appendingPathComponent(project.id.rawValue.uuidString)
        let v1Before = try snapshotDirectoryBytes(v1ProjectDir)

        let vaultsParent = workspace.appendingPathComponent("Vaults", isDirectory: true)
        try FileManager.default.createDirectory(at: vaultsParent, withIntermediateDirectories: true)
        let destination = vaultsParent.appendingPathComponent("Rollback Novel", isDirectory: true)
        let activationRegistry = workspace.appendingPathComponent("active-vault.json")
        let priorActivationBytes = Data("{\"prior\":true}".utf8)
        try priorActivationBytes.write(to: activationRegistry)

        // 1. Simulated write failure mid-migration
        do {
            _ = try await VaultV2Migrator.migrate(
                projectID: project.id,
                from: v1Store,
                to: destination,
                activationRegistryURL: activationRegistry,
                fileSystem: FailingProjectFiles(fragment: "Ch 2.md")
            )
            XCTFail("Expected write failure to abort migration")
        } catch {}

        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        let leftoversAfterWriteFail = try FileManager.default.contentsOfDirectory(atPath: vaultsParent.path)
        XCTAssertTrue(leftoversAfterWriteFail.isEmpty, "Staging artifacts leaked: \(leftoversAfterWriteFail)")
        XCTAssertEqual(try Data(contentsOf: activationRegistry), priorActivationBytes)
        XCTAssertEqual(try snapshotDirectoryBytes(v1ProjectDir), v1Before)

        // 2. Simulated verification tampering (corrupt staged file before verification completes)
        do {
            _ = try await VaultV2Migrator.migrate(
                projectID: project.id,
                from: v1Store,
                to: destination,
                activationRegistryURL: activationRegistry,
                verificationHook: { stage, stagedRoot in
                    if stage == .afterMaterialize {
                        let ch1 = stagedRoot.appendingPathComponent("Ch 1.md")
                        try Data("TAMPERED CONTENT\n".utf8).write(to: ch1)
                    }
                }
            )
            XCTFail("Expected verification mismatch to abort migration")
        } catch ProjectStoreError.migrationVerificationFailed {
        } catch ProjectStoreError.damagedFile {}

        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        let leftoversAfterVerifyFail = try FileManager.default.contentsOfDirectory(atPath: vaultsParent.path)
        XCTAssertTrue(
            leftoversAfterVerifyFail.isEmpty,
            "Staging artifacts leaked after verification failure: \(leftoversAfterVerifyFail)"
        )
        XCTAssertEqual(try Data(contentsOf: activationRegistry), priorActivationBytes)
        XCTAssertEqual(try snapshotDirectoryBytes(v1ProjectDir), v1Before)
        let v1Active = try await v1Store.activeProject()
        XCTAssertEqual(v1Active, project)

        // 3. Simulated failure during activation registry commit rolls back destination and preserves prior activation
        do {
            _ = try await VaultV2Migrator.migrate(
                projectID: project.id,
                from: v1Store,
                to: destination,
                activationRegistryURL: activationRegistry,
                fileSystem: FailingProjectFiles(fragment: "active-vault.json")
            )
            XCTFail("Expected activation commit failure to roll back migration")
        } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertEqual(try Data(contentsOf: activationRegistry), priorActivationBytes)
        XCTAssertEqual(try snapshotDirectoryBytes(v1ProjectDir), v1Before)
    }

    // MARK: - 6. Coordinator Clean Reload, Dirty Conflict & Stale Generation Filtering

    @MainActor
    func testExternalChangeCoordinatorAppliesCleanReloadAndPreservesDirtyBufferOnConflict() async throws {
        let workspace = try makeTemporaryDirectory(prefix: "purlory-vault-coord-")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let v1Store = ProjectStore(root: workspace.appendingPathComponent("v1"))
        let v2Store = VaultV2Store(vaultRoot: workspace.appendingPathComponent("v2"))
        let docID = WritingDocumentID()
        let project = WritingProject(
            id: WritingProjectID(),
            title: "Coord Project",
            mode: .general,
            documents: [WritingDocument(id: docID, title: "Doc", body: "Original\n", kind: .manuscript)]
        )
        try await v1Store.save(project)
        let manifest = try await v2Store.save(project)
        let baseHash = try XCTUnwrap(manifest.documents.first?.contentHash)

        let session = ProjectSession(store: v1Store, defaults: try XCTUnwrap(UserDefaults(suiteName: "test-\(UUID())")))
        try await session.activateProject(id: project.id)
        let currentGeneration = try XCTUnwrap(session.runtimeIdentity?.generation)

        let coordinator = VaultExternalChangeCoordinator()
        coordinator.bind(projectID: project.id, generation: currentGeneration)

        // Stale generation event must be ignored
        coordinator.handle(
            .autoReload(VaultV2ReloadPayload(
                projectID: project.id,
                generation: currentGeneration + 99,
                documentID: docID,
                relativePath: "Doc.md",
                title: "Doc",
                body: "Stale overwrite",
                contentHash: ProjectDigest.hash(Data("Stale overwrite".utf8)),
                fileIdentity: nil
            )),
            session: session
        )
        XCTAssertEqual(session.selectedDocument?.body, "Original\n")

        // Matching generation on clean session -> auto-reloads
        coordinator.handle(
            .autoReload(VaultV2ReloadPayload(
                projectID: project.id,
                generation: currentGeneration,
                documentID: docID,
                relativePath: "Doc.md",
                title: "Doc",
                body: "Reloaded cleanly\n",
                contentHash: ProjectDigest.hash(Data("Reloaded cleanly\n".utf8)),
                fileIdentity: nil
            )),
            session: session
        )
        XCTAssertEqual(session.selectedDocument?.body, "Reloaded cleanly\n")
        XCTAssertEqual(coordinator.lastReloadedDocumentID, docID)

        // Make session dirty and write conflicting external edit to disk -> dirty buffer MUST remain intact
        session.updateSelectedDocumentBody("Unsaved local text\n")
        XCTAssertEqual(session.savePhase, .dirty)
        try Data("Conflicting disk text\n".utf8).write(
            to: v2Store.vaultRoot.appendingPathComponent("Doc.md"),
            options: .atomic
        )
        let conflict = VaultV2Conflict(
            projectID: project.id,
            generation: currentGeneration,
            documentID: docID,
            relativePath: "Doc.md",
            localUnsavedBody: "Unsaved local text\n",
            externalDiskBody: "Conflicting disk text\n",
            baseContentHash: baseHash,
            externalContentHash: ProjectDigest.hash(Data("Conflicting disk text\n".utf8))
        )
        coordinator.handle(.conflict(conflict), session: session)
        XCTAssertEqual(session.selectedDocument?.body, "Unsaved local text\n")
        XCTAssertEqual(coordinator.pendingConflicts.count, 1)

        // Resolve via .saveBothAsCopy -> preserves BOTH unsaved local text AND external copy
        try await coordinator.resolveConflict(
            conflict.id,
            resolution: .saveBothAsCopy(copyTitle: "Doc (External Copy)"),
            vaultStore: v2Store,
            session: session
        )
        XCTAssertTrue(coordinator.pendingConflicts.isEmpty)
        XCTAssertEqual(session.activeProject?.documents.count, 2)
        XCTAssertTrue(session.activeProject?.documents.contains { $0.body == "Unsaved local text\n" } == true)
        XCTAssertTrue(session.activeProject?.documents.contains { $0.body == "Conflicting disk text\n" } == true)

        // Also exercise .acceptExternal and .keepLocal conflict resolutions
        try Data("Accepted external B\n".utf8).write(
            to: v2Store.vaultRoot.appendingPathComponent("Doc.md"),
            options: .atomic
        )
        let acceptConflict = VaultV2Conflict(
            projectID: project.id,
            generation: currentGeneration,
            documentID: docID,
            relativePath: "Doc.md",
            localUnsavedBody: "Local draft A\n",
            externalDiskBody: "Accepted external B\n",
            baseContentHash: baseHash,
            externalContentHash: ProjectDigest.hash(Data("Accepted external B\n".utf8))
        )
        coordinator.handle(.conflict(acceptConflict), session: session)
        try await coordinator.resolveConflict(
            acceptConflict.id,
            resolution: .acceptExternal,
            vaultStore: v2Store,
            session: session
        )
        XCTAssertEqual(session.document(docID)?.body, "Accepted external B\n")
        let afterAccept = try await v2Store.loadStrict()
        XCTAssertEqual(afterAccept.documents.first { $0.id == docID }?.body, "Accepted external B\n")

        session.selectDocument(docID)
        session.updateSelectedDocumentBody("Kept local C\n")
        try Data("Rejected external D\n".utf8).write(
            to: v2Store.vaultRoot.appendingPathComponent("Doc.md"),
            options: .atomic
        )
        let keepConflict = VaultV2Conflict(
            projectID: project.id,
            generation: currentGeneration,
            documentID: docID,
            relativePath: "Doc.md",
            localUnsavedBody: "Kept local C\n",
            externalDiskBody: "Rejected external D\n",
            baseContentHash: baseHash,
            externalContentHash: ProjectDigest.hash(Data("Rejected external D\n".utf8))
        )
        coordinator.handle(.conflict(keepConflict), session: session)
        try await coordinator.resolveConflict(
            keepConflict.id,
            resolution: .keepLocal,
            vaultStore: v2Store,
            session: session
        )
        XCTAssertEqual(session.document(docID)?.body, "Kept local C\n")
        let afterKeep = try await v2Store.loadStrict()
        XCTAssertEqual(afterKeep.documents.first { $0.id == docID }?.body, "Kept local C\n")
    }

    // MARK: - 7. Audit Regressions: Symlinked Vault Root, Dirty Protection, External Delete & Concurrency

    func testSymlinkedVaultRootIsStrictlyRejectedByStoreAndWatcher() async throws {
        let workspace = try makeTemporaryDirectory(prefix: "purlory-vault-symlink-root-")
        let realOutside = try makeTemporaryDirectory(prefix: "purlory-vault-real-outside-")
        defer {
            try? FileManager.default.removeItem(at: workspace)
            try? FileManager.default.removeItem(at: realOutside)
        }

        let symlinkRoot = workspace.appendingPathComponent("linked-vault", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: symlinkRoot, withDestinationURL: realOutside)

        let store = VaultV2Store(vaultRoot: symlinkRoot)
        let project = WritingProject(
            id: WritingProjectID(),
            title: "Should Never Escape",
            mode: .general,
            documents: [WritingDocument(id: WritingDocumentID(), title: "Doc", body: "Body\n", kind: .manuscript)]
        )

        do {
            _ = try await store.save(project)
            XCTFail("Symlinked vaultRoot should have been rejected on save")
        } catch ProjectStoreError.unsafePath {}
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: realOutside.path).isEmpty)

        XCTAssertThrowsError(try VaultV2ExternalWatcher(store: store, projectID: project.id, generation: 1)) { error in
            guard case ProjectStoreError.unsafePath = error else {
                XCTFail("Expected unsafePath for symlinked vaultRoot watcher, got \(error)")
                return
            }
        }
    }

    @MainActor
    func testDirtyNonSelectedDocumentTriggersConflictWithSyncedBaseHashInsteadOfOverwrite() async throws {
        let workspace = try makeTemporaryDirectory(prefix: "purlory-vault-dirty-nonselected-")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let v1Store = ProjectStore(root: workspace.appendingPathComponent("v1"))
        let v2Store = VaultV2Store(vaultRoot: workspace.appendingPathComponent("v2"))
        let docAID = WritingDocumentID()
        let docBID = WritingDocumentID()
        let project = WritingProject(
            id: WritingProjectID(),
            title: "Two Docs",
            mode: .general,
            documents: [
                WritingDocument(id: docAID, title: "Doc A", body: "Synced A\n", kind: .manuscript),
                WritingDocument(id: docBID, title: "Doc B", body: "Synced B\n", kind: .manuscript)
            ]
        )
        try await v1Store.save(project)
        let manifest = try await v2Store.save(project)
        let syncedHashA = try XCTUnwrap(manifest.documents.first { $0.id == docAID }?.contentHash)

        let session = ProjectSession(
            store: v1Store,
            defaults: try XCTUnwrap(UserDefaults(suiteName: "test-\(UUID())")),
            autosaveDelay: .seconds(60)
        )
        try await session.activateProject(id: project.id)
        let generation = try XCTUnwrap(session.runtimeIdentity?.generation)

        let coordinator = VaultExternalChangeCoordinator()
        coordinator.bind(projectID: project.id, generation: generation)
        coordinator.recordSyncedHashes(from: manifest)

        // Writer edits Doc A, then switches to Doc B BEFORE autosave flushes
        session.selectDocument(docAID)
        session.updateSelectedDocumentBody("Unsaved edits to Doc A\n")
        session.selectDocument(docBID)
        XCTAssertEqual(session.savePhase, .dirty)
        XCTAssertEqual(session.selectedDocumentID, docBID)

        // External editor modifies Doc A on disk
        let docAURL = v2Store.vaultRoot.appendingPathComponent("Doc A.md")
        try Data("External edit to Doc A\n".utf8).write(to: docAURL, options: .atomic)

        let bufferStates = coordinator.captureBufferStates(for: session)
        guard case .dirty(let unsavedBody, let baseHash) = bufferStates[docAID] else {
            XCTFail(
                "Expected non-selected Doc A to be reported as .dirty, got: \(String(describing: bufferStates[docAID]))"
            )
            return
        }
        XCTAssertEqual(unsavedBody, "Unsaved edits to Doc A\n")
        XCTAssertEqual(baseHash, syncedHashA)

        let reconciled = try await v2Store.reconcileExternalChanges(
            generation: generation,
            editorBuffers: bufferStates
        )
        XCTAssertTrue(reconciled.events.contains { event in
            if case .conflict(let conflict) = event {
                return conflict.documentID == docAID
                    && conflict.localUnsavedBody == "Unsaved edits to Doc A\n"
                    && conflict.externalDiskBody == "External edit to Doc A\n"
                    && conflict.baseContentHash == syncedHashA
            }
            return false
        })

        for event in reconciled.events {
            coordinator.handle(event, session: session)
        }
        XCTAssertEqual(session.document(docAID)?.body, "Unsaved edits to Doc A\n")
        XCTAssertEqual(coordinator.pendingConflicts.count, 1)
    }

    func testExternalDeleteWhileDirtyPreservesManifestAndEmitsNonDestructiveConflict() async throws {
        let root = try makeTemporaryDirectory(prefix: "purlory-vault-dirty-delete-")
        defer { try? FileManager.default.removeItem(at: root) }

        let store = VaultV2Store(vaultRoot: root)
        let docID = WritingDocumentID()
        let project = WritingProject(
            id: WritingProjectID(),
            title: "Delete Conflict",
            mode: .general,
            documents: [WritingDocument(id: docID, title: "Draft", body: "Original synced\n", kind: .manuscript)]
        )
        let manifest = try await store.save(project)
        let baseHash = try XCTUnwrap(manifest.documents.first?.contentHash)

        // External process deletes Draft.md while editor has unsaved changes
        let docURL = root.appendingPathComponent("Draft.md")
        try FileManager.default.removeItem(at: docURL)

        let reconciled = try await store.reconcileExternalChanges(
            generation: 1,
            editorBuffers: [docID: .dirty(unsavedBody: "Unsaved precious prose\n", baseContentHash: baseHash)]
        )

        // Manifest entry MUST be preserved and conflict MUST be emitted (not .documentDeleted)
        let currentManifest = try await store.manifest()
        XCTAssertTrue(currentManifest.documents.contains { $0.id == docID })
        XCTAssertFalse(reconciled.events.contains { event in
            if case .documentDeleted(let deleted) = event { return deleted.documentID == docID }
            return false
        })
        guard let conflict = reconciled.events.compactMap({ event -> VaultV2Conflict? in
            if case .conflict(let c) = event { return c }
            return nil
        }).first else {
            XCTFail("Expected .conflict when externally deleting a dirty document, got: \(reconciled.events)")
            return
        }
        XCTAssertEqual(conflict.documentID, docID)
        XCTAssertEqual(conflict.localUnsavedBody, "Unsaved precious prose\n")
        XCTAssertEqual(conflict.externalDiskBody, "")
        XCTAssertEqual(conflict.baseContentHash, baseHash)
        XCTAssertEqual(conflict.externalContentHash, ProjectDigest.hash(Data()))

        // Writer chooses .keepLocal -> recreates file on disk cleanly without failing on missing disk file
        let restored = try await store.updateDocument(id: docID, body: "Unsaved precious prose\n")
        XCTAssertEqual(restored.id, docID)
        XCTAssertEqual(try String(contentsOf: docURL, encoding: .utf8), "Unsaved precious prose\n")
    }

    @MainActor
    func testAcceptExternalRejectsStaleConflictWhenDiskChangedAgainWithoutOverwritingNewerEdit() async throws {
        let workspace = try makeTemporaryDirectory(prefix: "purlory-vault-accept-race-")
        defer { try? FileManager.default.removeItem(at: workspace) }

        let v1Store = ProjectStore(root: workspace.appendingPathComponent("v1"))
        let v2Store = VaultV2Store(vaultRoot: workspace.appendingPathComponent("v2"))
        let docID = WritingDocumentID()
        let project = WritingProject(
            id: WritingProjectID(),
            title: "Race Project",
            mode: .general,
            documents: [WritingDocument(id: docID, title: "Scene", body: "Base\n", kind: .manuscript)]
        )
        try await v1Store.save(project)
        let manifest = try await v2Store.save(project)
        let baseHash = try XCTUnwrap(manifest.documents.first?.contentHash)

        let session = ProjectSession(
            store: v1Store,
            defaults: try XCTUnwrap(UserDefaults(suiteName: "test-\(UUID())")),
            autosaveDelay: .seconds(60)
        )
        try await session.activateProject(id: project.id)
        let generation = try XCTUnwrap(session.runtimeIdentity?.generation)
        session.updateSelectedDocumentBody("Local unsaved\n")

        let docURL = v2Store.vaultRoot.appendingPathComponent("Scene.md")
        let externalV1 = "External edit V1\n"
        try Data(externalV1.utf8).write(to: docURL, options: .atomic)

        let coordinator = VaultExternalChangeCoordinator()
        coordinator.bind(projectID: project.id, generation: generation)
        let conflict = VaultV2Conflict(
            projectID: project.id,
            generation: generation,
            documentID: docID,
            relativePath: "Scene.md",
            localUnsavedBody: "Local unsaved\n",
            externalDiskBody: externalV1,
            baseContentHash: baseHash,
            externalContentHash: ProjectDigest.hash(Data(externalV1.utf8))
        )
        coordinator.handle(.conflict(conflict), session: session)

        // While conflict dialog is open, external editor writes an even newer V2 to disk!
        let externalV2 = "External edit V2 (newer!)\n"
        try Data(externalV2.utf8).write(to: docURL, options: .atomic)

        do {
            try await coordinator.resolveConflict(
                conflict.id,
                resolution: .acceptExternal,
                vaultStore: v2Store,
                session: session
            )
            XCTFail("Expected stale .acceptExternal to fail with externalEditConflict")
        } catch ProjectStoreError.externalEditConflict(let conflictDocID) {
            XCTAssertEqual(conflictDocID, docID)
        }

        // Newer disk edit V2 MUST NOT be overwritten with stale V1, and conflict remains pending
        XCTAssertEqual(try String(contentsOf: docURL, encoding: .utf8), externalV2)
        XCTAssertEqual(session.document(docID)?.body, "Local unsaved\n")
        XCTAssertEqual(coordinator.pendingConflicts.count, 1)
    }

    func testWatcherConcurrentStartAndInterleavedStopNeverLeakOrCrash() async throws {
        let root = try makeTemporaryDirectory(prefix: "purlory-vault-watcher-race-")
        defer { try? FileManager.default.removeItem(at: root) }

        let store = VaultV2Store(vaultRoot: root)
        let project = WritingProject(
            id: WritingProjectID(),
            title: "Concurrency Test",
            mode: .general,
            documents: [WritingDocument(id: WritingDocumentID(), title: "Doc", body: "Text\n", kind: .manuscript)]
        )
        _ = try await store.save(project)

        for iteration in 0 ..< 8 {
            let watcher = try VaultV2ExternalWatcher(
                store: store,
                projectID: project.id,
                generation: UInt64(iteration),
                debounceInterval: .milliseconds(20)
            )
            await withTaskGroup(of: Void.self) { group in
                group.addTask { try? watcher.start() }
                group.addTask { try? watcher.start() }
                group.addTask { watcher.stop() }
                group.addTask { watcher.stop() }
            }
            watcher.stop()
            XCTAssertFalse(watcher.isActiveForTesting)
        }
    }

    // MARK: - Helpers

    private func makeTemporaryDirectory(prefix: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(
            prefix + UUID().uuidString,
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.standardizedFileURL.resolvingSymlinksInPath()
    }

    private func snapshotDirectoryBytes(_ directory: URL) throws -> [String: Data] {
        var result: [String: Data] = [:]
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: []
        ) else { return result }
        for case let fileURL as URL in enumerator {
            let values = try fileURL.resourceValues(forKeys: [.isRegularFileKey])
            guard values.isRegularFile == true else { continue }
            let rel = fileURL.path.replacingOccurrences(of: directory.path + "/", with: "")
            result[rel] = try Data(contentsOf: fileURL)
        }
        return result
    }

    private func collectEvents(
        from stream: AsyncStream<VaultV2ExternalChangeEvent>,
        timeout: Duration,
        maxCount: Int
    ) async -> [VaultV2ExternalChangeEvent] {
        await withTaskGroup(of: [VaultV2ExternalChangeEvent].self) { group in
            group.addTask {
                var collected: [VaultV2ExternalChangeEvent] = []
                for await event in stream {
                    collected.append(event)
                    if collected.count >= maxCount { break }
                }
                return collected
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return []
            }
            let first = await group.next() ?? []
            group.cancelAll()
            return first
        }
    }
}

private final class LockedBufferState: @unchecked Sendable {
    private let lock = NSLock()
    private var states: [WritingDocumentID: VaultV2EditorBufferState]

    init(_ states: [WritingDocumentID: VaultV2EditorBufferState]) {
        self.states = states
    }

    func set(_ id: WritingDocumentID, _ state: VaultV2EditorBufferState) {
        lock.withLock { states[id] = state }
    }

    func snapshot() -> [WritingDocumentID: VaultV2EditorBufferState] {
        lock.withLock { states }
    }
}
