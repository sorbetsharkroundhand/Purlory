import AppKit
import Foundation
import Observation
import PurloryFoundation
import PurloryIntelligence
import PurloryStorage

/// Unified workspace owner bridging Vault v2 plain-text storage, FSEvents external-edit conflict
/// reconciliation, CloudKit multi-device sync policy, and GitHub remote backup across
/// `WorkspaceSurface`, `SettingsView`, and `PurloryCommands`.
///
/// Safety invariants:
/// - 100% offline local-only default: initializing this runtime performs zero network, CloudKit,
///   or Keychain I/O.
/// - Non-destructive migration: v1 project bundles are never modified in place and prior runtime
///   state is preserved if migration or activation fails.
/// - Mutual exclusion: external folders (`ownership == .externalFolder`) can never enable
///   `.managedCloudKit` sync.
@Observable
@MainActor
public final class VaultWorkspaceRuntime {
    let remoteBackup = ProjectRemoteBackupController()
    public let externalChanges = VaultExternalChangeCoordinator()
    public let storageLocation: PurloryStorageLocation

    public private(set) var boundProjectID: WritingProjectID?
    public private(set) var activeVaultURL: URL?
    public private(set) var activeVaultStore: VaultV2Store?
    public private(set) var ownership: VaultStorageOwnership?
    public private(set) var syncCoordinator: VaultSyncCoordinator?
    public private(set) var lastMigrationReport: VaultV2MigrationReport?
    public private(set) var isBusy = false
    public private(set) var lastStatusMessage: String?
    public private(set) var lastErrorMessage: String?

    private struct MirroredMetadataSignature: Equatable {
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

    public private(set) var activePersistence: VaultV2ProjectPersistence?
    @ObservationIgnored private let knowledgeSidecars: KnowledgeSidecarRepository?
    @ObservationIgnored private let cloudKitTransportFactory: (@Sendable () -> any VaultCloudKitSyncTransport)?
    @ObservationIgnored private weak var boundSession: ProjectSession?
    @ObservationIgnored private var activeSecurityScopedURL: URL?
    @ObservationIgnored private var attachedActivationEpoch: UInt64?
    @ObservationIgnored private var attachTask: Task<Void, Never>?
    @TaskLocal private static var activeSyncRuntimeID: ObjectIdentifier?
    @ObservationIgnored private var activeCloudKitSyncTask: Task<Void, Never>?
    @ObservationIgnored private var followUpCloudKitSyncSession: ProjectSession?
    @ObservationIgnored private var lastCommitConflictBodies: (
        projectID: WritingProjectID,
        epoch: UInt64,
        persistenceID: ObjectIdentifier
    )?
    @ObservationIgnored private var lastMirroredMetadata: MirroredMetadataSignature?
    @ObservationIgnored private var lastMirroredSources: [WritingDocumentID: DocumentSource] = [:]
    @ObservationIgnored private(set) var fullMirrorCount = 0
    @ObservationIgnored private(set) var incrementalMirrorCount = 0
    @ObservationIgnored package private(set) var lastRuntimeConflictLookupCount = 0
    @ObservationIgnored private(set) var mirroredBaselineBuildCount = 0
    @ObservationIgnored private(set) var lastIncrementalUpdatedHashCount = 0

    public init(
        storageLocation: PurloryStorageLocation = .standard,
        knowledgeSidecars: KnowledgeSidecarRepository? = nil,
        cloudKitTransportFactory: (@Sendable () -> any VaultCloudKitSyncTransport)? = nil
    ) {
        self.storageLocation = storageLocation
        self.knowledgeSidecars = knowledgeSidecars
        self.cloudKitTransportFactory = cloudKitTransportFactory
    }

    deinit {
        activeSecurityScopedURL?.stopAccessingSecurityScopedResource()
    }

    public var pendingExternalConflictCount: Int {
        externalChanges.pendingConflicts.count
    }

    public var pendingCloudKitConflictCount: Int {
        syncCoordinator?.cloudKitConflicts.count ?? 0
    }

    public var hasPendingConflicts: Bool {
        pendingExternalConflictCount > 0 || pendingCloudKitConflictCount > 0
    }

    public var shouldShowConflictBanner: Bool {
        hasPendingConflicts
            || externalChanges.lastSecurityViolation != nil
            || externalChanges.watcherErrorMessage != nil
    }

    /// Reconciles runtime ownership whenever the active project changes.
    /// Detaches any stale Vault v2 store and watcher if the session switched to another project,
    /// and re-attaches when `session` already adopted a `VaultV2ProjectPersistence` (e.g. cold restart
    /// or switching back to a Vault via Recent Projects).
    public func reconcileActiveProject(session: ProjectSession) {
        let currentID = session.projectPresentation?.id
        let adoptedPersistence = session.activePersistence as? VaultV2ProjectPersistence
        let adoptedVaultURL = adoptedPersistence?.store.vaultRoot
        let needsAttach = adoptedPersistence != nil
            && (
                activeVaultStore == nil
                    || activeVaultURL != adoptedVaultURL
                    || boundProjectID != currentID
                    || activePersistence !== adoptedPersistence
                    || attachedActivationEpoch != session.activationEpoch
            )

        if currentID != boundProjectID {
            if boundProjectID != nil {
                detachVaultOnly()
            }
            boundProjectID = currentID
            remoteBackup.refresh(session: session)
        }

        if needsAttach {
            attachTask?.cancel()
            attachTask = Task { @MainActor [weak self, weak session] in
                guard !Task.isCancelled, let self, let session else { return }
                await attachIfAdopted(session: session)
            }
        } else if adoptedPersistence == nil {
            attachTask?.cancel()
            attachTask = nil
        }
    }

    /// Binds watchers, conflict hooks, sync policy, and intelligence sidecar persistence when
    /// `session` has already adopted a `VaultV2ProjectPersistence` (e.g., via cold-start `bootstrap()`,
    /// `resume()`, or `activateProject(id:)`). Safe to call repeatedly; no-ops if already attached
    /// to the exact persistence instance and activation epoch.
    public func attachIfAdopted(session: ProjectSession) async {
        guard let vaultPersistence = session.activePersistence as? VaultV2ProjectPersistence,
              let project = session.activeProject
        else { return }
        let expectedEpoch = session.activationEpoch
        let store = vaultPersistence.store
        if boundProjectID == project.id,
           activeVaultStore != nil,
           activeVaultURL == store.vaultRoot,
           activePersistence === vaultPersistence,
           attachedActivationEpoch == expectedEpoch {
            return
        }
        do {
            let manifest = try await store.manifest()
            guard !Task.isCancelled,
                  session.activationEpoch == expectedEpoch,
                  session.activeProject?.id == project.id,
                  (session.activePersistence as? VaultV2ProjectPersistence) === vaultPersistence
            else { return }
            let persistedConflicts = try await store.loadExternalConflicts()
            do {
                try await externalChanges.reconcileCompletedExternalIntents(vaultStore: store)
            } catch {
                lastErrorMessage = error.localizedDescription
            }
            guard !Task.isCancelled,
                  session.activationEpoch == expectedEpoch,
                  session.activeProject?.id == project.id,
                  (session.activePersistence as? VaultV2ProjectPersistence) === vaultPersistence
            else { return }
            let persistedCloudKitConflicts = try await store.loadCloudKitConflicts()
            guard !Task.isCancelled,
                  session.activationEpoch == expectedEpoch,
                  session.activeProject?.id == project.id,
                  (session.activePersistence as? VaultV2ProjectPersistence) === vaultPersistence
            else { return }
            await knowledgeSidecars?.registerPersistence(vaultPersistence, for: project.id)
            guard !Task.isCancelled,
                  session.activationEpoch == expectedEpoch,
                  session.activeProject?.id == project.id,
                  (session.activePersistence as? VaultV2ProjectPersistence) === vaultPersistence
            else {
                if session.activeProject?.id != project.id {
                    await knowledgeSidecars?.registerPersistence(nil, for: project.id)
                }
                return
            }
            let resolvedOwnership = inferredOwnership(for: store.vaultRoot)
            let initialPolicy: VaultSyncPolicy = resolvedOwnership == .externalFolder
                ? .externalFolder()
                : .localOnly(ownership: .purloryManaged)
            attachVault(
                store: store,
                vaultURL: store.vaultRoot,
                projectID: project.id,
                ownership: resolvedOwnership,
                initialPolicy: initialPolicy,
                manifest: manifest,
                persistence: vaultPersistence,
                session: session,
                mirroredProject: project,
                securityScopedURL: nil,
                activationEpoch: expectedEpoch,
                initialCloudKitConflicts: persistedCloudKitConflicts
            )
            restorePersistedConflicts(persistedConflicts)
        } catch {
            guard !Task.isCancelled,
                  session.activationEpoch == expectedEpoch,
                  session.activeProject?.id == project.id
            else { return }
            lastErrorMessage = error.localizedDescription
        }
    }

