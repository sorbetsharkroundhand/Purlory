import PurloryDocumentEngine
import PurloryFoundation
import PurloryInference
import SwiftUI

/// Stitch screen 19 three-column Preferences layout replacing native TabView chrome:
/// left capsule navigation, center borderless settings rows, right live opaque Noto Serif KR preview.
public struct SettingsView: View {
    @ObservedObject private var settings: CompletionSettings
    private let completion: CompletionController?
    private let projectSession: ProjectSession?
    private let writingDiagnostics: WritingDiagnosticsRuntime?
    private let editorRequests: ProjectEditorRequests?
    private let vaultRuntime: VaultWorkspaceRuntime?
    @State private var fallbackVaultRuntime = VaultWorkspaceRuntime()
    @State private var externalConflictSheetVisible = false
    @State private var cloudKitConflictSheetVisible = false
    @State private var shortcutCategory = CommandCatalog.Category.all
    @State private var metrics = AcceptanceMetrics.Summary()
    @AppStorage(PurloryUserDefaultsKeys.appearance) private var appearance = ""
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @ObservedObject private var palette: PaletteSettings
    @State private var modelIDDraft = ""
    @State private var modelIDError: String?
    @State private var modelFileError: String?
    @State private var ownedModelIDs: [String] = []
    @State private var isChangingModel = false
    @State private var navigation = Navigation()

    @Observable
    final class Navigation {
        var selection: SettingsSection = .writingAndAppearance
        var advancedExpanded = false
    }

    enum SettingsSection: String, CaseIterable, Identifiable {
        case writingAndAppearance
        case predictionAndAdvanced
        case vaultAndBackup
        case helpAndShortcuts

        var id: String {
            rawValue
        }

        var label: String {
            switch self {
            case .writingAndAppearance: "글쓰기 · 모양"
            case .predictionAndAdvanced: "자동완성 · 고급"
            case .vaultAndBackup: "보관함 · 백업"
            case .helpAndShortcuts: "사용 방법 · 단축키"
            }
        }

        var eyebrow: String {
            switch self {
            case .writingAndAppearance: "WRITING & APPEARANCE"
            case .predictionAndAdvanced: "LOCAL COMPLETION & ADVANCED"
            case .vaultAndBackup: "VAULT & BACKUP"
            case .helpAndShortcuts: "GUIDE & SHORTCUTS"
            }
        }

        var heading: String {
            switch self {
            case .writingAndAppearance: "글쓰기 설정과 모양"
            case .predictionAndAdvanced: "자동완성과 고급 설정"
            case .vaultAndBackup: "보관함과 원격 백업"
            case .helpAndShortcuts: "단축키와 Markdown"
            }
        }

        var symbol: String {
            switch self {
            case .writingAndAppearance: "slider.horizontal.3"
            case .predictionAndAdvanced: "sparkles"
            case .vaultAndBackup: "externaldrive"
            case .helpAndShortcuts: "keyboard"
            }
        }
    }

    public init(
        settings: CompletionSettings = .shared,
        completion: CompletionController? = nil,
        projectSession: ProjectSession? = nil,
        writingDiagnostics: WritingDiagnosticsRuntime? = nil,
        editorRequests: ProjectEditorRequests? = nil,
        vaultRuntime: VaultWorkspaceRuntime? = nil,
        palette: PaletteSettings = .shared
    ) {
        _settings = ObservedObject(wrappedValue: settings)
        _palette = ObservedObject(wrappedValue: palette)
        self.completion = completion
        self.projectSession = projectSession
        self.writingDiagnostics = writingDiagnostics
        self.editorRequests = editorRequests
        self.vaultRuntime = vaultRuntime
    }

    init(settings: CompletionSettings, navigation: Navigation, projectSession: ProjectSession? = nil,
         editorRequests: ProjectEditorRequests? = nil, vaultRuntime: VaultWorkspaceRuntime? = nil,
         palette: PaletteSettings = .shared) {
        self.init(
            settings: settings,
            projectSession: projectSession,
            editorRequests: editorRequests,
            vaultRuntime: vaultRuntime,
            palette: palette
        )
        _navigation = State(initialValue: navigation)
    }

