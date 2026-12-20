import Foundation
import Observation
import PurloryFoundation
import PurloryStorage

/// Minimal, conflict-free bridge connecting `VaultV2ExternalWatcher` events to `ProjectSession`.
///
/// Safety invariants:
/// - Strictly project-ID and generation scoped; stale events from prior sessions are ignored.
/// - Tracks last known synced disk hashes per document so non-selected dirty documents are protected
///   even after switching documents before autosave flushes.
/// - Clean buffers auto-reload seamlessly.
/// - Dirty (unsaved) buffers NEVER get silently overwritten; conflicts are surfaced explicitly in
///   `pendingConflicts` and resolved non-destructively via `resolveConflict`.
@Observable
@MainActor
public final class VaultExternalChangeCoordinator {
    public private(set) var pendingConflicts: [VaultV2Conflict] = []
    public private(set) var lastReloadedDocumentID: WritingDocumentID?
    public private(set) var lastSecurityViolation: String?
    public private(set) var watcherErrorMessage: String?
    public private(set) var watchedProjectID: WritingProjectID?
    public private(set) var watchedGeneration: UInt64 = 0

    @ObservationIgnored private var watcher: VaultV2ExternalWatcher?
    @ObservationIgnored private var listenTask: Task<Void, Never>?
    @ObservationIgnored private var baselineSyncTask: Task<Void, Never>?
    @ObservationIgnored private var syncedDiskHashes: [WritingDocumentID: String] = [:]

    public init() {}

    /// Explicitly binds this coordinator to a project/generation scope (useful for testing or external event pumps).
    public func bind(projectID: WritingProjectID, generation: UInt64) {
        if watchedProjectID != projectID || watchedGeneration != generation {
            pendingConflicts.removeAll()
            syncedDiskHashes.removeAll()
        }
        watchedProjectID = projectID
        watchedGeneration = generation
        lastSecurityViolation = nil
        watcherErrorMessage = nil
    }

    public func clearSecurityViolation() {
        lastSecurityViolation = nil
    }

    public func clearWatcherError() {
        watcherErrorMessage = nil
    }

    /// Returns a point-in-time snapshot of last known synced disk hashes keyed by document ID.
    public func syncedHashesSnapshot() -> [WritingDocumentID: String] {
        syncedDiskHashes
    }

    /// Records a non-destructive external conflict discovered by optimistic concurrency checks.
    public func recordConflict(_ conflict: VaultV2Conflict) {
        upsertConflict(conflict)
    }

    package private(set) var lastConflictBodyLookupCount: Int = 0
    package private(set) var lastConflictArrayVisitCount: Int = 0

    /// Refreshes `localUnsavedBody` on unresolved conflicts from the latest in-memory project snapshot
    /// using a single-pass ID index when conflicts exist (avoiding O(conflicts * documents) scans).
    package func refreshConflictedLocalBodies(from project: WritingProject) {
        lastConflictArrayVisitCount = 0
        guard !pendingConflicts.isEmpty else { return }
        let targetIDs = Set(pendingConflicts.compactMap { $0.projectID == project.id ? $0.documentID : nil })
        guard !targetIDs.isEmpty else { return }
        var bodyByID: [WritingDocumentID: String] = [:]
        bodyByID.reserveCapacity(targetIDs.count)
        var visited = 0
        for doc in project.documents {
            visited += 1
            if targetIDs.contains(doc.id) {
                bodyByID[doc.id] = doc.body
                if bodyByID.count == targetIDs.count { break }
            }
        }
        refreshConflictedLocalBodies(projectID: project.id, arrayVisitCount: visited) { bodyByID[$0] }
    }

