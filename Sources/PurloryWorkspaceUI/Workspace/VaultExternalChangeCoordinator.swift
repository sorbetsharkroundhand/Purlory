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

    /// Refreshes `localUnsavedBody` on unresolved conflicts from the latest in-memory project snapshot.
    package func refreshConflictedLocalBodies(from project: WritingProject) {
        var updated = false
        for idx in pendingConflicts.indices where pendingConflicts[idx].projectID == project.id {
            let existing = pendingConflicts[idx]
            guard let liveDoc = project.documents.first(where: { $0.id == existing.documentID }),
                  liveDoc.body != existing.localUnsavedBody
            else { continue }
            pendingConflicts[idx] = VaultV2Conflict(
                id: existing.id,
                projectID: existing.projectID,
                generation: existing.generation,
                documentID: existing.documentID,
                relativePath: existing.relativePath,
                localUnsavedBody: liveDoc.body,
                externalDiskBody: existing.externalDiskBody,
                baseContentHash: existing.baseContentHash,
                externalContentHash: existing.externalContentHash,
                isExternalDeletion: existing.isExternalDeletion
            )
            updated = true
        }
        _ = updated
    }

    /// Persists unresolved conflicts durably into the Vault's `.purlory/sync/external-conflicts.json`.
    package func persistPendingConflicts(to vaultStore: VaultV2Store) async {
        try? await vaultStore.saveExternalConflicts(pendingConflicts)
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
                guard let self, self.watchedProjectID == projectID, self.watchedGeneration == generation else { return }
                if self.syncedDiskHashes.isEmpty {
                    self.recordSyncedHashes(from: manifest)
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
                    self.handle(event, session: session)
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
                ProjectDocumentEdit(key: key, expectedBody: nil, body: payload.body),
            ])
            syncedDiskHashes[payload.documentID] = payload.contentHash
            lastReloadedDocumentID = payload.documentID

        case .conflict(let conflict):
            guard isCurrentScope(projectID: conflict.projectID, generation: conflict.generation, session: session) else {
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

        switch resolution {
        case .keepLocal:
            let localBody = session.document(conflict.documentID)?.body ?? conflict.localUnsavedBody
            if try await vaultStore.documentEntry(for: conflict.documentID) != nil {
                let saved = try await vaultStore.updateDocument(id: conflict.documentID, body: localBody)
                syncedDiskHashes[conflict.documentID] = saved.contentHash
            } else {
                let title = session.document(conflict.documentID)?.title
                    ?? VaultV2Layout.titleFromRelativePath(conflict.relativePath)
                let kind = session.document(conflict.documentID)?.kind
                    ?? VaultV2Layout.inferDocumentKind(forRelativePath: conflict.relativePath)
                let folderPath = VaultV2Layout.folderPath(forRelativePath: conflict.relativePath)
                let restoredDoc = WritingDocument(
                    id: conflict.documentID,
                    title: title,
                    body: localBody,
                    kind: kind
                )
                let saved = try await vaultStore.createDocument(restoredDoc, inFolder: folderPath)
                syncedDiskHashes[conflict.documentID] = saved.contentHash
            }

        case .acceptExternal:
            if conflict.isExternalDeletion, try await vaultStore.documentEntry(for: conflict.documentID) == nil {
                syncedDiskHashes.removeValue(forKey: conflict.documentID)
                session.removeExternallyDeletedDocument(conflict.documentID, projectID: conflict.projectID)
            } else {
                // Verify disk still matches the conflict's external hash before adopting, never rewriting disk bytes.
                let accepted = try await vaultStore.acceptExternalVersion(
                    id: conflict.documentID,
                    expectedContentHash: conflict.externalContentHash
                )
                if let accepted {
                    try session.applyDocumentEdits([
                        ProjectDocumentEdit(key: key, expectedBody: nil, body: conflict.externalDiskBody),
                    ])
                    syncedDiskHashes[conflict.documentID] = accepted.contentHash
                } else {
                    syncedDiskHashes.removeValue(forKey: conflict.documentID)
                    session.removeExternallyDeletedDocument(conflict.documentID, projectID: conflict.projectID)
                }
            }

        case .saveBothAsCopy(let copyTitle):
            let localBody = session.document(conflict.documentID)?.body ?? conflict.localUnsavedBody
            let kind = session.document(conflict.documentID)?.kind ?? .manuscript
            if conflict.isExternalDeletion {
                // External side was deleted (no remote body to duplicate); restore local version cleanly.
                if try await vaultStore.documentEntry(for: conflict.documentID) != nil {
                    let savedLocal = try await vaultStore.updateDocument(id: conflict.documentID, body: localBody)
                    syncedDiskHashes[conflict.documentID] = savedLocal.contentHash
                } else {
                    let title = session.document(conflict.documentID)?.title
                        ?? VaultV2Layout.titleFromRelativePath(conflict.relativePath)
                    let folderPath = VaultV2Layout.folderPath(forRelativePath: conflict.relativePath)
                    let savedLocal = try await vaultStore.createDocument(
                        WritingDocument(id: conflict.documentID, title: title, body: localBody, kind: kind),
                        inFolder: folderPath
                    )
                    syncedDiskHashes[conflict.documentID] = savedLocal.contentHash
                }
            } else {
                let sanitizedTitle = copyTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "Conflict Copy"
                    : copyTitle
                if let copyID = session.createDocument(title: sanitizedTitle, kind: kind) {
                    let copyKey = ProjectDocumentKey(projectID: conflict.projectID, documentID: copyID)
                    try session.applyDocumentEdits([
                        ProjectDocumentEdit(key: copyKey, expectedBody: nil, body: conflict.externalDiskBody),
                    ])
                    let savedLocal = try await vaultStore.updateDocument(id: conflict.documentID, body: localBody)
                    syncedDiskHashes[conflict.documentID] = savedLocal.contentHash
                    let copyDoc = WritingDocument(
                        id: copyID,
                        title: sanitizedTitle,
                        body: conflict.externalDiskBody,
                        kind: kind
                    )
                    let savedCopy = try await vaultStore.createDocument(copyDoc)
                    syncedDiskHashes[copyID] = savedCopy.contentHash
                }
            }
        }

        if let currentIndex = pendingConflicts.firstIndex(where: { $0.id == conflictID }) {
            pendingConflicts.remove(at: currentIndex)
        }
        try? await vaultStore.saveExternalConflicts(pendingConflicts)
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
