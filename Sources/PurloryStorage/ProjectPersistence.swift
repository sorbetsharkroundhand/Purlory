import Foundation
import PurloryFoundation

public enum ProjectPersistenceKind: Equatable, Sendable {
    case legacyProjectStore
    case vaultV2(URL)
}

public struct ProjectPersistenceDirtyHint: Equatable, Sendable {
    public let bodyOnlyDocumentIDs: Set<WritingDocumentID>
    public let hasStructuralChanges: Bool

    public init(
        bodyOnlyDocumentIDs: Set<WritingDocumentID> = [],
        hasStructuralChanges: Bool = true
    ) {
        self.bodyOnlyDocumentIDs = bodyOnlyDocumentIDs
        self.hasStructuralChanges = hasStructuralChanges
    }
}

public struct ProjectPersistenceSaveOutcome: Sendable {
    public let syncedDocumentHashes: [WritingDocumentID: String]
    public let updatedDocumentHashes: [WritingDocumentID: String]
    public let manifest: VaultV2Manifest?
    public let usedIncrementalDocumentUpdate: Bool
    /// Pre-collected local bodies for excluded conflicted documents so runtimes refresh
    /// in-memory conflicts in O(|conflicts|) without scanning `project.documents` again.
    public let refreshedConflictBodies: [WritingDocumentID: String]

    public init(
        syncedDocumentHashes: [WritingDocumentID: String] = [:],
        updatedDocumentHashes: [WritingDocumentID: String] = [:],
        manifest: VaultV2Manifest? = nil,
        usedIncrementalDocumentUpdate: Bool = false,
        refreshedConflictBodies: [WritingDocumentID: String] = [:]
    ) {
        self.syncedDocumentHashes = syncedDocumentHashes
        self.updatedDocumentHashes = updatedDocumentHashes
        self.manifest = manifest
        self.usedIncrementalDocumentUpdate = usedIncrementalDocumentUpdate
        self.refreshedConflictBodies = refreshedConflictBodies
    }
}

/// Unified primary persistence contract for an active project session (`ProjectStore` v1 or `VaultV2Store`).
public protocol ProjectPersistence: Sendable {
    var kind: ProjectPersistenceKind { get }

    func load(projectID: WritingProjectID) async throws -> WritingProject

    func save(
        _ project: WritingProject,
        expectedDocumentHashes: [WritingDocumentID: String]?,
        allowDocumentRemovalIDs: Set<WritingDocumentID>,
        excludedConflictedDocumentIDs: Set<WritingDocumentID>,
        dirtyHint: ProjectPersistenceDirtyHint?
    ) async throws -> ProjectPersistenceSaveOutcome

    func addAsset(_ data: Data, reference: String, projectID: WritingProjectID) async throws
    func assetData(reference: String, projectID: WritingProjectID) async throws -> Data?
    func assetCatalog(projectID: WritingProjectID) async throws -> ProjectAssetCatalog

    func withIntelligenceFile<Result: Sendable>(
        projectID: WritingProjectID,
        documentID: WritingDocumentID?,
        name: String,
        companions: [String],
        operation: @Sendable (URL) throws -> Result
    ) async throws -> Result

    func commitManuscriptGitVersion(
        projectID: WritingProjectID,
        documentID: WritingDocumentID,
        branch: String,
        message: String,
        text: String,
        parentSHAs: [String],
        timestamp: Date
    ) async throws -> ProjectGitCommitRecord

    func readManuscriptGitBlob(
        projectID: WritingProjectID,
        commitSHA: String,
        documentID: WritingDocumentID
    ) async throws -> String

    func testGitRemoteConnection(
        config: ProjectGitRemoteConfig,
        credentials: ProjectGitRemoteCredentials,
        transport: any ProjectGitHTTPTransport
    ) async throws -> ProjectGitRemoteConnectionStatus

    func pushToGitRemote(
        projectID: WritingProjectID,
        config: ProjectGitRemoteConfig,
        credentials: ProjectGitRemoteCredentials,
        message: String,
        conflictPolicy: ProjectGitPushConflictPolicy,
        transport: any ProjectGitHTTPTransport
    ) async throws -> ProjectGitPushResult

