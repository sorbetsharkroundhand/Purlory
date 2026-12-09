import Foundation
import Observation
import PurloryFoundation
import PurloryStorage

/// Minimal, conflict-free bridge connecting `VaultV2ExternalWatcher` events to `ProjectSession`.
///
/// Safety invariants:
/// - Strictly project-ID and generation scoped; stale events from prior sessions are ignored.
/// - Clean buffers auto-reload seamlessly.
/// - Dirty (unsaved) buffers NEVER get silently overwritten; conflicts are surfaced explicitly in
///   `pendingConflicts` and resolved non-destructively via `resolveConflict`.
@Observable
@MainActor
public final class VaultExternalChangeCoordinator {
    public private(set) var pendingConflicts: [VaultV2Conflict] = []
    public private(set) var lastReloadedDocumentID: WritingDocumentID?
    public private(set) var lastSecurityViolation: String?
    public private(set) var watchedProjectID: WritingProjectID?
    public private(set) var watchedGeneration: UInt64 = 0

    @ObservationIgnored private var watcher: VaultV2ExternalWatcher?
    @ObservationIgnored private var listenTask: Task<Void, Never>?

    public init() {}

    /// Explicitly binds this coordinator to a project/generation scope (useful for testing or external event pumps).
    public func bind(projectID: WritingProjectID, generation: UInt64) {
        watchedProjectID = projectID
        watchedGeneration = generation
        pendingConflicts.removeAll()
        lastSecurityViolation = nil
    }

    public func startWatching(
        vaultStore: VaultV2Store,
        session: ProjectSession,
        debounceInterval: Duration = .milliseconds(120)
    ) throws {
        stopWatching()
        guard let identity = session.runtimeIdentity else { return }

        let projectID = identity.key.projectID
        let generation = identity.generation
        bind(projectID: projectID, generation: generation)

        let watcher = try VaultV2ExternalWatcher(
            store: vaultStore,
            projectID: projectID,
            generation: generation,
            debounceInterval: debounceInterval,
            bufferStatesProvider: { [weak session] in
                await MainActor.run {
                    Self.captureBufferStates(from: session)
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
    }

    public func stopWatching() {
        listenTask?.cancel()
        listenTask = nil
        watcher?.stop()
        watcher = nil
    }

    /// Processes a single external change event against `session`, enforcing project/generation scope
    /// and non-destructive conflict preservation.
    public func handle(_ event: VaultV2ExternalChangeEvent, session: ProjectSession) {
        switch event {
        case .autoReload(let payload):
            guard isCurrentScope(projectID: payload.projectID, generation: payload.generation, session: session) else {
                return
            }
            guard session.savePhase != .dirty else {
                // Defensive double-check: if the editor became dirty between watcher snapshot and delivery,
                // escalate to a non-destructive conflict instead of overwriting unsaved edits.
                if let current = session.document(payload.documentID) {
                    let conflict = VaultV2Conflict(
                        projectID: payload.projectID,
                        generation: payload.generation,
                        documentID: payload.documentID,
                        relativePath: payload.relativePath,
                        localUnsavedBody: current.body,
                        externalDiskBody: payload.body,
                        baseContentHash: ProjectDigest.hash(Data(current.body.utf8)),
                        externalContentHash: payload.contentHash
                    )
                    upsertConflict(conflict)
                }
                return
            }
            let key = ProjectDocumentKey(projectID: payload.projectID, documentID: payload.documentID)
            try? session.applyDocumentEdits([
                ProjectDocumentEdit(key: key, expectedBody: nil, body: payload.body),
            ])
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
            // Newly created external documents are tracked in the vault manifest; session adoption is explicit.
            lastReloadedDocumentID = created.documentID

        case .documentDeleted(let deleted):
            guard isCurrentScope(projectID: deleted.projectID, generation: deleted.generation, session: session) else {
                return
            }
            pendingConflicts.removeAll { $0.documentID == deleted.documentID }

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
            _ = try await vaultStore.updateDocument(id: conflict.documentID, body: localBody)

        case .acceptExternal:
            try session.applyDocumentEdits([
                ProjectDocumentEdit(key: key, expectedBody: nil, body: conflict.externalDiskBody),
            ])
            _ = try await vaultStore.updateDocument(id: conflict.documentID, body: conflict.externalDiskBody)

        case .saveBothAsCopy(let copyTitle):
            let localBody = session.document(conflict.documentID)?.body ?? conflict.localUnsavedBody
            let kind = session.document(conflict.documentID)?.kind ?? .manuscript
            let sanitizedTitle = copyTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "Conflict Copy"
                : copyTitle
            if let copyID = session.createDocument(title: sanitizedTitle, kind: kind) {
                let copyKey = ProjectDocumentKey(projectID: conflict.projectID, documentID: copyID)
                try session.applyDocumentEdits([
                    ProjectDocumentEdit(key: copyKey, expectedBody: nil, body: conflict.externalDiskBody),
                ])
                _ = try await vaultStore.updateDocument(id: conflict.documentID, body: localBody)
                let copyDoc = WritingDocument(
                    id: copyID,
                    title: sanitizedTitle,
                    body: conflict.externalDiskBody,
                    kind: kind
                )
                _ = try await vaultStore.createDocument(copyDoc)
            }
        }

        pendingConflicts.remove(at: index)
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

    private static func captureBufferStates(from session: ProjectSession?) -> [WritingDocumentID: VaultV2EditorBufferState] {
        guard let session, let project = session.activeProject else { return [:] }
        var states: [WritingDocumentID: VaultV2EditorBufferState] = [:]
        let isDirty = session.savePhase == .dirty
        for doc in project.documents where !project.trashedDocumentIDs.contains(doc.id) {
            let hash = ProjectDigest.hash(Data(doc.body.utf8))
            if isDirty && doc.id == session.selectedDocumentID {
                states[doc.id] = .dirty(unsavedBody: doc.body, baseContentHash: hash)
            } else {
                states[doc.id] = .clean(knownContentHash: hash)
            }
        }
        return states
    }
}
