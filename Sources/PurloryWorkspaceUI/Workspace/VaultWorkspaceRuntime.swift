import AppKit
import Foundation
import Observation
import PurloryFoundation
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

    @ObservationIgnored private let cloudKitTransportFactory: (@Sendable () -> any VaultCloudKitSyncTransport)?
    @ObservationIgnored private var activeSecurityScopedURL: URL?
    @ObservationIgnored private var lastMirroredMetadata: MirroredMetadataSignature?
    @ObservationIgnored private var lastMirroredSources: [WritingDocumentID: DocumentSource] = [:]
    @ObservationIgnored internal private(set) var fullMirrorCount = 0
    @ObservationIgnored internal private(set) var incrementalMirrorCount = 0

    public init(
        storageLocation: PurloryStorageLocation = .standard,
        cloudKitTransportFactory: (@Sendable () -> any VaultCloudKitSyncTransport)? = nil
    ) {
        self.storageLocation = storageLocation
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
        hasPendingConflicts || externalChanges.lastSecurityViolation != nil
    }

    public var activeSyncPolicy: VaultSyncPolicy? {
        syncCoordinator?.policy
    }

    /// Reconciles runtime ownership whenever the active project changes.
    /// Detaches any stale Vault v2 store and watcher if the session switched to another project.
    public func reconcileActiveProject(session: ProjectSession) {
        let currentID = session.projectPresentation?.id
        guard currentID != boundProjectID else { return }
        if boundProjectID != nil {
            detachVaultOnly()
        }
        boundProjectID = currentID
        if let project = session.projectPresentation,
           ManuscriptVersionActions.loadRemoteConfig(in: project.userData) != nil {
            remoteBackup.refresh(session: session)
        } else {
            remoteBackup.stopAutoBackup()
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

            attachVault(
                store: store,
                vaultURL: report.destinationURL,
                projectID: activeProject.id,
                ownership: resolvedOwnership,
                initialPolicy: .localOnly(ownership: resolvedOwnership),
                manifest: manifest,
                session: session,
                mirroredProject: migratedProject,
                securityScopedURL: nil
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
        guard !isBusy else {
            throw ProjectSessionError.transitionInProgress
        }
        isBusy = true
        lastErrorMessage = nil
        lastStatusMessage = nil
        defer { isBusy = false }

        let scoped = keepSecurityScope && vaultURL.startAccessingSecurityScopedResource()
        do {
            let standardized = vaultURL.standardizedFileURL
            try VaultV2PathSafety.rejectSymlink(standardized)

            let store = VaultV2Store(vaultRoot: standardized)
            let manifest = try await store.manifest()
            let loadedProject = try await store.load()

            try await session.saveAndActivate(loadedProject)

            let resolvedOwnership = inferredOwnership(for: store.vaultRoot)
            let initialPolicy: VaultSyncPolicy = resolvedOwnership == .externalFolder
                ? .externalFolder()
                : .localOnly(ownership: .purloryManaged)

            attachVault(
                store: store,
                vaultURL: store.vaultRoot,
                projectID: loadedProject.id,
                ownership: resolvedOwnership,
                initialPolicy: initialPolicy,
                manifest: manifest,
                session: session,
                mirroredProject: loadedProject,
                securityScopedURL: scoped ? vaultURL : nil
            )
            lastStatusMessage = "평문 보관함 ‘\(loadedProject.title)’을 열었습니다 (\(manifest.documents.count)개 문서)."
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
                    try? externalChanges.startWatching(vaultStore: store, session: session)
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

    /// Runs an explicit CloudKit sync pass for Purlory-managed vaults when `.managedCloudKit` is enabled.
    /// Completely inert in `.localOnly` mode.
    public func syncCloudKitNow(session: ProjectSession) async {
        guard let syncCoordinator else { return }
        guard syncCoordinator.policy.allowsCloudKitSync else {
            await syncCoordinator.syncCloudKitNow()
            return
        }
        lastErrorMessage = nil
        await mirrorSavedProjectIfAttached(session: session)
        await syncCoordinator.syncCloudKitNow()
        if let err = syncCoordinator.lastErrorMessage {
            lastErrorMessage = err
        } else if !syncCoordinator.cloudKitConflicts.isEmpty {
            lastStatusMessage = "다기기 동기화 충돌 \(syncCoordinator.cloudKitConflicts.count)건의 확인이 필요합니다."
        } else if let store = activeVaultStore {
            await reloadSessionFromVaultIfNeeded(store: store, session: session)
            lastStatusMessage = "iCloud 동기화를 완료했습니다."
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
        try await externalChanges.resolveConflict(
            conflictID,
            resolution: resolution,
            vaultStore: store,
            session: session
        )
        clearMirroredBaseline()
        try? await session.saveNow()
        lastStatusMessage = "외부 파일 충돌을 해결했습니다."
    }

    /// Resolves a pending CloudKit multi-device conflict non-destructively and refreshes `session`.
    public func resolveCloudKitConflict(
        _ conflictID: UUID,
        resolution: VaultCloudKitConflictResolution,
        session: ProjectSession
    ) async throws {
        guard let syncCoordinator else {
            throw VaultSyncPolicyError.missingVaultManifest
        }
        lastErrorMessage = nil
        try await syncCoordinator.resolveCloudKitConflict(id: conflictID, resolution: resolution)
        if let store = activeVaultStore {
            await reloadSessionFromVaultIfNeeded(store: store, session: session)
        }
        lastStatusMessage = "동기화 충돌을 해결했습니다."
    }

    /// Mirrors a freshly saved project snapshot from `session` into the attached Vault v2 plain-text folder
    /// while updating synced baseline hashes so self-writes never trigger false external conflicts.
    public func mirrorSavedProjectIfAttached(session: ProjectSession) async {
        guard let store = activeVaultStore,
              let project = session.activeProject,
              boundProjectID == project.id,
              session.savePhase == .saved,
              !hasPendingConflicts
        else { return }

        let currentMeta = MirroredMetadataSignature(project: project)
        do {
            if let lastMeta = lastMirroredMetadata, lastMeta == currentMeta {
                let dirtyDocs = project.documents.filter { doc in
                    guard let previousSource = lastMirroredSources[doc.id] else { return true }
                    return !previousSource.isSameVersion(as: doc.source)
                }
                guard !dirtyDocs.isEmpty else { return }
                for doc in dirtyDocs {
                    let entry = try await store.updateDocument(id: doc.id, body: doc.body)
                    lastMirroredSources[doc.id] = doc.source
                    externalChanges.recordSyncedHash(entry.contentHash, for: entry.id)
                }
                incrementalMirrorCount += 1
            } else {
                let manifest = try await store.save(project)
                fullMirrorCount += 1
                externalChanges.recordSyncedHashes(from: manifest)
                recordMirroredBaseline(for: project)
            }
        } catch ProjectStoreError.invalidManifest {
            do {
                let manifest = try await store.save(project)
                fullMirrorCount += 1
                externalChanges.recordSyncedHashes(from: manifest)
                recordMirroredBaseline(for: project)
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
        if let projectID = externalChanges.watchedProjectID {
            externalChanges.bind(projectID: projectID, generation: externalChanges.watchedGeneration)
        }
    }

    public func detach() {
        detachVaultOnly()
        boundProjectID = nil
        remoteBackup.stopAutoBackup()
    }

    // MARK: - Helpers

    private func recordMirroredBaseline(for project: WritingProject) {
        lastMirroredMetadata = MirroredMetadataSignature(project: project)
        lastMirroredSources = Dictionary(
            uniqueKeysWithValues: project.documents.map { ($0.id, $0.source) }
        )
    }

    private func clearMirroredBaseline() {
        lastMirroredMetadata = nil
        lastMirroredSources.removeAll(keepingCapacity: false)
    }

    private func detachVaultOnly() {
        clearMirroredBaseline()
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
        session: ProjectSession,
        mirroredProject: WritingProject?,
        securityScopedURL: URL?
    ) {
        detachVaultOnly()
        boundProjectID = projectID
        activeVaultStore = store
        activeVaultURL = vaultURL
        self.ownership = ownership
        activeSecurityScopedURL = securityScopedURL
        if let mirroredProject, mirroredProject.id == projectID {
            recordMirroredBaseline(for: mirroredProject)
        }

        let coordinator = VaultSyncCoordinator(
            store: store,
            policy: initialPolicy,
            cloudKitTransportFactory: cloudKitTransportFactory
        )
        syncCoordinator = coordinator

        if let identity = session.runtimeIdentity, identity.key.projectID == projectID {
            externalChanges.bind(projectID: projectID, generation: identity.generation)
            externalChanges.recordSyncedHashes(from: manifest)
            if initialPolicy.allowsExternalFolderSync {
                try? externalChanges.startWatching(vaultStore: store, session: session)
            }
        }
    }

    private func reloadSessionFromVaultIfNeeded(store: VaultV2Store, session: ProjectSession) async {
        guard let activeProject = session.activeProject, boundProjectID == activeProject.id else { return }
        guard let updated = try? await store.load(), updated.id == activeProject.id else { return }
        guard let manifest = try? await store.manifest() else { return }

        let sameStructure = activeProject.title == updated.title
            && activeProject.mode == updated.mode
            && activeProject.trashedDocumentIDs == updated.trashedDocumentIDs
            && activeProject.documents.map(\.id) == updated.documents.map(\.id)
            && activeProject.documents.map(\.title) == updated.documents.map(\.title)
            && activeProject.documents.map(\.kind) == updated.documents.map(\.kind)

        if sameStructure {
            externalChanges.recordSyncedHashes(from: manifest)
            var edits: [ProjectDocumentEdit] = []
            for doc in updated.documents where !updated.trashedDocumentIDs.contains(doc.id) {
                if let existing = session.document(doc.id),
                   !existing.body.utf16.elementsEqual(doc.body.utf16) {
                    edits.append(ProjectDocumentEdit(
                        key: ProjectDocumentKey(projectID: activeProject.id, documentID: doc.id),
                        expectedBody: existing.body,
                        body: doc.body
                    ))
                }
            }
            if !edits.isEmpty {
                do {
                    try session.applyDocumentEdits(edits)
                    try await session.saveNow()
                    if let current = session.activeProject, current.id == updated.id {
                        recordMirroredBaseline(for: current)
                    } else {
                        clearMirroredBaseline()
                    }
                } catch {
                    clearMirroredBaseline()
                }
            } else if session.savePhase == .saved, let current = session.activeProject, current.id == updated.id {
                recordMirroredBaseline(for: current)
            }
        } else {
            // Preserve exact persistent WritingDocumentIDs, titles, trash state, and ordering from Vault v2.
            clearMirroredBaseline()
            do {
                try await session.saveAndActivate(updated)
                if let current = session.activeProject, current.id == updated.id {
                    recordMirroredBaseline(for: current)
                }
            } catch {
                clearMirroredBaseline()
            }
            if let identity = session.runtimeIdentity, identity.key.projectID == updated.id {
                externalChanges.bind(projectID: updated.id, generation: identity.generation)
                externalChanges.recordSyncedHashes(from: manifest)
                if syncCoordinator?.policy.allowsExternalFolderSync == true {
                    try? externalChanges.startWatching(vaultStore: store, session: session)
                }
            }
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
