import Foundation
import Observation
import SwiftUI
import PurloryFoundation
import PurloryStorage

/// Unified policy & conflict resolution coordinator for a Vault v2 project.
///
/// Enforces clean separation between three orthogonal layers:
/// 1. **Local & Remote Git v2 Backup** (`VaultV2GitRepository` / `ProjectRemoteBackupController`):
///    explicit version history & optional HTTPS Smart HTTP remote backup excluding derived caches.
/// 2. **Managed CloudKit Sync** (`VaultCloudKitSyncEngine`):
///    multi-device sync ONLY for Purlory-managed vaults (`ownership == .purloryManaged, mode == .managedCloudKit`).
///    Strictly inert in `.localOnly` mode and forbidden in `.externalFolder` mode.
/// 3. **External Folder Sync** (`VaultV2ExternalWatcher`):
///    FSEvents reconciliation ONLY for external folders (`ownership == .externalFolder, mode == .externalFolder`).
///    Its `VaultV2Conflict` records stay cleanly separated from `VaultCloudKitConflict`.
@Observable
@MainActor
public final class VaultSyncCoordinator {
    public enum CloudKitSyncStatus: Equatable, Sendable {
        case disabled
        case idle
        case syncing
        case needsConflictResolution(Int)
        case error(String)
    }

    public let store: VaultV2Store
    public private(set) var policy: VaultSyncPolicy
    public private(set) var cloudKitStatus: CloudKitSyncStatus
    public private(set) var lastCloudKitSyncDate: Date?
    public private(set) var pendingCloudKitUploadCount: Int = 0
    public private(set) var cloudKitConflicts: [VaultCloudKitConflict] = []
    public private(set) var externalConflicts: [VaultV2Conflict] = []
    public private(set) var lastErrorMessage: String?

    @ObservationIgnored private let deviceID: String
    @ObservationIgnored private let cloudKitTransportFactory: (@Sendable () -> any VaultCloudKitSyncTransport)?
    @ObservationIgnored private var cloudKitEngine: VaultCloudKitSyncEngine?
    @ObservationIgnored private var externalWatcher: VaultV2ExternalWatcher?
    @ObservationIgnored private var externalWatcherTask: Task<Void, Never>?

    public init(
        store: VaultV2Store,
        policy: VaultSyncPolicy = .localOnly(ownership: .purloryManaged),
        deviceID: String = UUID().uuidString.lowercased(),
        cloudKitTransportFactory: (@Sendable () -> any VaultCloudKitSyncTransport)? = nil
    ) {
        self.store = store
        self.policy = policy
        self.deviceID = deviceID
        self.cloudKitTransportFactory = cloudKitTransportFactory
        self.cloudKitStatus = policy.allowsCloudKitSync ? .idle : .disabled
    }

    deinit {
        externalWatcherTask?.cancel()
        externalWatcher?.stop()
    }

    /// Updates the vault's synchronization policy while strictly enforcing mutual exclusion between
    /// Purlory-managed CloudKit sync and external-folder sync.
    public func updatePolicy(_ newPolicy: VaultSyncPolicy) throws {
        try newPolicy.validate()
        guard newPolicy.ownership == policy.ownership else {
            if newPolicy.mode == .managedCloudKit {
                throw VaultSyncPolicyError.cloudKitForbiddenForExternalFolder
            }
            throw VaultSyncPolicyError.externalFolderModeRequiresExternalVault
        }

        policy = newPolicy
        lastErrorMessage = nil

        if !newPolicy.allowsExternalFolderSync {
            stopExternalFolderWatcher()
        }

        if newPolicy.allowsCloudKitSync {
            cloudKitStatus = cloudKitConflicts.isEmpty ? .idle : .needsConflictResolution(cloudKitConflicts.count)
            if let engine = cloudKitEngine {
                Task { try? await engine.updatePolicy(newPolicy) }
            }
        } else {
            cloudKitEngine = nil
            cloudKitStatus = .disabled
        }
    }

