import AppKit
import PurloryDocumentEngine
import PurloryFoundation
import PurloryInference
import PurloryStorage
import SwiftUI

/// Onboarding actions stay on the verified ProjectSession/ProjectStore coordinator path.
@MainActor
public struct FirstRunFlow {
    private let session: ProjectSession
    private let creationCoordinator: ProjectCreationCoordinator
    private let importCoordinator: ImportProjectCoordinator
    private let vaultRuntime: VaultWorkspaceRuntime?
    private let editorRequests: ProjectEditorRequests

    public init(
        session: ProjectSession,
        store: ProjectStore,
        editorRequests: ProjectEditorRequests,
        vaultRuntime: VaultWorkspaceRuntime? = nil
    ) {
        self.session = session
        creationCoordinator = ProjectCreationCoordinator(session: session)
        importCoordinator = ImportProjectCoordinator(store: store, session: session)
        self.editorRequests = editorRequests
        self.vaultRuntime = vaultRuntime
    }

    public var recentProjects: [RecentProjectSummary] {
        session.recentProjects
    }

    func recentExcerpt(for id: WritingProjectID) async -> String? {
        await session.recentExcerpt(for: id)
    }

    public func createProject(mode: WritingMode) async throws {
        try await creationCoordinator.createProject(title: "", mode: mode)
        editorRequests.focusEditor()
    }

    public func openProject(id: WritingProjectID) async throws {
        guard recentProjects.contains(where: { $0.id == id }) else { throw ProjectSessionError.staleRuntime }
        try await session.activateProject(id: id)
        editorRequests.focusEditor()
    }

    func presentImport() {
        ImportPreviewSheet.present(coordinator: importCoordinator, requests: editorRequests, runtime: vaultRuntime)
    }

    func importFolder(selection: ProjectFolderSelection?) async throws {
        // NSOpenPanel cancellation ends here, before migration or activation begins.
        guard let selection else { return }
        try await importCoordinator.importFolder(
            from: selection.directory, legacyMode: selection.legacyMode, legacyFileName: selection.legacyFileName
        )
        editorRequests.focusEditor()
    }
}

/// Stitch `01` + `01-2` + `01-3` onboarding flow aligned strictly with `DESIGN.md`:
/// - `01`: minimalist open-canvas welcome/resume with blinking steel caret bar
/// - `01-2`: Fiction / General preview card selection with equation typing + 1100ms wave draw
/// - `01-3`: searchable, filterable vault picker with persisted favorites + folder import
public struct FirstRunView: View {
    private enum Step: Equatable {
        case home
        case newManuscript
        case openVault
    }

    private enum Operation: Equatable {
        case fiction
        case general
        case openVaultProject(WritingProjectID)
        case folderImport
    }

    private enum VaultFilter: String, CaseIterable, Identifiable {
        case all = "전체"
        case favorites = "즐겨찾기"
        case fiction = "소설"
        case general = "일반"
        var id: String {
            rawValue
        }
    }

    private static let favoritesDefaultsKey = "purlory.vault.favorites"
    private let flow: FirstRunFlow
    private let favoritesDefaults: UserDefaults
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var palette: PaletteSettings
    @AppStorage(PurloryUserDefaultsKeys.appearance) private var appearance = ""
    @State private var step: Step = .home
    @State private var operation: Operation?
    @State private var errorMessage: String?

    // 01-2 state
    @State private var selectedMode: WritingMode?
    @State private var typedEquation = "진자의 고유 진동수 ω² = ω₀² − γ²"
    @State private var waveProgress: CGFloat = 1
    @State private var generalAnimationTask: Task<Void, Never>?

    // 01-3 state
    @State private var vaultQuery = ""
    @State private var vaultFilter: VaultFilter = .all
    @State private var selectedVaultID: WritingProjectID?
    @Environment(\.scenePhase) private var scenePhase
    @State private var recentPreview: (id: WritingProjectID, text: String)?
    @AppStorage private var hideRecentExcerpt: Bool
    @State private var favoriteVaultIDs: Set<String>

