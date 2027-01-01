import AppKit
import PurloryDocumentEngine
import PurloryFoundation
import PurloryIntelligence
import PurloryStorage
import SwiftUI
import UniformTypeIdentifiers

/// 메뉴 막대 명령 (에디터 v3 — 상용 v1.0).
///
/// 단일 `Window` 씬에서 ⌘N은 활성 프로젝트의 새 문서를 만든다. 서식·목록 명령은
/// 리스폰더 체인(NSApp.sendAction)으로 포커스된 `BlockTextView`에 도달한다 —
/// 단축키의 단일 소스라 에디터의 performKeyEquivalent과 이중 처리되지 않는다.
/// 에디터(BlockTextView 서브트리)에 포커스가 있는가 — 서식·찾기 명령의
/// 실행 가능 판정용 (이슈 #26). 사용처는 ContentView의 에디터 체인.
struct HasPurloryEditorKey: FocusedValueKey {
    typealias Value = Bool
}

extension FocusedValues {
    var hasPurloryEditor: Bool? {
        get { self[HasPurloryEditorKey.self] }
        set { self[HasPurloryEditorKey.self] = newValue }
    }
}

/// Testable command routing for mutations owned by the active project session.
@MainActor
public struct ProjectCommandActions {
    public let newDocument: (WritingDocument.Kind) -> Void
    public let renameDocument: (String) -> Void
    public let trashDocument: () -> Void
    public let restoreDocument: (WritingDocumentID) -> Void
    public let save: () async throws -> Void

    /// Only the explicit Save command commits an exploration. Background flushes
    /// and unrelated windows must never overwrite the last saved plot.
    static func saveFocused(in window: NSWindow?, session: ProjectSession) async throws {
        let editor = MathGraphSession.focusedEditor(in: window)
        guard let editor, editor.peerRegistry?.registeredSession === session,
              editor.mediaState.graphSession.isExpanded else {
            try await session.saveNow()
            return
        }
        let graph = editor.mediaState.graphSession
        let committed = graph.savePlot()
        if graph.editingSettings || (!committed && graph.canSave) {
            try await session.flush()
            return
        }
        let document = editor.writingDocumentIdentity
        try await session.saveNow()
        if editor.writingDocumentIdentity == document, editor.ownsMathFocus, !editor.hasMarkedText() {
            editor.mediaState.lastRefreshKey = nil
            editor.refreshRenderedBlocks()
        }
    }

    public init(session: ProjectSession) {
        newDocument = { kind in
            session.createDocument(kind: kind)
        }
        renameDocument = { title in
            session.renameSelectedDocument(to: title)
        }
        trashDocument = {
            session.trashSelectedDocument()
        }
        restoreDocument = { id in
            session.restoreDocument(id)
        }
        save = {
            try await session.saveNow()
        }
    }
}

public struct PurloryCommands: Commands {
    @Bindable private var session: ProjectSession
    private let startup: ProjectStartupCoordinator
    @ObservedObject private var editorRequests: ProjectEditorRequests
    private let projectStore: ProjectStore
    private let vaultRuntime: VaultWorkspaceRuntime?
    @ObservedObject private var palette: PaletteSettings
    /// 에디터 포커스 여부 — 없으면 서식·찾기 명령을 비활성화해 "눌러도 무반응"을
    /// 없앤다 (이슈 #26).
    @FocusedValue(\.hasPurloryEditor) private var hasPurloryEditor
    @AppStorage(PurloryUserDefaultsKeys.appearance) private var appearance = ""
    @AppStorage(PurloryUserDefaultsKeys.sidebarVisible) private var sidebarVisible = true
    @AppStorage(PurloryUserDefaultsKeys.chromeHidden) private var chromeHidden = false