    package func refreshConflictedLocalBodies(
        projectID: WritingProjectID,
        arrayVisitCount: Int = 0,
        bodyLookup: (WritingDocumentID) -> String?
    ) {
        lastConflictArrayVisitCount = arrayVisitCount
        var lookups = 0
        for idx in pendingConflicts.indices where pendingConflicts[idx].projectID == projectID {
            let existing = pendingConflicts[idx]
            lookups += 1
            guard let liveBody = bodyLookup(existing.documentID),
                  liveBody != existing.localUnsavedBody
            else { continue }
            pendingConflicts[idx] = VaultV2Conflict(
                id: existing.id,
                projectID: existing.projectID,
                generation: existing.generation,
                documentID: existing.documentID,
                relativePath: existing.relativePath,
                localUnsavedBody: liveBody,
                externalDiskBody: existing.externalDiskBody,
                baseContentHash: existing.baseContentHash,
                externalContentHash: existing.externalContentHash,
                isExternalDeletion: existing.isExternalDeletion
            )
        }
        lastConflictBodyLookupCount = lookups
    }

    /// Persists unresolved conflicts durably into the Vault's `.purlory/sync/external-conflicts.json`.
    /// Propagates all I/O and encoding errors so callers never report `.saved` when conflict prose failed to persist.
    package func persistPendingConflicts(to vaultStore: VaultV2Store) async throws {
        try await vaultStore.saveExternalConflicts(pendingConflicts)
    }

    /// Records the last known synced disk hashes from a verified Vault v2 manifest, preserving
    /// pre-conflict ancestor hashes for any currently unresolved conflicted documents.
    public func recordSyncedHashes(from manifest: VaultV2Manifest) {
        let conflictedByID = Dictionary(
            pendingConflicts.map { ($0.documentID, $0.baseContentHash) },
            uniquingKeysWith: { _, latest in latest }
        )
        var next = Dictionary(
            uniqueKeysWithValues: manifest.documents.map { ($0.id, $0.contentHash) }
        )
        for (docID, baseHash) in conflictedByID {
            next[docID] = baseHash
        }
        syncedDiskHashes = next
    }

    /// Records a single document's last known synced disk hash.
    public func recordSyncedHash(_ contentHash: String, for documentID: WritingDocumentID) {
        syncedDiskHashes[documentID] = contentHash
    }

    public func startWatching(
        vaultStore: VaultV2Store,
        session: ProjectSession,
        debounceInterval: Duration = .milliseconds(120)
    ) throws {
        stopWatching()
        watcherErrorMessage = nil
        guard let identity = session.runtimeIdentity else { return }

        let projectID = identity.key.projectID
        let generation = identity.generation
        bind(projectID: projectID, generation: generation)

        do {
            baselineSyncTask = Task { [weak self] in
                guard let manifest = try? await vaultStore.manifest(), !Task.isCancelled else { return }
                guard let self, watchedProjectID == projectID, watchedGeneration == generation else { return }
                if syncedDiskHashes.isEmpty {
                    recordSyncedHashes(from: manifest)
                }
            }

            let watcher = try VaultV2ExternalWatcher(
                store: vaultStore,
                projectID: projectID,
                generation: generation,
                debounceInterval: debounceInterval,
                bufferStatesProvider: { [weak self, weak session] in
                    await MainActor.run {
                        guard let self, let session else { return [:] }
                        return self.captureBufferStates(for: session)
                    }
                }
            )
            try watcher.start()
            self.watcher = watcher

            listenTask = Task { [weak self, weak session] in
                for await event in watcher.events {
                    guard !Task.isCancelled, let self, let session else { break }
                    handle(event, session: session)
                }
            }
        } catch {
            baselineSyncTask?.cancel()
            baselineSyncTask = nil
            watcherErrorMessage = error.localizedDescription
            throw error
        }
    }

    public func stopWatching() {
        baselineSyncTask?.cancel()
        baselineSyncTask = nil
        listenTask?.cancel()
        listenTask = nil
        watcher?.stop()
        watcher = nil
    }