    public init(
        flow: FirstRunFlow,
        palette: PaletteSettings = .shared,
        favoritesDefaults: UserDefaults = .standard
    ) {
        self.flow = flow
        self.favoritesDefaults = favoritesDefaults
        _hideRecentExcerpt = AppStorage(wrappedValue: false, "purlory.hideRecentExcerpt", store: favoritesDefaults)
        _palette = ObservedObject(wrappedValue: palette)
        _favoriteVaultIDs = State(initialValue: Set(
            favoritesDefaults.stringArray(forKey: FirstRunView.favoritesDefaultsKey) ?? []
        ))
    }

    public var body: some View {
        let theme = palette.theme(for: colorScheme)
        // Onboarding sheet IS the real opaque NSWindow body — zero outer wrapper box.
        ZStack {
            WorkspaceDockedBackdrop(
                theme: theme,
                surface: theme.editorSurface,
                trafficLightLeadingInset: 20
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                topBar(theme: theme)

                Group {
                    switch step {
                    case .home:
                        homeStep(theme: theme)
                            .transition(stepTransition)
                    case .newManuscript:
                        newManuscriptStep(theme: theme)
                            .transition(stepTransition)
                    case .openVault:
                        openVaultStep(theme: theme)
                            .transition(stepTransition)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(
                    reduceMotion ? nil : WorkspaceHTMLStyle.animation(WorkspaceHTMLStyle.surfaceInDuration),
                    value: step
                )

                if let errorMessage {
                    Text(errorMessage)
                        .purloryUIFont(12)
                        .foregroundStyle(theme.dangerC)
                        .padding(.horizontal, 40)
                        .padding(.bottom, 18)
                        .accessibilityLabel("프로젝트 열기 오류: \(errorMessage)")
                }
            }
            .overlay(alignment: .leading) {
                if step != .home {
                    edgeCircleButton(symbol: "chevron.left", label: "이전 화면", theme: theme) {
                        navigate(to: .home)
                    }
                    .padding(.leading, 20)
                    .accessibilityIdentifier("purlory.first-run.back")
                }
            }
            .overlay(alignment: .trailing) {
                if step == .newManuscript, let mode = selectedMode {
                    edgeCircleButton(symbol: "chevron.right", label: "선택한 원고 시작", prominent: true, theme: theme) {
                        perform(mode == .fiction ? .fiction : .general) {
                            try await flow.createProject(mode: mode)
                        }
                    }
                    .disabled(operation != nil)
                    .padding(.trailing, 20)
                    .accessibilityIdentifier("purlory.first-run.next")
                } else if step == .openVault, let id = selectedVaultID,
                          filteredVaultProjects.contains(where: { $0.id == id }) {
                    edgeCircleButton(symbol: "chevron.right", label: "선택한 보관함 열기", prominent: true, theme: theme) {
                        perform(.openVaultProject(id)) {
                            try await flow.openProject(id: id)
                        }
                    }
                    .disabled(operation != nil)
                    .padding(.trailing, 20)
                    .accessibilityIdentifier("purlory.first-run.vault.open")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.editorSurfaceC)
        .tint(theme.blueC)
        .onChange(of: filteredVaultProjects.map(\.id)) { _, ids in
            if let selectedVaultID, !ids.contains(selectedVaultID) { self.selectedVaultID = nil }
        }
        .onDisappear { generalAnimationTask?.cancel() }
    }

    private var stepTransition: AnyTransition {
        reduceMotion ? .identity : .opacity.combined(with: .offset(y: 4))
    }

    private func navigate(to next: Step) {
        errorMessage = nil
        if reduceMotion {
            step = next
        } else {
            withAnimation(WorkspaceHTMLStyle.animation(WorkspaceHTMLStyle.surfaceInDuration)) {
                step = next
            }
        }
    }

    private func topBar(theme: PurloryTheme) -> some View {
        HStack {
            if step != .home {
                Text(step == .newManuscript ? "새 원고 시작" : "보관함 열기")
                    .font(PurloryFonts.monoUI(10.5, .medium))
                    .foregroundStyle(theme.mutedInkC)
            }
            Spacer()
            Button {
                appearance = colorScheme == .dark ? "light" : "dark"
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "circle.lefthalf.filled")
                        .font(.system(size: 12))
                    Text(colorScheme == .dark ? "밝게" : "어둡게")
                        .purloryUIFont(12.5, .medium)
                }
                .foregroundStyle(theme.ink2C)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(theme.hoverC, in: Capsule())
            }
            .buttonStyle(WorkspacePillButtonStyle(theme: theme))
            .accessibilityIdentifier("purlory.first-run.theme-toggle")
        }
        .padding(.horizontal, 28)
        .padding(.top, 22)
    }

    // MARK: - 01 · 처음 열기와 이어쓰기

    private var previewID: WritingProjectID? {
        guard scenePhase == .active, !hideRecentExcerpt, step == .home else { return nil }
        return flow.recentProjects.first?.id
    }

    private func homeStep(theme: PurloryTheme) -> some View {
        HStack(alignment: .center, spacing: 56) {
            VStack(alignment: .leading, spacing: 26) {
                HStack(alignment: .center, spacing: 10) {
                    Text("Purlory")
                        .purlorySerifFont(66, .semibold)
                        .tracking(-2.5)
                        .foregroundStyle(theme.inkC)
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(theme.blueC)
                        .frame(width: 3, height: 54)
                        .stitchCaretBlink()
                        .accessibilityHidden(true)
                }

                VStack(alignment: .leading, spacing: 8) {
                    if let recent = flow.recentProjects.first {
                        Text("\(recent.title)  ·  \(recent.mode == .fiction ? "소설" : "일반 글쓰기")")
                            .purloryUIFont(12.5, .medium)
                            .foregroundStyle(theme.mutedInkC)
                    } else {
                        Text("새 원고 · 자유로운 집필")
                            .purloryUIFont(12.5, .medium)
                            .foregroundStyle(theme.mutedInkC)
                    }
                    let excerpt = recentPreview.flatMap { $0.id == previewID ? $0.text : nil }
                    Text(excerpt ?? "무엇을 쓰든, 먼저 원고부터 여세요.\nAI 자동완성은 설정에서 직접 켤 때까지 내려받지 않습니다.")
                        .lineLimit(excerpt == nil ? nil : 2)
                        .task(id: previewID) {
                            recentPreview = nil
                            guard let id = previewID, let text = await flow.recentExcerpt(for: id),
                                  !Task.isCancelled, previewID == id else { return }
                            recentPreview = (id, text)
                        }
                        .contextMenu {
                            Toggle("마지막 장면 숨기기", isOn: $hideRecentExcerpt)
                        }
                        .purlorySerifFont(16.5)
                        .lineSpacing(10)
                        .foregroundStyle(theme.inkC)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Button {
                    if let recent = flow.recentProjects.first {
                        perform(.openVaultProject(recent.id)) {
                            try await flow.openProject(id: recent.id)
                        }
                    } else {
                        perform(.fiction) {
                            try await flow.createProject(mode: .fiction)
                        }
                    }
                } label: {
                    HStack(spacing: 16) {
                        if operation == .fiction {
                            ProgressView().controlSize(.small)
                        } else {
                            Text(flow.recentProjects.isEmpty ? "Fiction 시작" : "이어서 쓰기")
                                .purloryUIFont(14, .semibold)
                            Image(systemName: "arrow.right")
                                .font(.system(size: 13, weight: .semibold))
                        }
                    }
                    .foregroundStyle(theme.blueC.accessibleForegroundC)
                    .padding(.horizontal, 24)
                    .frame(height: 44)
                    .background(theme.blueC, in: Capsule())
                }
                .buttonStyle(WorkspacePillButtonStyle(prominent: true, theme: theme))
                .disabled(operation != nil)
                .accessibilityIdentifier("purlory.first-run.fiction")
            }
            .frame(maxWidth: 420, alignment: .leading)

            Rectangle()
                .fill(theme.sepStrongC)
                .frame(width: 1, height: 220)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 6) {
                FirstRunQuietRowButton(title: "새 원고 쓰기", symbol: "plus", busy: false, theme: theme) {
                    navigate(to: .newManuscript)
                }
                .disabled(operation != nil)
                .accessibilityIdentifier("purlory.first-run.new-manuscript")

                FirstRunQuietRowButton(title: "보관함 열기", symbol: "books.vertical", busy: false, theme: theme) {
                    navigate(to: .openVault)
                }
                .disabled(operation != nil)
                .accessibilityIdentifier("purlory.first-run.vault")

                FirstRunQuietRowButton(
                    title: "General Writing 시작",
                    symbol: "doc.text",
                    busy: operation == .general,
                    theme: theme
                ) {
                    perform(.general) {
                        try await flow.createProject(mode: .general)
                    }
                }
                .disabled(operation != nil)
                .accessibilityIdentifier("purlory.first-run.general")

                FirstRunQuietRowButton(
                    title: "기존 원고 가져오기…",
                    symbol: "arrow.down",
                    busy: operation == .folderImport,
                    theme: theme
                ) {
                    flow.presentImport()
                }
                .disabled(operation != nil)
                .accessibilityIdentifier("purlory.first-run.import")

                FirstRunQuietRowButton(
                    title: "이전 원고 파일 선택…",
                    symbol: "clock.arrow.circlepath",
                    busy: false,
                    theme: theme
                ) {
                    guard let selection = ProjectImportPanel.selectLegacyArchive() else { return }
                    perform(.folderImport) {
                        try await flow.importFolder(selection: selection)
                    }
                }
                .disabled(operation != nil)
                .accessibilityIdentifier("purlory.first-run.legacy-recovery")
            }
            .frame(width: 248, alignment: .leading)
        }
        .padding(.horizontal, 64)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 01-2 · 새 원고 시작 (카드 선택 + 수식 타이핑 & 1100ms 감쇠 파형 애니메이션)

    private func newManuscriptStep(theme: PurloryTheme) -> some View {
        VStack(alignment: .leading, spacing: 30) {
            HStack(alignment: .center, spacing: 8) {
                Text("어떤 글로 시작할까요?")
                    .purlorySerifFont(34, .semibold)
                    .tracking(-0.8)
                    .foregroundStyle(theme.inkC)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(theme.blueC)
                    .frame(width: 3, height: 32)
                    .stitchCaretBlink()
                    .accessibilityHidden(true)
            }

            HStack(alignment: .top, spacing: 24) {
                modeCard(
                    mode: .fiction,
                    title: "소설 프로젝트",
                    symbol: "book",
                    theme: theme
                ) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("장편 연속 편집 · 장면 연결")
                                .font(PurloryFonts.monoUI(10))
                                .foregroundStyle(theme.mutedInkC)
                            Spacer()
                            Text("인물 노트 연동")
                                .font(PurloryFonts.monoUI(9.5, .medium))
                                .foregroundStyle(theme.ink2C)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(theme.editorSurfaceC, in: Capsule())
                        }
                        Text("새벽 다섯 시의 승강장은 아직 어둠을 덜어내지 못한 채였다. 젖은 철길 위로 첫차의 전조등이 길게 번졌다.")
                            .purlorySerifFont(13.5)
                            .lineSpacing(7)
                            .foregroundStyle(theme.ink2C)
                        HStack {
                            Rectangle().fill(theme.sepStrongC).frame(height: 1)
                            Text("장면 구분 · 05. 돌아오지 않는 편지.md")
                                .font(PurloryFonts.monoUI(9.5))
                                .foregroundStyle(theme.mutedInkC)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(theme.editorSurfaceC, in: Capsule())
                                .fixedSize()
                            Rectangle().fill(theme.sepStrongC).frame(height: 1)
                        }
                        Text("서윤은 코트 안주머니에 봉투를 넣은 채 역 앞 헌책방 쪽으로 발걸음을 옮겼다.")
                            .purlorySerifFont(13.5)
                            .lineSpacing(7)
                            .foregroundStyle(theme.inkC)
                    }
                }

                modeCard(
                    mode: .general,
                    title: "일반 글쓰기",
                    symbol: "doc.text.magnifyingglass",
                    theme: theme
                ) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("노트 · 수식 · 그래프 삽입")
                                .font(PurloryFonts.monoUI(10))
                                .foregroundStyle(theme.mutedInkC)
                            Spacer()
                            Text("$$ LaTeX $$")
                                .font(PurloryFonts.monoUI(9.5, .medium))
                                .foregroundStyle(theme.mutedInkC)
                        }
                        Text("공기 저항이 작은 진자의 움직임은 시간에 따라 진폭이 서서히 줄어드는 감쇠 곡선을 그린다.")
                            .purlorySerifFont(13.5)
                            .lineSpacing(7)
                            .foregroundStyle(theme.ink2C)
                        Text(typedEquation)
                            .purlorySerifFont(13, .medium)
                            .foregroundStyle(theme.inkC)
                            .frame(height: 22, alignment: .leading)
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(theme.editorSurfaceC)
                            .frame(height: 76)
                            .overlay(
                                DampedWaveShape()
                                    .trim(from: 0, to: waveProgress)
                                    .stroke(
                                        theme.inkC,
                                        style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round)
                                    )
                                    .padding(.horizontal, 18)
                                    .padding(.vertical, 12)
                            )
                        Text("그림 1. 감쇠 조화 진동자의 시간에 따른 변위")
                            .font(PurloryFonts.monoUI(9.5))
                            .foregroundStyle(theme.mutedInkC)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
                .onHover { hovering in
                    if hovering { playGeneralWritingAnimation() }
                }
            }
        }
        .padding(.horizontal, 88)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func modeCard<Preview: View>(
        mode: WritingMode,
        title: String,
        symbol: String,
        theme: PurloryTheme,
        @ViewBuilder preview: () -> Preview
    ) -> some View {
        let selected = selectedMode == mode
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(selected ? theme.blueC : theme.inkC)
                Text(title)
                    .purloryUIFont(17, .semibold)
                    .foregroundStyle(theme.inkC)
                Spacer()
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(theme.blueC)
                }
            }
            preview()
                .padding(18)
                .frame(maxWidth: .infinity, minHeight: 244, alignment: .topLeading)
                .background(
                    RoundedRectangle(cornerRadius: PurloryRadius.paper, style: .continuous)
                        .fill(selected ? theme.activeBgC.opacity(theme.isDark ? 0.45 : 0.65) : theme.activeToolSurfaceC)
                        .overlay(
                            RoundedRectangle(cornerRadius: PurloryRadius.paper, style: .continuous)
                                .strokeBorder(selected ? theme.blueC : theme.paperRimC, lineWidth: selected ? 1.5 : 1)
                        )
                )
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            selectedMode = mode
            perform(mode == .fiction ? .fiction : .general) {
                try await flow.createProject(mode: mode)
            }
        }
        .onTapGesture {
            withAnimation(reduceMotion ? nil : WorkspaceHTMLStyle.animation(0.22)) {
                selectedMode = selected ? nil : mode
            }
            if mode == .general { playGeneralWritingAnimation() }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("purlory.first-run.mode.\(mode == .fiction ? "fiction" : "general")")
        .accessibilityValue(selected ? "선택됨" : "")
    }

    private func playGeneralWritingAnimation() {
        generalAnimationTask?.cancel()
        let fullLine = "진자의 고유 진동수 ω² = ω₀² − γ²"
        guard !reduceMotion else {
            typedEquation = fullLine
            waveProgress = 1
            return
        }
        typedEquation = ""
        waveProgress = 0
        generalAnimationTask = Task { @MainActor in
            for idx in 1 ... fullLine.count {
                guard !Task.isCancelled else { return }
                typedEquation = String(fullLine.prefix(idx))
                try? await Task.sleep(for: .milliseconds(36))
            }
            guard !Task.isCancelled else { return }
            withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 1.1)) {
                waveProgress = 1
            }
        }
    }

    // MARK: - 01-3 · 보관함 열기 (검색 · 필터 · 즐겨찾기)

    private var filteredVaultProjects: [RecentProjectSummary] {
        let query = vaultQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return flow.recentProjects.filter { item in
            let isFav = favoriteVaultIDs.contains(item.id.rawValue.uuidString)
            let matchesFilter: Bool = switch vaultFilter {
            case .all: true
            case .favorites: isFav
            case .fiction: item.mode == .fiction
            case .general: item.mode == .general
            }
            let matchesQuery = query.isEmpty || item.title.lowercased().contains(query)
            return matchesFilter && matchesQuery
        }
    }

    private func openVaultStep(theme: PurloryTheme) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .center, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13))
                        .foregroundStyle(theme.mutedInkC)
                    TextField("보관함 검색…", text: $vaultQuery)
                        .textFieldStyle(.plain)
                        .purloryUIFont(13)
                        .foregroundStyle(theme.inkC)
                        .accessibilityIdentifier("purlory.first-run.vault.search")
                }
                .padding(.horizontal, 14)
                .frame(height: 36)
                .background(
                    theme.activeToolSurfaceC,
                    in: RoundedRectangle(cornerRadius: PurloryRadius.paper, style: .continuous)
                )
                .overlay(RoundedRectangle(cornerRadius: PurloryRadius.paper, style: .continuous).strokeBorder(
                    theme.paperRimC,
                    lineWidth: 1
                ))

                HStack(spacing: 2) {
                    ForEach(VaultFilter.allCases) { filter in
                        let active = vaultFilter == filter
                        Button {
                            withAnimation(reduceMotion ? nil : WorkspaceHTMLStyle
                                .animation(WorkspaceHTMLStyle.quickDuration)) {
                                    vaultFilter = filter
                                }
                        } label: {
                            Text(filter.rawValue)
                                .purloryUIFont(11.5, active ? .semibold : .regular)
                                .foregroundStyle(active ? theme.selectedRowInkC : theme.ink2C)
                                .padding(.horizontal, 12)
                                .frame(height: 30)
                                .background(active ? theme.activeBgC : .clear, in: Capsule())
                        }
                        .buttonStyle(WorkspacePillButtonStyle(theme: theme))
                        .accessibilityIdentifier("purlory.first-run.vault.filter.\(filter.rawValue)")
                    }
                }
                .padding(3)
                .background(theme.activeToolSurfaceC, in: Capsule())
            }

            if filteredVaultProjects.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "folder")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(theme.mutedInkC)
                    Text(flow.recentProjects.isEmpty ? "최근 연 보관함이 아직 없습니다." : "조건에 맞는 보관함이 없습니다.")
                        .purloryUIFont(13.5, .medium)
                        .foregroundStyle(theme.ink2C)
                    Text("다른 폴더에서 기존 원고를 선택하거나 새 원고를 시작할 수 있습니다.")
                        .purloryUIFont(12)
                        .foregroundStyle(theme.mutedInkC)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(filteredVaultProjects) { project in
                            vaultRow(project, theme: theme)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            HStack {
                Button {
                    flow.presentImport()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 13))
                        Text("다른 폴더에서 찾기")
                            .purloryUIFont(12.5, .medium)
                    }
                    .foregroundStyle(theme.inkC)
                    .padding(.horizontal, 16)
                    .frame(height: 36)
                    .background(theme.hoverC, in: Capsule())
                }
                .buttonStyle(WorkspacePillButtonStyle(theme: theme))
                .accessibilityIdentifier("purlory.first-run.vault.browse")

                Spacer()

                Text("\(filteredVaultProjects.count)개 보관함")
                    .font(PurloryFonts.monoUI(10.5))
                    .foregroundStyle(theme.mutedInkC)
            }
        }
        .padding(.horizontal, 88)
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func vaultRow(_ project: RecentProjectSummary, theme: PurloryTheme) -> some View {
        let key = project.id.rawValue.uuidString
        let isFav = favoriteVaultIDs.contains(key)
        let isSelected = selectedVaultID == project.id
        return HStack(spacing: 14) {
            Image(systemName: project.mode == .fiction ? "book" : "doc.text")
                .font(.system(size: 15))
                .foregroundStyle(isSelected ? theme.selectedRowInkC : theme.blueC)
                .frame(width: 28, height: 28)
                .background(theme.editorSurfaceC, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(project.title.isEmpty ? "제목 없는 프로젝트" : project.title)
                    .purloryUIFont(13.5, .semibold)
                    .foregroundStyle(isSelected ? theme.selectedRowInkC : theme.inkC)
                    .lineLimit(1)
                Text(project.mode == .fiction ? "소설 프로젝트" : "일반 글쓰기")
                    .font(PurloryFonts.monoUI(10))
                    .foregroundStyle(theme.mutedInkC)
            }
            Spacer()
            Button {
                if isFav { favoriteVaultIDs.remove(key) } else { favoriteVaultIDs.insert(key) }
                favoritesDefaults.set(Array(favoriteVaultIDs), forKey: Self.favoritesDefaultsKey)
            } label: {
                Image(systemName: isFav ? "star.fill" : "star")
                    .font(.system(size: 13))
                    .foregroundStyle(isFav ? theme.blueC : theme.mutedInkC)
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isFav ? "즐겨찾기 해제" : "즐겨찾기 추가")
            if isSelected {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(theme.selectedRowInkC)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 58)
        .background(
            RoundedRectangle(cornerRadius: PurloryRadius.paper, style: .continuous)
                .fill(isSelected ? theme.activeBgC : theme.activeToolSurfaceC)
                .overlay(
                    RoundedRectangle(cornerRadius: PurloryRadius.paper, style: .continuous)
                        .strokeBorder(isSelected ? theme.blueC : theme.paperRimC, lineWidth: 1)
                )
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            selectedVaultID = project.id
            perform(.openVaultProject(project.id)) {
                try await flow.openProject(id: project.id)
            }
        }
        .onTapGesture {
            withAnimation(reduceMotion ? nil : WorkspaceHTMLStyle.animation(WorkspaceHTMLStyle.quickDuration)) {
                selectedVaultID = isSelected ? nil : project.id
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("purlory.first-run.vault.item.\(key)")
    }

    private func edgeCircleButton(
        symbol: String,
        label: String,
        prominent: Bool = false,
        theme: PurloryTheme,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(prominent ? theme.blueC.accessibleForegroundC : theme.inkC)
                .frame(width: 44, height: 44)
                .background(prominent ? theme.blueC : theme.activeToolSurfaceC, in: Circle())
                .overlay(Circle().strokeBorder(prominent ? .clear : theme.paperRimC, lineWidth: 1))
                .shadow(color: .black.opacity(theme.isDark ? 0.25 : 0.08), radius: 8, y: 2)
        }
        .buttonStyle(WorkspacePillButtonStyle(prominent: prominent, theme: theme))
        .accessibilityLabel(label)
    }

    private func perform(
        _ requestedOperation: Operation,
        action: @escaping @MainActor () async throws -> Void
    ) {
        guard operation == nil else { return }
        operation = requestedOperation
        errorMessage = nil
        Task { @MainActor in
            do {
                try await action()
            } catch {
                errorMessage = error.localizedDescription
            }
            operation = nil
        }
    }
}

/// Damped harmonic wave curve drawn smoothly over 1100ms in Stitch `01-2`.
private struct DampedWaveShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let steps = 140
        let midY = rect.midY
        let maxAmp = rect.height * 0.44
        for i in 0 ... steps {
            let t = Double(i) / Double(steps)
            let x = rect.minX + rect.width * CGFloat(t)
            let y = midY - maxAmp * CGFloat(exp(-2.1 * t) * sin(2 * Double.pi * 4.5 * t))
            if i == 0 { path.move(to: CGPoint(x: x, y: y)) }
            else { path.addLine(to: CGPoint(x: x, y: y)) }
        }
        return path
    }
}

/// Quiet action row matching Stitch 01.png: transparent at rest with subtle hover pill wash.
private struct FirstRunQuietRowButton: View {
    let title: String
    let symbol: String
    let busy: Bool
    let theme: PurloryTheme
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                if busy {
                    ProgressView().controlSize(.small).frame(width: 22)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(theme.blueC)
                        .frame(width: 22)
                }
                Text(title)
                    .purloryUIFont(13.5, .medium)
                    .foregroundStyle(theme.inkC)
                Spacer()
            }
            .padding(.horizontal, 16)
            .frame(height: 42)
            .background(hovered ? theme.hoverC.opacity(0.85) : .clear, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(WorkspacePillButtonStyle(theme: theme))
        .onHover { hovered = $0 }
        .animation(WorkspaceHTMLStyle.animation(WorkspaceHTMLStyle.quickDuration), value: hovered)
    }
}
