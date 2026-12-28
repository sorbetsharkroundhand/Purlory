import AppKit
import PurloryDocumentEngine
import PurloryFoundation
import PurloryInference
import PurloryIntelligence
import PurloryStorage
import SwiftUI

/// Progressive-disclosure version control for manuscripts:
/// 1. Save Version  2. Compare Versions  3. Split Branch  4. Merge Drafts  5. Restore Version.
/// Branch switching and merging stay hidden until the writer creates a second flow.
/// Project-wide remote GitHub backup lives in its own dedicated `RemoteBackupSheet`.
struct ManuscriptVersionsView: View {
    @Bindable var session: ProjectSession
    let requests: ProjectEditorRequests
    let theme: PurloryTheme
    let close: () -> Void
    var remoteBackup: ProjectRemoteBackupController?
    var openRemoteBackup: (() -> Void)?

    @State private var versions: [ManuscriptVersion] = []
    @State private var branchState = ManuscriptBranchState(documentID: WritingDocumentID())
    @State private var historyPair: ManuscriptHistoryPair?
    @State private var comparison: ManuscriptComparison?
    @State private var mergePreview: (
        branch: String,
        identity: ProjectRuntimeIdentity,
        sourceHeadID: UUID,
        merge: ManuscriptThreeWayMerge
    )?
    @State private var mergeResolutions: [Int: ManuscriptThreeWayMerge.Resolution] = [:]
    @State private var label = ""
    @State private var newBranchName = ""
    @State private var showingBranchPrompt = false
    @State private var message: String?
    @State private var saving = false

    private var availableBranches: [String] {
        var names = branchState.branches.map(\.name)
        for v in versions where !names.contains(v.branchName) {
            names.append(v.branchName)
        }
        if names.isEmpty { names.append(ManuscriptVersion.defaultBranchName) }
        return names
    }

    private var hasMultipleBranches: Bool {
        availableBranches.count > 1
    }