    private var activeVaultRuntime: VaultWorkspaceRuntime {
        vaultRuntime ?? fallbackVaultRuntime
    }

    public var body: some View {
        let theme = palette.theme(for: colorScheme)
        VStack(spacing: 0) {
            // Top bar mirroring Stitch 19.png header.
            HStack {
                Text("PURLORY  ·  PREFERENCES  —  \(navigation.selection.eyebrow)")
                    .font(PurloryFonts.monoUI(9.5, .medium))
                    .foregroundStyle(theme.workspaceMutedC)
                Spacer()
                Text("MACOS EDITION")
                    .font(PurloryFonts.monoUI(9.5, .medium))
                    .foregroundStyle(theme.workspaceMutedC)
            }
            .padding(.horizontal, 22)
            .padding(.top, 14)
            .padding(.bottom, 10)

            HStack(spacing: 0) {
                leftNavigation(theme: theme)
                    .frame(width: 210)
                    .padding(.leading, 14)
                    .padding(.bottom, 14)

                centerContent(theme: theme)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 22)
                    .padding(.bottom, 14)

                rightLivePreview(theme: theme)
                    .frame(width: 274)
                    .padding(.trailing, 16)
                    .padding(.bottom, 14)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Bottom telemetry-zero footer matching Stitch 19.png.
            HStack {
                Text("LOCAL VAULT  ·  ZERO TELEMETRY")
                    .font(PurloryFonts.monoUI(9.5, .medium))
                    .foregroundStyle(theme.workspaceMutedC)
                Spacer()
                Text("이 Mac에 저장됨  ·  UTF-8")
                    .font(PurloryFonts.monoUI(9.5))
                    .foregroundStyle(theme.workspaceMutedC)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 10)
            .background(theme.workspaceSurfaceC.opacity(0.6))
        }
        .frame(width: 920, height: 620)
        .preferredColorScheme(appearance == "dark" ? .dark : appearance == "light" ? .light : nil)
        .background(theme.frameSurfaceC)
        .tint(theme.blueC)
        .onAppear { syncModelIDDraft() }
        .onChange(of: settings.modelID) { _, _ in syncModelIDDraft() }
        .task {
            await AcceptanceMetrics.flush()
            metrics = await Task.detached(priority: .utility) {
                AcceptanceMetrics.summarize()
            }.value
            guard !Task.isCancelled else { return }
            ownedModelIDs = await ModelInstallationStore.shared.ownedModelIDs()
        }
    }

    // MARK: - Left Sidebar Navigation (Stitch 19.png)

