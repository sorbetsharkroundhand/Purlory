import Foundation
import PurloryFoundation

public enum ProjectPersistenceKind: Equatable, Sendable {
    case legacyProjectStore
    case vaultV2(URL)
}

public struct ProjectPersistenceSaveOutcome: Sendable {
    public let syncedDocumentHashes: [WritingDocumentID: String]
    public let manifest: VaultV2Manifest?
    public let usedIncrementalDocumentUpdate: Bool

    public init(
        syncedDocumentHashes: [WritingDocumentID: String] = [:],
        manifest: VaultV2Manifest? = nil,
        usedIncrementalDocumentUpdate: Bool = false
    ) {
        self.syncedDocumentHashes = syncedDocumentHashes
        self.manifest = manifest
        self.usedIncrementalDocumentUpdate = usedIncrementalDocumentUpdate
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
        excludedConflictedDocumentIDs: Set<WritingDocumentID>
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
            excludedConflictedDocumentIDs: []
        )
    }

    func preserveUnresolvedConflictCopiesOnTermination(
        for conflictedDocumentIDs: Set<WritingDocumentID>,
        in project: WritingProject
    ) async throws {}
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
        excludedConflictedDocumentIDs: Set<WritingDocumentID> = []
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

/// Primary persistence backed directly by plain-text `.md` Vault v2 (`VaultV2Store`), preserving
/// `#309` O(1) incremental body-only document updates and non-destructive CAS checks.
public actor VaultV2ProjectPersistence: ProjectPersistence {
    public nonisolated let kind: ProjectPersistenceKind
    public let store: VaultV2Store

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
            self.projectID = project.id
            self.title = project.title
            self.mode = project.mode
            self.trashedDocumentIDs = project.trashedDocumentIDs
            self.documentMetadata = project.documents.map {
                DocumentMeta(id: $0.id, title: $0.title, kind: $0.kind)
            }
            self.userData = project.userData
        }
    }

    private var lastSavedMetadata: MetadataSignature?
    private var lastSavedSources: [WritingDocumentID: DocumentSource] = [:]
    private var lastSyncedHashes: [WritingDocumentID: String] = [:]

    public init(store: VaultV2Store) {
        self.store = store
        self.kind = .vaultV2(store.vaultRoot)
    }

    public func seedBaseline(project: WritingProject, manifest: VaultV2Manifest) {
        lastSavedMetadata = MetadataSignature(project: project)
        lastSavedSources = Dictionary(
            uniqueKeysWithValues: project.documents.map { ($0.id, $0.source) }
        )
        lastSyncedHashes = Dictionary(
            uniqueKeysWithValues: manifest.documents.map { ($0.id, $0.contentHash) }
        )
    }

    public func clearBaseline() {
        lastSavedMetadata = nil
        lastSavedSources.removeAll(keepingCapacity: false)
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
        excludedConflictedDocumentIDs: Set<WritingDocumentID> = []
    ) async throws -> ProjectPersistenceSaveOutcome {
        let baselineHashes = expectedDocumentHashes ?? lastSyncedHashes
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
                return ProjectPersistenceSaveOutcome(
                    syncedDocumentHashes: lastSyncedHashes,
                    manifest: nil,
                    usedIncrementalDocumentUpdate: false
                )
            }

            do {
                var updatedHashes = lastSyncedHashes
                for doc in dirtyDocs {
                    let entry = try await store.updateDocument(
                        id: doc.id,
                        body: doc.body,
                        expectedBaseContentHash: baselineHashes[doc.id]
                    )
                    lastSavedSources[doc.id] = doc.source
                    updatedHashes[entry.id] = entry.contentHash
                }
                lastSyncedHashes = updatedHashes
                return ProjectPersistenceSaveOutcome(
                    syncedDocumentHashes: updatedHashes,
                    manifest: nil,
                    usedIncrementalDocumentUpdate: true
                )
            } catch ProjectStoreError.invalidManifest {
                clearBaseline()
            }
        }

        let manifest = try await store.save(
            project,
            expectedContentHashes: baselineHashes,
            allowDocumentRemovalIDs: allowDocumentRemovalIDs,
            skipOverwriteDocumentIDs: excludedConflictedDocumentIDs
        )
        let priorConflictedHashes = excludedConflictedDocumentIDs.reduce(into: [WritingDocumentID: String]()) { map, id in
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
            manifest: manifest,
            usedIncrementalDocumentUpdate: false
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
                    expectedBaseContentHash: baselineHashes[doc.id]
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
