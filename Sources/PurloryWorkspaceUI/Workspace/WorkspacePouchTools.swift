import AppKit
import PurloryDocumentEngine
import PurloryInference
import SwiftUI

enum WorkspacePouchSection: String, CaseIterable {
    case overview, format, ai, view, object, note
    /// Retained as command destinations; these are no longer visual tabs.
    func title(for tile: WorkspaceTileID?) -> String {
        switch self {
        case .overview: "Purlory"
        case .format: "서식"
        case .ai: "AI"
        case .view: "환경"
        case .note: "빠른 메모"
        case .object:
            switch tile {
            case .characters: "인물·작품"
            case .narrative: "서사"
            case .margin: "마진 노트"
            case .navigator: "문서"
            case .search: "검색"
            case .context: "AI 문맥"
            case .map: "지도"
            case .outline: "개요"
            default: "원고"
            }
        }
    }
}

/// A fixed writer's toolbox. Detailed model and author tools open separately.
struct WorkspacePouchTools: View {
    @Bindable var session: ProjectSession
    @ObservedObject var requests: ProjectEditorRequests
    @Bindable var model: SpatialWorkspaceController
    @Bindable var completion: CompletionController
    @ObservedObject var settings: CompletionSettings
    let theme: PurloryTheme
    @ObservedObject var palette: PaletteSettings = .shared
    let openCoauthor: () -> Void
    let openSettings: () -> Void
    var openVersions: () -> Void = {}
    var onMarkedTextSync: ((Bool) -> Void)?
    @AppStorage(PurloryUserDefaultsKeys.appearance) private var appearance = ""
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @State private var markedText = false
    @State private var quickNote = ""
    @State private var savingVersion = false

    private var editor: BlockTextView? {
        guard let id = session.selectedDocumentID, let project = session.projectPresentation else { return nil }
        return requests.editor(for: .init(projectID: project.id, documentID: id))
    }

    private var isManuscriptSelected: Bool {
        guard let kind = session.selectedDocumentPresentation?.kind else { return true }
        return kind == .manuscript
    }

    private var canGenerate: Bool {
        session.isEditorEditable && editor != nil && !markedText && completion.engineState == .ready
            && settings.authorization == .enabled && settings.autocompleteEnabled && !completion.isMemoryPressurePaused
    }