    /// Resolves whether `vaultURL` lives inside Purlory's managed vaults directory or is an external folder.
    public func inferredOwnership(for vaultURL: URL) -> VaultStorageOwnership {
        let managedRoot = storageLocation.vaultsDirectory.standardizedFileURL.resolvingSymlinksInPath().path
        let candidateParent = vaultURL.standardizedFileURL.deletingLastPathComponent().resolvingSymlinksInPath().path
        let candidatePath = (candidateParent as NSString).appendingPathComponent(vaultURL.lastPathComponent)
        if candidatePath == managedRoot || candidatePath.hasPrefix(managedRoot + "/") {
            return .purloryManaged
        }
        return .externalFolder
    }

    /// Performs a verified, non-destructive v1 -> Vault v2 copy migration for the active project.
    /// Leaves v1 untouched and preserves prior state on failure.
    @discardableResult
    public func migrateActiveProjectToVaultV2(
        session: ProjectSession,
        destinationURL: URL,
        activationRegistryURL: URL? = nil
    ) async throws -> VaultV2MigrationReport {
        guard let activeProject = session.activeProject else {
            throw ProjectSessionError.staleRuntime
        }
        guard !isBusy else {
            throw ProjectSessionError.transitionInProgress
        }
        isBusy = true
        lastErrorMessage = nil
        lastStatusMessage = nil
        defer { isBusy = false }

        do {
            try await session.saveNow()
            let migratedProject = session.activeProject ?? activeProject
            let registryURL = activationRegistryURL ?? defaultActivationRecordURL(for: activeProject.id)
            let report = try await VaultV2Migrator.migrate(
                projectID: activeProject.id,
                from: session.store,
                to: destinationURL,
                activationRegistryURL: registryURL
            )
            let resolvedOwnership = inferredOwnership(for: report.destinationURL)
            let store = VaultV2Store(vaultRoot: report.destinationURL)
            let manifest = try await store.manifest()
            let persistence = VaultV2ProjectPersistence(store: store)
            await persistence.seedBaseline(project: migratedProject, manifest: manifest)
            let catalog = try await store.assetCatalog()
            try await session.adoptPersistence(
                persistence,
                project: migratedProject,
                catalog: catalog,
                beforeAdoption: {
                    try session.vaultRegistry.recordActiveVault(
                        projectID: activeProject.id,
                        vaultURL: report.destinationURL,
                        ownership: resolvedOwnership,
                        createSecurityBookmark: resolvedOwnership == .externalFolder
                    )
                }
            )
            await knowledgeSidecars?.registerPersistence(persistence, for: activeProject.id)

            attachVault(
                store: store,
                vaultURL: report.destinationURL,
                projectID: activeProject.id,
                ownership: resolvedOwnership,
                initialPolicy: .localOnly(ownership: resolvedOwnership),
                manifest: manifest,
                persistence: persistence,
                session: session,
                mirroredProject: migratedProject,
                securityScopedURL: nil,
                activationEpoch: session.activationEpoch
            )
            lastMigrationReport = report
            lastStatusMessage = "평문 보관함(Vault v2)으로 안전하게 복사했습니다 (\(report.documentCount)개 문서)."
            return report
        } catch {
            lastErrorMessage = error.localizedDescription
            throw error
        }
    }

    /// Opens an existing Vault v2 folder, validates path safety and `.purlory/project.json`,
    /// adopts its project into `session`, and attaches external/managed sync policy cleanly.
    public func openVaultV2(
        at vaultURL: URL,
        session: ProjectSession,
        keepSecurityScope: Bool = false
    ) async throws {
        try await openVaultV2(at: vaultURL, session: session, keepSecurityScope: keepSecurityScope, review: nil)
    }

    func openVaultV2(at vaultURL: URL, session: ProjectSession, keepSecurityScope: Bool,
                     review: ImportPreview?) async throws {
        guard !isBusy else {
            throw ProjectSessionError.transitionInProgress
        }
        isBusy = true
        lastErrorMessage = nil
        lastStatusMessage = nil
        defer { isBusy = false }

        let scoped = keepSecurityScope && vaultURL.startAccessingSecurityScopedResource()
        do {
            // Single transition: fires `willTransition` ONCE to flush active Hangul IME composition,
            // reconciles disk baseline, writes vault registry, and adopts the project without a second
            // `willTransition` window that could commit newer text against a stale snapshot.
            let canonical = try VaultV2RegistryStore.canonicalVaultURLPreservingLeaf(vaultURL)
            let store = VaultV2Store(vaultRoot: canonical)
            let resolvedOwnership = inferredOwnership(for: store.vaultRoot)

            struct OpenPayload: Sendable {
                let manifest: VaultV2Manifest
                let project: WritingProject
                let persistence: VaultV2ProjectPersistence
                let persistedConflicts: [VaultV2Conflict]
                let persistedCloudKitConflicts: [VaultCloudKitConflict]
            }

            let payload = try await session.performSingleTransitionOpenAndAdopt(
                load: {
                    if let review {
                        guard review.url == vaultURL, review.kind == .vault, review.reviewedID != nil else {
                            throw ImportPreview.Failure.changed
                        }
                        try await review.validate()
                    }
                    let openResult = try await store.reconcileDiskBaselineOnOpen(expectedProjectID: review?.reviewedID)
                    let ckConflicts = try await store.loadCloudKitConflicts()
                    let persistence = VaultV2ProjectPersistence(store: store)
                    await persistence.seedBaseline(project: openResult.project, manifest: openResult.manifest)
                    let catalog = try await store.assetCatalog()
                    return (
                        persistence: persistence,
                        project: openResult.project,
                        catalog: catalog,
                        restoredConflictIDs: openResult.allConflictedDocumentIDs,
                        extra: OpenPayload(
                            manifest: openResult.manifest,
                            project: openResult.project,
                            persistence: persistence,
                            persistedConflicts: openResult.persistedConflicts,
                            persistedCloudKitConflicts: ckConflicts
                        )
                    )
                },
                beforeAdoption: { _, loadedProject in
                    try session.vaultRegistry.recordActiveVault(
                        projectID: loadedProject.id,
                        vaultURL: store.vaultRoot,
                        ownership: resolvedOwnership,
                        createSecurityBookmark: keepSecurityScope || resolvedOwnership == .externalFolder
                    )
                }
            )
            await knowledgeSidecars?.registerPersistence(payload.persistence, for: payload.project.id)
            let initialPolicy: VaultSyncPolicy = resolvedOwnership == .externalFolder
                ? .externalFolder()
                : .localOnly(ownership: .purloryManaged)

            attachVault(
                store: store,
                vaultURL: store.vaultRoot,
                projectID: payload.project.id,
                ownership: resolvedOwnership,
                initialPolicy: initialPolicy,
                manifest: payload.manifest,
                persistence: payload.persistence,
                session: session,
                mirroredProject: payload.project,
                securityScopedURL: scoped ? vaultURL : nil,
                activationEpoch: session.activationEpoch,
                initialCloudKitConflicts: payload.persistedCloudKitConflicts
            )
            restorePersistedConflicts(payload.persistedConflicts)
            lastStatusMessage = "평문 보관함 ‘\(payload.project.title)’을 열었습니다 (\(payload.manifest.documents.count)개 문서)."
        } catch {
            if scoped {
                vaultURL.stopAccessingSecurityScopedResource()
            }
            lastErrorMessage = error.localizedDescription
            throw error
        }
    }

    /// Updates the active Vault v2 sync policy while strictly enforcing CloudKit vs external-folder mutual exclusion.
    public func updateSyncPolicy(_ newPolicy: VaultSyncPolicy, session: ProjectSession? = nil) throws {
        guard let syncCoordinator else {
            throw VaultSyncPolicyError.missingVaultManifest
        }
        lastErrorMessage = nil
        do {
            try syncCoordinator.updatePolicy(newPolicy)
            if newPolicy.allowsExternalFolderSync {
                if let store = activeVaultStore, let session {
                    try externalChanges.startWatching(vaultStore: store, session: session)
                }
            } else {
                externalChanges.stopWatching()
            }
            switch newPolicy.mode {
            case .localOnly:
                lastStatusMessage = "로컬 전용(오프라인) 모드로 전환했습니다."
            case .managedCloudKit:
                lastStatusMessage = "iCloud 다기기 동기화(CloudKit)가 활성화되었습니다."
            case .externalFolder:
                lastStatusMessage = "외부 폴더 실시간 감시(FSEvents)가 활성화되었습니다."
            }
        } catch {
            lastErrorMessage = error.localizedDescription
            throw error
        }
    }