    /// Non-destructive fallback used only at app termination when an unnotified external Vault conflict
    /// blocks normal overwrite, preserving both local and external copies cleanly.
    func preserveConflictCopyOnTermination(
        for conflict: VaultV2OptimisticConflictError,
        in project: WritingProject
    ) async throws

    func preserveUnresolvedConflictCopiesOnTermination(
        for conflictedDocumentIDs: Set<WritingDocumentID>,
        in project: WritingProject
    ) async throws

    func currentSyncedDocumentHashes() async -> [WritingDocumentID: String]?
}

public extension ProjectPersistence {
    func save(
        _ project: WritingProject,
        expectedDocumentHashes: [WritingDocumentID: String]?,
        allowDocumentRemovalIDs: Set<WritingDocumentID>
    ) async throws -> ProjectPersistenceSaveOutcome {
        try await save(
            project,
            expectedDocumentHashes: expectedDocumentHashes,
            allowDocumentRemovalIDs: allowDocumentRemovalIDs,
            excludedConflictedDocumentIDs: [],
            dirtyHint: nil
        )
    }

    func save(
        _ project: WritingProject,
        expectedDocumentHashes: [WritingDocumentID: String]?,
        allowDocumentRemovalIDs: Set<WritingDocumentID>,
        excludedConflictedDocumentIDs: Set<WritingDocumentID>
    ) async throws -> ProjectPersistenceSaveOutcome {
        try await save(
            project,
            expectedDocumentHashes: expectedDocumentHashes,
            allowDocumentRemovalIDs: allowDocumentRemovalIDs,
            excludedConflictedDocumentIDs: excludedConflictedDocumentIDs,
            dirtyHint: nil
        )
    }

    func preserveUnresolvedConflictCopiesOnTermination(
        for conflictedDocumentIDs: Set<WritingDocumentID>,
        in project: WritingProject
    ) async throws {}

    func currentSyncedDocumentHashes() async -> [WritingDocumentID: String]? {
        nil
    }
}

/// Primary persistence backed by v1 UUID bundle `ProjectStore`.
public actor LegacyProjectPersistence: ProjectPersistence {
    public nonisolated let kind: ProjectPersistenceKind = .legacyProjectStore
    public let store: ProjectStore

    public init(store: ProjectStore) {
        self.store = store
    }

    public func load(projectID: WritingProjectID) async throws -> WritingProject {
        try await store.load(id: projectID)
    }

    public func save(
        _ project: WritingProject,
        expectedDocumentHashes: [WritingDocumentID: String]?,
        allowDocumentRemovalIDs: Set<WritingDocumentID>,
        excludedConflictedDocumentIDs: Set<WritingDocumentID> = [],
        dirtyHint: ProjectPersistenceDirtyHint? = nil
    ) async throws -> ProjectPersistenceSaveOutcome {
        try await store.save(project)
        return ProjectPersistenceSaveOutcome()
    }

    public func addAsset(_ data: Data, reference: String, projectID: WritingProjectID) async throws {
        try await store.addAsset(data, reference: reference, to: projectID)
    }

    public func assetData(reference: String, projectID: WritingProjectID) async throws -> Data? {
        try await store.assetData(reference: reference, in: projectID)
    }

    public func assetCatalog(projectID: WritingProjectID) async throws -> ProjectAssetCatalog {
        try await store.assetCatalog(id: projectID)
    }

    public func withIntelligenceFile<Result: Sendable>(
        projectID: WritingProjectID,
        documentID: WritingDocumentID?,
        name: String,
        companions: [String],
        operation: @Sendable (URL) throws -> Result
    ) async throws -> Result {
        try await store.withIntelligenceFile(
            projectID: projectID,
            documentID: documentID,
            name: name,
            companions: companions,
            operation: operation
        )
    }

    public func commitManuscriptGitVersion(
        projectID: WritingProjectID,
        documentID: WritingDocumentID,
        branch: String,
        message: String,
        text: String,
        parentSHAs: [String],
        timestamp: Date
    ) async throws -> ProjectGitCommitRecord {
        try await store.commitManuscriptGitVersion(
            projectID: projectID,
            documentID: documentID,
            branch: branch,
            message: message,
            text: text,
            parentSHAs: parentSHAs,
            timestamp: timestamp
        )
    }

    public func readManuscriptGitBlob(
        projectID: WritingProjectID,
        commitSHA: String,
        documentID: WritingDocumentID
    ) async throws -> String {
        try await store.readManuscriptGitBlob(
            projectID: projectID,
            commitSHA: commitSHA,
            documentID: documentID
        )
    }

    public func testGitRemoteConnection(
        config: ProjectGitRemoteConfig,
        credentials: ProjectGitRemoteCredentials,
        transport: any ProjectGitHTTPTransport
    ) async throws -> ProjectGitRemoteConnectionStatus {
        try await store.testGitRemoteConnection(config: config, credentials: credentials, transport: transport)
    }

    public func pushToGitRemote(
        projectID: WritingProjectID,
        config: ProjectGitRemoteConfig,
        credentials: ProjectGitRemoteCredentials,
        message: String,
        conflictPolicy: ProjectGitPushConflictPolicy,
        transport: any ProjectGitHTTPTransport
    ) async throws -> ProjectGitPushResult {
        try await store.pushProjectManuscriptsToGitRemote(
            projectID: projectID,
            config: config,
            credentials: credentials,
            message: message,
            conflictPolicy: conflictPolicy,
            transport: transport
        )
    }

    public func preserveConflictCopyOnTermination(
        for conflict: VaultV2OptimisticConflictError,
        in project: WritingProject
    ) async throws {
        throw conflict
    }
}