    /// Computes per-document clean/dirty editor buffer states across ALL active documents in `session`.
    /// When the session has pending or in-flight saves, any document diverging from its last known synced
    /// disk hash (or all documents if no synced baseline is recorded yet) is reported `.dirty` with its
    /// last known synced hash as `baseContentHash`.
    public func captureBufferStates(for session: ProjectSession) -> [WritingDocumentID: VaultV2EditorBufferState] {
        guard let project = session.activeProject else { return [:] }
        var states: [WritingDocumentID: VaultV2EditorBufferState] = [:]
        let hasUnsavedOrInFlightEdits = session.savePhase == .dirty
            || session.savePhase == .saving
            || session.savePhase == .failed

        for doc in project.documents where !project.trashedDocumentIDs.contains(doc.id) {
            let inMemoryHash = ProjectDigest.hash(Data(doc.body.utf8))
            if hasUnsavedOrInFlightEdits {
                if let syncedHash = syncedDiskHashes[doc.id] {
                    if inMemoryHash != syncedHash {
                        states[doc.id] = .dirty(unsavedBody: doc.body, baseContentHash: syncedHash)
                    } else {
                        states[doc.id] = .clean(knownContentHash: syncedHash)
                    }
                } else {
                    // Baseline not seeded yet: protect every document while session is dirty/saving/failed.
                    // Unchanged files on disk short-circuit cleanly in VaultV2Store.reconcileMatchedEntry.
                    states[doc.id] = .dirty(unsavedBody: doc.body, baseContentHash: inMemoryHash)
                }
            } else {
                let knownHash = syncedDiskHashes[doc.id] ?? inMemoryHash
                if inMemoryHash != knownHash {
                    states[doc.id] = .dirty(unsavedBody: doc.body, baseContentHash: knownHash)
                } else {
                    states[doc.id] = .clean(knownContentHash: inMemoryHash)
                }
            }
        }
        return states
    }

    /// Processes a single external change event against `session`, enforcing project/generation scope
    /// and non-destructive conflict preservation.
    public func handle(_ event: VaultV2ExternalChangeEvent, session: ProjectSession) {
        switch event {
        case .autoReload(let payload):
            guard isCurrentScope(projectID: payload.projectID, generation: payload.generation, session: session) else {
                return
            }
            let isDirtySession = session.savePhase == .dirty
                || session.savePhase == .saving
                || session.savePhase == .failed
            if let current = session.document(payload.documentID) {
                let currentHash = ProjectDigest.hash(Data(current.body.utf8))
                if currentHash == payload.contentHash {
                    syncedDiskHashes[payload.documentID] = payload.contentHash
                    return
                }
                let syncedHash = syncedDiskHashes[payload.documentID]
                let divergesFromSynced = syncedHash.map { currentHash != $0 } ?? false
                if divergesFromSynced || (isDirtySession && syncedHash == nil) {
                    // Escalate to a non-destructive conflict rather than overwriting local edits.
                    let conflict = VaultV2Conflict(
                        projectID: payload.projectID,
                        generation: payload.generation,
                        documentID: payload.documentID,
                        relativePath: payload.relativePath,
                        localUnsavedBody: current.body,
                        externalDiskBody: payload.body,
                        baseContentHash: syncedHash ?? currentHash,
                        externalContentHash: payload.contentHash
                    )
                    upsertConflict(conflict)
                    return
                }
            }
            let key = ProjectDocumentKey(projectID: payload.projectID, documentID: payload.documentID)
            try? session.applyDocumentEdits([
                ProjectDocumentEdit(key: key, expectedBody: nil, body: payload.body)
            ])
            syncedDiskHashes[payload.documentID] = payload.contentHash
            lastReloadedDocumentID = payload.documentID

        case .conflict(let conflict):
            guard isCurrentScope(projectID: conflict.projectID, generation: conflict.generation, session: session)
            else {
                return
            }
            // Never overwrite unsaved editor buffer or disk file; record conflict for explicit writer decision.
            upsertConflict(conflict)

        case .documentCreated(let created):
            guard isCurrentScope(projectID: created.projectID, generation: created.generation, session: session) else {
                return
            }
            syncedDiskHashes[created.documentID] = created.contentHash
            lastReloadedDocumentID = created.documentID
            session.adoptExternalDocument(
                WritingDocument(
                    id: created.documentID,
                    title: created.title,
                    body: created.body,
                    kind: created.kind
                ),
                folderPath: created.folderPath,
                projectID: created.projectID
            )

        case .documentDeleted(let deleted):
            guard isCurrentScope(projectID: deleted.projectID, generation: deleted.generation, session: session) else {
                return
            }
            let isDirtySession = session.savePhase == .dirty
                || session.savePhase == .saving
                || session.savePhase == .failed
            if let current = session.document(deleted.documentID) {
                let currentHash = ProjectDigest.hash(Data(current.body.utf8))
                let syncedHash = syncedDiskHashes[deleted.documentID]
                if syncedHash.map({ currentHash != $0 }) ?? isDirtySession {
                    upsertConflict(VaultV2Conflict(
                        projectID: deleted.projectID,
                        generation: deleted.generation,
                        documentID: deleted.documentID,
                        relativePath: deleted.relativePath,
                        localUnsavedBody: current.body,
                        externalDiskBody: "",
                        baseContentHash: syncedHash ?? currentHash,
                        externalContentHash: ProjectDigest.hash(Data()),
                        isExternalDeletion: true
                    ))
                    return
                }
            }
            syncedDiskHashes.removeValue(forKey: deleted.documentID)
            pendingConflicts.removeAll { $0.documentID == deleted.documentID }
            session.removeExternallyDeletedDocument(deleted.documentID, projectID: deleted.projectID)

        case .documentMoved(let moved):
            guard isCurrentScope(projectID: moved.projectID, generation: moved.generation, session: session) else {
                return
            }
            let key = ProjectDocumentKey(projectID: moved.projectID, documentID: moved.documentID)
            session.renameDocument(key, to: moved.newTitle)

        case .securityViolation(let path, let reason):
            lastSecurityViolation = "\(path): \(reason)"
        }
    }

