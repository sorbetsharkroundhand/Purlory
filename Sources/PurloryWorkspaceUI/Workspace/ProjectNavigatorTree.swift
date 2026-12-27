import AppKit
import PurloryDocumentEngine
import PurloryFoundation
import PurloryInference
import PurloryIntelligence
import SwiftUI

struct ProjectNavigatorView: View {
    @Bindable var session: ProjectSession
    @ObservedObject var editorRequests: ProjectEditorRequests
    let theme: PurloryTheme
    let onClose: () -> Void
    var spatial: SpatialWorkspaceController?
    var completion: CompletionController?
    var onToggleTheme: ((NSWindow?, CGPoint?) -> Void)?
    var onOpenVersions: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onOpenEnvironment: (() -> Void)?
    var onCreateProject: ((WritingMode) -> Void)?
    var onOpenVaultManagement: (() -> Void)?
    @StateObject private var navigator = ProjectNavigatorController()
    @State private var searchText = ""
    @State private var searchResults: [ProjectSearchResult] = []
    @State private var editing: ProjectNavigationNode?
    @State private var editingProject: WritingProjectID?
    @State private var editingEpoch: UInt64 = 0
    @State private var draftTitle = ""
    @State private var hovered: ProjectNavigationNode?
    @State private var hoveredProjectID: WritingProjectID?
    @State private var showingAllProjects = false
    @State private var showingTrash = false
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @AppStorage(PurloryUserDefaultsKeys.navigatorSortMode) private var sortModeRaw = NavigatorSortMode.titleAscending
        .rawValue
    private var sortMode: NavigatorSortMode {
        get { NavigatorSortMode(rawValue: sortModeRaw) ?? .titleAscending }
        nonmutating set { sortModeRaw = newValue.rawValue }
    }

    @State private var searchVisible = false
    @FocusState private var searchFocused: Bool
    @FocusState private var renameFocused: Bool
    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var increaseContrast: Bool {
        colorSchemeContrast == .increased || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }

    private var isActiveNavigator: Bool {
        spatial?.selectedTile == .navigator
    }

    private var organization: ProjectNavigation {
        navigator.organization
    }

    private var trashCount: Int {
        (session.projectPresentation?.trashedDocumentIDs.count ?? 0) + organization.trashBundles.count
    }

    private var activeMode: WritingMode {
        session.projectPresentation?.mode ?? .general
    }