    // MARK: - CloudKit Multi-Device Sync (Purlory-Managed Vaults Only)

    /// Triggers an immediate CloudKit sync pass if and only if `policy.allowsCloudKitSync == true`.
    /// Stays 100% inert in `.localOnly` mode and surfaces policy error if misused on an external folder.
    public func syncCloudKitNow() async {
        if policy.ownership == .externalFolder {
            let error = VaultSyncPolicyError.cloudKitForbiddenForExternalFolder
            lastErrorMessage = error.localizedDescription
            cloudKitStatus = .disabled
            return
        }
        guard policy.allowsCloudKitSync else {
            cloudKitStatus = .disabled
            return
        }

        cloudKitStatus = .syncing
        lastErrorMessage = nil

        let engine = resolveCloudKitEngine()
        do {
            try await engine.updatePolicy(policy)
            let outcome = try await engine.syncNow()
            pendingCloudKitUploadCount = await engine.pendingChangeCount()
            cloudKitConflicts = await engine.unresolvedConflicts()

            switch outcome {
            case .disabledLocalOnly:
                cloudKitStatus = .disabled
            case .synced(let summary):
                lastCloudKitSyncDate = summary.syncedAt
                cloudKitStatus = .idle
            case .syncedWithConflicts(let summary):
                lastCloudKitSyncDate = summary.syncedAt
                cloudKitStatus = .needsConflictResolution(summary.conflictCount)
            }
        } catch {
            pendingCloudKitUploadCount = await engine.pendingChangeCount()
            cloudKitConflicts = await engine.unresolvedConflicts()
            lastErrorMessage = error.localizedDescription
            cloudKitStatus = .error(error.localizedDescription)
        }
    }

    public func resolveCloudKitConflict(
        id conflictID: UUID,
        resolution: VaultCloudKitConflictResolution
    ) async throws {
        guard policy.allowsCloudKitSync else {
            throw VaultSyncPolicyError.cloudKitDisabledInLocalOnlyMode
        }
        let engine = resolveCloudKitEngine()
        try await engine.resolveConflict(id: conflictID, resolution: resolution)
        pendingCloudKitUploadCount = await engine.pendingChangeCount()
        cloudKitConflicts = await engine.unresolvedConflicts()
        cloudKitStatus = cloudKitConflicts.isEmpty ? .idle : .needsConflictResolution(cloudKitConflicts.count)
    }

    public func inspectCloudKitConflictForRebaseline(
        id conflictID: UUID
    ) async throws -> VaultCloudKitRebaselinePreview {
        guard policy.allowsCloudKitSync else {
            throw VaultSyncPolicyError.cloudKitDisabledInLocalOnlyMode
        }
        let engine = resolveCloudKitEngine()
        return try await engine.inspectConflictForRebaseline(id: conflictID)
    }

    public func confirmRebaselineAndResolve(
        id conflictID: UUID,
        confirmedDiskHash: String?,
        resolution: VaultCloudKitConflictResolution
    ) async throws {
        guard policy.allowsCloudKitSync else {
            throw VaultSyncPolicyError.cloudKitDisabledInLocalOnlyMode
        }
        let engine = resolveCloudKitEngine()
        try await engine.confirmRebaselineAndResolve(
            id: conflictID,
            confirmedDiskHash: confirmedDiskHash,
            resolution: resolution
        )
        pendingCloudKitUploadCount = await engine.pendingChangeCount()
        cloudKitConflicts = await engine.unresolvedConflicts()
        cloudKitStatus = cloudKitConflicts.isEmpty ? .idle : .needsConflictResolution(cloudKitConflicts.count)
    }

    package func seedUnresolvedCloudKitConflicts(_ conflicts: [VaultCloudKitConflict]) {
        cloudKitConflicts = conflicts
        if policy.allowsCloudKitSync {
            cloudKitStatus = conflicts.isEmpty ? .idle : .needsConflictResolution(conflicts.count)
        }
    }