    /// Resolves a pending external edit conflict without silently losing either version.
    /// Re-verifies on-disk state against `conflict.externalContentHash` before mutating disk,
    /// creates & verifies conflict copies BEFORE overwriting the original `.md`, and propagates
    /// conflict-journal persistence errors instead of swallowing them.
    public func resolveConflict(
        _ conflictID: UUID,
        resolution: VaultV2ConflictResolution,
        vaultStore: VaultV2Store,
        session: ProjectSession
    ) async throws {
        guard let index = pendingConflicts.firstIndex(where: { $0.id == conflictID }) else { return }
        let conflict = pendingConflicts[index]
        guard let activeProject = session.activeProject, activeProject.id == conflict.projectID else {
            throw ProjectSessionError.staleRuntime
        }

        let key = ProjectDocumentKey(projectID: conflict.projectID, documentID: conflict.documentID)
        let localBody = session.document(conflict.documentID)?.body ?? conflict.localUnsavedBody
        var remainingConflicts = pendingConflicts
        remainingConflicts.removeAll { $0.id == conflictID }

        func refreshConflictAndRethrow(_ error: VaultV2OptimisticConflictError) async throws -> Never {
            let refreshed = VaultV2Conflict(
                id: conflict.id,
                projectID: conflict.projectID,
                generation: conflict.generation,
                documentID: conflict.documentID,
                relativePath: error.relativePath,
                localUnsavedBody: localBody,
                externalDiskBody: error.diskBody,
                baseContentHash: conflict.baseContentHash,
                externalContentHash: error.actualDiskHash,
                isExternalDeletion: error.isExternalDeletion
            )
            upsertConflict(refreshed)
            try? await vaultStore.removeExternalResolutionIntent(conflictID: conflictID)
            try? await vaultStore.saveExternalConflicts(pendingConflicts)
            throw error
        }

        // Step 0: Durably record resolution intent under .purlory/sync/ BEFORE mutating original or copy files
        // so sync-folder permission failures leave disk and journal untouched and retries reuse the same copy ID.
        let folderPath = VaultV2Layout.folderPath(forRelativePath: conflict.relativePath)
        let plannedCopyTitle: String
        switch resolution {
        case .saveBothAsCopy(let copyTitle):
            let trimmed = copyTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            plannedCopyTitle = trimmed.isEmpty ? "Conflict Copy" : trimmed
        case .keepLocal, .acceptExternal:
            plannedCopyTitle = ""
        }
        let existingIntent = try await vaultStore.loadExternalResolutionIntents()[conflictID]
        let deterministicCopyID: WritingDocumentID
        if let existingIntent {
            deterministicCopyID = existingIntent.plannedCopyDocumentID
        } else {
            let digest = ProjectDigest.hash(Data("purlory-ext-copy:\(conflictID.uuidString.lowercased())".utf8))
            let hex = Array(digest.prefix(32))
            let formatted = "\(String(hex[0 ..< 8]))-\(String(hex[8 ..< 12]))-\(String(hex[12 ..< 16]))-\(String(hex[16 ..< 20]))-\(String(hex[20 ..< 32]))"
            deterministicCopyID = WritingDocumentID(rawValue: UUID(uuidString: formatted) ?? UUID())
        }
        let existingCopyOnDisk = try await vaultStore.documentEntry(for: deterministicCopyID)
        let resolvedCopyTitle: String = if existingCopyOnDisk != nil,
                                           let existingTitle = existingIntent?.plannedCopyTitle,
                                           !existingTitle.isEmpty {
            existingTitle
        } else {
            plannedCopyTitle
        }
        let intent = VaultV2Store.ExternalResolutionIntent(
            conflictID: conflictID,
            documentID: conflict.documentID,
            plannedCopyDocumentID: deterministicCopyID,
            plannedCopyTitle: resolvedCopyTitle,
            plannedCopyFolderPath: folderPath,
            expectedExternalContentHash: conflict.externalContentHash,
            completedStage: "prepared"
        )
        try await vaultStore.saveExternalResolutionIntent(intent)

        switch resolution {
        case .keepLocal:
            do {
                try await vaultStore.verifyDiskMatchesConflict(conflict)
                let saved: VaultV2DocumentEntry
                if conflict.isExternalDeletion {
                    let title = session.document(conflict.documentID)?.title
                        ?? VaultV2Layout.titleFromRelativePath(conflict.relativePath)
                    let kind = session.document(conflict.documentID)?.kind
                        ?? VaultV2Layout.inferDocumentKind(forRelativePath: conflict.relativePath)
                    saved = try await vaultStore.restoreDeletedDocument(
                        id: conflict.documentID,
                        title: title,
                        body: localBody,
                        kind: kind,
                        folderPath: folderPath
                    )
                } else {
                    saved = try await vaultStore.updateDocument(
                        id: conflict.documentID,
                        body: localBody,
                        expectedBaseContentHash: conflict.externalContentHash
                    )
                }
                try await vaultStore.saveExternalConflicts(remainingConflicts)
                syncedDiskHashes[conflict.documentID] = saved.contentHash
                pendingConflicts = remainingConflicts
                try await vaultStore.removeExternalResolutionIntent(conflictID: conflictID)
            } catch let conflictError as VaultV2OptimisticConflictError {
                try await refreshConflictAndRethrow(conflictError)
            }

        case .acceptExternal:
            if conflict.isExternalDeletion, try await vaultStore.documentEntry(for: conflict.documentID) == nil {
                do {
                    try await vaultStore.verifyDiskMatchesConflict(conflict)
                } catch let conflictError as VaultV2OptimisticConflictError {
                    try await refreshConflictAndRethrow(conflictError)
                }
                try await vaultStore.saveExternalConflicts(remainingConflicts)
                syncedDiskHashes.removeValue(forKey: conflict.documentID)
                session.removeExternallyDeletedDocument(conflict.documentID, projectID: conflict.projectID)
                pendingConflicts = remainingConflicts
                try await vaultStore.removeExternalResolutionIntent(conflictID: conflictID)
            } else {
                // Verify disk still matches the conflict's external hash and deletion state before adopting,
                // never rewriting disk bytes and never confusing an empty file with deletion.
                let accepted = try await vaultStore.acceptExternalVersion(
                    id: conflict.documentID,
                    expectedContentHash: conflict.externalContentHash,
                    expectDeletion: conflict.isExternalDeletion
                )
                try await vaultStore.saveExternalConflicts(remainingConflicts)
                if let accepted {
                    try session.applyDocumentEdits([
                        ProjectDocumentEdit(key: key, expectedBody: nil, body: conflict.externalDiskBody)
                    ])
                    syncedDiskHashes[conflict.documentID] = accepted.contentHash
                } else {
                    syncedDiskHashes.removeValue(forKey: conflict.documentID)
                    session.removeExternallyDeletedDocument(conflict.documentID, projectID: conflict.projectID)
                }
                pendingConflicts = remainingConflicts
                try await vaultStore.removeExternalResolutionIntent(conflictID: conflictID)
            }

        case .saveBothAsCopy:
            let kind = session.document(conflict.documentID)?.kind ?? .manuscript
            do {
                // Step 1: Verify disk has NOT changed a second time before touching any file.
                try await vaultStore.verifyDiskMatchesConflict(conflict)
                if conflict.isExternalDeletion {
                    // External side was deleted (no remote body to duplicate); restore local version cleanly.
                    let title = session.document(conflict.documentID)?.title
                        ?? VaultV2Layout.titleFromRelativePath(conflict.relativePath)
                    let savedLocal = try await vaultStore.restoreDeletedDocument(
                        id: conflict.documentID,
                        title: title,
                        body: localBody,
                        kind: kind,
                        folderPath: folderPath
                    )
                    try await vaultStore.saveExternalConflicts(remainingConflicts)
                    syncedDiskHashes[conflict.documentID] = savedLocal.contentHash
                    pendingConflicts = remainingConflicts
                    try await vaultStore.removeExternalResolutionIntent(conflictID: conflictID)
                } else {
                    let copyDoc = WritingDocument(
                        id: intent.plannedCopyDocumentID,
                        title: intent.plannedCopyTitle,
                        body: conflict.externalDiskBody,
                        kind: kind
                    )
                    // Step 2: Materialize or reuse unmodified external copy FIRST before mutating original.
                    let savedCopy: VaultV2DocumentEntry
                    let didCreateCopy: Bool
                    if let existingCopy = try await vaultStore.documentEntry(for: copyDoc.id) {
                        let existingProject = try await vaultStore.load()
                        guard let loadedCopy = existingProject.documents.first(where: { $0.id == copyDoc.id }),
                              ProjectDigest.hash(Data(loadedCopy.body.utf8)) == ProjectDigest
                              .hash(Data(conflict.externalDiskBody.utf8)) else {
                            throw VaultSyncPolicyError.invalidSyncState(
                                "Existing conflict copy \(existingCopy.relativePath) was modified externally."
                            )
                        }
                        savedCopy = existingCopy
                        didCreateCopy = false
                    } else {
                        savedCopy = try await vaultStore.createDocument(copyDoc, inFolder: folderPath)
                        didCreateCopy = true
                    }

                    // Step 3 & 4: Update original with CAS and persist conflict removal inside the same
                    // rollback scope so late journal failures restore both original and copy cleanly.
                    let savedLocal: VaultV2DocumentEntry
                    var didUpdateOriginal = false
                    var writtenLocalEntry: VaultV2DocumentEntry?
                    do {
                        savedLocal = try await vaultStore.updateDocument(
                            id: conflict.documentID,
                            body: localBody,
                            expectedBaseContentHash: conflict.externalContentHash
                        )
                        didUpdateOriginal = true
                        writtenLocalEntry = savedLocal
                        try await vaultStore.saveExternalConflicts(remainingConflicts)
                    } catch {
                        var rollbackNotes: [String] = []
                        if didUpdateOriginal, let writtenLocalEntry {
                            let originalTitle = session.document(conflict.documentID)?.title
                                ?? VaultV2Layout.titleFromRelativePath(conflict.relativePath)
                            do {
                                _ = try await vaultStore.upsertDocumentIfMatches(
                                    id: conflict.documentID,
                                    title: originalTitle,
                                    body: conflict.externalDiskBody,
                                    kind: kind,
                                    folderPath: folderPath,
                                    expectation: .init(
                                        relativePath: writtenLocalEntry.relativePath,
                                        fileIdentity: writtenLocalEntry.fileIdentity,
                                        contentHash: writtenLocalEntry.contentHash
                                    )
                                )
                            } catch let restoreErr {
                                rollbackNotes.append("Original restore failed: \(restoreErr.localizedDescription)")
                            }
                        }
                        // Only delete a just-created copy when BOTH original is still unmodified AND
                        // the copy's path, POSIX file identity, and SHA-256 bytes still match creation.
                        let originalSafe: Bool
                        do {
                            try await vaultStore.verifyDiskMatchesConflict(conflict)
                            originalSafe = true
                        } catch {
                            originalSafe = false
                        }
                        if originalSafe, didCreateCopy {
                            do {
                                let deleted = try await vaultStore.deleteUnmodifiedDocumentCopyIfMatches(
                                    id: savedCopy.id,
                                    expectedRelativePath: savedCopy.relativePath,
                                    expectedFileIdentity: savedCopy.fileIdentity,
                                    expectedContentHash: savedCopy.contentHash
                                )
                                if !deleted {
                                    rollbackNotes.append("Preserved externally edited copy \(savedCopy.relativePath)")
                                }
                            } catch let copyErr {
                                rollbackNotes.append("Copy rollback failed: \(copyErr.localizedDescription)")
                            }
                        }
                        if !rollbackNotes.isEmpty {
                            throw VaultSyncPolicyError.invalidSyncState(
                                "\(error.localizedDescription) | Rollback issues: \(rollbackNotes.joined(separator: "; "))"
                            )
                        }
                        throw error
                    }

                    session.adoptExternalDocument(copyDoc, folderPath: folderPath, projectID: conflict.projectID)
                    syncedDiskHashes[conflict.documentID] = savedLocal.contentHash
                    syncedDiskHashes[copyDoc.id] = savedCopy.contentHash
                    pendingConflicts = remainingConflicts
                    try await vaultStore.removeExternalResolutionIntent(conflictID: conflictID)
                }
            } catch let conflictError as VaultV2OptimisticConflictError {
                try await refreshConflictAndRethrow(conflictError)
            }
        }

        pendingConflicts = remainingConflicts
    }

    /// Removes orphaned resolution intents whose conflict IDs are already absent from
    /// `external-conflicts.json`, surfacing any read/delete failure cleanly.
    public func reconcileCompletedExternalIntents(vaultStore: VaultV2Store) async throws {
        let intents = try await vaultStore.loadExternalResolutionIntents()
        guard !intents.isEmpty else { return }
        let activeIDs = Set((try await vaultStore.loadExternalConflicts()).map(\.id))
        for conflictID in intents.keys where !activeIDs.contains(conflictID) {
            try await vaultStore.removeExternalResolutionIntent(conflictID: conflictID)
        }
    }

    // MARK: - Helpers

    private func isCurrentScope(
        projectID: WritingProjectID,
        generation: UInt64,
        session: ProjectSession
    ) -> Bool {
        guard let active = session.activeProject, active.id == projectID else { return false }
        guard watchedProjectID == projectID, watchedGeneration == generation else { return false }
        return true
    }

    private func upsertConflict(_ conflict: VaultV2Conflict) {
        if let existingIndex = pendingConflicts.firstIndex(where: { $0.documentID == conflict.documentID }) {
            pendingConflicts[existingIndex] = conflict
        } else {
            pendingConflicts.append(conflict)
        }
    }
}