    public init(
        session: ProjectSession,
        startup: ProjectStartupCoordinator,
        projectStore: ProjectStore,
        editorRequests: ProjectEditorRequests,
        vaultRuntime: VaultWorkspaceRuntime? = nil
    ) {
        self.init(
            session: session,
            startup: startup,
            projectStore: projectStore,
            editorRequests: editorRequests,
            palette: .shared,
            vaultRuntime: vaultRuntime
        )
    }

    init(
        session: ProjectSession,
        startup: ProjectStartupCoordinator,
        projectStore: ProjectStore,
        editorRequests: ProjectEditorRequests,
        palette: PaletteSettings,
        vaultRuntime: VaultWorkspaceRuntime? = nil
    ) {
        _session = Bindable(wrappedValue: session)
        self.startup = startup
        self.projectStore = projectStore
        _editorRequests = ObservedObject(wrappedValue: editorRequests)
        _palette = ObservedObject(wrappedValue: palette)
        self.vaultRuntime = vaultRuntime
    }

    static func resolvedTheme(palette: PaletteSettings, effectiveDark: Bool) -> PurloryTheme {
        palette.theme(for: effectiveDark ? .dark : .light)
    }

    public var body: some Commands {
        // 파일 ▸ 프로젝트 문서와 verified project creation/import flows.
        CommandGroup(replacing: .newItem) {
            Button("새 문서") {
                ProjectCommandActions(session: session).newDocument(.manuscript)
                editorRequests.focusEditor()
            }
            .keyboardShortcut(CommandCatalog.Shortcut.newDocument.binding)
            .disabled(!hasWorkspace || session.isTransitioning)

            Divider()

            Button("새 Fiction 프로젝트…") { presentNewProject(mode: .fiction) }
                .keyboardShortcut(CommandCatalog.Shortcut.fiction.binding)
                .disabled(session.isTransitioning || session.phase == .loading)
            Button("새 General 프로젝트…") { presentNewProject(mode: .general) }
                .keyboardShortcut(CommandCatalog.Shortcut.general.binding)
                .disabled(session.isTransitioning || session.phase == .loading)
            Button("현재 프로젝트 글쓰기 모드 변경…") { presentModeChange() }
                .disabled(!hasWorkspace || session.isTransitioning || session.phase != .ready)
            Button("프로젝트 가져오기…") { presentFolderImport() }
                .disabled(session.isTransitioning || session.phase == .loading)
            Button("평문 보관함(Vault v2) 열기…") { presentVaultV2Open() }
                .disabled(session.isTransitioning || session.phase == .loading)
            Button("평문 보관함(Vault v2)으로 복사 이관…") { presentVaultV2Migration() }
                .disabled(!hasWorkspace || session.isTransitioning || session.phase == .loading)
            Button("이전 저장본에서 복구…") {
                Task {
                    if await ProjectRecoveryPanel.present(session: session) { editorRequests.focusEditor() }
                }
            }
            .disabled(session.isTransitioning || session.phase == .loading
                || (session.phase != .ready && session.phase != .failed))
            Divider()
            Button("이전 라이브러리를 프로젝트로 열기") {
                Task {
                    do { try await startup.openLegacyLibrary()
                        editorRequests.focusEditor()
                    } catch { presentError(title: "이전 원고를 열지 못했습니다", error: error) }
                }
            }
            .disabled(session.isTransitioning || session.phase == .loading)
            Button("이전 원고 파일 선택…") { presentFolderImport(legacyArchive: true) }
                .disabled(session.isTransitioning || session.phase == .loading)
        }

        CommandGroup(replacing: .saveItem) {
            Button("저장") {
                let window = NSApp.keyWindow
                Task {
                    do { try await ProjectCommandActions.saveFocused(in: window, session: session) }
                    catch { session.reportError(error) }
                }
            }
            .keyboardShortcut(CommandCatalog.Shortcut.save.binding)
            .disabled(!hasWorkspace || session.isTransitioning)
        }

        // 파일 저장 영역 옆에 이름 바꾸기 · 내보내기 · 인쇄.
        CommandGroup(after: .saveItem) {
            Button("옆에서 열기") {
                if let id = session.selectedDocumentID, let spatial = editorRequests.spatialWorkspace {
                    ProjectNavigatorActions.openBeside(id, in: session, model: spatial)
                }
            }
            .keyboardShortcut(CommandCatalog.Shortcut.openBeside.binding)
            .disabled(!session.isEditorEditable || editorRequests.spatialWorkspace == nil)

            Button("문서 이름 바꾸기") {
                sidebarVisible = true
                editorRequests.beginRename()
            }
            .disabled(!hasWorkspace || session.isTransitioning)

            Button("문서를 휴지통으로 이동", role: .destructive) {
                ProjectCommandActions(session: session).trashDocument()
                editorRequests.focusEditor()
            }
            .disabled(!hasWorkspace || session.isTransitioning)

            Divider()

            Button("Markdown으로 내보내기…") { presentProjectExport(epub: false) }
                .keyboardShortcut(CommandCatalog.Shortcut.export.binding)
                .disabled(!canExport || session.isTransitioning)
            Button("EPUB으로 내보내기…") { presentProjectExport(epub: true) }
                .disabled(!canExport || session.isTransitioning)
            Button("인쇄…") { printActiveManuscript() }
                .keyboardShortcut(CommandCatalog.Shortcut.printDocument.binding)
                .disabled(!hasWorkspace)
        }

        // 서식 ▸ 텍스트 스타일 · 블록 · 정렬 · 이미지.
        // 편집 대상 명령이므로 에디터 포커스가 없으면 메뉴째 비활성 (이슈 #26).
        CommandMenu("서식") {
            Group {
                Button("굵게") { send(#selector(BlockTextView.purloryFormatBold(_:))) }
                    .keyboardShortcut(CommandCatalog.Shortcut.bold.binding)
                Button("기울임") { send(#selector(BlockTextView.purloryFormatItalic(_:))) }
                    .keyboardShortcut(CommandCatalog.Shortcut.italic.binding)
                Button("취소선") { send(#selector(BlockTextView.purloryFormatStrikethrough(_:))) }
                    .keyboardShortcut(CommandCatalog.Shortcut.strike.binding)
                Button("형광펜 하이라이트") { send(#selector(BlockTextView.purloryFormatHighlight(_:))) }
                    .keyboardShortcut(CommandCatalog.Shortcut.highlight.binding)
                Button("인라인 코드") { send(#selector(BlockTextView.purloryFormatCode(_:))) }
                    .keyboardShortcut(CommandCatalog.Shortcut.inlineCode.binding)
                Button("링크 삽입") { send(#selector(BlockTextView.purloryFormatLink(_:))) }
                    .keyboardShortcut(CommandCatalog.Shortcut.link.binding)

                Divider()

                Button("본문") { send(#selector(BlockTextView.purloryBodyText(_:))) }
                    .keyboardShortcut(CommandCatalog.Shortcut.body.binding)
                Button("제목 1") { send(#selector(BlockTextView.purloryHeading1(_:))) }
                    .keyboardShortcut(CommandCatalog.Shortcut.heading1.binding)
                Button("제목 2") { send(#selector(BlockTextView.purloryHeading2(_:))) }
                    .keyboardShortcut(CommandCatalog.Shortcut.heading2.binding)
                Button("제목 3") { send(#selector(BlockTextView.purloryHeading3(_:))) }
                    .keyboardShortcut(CommandCatalog.Shortcut.heading3.binding)
                Button("제목 4") { send(#selector(BlockTextView.purloryHeading4(_:))) }
                    .keyboardShortcut(CommandCatalog.Shortcut.heading4.binding)
                Button("제목 5") { send(#selector(BlockTextView.purloryHeading5(_:))) }
                    .keyboardShortcut(CommandCatalog.Shortcut.heading5.binding)
                Button("제목 6") { send(#selector(BlockTextView.purloryHeading6(_:))) }
                    .keyboardShortcut(CommandCatalog.Shortcut.heading6.binding)

                Divider()

                Button("글머리 목록") { send(#selector(BlockTextView.purloryBulletList(_:))) }
                    .keyboardShortcut(CommandCatalog.Shortcut.bullets.binding)
                Button("번호 목록") { send(#selector(BlockTextView.purloryNumberedList(_:))) }
                    .keyboardShortcut(CommandCatalog.Shortcut.numbered.binding)
                Button("인용") { send(#selector(BlockTextView.purloryQuoteBlock(_:))) }
                Button("코드 블록") { send(#selector(BlockTextView.purloryCodeBlock(_:))) }

                Divider()

                Button("문단 위로 이동") { send(#selector(BlockTextView.purloryMoveParagraphUp(_:))) }
                    .keyboardShortcut(CommandCatalog.Shortcut.paragraphUp.binding)
                Button("문단 아래로 이동") { send(#selector(BlockTextView.purloryMoveParagraphDown(_:))) }
                    .keyboardShortcut(CommandCatalog.Shortcut.paragraphDown.binding)

                Divider()

                Button("이미지 삽입…") { send(#selector(BlockTextView.insertImageFromMenu(_:))) }
                    .keyboardShortcut(CommandCatalog.Shortcut.image.binding)
                Button("원본 마크다운 소스 보기 전환") { send(#selector(BlockTextView.purloryToggleSourceMode(_:))) }
                    .keyboardShortcut(CommandCatalog.Shortcut.sourceMode.binding)
            }
            .disabled(hasPurloryEditor != true)
        }

        // 보기 ▸ 검색 · 사이드바 · 외형.
        CommandMenu("보기") {
            Button("검색 객체 열기") { editorRequests.spatialWorkspace?.openSearch() }
                .disabled(!session.isEditorEditable || session.isTransitioning || session.phase == .loading)
            Button("빠른 명령 팔레트…") {
                _ = WorkspaceQuickCommandPanel.present(
                    session: session,
                    requests: editorRequests,
                    theme: Self.resolvedTheme(palette: palette, effectiveDark: effectiveDark),
                    palette: palette,
                    toggleTheme: { toggleAppearance() }
                )
            }
            .keyboardShortcut(CommandCatalog.Shortcut.palette.binding)
            .disabled(!session.isEditorEditable || session.isTransitioning || session.phase == .loading)
            Button("원문 확인·질문…") { SourceSearchPanel.present(session: session, requests: editorRequests) }
                .keyboardShortcut(CommandCatalog.Shortcut.ask.binding)
                .disabled(!session.isEditorEditable || session.isTransitioning || session.phase == .loading)
            Button("이전 집필 위치로 돌아가기") { editorRequests.returnToWriting(in: session) }
                .keyboardShortcut(CommandCatalog.Shortcut.returnToWriting.binding)
                .disabled(!session.isEditorEditable
                    || editorRequests.sourceReturnPoint?.key.projectID != session.projectPresentation?.id)
            Divider()
            // 문서 내 검색 — 에디터의 performKeyEquivalent(⌘F)가 우선 처리하고,
            // 한글 IME 등으로 뷰에 닿지 못한 경우 이 메뉴가 안전망이 된다.
            Group {
                Button("문서에서 찾기") {
                    send(#selector(BlockTextView.purloryFindInDocument(_:)))
                }
                .keyboardShortcut(CommandCatalog.Shortcut.find.binding)
                Button("다음 찾기") {
                    send(#selector(BlockTextView.purloryFindNext(_:)))
                }
                .keyboardShortcut(CommandCatalog.Shortcut.next.binding)
                Button("이전 찾기") {
                    send(#selector(BlockTextView.purloryFindPrevious(_:)))
                }
                .keyboardShortcut(CommandCatalog.Shortcut.previous.binding)
            }
            .disabled(hasPurloryEditor != true)

            Button("프로젝트 검색") {
                guard (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return }
                sidebarVisible = true
                editorRequests.spatialWorkspace?.openSearch()
            }
            .keyboardShortcut(CommandCatalog.Shortcut.projectSearch.binding)

            Divider()

            Button(sidebarVisible ? "파일 목록 숨기기" : "파일 목록 보이기") {
                sidebarVisible.toggle()
            }
            .keyboardShortcut(CommandCatalog.Shortcut.sidebar.binding)

            Button((editorRequests.spatialWorkspace?.focusDimming ?? chromeHidden) ? "집중 모드 끄기" : "집중 모드") {
                if let spatial = editorRequests.spatialWorkspace {
                    chromeHidden = false
                    spatial.toggleWritingFocus()
                } else { chromeHidden.toggle() }
            }
            .keyboardShortcut(CommandCatalog.Shortcut.focus.binding)

            Divider()

            Button("글자 크게") { CompletionSettings.shared.editorFontSize += 1 }
                .keyboardShortcut(CommandCatalog.Shortcut.larger.binding)
            Button("글자 작게") { CompletionSettings.shared.editorFontSize -= 1 }
                .keyboardShortcut(CommandCatalog.Shortcut.smaller.binding)
            Button("기본 글자 크기") {
                CompletionSettings.shared.editorFontSize = CompletionSettings.defaultFontSize
            }
            .keyboardShortcut(CommandCatalog.Shortcut.reset.binding)

            Divider()

            Button(effectiveDark ? "라이트 모드" : "다크 모드") {
                toggleAppearance()
            }
            Button("시스템 외형 따르기") { setAppearance("") }
        }
    }

    private func send(_ selector: Selector) {
        NSApp.sendAction(selector, to: nil, from: nil)
    }

    /// 편집 대상 명령 공통 — 에디터 포커스가 없으면 비활성(무반응 제거, 이슈 #26).
    @ViewBuilder
    private func editCommand<Content: View>(_ title: String, shortcut: KeyEquivalent? = nil,
                                            modifiers: EventModifiers = [.command], _ action: @escaping () -> Void,
                                            @ViewBuilder content: () -> Content) -> some View {
        Button(title, action: action)
            .modifier(OptionalShortcut(shortcut: shortcut, modifiers: modifiers))
            .disabled(hasPurloryEditor != true)
        content()
    }

    struct OptionalShortcut: ViewModifier {
        let shortcut: KeyEquivalent?
        let modifiers: EventModifiers
        func body(content: Content) -> some View {
            if let shortcut {
                content.keyboardShortcut(shortcut, modifiers: modifiers)
            } else {
                content
            }
        }
    }

    private func presentModeChange() {
        guard let project = session.projectPresentation else { return }
        let target: WritingMode = project.mode == .fiction ? .general : .fiction
        let alert = NSAlert()
        alert.messageText = target == .general ? "일반 글쓰기로 바꿀까요?" : "소설 프로젝트로 바꿀까요?"
        alert.informativeText = target == .general
            ? "이 프로젝트에서 소설 전용 도구가 숨겨집니다. 문서와 인물·작품 설정은 보존되며 언제든 다시 열 수 있습니다."
            : "이 프로젝트에서 소설 전용 도구를 사용할 수 있습니다. 기존 문서의 종류와 내용은 유지됩니다."
        alert.addButton(withTitle: "변경")
        alert.addButton(withTitle: "취소")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try session.changeWritingMode(to: target, for: project.id)
        } catch {
            presentError(title: "글쓰기 모드를 바꾸지 못했습니다", error: error)
        }
    }

    private func presentNewProject(mode: WritingMode) {
        let alert = NSAlert()
        alert.messageText = mode == .fiction ? "새 Fiction 프로젝트" : "새 General 프로젝트"
        alert.informativeText = "프로젝트 이름을 입력하세요."
        alert.addButton(withTitle: "만들기")
        alert.addButton(withTitle: "취소")
        let titleField = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        titleField.placeholderString = "프로젝트 이름"
        alert.accessoryView = titleField
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        Task { @MainActor in
            do {
                try await ProjectCreationCoordinator(session: session)
                    .createProject(title: titleField.stringValue, mode: mode)
                editorRequests.focusEditor()
            } catch {
                presentError(title: "프로젝트를 만들지 못했습니다", error: error)
            }
        }
    }

    private func presentFolderImport(legacyArchive: Bool = false) {
        guard legacyArchive else {
            ImportPreviewSheet.present(coordinator: ImportProjectCoordinator(store: projectStore, session: session),
                                       requests: editorRequests, runtime: vaultRuntime)
            return
        }
        guard let selection = ProjectImportPanel.selectLegacyArchive() else { return }
        Task { @MainActor in
            do {
                try await ImportProjectCoordinator(store: projectStore, session: session)
                    .importFolder(
                        from: selection.directory,
                        legacyMode: selection.legacyMode,
                        legacyFileName: selection.legacyFileName
                    )
                editorRequests.focusEditor()
            } catch {
                presentError(title: "가져오지 못했습니다", error: error)
            }
        }
    }

    private func presentVaultV2Open() {
        guard let vaultURL = VaultV2FilePanels.selectExistingVaultFolder() else { return }
        let runtime = vaultRuntime ?? VaultWorkspaceRuntime()
        Task { @MainActor in
            do {
                try await runtime.openVaultV2(at: vaultURL, session: session, keepSecurityScope: true)
                editorRequests.focusEditor()
            } catch {
                presentError(title: "평문 보관함(Vault v2)을 열지 못했습니다", error: error)
            }
        }
    }

    private func presentVaultV2Migration() {
        guard let project = session.activeProject else { return }
        let runtime = vaultRuntime ?? VaultWorkspaceRuntime()
        guard let destination = VaultV2FilePanels.selectMigrationDestination(
            projectTitle: project.title,
            storageLocation: runtime.storageLocation
        ) else { return }
        Task { @MainActor in
            do {
                _ = try await runtime.migrateActiveProjectToVaultV2(session: session, destinationURL: destination)
                editorRequests.focusEditor()
            } catch {
                presentError(title: "평문 보관함(Vault v2)으로 복사하지 못했습니다", error: error)
            }
        }
    }

    private func presentProjectExport(epub: Bool) {
        guard let id = session.selectedDocumentID else { return }
        ExportPreview.present(session: session, documentID: id, format: epub ? .epub : .markdown)
    }

    private func printActiveManuscript() {
        guard let id = session.selectedDocumentID else { return }
        ExportPreview.present(session: session, documentID: id, format: .print)
    }

    private func presentError(title: String, error: Error) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .warning
        alert.addButton(withTitle: "확인")
        alert.runModal()
    }

    private var hasWorkspace: Bool {
        session.selectedDocumentPresentation != nil
    }

    private var canExport: Bool {
        session.selectedDocumentPresentation != nil && session.assetCatalog != nil
    }

    private func toggleAppearance() {
        setAppearance(effectiveDark ? "light" : "dark")
    }

    private func setAppearance(_ mode: String) {
        guard mode != appearance else { return }
        WorkspaceThemeTransition.perform(in: NSApp.keyWindow, workspace: editorRequests.nativeEditor?.window) {
            appearance = mode
        }
    }

    /// 현재 유효 외형이 다크인가 — 명시값이 있으면 그대로, "시스템 따름"이면 실제
    /// 시스템 외형으로 판단한다.
    private var effectiveDark: Bool {
        switch appearance {
        case "dark": true
        case "light": false
        default:
            NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
    }
}