    /// Retries starting external FSEvents watching after an earlier permission/path failure.
    public func retryExternalWatcher(session: ProjectSession) {
        guard let store = activeVaultStore,
              syncCoordinator?.policy.allowsExternalFolderSync == true
        else { return }
        lastErrorMessage = nil
        do {
            try externalChanges.startWatching(vaultStore: store, session: session)
            lastStatusMessage = "외부 폴더 실시간 감시(FSEvents)를 다시 시작했습니다."
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    /// Runs an explicit CloudKit sync pass for Purlory-managed vaults when `.managedCloudKit` is enabled.
    /// Completely inert in `.localOnly` mode. Concurrent calls coalesce onto the active sync and schedule
    /// a follow-up pass so newly flushed/purged changes are re-evaluated after in-flight reconciliation.
    public func syncCloudKitNow(session: ProjectSession) async {
        // Avoid self-deadlock when a hook or nested observer re-enters syncCloudKitNow
        // on the same runtime; schedule a follow-up reconciliation pass instead.
        if Self.activeSyncRuntimeID == ObjectIdentifier(self) {
            followUpCloudKitSyncSession = session
            return
        }
        if let activeTask = activeCloudKitSyncTask {
            followUpCloudKitSyncSession = session
            await activeTask.value
            return
        }
        let runtimeID = ObjectIdentifier(self)
        let task = Task { @MainActor [weak self] in
            await Self.$activeSyncRuntimeID.withValue(runtimeID) {
                var nextSession: ProjectSession? = session
                while let current = nextSession {
                    guard let self else { break }
                    self.followUpCloudKitSyncSession = nil
                    await self.performCloudKitSyncPass(session: current)
                    nextSession = self.followUpCloudKitSyncSession
                }
            }
        }
        activeCloudKitSyncTask = task
        await task.value
        if activeCloudKitSyncTask == task {
            activeCloudKitSyncTask = nil
        }
    }

    private func performCloudKitSyncPass(session: ProjectSession) async {
        guard let syncCoordinator else { return }
        guard syncCoordinator.policy.allowsCloudKitSync else {
            await syncCoordinator.syncCloudKitNow()
            return
        }
        lastErrorMessage = nil

        // Always flush pending/dirty editor edits AND uncommitted Hangul IME marked text
        // BEFORE reading or pushing Vault v2 files.
        if session.phase == .ready, session.activeProject != nil, !session.isTransitioning {
            do {
                try await session.saveNow()
            } catch {
                lastErrorMessage = error.localizedDescription
                return
            }
        }

        await mirrorSavedProjectIfAttached(session: session)
        if hasPendingConflicts || lastErrorMessage != nil {
            return
        }

        let preSyncProject = session.activeProject
        let preSyncSources = Dictionary(
            uniqueKeysWithValues: (preSyncProject?.documents ?? []).map { ($0.id, $0.source) }
        )
        let preSyncManifestEntries: [WritingDocumentID: VaultV2DocumentEntry] = if let store = activeVaultStore,
                                                                                   let preManifest = try? await store
                                                                                   .manifest() {
            Dictionary(uniqueKeysWithValues: preManifest.documents.map { ($0.id, $0) })
        } else {
            [:]
        }

        let purgeScope = session.beginSyncPurgeScope()
        defer { session.endSyncPurgeScope(purgeScope) }
        await syncCoordinator.syncCloudKitNow()
        if let err = syncCoordinator.lastErrorMessage {
            lastErrorMessage = err
        } else if let store = activeVaultStore {
            await reloadSessionFromVaultIfNeeded(
                store: store,
                session: session,
                preSyncSources: preSyncSources,
                preSyncProject: preSyncProject,
                preSyncManifestEntries: preSyncManifestEntries,
                syncPurgeScope: purgeScope
            )
            if !syncCoordinator.cloudKitConflicts.isEmpty {
                lastStatusMessage = "다기기 동기화 충돌 \(syncCoordinator.cloudKitConflicts.count)건의 확인이 필요합니다."
            } else if hasPendingConflicts {
                let total = pendingExternalConflictCount + pendingCloudKitConflictCount
                lastStatusMessage = "동기화 중 편집한 내용과 충돌 \(total)건이 발생해 확인이 필요합니다."
            } else if lastErrorMessage == nil {
                lastStatusMessage = "iCloud 동기화를 완료했습니다."
            }
        } else if !syncCoordinator.cloudKitConflicts.isEmpty {
            lastStatusMessage = "다기기 동기화 충돌 \(syncCoordinator.cloudKitConflicts.count)건의 확인이 필요합니다."
        }
    }

    /// Resolves a pending external-folder `.md` conflict non-destructively.
    public func resolveExternalConflict(
        _ conflictID: UUID,
        resolution: VaultV2ConflictResolution,
        session: ProjectSession
    ) async throws {
        guard let store = activeVaultStore else {
            throw VaultSyncPolicyError.missingVaultManifest
        }
        lastErrorMessage = nil
        let targetDocID = externalChanges.pendingConflicts.first(where: { $0.id == conflictID })?.documentID
        try await externalChanges.resolveConflict(
            conflictID,
            resolution: resolution,
            vaultStore: store,
            session: session
        )
        if let targetDocID,
           !externalChanges.pendingConflicts.contains(where: { $0.documentID == targetDocID }),
           syncCoordinator?.cloudKitConflicts.contains(where: { $0.documentID == targetDocID }) != true {
            session.clearRestoredConflictDocumentID(targetDocID)
        }
        clearMirroredBaseline()
        await activePersistence?.clearBaseline()
        try? await session.saveNow()
        lastStatusMessage = "외부 파일 충돌을 해결했습니다."
    }

    /// Resolves a pending CloudKit multi-device conflict non-destructively after committing IME
    /// composition and persisting the latest local draft into conflict journals, then refreshes `session`.
    public func resolveCloudKitConflict(
        _ conflictID: UUID,
        resolution: VaultCloudKitConflictResolution,
        session: ProjectSession
    ) async throws {
        guard let syncCoordinator else {
            throw VaultSyncPolicyError.missingVaultManifest
        }
        lastErrorMessage = nil
        session.commitEditorCompositionBeforeRead()
        guard let preResolveProject = session.activeProject,
              boundProjectID == preResolveProject.id else {
            throw ProjectSessionError.staleRuntime
        }
        let preResolveEpoch = session.activationEpoch
        let targetDocID = syncCoordinator.cloudKitConflicts.first(where: { $0.id == conflictID })?.documentID

        // Ensure unsaved edits (including latest local prose on the conflicted document) are durably
        // persisted into the conflict journal BEFORE the engine resolves from disk state.
        if session.phase == .ready, !session.isTransitioning, session.savePhase != .saved {
            try await session.saveNow()
        }
        guard session.activeProject?.id == preResolveProject.id,
              session.activationEpoch == preResolveEpoch else {
            throw ProjectSessionError.staleRuntime
        }
        let refreshedProject = session.activeProject
        let preResolveSources = Dictionary(
            uniqueKeysWithValues: (refreshedProject?.documents ?? []).map { ($0.id, $0.source) }
        )
        let preResolveManifestEntries: [WritingDocumentID: VaultV2DocumentEntry] = if let store = activeVaultStore,
                                                                                      let preManifest = try? await store
                                                                                      .manifest() {
            Dictionary(uniqueKeysWithValues: preManifest.documents.map { ($0.id, $0) })
        } else {
            [:]
        }

        try await syncCoordinator.resolveCloudKitConflict(id: conflictID, resolution: resolution)
        if let targetDocID,
           !externalChanges.pendingConflicts.contains(where: { $0.documentID == targetDocID }),
           !syncCoordinator.cloudKitConflicts.contains(where: { $0.documentID == targetDocID }) {
            session.clearRestoredConflictDocumentID(targetDocID)
        }
        clearMirroredBaseline()
        await activePersistence?.clearBaseline()
        if let store = activeVaultStore {
            await reloadSessionFromVaultIfNeeded(
                store: store,
                session: session,
                preSyncSources: preResolveSources,
                preSyncProject: refreshedProject,
                preSyncManifestEntries: preResolveManifestEntries
            )
        }
        lastStatusMessage = "동기화 충돌을 해결했습니다."
    }

    public func inspectCloudKitConflictForRebaseline(
        id conflictID: UUID
    ) async throws -> VaultCloudKitRebaselinePreview {
        guard let syncCoordinator else {
            throw VaultSyncPolicyError.missingVaultManifest
        }
        return try await syncCoordinator.inspectCloudKitConflictForRebaseline(id: conflictID)
    }

    public func confirmCloudKitRebaselineAndResolve(
        id conflictID: UUID,
        confirmedDiskHash: String?,
        resolution: VaultCloudKitConflictResolution,
        session: ProjectSession
    ) async throws {
        guard let syncCoordinator else {
            throw VaultSyncPolicyError.missingVaultManifest
        }
        lastErrorMessage = nil
        session.commitEditorCompositionBeforeRead()
        guard let preResolveProject = session.activeProject,
              boundProjectID == preResolveProject.id else {
            throw ProjectSessionError.staleRuntime
        }
        let preResolveEpoch = session.activationEpoch
        if session.phase == .ready, !session.isTransitioning, session.savePhase != .saved {
            try await session.saveNow()
        }
        guard session.activeProject?.id == preResolveProject.id,
              session.activationEpoch == preResolveEpoch else {
            throw ProjectSessionError.staleRuntime
        }
        let refreshedProject = session.activeProject
        let preResolveSources = Dictionary(
            uniqueKeysWithValues: (refreshedProject?.documents ?? []).map { ($0.id, $0.source) }
        )
        let targetDocID = syncCoordinator.cloudKitConflicts.first(where: { $0.id == conflictID })?.documentID
        try await syncCoordinator.confirmRebaselineAndResolve(
            id: conflictID,
            confirmedDiskHash: confirmedDiskHash,
            resolution: resolution
        )
        if let targetDocID,
           !externalChanges.pendingConflicts.contains(where: { $0.documentID == targetDocID }),
           !syncCoordinator.cloudKitConflicts.contains(where: { $0.documentID == targetDocID }) {
            session.clearRestoredConflictDocumentID(targetDocID)
        }
        clearMirroredBaseline()
        await activePersistence?.clearBaseline()
        if let store = activeVaultStore {
            await reloadSessionFromVaultIfNeeded(
                store: store,
                session: session,
                preSyncSources: preResolveSources,
                preSyncProject: refreshedProject
            )
        }
        lastStatusMessage = "기준 버전을 다시 확인하고 동기화 충돌을 해결했습니다."
    }

    /// Mirrors a freshly saved project snapshot from `session` into the attached Vault v2 plain-text folder
    /// while updating synced baseline hashes so self-writes never trigger false external conflicts.
    public func mirrorSavedProjectIfAttached(session: ProjectSession) async {
        guard let store = activeVaultStore,
              let project = session.activeProject,
              boundProjectID == project.id,
              !hasPendingConflicts
        else { return }

        if case .vaultV2 = session.activePersistence.kind {
            if session.savePhase == .saved {
                return
            }
            do {
                try await session.saveNow()
            } catch {
                lastErrorMessage = error.localizedDescription
            }
            return
        }

        guard session.savePhase == .saved else { return }

        let currentMeta = MirroredMetadataSignature(project: project)
        let expectedHashes = externalChanges.syncedHashesSnapshot()
        let pendingPurgedIDs = session.snapshotPendingPurgedDocumentIDs()

        func recordOptimisticConflict(_ conflictError: VaultV2OptimisticConflictError) {
            clearMirroredBaseline()
            lastErrorMessage = conflictError.localizedDescription
            let localUnsaved = session.document(conflictError.documentID)?.body
                ?? project.documents.first(where: { $0.id == conflictError.documentID })?.body
                ?? ""
            let conflict = VaultV2Conflict(
                projectID: project.id,
                generation: session.runtimeIdentity?.generation ?? externalChanges.watchedGeneration,
                documentID: conflictError.documentID,
                relativePath: conflictError.relativePath,
                localUnsavedBody: localUnsaved,
                externalDiskBody: conflictError.diskBody,
                baseContentHash: conflictError.expectedBaseHash,
                externalContentHash: conflictError.actualDiskHash
            )
            externalChanges.recordConflict(conflict)
        }

        do {
            if let lastMeta = lastMirroredMetadata,
               lastMeta == currentMeta,
               pendingPurgedIDs.isEmpty {
                let dirtyDocs = project.documents.filter { doc in
                    guard let previousSource = lastMirroredSources[doc.id] else { return true }
                    return !previousSource.isSameVersion(as: doc.source)
                }
                guard !dirtyDocs.isEmpty else { return }
                for doc in dirtyDocs {
                    let entry = try await store.updateDocument(
                        id: doc.id,
                        body: doc.body,
                        expectedBaseContentHash: expectedHashes[doc.id]
                    )
                    lastMirroredSources[doc.id] = doc.source
                    externalChanges.recordSyncedHash(entry.contentHash, for: entry.id)
                }
                incrementalMirrorCount += 1
            } else {
                let manifest = try await store.save(
                    project,
                    expectedContentHashes: expectedHashes,
                    allowDocumentRemovalIDs: pendingPurgedIDs
                )
                session.clearPendingPurgedDocumentIDs(pendingPurgedIDs)
                fullMirrorCount += 1
                externalChanges.recordSyncedHashes(from: manifest)
                recordMirroredBaseline(for: project)

                let sessionIDs = Set(project.documents.map(\.id))
                if manifest.documents.contains(where: { !sessionIDs.contains($0.id) }),
                   let reloaded = try? await store.load() {
                    let entryByID = Dictionary(uniqueKeysWithValues: manifest.documents.map { ($0.id, $0) })
                    for doc in reloaded.documents
                        where !sessionIDs.contains(doc.id) && !reloaded.trashedDocumentIDs.contains(doc.id) {
                        session.adoptExternalDocument(
                            doc,
                            folderPath: entryByID[doc.id]?.folderPath ?? "",
                            projectID: project.id
                        )
                    }
                    if let updatedSessionProject = session.activeProject, updatedSessionProject.id == project.id {
                        recordMirroredBaseline(for: updatedSessionProject)
                    }
                }
            }
        } catch let conflictError as VaultV2OptimisticConflictError {
            recordOptimisticConflict(conflictError)
        } catch ProjectStoreError.invalidManifest {
            do {
                let manifest = try await store.save(
                    project,
                    expectedContentHashes: expectedHashes,
                    allowDocumentRemovalIDs: pendingPurgedIDs
                )
                session.clearPendingPurgedDocumentIDs(pendingPurgedIDs)
                fullMirrorCount += 1
                externalChanges.recordSyncedHashes(from: manifest)
                recordMirroredBaseline(for: project)
            } catch let conflictError as VaultV2OptimisticConflictError {
                recordOptimisticConflict(conflictError)
            } catch {
                clearMirroredBaseline()
                lastErrorMessage = error.localizedDescription
            }
        } catch {
            clearMirroredBaseline()
            lastErrorMessage = error.localizedDescription
        }
    }

    /// Reloads any remote changes adopted into the attached Vault v2 store back into `session`.
    public func reloadFromAttachedVault(session: ProjectSession) async {
        guard let store = activeVaultStore else { return }
        await reloadSessionFromVaultIfNeeded(store: store, session: session)
    }

    public func clearSecurityViolation() {
        externalChanges.clearSecurityViolation()
    }

    public func detach() {
        followUpCloudKitSyncSession = nil
        lastCommitConflictBodies = nil
        detachVaultOnly()
        boundProjectID = nil
        remoteBackup.stopAutoBackup()
    }

    public func performBoundedCloseBackup(
        session: ProjectSession,
        requests: ProjectEditorRequests,
        timeout: Duration = .seconds(3)
    ) async {
        await remoteBackup.performBoundedCloseBackup(
            session: session,
            requests: requests,
            timeout: timeout
        )
    }

    // MARK: - Helpers

    private func recordMirroredBaseline(for project: WritingProject) {
        mirroredBaselineBuildCount += 1
        lastMirroredMetadata = MirroredMetadataSignature(project: project)
        lastMirroredSources = Dictionary(
            uniqueKeysWithValues: project.documents.map { ($0.id, $0.source) }
        )
    }

    private func clearMirroredBaseline() {
        lastMirroredMetadata = nil
        lastMirroredSources.removeAll(keepingCapacity: false)
    }

    private func restorePersistedConflicts(_ conflicts: [VaultV2Conflict]) {
        guard !conflicts.isEmpty else { return }
        for conflict in conflicts {
            externalChanges.recordConflict(conflict)
            if !conflict.baseContentHash.isEmpty {
                externalChanges.recordSyncedHash(conflict.baseContentHash, for: conflict.documentID)
            }
        }
    }

    private func detachVaultOnly(preservingSidecarFor preservedProjectID: WritingProjectID? = nil) {
        attachTask?.cancel()
        attachTask = nil
        attachedActivationEpoch = nil
        clearMirroredBaseline()
        boundSession?.persistenceBaselineProvider = nil
        boundSession?.conflictedDocumentIDsProvider = nil
        boundSession?.requiredConflictEntriesProvider = nil
        boundSession?.didCommitPersistence = nil
        boundSession?.didRefreshPartialSyncedHashes = nil
        boundSession?.didEncounterVaultConflict = nil
        boundSession?.didSkipConflictedDocumentsOnSave = nil
        boundSession = nil
        if let oldProjectID = boundProjectID,
           oldProjectID != preservedProjectID,
           let sidecars = knowledgeSidecars {
            Task { await sidecars.registerPersistence(nil, for: oldProjectID) }
        }
        activePersistence = nil
        externalChanges.stopWatching()
        syncCoordinator?.stopExternalFolderWatcher()
        syncCoordinator = nil
        activeVaultStore = nil
        activeVaultURL = nil
        ownership = nil
        activeSecurityScopedURL?.stopAccessingSecurityScopedResource()
        activeSecurityScopedURL = nil
    }

    private func attachVault(
        store: VaultV2Store,
        vaultURL: URL,
        projectID: WritingProjectID,
        ownership: VaultStorageOwnership,
        initialPolicy: VaultSyncPolicy,
        manifest: VaultV2Manifest,
        persistence: VaultV2ProjectPersistence,
        session: ProjectSession,
        mirroredProject: WritingProject?,
        securityScopedURL: URL?,
        activationEpoch: UInt64,
        initialCloudKitConflicts: [VaultCloudKitConflict] = []
    ) {
        detachVaultOnly(preservingSidecarFor: projectID)
        boundProjectID = projectID
        attachedActivationEpoch = activationEpoch
        activeVaultStore = store
        activeVaultURL = vaultURL
        self.ownership = ownership
        activePersistence = persistence
        boundSession = session
        activeSecurityScopedURL = securityScopedURL
        if let mirroredProject, mirroredProject.id == projectID {
            recordMirroredBaseline(for: mirroredProject)
        }

        let expectedEpoch = activationEpoch
        let expectedPersistenceID = ObjectIdentifier(persistence)

        session.persistenceBaselineProvider = { [weak self, weak session] in
            guard let self,
                  boundProjectID == projectID,
                  attachedActivationEpoch == expectedEpoch,
                  activePersistence.map(ObjectIdentifier.init) == expectedPersistenceID,
                  session?.activationEpoch == expectedEpoch
            else { return nil }
            return externalChanges.syncedHashesSnapshot()
        }

        session.conflictedDocumentIDsProvider = { [weak self, weak session] in
            guard let self,
                  boundProjectID == projectID,
                  attachedActivationEpoch == expectedEpoch,
                  activePersistence.map(ObjectIdentifier.init) == expectedPersistenceID,
                  session?.activationEpoch == expectedEpoch
            else { return [] }
            var ids = Set(externalChanges.pendingConflicts.map(\.documentID))
            if let ckConflicts = syncCoordinator?.cloudKitConflicts {
                for conflict in ckConflicts {
                    if let docID = conflict.documentID {
                        ids.insert(docID)
                    }
                }
            }
            return ids
        }

        session.requiredConflictEntriesProvider = { [weak self, weak session] in
            guard let self,
                  boundProjectID == projectID,
                  attachedActivationEpoch == expectedEpoch,
                  activePersistence.map(ObjectIdentifier.init) == expectedPersistenceID,
                  session?.activationEpoch == expectedEpoch
            else { return [] }
            var entries = Set<VaultV2Store.ConflictJournalRequirement>()
            for conflict in externalChanges.pendingConflicts {
                entries.insert(.init(journal: .external, conflictID: conflict.id, documentID: conflict.documentID))
            }
            if let ckConflicts = syncCoordinator?.cloudKitConflicts {
                for conflict in ckConflicts {
                    if let docID = conflict.documentID {
                        entries.insert(.init(journal: .cloudKit, conflictID: conflict.id, documentID: docID))
                    }
                }
            }
            return entries
        }

        session.didSkipConflictedDocumentsOnSave = { [weak self, weak session] snapshot, _ in
            guard let self,
                  boundProjectID == projectID,
                  boundProjectID == snapshot.id,
                  attachedActivationEpoch == expectedEpoch,
                  activePersistence.map(ObjectIdentifier.init) == expectedPersistenceID,
                  session?.activationEpoch == expectedEpoch,
                  let activeStore = activeVaultStore
            else { return }
            let alreadyRefreshedByCommit = lastCommitConflictBodies.map {
                $0.projectID == snapshot.id && $0.epoch == expectedEpoch && $0.persistenceID == expectedPersistenceID
            } ?? false
            lastCommitConflictBodies = nil
            if !alreadyRefreshedByCommit {
                externalChanges.refreshConflictedLocalBodies(from: snapshot)
            }
            if !externalChanges.pendingConflicts.isEmpty {
                try await externalChanges.persistPendingConflicts(to: activeStore)
            }
            if let syncCoordinator {
                await syncCoordinator.refreshCloudKitConflictsFromStore()
            }
        }

        session.didRefreshPartialSyncedHashes = { [weak self, weak session] partialHashes in
            guard let self,
                  boundProjectID == projectID,
                  attachedActivationEpoch == expectedEpoch,
                  activePersistence.map(ObjectIdentifier.init) == expectedPersistenceID,
                  session?.activationEpoch == expectedEpoch
            else { return }
            let conflictedIDs = Set(externalChanges.pendingConflicts.map(\.documentID))
            for (docID, hash) in partialHashes where !conflictedIDs.contains(docID) {
                self.externalChanges.recordSyncedHash(hash, for: docID)
            }
        }

        session.didEncounterVaultConflict = { [weak self, weak session, weak persistence] snapshot, conflictError in
            guard let self,
                  boundProjectID == projectID,
                  boundProjectID == snapshot.id,
                  attachedActivationEpoch == expectedEpoch,
                  activePersistence.map(ObjectIdentifier.init) == expectedPersistenceID,
                  session?.activationEpoch == expectedEpoch
            else { return }
            clearMirroredBaseline()
            if let persistence {
                await persistence.clearBaseline()
            }
            lastErrorMessage = conflictError.localizedDescription
            let localUnsaved = session?.document(conflictError.documentID)?.body
                ?? snapshot.documents.first(where: { $0.id == conflictError.documentID })?.body
                ?? ""
            let generation = session?.runtimeIdentity?.generation ?? externalChanges.watchedGeneration
            let conflict = VaultV2Conflict(
                projectID: snapshot.id,
                generation: generation,
                documentID: conflictError.documentID,
                relativePath: conflictError.relativePath,
                localUnsavedBody: localUnsaved,
                externalDiskBody: conflictError.diskBody,
                baseContentHash: conflictError.expectedBaseHash,
                externalContentHash: conflictError.actualDiskHash,
                isExternalDeletion: conflictError.isExternalDeletion
            )
            externalChanges.recordConflict(conflict)
            let snapshotConflicts = externalChanges.pendingConflicts
            do {
                try await store.saveExternalConflicts(snapshotConflicts)
            } catch {
                lastErrorMessage = error.localizedDescription
            }
        }

        session.didCommitPersistence = { [weak self, weak session, weak persistence] snapshot, outcome in
            guard let self,
                  boundProjectID == projectID,
                  boundProjectID == snapshot.id,
                  attachedActivationEpoch == expectedEpoch,
                  activePersistence.map(ObjectIdentifier.init) == expectedPersistenceID,
                  session?.activationEpoch == expectedEpoch
            else { return }
            if !outcome.refreshedConflictBodies.isEmpty {
                externalChanges.refreshConflictedLocalBodies(projectID: snapshot.id) {
                    outcome.refreshedConflictBodies[$0]
                }
                lastRuntimeConflictLookupCount = externalChanges.lastConflictBodyLookupCount
                lastCommitConflictBodies = (
                    projectID: snapshot.id,
                    epoch: expectedEpoch,
                    persistenceID: expectedPersistenceID
                )
            } else {
                lastRuntimeConflictLookupCount = 0
                lastCommitConflictBodies = nil
            }
            let conflictedIDs = Set(externalChanges.pendingConflicts.map(\.documentID))
            if outcome.usedIncrementalDocumentUpdate {
                incrementalMirrorCount += 1
                lastIncrementalUpdatedHashCount = outcome.updatedDocumentHashes.count
                for (docID, hash) in outcome.updatedDocumentHashes where !conflictedIDs.contains(docID) {
                    self.externalChanges.recordSyncedHash(hash, for: docID)
                }
            } else if let manifest = outcome.manifest {
                fullMirrorCount += 1
                externalChanges.recordSyncedHashes(from: manifest)
                recordMirroredBaseline(for: snapshot)

                let sessionIDs = Set(snapshot.documents.map(\.id))
                if manifest.documents.contains(where: { !sessionIDs.contains($0.id) }) {
                    Task { @MainActor [weak self, weak session, weak persistence] in
                        guard let self, let session, boundProjectID == snapshot.id else { return }
                        guard let reloaded = try? await store.load() else { return }
                        let entryByID = Dictionary(uniqueKeysWithValues: manifest.documents.map { ($0.id, $0) })
                        for doc in reloaded.documents
                            where !sessionIDs.contains(doc.id) && !reloaded.trashedDocumentIDs.contains(doc.id) {
                            session.adoptExternalDocument(
                                doc,
                                folderPath: entryByID[doc.id]?.folderPath ?? "",
                                projectID: snapshot.id
                            )
                        }
                        if let updated = session.activeProject, updated.id == snapshot.id {
                            recordMirroredBaseline(for: updated)
                            await persistence?.seedBaseline(project: updated, manifest: manifest)
                        }
                    }
                }
            }
        }

        let coordinator = VaultSyncCoordinator(
            store: store,
            policy: initialPolicy,
            cloudKitTransportFactory: cloudKitTransportFactory
        )
        if !initialCloudKitConflicts.isEmpty {
            coordinator.seedUnresolvedCloudKitConflicts(initialCloudKitConflicts)
        }
        syncCoordinator = coordinator

        if let identity = session.runtimeIdentity, identity.key.projectID == projectID {
            externalChanges.bind(projectID: projectID, generation: identity.generation)
            externalChanges.recordSyncedHashes(from: manifest)
            if initialPolicy.allowsExternalFolderSync {
                do {
                    try externalChanges.startWatching(vaultStore: store, session: session)
                } catch {
                    lastErrorMessage = error.localizedDescription
                }
            }
        }
    }

    private static func mergeUserData(
        base: [String: Data]?,
        live: [String: Data],
        remote: [String: Data]
    ) -> (merged: [String: Data], hasLocalChanges: Bool) {
        guard let base else {
            return (remote, false)
        }
        let allKeys = Set(base.keys).union(live.keys).union(remote.keys)
        var merged: [String: Data] = [:]
        var hasLocalChanges = false
        for key in allKeys {
            let baseVal = base[key]
            let liveVal = live[key]
            let remoteVal = remote[key]
            if liveVal == remoteVal {
                if let val = liveVal { merged[key] = val }
            } else if liveVal == baseVal {
                // Local did not touch this key during sync -> adopt remote addition/update/deletion.
                if let val = remoteVal { merged[key] = val }
            } else if remoteVal == baseVal {
                // Remote did not touch this key -> preserve concurrent local decision.
                if let val = liveVal { merged[key] = val }
                hasLocalChanges = true
            } else {
                // Both sides modified this key concurrently -> preserve local decision safely.
                if let val = liveVal { merged[key] = val }
                hasLocalChanges = true
            }
        }
        return (merged, hasLocalChanges)
    }

    private func reloadSessionFromVaultIfNeeded(
        store: VaultV2Store,
        session: ProjectSession,
        preSyncSources: [WritingDocumentID: DocumentSource]? = nil,
        preSyncProject: WritingProject? = nil,
        preSyncManifestEntries: [WritingDocumentID: VaultV2DocumentEntry] = [:],
        syncPurgeScope: UUID? = nil
    ) async {
        guard let initialProjectID = session.activeProject?.id, boundProjectID == initialProjectID else { return }
        guard let updated = try? await store.load(), updated.id == initialProjectID else { return }
        guard let manifest = try? await store.manifest() else { return }
        let freshCatalog = try? await store.assetCatalog()

        // Flush any uncommitted Hangul IME marked text typed before/during the sync await
        // BEFORE reading `activeProject` for comparison or merge.
        session.commitEditorCompositionBeforeRead()
        guard let activeProject = session.activeProject,
              activeProject.id == updated.id,
              boundProjectID == activeProject.id
        else { return }

        let (mergedUserData, hasLocalUserDataChanges) = Self.mergeUserData(
            base: preSyncProject?.userData,
            live: activeProject.userData,
            remote: updated.userData
        )

        let manifestEntryByID = Dictionary(uniqueKeysWithValues: manifest.documents.map { ($0.id, $0) })
        let generation = session.runtimeIdentity?.generation ?? externalChanges.watchedGeneration
        let sameStructure = activeProject.title == updated.title
            && activeProject.mode == updated.mode
            && activeProject.trashedDocumentIDs == updated.trashedDocumentIDs
            && activeProject.documents.map(\.id) == updated.documents.map(\.id)
            && activeProject.documents.map(\.title) == updated.documents.map(\.title)
            && activeProject.documents.map(\.kind) == updated.documents.map(\.kind)

        let ckConflictedDocIDs = Set((syncCoordinator?.cloudKitConflicts ?? []).compactMap(\.documentID))
        if sameStructure {
            var edits: [ProjectDocumentEdit] = []
            var skippedConcurrentEdits = false
            var recordedNewConflict = false
            for doc in updated.documents where !updated.trashedDocumentIDs.contains(doc.id) {
                guard let existing = session.document(doc.id) else { continue }
                if ckConflictedDocIDs.contains(doc.id) {
                    skippedConcurrentEdits = true
                    continue
                }
                if existing.body.utf16.elementsEqual(doc.body.utf16) {
                    if let hash = manifestEntryByID[doc.id]?.contentHash,
                       !externalChanges.pendingConflicts.contains(where: { $0.documentID == doc.id }) {
                        externalChanges.recordSyncedHash(hash, for: doc.id)
                    }
                    continue
                }

                if let preSyncSources, let preSource = preSyncSources[doc.id] {
                    let remoteChanged = !preSource.string.utf16.elementsEqual(doc.body.utf16)
                    let editedConcurrently = !existing.source.isSameVersion(as: preSource)
                    if !remoteChanged {
                        // CloudKit did NOT change this document; preserve concurrent typing and keep synced disk hash.
                        skippedConcurrentEdits = true
                        if let hash = manifestEntryByID[doc.id]?.contentHash,
                           !externalChanges.pendingConflicts.contains(where: { $0.documentID == doc.id }) {
                            externalChanges.recordSyncedHash(hash, for: doc.id)
                        }
                        continue
                    }
                    if editedConcurrently {
                        // Both user (during await) and remote modified this document: keep live buffer,
                        // NEVER overwrite disk baseline with `externalHash`, and emit a durable conflict.
                        skippedConcurrentEdits = true
                        recordedNewConflict = true
                        let baseHash = ProjectDigest.hash(Data(preSource.string.utf8))
                        let externalHash = manifestEntryByID[doc.id]?.contentHash ?? ProjectDigest
                            .hash(Data(doc.body.utf8))
                        externalChanges.recordSyncedHash(baseHash, for: doc.id)
                        externalChanges.recordConflict(VaultV2Conflict(
                            projectID: updated.id,
                            generation: generation,
                            documentID: doc.id,
                            relativePath: manifestEntryByID[doc.id]?.relativePath ?? "\(doc.title).md",
                            localUnsavedBody: existing.body,
                            externalDiskBody: doc.body,
                            baseContentHash: baseHash,
                            externalContentHash: externalHash,
                            isExternalDeletion: false
                        ))
                        continue
                    }
                } else {
                    let currentHash = ProjectDigest.hash(Data(existing.body.utf8))
                    let syncedHash = externalChanges.syncedHashesSnapshot()[doc.id]
                    if let syncedHash, currentHash != syncedHash {
                        skippedConcurrentEdits = true
                        recordedNewConflict = true
                        let externalHash = manifestEntryByID[doc.id]?.contentHash ?? ProjectDigest
                            .hash(Data(doc.body.utf8))
                        externalChanges.recordSyncedHash(syncedHash, for: doc.id)
                        externalChanges.recordConflict(VaultV2Conflict(
                            projectID: updated.id,
                            generation: generation,
                            documentID: doc.id,
                            relativePath: manifestEntryByID[doc.id]?.relativePath ?? "\(doc.title).md",
                            localUnsavedBody: existing.body,
                            externalDiskBody: doc.body,
                            baseContentHash: syncedHash,
                            externalContentHash: externalHash,
                            isExternalDeletion: false
                        ))
                        continue
                    }
                }

                edits.append(ProjectDocumentEdit(
                    key: ProjectDocumentKey(projectID: activeProject.id, documentID: doc.id),
                    expectedBody: existing.body,
                    body: doc.body
                ))
                if let hash = manifestEntryByID[doc.id]?.contentHash {
                    externalChanges.recordSyncedHash(hash, for: doc.id)
                }
            }

            if recordedNewConflict {
                do {
                    try await externalChanges.persistPendingConflicts(to: store)
                } catch {
                    lastErrorMessage = error.localizedDescription
                }
            }

            let metadataChanged = mergedUserData != activeProject.userData || freshCatalog != session.assetCatalog
            if metadataChanged {
                session.adoptRemoteMetadata(
                    userData: mergedUserData,
                    assetCatalog: freshCatalog,
                    projectID: updated.id,
                    markDirtyIfLocallyModified: hasLocalUserDataChanges
                )
            }

            if !edits.isEmpty {
                do {
                    try session.applyDocumentEdits(edits)
                    if !skippedConcurrentEdits, !hasPendingConflicts {
                        try await session.saveNow()
                        if let current = session.activeProject, current.id == updated.id {
                            recordMirroredBaseline(for: current)
                            if let freshManifest = try? await store.manifest() {
                                await activePersistence?.seedBaseline(project: current, manifest: freshManifest)
                            }
                        } else {
                            clearMirroredBaseline()
                        }
                    } else {
                        clearMirroredBaseline()
                        await activePersistence?.clearBaseline()
                    }
                } catch {
                    clearMirroredBaseline()
                    await activePersistence?.clearBaseline()
                }
            } else if metadataChanged, hasLocalUserDataChanges, !skippedConcurrentEdits, !hasPendingConflicts {
                do {
                    try await session.saveNow()
                    if let current = session.activeProject, current.id == updated.id {
                        recordMirroredBaseline(for: current)
                        if let freshManifest = try? await store.manifest() {
                            await activePersistence?.seedBaseline(project: current, manifest: freshManifest)
                        }
                    }
                } catch {
                    clearMirroredBaseline()
                    await activePersistence?.clearBaseline()
                }
            } else if !skippedConcurrentEdits,
                      !hasPendingConflicts,
                      session.savePhase == .saved,
                      let current = session.activeProject,
                      current.id == updated.id {
                recordMirroredBaseline(for: current)
                await activePersistence?.seedBaseline(project: current, manifest: manifest)
            } else if skippedConcurrentEdits || hasPendingConflicts {
                clearMirroredBaseline()
                await activePersistence?.clearBaseline()
            }
        } else {
            // Fence Hangul IME composition (`willTransition`) BEFORE building the 3-way merge so
            // any marked text or structural edits (title, mode, rename, kind, reorder, trash,
            // userData, brand-new docs, remote deletions of edited scenes) are preserved cleanly.
            clearMirroredBaseline()
            await activePersistence?.clearBaseline()
            var conflictsToPreserve: [VaultV2Conflict] = []
            var preservedDirtyConcurrent = false
            var reloadFailed = false
            let expectedReloadProjectID = updated.id
            let expectedReloadEpoch = session.activationEpoch
            do {
                try await session.performPrimaryPersistenceReload(
                    beforeSave: { _ in
                        guard self.boundProjectID == expectedReloadProjectID,
                              session.activeProject?.id == expectedReloadProjectID,
                              session.activationEpoch == expectedReloadEpoch else {
                            throw ProjectSessionError.staleRuntime
                        }
                        if !conflictsToPreserve.isEmpty {
                            try await store.saveExternalConflicts(conflictsToPreserve)
                            for conflict in conflictsToPreserve {
                                self.externalChanges.recordSyncedHash(
                                    conflict.baseContentHash,
                                    for: conflict.documentID
                                )
                                self.externalChanges.recordConflict(conflict)
                            }
                        }
                    },
                    buildMerged: { liveProject in
                        let (liveMergedUserData, liveHasLocalUserDataChanges) = Self.mergeUserData(
                            base: preSyncProject?.userData,
                            live: liveProject.userData,
                            remote: updated.userData
                        )
                        var mergedUpdated = updated
                        mergedUpdated.userData = liveMergedUserData
                        var localDirty = liveHasLocalUserDataChanges
                        var localConflicts = self.externalChanges.pendingConflicts
                            .filter { $0.projectID == mergedUpdated.id }
                        var conflictedDocIDs = Set(localConflicts.map(\.documentID)).union(ckConflictedDocIDs)
                        var verifiedPurgeIDs = Set<WritingDocumentID>()

                        if let base = preSyncProject {
                            if liveProject.title != base.title {
                                mergedUpdated.title = liveProject.title
                                localDirty = true
                            }
                            if liveProject.mode != base.mode {
                                mergedUpdated.mode = liveProject.mode
                                localDirty = true
                            }
                        }

                        let preDocsByID = Dictionary(uniqueKeysWithValues: (preSyncProject?.documents ?? []).map { (
                            $0.id,
                            $0
                        ) })
                        let liveDocsByID = Dictionary(uniqueKeysWithValues: liveProject.documents.map { ($0.id, $0) })
                        let pendingPurgedIDs = session.snapshotPendingPurgedDocumentIDs(syncScope: syncPurgeScope)

                        // Respect local permanent purges ONLY when remote did not concurrently modify the document.
                        // If remote modified a locally purged document, preserve the remote prose AND emit a
                        // non-destructive deletion conflict instead of forwarding the ID for deletion.
                        if !pendingPurgedIDs.isEmpty {
                            var keptDocuments: [WritingDocument] = []
                            keptDocuments.reserveCapacity(mergedUpdated.documents.count)
                            for remoteDoc in mergedUpdated.documents {
                                if pendingPurgedIDs.contains(remoteDoc.id), liveDocsByID[remoteDoc.id] == nil {
                                    if let preDoc = preDocsByID[remoteDoc.id] {
                                        let remoteUnchanged = remoteDoc.title == preDoc.title
                                            && remoteDoc.kind == preDoc.kind
                                            && remoteDoc.body.utf16.elementsEqual(preDoc.body.utf16)
                                        if remoteUnchanged {
                                            verifiedPurgeIDs.insert(remoteDoc.id)
                                            localDirty = true
                                            continue
                                        }
                                        let baseHash = ProjectDigest.hash(Data(preDoc.body.utf8))
                                        let externalHash = manifestEntryByID[remoteDoc.id]?.contentHash
                                            ?? ProjectDigest.hash(Data(remoteDoc.body.utf8))
                                        let relativePath = manifestEntryByID[remoteDoc.id]?.relativePath
                                            ?? preSyncManifestEntries[remoteDoc.id]?.relativePath
                                            ?? "\(remoteDoc.title).md"
                                        let purgeConflict = VaultV2Conflict(
                                            projectID: updated.id,
                                            generation: generation,
                                            documentID: remoteDoc.id,
                                            relativePath: relativePath,
                                            localUnsavedBody: remoteDoc.body,
                                            externalDiskBody: remoteDoc.body,
                                            baseContentHash: baseHash,
                                            externalContentHash: externalHash,
                                            isExternalDeletion: false
                                        )
                                        localConflicts.removeAll { $0.documentID == remoteDoc.id }
                                        localConflicts.append(purgeConflict)
                                        conflictedDocIDs.insert(remoteDoc.id)
                                    }
                                }
                                keptDocuments.append(remoteDoc)
                            }
                            mergedUpdated.documents = keptDocuments
                        }

                        for index in mergedUpdated.documents.indices {
                            let remoteDoc = mergedUpdated.documents[index]
                            guard let liveDoc = liveDocsByID[remoteDoc.id] else {
                                continue
                            }
                            if let preDoc = preDocsByID[remoteDoc.id] {
                                if liveDoc.title != preDoc.title {
                                    mergedUpdated.documents[index].title = liveDoc.title
                                    localDirty = true
                                }
                                if liveDoc.kind != preDoc.kind {
                                    mergedUpdated.documents[index].kind = liveDoc.kind
                                    localDirty = true
                                }
                            }
                            if let preSource = preSyncSources?[remoteDoc.id] ?? preDocsByID[remoteDoc.id]?.source {
                                if !liveDoc.source.isSameVersion(as: preSource) {
                                    let remoteChanged = !preSource.string.utf16.elementsEqual(remoteDoc.body.utf16)
                                    if remoteChanged, !liveDoc.body.utf16.elementsEqual(remoteDoc.body.utf16) {
                                        let externalHash = manifestEntryByID[remoteDoc.id]?.contentHash
                                            ?? ProjectDigest.hash(Data(remoteDoc.body.utf8))
                                        let conflict = VaultV2Conflict(
                                            projectID: updated.id,
                                            generation: generation,
                                            documentID: remoteDoc.id,
                                            relativePath: manifestEntryByID[remoteDoc.id]?
                                                .relativePath ?? "\(remoteDoc.title).md",
                                            localUnsavedBody: liveDoc.body,
                                            externalDiskBody: remoteDoc.body,
                                            baseContentHash: ProjectDigest.hash(Data(preSource.string.utf8)),
                                            externalContentHash: externalHash,
                                            isExternalDeletion: false
                                        )
                                        localConflicts.removeAll { $0.documentID == remoteDoc.id }
                                        localConflicts.append(conflict)
                                        conflictedDocIDs.insert(remoteDoc.id)
                                        mergedUpdated.documents[index].body = liveDoc.body
                                    } else {
                                        mergedUpdated.documents[index].body = liveDoc.body
                                        localDirty = true
                                    }
                                }
                            }
                        }

                        // Preserve brand-new local documents AND concurrently edited/restored documents deleted
                        // remotely during await.
                        let mergedIDs = Set(mergedUpdated.documents.map(\.id))
                        for liveDoc in liveProject.documents where !mergedIDs.contains(liveDoc.id) {
                            if let preDoc = preDocsByID[liveDoc.id] {
                                let preSource = preSyncSources?[liveDoc.id]
                                let bodyEditedConcurrently = preSource.map { !liveDoc.source.isSameVersion(as: $0) }
                                    ?? !liveDoc.body.utf16.elementsEqual(preDoc.body.utf16)
                                let metaEditedConcurrently = liveDoc.title != preDoc.title || liveDoc.kind != preDoc
                                    .kind
                                let restoredConcurrently = (preSyncProject?.trashedDocumentIDs
                                    .contains(liveDoc.id) == true)
                                    && !liveProject.trashedDocumentIDs.contains(liveDoc.id)
                                if bodyEditedConcurrently || metaEditedConcurrently || restoredConcurrently ||
                                    conflictedDocIDs.contains(liveDoc.id) {
                                    mergedUpdated.documents.append(liveDoc)
                                    let baseBody = preSource?.string ?? preDoc.body
                                    let baseHash = ProjectDigest.hash(Data(baseBody.utf8))
                                    let relativePath = preSyncManifestEntries[liveDoc.id]?.relativePath ?? "\(liveDoc.title).md"
                                    let deletionConflict = VaultV2Conflict(
                                        projectID: updated.id,
                                        generation: generation,
                                        documentID: liveDoc.id,
                                        relativePath: relativePath,
                                        localUnsavedBody: liveDoc.body,
                                        externalDiskBody: "",
                                        baseContentHash: baseHash,
                                        externalContentHash: ProjectDigest.hash(Data()),
                                        isExternalDeletion: true
                                    )
                                    localConflicts.removeAll { $0.documentID == liveDoc.id }
                                    localConflicts.append(deletionConflict)
                                    conflictedDocIDs.insert(liveDoc.id)
                                }
                            } else {
                                // Brand-new local document created while sync was in flight.
                                mergedUpdated.documents.append(liveDoc)
                                localDirty = true
                            }
                        }

                        // 3-way merge trashedDocumentIDs across base, live, and remote.
                        let finalDocIDs = Set(mergedUpdated.documents.map(\.id))
                        if let base = preSyncProject {
                            var mergedTrashed: Set<WritingDocumentID> = []
                            for docID in finalDocIDs {
                                let inBase = base.trashedDocumentIDs.contains(docID)
                                let inLive = liveProject.trashedDocumentIDs.contains(docID)
                                let inRemote = updated.trashedDocumentIDs.contains(docID)
                                if inLive != inBase {
                                    if inLive { mergedTrashed.insert(docID) }
                                    localDirty = true
                                } else if inRemote {
                                    mergedTrashed.insert(docID)
                                }
                            }
                            mergedUpdated.trashedDocumentIDs = mergedTrashed
                        } else {
                            mergedUpdated.trashedDocumentIDs = updated.trashedDocumentIDs.intersection(finalDocIDs)
                        }

                        // 3-way merge document ordering: preserve explicit local reordering while
                        // appending brand-new remote documents in remote order.
                        if let base = preSyncProject {
                            let commonIDs = Set(base.documents.map(\.id)).intersection(liveProject.documents.map(\.id))
                            let baseCommonOrder = base.documents.map(\.id).filter { commonIDs.contains($0) }
                            let liveCommonOrder = liveProject.documents.map(\.id).filter { commonIDs.contains($0) }
                            if liveCommonOrder != baseCommonOrder {
                                let mergedByID = Dictionary(uniqueKeysWithValues: mergedUpdated.documents.map { (
                                    $0.id,
                                    $0
                                ) })
                                var reordered: [WritingDocument] = []
                                reordered.reserveCapacity(mergedUpdated.documents.count)
                                var appendedIDs: Set<WritingDocumentID> = []
                                for liveDoc in liveProject.documents {
                                    if let mergedDoc = mergedByID[liveDoc.id] {
                                        reordered.append(mergedDoc)
                                        appendedIDs.insert(liveDoc.id)
                                    }
                                }
                                for mergedDoc in mergedUpdated.documents where !appendedIDs.contains(mergedDoc.id) {
                                    reordered.append(mergedDoc)
                                }
                                mergedUpdated.documents = reordered
                                localDirty = true
                            }
                        }

                        conflictsToPreserve = localConflicts
                        preservedDirtyConcurrent = localDirty
                        return (
                            project: mergedUpdated,
                            catalog: freshCatalog,
                            saveFirst: localDirty,
                            allowDocumentRemovalIDs: verifiedPurgeIDs,
                            excludedConflictedDocumentIDs: conflictedDocIDs
                        )
                    }
                )

                attachedActivationEpoch = session.activationEpoch
                if conflictsToPreserve.isEmpty,
                   let current = session.activeProject,
                   current.id == updated.id {
                    recordMirroredBaseline(for: current)
                    if let freshManifest = try? await store.manifest() {
                        await activePersistence?.seedBaseline(project: current, manifest: freshManifest)
                    }
                }
            } catch {
                reloadFailed = true
                clearMirroredBaseline()
                lastErrorMessage = error.localizedDescription
            }
            if !reloadFailed, let identity = session.runtimeIdentity, identity.key.projectID == updated.id {
                externalChanges.bind(projectID: updated.id, generation: identity.generation)
                let latestManifest = (try? await store.manifest()) ?? manifest
                externalChanges.recordSyncedHashes(from: latestManifest)
                if syncCoordinator?.policy.allowsExternalFolderSync == true {
                    do {
                        try externalChanges.startWatching(vaultStore: store, session: session)
                    } catch {
                        lastErrorMessage = error.localizedDescription
                    }
                }
                for conflict in conflictsToPreserve {
                    // Never advance synced hash to remote/external hash while conflict is unresolved.
                    externalChanges.recordSyncedHash(conflict.baseContentHash, for: conflict.documentID)
                    externalChanges.recordConflict(VaultV2Conflict(
                        id: conflict.id,
                        projectID: conflict.projectID,
                        generation: identity.generation,
                        documentID: conflict.documentID,
                        relativePath: conflict.relativePath,
                        localUnsavedBody: conflict.localUnsavedBody,
                        externalDiskBody: conflict.externalDiskBody,
                        baseContentHash: conflict.baseContentHash,
                        externalContentHash: conflict.externalContentHash,
                        isExternalDeletion: conflict.isExternalDeletion
                    ))
                }
                if !conflictsToPreserve.isEmpty {
                    do {
                        try await externalChanges.persistPendingConflicts(to: store)
                    } catch {
                        lastErrorMessage = error.localizedDescription
                    }
                }
            }
            _ = preservedDirtyConcurrent
        }
    }

    private func defaultActivationRecordURL(for projectID: WritingProjectID) -> URL {
        storageLocation.vaultsDirectory
            .appendingPathComponent(".activation-\(projectID.rawValue.uuidString.lowercased()).json")
    }
}

// MARK: - macOS File Panels for Vault v2 Open & Non-Destructive Copy Migration

@MainActor
enum VaultV2FilePanels {
    static func selectExistingVaultFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "보관함 열기"
        panel.message = "`.purlory/project.json`이 들어 있는 평문 마크다운 보관함(Vault v2) 폴더를 선택하세요."
        guard panel.runModal() == .OK, let url = panel.url else { return nil }

        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let manifestURL = url.appendingPathComponent(VaultV2Layout.manifestRelativePath)
        guard FileManager.default.fileExists(atPath: manifestURL.path) else {
            let alert = NSAlert()
            alert.messageText = "평문 보관함(Vault v2) 폴더가 아닙니다"
            alert.informativeText = "선택한 폴더 안에 `.purlory/project.json` 메타데이터가 없습니다."
            alert.alertStyle = .warning
            alert.addButton(withTitle: "확인")
            alert.runModal()
            return nil
        }
        return url
    }

    static func selectMigrationDestination(
        projectTitle: String,
        storageLocation: PurloryStorageLocation = .standard
    ) -> URL? {
        let panel = NSSavePanel()
        panel.title = "평문 보관함(Vault v2) 복사 위치 선택"
        panel.prompt = "복사 이관"
        panel.message = "원본 프로젝트는 그대로 보존되며, 선택한 위치에 검증된 평문 `.md` 보관함 사본을 만듭니다."
        panel.canCreateDirectories = true
        let safeName = VaultV2PathSafety.sanitizeFilename(projectTitle, fallback: "PurloryVault")
        panel.nameFieldStringValue = safeName
        try? FileManager.default.createDirectory(at: storageLocation.vaultsDirectory, withIntermediateDirectories: true)
        panel.directoryURL = storageLocation.vaultsDirectory
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }
}