    package func refreshCloudKitConflictsFromStore() async {
        if let engine = cloudKitEngine {
            cloudKitConflicts = await engine.unresolvedConflicts()
        } else if let persisted = try? await store.loadCloudKitConflicts() {
            cloudKitConflicts = persisted
        }
        if policy.allowsCloudKitSync {
            cloudKitStatus = cloudKitConflicts.isEmpty ? .idle : .needsConflictResolution(cloudKitConflicts.count)
        }
    }

    // MARK: - External Folder FSEvents Sync (External Folders Only)

    public func startExternalFolderWatcher(
        projectID: WritingProjectID,
        generation: UInt64,
        bufferStatesProvider: @escaping @Sendable () async -> [WritingDocumentID: VaultV2EditorBufferState] = { [:] },
        onEvent: (@MainActor (VaultV2ExternalChangeEvent) -> Void)? = nil
    ) throws {
        guard policy.allowsExternalFolderSync else {
            throw VaultSyncPolicyError.externalFolderModeRequiresExternalVault
        }
        stopExternalFolderWatcher()
        let watcher = try VaultV2ExternalWatcher(
            store: store,
            projectID: projectID,
            generation: generation,
            bufferStatesProvider: bufferStatesProvider
        )
        try watcher.start()
        externalWatcher = watcher
        externalWatcherTask = Task { @MainActor [weak self] in
            for await event in watcher.events {
                guard !Task.isCancelled, let self else { break }
                if case .conflict(let conflict) = event {
                    self.externalConflicts.removeAll { $0.documentID == conflict.documentID }
                    self.externalConflicts.append(conflict)
                }
                onEvent?(event)
            }
        }
    }

    public func stopExternalFolderWatcher() {
        externalWatcherTask?.cancel()
        externalWatcherTask = nil
        externalWatcher?.stop()
        externalWatcher = nil
    }

    package func seedExternalConflictsForTesting(_ conflicts: [VaultV2Conflict]) {
        externalConflicts = conflicts
    }

    public func resolveExternalConflict(
        id conflictID: UUID,
        resolution: VaultV2ConflictResolution
    ) async throws {
        guard let conflict = externalConflicts.first(where: { $0.id == conflictID }) else { return }
        switch resolution {
        case .keepLocal:
            _ = try await store.updateDocument(id: conflict.documentID, body: conflict.localUnsavedBody)
        case .acceptExternal:
            _ = try await store.acceptExternalVersion(
                id: conflict.documentID,
                expectedContentHash: conflict.externalContentHash
            )
        case .saveBothAsCopy(let copyTitle):
            _ = try await store.updateDocument(id: conflict.documentID, body: conflict.localUnsavedBody)
            let copy = WritingDocument(
                id: WritingDocumentID(),
                title: copyTitle,
                body: conflict.externalDiskBody,
                kind: VaultV2Layout.inferDocumentKind(forRelativePath: conflict.relativePath)
            )
            _ = try await store.createDocument(
                copy,
                inFolder: VaultV2Layout.folderPath(forRelativePath: conflict.relativePath)
            )
        }
        if let currentIndex = externalConflicts.firstIndex(where: { $0.id == conflictID }) {
            externalConflicts.remove(at: currentIndex)
        }
    }

    private func resolveCloudKitEngine() -> VaultCloudKitSyncEngine {
        if let existing = cloudKitEngine {
            return existing
        }
        let created: VaultCloudKitSyncEngine
        if let factory = cloudKitTransportFactory {
            created = VaultCloudKitSyncEngine(
                store: store,
                policy: policy,
                deviceID: deviceID,
                transportFactory: factory
            )
        } else {
            created = VaultCloudKitSyncEngine(
                store: store,
                policy: policy,
                deviceID: deviceID
            )
        }
        cloudKitEngine = created
        return created
    }
}

// MARK: - CloudKit Multi-Device Conflict Resolution Sheet (Ready for Settings/Shell Wiring)

