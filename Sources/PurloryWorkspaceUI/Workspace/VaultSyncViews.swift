import AppKit
import PurloryFoundation
import PurloryStorage
import SwiftUI

/// Restrained single-material top banner rendered ONLY when an attached Vault v2 project
/// has unresolved external-edit conflicts, CloudKit sync conflicts, or a security violation.
struct VaultConflictBannerView: View {
    @Bindable var runtime: VaultWorkspaceRuntime
    @Bindable var session: ProjectSession
    let theme: PurloryTheme
    let openExternalConflicts: () -> Void
    let openCloudKitConflicts: () -> Void

    var body: some View {
        if runtime.shouldShowConflictBanner {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(theme.warningC)

                if runtime.pendingExternalConflictCount > 0 {
                    Text("외부에서 수정된 원고 충돌 \(runtime.pendingExternalConflictCount)건이 있습니다. 저장하지 않은 내용은 보호되고 있어요.")
                        .purloryUIFont(11.5, .medium)
                        .foregroundStyle(theme.inkC)
                        .lineLimit(1)
                } else if runtime.pendingCloudKitConflictCount > 0 {
                    Text("iCloud 다기기 동기화 충돌 \(runtime.pendingCloudKitConflictCount)건의 확인이 필요합니다.")
                        .purloryUIFont(11.5, .medium)
                        .foregroundStyle(theme.inkC)
                        .lineLimit(1)
                } else if let violation = runtime.externalChanges.lastSecurityViolation {
                    Text("보관함 밖 경로나 심볼릭 링크 변경을 차단했습니다: \(violation)")
                        .purloryUIFont(11.5, .medium)
                        .foregroundStyle(theme.dangerC)
                        .lineLimit(1)
                } else if let watcherError = runtime.externalChanges.watcherErrorMessage {
                    Text("외부 폴더 감시를 시작하지 못했습니다: \(watcherError)")
                        .purloryUIFont(11.5, .medium)
                        .foregroundStyle(theme.dangerC)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                if runtime.pendingExternalConflictCount > 0 {
                    Button("외부 충돌 해결", action: openExternalConflicts)
                        .buttonStyle(EditorialSecondaryButtonStyle(theme: theme))
                        .accessibilityIdentifier("purlory.vault.banner.resolve-external")
                }

                if runtime.pendingCloudKitConflictCount > 0 {
                    Button("동기화 충돌 해결", action: openCloudKitConflicts)
                        .buttonStyle(EditorialSecondaryButtonStyle(theme: theme))
                        .accessibilityIdentifier("purlory.vault.banner.resolve-cloudkit")
                }

                if !runtime.hasPendingConflicts, runtime.externalChanges.watcherErrorMessage != nil {
                    Button("감시 다시 시도") { runtime.retryExternalWatcher(session: session) }
                        .buttonStyle(EditorialSecondaryButtonStyle(theme: theme))
                        .accessibilityIdentifier("purlory.vault.banner.retry-watcher")
                }

                if !runtime.hasPendingConflicts,
                   runtime.externalChanges.watcherErrorMessage == nil,
                   runtime.externalChanges.lastSecurityViolation != nil {
                    Button("닫기") { runtime.clearSecurityViolation() }
                        .buttonStyle(EditorialGhostButtonStyle(theme: theme))
                        .accessibilityIdentifier("purlory.vault.banner.dismiss-security")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(theme.cardSurfaceC)
            .overlay(alignment: .bottom) {
                Rectangle().fill(theme.borderHairlineC).frame(height: 1)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("purlory.vault.conflict-banner")
        }
    }
}

/// Non-destructive conflict resolution sheet for external `.md` edits detected by `VaultV2ExternalWatcher`.
struct VaultExternalConflictSheet: View {
    @Bindable var runtime: VaultWorkspaceRuntime
    @Bindable var session: ProjectSession
    let theme: PurloryTheme
    let close: () -> Void

    @State private var resolvingID: UUID?
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "doc.badge.gearshape")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(theme.warningC)
                Text("외부 파일 편집 충돌 해결")
                    .purloryUIFont(15, .semibold)
                    .foregroundStyle(theme.inkC)
                Spacer()
                Button("닫기", action: close)
                    .buttonStyle(EditorialGhostButtonStyle(theme: theme))
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("purlory.vault.external-conflict.close")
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

            if runtime.externalChanges.pendingConflicts.isEmpty {
                VStack(spacing: 8) {
                    Text("해결할 외부 파일 충돌이 없습니다.")
                        .purloryUIFont(13, .medium)
                        .foregroundStyle(theme.ink2C)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(runtime.externalChanges.pendingConflicts) { conflict in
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
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("purlory.vault.external-conflict.sheet")
    }

    private func conflictCard(_ conflict: VaultV2Conflict) -> some View {
        let baseTitle = session.document(conflict.documentID)?.title
            ?? URL(fileURLWithPath: conflict.relativePath).deletingPathExtension().lastPathComponent
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(baseTitle)
                    .purloryUIFont(13, .semibold)
                Spacer()
                Text(conflict.relativePath)
                    .purloryUIFont(10.5)
                    .foregroundStyle(theme.ink3C)
            }

            HStack(alignment: .top, spacing: 12) {
                previewColumn("이 앱에서 편집 중인 내용", text: conflict.localUnsavedBody)
                previewColumn(
                    "디스크의 외부 파일 내용",
                    text: conflict.externalDiskBody.isEmpty ? "(외부에서 파일이 비워졌거나 삭제됨)" : conflict.externalDiskBody
                )
            }

            HStack(spacing: 8) {
                Button("이 앱 내용 유지") {
                    resolve(conflict, with: .keepLocal)
                }
                .buttonStyle(EditorialSecondaryButtonStyle(theme: theme))

                Button("외부 파일 적용") {
                    resolve(conflict, with: .acceptExternal)
                }
                .buttonStyle(EditorialSecondaryButtonStyle(theme: theme))

                Button("둘 다 사본으로 보존") {
                    resolve(conflict, with: .saveBothAsCopy(copyTitle: "\(baseTitle) (외부 사본)"))
                }
                .buttonStyle(EditorialPrimaryButtonStyle(theme: theme))
                .padding(.horizontal, 10)
            }
            .disabled(resolvingID == conflict.id)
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

    private func resolve(_ conflict: VaultV2Conflict, with resolution: VaultV2ConflictResolution) {
        resolvingID = conflict.id
        errorMessage = nil
        Task { @MainActor in
            defer { resolvingID = nil }
            do {
                try await runtime.resolveExternalConflict(conflict.id, resolution: resolution, session: session)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

/// Dedicated sheet opened from workspace pouch/tools to migrate/open Vault v2 and inspect sync policy.
struct VaultManagementSheet: View {
    @Bindable var session: ProjectSession
    @Bindable var runtime: VaultWorkspaceRuntime
    let theme: PurloryTheme
    let close: () -> Void
    let openRemoteBackup: () -> Void
    let openExternalConflicts: () -> Void
    let openCloudKitConflicts: () -> Void
    var onToast: ((String) -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "folder.badge.gearshape")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(theme.novelC)
                    Text("평문 보관함(Vault v2) · 동기화")
                        .purloryUIFont(15, .semibold)
                        .foregroundStyle(theme.inkC)
                }
                Spacer()
                Button("닫기", action: close)
                    .buttonStyle(EditorialGhostButtonStyle(theme: theme))
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("purlory.vault.sheet.close")
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 16)

            Rectangle().fill(theme.sepC).frame(height: 1)

            Form {
                VaultAndSyncSettingsSections(
                    session: session,
                    runtime: runtime,
                    theme: theme,
                    onOpenRemoteBackup: {
                        close()
                        openRemoteBackup()
                    },
                    onOpenExternalConflicts: {
                        close()
                        openExternalConflicts()
                    },
                    onOpenCloudKitConflicts: {
                        close()
                        openCloudKitConflicts()
                    },
                    onToast: onToast
                )
            }
            .formStyle(.grouped)
        }
        .frame(width: 540, height: 520)
        .background(theme.editorSurfaceC)
        .foregroundStyle(theme.inkC)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("purlory.vault.sheet")
        .onAppear {
            runtime.reconcileActiveProject(session: session)
        }
    }
}

/// Shared grouped Form sections for Vault v2 migration/opening and multi-device sync policy,
/// used by both `SettingsView` ("보관함·백업" tab) and `VaultManagementSheet`.
struct VaultAndSyncSettingsSections: View {
    @Bindable var session: ProjectSession
    @Bindable var runtime: VaultWorkspaceRuntime
    let theme: PurloryTheme
    var onOpenRemoteBackup: (() -> Void)?
    var onOpenExternalConflicts: (() -> Void)?
    var onOpenCloudKitConflicts: (() -> Void)?
    var onToast: ((String) -> Void)?

    var body: some View {
        Section("평문 마크다운 보관함 (Vault v2)") {
            if let vaultURL = runtime.activeVaultURL, let ownership = runtime.ownership {
                LabeledContent("연결 위치") {
                    Text(vaultURL.path)
                        .purloryUIFont(11)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                LabeledContent("보관함 유형") {
                    Text(ownership == .purloryManaged ? "Purlory 관리 보관함" : "외부 폴더")
                        .purloryUIFont(11, .medium)
                }
                HStack(spacing: 8) {
                    Button("Finder에서 보기") {
                        NSWorkspace.shared.activateFileViewerSelecting([vaultURL])
                    }
                    .accessibilityIdentifier("purlory.vault.reveal")

                    if runtime.pendingExternalConflictCount > 0, let onOpenExternalConflicts {
                        Button("외부 충돌 해결 (\(runtime.pendingExternalConflictCount))", action: onOpenExternalConflicts)
                            .accessibilityIdentifier("purlory.vault.open-external-conflicts")
                    }
                }
            } else {
                Text("현재 프로젝트는 기본 저장소에서 열려 있습니다. 원본을 건드리지 않고 평문 `.md` 보관함으로 복사하거나 기존 Vault v2 폴더를 열 수 있어요.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                Button("평문 보관함(Vault v2)으로 복사 이관…") {
                    startMigration()
                }
                .disabled(runtime.isBusy || session.activeProject == nil || session.isTransitioning)
                .accessibilityIdentifier("purlory.settings.vault.migrate")

                Button("기존 Vault v2 폴더 열기…") {
                    startOpenVault()
                }
                .disabled(runtime.isBusy || session.isTransitioning)
                .accessibilityIdentifier("purlory.settings.vault.open")
            }

            Text(
                "원고는 순수 UTF-8 `.md` 파일로 저장되고, 프로젝트 메타데이터는 `.purlory/`에 분리됩니다. AI 검색 인덱스(`.purlory/knowledge.sqlite3`, `.purlory/cache/`)는 동기화·백업에서 제외됩니다."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }

        Section("다기기 동기화 정책") {
            if let coordinator = runtime.syncCoordinator, let ownership = runtime.ownership {
                Picker("동기화 방식", selection: syncModeBinding(coordinator: coordinator, ownership: ownership)) {
                    Text("로컬 전용 (오프라인)").tag(VaultSyncMode.localOnly)
                    if ownership == .purloryManaged {
                        Text("iCloud 다기기 동기화 (CloudKit)").tag(VaultSyncMode.managedCloudKit)
                    } else {
                        Text("외부 폴더 실시간 감시 (FSEvents)").tag(VaultSyncMode.externalFolder)
                    }
                }
                .accessibilityIdentifier("purlory.settings.sync.mode")

                if ownership == .externalFolder {
                    Text("외부 폴더(iCloud Drive·Dropbox 등) 보관함에서는 이중 동기화 충돌을 막기 위해 CloudKit 동기화가 비활성화됩니다.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("기본값은 오프라인 로컬 전용입니다. iCloud 동기화를 켜야만 CloudKit이 초기화됩니다.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if coordinator.policy.allowsCloudKitSync {
                    HStack(spacing: 8) {
                        Button("지금 동기화") {
                            Task { @MainActor in
                                await runtime.syncCloudKitNow(session: session)
                                if let msg = runtime.lastStatusMessage { onToast?(msg) }
                            }
                        }
                        .disabled(coordinator.cloudKitStatus == .syncing)
                        .accessibilityIdentifier("purlory.settings.sync.now")

                        if !coordinator.cloudKitConflicts.isEmpty, let onOpenCloudKitConflicts {
                            Button(
                                "동기화 충돌 해결 (\(coordinator.cloudKitConflicts.count))",
                                action: onOpenCloudKitConflicts
                            )
                            .accessibilityIdentifier("purlory.settings.sync.conflicts")
                        }
                    }
                }
            } else {
                Text("평문 보관함(Vault v2)을 연결하면 로컬 전용, Purlory 관리 CloudKit 동기화, 또는 외부 폴더 감시를 선택할 수 있어요.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let onOpenRemoteBackup {
                Button("GitHub 원격 백업 열기…", action: onOpenRemoteBackup)
                    .accessibilityIdentifier("purlory.vault.open-remote-backup")
            }

            if let errorText = runtime.lastErrorMessage {
                Text(errorText)
                    .font(.caption)
                    .foregroundStyle(theme.dangerC)
            } else if let statusText = runtime.lastStatusMessage {
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(theme.novelC)
            }
        }
    }

    private func syncModeBinding(
        coordinator: VaultSyncCoordinator,
        ownership: VaultStorageOwnership
    ) -> Binding<VaultSyncMode> {
        Binding(
            get: { coordinator.policy.mode },
            set: { nextMode in
                guard nextMode != coordinator.policy.mode else { return }
                let nextPolicy = VaultSyncPolicy(
                    ownership: ownership,
                    mode: nextMode,
                    gitRemotePushEnabled: coordinator.policy.gitRemotePushEnabled
                )
                do {
                    try runtime.updateSyncPolicy(nextPolicy, session: session)
                } catch {
                    onToast?(error.localizedDescription)
                }
            }
        )
    }

    private func startMigration() {
        guard let project = session.activeProject else { return }
        guard let destination = VaultV2FilePanels.selectMigrationDestination(
            projectTitle: project.title,
            storageLocation: runtime.storageLocation
        ) else { return }

        Task { @MainActor in
            do {
                let report = try await runtime.migrateActiveProjectToVaultV2(
                    session: session,
                    destinationURL: destination
                )
                onToast?("평문 보관함으로 \(report.documentCount)개 문서를 복사했습니다")
            } catch {
                onToast?(error.localizedDescription)
            }
        }
    }

    private func startOpenVault() {
        guard let vaultURL = VaultV2FilePanels.selectExistingVaultFolder() else { return }
        Task { @MainActor in
            do {
                try await runtime.openVaultV2(at: vaultURL, session: session, keepSecurityScope: true)
                if let msg = runtime.lastStatusMessage { onToast?(msg) }
            } catch {
                onToast?(error.localizedDescription)
            }
        }
    }
}