    private var visibleVersions: [ManuscriptVersion] {
        guard hasMultipleBranches else { return versions }
        return versions.filter { $0.branchName == branchState.activeBranch }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerBar
                .padding(.horizontal, 22)
                .padding(.top, 18)
                .padding(.bottom, 14)

            captureToolbar
                .padding(.horizontal, 22)
                .padding(.bottom, 14)

            if showingBranchPrompt {
                branchPromptBar
                    .padding(.horizontal, 22)
                    .padding(.bottom, 12)
            }

            if let message {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 11))
                        .foregroundStyle(theme.novelC)
                    Text(message)
                        .purloryUIFont(11.5)
                        .foregroundStyle(theme.ink2C)
                        .textSelection(.enabled)
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 10)
            }

            Rectangle().fill(theme.sepC).frame(height: 1)

            HStack(alignment: .top, spacing: 0) {
                timelineSidebar
                    .frame(width: 220)
                Rectangle().fill(theme.sepC).frame(width: 1)
                detailWorkspace
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxHeight: .infinity)
        }
        .frame(width: 840, height: 580)
        .purloryUIFont(12)
        .foregroundStyle(theme.inkC)
        .background(theme.editorSurfaceC)
        .accessibilityElement(children: .contain)
        .onAppear { refresh() }
        .onChange(of: session.runtimeIdentity?.key) { _, _ in comparison = nil
            historyPair = nil
            mergePreview = nil
            refresh()
        }
    }

    // MARK: - Header & Toolbars

    private var headerBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text("원고 기록")
                        .purloryUIFont(16, .semibold)
                    if hasMultipleBranches {
                        branchMenus
                    }
                }
                Text("중요한 시점의 원고를 남겨 비교하거나, 다른 전개를 부담 없이 시험해 보세요.")
                    .purloryUIFont(11.5)
                    .foregroundStyle(theme.ink3C)
            }
            Spacer()
            if let openRemoteBackup {
                remoteStatusPill(openRemoteBackup)
            }
            Button("닫기", action: close)
                .buttonStyle(EditorialGhostButtonStyle(theme: theme))
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("purlory.versions.close")
        }
    }

    @ViewBuilder
    private var branchMenus: some View {
        Menu {
            ForEach(availableBranches, id: \.self) { branch in
                Button {
                    switchBranch(to: branch)
                } label: {
                    if branch == branchState.activeBranch {
                        Label(branch, systemImage: "checkmark")
                    } else {
                        Text(branch)
                    }
                }
            }
        } label: {
            Label(branchState.activeBranch, systemImage: "arrow.triangle.branch")
                .purloryUIFont(11, .medium)
                .foregroundStyle(theme.novelC)
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(theme.novelBgC, in: Capsule())
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(saving || !session.isEditorEditable)
        .accessibilityIdentifier("purlory.versions.branch-picker")

        Menu {
            ForEach(availableBranches.filter { $0 != branchState.activeBranch }, id: \.self) { other in
                Button("‘\(other)’ 합치기…") { startMerge(from: other) }
            }
        } label: {
            Label("원고 합치기", systemImage: "arrow.triangle.merge")
                .purloryUIFont(11, .medium)
                .foregroundStyle(theme.ink2C)
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(theme.hoverC, in: Capsule())
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(saving || !session.isEditorEditable)
        .accessibilityIdentifier("purlory.versions.merge-menu")
    }

    private func remoteStatusPill(_ action: @escaping () -> Void) -> some View {
        let hasConflict = remoteBackup?.divergedConflict != nil
        let isConfigured = remoteBackup?.isConfigured == true
        let pillTitle: String = {
            if hasConflict { return "원격 충돌 해결" }
            if let remoteBackup, isConfigured { return remoteBackup.shortRepositoryName }
            return "원격 백업"
        }()
        return Button(action: action) {
            HStack(spacing: 6) {
                Circle()
                    .fill(hasConflict ? theme.warningC : (isConfigured ? theme.novelC : theme.ink3C.opacity(0.5)))
                    .frame(width: 6, height: 6)
                Image(systemName: hasConflict ? "exclamationmark.icloud" : "icloud.and.arrow.up")
                    .font(.system(size: 11, weight: .medium))
                Text(pillTitle)
                    .purloryUIFont(11, .medium)
                    .lineLimit(1)
            }
            .foregroundStyle(hasConflict ? theme.warningC : (isConfigured ? theme.novelC : theme.ink2C))
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(
                hasConflict ? theme.warningC.opacity(0.12) : (isConfigured ? theme.novelBgC : theme.hoverC),
                in: Capsule()
            )
            .overlay(
                Capsule().stroke(hasConflict ? theme.warningC.opacity(0.35) : theme.sepC, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(!session.isEditorEditable)
        .accessibilityIdentifier("purlory.versions.remote-toggle")
    }

    private var captureToolbar: some View {
        HStack(spacing: 8) {
            TextField("기록 메모 (비워두면 자동 이름)", text: $label)
                .textFieldStyle(.plain)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(theme.cardSurfaceC, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(theme.sepStrongC, lineWidth: 1)
                )
                .onSubmit { if !saving, session.isEditorEditable { capture(scene: false) } }

            Button {
                capture(scene: false)
            } label: {
                Text("버전 저장")
                    .purloryUIFont(11.5, .semibold)
                    .padding(.horizontal, 12).padding(.vertical, 7)
            }
            .buttonStyle(EditorialPrimaryButtonStyle(theme: theme))
            .accessibilityIdentifier("purlory.versions.capture-document")

            Button("현재 장면만 저장") { capture(scene: true) }
                .buttonStyle(EditorialSecondaryButtonStyle(theme: theme))
                .disabled(sceneOffset == nil)
                .accessibilityIdentifier("purlory.versions.capture-scene")
        }
        .disabled(saving || !session.isEditorEditable)
    }

    private var branchPromptBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.triangle.branch")
                .foregroundStyle(theme.novelC)
            TextField("새 흐름 이름 (예: 다른 결말, 대안 초고)", text: $newBranchName)
                .textFieldStyle(.plain)
                .padding(.horizontal, 9).padding(.vertical, 6)
                .background(theme.editorSurfaceC, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(theme.sepStrongC, lineWidth: 1))
                .accessibilityIdentifier("purlory.versions.branch-name")
            Button {
                createBranch()
            } label: {
                Text("갈림길 만들기")
                    .purloryUIFont(11.5, .semibold)
                    .padding(.horizontal, 10).padding(.vertical, 6)
            }
            .buttonStyle(EditorialPrimaryButtonStyle(theme: theme))
            .disabled(newBranchName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || saving)
            .accessibilityIdentifier("purlory.versions.branch-confirm")
            Button("취소") { showingBranchPrompt = false
                newBranchName = ""
            }
            .buttonStyle(EditorialGhostButtonStyle(theme: theme))
        }
        .padding(10)
        .background(theme.cardSurfaceC, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(theme.sepStrongC, lineWidth: 1))
    }

    // MARK: - Timeline Sidebar & Detail Workspace

    private var timelineSidebar: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                if visibleVersions.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("아직 저장한 기록이 없습니다.")
                            .purloryUIFont(12, .medium)
                            .foregroundStyle(theme.ink2C)
                        Text("위에서 ‘버전 저장’을 누르면 현재 원고의 스냅샷이 쌓입니다.")
                            .purloryUIFont(11)
                            .foregroundStyle(theme.ink3C)
                    }
                    .padding(14)
                }
                ForEach(visibleVersions) { version in
                    let isSelected = comparison?.version.id == version.id
                    Button { compare(version) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(isSelected ? theme.novelC : theme.ink3C.opacity(0.45))
                                    .frame(width: 6, height: 6)
                                Text(version.label)
                                    .purloryUIFont(12, isSelected ? .semibold : .medium)
                                    .foregroundStyle(theme.inkC)
                                    .lineLimit(1)
                            }
                            Text((version.scope == .document ? "문서 · " : "장면 · ")
                                + (hasMultipleBranches ? "\(version.branchName) · " : "")
                                + version.createdAt.formatted(date: .abbreviated, time: .shortened))
                                .purloryUIFont(10)
                                .foregroundStyle(theme.ink3C)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10).padding(.vertical, 9)
                        .background(
                            isSelected ? theme.novelBgC : theme.hoverC.opacity(0.65),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(isSelected ? theme.novelC.opacity(0.35) : .clear, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if let base = comparison?.version, base.id != version.id {
                            Button("선택한 기록과 비교") {
                                do { historyPair = try ManuscriptHistoryPair(base, version)
                                    message = nil
                                } catch { message = error.localizedDescription }
                            }
                        }
                    }
                    .accessibilityLabel("\(version.label) 비교")
                    .accessibilityIdentifier("purlory.versions.compare.\(version.id.uuidString)")
                }
            }
            .padding(14)
        }
        .background(theme.cardSurfaceC.opacity(0.55))
    }

    @ViewBuilder
    private var detailWorkspace: some View {
        if let mergePreview {
            mergeWorkbench(mergePreview.branch, merge: mergePreview.merge)
                .padding(18)
        } else if let pair = historyPair {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("비교 중  \(pair.first.label) ↔ \(pair.second.label)").lineLimit(1)
                    Spacer()
                    Button("현재 원고와 다시 비교") {
                        guard let source = session.selectedDocumentSnapshot else { return }
                        do {
                            comparison = try pair.compareWithLive(source)
                            historyPair = nil
                        } catch { message = error.localizedDescription }
                    }
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if pair.changes.isEmpty { Text("두 기록의 원문이 같습니다.") }
                        ForEach(pair.changes) { change in
                            HStack(alignment: .top, spacing: 14) {
                                originalColumn(pair.first.label, change.saved)
                                Rectangle().fill(theme.sepC).frame(width: 1)
                                originalColumn(pair.second.label, change.current)
                            }
                        }
                    }
                }
            }.padding(18)
        } else if let comparison {
            comparisonWorkbench(comparison)
                .padding(18)
        } else {
            VStack(spacing: 12) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(theme.ink3C.opacity(0.65))
                Text("왼쪽 기록을 선택하면 저장된 원문과 현재 원고를 나란히 비교합니다.")
                    .purloryUIFont(12)
                    .foregroundStyle(theme.ink2C)
                if !showingBranchPrompt {
                    Button {
                        showingBranchPrompt = true
                    } label: {
                        Label("현재 원고에서 다른 흐름(갈림길) 나누기…", systemImage: "arrow.triangle.branch")
                            .purloryUIFont(11.5, .medium)
                            .foregroundStyle(theme.novelC)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(theme.novelBgC, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("purlory.versions.branch-create")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .padding(24)
        }
    }

    private func comparisonWorkbench(_ comparison: ManuscriptComparison) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("\(comparison.changes.count)개 변경 구간")
                    .purloryUIFont(13, .semibold)
                Spacer()
                if comparison.version.scope == .document {
                    Button {
                        showingBranchPrompt = true
                    } label: {
                        Label("여기서 갈림길 나누기", systemImage: "arrow.triangle.branch")
                    }
                    .buttonStyle(EditorialSecondaryButtonStyle(theme: theme))
                    .disabled(saving || !session.isEditorEditable)
                    .accessibilityIdentifier("purlory.versions.branch-from-version")
                }
                Button(comparison.version.scope == .document ? "문서 전체 복원" : "장면 전체 복원") { restore(comparison) }
                    .buttonStyle(EditorialSecondaryButtonStyle(theme: theme))
                    .disabled(!canRestore(comparison) || comparison.changes.isEmpty)
                    .accessibilityIdentifier("purlory.versions.restore-all")
            }
            if comparison.identity != session.runtimeIdentity {
                Text("원고가 바뀌었습니다. 왼쪽 기록을 선택해 다시 비교해 주세요.")
                    .purloryUIFont(11.5)
                    .foregroundStyle(theme.ink2C)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if comparison.changes.isEmpty {
                        Text("현재 원고와 같습니다.")
                            .foregroundStyle(theme.ink2C)
                            .padding(.top, 12)
                    }
                    ForEach(comparison.changes) { change in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(alignment: .top, spacing: 14) {
                                originalColumn("저장된 원문", change.saved)
                                Rectangle().fill(theme.sepC).frame(width: 1)
                                originalColumn("현재 원문", change.current)
                            }
                            HStack {
                                Spacer()
                                Button("이 변경 구간 복원") { restore(comparison, change: change.id) }
                                    .buttonStyle(EditorialSecondaryButtonStyle(theme: theme))
                                    .disabled(!canRestore(comparison))
                            }
                        }
                        .padding(12)
                        .background(theme.cardSurfaceC, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(
                            theme.sepStrongC,
                            lineWidth: 1
                        ))
                    }
                }
            }
        }
    }

    private func mergeWorkbench(_ branch: String, merge: ManuscriptThreeWayMerge) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("‘\(branch)’ 흐름을 ‘\(branchState.activeBranch)’에 합치기")
                    .purloryUIFont(13, .semibold)
                Spacer()
                Button("취소") { mergePreview = nil
                    mergeResolutions = [:]
                }
                .buttonStyle(EditorialGhostButtonStyle(theme: theme))
                Button {
                    confirmMerge(from: branch)
                } label: {
                    Text("합치기 적용")
                        .purloryUIFont(11.5, .semibold)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                }
                .buttonStyle(EditorialPrimaryButtonStyle(theme: theme))
                .disabled(saving || !session.isEditorEditable)
                .accessibilityIdentifier("purlory.versions.merge-apply")
            }
            if merge.conflicts.isEmpty {
                Text("겹치는 문단 충돌 없이 자동으로 깔끔하게 합칠 수 있습니다.")
                    .foregroundStyle(theme.ink2C)
                ScrollView {
                    Text(merge.resolvedText())
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(theme.cardSurfaceC, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(
                            theme.sepStrongC,
                            lineWidth: 1
                        ))
                }
            } else {
                Text("\(merge.conflicts.count)개 문단에서 두 흐름의 내용이 다릅니다. 남길 문단을 선택해 주세요.")
                    .foregroundStyle(theme.ink2C)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(merge.conflicts) { conflict in
                            VStack(alignment: .leading, spacing: 10) {
                                HStack(alignment: .top, spacing: 14) {
                                    originalColumn("현재 흐름 (\(branchState.activeBranch))", conflict.ours)
                                    Rectangle().fill(theme.sepC).frame(width: 1)
                                    originalColumn("합칠 흐름 (\(branch))", conflict.theirs)
                                }
                                Picker("선택", selection: Binding(
                                    get: { mergeResolutions[conflict.id] ?? .ours },
                                    set: { mergeResolutions[conflict.id] = $0 }
                                )) {
                                    Text("현재 흐름 유지").tag(ManuscriptThreeWayMerge.Resolution.ours)
                                    Text("합칠 흐름 선택").tag(ManuscriptThreeWayMerge.Resolution.theirs)
                                    Text("둘 다 이어붙이기").tag(ManuscriptThreeWayMerge.Resolution.both)
                                }
                                .pickerStyle(.segmented)
                            }
                            .padding(12)
                            .background(theme.cardSurfaceC, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(
                                theme.sepStrongC,
                                lineWidth: 1
                            ))
                        }
                    }
                }
            }
        }
    }

    private func originalColumn(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).purloryUIFont(10, .semibold).foregroundStyle(theme.ink3C)
            Text(text.isEmpty ? "(없음)" : text).textSelection(.enabled)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Actions

    private var sceneOffset: Int? {
        guard let source = session.selectedDocumentSnapshot, let editor = requests.editor(for: source.identity.key),
              !editor.hasMarkedText(), editor.serialize().utf16.elementsEqual(source.body.utf16) else { return nil }
        return editor.writingProjectionCapture.nativeRows.sourceOffset(forNative: editor.selectedRange().location)
    }

    private func canRestore(_ comparison: ManuscriptComparison) -> Bool {
        session.isEditorEditable && comparison.identity == session.runtimeIdentity && !saving
            && requests.editor(for: comparison.identity.key)?.undoManager != nil
    }

    private func refresh() {
        historyPair = nil
        guard let source = session.selectedDocumentSnapshot else { versions = []
            return
        }
        branchState = ManuscriptBranchState.load(in: source.userData, documentID: source.identity.key.documentID)
        do { versions = try ManuscriptVersion.list(in: source.userData, documentID: source.identity.key.documentID) }
        catch { message = ManuscriptVersionError.invalidRecord.localizedDescription }
    }

    private func capture(scene: Bool) {
        let offset = scene ? sceneOffset : nil
        guard !scene || offset != nil else { return }
        let identity = session.runtimeIdentity, versionLabel = label
        saving = true
        message = nil
        Task { @MainActor in
            defer { saving = false }
            do {
                guard session.runtimeIdentity == identity else { throw ProjectSessionError.staleRuntime }
                _ = try await ManuscriptVersionActions.capture(
                    session: session,
                    requests: requests,
                    sceneAt: offset,
                    label: versionLabel
                )
                label = ""
                message = "원고 기록을 저장했습니다."
                refresh()
            } catch { message = error.localizedDescription }
        }
    }

    private func createBranch() {
        let targetName = newBranchName
        let base = comparison?.version
        let identity = session.runtimeIdentity
        saving = true
        message = nil
        Task { @MainActor in
            defer { saving = false }
            do {
                guard session.runtimeIdentity == identity else { throw ProjectSessionError.staleRuntime }
                _ = try await ManuscriptVersionActions.createBranch(
                    name: targetName,
                    from: base,
                    session: session,
                    requests: requests
                )
                newBranchName = ""
                showingBranchPrompt = false
                comparison = nil
                message = "‘\(targetName)’ 흐름으로 분기했습니다."
                refresh()
            } catch { message = error.localizedDescription }
        }
    }

    private func switchBranch(to branch: String) {
        saving = true
        message = nil
        Task { @MainActor in
            defer { saving = false }
            do {
                try await ManuscriptVersionActions.switchBranch(to: branch, session: session, requests: requests)
                comparison = nil
                mergePreview = nil
                message = "‘\(branch)’ 흐름으로 전환했습니다."
                refresh()
            } catch { message = error.localizedDescription }
        }
    }

    private func startMerge(from branch: String) {
        guard let source = session.selectedDocumentSnapshot else { return }
        do {
            let preview = try ManuscriptVersionActions.previewMerge(from: branch, in: source)
            mergeResolutions = [:]
            mergePreview = (branch, source.identity, preview.sourceHead.id, preview.merge)
            comparison = nil
            message = nil
        } catch { message = error.localizedDescription }
    }

    private func confirmMerge(from branch: String) {
        let chosen = mergeResolutions
        let expectedIdentity = mergePreview?.identity
        let expectedHeadID = mergePreview?.sourceHeadID
        saving = true
        message = nil
        Task { @MainActor in
            defer { saving = false }
            do {
                _ = try await ManuscriptVersionActions.applyMerge(
                    from: branch,
                    resolutions: chosen,
                    expectedIdentity: expectedIdentity,
                    expectedSourceHeadID: expectedHeadID,
                    session: session,
                    requests: requests
                )
                mergePreview = nil
                mergeResolutions = [:]
                message = "‘\(branch)’ 흐름을 현재 원고에 합쳤습니다."
                refresh()
            } catch { message = error.localizedDescription }
        }
    }

    private func compare(_ version: ManuscriptVersion) {
        historyPair = nil
        guard let source = session.selectedDocumentSnapshot else { return }
        do { mergePreview = nil
            comparison = try version.comparison(with: source)
            message = nil
        } catch { comparison = nil
            message = error.localizedDescription
        }
    }

    private func restore(_ comparison: ManuscriptComparison, change: Int? = nil) {
        do {
            try ManuscriptVersionActions.restore(comparison, change: change, session: session, requests: requests)
            self.comparison = nil
            message = "복원했습니다. 편집기의 실행 취소로 되돌릴 수 있습니다."
        } catch { message = error.localizedDescription }
    }
}