    private var generationStatus: String {
        if markedText { return "한글 입력을 마치면 실행할 수 있습니다" }
        if settings.authorization != .enabled { return "설정에서 로컬 AI를 켜 주세요" }
        if !settings.autocompleteEnabled { return "자동완성을 켜 주세요" }
        if completion.isMemoryPressurePaused { return "메모리가 확보되면 다시 사용할 수 있습니다" }
        switch completion.engineState {
        case .ready: return "커서 앞의 원고를 바탕으로 이어쓰기"
        case .loading: return "로컬 모델을 불러오는 중입니다"
        case .downloading: return "로컬 모델을 받는 중입니다"
        case .failed: return "모델 상태를 확인해 주세요"
        case .idle: return "로컬 모델을 선택해 주세요"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.pouchSection != .note {
                HStack(spacing: 4) {
                    panelButton(.navigator, "문서 목록", "folder")
                    panelButton(.characters, "인물·작품", "person.2")
                    panelButton(.narrative, "서사 흐름", "arrow.triangle.branch")
                    panelButton(.search, "원문 검색", "magnifyingglass")
                }
            }
            HStack(spacing: 6) {
                TextField("떠오른 생각이나 대사를 바로 메모…", text: $quickNote)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(theme.hoverC, in: RoundedRectangle(cornerRadius: 6))
                    .onSubmit { submitQuickNote() }
                    .accessibilityIdentifier("purlory.workspace.pouch.quick-note")
                Button("메모") { submitQuickNote() }
                    .buttonStyle(PouchRowButtonStyle())
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(theme.hoverC, in: RoundedRectangle(cornerRadius: 6))
                    .disabled(quickNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !session
                        .isEditorEditable || markedText)
                    .accessibilityIdentifier("purlory.workspace.pouch.quick-note.save")
            }
            if let brief = activeResumeBrief,
               (!brief.linkedNotes.isEmpty || brief.hasMultipleBranches || brief.currentSceneHeading != nil) {
                resumeBriefCard(brief)
            }
            if model.pouchSection != .note {
                divider
                VStack(spacing: 8) {
                    themeRow
                    presetRow
                    HStack(spacing: 6) {
                        focusButton(
                            "문단 집중",
                            "viewfinder",
                            value: $model.focusDimming,
                            id: "purlory.workspace.pouch.focus"
                        )
                        focusButton(
                            "타자기 스크롤",
                            "text.line.first.and.arrowtriangle.forward",
                            value: $model.typewriter,
                            id: "purlory.workspace.pouch.typewriter"
                        )
                    }
                    HStack(spacing: 8) {
                        Toggle("교정 밑줄 표시", isOn: $settings.showsWritingDiagnosticsInEditor)
                            .toggleStyle(.switch).controlSize(.mini).tint(theme.novelC)
                            .fixedSize()
                            .accessibilityIdentifier("purlory.workspace.pouch.diagnostics-underlines")
                            .background(WorkspaceAccessibilityProbe(
                                identifier: "purlory.workspace.pouch.diagnostics-underlines",
                                label: "교정 밑줄 표시",
                                value: settings.showsWritingDiagnosticsInEditor ? "켜짐" : "꺼짐",
                                role: .checkBox
                            ))
                        Spacer(minLength: 4)
                        if model.focusDimming, !model.layout.contains(.margin) {
                            Text("집중 중 숨김")
                                .purloryUIFont(10)
                                .foregroundStyle(theme.workspaceMutedC)
                        }
                    }
                    stepper("글자 크기", value: $settings.editorFontSize,
                            range: CompletionSettings.minFontSize ... CompletionSettings.maxFontSize, id: "font-size")
                    stepper("줄 간격", value: $settings.lineHeightMultiple,
                            range: CompletionSettings.minLineHeightMultiple ... CompletionSettings
                                .maxLineHeightMultiple,
                            step: CompletionSettings.lineHeightMultipleStep,
                            id: "line-spacing",
                            formatted: { String(format: "%.2f×", locale: Locale(identifier: "en_US_POSIX"), $0) },
                            onStep: { settings.adjustLineHeightMultiple(by: $0) },
                            reset: (
                                disabled: settings.isDefaultLineHeightMultiple,
                                action: { settings.resetLineHeightMultiple() }
                            ))
                }
                divider
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Toggle("자동완성", isOn: Binding(get: { settings.autocompleteEnabled },
                                                     set: { completion.setAutocompleteEnabled($0) }))
                            .toggleStyle(.switch).controlSize(.mini).tint(theme.novelC)
                            .disabled(completion.isManagingModel).fixedSize()
                            .accessibilityIdentifier("purlory.workspace.pouch.autocomplete")
                            .background(WorkspaceAccessibilityProbe(
                                identifier: "purlory.workspace.pouch.autocomplete",
                                label: "자동완성",
                                value: settings.autocompleteEnabled ? "켜짐" : "꺼짐",
                                role: .checkBox
                            ))
                        Spacer(minLength: 0)
                        ModelChip(completion: completion, settings: settings, theme: theme)
                            .frame(maxWidth: 150).accessibilityIdentifier("purlory.workspace.pouch.model")
                            .background(WorkspaceAccessibilityProbe(
                                identifier: "purlory.workspace.pouch.model",
                                label: "모델 선택"
                            ))
                    }
                    HStack(spacing: 6) {
                        actionButton("이어쓰기", "sparkles") {
                            guard let editor, !editor.hasMarkedText(),
                                  editor.window?.makeFirstResponder(editor) == true else { return }
                            requests.pouch?.dismissTools()
                            (editor.delegate as? PurloryBlockEditor.Coordinator)?.requestExplicitCompletion(editor)
                        }.disabled(!canGenerate).help(generationStatus)
                        actionButton("공동 집필", "square.and.pencil", action: openCoauthor)
                            .disabled(editor == nil || markedText || !session.isEditorEditable)
                            .accessibilityIdentifier("purlory.workspace.pouch.coauthor")
                            .background(WorkspaceAccessibilityProbe(
                                identifier: "purlory.workspace.pouch.coauthor",
                                label: "공동 집필"
                            ))
                    }
                }
                if isManuscriptSelected {
                    divider
                    HStack(spacing: 6) {
                        Button(action: quickSaveVersion) {
                            Label("지금 버전 남기기", systemImage: "bookmark.fill")
                                .purloryUIFont(11, .medium)
                                .frame(maxWidth: .infinity).frame(height: 30)
                                .background(theme.hoverC, in: RoundedRectangle(cornerRadius: 7))
                        }
                        .buttonStyle(PouchRowButtonStyle())
                        .disabled(!session.isEditorEditable || markedText || savingVersion)
                        .accessibilityIdentifier("purlory.workspace.versions.quick-save")

                        Button(action: openVersions) {
                            Label("원고 기록 · 저장과 비교", systemImage: "clock.arrow.circlepath")
                                .purloryUIFont(11, .medium)
                                .frame(maxWidth: .infinity).frame(height: 30)
                                .background(theme.hoverC, in: RoundedRectangle(cornerRadius: 7))
                        }
                        .buttonStyle(PouchRowButtonStyle())
                        .disabled(!session.isEditorEditable || markedText)
                        .accessibilityIdentifier("purlory.workspace.versions")
                    }
                }
                HStack(spacing: 4) {
                    Button { model.openAll() } label: {
                        Label("나란히 펼치기", systemImage: "rectangle.split.3x1").purloryUIFont(10.5)
                            .frame(height: 28)
                    }.help("모든 원고 나란히 펼치기").accessibilityIdentifier("purlory.workspace.pouch.open-all")
                        .background(WorkspaceAccessibilityProbe(
                            identifier: "purlory.workspace.pouch.open-all",
                            label: "모든 원고 나란히 펼치기"
                        ))
                    Spacer(minLength: 4)
                    footerButton("전체 설정 · ⌘,", "gearshape", action: openSettings)
                    footerButton("창을 미니 오브로 접기", "arrow.down.right.and.arrow.up.left") { requests.pouch?.collapse() }
                        .accessibilityIdentifier("purlory.workspace.pouch.collapse")
                        .background(WorkspaceAccessibilityProbe(
                            identifier: "purlory.workspace.pouch.collapse",
                            label: "창을 미니 오브로 접기"
                        ))
                }.buttonStyle(PouchRowButtonStyle())
            }
        }
        .padding(.horizontal, 10).padding(.bottom, 8)
        .fixedSize(horizontal: false, vertical: true)
        .purloryUIFont(11.5).foregroundStyle(theme.inkC).tint(theme.novelC)
        .preferredColorScheme(theme.editorSurface.relativeLuminance < 0.5 ? .dark : .light)
        .background(GeometryReader { geometry in
            Color.clear.preference(key: PouchContentHeightKey.self, value: geometry.size.height)
        })
        .onPreferenceChange(PouchContentHeightKey.self) { model.setPouchContentHeight($0, for: model.selectedTile) }
        .onAppear {
            syncMarkedText()
            onMarkedTextSync?(markedText)
        }
        .onChange(of: markedText) { _, next in
            onMarkedTextSync?(next)
        }
        .onChange(of: model.pouchOpenSequence) { _, _ in
            guard model.pouchSection != nil else { return }
            syncMarkedText()
        }
        .onChange(of: session.selectedDocumentID) { _, _ in
            guard model.pouchSection != nil else { return }
            syncMarkedText()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSTextView.didChangeSelectionNotification)) { _ in
            guard model.pouchSection != nil else { return }
            syncMarkedText()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSText.didChangeNotification)) { _ in
            guard model.pouchSection != nil else { return }
            syncMarkedText()
        }
        .accessibilityElement(children: .contain)
    }

    private func syncMarkedText() {
        let next = editor?.hasMarkedText() == true
        if markedText != next { markedText = next }
    }

    private func submitQuickNote() {
        let text = quickNote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, session.isEditorEditable, !markedText else { return }
        do {
            _ = try ManuscriptVersionActions.appendQuickNote(text, session: session, requests: requests)
            quickNote = ""
            requests.pouch?.dismissTools()
            model.showToast("빠른 메모에 남겼습니다")
        } catch {
            model.showToast(error.localizedDescription)
        }
    }

    private func quickSaveVersion() {
        guard isManuscriptSelected, session.isEditorEditable, !markedText, !savingVersion else { return }
        savingVersion = true
        Task { @MainActor in
            defer { savingVersion = false }
            do {
                _ = try await ManuscriptVersionActions.capture(session: session, requests: requests)
                requests.pouch?.dismissTools()
                model.showToast("현재 원고 버전을 남겼습니다")
            } catch {
                model.showToast(error.localizedDescription)
            }
        }
    }

    private var activeResumeBrief: ManuscriptResumeBrief? {
        guard model.pouchSection != nil,
              isManuscriptSelected,
              let docID = session.selectedDocumentID,
              let project = session.projectPresentation else {
            return nil
        }
        let cursor = editor.flatMap { view in
            view.writingProjectionCapture.nativeRows.sourceOffset(forNative: view.selectedRange().location)
        }
        return ManuscriptResumeBrief.build(for: docID, in: project, cursorOffset: cursor)
    }

    private func resumeBriefCard(_ brief: ManuscriptResumeBrief) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if let heading = brief.currentSceneHeading {
                    Label(heading, systemImage: "bookmark")
                        .purloryUIFont(10, .medium)
                        .foregroundStyle(theme.ink2C)
                        .lineLimit(1)
                } else {
                    Label(brief.documentTitle, systemImage: "doc.text")
                        .purloryUIFont(10, .medium)
                        .foregroundStyle(theme.ink2C)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if brief.hasMultipleBranches {
                    Text(brief.activeBranch)
                        .purloryUIFont(9.5, .medium)
                        .foregroundStyle(theme.novelC)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(theme.activeBgC, in: Capsule())
                }
            }
            ForEach(Array(brief.linkedNotes.prefix(2).enumerated()), id: \.offset) { _, note in
                HStack(alignment: .top, spacing: 4) {
                    Text("•").foregroundStyle(theme.novelC).purloryUIFont(10, .semibold)
                    Text(note).purloryUIFont(10).foregroundStyle(theme.ink2C).lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.hoverC.opacity(0.65), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("purlory.workspace.pouch.resume-brief")
    }

    private var divider: some View {
        theme.sepC.frame(height: 1)
    }

    private func panelButton(_ tile: WorkspaceTileID, _ title: String, _ symbol: String) -> some View {
        let active = model.layout.contains(tile)
        return Button {
            if tile == .search, !active { model.openSearch() }
            else { model.toggle(tile) }
        } label: {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 16, weight: .regular))
                Text(title).purloryUIFont(10).lineLimit(1)
            }.frame(maxWidth: .infinity).frame(height: 56)
                .foregroundStyle(active ? theme.novelC : theme.ink2C)
                .background(active ? theme.activeBgC : theme.hoverC, in: RoundedRectangle(cornerRadius: 9))
        }.buttonStyle(PouchRowButtonStyle()).help(title)
            .accessibilityIdentifier("purlory.workspace.pouch.panel.\(tile.id)")
            .accessibilityLabel(title).accessibilityValue(active ? "열림" : "닫힘")
    }

    private var themeRow: some View {
        HStack(spacing: 4) {
            themeOption("라이트", "sun.max", mode: "light", id: "purlory.workspace.pouch.appearance.light")
            themeOption("다크", "moon", mode: "dark", id: "purlory.workspace.pouch.appearance.dark")
            themeOption("시스템", "circle.lefthalf.filled", mode: "", id: "purlory.workspace.pouch.appearance.system")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("purlory.workspace.pouch.appearance")
        .accessibilityLabel("화면 테마")
        .background(WorkspaceAccessibilityProbe(
            identifier: "purlory.workspace.pouch.appearance",
            label: "화면 테마",
            value: appearance.isEmpty ? "system" : appearance,
            role: .group
        ))
    }

    private func themeOption(_ title: String, _ symbol: String, mode: String, id: String) -> some View {
        let active = appearance == mode
        return Button {
            guard !active else { return }
            WorkspaceThemeTransition.perform(in: model.canvas?.window ?? editor?.window,
                                             reduceMotion: reducedMotion) {
                appearance = mode
            }
        } label: {
            Label(title, systemImage: symbol).purloryUIFont(10.5, .medium)
                .frame(maxWidth: .infinity).frame(height: 30)
                .foregroundStyle(active ? theme.novelC : theme.ink2C)
                .background(active ? theme.activeBgC : theme.hoverC, in: Capsule())
        }.buttonStyle(PouchRowButtonStyle())
            .accessibilityIdentifier(id)
            .accessibilityLabel(title)
            .accessibilityValue(active ? "선택됨" : "")
            .background(WorkspaceAccessibilityProbe(identifier: id, label: title, value: active ? "선택됨" : ""))
    }

    private var presetRow: some View {
        LazyVGrid(
            columns: [
                GridItem(.flexible(), spacing: 4),
                GridItem(.flexible(), spacing: 4)
            ],
            spacing: 4
        ) {
            ForEach(PurloryThemePreset.allCases) { preset in
                presetOption(
                    preset,
                    dotColor: PurloryTheme.of(colorScheme, preset: preset).blueC,
                    id: "purlory.workspace.pouch.preset.\(preset.rawValue)"
                )
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("purlory.workspace.pouch.preset")
        .accessibilityLabel("테마 프리셋")
        .background(WorkspaceAccessibilityProbe(
            identifier: "purlory.workspace.pouch.preset",
            label: "테마 프리셋",
            value: palette.enabled ? "custom" : palette.preset.rawValue,
            role: .group
        ))
    }

    private func presetOption(_ preset: PurloryThemePreset, dotColor: Color, id: String) -> some View {
        let active = !palette.enabled && palette.preset == preset
        return Button {
            palette.selectPreset(preset)
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 7, height: 7)
                Text(preset.shortLabel)
                    .purloryUIFont(10.5, .medium)
            }
            .frame(maxWidth: .infinity).frame(height: 26)
            .foregroundStyle(active ? theme.novelC : theme.ink2C)
            .background(active ? theme.activeBgC : theme.hoverC, in: Capsule())
        }
        .buttonStyle(PouchRowButtonStyle())
        .accessibilityIdentifier(id)
        .accessibilityLabel(preset.shortLabel)
        .accessibilityValue(active ? "선택됨" : "")
        .background(WorkspaceAccessibilityProbe(identifier: id, label: preset.shortLabel, value: active ? "선택됨" : ""))
    }

    private func focusButton(_ title: String, _ symbol: String, value: Binding<Bool>, id: String) -> some View {
        Button { value.wrappedValue.toggle() } label: {
            Label(title, systemImage: symbol).purloryUIFont(10.5, .medium)
                .frame(maxWidth: .infinity).frame(height: 32)
                .foregroundStyle(value.wrappedValue ? theme.novelC : theme.ink2C)
                .background(value.wrappedValue ? theme.activeBgC : theme.hoverC, in: Capsule())
        }.buttonStyle(PouchRowButtonStyle()).accessibilityIdentifier(id)
            .accessibilityValue(value.wrappedValue ? "켜짐" : "꺼짐")
            .background(WorkspaceAccessibilityProbe(
                identifier: id,
                label: title,
                value: value.wrappedValue ? "켜짐" : "꺼짐"
            ))
    }

    private func stepper(
        _ title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double = 0.5,
        id: String,
        formatted: ((Double) -> String)? = nil,
        onStep: ((Double) -> Void)? = nil,
        reset: (disabled: Bool, action: () -> Void)? = nil
    ) -> some View {
        let fullID = "purlory.workspace.pouch.\(id)"
        let display = formatted?(value.wrappedValue)
            ??
            (value.wrappedValue
                .formatted(.number.precision(.fractionLength(0 ... 1)).locale(Locale(identifier: "en_US_POSIX"))) +
                " pt")
        return HStack(spacing: 8) {
            Text(title).foregroundStyle(theme.ink2C)
            Spacer(minLength: 4)
            if let reset {
                Button(action: reset.action) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 10.5))
                        .frame(width: 24, height: 28)
                }
                .disabled(reset.disabled)
                .help("기본 줄 간격(1.62×)으로 복원")
                .accessibilityLabel("기본 줄 간격으로 복원")
                .accessibilityIdentifier("\(fullID).reset")
            }
            Button {
                if let onStep {
                    onStep(-step)
                } else {
                    let next = ((value.wrappedValue - step) * 100.0).rounded() / 100.0
                    value.wrappedValue = min(range.upperBound, max(range.lowerBound, next))
                }
            } label: {
                Image(systemName: "minus").frame(width: 28, height: 28)
            }.disabled(value.wrappedValue <= range.lowerBound + 0.0001).accessibilityLabel(title + " 줄이기")
            Text(display)
                .font(PurloryFonts.monoUI(11)).frame(width: 54)
            Button {
                if let onStep {
                    onStep(step)
                } else {
                    let next = ((value.wrappedValue + step) * 100.0).rounded() / 100.0
                    value.wrappedValue = min(range.upperBound, max(range.lowerBound, next))
                }
            } label: {
                Image(systemName: "plus").frame(width: 28, height: 28)
            }.disabled(value.wrappedValue >= range.upperBound - 0.0001).accessibilityLabel(title + " 늘리기")
        }.buttonStyle(PouchRowButtonStyle()).accessibilityIdentifier(fullID)
            .background(WorkspaceAccessibilityProbe(identifier: fullID, label: title, role: .group))
    }

    private func actionButton(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).purloryUIFont(11, .medium)
                .frame(maxWidth: .infinity).frame(height: 32)
                .background(theme.hoverC, in: RoundedRectangle(cornerRadius: 7))
        }.buttonStyle(PouchRowButtonStyle())
    }

    private func footerButton(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 28, height: 28) }
            .help(title).accessibilityLabel(title)
    }
}

private struct PouchContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct PouchRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.65 : 1).contentShape(Rectangle())
    }
}