struct VaultCloudKitConflictSheet: View {
    @Bindable var coordinator: VaultSyncCoordinator
    let theme: PurloryTheme
    let close: () -> Void
    var onResolve: ((VaultCloudKitConflict, VaultCloudKitConflictResolution) async throws -> Void)? = nil
    var onInspectRebaseline: ((UUID) async throws -> VaultCloudKitRebaselinePreview)? = nil
    var onConfirmRebaseline: ((UUID, String?, VaultCloudKitConflictResolution) async throws -> Void)? = nil
    var onResolved: (() async -> Void)? = nil

    @State private var resolvingID: UUID?
    @State private var errorMessage: String?
    @State private var rebaselinePreview: VaultCloudKitRebaselinePreview?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "icloud.slash")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(theme.warningC)
                Text("iCloud 다기기 동기화 충돌 해결")
                    .purloryUIFont(15, .semibold)
                    .foregroundStyle(theme.inkC)
                Spacer()
                Button("닫기", action: close)
                    .buttonStyle(EditorialGhostButtonStyle(theme: theme))
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("purlory.cloudkit.conflict.close")
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 16)

            Rectangle().fill(theme.sepC).frame(height: 1)

            if let errorMessage {
                Text(errorMessage)
                    .purloryUIFont(11.5)
                    .foregroundStyle(theme.dangerC)
                    .padding(.horizontal, 22)
                    .padding(.top, 12)
            }

            if coordinator.cloudKitConflicts.isEmpty {
                VStack(spacing: 8) {
                    Text("해결할 동기화 충돌이 없습니다.")
                        .purloryUIFont(13, .medium)
                        .foregroundStyle(theme.ink2C)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(coordinator.cloudKitConflicts) { conflict in
                            conflictCard(conflict)
                        }
                    }
                    .padding(22)
                }
            }
        }
        .frame(width: 640, height: 520)
        .background(theme.editorSurfaceC)
        .foregroundStyle(theme.inkC)
    }

    private func conflictCard(_ conflict: VaultCloudKitConflict) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(conflict.title)
                    .purloryUIFont(13, .semibold)
                Spacer()
                Text(conflict.relativePath)
                    .purloryUIFont(10.5)
                    .foregroundStyle(theme.ink3C)
            }

            HStack(alignment: .top, spacing: 12) {
                previewColumn("이 기기 원고", text: conflict.localText ?? "(바이너리 데이터)")
                previewColumn(
                    "다른 기기 원고",
                    text: conflict.isRemoteDeletion
                        ? "(다른 기기에서 삭제됨)"
                        : (conflict.remoteText ?? "(바이너리 데이터)")
                )
            }

            if conflict.diskBaselineHash == nil || rebaselinePreview?.conflictID == conflict.id {
                VStack(alignment: .leading, spacing: 8) {
                    Text("기준 파일 해시가 없거나 변경되어 3개 버전을 직접 확인해야 합니다.")
                        .purloryUIFont(11, .medium)
                        .foregroundStyle(theme.warningC)
                    if let preview = rebaselinePreview, preview.conflictID == conflict.id {
                        HStack(alignment: .top, spacing: 10) {
                            previewColumn("보존된 로컬 초안", text: preview.localDraftText)
                            previewColumn("현재 디스크 파일", text: preview.currentDiskText)
                            previewColumn("다른 기기 원고", text: preview.remoteText)
                        }
                        HStack(spacing: 8) {
                            Button("확인 후 이 기기 유지") {
                                confirmRebaseline(conflict, preview: preview, resolution: .keepLocal)
                            }
                            .buttonStyle(EditorialSecondaryButtonStyle(theme: theme))
                            Button(conflict.isRemoteDeletion ? "확인 후 삭제 반영" : "확인 후 다른 기기 적용") {
                                confirmRebaseline(conflict, preview: preview, resolution: .acceptRemote)
                            }
                            .buttonStyle(EditorialSecondaryButtonStyle(theme: theme))
                            if !conflict.isRemoteDeletion && conflict.recordID.recordType != .projectMetadata {
                                Button("확인 후 둘 다 보존") {
                                    confirmRebaseline(
                                        conflict,
                                        preview: preview,
                                        resolution: .saveBothAsCopy(copyTitle: "\(conflict.title) (충돌 사본)")
                                    )
                                }
                                .buttonStyle(EditorialPrimaryButtonStyle(theme: theme))
                            }
                        }
                        .disabled(resolvingID == conflict.id)
                    } else {
                        Button("현재 디스크 파일과 3자 비교하기") {
                            loadRebaselinePreview(for: conflict)
                        }
                        .buttonStyle(EditorialSecondaryButtonStyle(theme: theme))
                        .disabled(resolvingID == conflict.id)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    Button("이 기기 내용 유지") {
                        resolve(conflict, with: .keepLocal)
                    }
                    .buttonStyle(EditorialSecondaryButtonStyle(theme: theme))

                    Button(conflict.isRemoteDeletion ? "삭제 반영" : "다른 기기 내용 적용") {
                        resolve(conflict, with: .acceptRemote)
                    }
                    .buttonStyle(EditorialSecondaryButtonStyle(theme: theme))

                    if !conflict.isRemoteDeletion && conflict.recordID.recordType != .projectMetadata {
                        Button("둘 다 사본으로 보존") {
                            resolve(conflict, with: .saveBothAsCopy(copyTitle: "\(conflict.title) (충돌 사본)"))
                        }
                        .buttonStyle(EditorialPrimaryButtonStyle(theme: theme))
                        .padding(.horizontal, 10)
                    }
                }
                .disabled(resolvingID == conflict.id)
                if !conflict.isRemoteDeletion && conflict.recordID.recordType == .projectMetadata {
                    Text("프로젝트 메타데이터 충돌은 사본 복제를 지원하지 않으므로 ‘이 기기 내용 유지’ 또는 ‘다른 기기 내용 적용’을 선택하세요.")
                        .purloryUIFont(11)
                        .foregroundStyle(theme.ink3C)
                }
            }
        }
        .padding(14)
        .background(theme.cardSurfaceC, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(theme.sepStrongC, lineWidth: 1)
        )
    }

    private func previewColumn(_ heading: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(heading)
                .purloryUIFont(10.5, .semibold)
                .foregroundStyle(theme.ink2C)
            Text(text.prefix(400))
                .purloryUIFont(11)
                .foregroundStyle(theme.inkC)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(theme.editorSurfaceC, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func resolve(_ conflict: VaultCloudKitConflict, with resolution: VaultCloudKitConflictResolution) {
        resolvingID = conflict.id
        errorMessage = nil
        Task { @MainActor in
            defer { resolvingID = nil }
            do {
                if let onResolve {
                    try await onResolve(conflict, resolution)
                } else {
                    try await coordinator.resolveCloudKitConflict(id: conflict.id, resolution: resolution)
                }
                await onResolved?()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func loadRebaselinePreview(for conflict: VaultCloudKitConflict) {
        resolvingID = conflict.id
        errorMessage = nil
        Task { @MainActor in
            defer { resolvingID = nil }
            do {
                if let onInspectRebaseline {
                    rebaselinePreview = try await onInspectRebaseline(conflict.id)
                } else {
                    rebaselinePreview = try await coordinator.inspectCloudKitConflictForRebaseline(id: conflict.id)
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func confirmRebaseline(
        _ conflict: VaultCloudKitConflict,
        preview: VaultCloudKitRebaselinePreview,
        resolution: VaultCloudKitConflictResolution
    ) {
        resolvingID = conflict.id
        errorMessage = nil
        Task { @MainActor in
            defer { resolvingID = nil }
            do {
                if let onConfirmRebaseline {
                    try await onConfirmRebaseline(conflict.id, preview.currentDiskHash, resolution)
                } else {
                    try await coordinator.confirmRebaselineAndResolve(
                        id: conflict.id,
                        confirmedDiskHash: preview.currentDiskHash,
                        resolution: resolution
                    )
                }
                rebaselinePreview = nil
                await onResolved?()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
