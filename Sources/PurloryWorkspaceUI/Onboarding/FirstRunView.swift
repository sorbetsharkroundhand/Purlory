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
        await vaultRuntime?.attachIfAdopted(session: session)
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
    enum Step: Equatable {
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
    @Observable final class Navigation {
        private(set) var step: Step = .home
        private(set) var selectedMode: WritingMode = .fiction
        var hoverMode: WritingMode?

        func show(_ next: Step) {
            hoverMode = nil
            if next == .newManuscript { selectedMode = .fiction }
            step = next
        }

        func select(_ mode: WritingMode) {
            selectedMode = mode
        }
    }

    @State private var navigation = Navigation()
    private var step: Step {
        navigation.step
    }

    private var selectedMode: WritingMode {
        navigation.selectedMode
    }

    private var hoverMode: WritingMode? {
        navigation.hoverMode
    }

    init(flow: FirstRunFlow, favoritesDefaults: UserDefaults, navigation: Navigation) {
        self.init(flow: flow, favoritesDefaults: favoritesDefaults)
        _navigation = State(initialValue: navigation)
    }

    @State private var operation: Operation?
    @State private var errorMessage: String?

    /// Vault list state
    @State private var hoveredVault: WritingProjectID?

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
            InkRibbon(dark: theme.isDark).ignoresSafeArea()

            VStack(spacing: 0) {
                topBar(theme: theme)

                Group {
                    switch step {
                    case .home:
                        homeStep(theme: theme)
                            .transition(.identity)
                    case .newManuscript:
                        newManuscriptStep(theme: theme)
                            .transition(.identity)
                    case .openVault:
                        openVaultStep(theme: theme)
                            .transition(.identity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                        navigate(to: step == .openVault ? .newManuscript : .home)
                    }
                    .padding(.leading, 20)
                    .accessibilityIdentifier("purlory.first-run.back")
                }
            }
            .overlay(alignment: .trailing) {
                if step == .newManuscript {
                    let mode = selectedMode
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
        .ignoresSafeArea(.container, edges: .top)
        .tint(theme.blueC)
        .onChange(of: filteredVaultProjects.map(\.id)) { _, ids in
            if selectedVaultID.map({ ids.contains($0) }) != true { selectedVaultID = ids.first }
        }
    }

    private func navigate(to next: Step) {
        errorMessage = nil
        hoveredVault = nil
        if next == .openVault {
            vaultQuery = ""
            vaultFilter = .all
            selectedVaultID = flow.recentProjects.first?.id
        }
        navigation.show(next)
    }

    private func topBar(theme: PurloryTheme) -> some View {
        HStack {
            if step != .home {
                Text(step == .newManuscript ? "새 원고 시작" : "보관함 열기")
                    .padding(.leading, 54)
                    .font(PurloryFonts.monoUI(10.5, .medium))
                    .foregroundStyle(theme.mutedInkC)
            }
            Spacer()
            InkThemeButton(theme: theme) {
                appearance = theme.isDark ? "light" : "dark"
            }
            .accessibilityIdentifier("purlory.first-run.theme-toggle")
        }
        .padding(.horizontal, 28)
        .padding(.top, 20)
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

                .inkSettle(1)
                VStack(alignment: .leading, spacing: 10) {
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

                .inkSettle(2)
                InkAction(theme: theme) {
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
                    if operation == .fiction {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(flow.recentProjects.isEmpty ? "Fiction 시작" : "이어서 쓰기")
                            .purloryUIFont(14, .semibold)
                    }
                }
                .inkSettle(3)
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
            .inkSettle(4)
        }
        .padding(.horizontal, 64)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 01-2 · Writing mode and hover previews

    private func newManuscriptStep(theme: PurloryTheme) -> some View {
        let novel = hoverMode == .fiction
        let general = hoverMode == .general
        return VStack(alignment: .leading, spacing: 30) {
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

            .inkSettle(1)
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
                                .foregroundStyle(novel ? theme.selectedRowInkC : theme.ink2C)
                                .padding(.horizontal, 9).padding(.vertical, 3)
                                .background(novel ? theme.activeBgC : theme.editorSurfaceC, in: Capsule())
                                .offset(y: novel && !reduceMotion ? -1 : 0)
                                .shadow(color: theme.blueC.opacity(novel ? 0.18 : 0), radius: 4, y: 2)
                                .inkHover(novel, duration: 0.22, reduced: reduceMotion)
                        }
                        Text("새벽 다섯 시의 승강장은 아직 어둠을 덜어내지 못한 채였다. 젖은 철길 위로 첫차의 전조등이 길게 번졌다.")
                            .purlorySerifFont(13.5)
                            .lineSpacing(7)
                            .foregroundStyle(theme.ink2C)
                        HStack {
                            Rectangle().fill(novel ? theme.blueC.opacity(0.48) : theme.sepStrongC).frame(height: 1)
                            Text("장면 구분 · 05. 돌아오지 않는 편지.md")
                                .font(PurloryFonts.monoUI(9.5))
                                .foregroundStyle(novel ? theme.selectedRowInkC : theme.mutedInkC)
                                .padding(.horizontal, 9).padding(.vertical, 3)
                                .background(theme.editorSurfaceC, in: Capsule())
                                .overlay(Capsule().strokeBorder(theme.blueC.opacity(novel ? 0.34 : 0), lineWidth: 1))
                                .scaleEffect(novel && !reduceMotion ? 1.02 : 1).fixedSize()
                            Rectangle().fill(novel ? theme.blueC.opacity(0.48) : theme.sepStrongC).frame(height: 1)
                        }.inkHover(novel, duration: 0.24, reduced: reduceMotion)
                        HStack(alignment: .top, spacing: 0) {
                            Text("서윤").purlorySerifFont(13.5)
                                .foregroundStyle(novel ? theme.selectedRowInkC : theme.inkC)
                                .padding(.horizontal, 2)
                                .background(
                                    theme.blueC.opacity(novel ? 0.14 : 0),
                                    in: RoundedRectangle(cornerRadius: 4)
                                )
                                .overlay(alignment: .bottom) {
                                    Rectangle().fill(theme.blueC).frame(height: 1.5).opacity(novel ? 1 : 0)
                                }
                                .fixedSize()
                            Text("은 코트 안주머니에 봉투를 넣은 채 역 앞 헌책방 쪽으로 발걸음을 옮겼다.")
                                .purlorySerifFont(13.5).lineSpacing(7).foregroundStyle(theme.inkC)
                            RoundedRectangle(cornerRadius: 1).fill(theme.blueC).frame(width: 2, height: 14)
                                .stitchCaretBlink().opacity(novel ? 1 : 0)
                                .inkHover(novel, duration: 0.18, reduced: reduceMotion)
                        }.inkHover(novel, duration: 0.22, reduced: reduceMotion)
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
                            Text("$$ LaTeX $$").font(PurloryFonts.monoUI(9.5, .medium))
                                .foregroundStyle(general ? theme.selectedRowInkC : theme.mutedInkC)
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(general ? theme.activeBgC : .clear, in: Capsule())
                        }
                        Text("공기 저항이 작은 진자의 움직임은 시간에 따라 진폭이 서서히 줄어드는 감쇠 곡선을 그린다.")
                            .purlorySerifFont(13.5).lineSpacing(7).foregroundStyle(theme.ink2C)
                        Text("진자의 고유 진동수 ω² = ω₀² − γ²")
                            .purlorySerifFont(13.5, .semibold)
                            .foregroundStyle(general ? theme.selectedRowInkC : theme.inkC)
                            .offset(x: general && !reduceMotion ? 2 : 0)
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(theme.editorSurfaceC).frame(height: 76)
                            .overlay {
                                DampedGraph(hover: general, theme: theme)
                                RoundedRectangle(cornerRadius: 10).strokeBorder(
                                    theme.blueC.opacity(general ? 0.28 : 0),
                                    lineWidth: 1
                                )
                            }
                            .shadow(color: theme.blueC.opacity(general ? 0.10 : 0), radius: 7, y: 4)
                        Text("그림 1. 감쇠 조화 진동자의 시간에 따른 변위")
                            .font(PurloryFonts.monoUI(9.5))
                            .foregroundStyle(theme.mutedInkC)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
                .inkHover(general, duration: 0.22, reduced: reduceMotion)
            }.inkSettle(2)
        }
        .padding(.horizontal, 96)
        .padding(.bottom, 28)
        .frame(maxWidth: 1120, maxHeight: .infinity)
    }

    private func modeCard<Preview: View>(
        mode: WritingMode,
        title: String,
        symbol: String,
        theme: PurloryTheme,
        @ViewBuilder preview: () -> Preview
    ) -> some View {
        let selected = selectedMode == mode
        let hovered = hoverMode == mode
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
            preview().padding(20)
                .frame(maxWidth: .infinity, minHeight: 262, alignment: .topLeading)
                .background {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(theme.editorSurfaceC.opacity(selected ? 1 : 0.78))
                        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .fill(theme.activeBgC.opacity(selected ? 0.68 : 0)))
                        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .strokeBorder(
                                selected ? theme.blueC : (hovered ? theme.blueC.opacity(0.42) : theme.paperRimC),
                                lineWidth: selected ? 1.5 : 1
                            ))
                        .shadow(
                            color: .black.opacity(hovered || selected ? (theme.isDark ? 0.18 : 0.06) : 0),
                            radius: 12,
                            y: 6
                        )
                }
                .overlay(alignment: .topTrailing) {
                    InkDots(color: theme.blueC).frame(width: 9, height: 9).padding(16)
                        .opacity(hovered || selected ? 0.55 : 0)
                }
        }
        .offset(y: hovered && !reduceMotion ? -3 : 0)
        .inkHover(hovered, duration: 0.18, reduced: reduceMotion)
        .inkHover(selected, duration: 0.18, reduced: reduceMotion)
        .contentShape(Rectangle())
        .onHover { if $0 { navigation.hoverMode = mode } else if hovered { navigation.hoverMode = nil } }
        .onTapGesture { navigation.select(mode) }
        .accessibilityAction { navigation.select(mode) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("purlory.first-run.mode.\(mode == .fiction ? "fiction" : "general")")
        .accessibilityValue(selected ? "선택됨" : "")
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
            let row = item.title + (item.mode == .fiction ? " 소설 프로젝트" : " 일반 글쓰기")
            let matchesQuery = query.isEmpty || row.lowercased().contains(query)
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

            .inkSettle(1)
            Group {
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

            }.inkSettle(2)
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
            .inkSettle(3)
        }
        .padding(.horizontal, 96)
        .padding(.vertical, 28)
        .frame(maxWidth: 1040)
        .onAppear { if selectedVaultID == nil { selectedVaultID = filteredVaultProjects.first?.id } }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func vaultRow(_ project: RecentProjectSummary, theme: PurloryTheme) -> some View {
        let key = project.id.rawValue.uuidString
        let isFav = favoriteVaultIDs.contains(key)
        let hovered = hoveredVault == project.id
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
                .fill(theme.editorSurfaceC.opacity(hovered || isSelected ? 1 : 0.78))
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(theme.activeBgC.opacity(isSelected ? 0.82 : (hovered ? 0.36 : 0))))
                .overlay(
                    RoundedRectangle(cornerRadius: PurloryRadius.paper, style: .continuous)
                        .strokeBorder(
                            isSelected ? theme.blueC : (hovered ? theme.blueC.opacity(0.32) : theme.paperRimC),
                            lineWidth: 1
                        )
                )
        )
        .inkHover(hovered, duration: 0.14, reduced: reduceMotion)
        .overlay(alignment: .trailing) {
            InkDots(color: theme.blueC).frame(width: 6, height: 6).padding(.trailing, 52)
                .opacity(hovered ? 0.7 : 0).inkHover(hovered, duration: 0.16, reduced: reduceMotion)
                .offset(x: hovered || reduceMotion ? 0 : -4).inkHover(hovered, duration: 0.18, reduced: reduceMotion)
        }
        .offset(x: hovered && !reduceMotion ? 2 : 0).inkHover(hovered, duration: 0.16, reduced: reduceMotion)
        .onHover { if $0 { hoveredVault = project.id } else if hovered { hoveredVault = nil } }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            selectedVaultID = project.id
            perform(.openVaultProject(project.id)) {
                try await flow.openProject(id: project.id)
            }
        }
        .onTapGesture {
            withAnimation(reduceMotion ? nil : WorkspaceHTMLStyle.animation(WorkspaceHTMLStyle.quickDuration)) {
                selectedVaultID = project.id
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
        InkAction(theme: theme, prominent: prominent, arrow: false, action: action) {
            Image(systemName: symbol).font(.system(size: 15, weight: .semibold))
        }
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

/// The SVG uses a 420 x 76 viewBox and 90 equal horizontal steps.
private struct DampedWaveShape: Shape {
    static let heights: [CGFloat] = [
        38.0,
        29.5,
        22.3,
        16.9,
        13.7,
        13.1,
        14.8,
        18.8,
        24.3,
        31.0,
        38.0,
        44.7,
        50.4,
        54.7,
        57.2,
        57.7,
        56.3,
        53.2,
        48.8,
        43.6,
        38.0,
        32.7,
        28.1,
        24.8,
        22.8,
        22.4,
        23.5,
        25.9,
        29.4,
        33.6,
        38.0,
        42.2,
        45.8,
        48.5,
        50.0,
        50.4,
        49.5,
        47.6,
        44.8,
        41.5,
        38.0,
        34.7,
        31.8,
        29.7,
        28.5,
        28.2,
        28.9,
        30.4,
        32.6,
        35.2,
        38.0,
        40.6,
        42.9,
        44.6,
        45.6,
        45.8,
        45.2,
        44.0,
        42.3,
        40.2,
        38.0,
        35.9,
        34.1,
        32.8,
        32.0,
        31.9,
        32.3,
        33.3,
        34.6,
        36.3,
        38.0,
        39.7,
        41.1,
        42.1,
        42.7,
        42.9,
        42.5,
        41.8,
        40.7,
        39.4,
        38.0,
        36.7,
        35.6,
        34.7,
        34.2,
        34.1,
        34.4,
        35.0,
        35.9,
        36.9,
        38.0
    ]
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for (i, h) in Self.heights.enumerated() {
            let point = CGPoint(
                x: rect.minX + rect.width * (12 + 4.4 * CGFloat(i)) / 420,
                y: rect.minY + rect.height * h / 76
            )
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }
}

private struct DampedGraph: View {
    let hover: Bool
    let theme: PurloryTheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var dash: CGFloat = 0
    var body: some View {
        GeometryReader { geo in
            let scale = min(geo.size.width / 420, geo.size.height / 76)
            DampedWaveShape().stroke(hover ? theme.blueC : theme.inkC,
                                     style: StrokeStyle(
                                         lineWidth: 1.65 * scale,
                                         lineCap: .round,
                                         dash: [520 * scale],
                                         dashPhase: dash * scale
                                     ))
                                     .aspectRatio(420.0 / 76, contentMode: .fit)
                                     .frame(maxWidth: .infinity, maxHeight: .infinity)
        }.padding(.horizontal, 12).padding(.vertical, 6)
            .task(id: hover && !reduced) {
                var reset = Transaction()
                reset.disablesAnimations = true
                withTransaction(reset) { dash = hover && !reduced ? 520 : 0 }
                guard hover, !reduced else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                withAnimation(WorkspaceHTMLStyle.animation(1.1)) { dash = 0 }
            }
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
    @Environment(\.accessibilityReduceMotion) private var reduced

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
            .background(hovered ? theme.editorSurfaceC.opacity(0.74) : .clear, in: Capsule())
            .overlay(Capsule().strokeBorder(theme.blueC.opacity(hovered ? 0.20 : 0), lineWidth: 1))
            .inkHover(hovered, duration: 0.14, reduced: reduced)
            .overlay(alignment: .trailing) {
                InkDots(color: theme.blueC).frame(width: 6, height: 6).padding(.trailing, 14)
                    .opacity(hovered ? 0.85 : 0).inkHover(hovered, duration: 0.16, reduced: reduced)
                    .offset(x: hovered || reduced ? 0 : -4).inkHover(hovered, duration: 0.18, reduced: reduced)
            }
            .offset(x: hovered && !reduced ? 2 : 0).inkHover(hovered, duration: 0.16, reduced: reduced)
            .contentShape(Capsule())
        }
        .buttonStyle(WorkspacePillButtonStyle(theme: theme))
        .onHover { hovered = $0 }
    }
}