    private func leftNavigation(theme: PurloryTheme) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "gearshape.2")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(theme.inkC)
                    .frame(width: 32, height: 32)
                    .background(theme.hoverC, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(projectSession?.projectPresentation?.title ?? "Purlory")
                        .purloryUIFont(12.5, .semibold)
                        .foregroundStyle(theme.inkC)
                        .lineLimit(1)
                    Text("PREFERENCES")
                        .font(PurloryFonts.monoUI(8.5, .medium))
                        .foregroundStyle(theme.workspaceMutedC)
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 18)

            ForEach(SettingsSection.allCases) { section in
                let active = navigation.selection == section
                Button {
                    withAnimation(WorkspaceHTMLStyle.animation(WorkspaceHTMLStyle.railSelectionDuration)) {
                        navigation.selection = section
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: section.symbol)
                            .font(.system(size: 13, weight: active ? .semibold : .regular))
                            .frame(width: 18)
                        Text(section.label)
                            .purloryUIFont(12.5, active ? .semibold : .regular)
                        Spacer()
                    }
                    .foregroundStyle(active ? theme.selectedRowInkC : theme.ink2C)
                    .padding(.horizontal, 14)
                    .frame(height: 38)
                    .background(active ? theme.activeBgC : .clear, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(WorkspacePillButtonStyle(theme: theme))
                .accessibilityAddTraits(active ? .isSelected : [])
                .accessibilityIdentifier("purlory.settings.nav.\(section.rawValue)")
            }

            Spacer()

            VStack(alignment: .leading, spacing: 3) {
                Text("OPEN DOCUMENT")
                    .font(PurloryFonts.monoUI(8.5, .medium))
                    .foregroundStyle(theme.workspaceMutedC)
                Text(projectSession?.selectedDocumentPresentation?.title ?? "열린 원고 없음")
                    .purloryUIFont(11.5, .medium)
                    .foregroundStyle(theme.ink2C)
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
        }
        .padding(.top, 8)
    }

    // MARK: - Center Content Column

    private func centerContent(theme: PurloryTheme) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(navigation.selection.eyebrow)
                        .font(PurloryFonts.monoUI(9.5, .medium))
                        .foregroundStyle(theme.workspaceMutedC)
                    Text(navigation.selection.heading)
                        .purloryUIFont(18, .semibold)
                        .foregroundStyle(theme.inkC)
                }

                switch navigation.selection {
                case .writingAndAppearance:
                    writingAndAppearanceContent(theme: theme)
                case .predictionAndAdvanced:
                    predictionAndAdvancedContent(theme: theme)
                case .vaultAndBackup:
                    vaultAndBackupContent(theme: theme)
                case .helpAndShortcuts:
                    helpAndShortcutsContent(theme: theme)
                }
            }
            .padding(.top, 6)
            .padding(.bottom, 16)
            .id(navigation.selection)
            .stitchAppear(offsetY: 4, duration: WorkspaceHTMLStyle.appearDuration)
        }
    }

    private func writingAndAppearanceContent(theme: PurloryTheme) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            settingsRow("글자 크기", theme: theme) {
                HStack(spacing: 4) {
                    ForEach([16.0, 17.0, 20.0], id: \.self) { size in
                        pillOption("\(Int(size))px", active: abs(settings.editorFontSize - size) < 0.5, theme: theme) {
                            settings.editorFontSize = size
                        }
                    }
                    Stepper(
                        "",
                        value: $settings.editorFontSize,
                        in: CompletionSettings.minFontSize ... CompletionSettings.maxFontSize,
                        step: 1
                    )
                    .labelsHidden()
                }
            }

            settingsRow("줄 간격", theme: theme) {
                HStack(spacing: 4) {
                    ForEach([1.6, 1.8, 2.0], id: \.self) { lh in
                        pillOption(
                            String(format: "%.1f", lh),
                            active: abs(settings.lineHeightMultiple - lh) < 0.05,
                            theme: theme
                        ) {
                            settings.lineHeightMultiple = CompletionSettings.stepLineHeightMultiple(lh, delta: 0)
                        }
                    }
                    Stepper(
                        "줄 간격",
                        value: Binding(
                            get: { settings.lineHeightMultiple },
                            set: { value in
                                let normalized = CompletionSettings.stepLineHeightMultiple(value, delta: 0)
                                guard normalized != settings.lineHeightMultiple else { return }
                                settings.lineHeightMultiple = normalized
                            }
                        ),
                        in: CompletionSettings.minLineHeightMultiple ... CompletionSettings.maxLineHeightMultiple,
                        step: CompletionSettings.lineHeightMultipleStep
                    )
                    .labelsHidden()
                    .accessibilityIdentifier("purlory.settings.line-spacing.stepper")
                    Button("기본값") { settings.resetLineHeightMultiple() }
                        .buttonStyle(.plain)
                        .purloryUIFont(11)
                        .foregroundStyle(settings.isDefaultLineHeightMultiple ? theme.workspaceMutedC : theme.blueC)
                        .disabled(settings.isDefaultLineHeightMultiple)
                        .padding(.leading, 4)
                        .accessibilityIdentifier("purlory.settings.line-spacing.reset")
                }
            }

            settingsRow("작가 필명 (EPUB 연동)", theme: theme) {
                TextField("필명 입력", text: $settings.authorName)
                    .textFieldStyle(.plain)
                    .purloryUIFont(12.5)
                    .foregroundStyle(theme.inkC)
                    .padding(.horizontal, 12)
                    .frame(width: 170, height: 32)
                    .background(theme.hoverC, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .autocorrectionDisabled()
            }

            if let projectSession, let writingDiagnostics {
                WritingDiagnosticsSettingsView(session: projectSession, runtime: writingDiagnostics)
            } else {
                caption("프로젝트를 열면 실시간 한국어 교정 설정을 바꿀 수 있어요.", theme: theme)
            }

            Rectangle().fill(theme.sepC).frame(height: 1)

            settingsRow("테마 모양", theme: theme) {
                HStack(spacing: 3) {
                    ForEach([("", "시스템"), ("light", "라이트"), ("dark", "다크")], id: \.0) { tag, label in
                        pillOption(label, active: appearance == tag, theme: theme) {
                            guard appearance != tag else { return }
                            WorkspaceThemeTransition.perform(
                                in: NSApp.keyWindow, workspace: editorRequests?.nativeEditor?.window,
                                reduceMotion: reducedMotion
                            ) {
                                appearance = tag
                            }
                        }
                    }
                }
                .padding(3)
                .background(theme.hoverC, in: Capsule())
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(PurloryThemePreset.allCases) { preset in
                    curatedThemeCard(preset, activeTheme: theme)
                }
            }

            if palette.enabled {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle").foregroundStyle(theme.warningC)
                    Text("이전 사용자 지정 색상이 유지되고 있어요.").purloryUIFont(11.5).foregroundStyle(theme.ink2C)
                    Spacer()
                    Button("기본 테마로 전환") { palette.selectPreset(palette.preset) }
                        .buttonStyle(.plain)
                        .purloryUIFont(11.5, .medium)
                        .foregroundStyle(theme.blueC)
                }
                .padding(10)
                .background(theme.hoverC, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }

    private func curatedThemeCard(_ preset: PurloryThemePreset, activeTheme: PurloryTheme) -> some View {
        let preview = PurloryTheme.of(colorScheme, preset: preset)
        let isSelected = !palette.enabled && palette.preset == preset
        return Button {
            withAnimation(WorkspaceHTMLStyle.animation(WorkspaceHTMLStyle.quickDuration)) {
                palette.selectPreset(preset)
            }
        } label: {
            HStack(spacing: 0) {
                // Stitch 19.png vertical steel active accent bar.
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(isSelected ? activeTheme.blueC : .clear)
                    .frame(width: 3)
                    .padding(.vertical, 8)
                    .padding(.trailing, 8)

                VStack(alignment: .leading, spacing: 6) {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(preview.editorSurfaceC)
                        .frame(height: 28)
                        .overlay(
                            HStack(spacing: 6) {
                                RoundedRectangle(cornerRadius: 2).fill(preview.railSurfaceC).frame(
                                    width: 10,
                                    height: 18
                                )
                                VStack(alignment: .leading, spacing: 3) {
                                    RoundedRectangle(cornerRadius: 1).fill(preview.inkC.opacity(0.85)).frame(
                                        width: 48,
                                        height: 2.5
                                    )
                                    RoundedRectangle(cornerRadius: 1).fill(preview.blueC).frame(width: 28, height: 2.5)
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 6)
                        )
                    Text(preset.label)
                        .purloryUIFont(11.5, isSelected ? .semibold : .medium)
                        .foregroundStyle(isSelected ? activeTheme.selectedRowInkC : activeTheme.inkC)
                        .lineLimit(1)
                }
                .padding(.vertical, 8)
                .padding(.trailing, 10)
            }
            .padding(.leading, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: PurloryRadius.paper, style: .continuous)
                    .fill(isSelected ? activeTheme.activeBgC.opacity(0.65) : activeTheme.hoverC.opacity(0.55))
            )
            .contentShape(RoundedRectangle(cornerRadius: PurloryRadius.paper, style: .continuous))
        }
        .buttonStyle(WorkspacePillButtonStyle(theme: activeTheme))
        .accessibilityIdentifier("purlory.settings.theme.\(preset.rawValue)")
        .accessibilityLabel(preset.label)
        .accessibilityValue(isSelected ? "선택됨" : "")
    }

    private func predictionAndAdvancedContent(theme: PurloryTheme) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            settingsRow("자동완성 사용", theme: theme) {
                Toggle("", isOn: autocompleteBinding).toggleStyle(.switch).labelsHidden().tint(theme.blueC)
            }
            caption(settings.autocompleteEnabled
                ? "글을 멈추면 이 Mac에서 이어질 내용을 제안해요."
                : "꺼져 있어도 편집·저장·검색·내보내기는 그대로 사용할 수 있어요.", theme: theme)

            settingsRow("로컬 모델", theme: theme) {
                Picker("", selection: userFacingModelBinding) {
                    ForEach(ModelChoice.all) { choice in
                        Text(choice.name).tag(choice.id)
                    }
                    if !ModelChoice.all.contains(where: { $0.id == settings.modelID }) {
                        Text(settings.modelID.isEmpty ? "사용 가능한 모델 없음" : "사용 불가 · 보관된 선택")
                            .tag(settings.modelID).disabled(true)
                    }
                }
                .labelsHidden()
                .frame(width: 200)
                .disabled(isChangingModel || ModelChoice.all.isEmpty)
            }
            caption(modelSelectionCaption, theme: theme)

            settingsRow("제안 길이: \(settings.maxTokens)", theme: theme) {
                Stepper("", value: $settings.maxTokens, in: 4 ... 32, step: 2).labelsHidden()
            }

            if !ownedModelIDs.isEmpty || !settings.modelID.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("모델 파일").purloryUIFont(12, .semibold).foregroundStyle(theme.inkC)
                    if isChangingModel { ProgressView("모델 파일 정리 중…") }
                    ForEach(Array(Set(ownedModelIDs + [settings.modelID]).filter { !$0.isEmpty }).sorted(),
                            id: \.self) { id in
                        HStack {
                            Text(ModelChoice.matching(id)?.name ?? ModelChip.shortID(id))
                                .purloryUIFont(12).foregroundStyle(theme.ink2C)
                            Spacer()
                            Button("파일 삭제", role: .destructive) { removeModelFiles(id) }
                                .buttonStyle(.plain)
                                .purloryUIFont(11.5, .medium)
                                .foregroundStyle(theme.dangerC)
                                .disabled(isChangingModel || completion == nil)
                        }
                    }
                    if let modelFileError {
                        Text(modelFileError).purloryUIFont(11).foregroundStyle(theme.dangerC)
                            .accessibilityLabel(Text("모델 파일 오류: \(modelFileError)"))
                    }
                }
                .padding(12)
                .background(theme.hoverC.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            DisclosureGroup("고급 설정 · 문맥 범위 · 품질 지표", isExpanded: $navigation.advancedExpanded) {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("모델 저장소").purloryUIFont(12, .semibold).foregroundStyle(theme.inkC)
                        TextField("namespace/model", text: $modelIDDraft)
                            .textFieldStyle(.roundedBorder)
                            .autocorrectionDisabled()
                            .onSubmit(commitModelIDDraft)
                        if let modelIDError {
                            Text(modelIDError).purloryUIFont(11).foregroundStyle(theme.dangerC)
                                .accessibilityLabel(Text("모델 ID 오류: \(modelIDError)"))
                        }
                        HStack {
                            Menu("저장소 프리셋") {
                                ForEach(ModelChoice.all) { choice in
                                    Button(choice.name) { changeModel(choice.id) }
                                }
                            }
                            .disabled(ModelChoice.all.isEmpty)
                            Spacer()
                            Button("적용", action: commitModelIDDraft)
                                .disabled(isChangingModel || modelIDDraft
                                    .trimmingCharacters(in: .whitespaces) == settings.modelID)
                        }
                    }
                    settingsRow("제안 문맥 비교", theme: theme) {
                        Picker("", selection: Binding(get: { settings.ghostContextMode }, set: { mode in
                            if let completion { completion.changeContextMode(to: mode) }
                            else { settings.ghostContextMode = mode }
                        })) {
                            ForEach(GhostContextMode.allCases, id: \.self) { mode in Text(mode.label).tag(mode) }
                        }.labelsHidden().frame(width: 140)
                    }
                    settingsRow("소설 컨텍스트: \(settings.novelContextCharacters)자", theme: theme) {
                        Stepper("소설 컨텍스트", value: $settings.novelContextCharacters, in: 1200 ... 12000, step: 400)
                            .labelsHidden()
                            .accessibilityIdentifier("purlory.settings.context")
                    }
                    settingsRow("제안 대기: \(settings.debounceMilliseconds)ms", theme: theme) {
                        Stepper("", value: $settings.debounceMilliseconds, in: 150 ... 1000, step: 50).labelsHidden()
                    }
                    Slider(value: $settings.temperature, in: 0 ... 1) {
                        Text(String(format: "온도: %.2f", settings.temperature)).purloryUIFont(12)
                    }
                    Slider(value: $settings.topP, in: 0.5 ... 1.0) {
                        Text(String(format: "top-p: %.2f", settings.topP)).purloryUIFont(12)
                    }
                    Toggle("KV 캐시 재사용", isOn: $settings.kvCacheEnabled).purloryUIFont(12)

                    if metrics.shown > 0 {
                        Text(
                            "노출 \(metrics.shown) · 전체 수락 \(metrics.acceptedFull) (\(metrics.acceptanceRate)%) · 단어 수락 \(metrics.acceptedWord)"
                        )
                        .font(PurloryFonts.monoUI(10.5)).foregroundStyle(theme.ink2C)
                    }
                    Button("품질 지표 삭제") { AcceptanceMetrics.reset()
                        metrics = .init()
                    }
                    .buttonStyle(.plain).purloryUIFont(11.5).foregroundStyle(theme.dangerC)
                }
                .padding(.top, 10)
            }
            .purloryUIFont(12.5, .medium)
            .foregroundStyle(theme.inkC)
        }
    }

    private func vaultAndBackupContent(theme: PurloryTheme) -> some View {
        let runtime = activeVaultRuntime
        return Group {
            if let projectSession {
                Form {
                    VaultAndSyncSettingsSections(
                        session: projectSession,
                        runtime: runtime,
                        theme: theme,
                        onOpenExternalConflicts: { externalConflictSheetVisible = true },
                        onOpenCloudKitConflicts: { cloudKitConflictSheetVisible = true }
                    )
                    Section("GitHub 원격 백업 (Git v2)") {
                        RemoteBackupContentView(
                            session: projectSession,
                            requests: editorRequests,
                            controller: runtime.remoteBackup,
                            theme: theme
                        )
                        .padding(.vertical, 4)
                    }
                }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
                .frame(minHeight: 420)
            } else {
                caption("프로젝트를 열면 평문 보관함(Vault v2), 다기기 동기화, GitHub 원격 백업을 설정할 수 있어요.", theme: theme)
            }
        }
        .onAppear {
            if let projectSession {
                runtime.reconcileActiveProject(session: projectSession)
                if let editorRequests { runtime.remoteBackup.bind(session: projectSession, requests: editorRequests) }
                else { runtime.remoteBackup.refresh(session: projectSession) }
            }
        }
        .sheet(isPresented: $externalConflictSheetVisible) {
            if let projectSession {
                VaultExternalConflictSheet(
                    runtime: runtime,
                    session: projectSession,
                    theme: theme,
                    close: { externalConflictSheetVisible = false }
                )
            }
        }
        .sheet(isPresented: $cloudKitConflictSheetVisible) {
            if let coordinator = runtime.syncCoordinator {
                VaultCloudKitConflictSheet(
                    coordinator: coordinator,
                    theme: theme,
                    close: { cloudKitConflictSheetVisible = false },
                    onResolve: { conflict, resolution in
                        guard let projectSession else {
                            throw VaultSyncPolicyError.invalidSyncState("No active project session.")
                        }
                        try await runtime.resolveCloudKitConflict(
                            conflict.id,
                            resolution: resolution,
                            session: projectSession
                        )
                    },
                    onInspectRebaseline: { id in
                        try await runtime.inspectCloudKitConflictForRebaseline(id: id)
                    },
                    onConfirmRebaseline: { id, hash, resolution in
                        guard let projectSession else {
                            throw VaultSyncPolicyError.invalidSyncState("No active project session.")
                        }
                        try await runtime.confirmCloudKitRebaselineAndResolve(
                            id: id,
                            confirmedDiskHash: hash,
                            resolution: resolution,
                            session: projectSession
                        )
                    }
                )
            }
        }
    }

    private func helpAndShortcutsContent(theme: PurloryTheme) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("단축키 분류", selection: $shortcutCategory) {
                ForEach(CommandCatalog.Category.allCases, id: \.self) { category in
                    Text(category.rawValue).tag(category)
                }
            }.pickerStyle(.segmented).labelsHidden()
            ForEach(CommandCatalog.groups, id: \.0) { category, title, rows in
                if shortcutCategory == .all || category == shortcutCategory {
                    shortcutGroup(title, rows: rows, theme: theme)
                }
            }
            if shortcutCategory == .all || shortcutCategory == .markdown {
                MarkdownCheatSheet(theme: theme)
                    .padding(14)
                    .background(theme.hoverC.opacity(0.5), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }

    // MARK: - Right Live Paper Preview (Stitch 19.png)

    private func rightLivePreview(theme: PurloryTheme) -> some View {
        let fontSize = CGFloat(min(22, max(12, settings.editorFontSize)))
        let lineSpacing = max(2, fontSize * CGFloat(settings.lineHeightMultiple - 1.0))
        let formattedLineHeight = String(
            format: "%.2f",
            locale: Locale(identifier: "en_US_POSIX"),
            settings.lineHeightMultiple
        )
        return VStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                Text("LIVE PAPER PREVIEW · NOTO SERIF KR")
                    .font(PurloryFonts.monoUI(9, .medium))
                    .foregroundStyle(theme.ink3C)
                    .padding(.bottom, 16)

                Text("05. 돌아오지 않는 편지")
                    .purlorySerifFont(min(26, fontSize + 5), .semibold)
                    .foregroundStyle(theme.inkC)
                    .padding(.bottom, 14)

                Text("우체통 안쪽에는 붉은 소인이 찍힌 봉투 하나가 비스듬히 기대어 있었다. 수신인란에는 익숙한 필체가 남아 있었다.")
                    .purlorySerifFont(fontSize)
                    .lineSpacing(lineSpacing)
                    .foregroundStyle(theme.inkC)
                    .fixedSize(horizontal: false, vertical: true)

                Text("눈이 그친 뒤 골목의 공기는 유난히 맑았다.")
                    .purlorySerifFont(fontSize)
                    .lineSpacing(lineSpacing)
                    .foregroundStyle(theme.ink2C)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 12)

                Spacer(minLength: 16)

                Text("\(Int(settings.editorFontSize.rounded()))pt · 행간 \(formattedLineHeight)× · 불투명 원고지")
                    .font(PurloryFonts.monoUI(9.5))
                    .foregroundStyle(theme.ink3C)
            }
            .padding(22)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: PurloryRadius.paper, style: .continuous)
                    .fill(theme.editorSurfaceC)
                    .overlay(RoundedRectangle(cornerRadius: PurloryRadius.paper, style: .continuous).strokeBorder(
                        theme.rimColorC,
                        lineWidth: 1
                    ))
                    .shadow(color: .black.opacity(theme.isDark ? 0.30 : 0.06), radius: 14, y: 3)
            )
            .accessibilityIdentifier("purlory.settings.live-preview")

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("QUICK GUIDE")
                        .font(PurloryFonts.monoUI(8.5, .medium))
                        .foregroundStyle(theme.ink3C)
                    Text("단축키 · Markdown 입력 안내")
                        .purloryUIFont(11.5, .semibold)
                        .foregroundStyle(theme.inkC)
                }
                Spacer(minLength: 4)
                Button("열기 →") {
                    withAnimation(WorkspaceHTMLStyle.animation(WorkspaceHTMLStyle.railSelectionDuration)) {
                        navigation.selection = .helpAndShortcuts
                    }
                }
                .buttonStyle(WorkspacePillButtonStyle(theme: theme))
                .purloryUIFont(11, .semibold)
                .foregroundStyle(theme.selectedRowInkC)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(theme.activeBgC, in: Capsule())
                .accessibilityIdentifier("purlory.settings.quick-guide")
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: PurloryRadius.paper, style: .continuous)
                    .fill(theme.editorSurfaceC.opacity(0.65))
            )
        }
    }

    // MARK: - Helpers

    private func settingsRow<Control: View>(_ label: String, theme: PurloryTheme,
                                            @ViewBuilder control: () -> Control) -> some View {
        HStack {
            Text(label)
                .purloryUIFont(13, .medium)
                .foregroundStyle(theme.inkC)
            Spacer(minLength: 12)
            control()
        }
        .frame(minHeight: 34)
    }

    private func pillOption(_ title: String, active: Bool, theme: PurloryTheme,
                            action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(WorkspaceHTMLStyle.animation(WorkspaceHTMLStyle.quickDuration)) { action() }
        } label: {
            Text(title)
                .purloryUIFont(11.5, active ? .semibold : .regular)
                .foregroundStyle(active ? theme.selectedRowInkC : theme.ink2C)
                .padding(.horizontal, 11)
                .frame(height: 28)
                .background(active ? theme.activeBgC : .clear, in: Capsule())
        }
        .buttonStyle(WorkspacePillButtonStyle(theme: theme))
    }

    private func shortcutGroup(_ title: String, rows: [(String, String)], theme: PurloryTheme) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).purloryUIFont(12, .semibold).foregroundStyle(theme.inkC)
            ForEach(rows, id: \.0) { keys, label in
                HStack {
                    Text(label).purloryUIFont(12).foregroundStyle(theme.ink2C)
                    Spacer()
                    Text(keys).font(PurloryFonts.monoUI(10.5, .medium))
                        .foregroundStyle(theme.inkC)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(theme.hoverC, in: Capsule())
                }
            }
        }
        .padding(12)
        .background(theme.hoverC.opacity(0.45), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func caption(_ text: String, theme: PurloryTheme) -> some View {
        Text(text).purloryUIFont(11).foregroundStyle(theme.ink3C).fixedSize(horizontal: false, vertical: true)
    }

    private var userFacingModelBinding: Binding<String> {
        Binding(get: { settings.modelID }, set: { id in guard id != settings.modelID else { return }
            changeModel(id)
        })
    }

    private var modelSelectionCaption: String {
        if ModelChoice.all.isEmpty { return "사용 가능한 모델이 없습니다. 원고 편집은 계속할 수 있습니다." }
        guard ModelChoice.all.contains(where: { $0.id == settings.modelID }),
              let choice = ModelChoice.matching(settings.modelID) else {
            return "보관된 선택은 이 Mac에서 사용할 수 없습니다. 다른 모델을 선택하세요."
        }
        return ModelChip.userFacingSummary(for: choice) + " · 처음 사용할 때 내려받아요."
    }

    private func changeModel(_ id: String) {
        do {
            guard let manifest = PinnedModelCatalog.manifest(for: id) else { throw ModelInstallError.metadata }
            try ModelMemoryPolicy.current.requireLoad(manifest: manifest)
        } catch { modelFileError = error.localizedDescription
            return
        }
        guard let completion else { settings.modelID = id
            return
        }
        guard !isChangingModel else { return }
        isChangingModel = true
        Task {
            do { try await completion.replaceModel(with: id)
                modelFileError = nil
            } catch { modelFileError = error.localizedDescription }
            ownedModelIDs = await ModelInstallationStore.shared.ownedModelIDs()
            isChangingModel = false
        }
    }

    private func removeModelFiles(_ id: String) {
        guard let completion, !isChangingModel else { return }
        isChangingModel = true
        Task {
            do { try await completion.removeModel(id)
                modelFileError = nil
            } catch { modelFileError = error.localizedDescription }
            ownedModelIDs = await ModelInstallationStore.shared.ownedModelIDs()
            isChangingModel = false
        }
    }

    private var autocompleteBinding: Binding<Bool> {
        Binding(get: { settings.autocompleteEnabled }, set: { enabled in
            guard let completion else { settings.setCompletionEnabled(enabled)
                return
            }
            completion.setAutocompleteEnabled(enabled)
        })
    }

    private func commitModelIDDraft() {
        switch ModelIDCommit.validate(modelIDDraft) {
        case .failure(let error): modelIDError = error.message
        case .success(let id):
            modelIDError = nil
            guard id != settings.modelID else { return }
            changeModel(id)
        }
    }

    private func syncModelIDDraft() {
        modelIDDraft = settings.modelID
        modelIDError = nil
        modelFileError = nil
    }
}

#if canImport(PreviewsMacros)
#Preview {
    SettingsView(settings: CompletionSettings())
}
#endif