/// Primary persistence backed directly by plain-text `.md` Vault v2 (`VaultV2Store`).
/// Uses an O(|dirty|) incremental body-only update fast path when `ProjectPersistenceDirtyHint`
/// confirms no structural changes occurred, falling back to full metadata comparison and save
/// for structural edits or unhinted calls while enforcing non-destructive CAS checks.
public actor VaultV2ProjectPersistence: ProjectPersistence {
    public nonisolated let kind: ProjectPersistenceKind
    public nonisolated let store: VaultV2Store

    private struct MetadataSignature: Equatable {
        struct DocumentMeta: Equatable {
            let id: WritingDocumentID
            let title: String
            let kind: WritingDocument.Kind
        }

        let projectID: WritingProjectID
        let title: String
        let mode: WritingMode
        let trashedDocumentIDs: Set<WritingDocumentID>
        let documentMetadata: [DocumentMeta]
        let userData: [String: Data]

        init(project: WritingProject) {
            projectID = project.id
            title = project.title
            mode = project.mode
            trashedDocumentIDs = project.trashedDocumentIDs
            documentMetadata = project.documents.map {
                DocumentMeta(id: $0.id, title: $0.title, kind: $0.kind)
            }
            userData = project.userData
        }
    }

    private var lastSavedMetadata: MetadataSignature?
    private var lastSavedProjectID: WritingProjectID?
    private var lastSavedDocumentCount: Int = 0
    private var lastSavedDocIndexByID: [WritingDocumentID: Int] = [:]
    private var lastSavedSources: [WritingDocumentID: DocumentSource] = [:]
    private var lastSyncedHashes: [WritingDocumentID: String] = [:]
    package private(set) var metadataSignatureBuildCount: Int = 0
    package private(set) var lastConflictBodyVisitCount: Int = 0
    package private(set) var lastConflictBodyIndexRebuildCount: Int = 0

    public init(store: VaultV2Store) {
        self.store = store
        kind = .vaultV2(store.vaultRoot)
    }

    public func seedBaseline(project: WritingProject, manifest: VaultV2Manifest) {
        lastSavedMetadata = MetadataSignature(project: project)
        lastSavedProjectID = project.id
        lastSavedDocumentCount = project.documents.count
        lastSavedDocIndexByID = Dictionary(
            uniqueKeysWithValues: project.documents.enumerated().map { ($0.element.id, $0.offset) }
        )
        lastSavedSources = Dictionary(
            uniqueKeysWithValues: project.documents.map { ($0.id, $0.source) }
        )
        lastSyncedHashes = Dictionary(
            uniqueKeysWithValues: manifest.documents.map { ($0.id, $0.contentHash) }
        )
    }

    public func clearBaseline() {
        lastSavedMetadata = nil
        lastSavedProjectID = nil
        lastSavedDocumentCount = 0
        lastSavedDocIndexByID.removeAll(keepingCapacity: false)
        lastSavedSources.removeAll(keepingCapacity: false)
    }

    public func currentSyncedDocumentHashes() async -> [WritingDocumentID: String]? {
        lastSyncedHashes
    }

    @discardableResult
    private func persistExcludedConflictBodies(
        from project: WritingProject,
        excludedIDs: Set<WritingDocumentID>,
        requiredEntries: Set<VaultV2Store.ConflictJournalRequirement>
    ) async throws -> [WritingDocumentID: String] {
        guard !excludedIDs.isEmpty || !requiredEntries.isEmpty else {
            lastConflictBodyVisitCount = 0
            lastConflictBodyIndexRebuildCount = 0
            return [:]
        }
        var bodies: [WritingDocumentID: String] = [:]
        bodies.reserveCapacity(excludedIDs.count)
        var fallbackIndex: [WritingDocumentID: Int]?
        var visited = 0
        var rebuiltIndex = 0
        for docID in excludedIDs {
            visited += 1
            if lastSavedProjectID == project.id,
               let idx = lastSavedDocIndexByID[docID],
               idx < project.documents.count,
               project.documents[idx].id == docID {
                bodies[docID] = project.documents[idx].body
                continue
            }
            if fallbackIndex == nil {
                rebuiltIndex = 1
                fallbackIndex = Dictionary(
                    uniqueKeysWithValues: project.documents.enumerated().map { ($0.element.id, $0.offset) }
                )
            }
            if let idx = fallbackIndex?[docID] {
                bodies[docID] = project.documents[idx].body
            }
        }
        lastConflictBodyVisitCount = visited
        lastConflictBodyIndexRebuildCount = rebuiltIndex
        try await store.updatePersistedConflictLocalBodies(
            bodies,
            requiredDocumentIDs: excludedIDs,
            requiredEntries: requiredEntries
        )
        return bodies
    }

    public func load(projectID: WritingProjectID) async throws -> WritingProject {
        let loaded = try await store.load()
        guard loaded.id == projectID else {
            throw ProjectStoreError.invalidManifest
        }
        return loaded
    }

    public func save(
        _ project: WritingProject,
        expectedDocumentHashes: [WritingDocumentID: String]?,
        allowDocumentRemovalIDs: Set<WritingDocumentID>,
        excludedConflictedDocumentIDs: Set<WritingDocumentID> = [],
        dirtyHint: ProjectPersistenceDirtyHint? = nil
    ) async throws -> ProjectPersistenceSaveOutcome {
        try await save(
            project,
            expectedDocumentHashes: expectedDocumentHashes,
            allowDocumentRemovalIDs: allowDocumentRemovalIDs,
            excludedConflictedDocumentIDs: excludedConflictedDocumentIDs,
            dirtyHint: dirtyHint,
            requiredConflictEntries: []
        )
    }

    public func save(
        _ project: WritingProject,
        expectedDocumentHashes: [WritingDocumentID: String]?,
        allowDocumentRemovalIDs: Set<WritingDocumentID>,
        excludedConflictedDocumentIDs: Set<WritingDocumentID> = [],
        dirtyHint: ProjectPersistenceDirtyHint? = nil,
        requiredConflictEntries: Set<VaultV2Store.ConflictJournalRequirement> = []
    ) async throws -> ProjectPersistenceSaveOutcome {
        let baselineHashes = expectedDocumentHashes ?? lastSyncedHashes

        // True O(|dirty|) fast path when the session guarantees only body edits occurred:
        // skips allocating `MetadataSignature` and avoids scanning all N documents.
        if let hint = dirtyHint,
           !hint.hasStructuralChanges,
           allowDocumentRemovalIDs.isEmpty,
           lastSavedMetadata != nil,
           lastSavedProjectID == project.id,
           lastSavedDocumentCount == project.documents.count {
            var resolvedDirtyDocs: [(Int, WritingDocument)] = []
            var hintValid = true
            for docID in hint.bodyOnlyDocumentIDs {
                guard let idx = lastSavedDocIndexByID[docID],
                      idx < project.documents.count,
                      project.documents[idx].id == docID else {
                    hintValid = false
                    break
                }
                guard !excludedConflictedDocumentIDs.contains(docID) else { continue }
                let doc = project.documents[idx]
                if let previousSource = lastSavedSources[docID], previousSource.isSameVersion(as: doc.source) {
                    continue
                }
                resolvedDirtyDocs.append((idx, doc))
            }

            if hintValid {
                if resolvedDirtyDocs.isEmpty {
                    let conflictBodies = try await persistExcludedConflictBodies(
                        from: project,
                        excludedIDs: excludedConflictedDocumentIDs,
                        requiredEntries: requiredConflictEntries
                    )
                    return ProjectPersistenceSaveOutcome(
                        syncedDocumentHashes: lastSyncedHashes,
                        updatedDocumentHashes: [:],
                        manifest: nil,
                        usedIncrementalDocumentUpdate: false,
                        refreshedConflictBodies: conflictBodies
                    )
                }
                resolvedDirtyDocs.sort { $0.0 < $1.0 }
                do {
                    var updatedOnly: [WritingDocumentID: String] = [:]
                    updatedOnly.reserveCapacity(resolvedDirtyDocs.count)
                    for (_, doc) in resolvedDirtyDocs {
                        let entry = try await store.updateDocument(
                            id: doc.id,
                            body: doc.body,
                            expectedBaseContentHash: baselineHashes[doc.id],
                            syncConflictDrafts: true
                        )
                        // Commit source & hash together per document so a mid-batch failure on
                        // a later document never leaves this document with a stale hash baseline.
                        lastSavedSources[doc.id] = doc.source
                        lastSyncedHashes[entry.id] = entry.contentHash
                        updatedOnly[entry.id] = entry.contentHash
                    }
                    let conflictBodies = try await persistExcludedConflictBodies(
                        from: project,
                        excludedIDs: excludedConflictedDocumentIDs,
                        requiredEntries: requiredConflictEntries
                    )
                    return ProjectPersistenceSaveOutcome(
                        syncedDocumentHashes: lastSyncedHashes,
                        updatedDocumentHashes: updatedOnly,
                        manifest: nil,
                        usedIncrementalDocumentUpdate: true,
                        refreshedConflictBodies: conflictBodies
                    )
                } catch ProjectStoreError.invalidManifest {
                    clearBaseline()
                }
            }
        }

        metadataSignatureBuildCount += 1
        let currentMeta = MetadataSignature(project: project)

        if let lastMeta = lastSavedMetadata,
           lastMeta == currentMeta,
           allowDocumentRemovalIDs.isEmpty {
            let dirtyDocs = project.documents.filter { doc in
                guard !excludedConflictedDocumentIDs.contains(doc.id) else { return false }
                guard let previousSource = lastSavedSources[doc.id] else { return true }
                return !previousSource.isSameVersion(as: doc.source)
            }
            if dirtyDocs.isEmpty {
                let conflictBodies = try await persistExcludedConflictBodies(
                    from: project,
                    excludedIDs: excludedConflictedDocumentIDs,
                    requiredEntries: requiredConflictEntries
                )
                return ProjectPersistenceSaveOutcome(
                    syncedDocumentHashes: lastSyncedHashes,
                    updatedDocumentHashes: [:],
                    manifest: nil,
                    usedIncrementalDocumentUpdate: false,
                    refreshedConflictBodies: conflictBodies
                )
            }

            do {
                var updatedOnly: [WritingDocumentID: String] = [:]
                updatedOnly.reserveCapacity(dirtyDocs.count)
                for doc in dirtyDocs {
                    let entry = try await store.updateDocument(
                        id: doc.id,
                        body: doc.body,
                        expectedBaseContentHash: baselineHashes[doc.id],
                        syncConflictDrafts: true
                    )
                    lastSavedSources[doc.id] = doc.source
                    lastSyncedHashes[entry.id] = entry.contentHash
                    updatedOnly[entry.id] = entry.contentHash
                }
                let conflictBodies = try await persistExcludedConflictBodies(
                    from: project,
                    excludedIDs: excludedConflictedDocumentIDs,
                    requiredEntries: requiredConflictEntries
                )
                return ProjectPersistenceSaveOutcome(
                    syncedDocumentHashes: lastSyncedHashes,
                    updatedDocumentHashes: updatedOnly,
                    manifest: nil,
                    usedIncrementalDocumentUpdate: true,
                    refreshedConflictBodies: conflictBodies
                )
            } catch ProjectStoreError.invalidManifest {
                clearBaseline()
            }
        }

        let manifest = try await store.save(
            project,
            expectedContentHashes: baselineHashes,
            allowDocumentRemovalIDs: allowDocumentRemovalIDs,
            skipOverwriteDocumentIDs: excludedConflictedDocumentIDs,
            syncConflictDrafts: true
        )
        let conflictBodies = try await persistExcludedConflictBodies(
            from: project,
            excludedIDs: excludedConflictedDocumentIDs,
            requiredEntries: requiredConflictEntries
        )
        let priorConflictedHashes = excludedConflictedDocumentIDs
            .reduce(into: [WritingDocumentID: String]()) { map, id in
                if let existing = baselineHashes[id] ?? lastSyncedHashes[id] {
                    map[id] = existing
                }
            }
        seedBaseline(project: project, manifest: manifest)
        for id in excludedConflictedDocumentIDs {
            lastSavedSources.removeValue(forKey: id)
            if let prior = priorConflictedHashes[id] {
                lastSyncedHashes[id] = prior
            } else {
                lastSyncedHashes.removeValue(forKey: id)
            }
        }
        return ProjectPersistenceSaveOutcome(
            syncedDocumentHashes: lastSyncedHashes,
            updatedDocumentHashes: lastSyncedHashes,
            manifest: manifest,
            usedIncrementalDocumentUpdate: false,
            refreshedConflictBodies: conflictBodies
        )
    }

    public func addAsset(_ data: Data, reference: String, projectID: WritingProjectID) async throws {
        try await store.addAsset(data, reference: reference)
    }

    public func assetData(reference: String, projectID: WritingProjectID) async throws -> Data? {
        try await store.assetData(reference: reference)
    }

    public func assetCatalog(projectID: WritingProjectID) async throws -> ProjectAssetCatalog {
        try await store.assetCatalog()
    }

    public func withIntelligenceFile<Result: Sendable>(
        projectID: WritingProjectID,
        documentID: WritingDocumentID?,
        name: String,
        companions: [String],
        operation: @Sendable (URL) throws -> Result
    ) async throws -> Result {
        try await store.withIntelligenceFile(
            documentID: documentID,
            name: name,
            companions: companions,
            operation: operation
        )
    }

    public func commitManuscriptGitVersion(
        projectID: WritingProjectID,
        documentID: WritingDocumentID,
        branch: String,
        message: String,
        text: String,
        parentSHAs: [String],
        timestamp: Date
    ) async throws -> ProjectGitCommitRecord {
        let manifest = try await store.manifest()
        guard manifest.id == projectID else {
            throw ProjectStoreError.invalidManifest
        }
        return try await store.commitManuscriptGitVersion(
            documentID: documentID,
            branch: branch,
            message: message,
            text: text,
            parentSHAs: parentSHAs,
            timestamp: timestamp
        )
    }

    public func readManuscriptGitBlob(
        projectID: WritingProjectID,
        commitSHA: String,
        documentID: WritingDocumentID
    ) async throws -> String {
        let manifest = try await store.manifest()
        guard manifest.id == projectID else {
            throw ProjectStoreError.invalidManifest
        }
        return try await store.readManuscriptGitBlob(
            commitSHA: commitSHA,
            documentID: documentID
        )
    }

    public func testGitRemoteConnection(
        config: ProjectGitRemoteConfig,
        credentials: ProjectGitRemoteCredentials,
        transport: any ProjectGitHTTPTransport
    ) async throws -> ProjectGitRemoteConnectionStatus {
        try await store.testGitRemoteConnection(config: config, credentials: credentials, transport: transport)
    }

    public func pushToGitRemote(
        projectID: WritingProjectID,
        config: ProjectGitRemoteConfig,
        credentials: ProjectGitRemoteCredentials,
        message: String,
        conflictPolicy: ProjectGitPushConflictPolicy,
        transport: any ProjectGitHTTPTransport
    ) async throws -> ProjectGitPushResult {
        try await store.pushVaultToGitRemote(
            config: config,
            credentials: credentials,
            message: message,
            conflictPolicy: conflictPolicy,
            transport: transport
        )
    }

    public func preserveConflictCopyOnTermination(
        for conflict: VaultV2OptimisticConflictError,
        in project: WritingProject
    ) async throws {
        let baselineHashes = lastSyncedHashes

        // First flush any non-conflicting modified documents safely to their own files.
        for doc in project.documents {
            guard doc.id != conflict.documentID else { continue }
            if let previousSource = lastSavedSources[doc.id], previousSource.isSameVersion(as: doc.source) {
                continue
            }
            do {
                _ = try await store.updateDocument(
                    id: doc.id,
                    body: doc.body,
                    expectedBaseContentHash: baselineHashes[doc.id],
                    syncConflictDrafts: true
                )
            } catch let siblingConflict as VaultV2OptimisticConflictError {
                let copyDoc = WritingDocument(
                    id: WritingDocumentID(),
                    title: "\(doc.title) (종료 시 로컬 보존본)",
                    body: doc.body,
                    kind: doc.kind
                )
                let folder = VaultV2Layout.folderPath(forRelativePath: siblingConflict.relativePath)
                _ = try await store.createDocument(copyDoc, inFolder: folder)
            }
        }

        // Preserve the primary conflicting document side-by-side without overwriting disk.
        let conflictingDoc = project.documents.first { $0.id == conflict.documentID }
        let baseTitle = conflictingDoc?.title ?? VaultV2Layout.titleFromRelativePath(conflict.relativePath)
        let localBody = conflictingDoc?.body ?? ""
        let kind = conflictingDoc?.kind ?? .manuscript
        let copyDoc = WritingDocument(
            id: WritingDocumentID(),
            title: "\(baseTitle) (종료 시 로컬 보존본)",
            body: localBody,
            kind: kind
        )
        let folder = VaultV2Layout.folderPath(forRelativePath: conflict.relativePath)
        _ = try await store.createDocument(copyDoc, inFolder: folder)
        clearBaseline()
    }

    public func preserveUnresolvedConflictCopiesOnTermination(
        for conflictedDocumentIDs: Set<WritingDocumentID>,
        in project: WritingProject
    ) async throws {
        guard !conflictedDocumentIDs.isEmpty else { return }
        let manifest = try? await store.manifest()
        let entryByID = Dictionary(uniqueKeysWithValues: (manifest?.documents ?? []).map { ($0.id, $0) })
        for doc in project.documents where conflictedDocumentIDs.contains(doc.id) {
            let copyDoc = WritingDocument(
                id: WritingDocumentID(),
                title: "\(doc.title) (종료 시 로컬 보존본)",
                body: doc.body,
                kind: doc.kind
            )
            let folder = entryByID[doc.id]?.folderPath ?? ""
            _ = try await store.createDocument(copyDoc, inFolder: folder)
        }
        clearBaseline()
    }
}