    private var otherProjects: [RecentProjectSummary] {
        guard let currentID = session.projectPresentation?.id else { return session.recentProjects }
        return session.recentProjects.filter { $0.id != currentID }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let spatial {
                toolsSection(spatial: spatial)
                theme.sepC.frame(height: 1)
                    .padding(.leading, 14)
                    .padding(.trailing, 8)
                    .padding(.vertical, 6)
            }
            if searchVisible || spatial == nil { searchField }
            if let error = session.lastErrorMessage {
                Text(error).purloryUIFont(11).foregroundStyle(theme.dangerC)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if isSearching { searchRows }
                    else if let project = session.projectPresentation {
                        projectsSectionHeader
                        activeProjectRow(title: project.title)
                        let rows = organization.rows(in: project, collapsed: navigator.collapsed, sortMode: sortMode)
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                            let nextDepth = index + 1 < rows.count ? rows[index + 1].depth : 0
                            VStack(alignment: .leading, spacing: 0) {
                                switch row.node {
                                case .folder(let id):
                                    if let folder = organization.folders.first(where: { $0.id == id }) { folderRow(
                                        folder,
                                        depth: row.depth
                                    ) }
                                case .document(let id):
                                    if let document = session.documentPresentation(id) {
                                        documentRow(document, depth: row.depth)
                                        if let spatial, spatial.inlineDocumentMenu == id {
                                            WorkspaceDocumentMenu(session: session, requests: editorRequests,
                                                                  model: spatial, document: document, theme: theme,
                                                                  dismiss: { spatial.inlineDocumentMenu = nil }) {
                                                startRename(row.node, title: document.title)
                                            }
                                            .frame(maxWidth: .infinity, alignment: .trailing)
                                            .padding(.vertical, 6)
                                            .padding(.trailing, 8)
                                            .onDisappear {
                                                if spatial.inlineDocumentMenu == id { spatial.inlineDocumentMenu = nil }
                                            }
                                        }
                                    }
                                }
                                if row.depth > 0, nextDepth < row.depth {
                                    let parents = organization.ancestors(of: row.node)
                                    folderBoundaryDivider(
                                        depth: nextDepth,
                                        parent: nextDepth > 0 ? parents[nextDepth - 1] : nil
                                    )
                                }
                            }
                        }
                        ProjectNavigatorDragRegion(node: nil, owner: navigator).frame(height: 28)
                            .overlay(alignment: .top) {
                                if navigator.dropIndicator == .root { theme.blueC.frame(height: 2) }
                            }
                        if !otherProjects.isEmpty {
                            otherProjectsSection
                        }
                    }
                }
                .padding(.leading, spatial == nil ? 6 : 12)
                .padding(.trailing, spatial == nil ? 6 : 6)
                .padding(.vertical, 4)
            }
            .background { ProjectNavigatorDragRegion(node: nil, owner: navigator) }
            footer
        }
        .background(spatial == nil ? theme.cardSurfaceC : .clear)
        .overlay {
            if spatial != nil {
                WorkspaceTileRimOverlay(theme: theme, cornerRadius: PurloryRadius.lg, active: isActiveNavigator)
            }
        }
        .animation(WorkspaceHTMLStyle.animation(0.16), value: isActiveNavigator)
        .accessibilityElement(children: .contain).accessibilityIdentifier("purlory.navigator")
        .accessibilityLabel("문서 탐색기")
        .onAppear(perform: configure)
        .onChange(of: session.projectPresentation?.userData[ProjectNavigation.key]) { _, _ in configure() }
        .onChange(of: session.projectPresentation?.id) { _, _ in cancelRename()
            searchText = ""
            configure()
        }
        .onDisappear { navigator.cancelDrag() }
        .task(id: "\(isSearching ? session.runtimeIdentity?.generation ?? 0 : 0):\(searchText)") {
            guard isSearching, let project = session.activeProject else { searchResults = []
                return
            }
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            let query = searchText, index = session.sourceSearchIndex
            let worker = Task.detached(priority: .userInitiated) { await ProjectSearch.results(
                query: query,
                in: project,
                index: index
            ) }
            let results = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            if !Task.isCancelled { searchResults = results }
        }
        .task(id: editorRequests.searchFocusRequest) {
            guard editorRequests.consumeSearchFocusRequest() else { return }
            showSearch()
        }
        .onChange(of: editorRequests.renameRequest) { _, _ in
            if let document = session.selectedDocumentPresentation { startRename(
                .document(document.id),
                title: document.title
            ) }
        }
        .onChange(of: renameFocused) { _, focused in if !focused { commitRename() } }
        .sheet(isPresented: $showingTrash) { ProjectNavigatorTrashView(
            session: session,
            navigator: navigator,
            theme: theme
        ) }
    }

    private func configure() {
        navigator.configure(session: session, requests: editorRequests, completion: completion)
    }

    private func showSearch() {
        searchVisible = true
        DispatchQueue.main.async { searchFocused = true }
    }

    private var header: some View {
        // Stitch `#binder-sidebar` top row: macOS traffic lights (left) + collapse `<` (right).
        HStack(spacing: 0) {
            WorkspaceWindowDragRegion(identifier: "purlory.navigator.window-drag")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.leading, 64)
            WorkspaceActionButton(
                identifier: "purlory.navigator.close",
                label: "파일 목록 숨기기",
                symbol: "chevron.left",
                theme: theme, symbolSize: 11,
                action: onClose
            )
            .frame(width: 28, height: 28)
        }
        .frame(height: 28)
        .padding(.leading, 14)
        .padding(.trailing, 4)
        .padding(.top, spatial == nil ? 2 : 8)
        .padding(.bottom, 10)
    }

    private var isWritingPrimary: Bool {
        guard let spatial else { return true }
        return !spatial.layout.contains(.search)
            && !spatial.layout.contains(.map)
            && !spatial.layout.contains(.outline)
            && !spatial.layout.contains(.characters)
            && !spatial.layout.contains(.review)
            && !spatial.layout.contains(.margin)
    }

    private func toolsSection(spatial: SpatialWorkspaceController) -> some View {
        VStack(spacing: 2) {
            WorkspaceSidebarToolRow(
                identifier: "purlory.workspace.mode.write",
                title: "집필 원고",
                symbol: "book",
                theme: theme,
                selected: isWritingPrimary
            ) {
                WorkspaceModeSelection.select(.write, session: session) { editorRequests.focusEditor() }
                for tile in [WorkspaceTileID.search, .characters, .review, .margin]
                    where spatial.layout.contains(tile) {
                    _ = spatial.close(tile)
                }
                editorRequests.focusEditor()
            }
            .frame(height: 30)

            WorkspaceSidebarToolRow(
                identifier: "purlory.workspace.sidebar.search",
                title: "검색",
                symbol: "magnifyingglass",
                theme: theme,
                selected: spatial.layout.contains(.search),
                enabled: session.isEditorEditable
            ) {
                spatial.openSearch()
            }
            .frame(height: 30)

            WorkspaceSidebarToolRow(
                identifier: activeMode == .fiction ? "purlory.workspace.mode.map" : "purlory.workspace.mode.outline",
                title: activeMode == .fiction ? "이야기 지도" : "문서 개요",
                symbol: activeMode == .fiction ? "checklist" : "list.bullet.indent",
                theme: theme,
                selected: activeMode == .fiction ? spatial.layout.contains(.map) : spatial.layout.contains(.outline)
            ) {
                let target: WorkspaceMode = activeMode == .fiction
                    ? (spatial.layout.contains(.map) ? .write : .map)
                    : (spatial.layout.contains(.outline) ? .write : .outline)
                WorkspaceModeSelection.select(target, session: session) { editorRequests.focusEditor() }
            }
            .frame(height: 30)

            WorkspaceSidebarToolRow(
                identifier: "purlory.workspace.characters",
                title: "인물·작품 설정",
                symbol: "person.2",
                theme: theme,
                selected: spatial.layout.contains(.characters)
            ) {
                spatial.toggle(.characters)
                editorRequests.focusEditor()
            }
            .frame(height: 30)

            WorkspaceSidebarToolRow(
                identifier: "purlory.workspace.review",
                title: "서사 검토",
                symbol: "eye",
                theme: theme,
                selected: spatial.layout.contains(.review)
            ) {
                spatial.toggle(.review)
                editorRequests.focusEditor()
            }
            .frame(height: 30)

            WorkspaceSidebarToolRow(
                identifier: "purlory.workspace.margin",
                title: "마진 노트",
                symbol: "square.and.pencil",
                theme: theme,
                selected: spatial.layout.contains(.margin)
            ) {
                spatial.toggle(.margin)
                editorRequests.focusEditor()
            }
            .frame(height: 30)

            WorkspaceSidebarToolRow(
                identifier: "purlory.workspace.versions",
                title: "버전 기록",
                symbol: "clock.arrow.circlepath",
                theme: theme,
                selected: false,
                enabled: session.isEditorEditable
                    && session.selectedDocumentPresentation?.kind == .manuscript
                    && editorRequests.nativeEditor?.hasMarkedText() != true
            ) {
                editorRequests.pouch?.dismissTools()
                onOpenVersions?()
            }
            .frame(height: 30)
        }
        .padding(.horizontal, 8)
    }

    private var projectsSectionHeader: some View {
        HStack(spacing: 4) {
            Text("프로젝트")
                .purloryUIFont(11, .medium)
                .foregroundStyle(theme.workspaceMutedC)
            Spacer(minLength: 4)
            WorkspaceActionButton(
                identifier: "purlory.navigator.new-project",
                label: "새 프로젝트 · 보관함 관리",
                symbol: "plus",
                theme: theme,
                symbolSize: 10.5,
                action: projectManagementMenu
            )
            .frame(width: 22, height: 22)
        }
        .padding(.leading, 8)
        .padding(.trailing, 2)
        .padding(.top, 2)
        .padding(.bottom, 4)
    }

    private func activeProjectRow(title: String) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(theme.blueC)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(title)
                .purloryUIFont(13.5, .semibold)
                .foregroundStyle(theme.inkC)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            WorkspaceActionButton(
                identifier: "purlory.navigator.new",
                label: "새 원고·메모·폴더",
                symbol: "doc.badge.plus",
                theme: theme, symbolSize: 11,
                action: creationMenu
            )
            .frame(width: 24, height: 24)
            WorkspaceActionButton(
                identifier: "purlory.navigator.new-folder",
                label: "새 폴더",
                symbol: "folder.badge.plus",
                theme: theme, symbolSize: 11
            ) {
                newFolder(in: nil)
            }
            .frame(width: 24, height: 24)
        }
        .padding(.leading, 8)
        .padding(.trailing, 2)
        .padding(.bottom, 4)
    }

    @ViewBuilder
    private var otherProjectsSection: some View {
        let visibleLimit = 3
        let visibleProjects = showingAllProjects ? otherProjects : Array(otherProjects.prefix(visibleLimit))
        let hiddenCount = max(0, otherProjects.count - visibleLimit)
        VStack(alignment: .leading, spacing: 2) {
            theme.sepC.frame(height: 1)
                .padding(.horizontal, 6)
                .padding(.bottom, 6)

            ForEach(visibleProjects) { recent in
                Button {
                    Task {
                        do {
                            try await session.activateProject(id: recent.id)
                            editorRequests.focusEditor()
                        } catch {
                            session.reportError(error)
                        }
                    }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: recent.mode == .fiction ? "book.closed" : "doc.plaintext")
                            .font(.system(size: 11))
                            .foregroundStyle(theme.workspaceMutedC)
                        Text(recent.title)
                            .purloryUIFont(12.5, .regular)
                            .foregroundStyle(theme.ink2C)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: PurloryRadius.sm, style: .continuous)
                            .fill(hoveredProjectID == recent.id ? theme.hoverC : .clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hoveredProjectID = $0 ? recent.id : nil }
                .accessibilityIdentifier("purlory.navigator.project.\(recent.id.rawValue.uuidString)")
                .accessibilityLabel("프로젝트 열기: \(recent.title)")
            }

            if hiddenCount > 0 {
                Button {
                    showingAllProjects.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: showingAllProjects ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .medium))
                        Text(showingAllProjects ? "프로젝트 접기" : "숨겨진 프로젝트 \(hiddenCount)개")
                            .purloryUIFont(11, .regular)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(theme.workspaceMutedC)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("purlory.navigator.projects.toggle-hidden")
            }
        }
        .padding(.top, 4)
    }

    private func projectManagementMenu() {
        let menu = NSMenu()
        menu.addItem(NavigatorMenuAction.item("새 Fiction 프로젝트…", symbol: "book.closed") {
            onCreateProject?(.fiction)
        })
        menu.addItem(NavigatorMenuAction.item("새 General 프로젝트…", symbol: "doc.plaintext") {
            onCreateProject?(.general)
        })
        if onOpenVaultManagement != nil {
            menu.addItem(.separator())
            menu.addItem(NavigatorMenuAction.item("보관함 · 동기화 관리…", symbol: "folder.badge.gearshape") {
                onOpenVaultManagement?()
            })
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    private var footer: some View {
        // Stitch `#binder-sidebar` footer: exact 5 icons (left: settings, vault/environment, trash; right: sort,
        // theme).
        VStack(spacing: 0) {
            theme.sepC.opacity(0.6).frame(height: 1)
                .padding(.horizontal, 10)
            HStack(spacing: 2) {
                WorkspaceSidebarUtilityButton(
                    identifier: "purlory.workspace.settings",
                    label: "환경설정",
                    symbol: "gearshape",
                    theme: theme,
                    symbolSize: 12.5
                ) {
                    onOpenSettings?()
                }
                .frame(width: 30, height: 30)

                WorkspaceSidebarUtilityButton(
                    identifier: "purlory.workspace.pouch.index.environment",
                    label: "보관함 · 집필 환경",
                    symbol: "folder",
                    theme: theme,
                    symbolSize: 12.5,
                    selected: spatial?.pouchSection != nil,
                    onAnchorView: { spatial?.pouchAnchor = $0 }
                ) {
                    onOpenEnvironment?()
                }
                .frame(width: 30, height: 30)

                WorkspaceSidebarUtilityButton(
                    identifier: "purlory.navigator.trash",
                    label: "휴지통 · \(trashCount)개",
                    symbol: "trash",
                    theme: theme,
                    symbolSize: 12
                ) {
                    showingTrash = true
                }
                .frame(width: 30, height: 30)

                Spacer(minLength: 4)

                WorkspaceSidebarUtilityButton(
                    identifier: "purlory.navigator.sort",
                    label: "정렬: \(sortMode.shortLabel)",
                    symbol: "arrow.up.arrow.down",
                    theme: theme,
                    symbolSize: 12,
                    action: sortMenu
                )
                .frame(width: 30, height: 30)

                WorkspaceSidebarUtilityButton(
                    identifier: "purlory.workspace.theme",
                    label: "화면 테마 전환",
                    symbol: "circle.lefthalf.filled",
                    theme: theme,
                    symbolSize: 12.5,
                    rotatesOnDark: true,
                    pulsesOnClick: true,
                    actionWithOrigin: { window, point in
                        onToggleTheme?(window, point)
                    }
                )
                .frame(width: 30, height: 30)
            }
            .padding(.horizontal, 8)
            .frame(height: 40)
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(theme.workspaceMutedC)
            TextField("프로젝트 검색", text: $searchText).textFieldStyle(.plain).focused($searchFocused)
                .accessibilityIdentifier("purlory.navigator.search")
            Button { searchText = ""
                searchVisible = false
                editorRequests.focusEditor()
            } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.plain).accessibilityLabel("검색 닫기")
        }.purloryUIFont(12).padding(8).background(theme.chipC, in: RoundedRectangle(cornerRadius: 7)).padding(
            .horizontal,
            8
        ).padding(.bottom, 5)
    }

    @ViewBuilder private var searchRows: some View {
        if searchResults.isEmpty { Text("일치하는 문서가 없어요").purloryUIFont(11).foregroundStyle(theme.ink2C).padding(8) }
        ForEach(searchResults) { result in
            Button { editorRequests.jump(to: result, in: session) } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(result.title).purloryUIFont(12, .medium).foregroundStyle(theme.inkC).lineLimit(1)
                    if let snippet = result
                        .snippet { Text(snippet).purloryUIFont(11).foregroundStyle(theme.ink2C).lineLimit(2) }
                    if let folder = organization.documentFolders[result.documentID] {
                        Text(organization.path(folder)).purloryUIFont(9.5).foregroundStyle(theme.workspaceMutedC)
                            .lineLimit(1)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(8).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
    }

    private func folderRow(_ folder: ProjectFolder, depth: Int) -> some View {
        let node = ProjectNavigationNode.folder(folder.id), expanded = !navigator.collapsed.contains(folder.id)
        return HStack(spacing: 6) {
            Image(systemName: "chevron.right").font(.system(size: 8.5, weight: .semibold))
                .rotationEffect(.degrees(expanded ? 90 : 0)).frame(width: 10)
            if editing == node { renameField("폴더 이름") }
            else { Text(folder.name).purloryUIFont(13, .medium).lineLimit(1) }
            if completion?.namingFolderIDs.contains(folder.id) == true {
                ProgressView().controlSize(.mini).scaleEffect(0.65).help("폴더 이름 짓는 중…")
            }
            Spacer(minLength: 3)
            if editing != node {
                Button { navigator.createDocument(.manuscript, in: folder.id) } label: {
                    Image(systemName: "plus").frame(
                        width: 24,
                        height: 24
                    )
                }
                .buttonStyle(.plain).help("폴더에 새 원고").accessibilityLabel("폴더에 새 원고")
                .opacity(hovered == node ? 1 : 0).allowsHitTesting(hovered == node)
            }
        }
        .foregroundStyle(theme.inkC)
        .padding(.leading, CGFloat(depth) * 12 + 6).padding(.trailing, 6).frame(height: 30)
        .background(rowBackground(node, selected: false))
        .overlay { dropDecoration(node) }
        .overlay {
            if editing != node {
                ProjectNavigatorDragRegion(
                    node: node,
                    owner: navigator,
                    onClick: { navigator.toggle(folder.id) },
                    onDoubleClick: { startRename(node, title: folder.name) }
                ).padding(.trailing, 28)
            }
        }
        .onHover { hovered = $0 ? node : nil }
        .onDisappear { completion?.cancelFolderName(for: folder.id) }
        .accessibilityElement(children: .contain).accessibilityIdentifier("purlory.folder.\(folder.id.uuidString)")
        .accessibilityLabel("폴더 \(folder.name)").accessibilityValue(expanded ? "펼침" : "접힘")
        .accessibilityAction { navigator.toggle(folder.id) }
        .accessibilityAction(named: Text("이름 바꾸기")) { startRename(node, title: folder.name) }
        .contextMenu {
            Button("연속 편집으로 열기") { navigator.openFolderInScrivenings(folder.id) }
            Divider()
            Button("새 원고") { navigator.createDocument(.manuscript, in: folder.id) }
            Button("새 메모") { navigator.createDocument(.note, in: folder.id) }
            Button("새 참고자료") { navigator.createDocument(.reference, in: folder.id) }
            Button("새 하위 폴더") { newFolder(in: folder.id) }
            Divider()
            Button("이름 바꾸기") { startRename(node, title: folder.name) }
            moveMenu(node)
            sortOptionsMenu
            Button("휴지통으로 이동", role: .destructive) { navigator.perform(.trash(node)) }
        }
    }

    private var sortOptionsMenu: some View {
        Menu("정렬 기준") {
            ForEach(NavigatorSortMode.allCases) { mode in
                Button {
                    sortMode = mode
                } label: {
                    HStack {
                        Text(mode.label)
                        if sortMode == mode { Image(systemName: "checkmark") }
                    }
                }
            }
        }
    }

    private func documentRow(_ document: WritingDocument, depth: Int) -> some View {
        let node = ProjectNavigationNode.document(document.id), selected = session.selectedDocumentID == document.id
        let open = spatial?.layout.contains(.document(document.id)) == true
        return HStack(spacing: 7) {
            Image(systemName: document.kind.navigatorSymbol).font(.system(size: 11))
                .foregroundStyle(selected ? theme.inkC : theme.ink2C)
            if editing == node { renameField("문서 이름") }
            else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(document.title).purloryUIFont(13, selected ? .semibold : .regular)
                        .foregroundStyle(selected ? theme.selectedRowInkC : theme.ink2C)
                        .lineLimit(1)
                    if hovered == node, let date = organization.createdDates[document.id] {
                        Text(date.formatted(date: .abbreviated, time: .omitted)).purloryUIFont(9)
                            .foregroundStyle(theme.workspaceMutedC).lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 2)
            if editing != node, selected, increaseContrast {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(theme.selectedRowInkC)
                    .accessibilityHidden(true)
            }
            if editing != node, open, !selected, hovered != node {
                Circle()
                    .fill(theme.workspaceMutedC.opacity(0.65))
                    .frame(width: 5, height: 5)
                    .padding(.trailing, 4)
                    .accessibilityHidden(true)
            }
            if editing != node, open, (spatial?.layout.openDocuments.count ?? 0) > 1 {
                WorkspaceActionButton(
                    identifier: "purlory.navigator.tile.\(document.id.rawValue.uuidString)",
                    label: "이 문서 창 닫기",
                    symbol: "xmark",
                    theme: theme
                ) {
                    _ = spatial?.close(.document(document.id))
                    editorRequests.focusEditor()
                }.frame(width: 22, height: 24).opacity(hovered == node ? 1 : 0)
            }
        }.padding(.leading, CGFloat(depth) * 12 + 12).padding(.trailing, 8).frame(height: 34)
            .background(rowBackground(node, selected: selected).padding(.leading, CGFloat(depth) * 12))
            .overlay { dropDecoration(node) }
            .overlay {
                if editing != node {
                    ProjectNavigatorDragRegion(node: node, owner: navigator, onClick: { openDocument(document.id) },
                                               onDoubleClick: { startRename(node, title: document.title) }).padding(
                        .trailing,
                        28
                    )
                }
            }
            .onHover { hovered = $0 ? node : nil }
            .accessibilityElement(children: editing == node ? .contain : .combine)
            .accessibilityIdentifier("purlory.document.\(document.id.rawValue.uuidString)")
            .accessibilityLabel(document.title)
            .accessibilityAction { openDocument(document.id) }
            .accessibilityAction(named: Text("이름 바꾸기")) { startRename(node, title: document.title) }
            .contextMenu {
                Button("열기") { openDocument(document.id) }
                if let spatial {
                    Button("옆에서 열기") { ProjectNavigatorActions.openBeside(document.id, in: session, model: spatial) }
                }
                Button("이름 바꾸기") { startRename(node, title: document.title) }
                Button("작성일 바꾸기…") { ProjectNavigatorActions.changeDate(document.id, navigator: navigator) }
                moveMenu(node)
                sortOptionsMenu
                Menu("문서 종류") {
                    ForEach([WritingDocument.Kind.manuscript, .note, .reference], id: \.rawValue) { kind in
                        Button { navigator.perform(.kind(document.id, kind)) } label: {
                            Label(
                                kind.navigatorTitle,
                                systemImage: kind == document.kind ? "checkmark" : kind.navigatorSymbol
                            )
                        }
                    }
                }
                Divider()
                Button("Markdown으로 내보내기…") { ProjectNavigatorActions.export(document, session: session, epub: false) }
                Button("EPUB으로 내보내기…") { ProjectNavigatorActions.export(document, session: session, epub: true) }
                Divider()
                Button("휴지통으로 이동", role: .destructive) { navigator.perform(.trash(node)) }
            }
    }

    private func folderBoundaryDivider(depth: Int, parent: UUID?) -> some View {
        let destination: ProjectNavigationDrop = parent.map { .inside(.folder($0)) } ?? .root
        return HStack(spacing: 0) {
            (navigator.dropIndicator == destination ? theme.blueC : Color.clear).frame(height: 1)
        }
        .padding(.leading, CGFloat(depth) * 12 + 6)
        .padding(.trailing, 10)
        .padding(.vertical, 1)
        .allowsHitTesting(false)
        .accessibilityIdentifier("purlory.navigator.folder-divider")
        .background(WorkspaceAccessibilityProbe(
            identifier: "purlory.navigator.folder-divider",
            label: "폴더 영역 구분선",
            role: .splitter
        ))
        .background {
            ProjectNavigatorDragRegion(node: nil, owner: navigator, backgroundDrop: destination)
                .frame(height: 9)
        }
    }

    private func rowBackground(_ node: ProjectNavigationNode, selected: Bool) -> some View {
        Capsule(style: .circular)
            .fill(selected || navigator.dropIndicator == .inside(node) ? theme
                .selectedRowBgC : (hovered == node ? theme.hoverC : .clear))
            .animation(WorkspaceHTMLStyle.animation(WorkspaceHTMLStyle.quickDuration), value: selected)
            .animation(WorkspaceHTMLStyle.animation(WorkspaceHTMLStyle.quickDuration), value: hovered == node)
    }

    @ViewBuilder private func dropDecoration(_ node: ProjectNavigationNode) -> some View {
        if navigator
            .dropIndicator == .inside(node) { Capsule(style: .circular).strokeBorder(theme.blueC, lineWidth: 1) }
        if navigator.dropIndicator == .before(node) { VStack { theme.blueC.frame(height: 2)
            Spacer(minLength: 0)
        } }
        if navigator.dropIndicator == .after(node) { VStack { Spacer(minLength: 0)
            theme.blueC.frame(height: 2)
        } }
    }

    private func moveMenu(_ node: ProjectNavigationNode) -> some View {
        Menu("이동") {
            Button("최상위로 이동") { navigator.perform(.drop(node, .root)) }.disabled(organization.parent(of: node) == nil)
            ForEach(organization.folders.filter { !organization.trashedFolders.contains($0.id) }) { folder in
                let excluded: Bool = if case .folder(let id) = node {
                    organization.descendants(of: id).contains(folder.id)
                } else { false }
                Button(organization.path(folder.id)) { navigator.perform(.drop(node, .inside(.folder(folder.id)))) }
                    .disabled(excluded || organization.parent(of: node) == folder.id)
            }
        }
    }

    private func renameField(_ placeholder: String) -> some View {
        TextField(placeholder, text: $draftTitle).textFieldStyle(.plain).purloryUIFont(11.5).focused($renameFocused)
            .accessibilityIdentifier("purlory.navigator.rename").onSubmit(commitRename)
            .onExitCommand(perform: cancelRename)
    }

    private func startRename(_ node: ProjectNavigationNode, title: String) {
        editing = node
        editingProject = session.projectPresentation?.id
        editingEpoch = session.activationEpoch
        draftTitle = title
        DispatchQueue.main.async { renameFocused = true }
    }

    private func commitRename() {
        guard let node = editing, let project = editingProject else { return }
        editing = nil
        guard session.projectPresentation?.id == project, session.activationEpoch == editingEpoch else { return }
        let name = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        switch node {
        case .document(let id): session.renameDocument(.init(projectID: project, documentID: id), to: name)
        case .folder(let id): navigator.perform(.renameFolder(id, name), project: project, epoch: editingEpoch)
        }
    }

    private func cancelRename() {
        editing = nil
        editingProject = nil
        renameFocused = false
    }

    private func openDocument(_ id: WritingDocumentID) {
        if let spatial { spatial.open(id) } else { session.selectDocument(id) }
        editorRequests.focusEditor()
    }

    private func newFolder(in parent: UUID? = nil) {
        if let id = navigator.createFolder(in: parent) { startRename(.folder(id), title: "새 폴더") }
    }

    private func creationMenu() {
        let menu = NSMenu()
        for kind in [WritingDocument.Kind.manuscript, .note, .reference] {
            menu
                .addItem(NavigatorMenuAction
                    .item("새 " + kind.navigatorTitle, symbol: kind.navigatorSymbol) { navigator.createDocument(kind) })
        }
        menu.addItem(.separator())
        menu.addItem(NavigatorMenuAction.item("새 폴더", symbol: "folder.badge.plus") { newFolder() })
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    private func sortMenu() {
        let menu = NSMenu()
        for mode in NavigatorSortMode.allCases {
            let item = NavigatorMenuAction.item(mode.label, symbol: nil) {
                sortMode = mode
            }
            item.state = sortMode == mode ? NSControl.StateValue.on : NSControl.StateValue.off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
}

extension WritingDocument.Kind {
    var navigatorTitle: String {
        switch self { case .manuscript: "원고"
        case .note: "메모"
        case .reference: "참고자료" }
    }

    var navigatorSymbol: String {
        switch self { case .manuscript: "doc.text"
        case .note: "note.text"
        case .reference: "doc.richtext" }
    }
}

final class NavigatorMenuAction: NSObject {
    let action: () -> Void
    init(_ action: @escaping () -> Void) {
        self.action = action
    }

    @objc func invoke() {
        action()
    }

    static func item(_ title: String, symbol: String?, action: @escaping () -> Void) -> NSMenuItem {
        let target = NavigatorMenuAction(action)
        let item = NSMenuItem(title: title, action: #selector(invoke), keyEquivalent: "")
        item.target = target
        item.representedObject = target
        if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        return item
    }
}
