import PurloryFoundation
import PurloryInference
import SwiftUI

/// The shell owns presentation only; document lifetime, storage and indexing belong to the session.
struct WorkspaceShellView<Navigator: View, Editor: View, Context: View, Rail: View>: View {
    @Binding var navigatorWidth: Double
    let presentation: WorkspacePresentationState
    let onNavigatorCollapse: () -> Void
    let railWidth: CGFloat
    let theme: PurloryTheme
    @ViewBuilder var navigator: () -> Navigator
    @ViewBuilder var editor: () -> Editor
    @ViewBuilder var context: () -> Context
    @ViewBuilder var rail: () -> Rail
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.purloryWorkspaceAccessibilityOptions) private var accessibilityOptions
    @State private var navigatorDragProjectedWidth: CGFloat?
    private var reduceMotion: Bool {
        accessibilityOptions.resolvedReduceMotion(system: systemReduceMotion)
    }

    var body: some View {
        GeometryReader { geometry in
            let layout = WorkspaceLayoutPolicy.resolve(availableWidth: geometry.size.width,
                                                       presentation: presentation, railWidth: railWidth,
                                                       projectedNavigatorWidth: navigatorDragProjectedWidth)
            let contextVisible = presentation.contextVisible
            let effectiveDock = layout.toolDock
            let height = max(0, geometry.size.height - 2 * WorkspaceLayoutPolicy.outerInset)
            let railReservation = railWidth > 0 ? railWidth + WorkspaceLayoutPolicy.surfaceGap : 0
            let navigatorLeading = WorkspaceLayoutPolicy.outerInset + railReservation
                + (layout.navigatorPlacement == .overlay && contextVisible && effectiveDock == .left
                    ? WorkspaceLayoutState.toolWidth + WorkspaceLayoutPolicy.toolSeparatorWidth : 0)

            HStack(spacing: 0) {
                if railWidth > 0 {
                    rail().frame(width: railWidth)
                    Color.clear.frame(width: WorkspaceLayoutPolicy.surfaceGap)
                }
                // This allocation changes width; the actual navigator keeps one overlay slot.
                Color.clear.frame(width: layout.navigatorReservation)
                HStack(spacing: 0) {
                    if contextVisible, effectiveDock == .left {
                        context().frame(width: WorkspaceLayoutState.toolWidth)
                            .background(WorkspaceToolSurface(theme: theme, floating: false))
                        Color.clear.frame(width: WorkspaceLayoutPolicy.toolSeparatorWidth)
                    }
                    VStack(spacing: 0) {
                        WorkspaceFrame(theme: theme) {
                            editor().frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        if contextVisible, effectiveDock == .bottom {
                            Color.clear.frame(height: WorkspaceLayoutPolicy.surfaceGap)
                            context().frame(height: min(WorkspaceLayoutState.bottomToolMaxHeight, height * 0.4))
                                .background(WorkspaceToolSurface(theme: theme, floating: false))
                        }
                    }
                    .frame(width: layout.manuscriptWidth, height: height)
                    if contextVisible, effectiveDock == .right {
                        Color.clear.frame(width: WorkspaceLayoutPolicy.toolSeparatorWidth)
                        context().frame(width: WorkspaceLayoutState.toolWidth)
                            .background(WorkspaceToolSurface(theme: theme, floating: false))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(WorkspaceLayoutPolicy.outerInset)
            .overlay(alignment: .topLeading) {
                if presentation.navigatorVisible {
                    navigator()
                        .frame(width: layout.navigatorWidth, height: height)
                        .opacity(navigatorDragOpacity)
                        .background(theme.cardSurfaceC)
                        .offset(x: navigatorLeading, y: WorkspaceLayoutPolicy.outerInset)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
            }
            .overlay(alignment: .topLeading) {
                if presentation.navigatorVisible {
                    SidebarResizeDivider(
                        width: Binding(get: { layout.navigatorWidth }, set: { navigatorWidth = Double($0) }),
                        minWidth: WorkspaceLayoutState.navigatorMinWidth,
                        maxWidth: max(WorkspaceLayoutState.navigatorMinWidth, layout.navigatorMaximumWidth),
                        collapseThreshold: WorkspaceLayoutState.navigatorCollapseThreshold,
                        collapseReleaseThreshold: WorkspaceLayoutState.navigatorCollapseReleaseThreshold,
                        onCollapse: { settleNavigatorDrag(collapse: true) },
                        onDragPreview: { navigatorDragProjectedWidth = $0 },
                        onDragSettled: { settleNavigatorDrag(collapse: false) }, theme: theme
                    )
                    .frame(width: 24, height: height)
                    .offset(x: navigatorLeading + layout.navigatorWidth - 12,
                            y: WorkspaceLayoutPolicy.outerInset)
                }
            }
            .overlay(alignment: .topTrailing) {
                if contextVisible, effectiveDock == .floating {
                    context()
                        .frame(width: WorkspaceLayoutState.toolWidth,
                               height: min(
                                   WorkspaceLayoutState.floatingToolMaxHeight,
                                   max(240, geometry.size.height - 36)
                               ))
                        .background(WorkspaceToolSurface(theme: theme, floating: true))
                        .clipShape(RoundedRectangle(cornerRadius: PurloryRadius.lg, style: .continuous))
                        .shadow(color: .black.opacity(PurloryElevation.floating.opacity),
                                radius: PurloryElevation.floating.radius, y: PurloryElevation.floating.y)
                        .padding(18)
                }
            }
        }
        .background(theme.workspaceSurfaceC)
    }

    private var navigatorDragOpacity: Double {
        guard let projectedWidth = navigatorDragProjectedWidth else { return 1 }
        let collapseRange =
            WorkspaceLayoutState.navigatorMinWidth
                - WorkspaceLayoutState.navigatorCollapseThreshold
        let progress = min(
            1,
            max(
                0,
                (WorkspaceLayoutState.navigatorMinWidth - projectedWidth) / collapseRange
            )
        )
        return 1 - Double(progress) * 0.2
    }

    private func settleNavigatorDrag(collapse: Bool) {
        withAnimation(reduceMotion ? nil : WorkspaceMotion.navigator) {
            navigatorDragProjectedWidth = nil
            if collapse {
                onNavigatorCollapse()
            }
        }
    }
}

struct WorkspaceChromeSurface: View {
    let theme: PurloryTheme

    var body: some View {
        theme.workspaceSurfaceC
    }
}

struct WorkspaceToolSurface: View {
    let theme: PurloryTheme
    let floating: Bool
    var body: some View {
        WorkspacePaperSurface(theme: theme, identifier: "purlory.workspace.tool",
                              surface: floating ? theme.pill.withAlphaComponent(1) : theme.cardSurface,
                              cornerRadius: floating ? PurloryRadius.lg : 0)
    }
}

/// Connects the workspace directly to the sole mutable project owner.
struct WorkspaceSurface: View {
    @Bindable var projectSession: ProjectSession
    @ObservedObject var editorRequests: ProjectEditorRequests
    @Bindable var completion: CompletionController
    let livingMargin: LivingMarginModel
    let indexer: BackgroundIndexer
    var editorBridge: ProjectEditorBridge?
    var positionStore: WritingPositionStore = .shared
    var writingDiagnostics: WritingDiagnosticsRuntime?
    var vaultRuntime: VaultWorkspaceRuntime?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openSettings) private var openSettings
    @StateObject private var palette = PaletteSettings.shared
    @StateObject private var outlineBox = DocumentOutlineHolder()
    private var outline: DocumentOutlineController {
        outlineBox.controller
    }

    @State private var spatial = SpatialWorkspaceController()
    @State private var fallbackVaultRuntime = VaultWorkspaceRuntime()
    @State private var seededSpatialProject: WritingProjectID?
    @State private var assistance: WorkspaceAssistance?
    @State private var entities: WorkspaceEntityController?
    @State private var diagnosticsVisible = false
    @State private var versionsVisible = false
    @State private var remoteBackupVisible = false
    @State private var vaultPanelVisible = false
    @State private var externalConflictVisible = false
    @State private var cloudKitConflictVisible = false
    @State private var writerSection: SidebarSection?

    private var activeVaultRuntime: VaultWorkspaceRuntime {
        vaultRuntime ?? fallbackVaultRuntime
    }

    @AppStorage(PurloryUserDefaultsKeys.appearance) private var appearance = ""
    @AppStorage(PurloryUserDefaultsKeys.sidebarVisible) private var sidebarVisible = true
    @AppStorage(PurloryUserDefaultsKeys.sidebarSection) private var section = SidebarSection.files.rawValue

    var body: some View {
        let theme = palette.theme(for: colorScheme)
        let focusActive = spatial.focusDimming && spatial.layout.isSingleManuscript
        // The main NSWindow itself is the real opaque frame body (no outer black box or transparent film).
        // The 52pt obsidian capsule rail floats 16pt to the left in its own non-activating child NSPanel.
        VStack(spacing: 0) {
            VaultConflictBannerView(
                runtime: activeVaultRuntime,
                session: projectSession,
                theme: theme,
                openExternalConflicts: { externalConflictVisible = true },
                openCloudKitConflicts: { cloudKitConflictVisible = true }
            )
            spatialWorkspace(theme: theme)
        }
        .padding(10)
        .background(theme.frameSurfaceC)
        .overlay(alignment: .topLeading) {
            WorkspacePouchTrigger(model: spatial, theme: theme)
                .frame(width: 28, height: 28)
                .padding(.leading, 18)
                .padding(.top, 12)
                .allowsHitTesting(false)
                .opacity(0.001)
        }
        // Keep native top-edge drag hit-testing above the passive frame/header strip
        // while avoiding the sidebar collapse chevron and trailing header action buttons.
        .overlay(alignment: .topLeading) {
            let navWidth = spatial.layout.columns
                .first(where: { $0.slots.contains { $0.tile == .navigator } })?.width ?? 0
            let leadingClearance = navWidth > 0 ? CGFloat(navWidth) + 22 : 84
            WorkspaceSpatialChrome(session: projectSession, model: spatial, theme: theme)
                .frame(height: 30)
                .padding(.leading, leadingClearance)
                .padding(.trailing, 250)
        }
        .background {
            WorkspaceDockedBackdrop(
                theme: theme,
                surface: theme.frameSurface,
                topSurface: nil,
                bottomSurface: nil,
                trafficLightLeadingInset: 20
            )
        }
        .background {
            WorkspaceCapsuleRailHost(
                visible: !focusActive,
                session: projectSession,
                spatial: spatial,
                requests: editorRequests,
                theme: theme,
                onToggleTheme: { appearance = colorScheme == .dark ? "light" : "dark" },
                onOpenVersions: { versionsVisible = true },
                onOpenSettings: { openSettings() },
                onOpenEnvironment: {
                    if spatial.pouchSection == .overview { editorRequests.pouch?.dismissTools() }
                    else { editorRequests.pouch?.showTools(.overview) }
                },
                onCompatibilityTrigger: {
                    editorRequests.pouch?.toggleTools()
                }
            )
            .frame(width: 0, height: 0)
        }
        .overlay(alignment: .bottom) {
            if let toast = spatial.toast {
                HStack(spacing: 8) {
                    Circle().fill(theme.ink2C).frame(width: 6, height: 6)
                    Text(toast).purloryUIFont(11, .medium)
                }.foregroundStyle(theme.inkC).padding(.horizontal, 14).padding(.vertical, 6)
                    .background(theme.pillC, in: Capsule()).overlay(Capsule().strokeBorder(theme.pillBorderC))
                    .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
                    .padding(.bottom, 32).allowsHitTesting(false)
                    .transition(.opacity.combined(with: .offset(y: 4)))
                    .accessibilityIdentifier("purlory.workspace.toast")
            }
        }
        .animation(WorkspaceHTMLStyle.animation(0.22), value: spatial.toast)
        .tint(theme.blueC)
        .focusedValue(\.hasPurloryEditor, projectSession.isEditorEditable)
        .ignoresSafeArea(.container, edges: .top)
        .background(pouchBridge(theme: theme).frame(width: 0, height: 0))
        .background(
            WorkspaceOutlineObservation(session: projectSession, outline: outline) { identity in
                updateOutlinePosition(identity: identity)
            }
            .frame(width: 0, height: 0)
        )
        .onAppear {
            configureSpatial()
            activeVaultRuntime.reconcileActiveProject(session: projectSession)
            let outlineController = outline
            completion.observeForegroundCompletion(owner: outlineController) { [weak outlineController] busy in
                outlineController?.setForegroundBusy(busy)
            }
        }
        .onDisappear { outline.stop() }
        .onChange(of: spatial.pouchSection) { _, destination in
            if destination == .ai { showAssistance(.coauthor, theme: theme) }
            if destination == .object {
                writerSection = spatial
                    .selectedTile == .characters ? .bible : (spatial.selectedTile == .narrative ? .narrative : .context)
                editorRequests.pouch?.dismissTools()
            }
        }
        .sheet(isPresented: Binding(get: { writerSection != nil }, set: { if !$0 { writerSection = nil } })) {
            if let writerSection {
                VStack(spacing: 0) {
                    HStack {
                        Text(writerSection == .bible ? "인물·작품 정보" :
                            (writerSection == .narrative ? "작가 수정과 기록" : "AI 문맥"))
                            .purloryUIFont(13, .semibold)
                        Spacer()
                        Button("닫기") { self.writerSection = nil }.keyboardShortcut(.cancelAction)
                    }.padding(16)
                    ProjectWriterToolsView(
                        session: projectSession,
                        completion: completion,
                        editorRequests: editorRequests,
                        section: writerSection,
                        theme: theme,
                        spatial: spatial,
                        indexer: indexer
                    )
                }.frame(width: 460, height: 540).background(theme.editorSurfaceC)
            }
        }
        .sheet(isPresented: $versionsVisible, onDismiss: { editorRequests.focusEditor() }) {
            ManuscriptVersionsView(
                session: projectSession,
                requests: editorRequests,
                theme: theme,
                close: { versionsVisible = false },
                remoteBackup: activeVaultRuntime.remoteBackup,
                openRemoteBackup: {
                    versionsVisible = false
                    remoteBackupVisible = true
                }
            )
        }
        .sheet(isPresented: $remoteBackupVisible, onDismiss: { editorRequests.focusEditor() }) {
            RemoteBackupSheet(
                session: projectSession,
                requests: editorRequests,
                controller: activeVaultRuntime.remoteBackup,
                theme: theme,
                close: { remoteBackupVisible = false },
                onToast: { spatial.showToast($0) }
            )
        }
        .sheet(isPresented: $vaultPanelVisible, onDismiss: { editorRequests.focusEditor() }) {
            VaultManagementSheet(
                session: projectSession,
                runtime: activeVaultRuntime,
                theme: theme,
                close: { vaultPanelVisible = false },
                openRemoteBackup: { remoteBackupVisible = true },
                openExternalConflicts: { externalConflictVisible = true },
                openCloudKitConflicts: { cloudKitConflictVisible = true },
                onToast: { spatial.showToast($0) }
            )
        }
        .sheet(isPresented: $externalConflictVisible, onDismiss: { editorRequests.focusEditor() }) {
            VaultExternalConflictSheet(
                runtime: activeVaultRuntime,
                session: projectSession,
                theme: theme,
                close: { externalConflictVisible = false }
            )
        }
        .sheet(isPresented: $cloudKitConflictVisible, onDismiss: { editorRequests.focusEditor() }) {
            if let coordinator = activeVaultRuntime.syncCoordinator {
                VaultCloudKitConflictSheet(
                    coordinator: coordinator,
                    theme: theme,
                    close: { cloudKitConflictVisible = false },
                    onResolve: { conflict, resolution in
                        try await activeVaultRuntime.resolveCloudKitConflict(
                            conflict.id,
                            resolution: resolution,
                            session: projectSession
                        )
                    },
                    onInspectRebaseline: { id in
                        try await activeVaultRuntime.inspectCloudKitConflictForRebaseline(id: id)
                    },
                    onConfirmRebaseline: { id, hash, resolution in
                        try await activeVaultRuntime.confirmCloudKitRebaselineAndResolve(
                            id: id,
                            confirmedDiskHash: hash,
                            resolution: resolution,
                            session: projectSession
                        )
                    }
                )
            }
        }
        .onChange(of: projectSession.selectedDocumentID) { _, _ in configureSpatial() }
        .onChange(of: projectSession.projectPresentation?.id) { _, _ in
            configureSpatial()
            activeVaultRuntime.reconcileActiveProject(session: projectSession)
        }
        .onChange(of: projectSession.projectPresentation?.trashedDocumentIDs) { _, _ in configureSpatial() }
        .onChange(of: section) { _, value in
            let tile: WorkspaceTileID? = switch value {
            case SidebarSection.bible.rawValue: .characters
            case SidebarSection.narrative.rawValue: .narrative
            case SidebarSection.context.rawValue: .context
            case SidebarSection.margin.rawValue: .margin
            default: nil
            }
            if let tile, !spatial.layout.contains(tile) { spatial.toggle(tile) }
        }
        .onChange(of: sidebarVisible) { _, value in
            if spatial.layout.contains(.navigator) != value { spatial.toggle(.navigator) }
        }
        .onChange(of: projectSession.workspaceMode) { _, mode in
            if mode == .write {
                if spatial.layout.contains(.map) { _ = spatial.close(.map) }
                if spatial.layout.contains(.outline) { _ = spatial.close(.outline) }
            }
            if mode == .map, !spatial.layout.contains(.map) { spatial.toggle(.map) }
            if mode == .outline, !spatial.layout.contains(.outline) { spatial.toggle(.outline) }
        }
        .onReceive(NotificationCenter.default
            .publisher(for: NSTextView.didChangeSelectionNotification)) { notification in
                guard let editor = notification.object as? BlockTextView,
                      editor === editorRequests.nativeEditor else { return }
                updateOutlinePosition(identity: projectSession.runtimeIdentity)
        }
        .onChange(of: section) { _, _ in
            if outlineVisible || mapVisible { projectSession.selectWorkspaceMode(.write) }
        }
    }

    private func configureSpatial() {
        guard let project = projectSession.projectPresentation else { return }
        spatial.configure(project: project, selected: projectSession.selectedDocumentID,
                          defaults: projectSession.presentationPreferences)
        editorRequests.spatialWorkspace = spatial
        writingDiagnostics?.configurePresentation(spatial: spatial, settings: completion.settings)
        if assistance == nil { assistance = completion.makeWorkspaceAssistance(
            session: projectSession,
            requests: editorRequests,
            margin: livingMargin
        ) }
        if entities == nil { entities = WorkspaceEntityController(session: projectSession, requests: editorRequests) }
        editorRequests.workspaceHover = { [weak entities] editor, key, offset in entities?.hover(
            editor: editor,
            key: key,
            nativeOffset: offset
        ) }
        editorRequests.workspaceHoverEnd = { [weak entities] in
            if NSEvent.modifierFlags.contains(.option) { entities?.scheduleHide() }
            else { entities?.hide() }
        }
        editorRequests.workspacePolish = { [weak assistance] editor in
            guard let assistance else { return }
            Task { await assistance.runInline(.polish, editor: editor) }
        }
        for (key, editor) in editorRequests.registeredEditors {
            editorRequests.installSpatialInteraction(editor, key: key, session: projectSession)
        }
        spatial.onActivate = { [weak projectSession, weak editorRequests] id in
            projectSession?.selectDocument(id)
            editorRequests?.focusEditor()
        }
        spatial.onClose = { [weak projectSession] tile in
            if tile == .map || tile == .outline { projectSession?.selectWorkspaceMode(.write) }
        }
        spatial.onTileReorder = { [weak projectSession] layout in
            guard let project = projectSession?.activeProject else { return }
            projectSession?.reorderDocuments(
                layout.reorderedDocuments(project.documents.map(\.id)),
                projectID: project.id
            )
        }
        spatial.onCommit = { [weak projectSession] layout in
            if let selected = projectSession?.selectedDocumentID, !layout.openDocuments.contains(selected),
               let next = layout.openDocuments.first { projectSession?.selectDocument(next) }
        }
        spatial.onNavigationOrder = { [weak projectSession] order in
            guard let project = projectSession?.activeProject else { return }
            var next = order.makeIterator()
            let ids = project.documents.map { document in
                project.trashedDocumentIDs.contains(document.id) ? document.id : (next.next() ?? document.id)
            }
            projectSession?.reorderDocuments(ids, projectID: project.id)
        }
        let stored: WorkspaceTileID? = switch section {
        case SidebarSection.bible.rawValue: .characters
        case SidebarSection.narrative.rawValue: .narrative
        case SidebarSection.context.rawValue: .context
        default: nil
        }
        if seededSpatialProject != project.id {
            seededSpatialProject = project.id
            if !spatial.restoredPreference, let stored, !spatial.layout.contains(stored) { spatial.toggle(stored) }
        }
    }

    private func spatialWorkspace(theme: PurloryTheme) -> some View {
        SpatialWorkspaceCanvas(model: spatial, theme: theme) { tile in
            switch tile {
            case .document(let id):
                AnyView(SpatialDocumentTile(session: projectSession, requests: editorRequests,
                                            completion: completion, model: spatial, documentID: id, theme: theme,
                                            editorBridge: editorBridge, positionStore: positionStore))
            case .scrivenings:
                AnyView(SpatialScriveningsTile(session: projectSession, requests: editorRequests,
                                               completion: completion, model: spatial, theme: theme,
                                               vaultStore: activeVaultRuntime.activeVaultStore))
            case .navigator:
                AnyView(SpatialNavigatorPane(session: projectSession, requests: editorRequests, model: spatial,
                                             completion: completion, theme: theme,
                                             onClose: { spatial.toggle(.navigator)
                                                 sidebarVisible = false
                                                 editorRequests.focusEditor()
                                             }))
            default:
                AnyView(spatialTool(tile, theme: theme))
            }
        }
    }

    private func pouchBridge(theme: PurloryTheme) -> some View {
        WorkspacePouchBridge(model: spatial, requests: editorRequests, defaults: projectSession.presentationPreferences,
                             theme: theme, tools: AnyView(WorkspacePouchTools(
                                 session: projectSession,
                                 requests: editorRequests,
                                 model: spatial,
                                 completion: completion,
                                 settings: completion.settings,
                                 theme: theme,
                                 openCoauthor: { showAssistance(.coauthor, theme: theme) },
                                 openSettings: { editorRequests.pouch?.dismissTools()
                                     openSettings()
                                 },
                                 openVersions: { editorRequests.pouch?.dismissTools()
                                     versionsVisible = true
                                 }
                             )
                             .defaultAppStorage(projectSession.presentationPreferences)), targetTitle: "집필 도구",
                             actions: [
                                 pouchTool(
                                     .navigator,
                                     id: "purlory.workspace.navigator-toggle",
                                     label: "문서 목록",
                                     symbol: "folder"
                                 ),
                                 pouchTool(
                                     .characters,
                                     id: "purlory.workspace.characters",
                                     label: "인물·작품 정보",
                                     symbol: "person.2"
                                 ),
                                 pouchTool(
                                     .narrative,
                                     id: "purlory.workspace.narrative",
                                     label: "서사 흐름",
                                     symbol: "point.topleft.down.curvedto.point.bottomright.up"
                                 ),
                                 pouchTool(
                                     .margin,
                                     id: "purlory.workspace.margin",
                                     label: "마진 노트",
                                     symbol: "sparkles"
                                 ),
                                 WorkspacePouchAction(
                                     id: "purlory.source-search.show",
                                     label: "검색 · 문서, 원문, 도구 찾기",
                                     symbol: "magnifyingglass",
                                     selected: { spatial.layout.contains(.search) },
                                     enabled: { projectSession.isEditorEditable }
                                 ) {
                                     spatial.openSearch()
                                 },
                                 WorkspacePouchAction(
                                     id: "purlory.workspace.object-settings",
                                     label: "집필 도구 열기",
                                     symbol: "slider.horizontal.3",
                                     selected: { spatial.pouchSection != nil }
                                 ) {
                                     spatial.openPouchTools()
                                 }
                             ], indexActions: [
                                 WorkspacePouchAction(
                                     id: "purlory.workspace.pouch.index.note",
                                     label: "빠른 메모",
                                     symbol: "square.and.pencil",
                                     selected: { spatial.pouchSection == .note },
                                     enabled: { projectSession.isEditorEditable }
                                 ) {
                                     editorRequests.pouch?.showTools(.note)
                                 },
                                 pouchTool(
                                     .navigator,
                                     id: "purlory.workspace.pouch.index.documents",
                                     label: "문서 목록",
                                     symbol: "folder"
                                 ),
                                 pouchTool(
                                     .characters,
                                     id: "purlory.workspace.pouch.index.characters",
                                     label: "인물·작품",
                                     symbol: "person.2"
                                 ),
                                 WorkspacePouchAction(
                                     id: "purlory.workspace.pouch.index.search",
                                     label: "원문 검색",
                                     symbol: "magnifyingglass",
                                     selected: { spatial.layout.contains(.search) },
                                     enabled: { projectSession.isEditorEditable }
                                 ) {
                                     editorRequests.pouch?.dismissTools()
                                     spatial.openSearch()
                                 },
                                 WorkspacePouchAction(
                                     id: "purlory.workspace.pouch.index.history",
                                     label: "원고 기록 · 저장과 비교",
                                     symbol: "clock.arrow.circlepath",
                                     enabled: {
                                         projectSession.isEditorEditable && projectSession.selectedDocumentPresentation?
                                             .kind == .manuscript
                                             && editorRequests.nativeEditor?.hasMarkedText() != true
                                     }
                                 ) {
                                     editorRequests.pouch?.dismissTools()
                                     versionsVisible = true
                                 },
                                 WorkspacePouchAction(
                                     id: "purlory.workspace.pouch.index.environment",
                                     label: "집필 환경",
                                     symbol: "slider.horizontal.3",
                                     showsLeadingSeparator: true,
                                     selected: { spatial.pouchSection != nil && spatial.pouchSection != .note }
                                 ) {
                                     editorRequests.pouch?.showTools(.overview)
                                 }
                             ], extraActions: [
                                 WorkspacePouchAction(
                                     id: "purlory.workspace.pouch.collapse",
                                     label: "창을 주머니로 접기",
                                     symbol: "arrow.down.right.and.arrow.up.left"
                                 ) {
                                     editorRequests.pouch?.collapse()
                                 },
                                 WorkspacePouchAction(
                                     id: "purlory.workspace.new-document",
                                     label: "새 원고",
                                     symbol: "plus"
                                 ) {
                                     ProjectCommandActions(session: projectSession).newDocument(.manuscript)
                                     editorRequests.focusEditor()
                                 },
                                 WorkspacePouchAction(
                                     id: "purlory.workspace.pouch.coauthor",
                                     label: "공동 집필",
                                     symbol: "sparkles"
                                 ) {
                                     showAssistance(.coauthor, theme: theme)
                                 },
                                 WorkspacePouchAction(
                                     id: "purlory.workspace.pouch.open-all",
                                     label: "문서 나란히 펼치기",
                                     symbol: "rectangle.split.3x1"
                                 ) {
                                     spatial.openAll()
                                     editorRequests.focusEditor()
                                 },
                                 WorkspacePouchAction(
                                     id: "purlory.workspace.scrivenings",
                                     label: spatial.scriveningsScope != nil ? "단일 문서로 돌아가기" : "연속 편집 (Scrivenings)",
                                     symbol: "doc.on.doc",
                                     selected: { spatial.scriveningsScope != nil }
                                 ) {
                                     if spatial.scriveningsScope != nil {
                                         spatial.closeScrivenings(activating: projectSession.selectedDocumentID)
                                     } else {
                                         let title = projectSession.projectPresentation?.title ?? "연속 편집"
                                         spatial.openScrivenings(ScriveningsScope(kind: .allManuscripts, title: title))
                                     }
                                     editorRequests.focusEditor()
                                 },
                                 WorkspacePouchAction(
                                     id: "purlory.workspace.theme",
                                     label: "테마 전환",
                                     symbol: "circle.lefthalf.filled"
                                 ) {
                                     appearance = colorScheme == .dark ? "light" : "dark"
                                 },
                                 WorkspacePouchAction(
                                     id: "purlory.workspace.more.characters",
                                     label: "인물과 작품 정보",
                                     symbol: "person.2"
                                 ) {
                                     if !spatial.layout.contains(.characters) { spatial.toggle(.characters) }
                                     spatial.selectTile(.characters)
                                     spatial.pouchSection = .object
                                 },
                                 WorkspacePouchAction(
                                     id: "purlory.workspace.more.narrative",
                                     label: "작가 수정과 기록",
                                     symbol: "text.book.closed"
                                 ) {
                                     if !spatial.layout.contains(.narrative) { spatial.toggle(.narrative) }
                                     spatial.selectTile(.narrative)
                                     spatial.pouchSection = .object
                                 },
                                 pouchTool(
                                     .review,
                                     id: "purlory.workspace.review",
                                     label: "연속성·설정 검토",
                                     symbol: "checkmark.seal"
                                 ),
                                 WorkspacePouchAction(
                                     id: "purlory.workspace.quick-command",
                                     label: "빠른 명령 팔레트",
                                     symbol: "command"
                                 ) {
                                     _ = WorkspaceQuickCommandPanel.present(
                                         session: projectSession,
                                         requests: editorRequests,
                                         theme: theme,
                                         toggleTheme: {
                                             appearance = colorScheme == .dark ? "light" : "dark"
                                         }
                                     )
                                 },
                                 WorkspacePouchAction(
                                     id: "purlory.workspace.autocomplete",
                                     label: completion.settings.autocompleteEnabled ? "자동완성 켜짐" : "자동완성 꺼짐",
                                     symbol: "sparkles",
                                     selected: { completion.settings.autocompleteEnabled },
                                     enabled: { !completion.isManagingModel }
                                 ) {
                                     completion.setAutocompleteEnabled(!completion.settings.autocompleteEnabled)
                                 },
                                 WorkspacePouchAction(
                                     id: "purlory.workspace.diagnostics",
                                     label: "문장 진단 상태",
                                     symbol: "text.magnifyingglass"
                                 ) { diagnosticsVisible = true },
                                 WorkspacePouchAction(
                                     id: "purlory.workspace.remote-backup",
                                     label: "원격 백업 (GitHub)",
                                     symbol: "icloud.and.arrow.up",
                                     enabled: { projectSession.isEditorEditable }
                                 ) {
                                     editorRequests.pouch?.dismissTools()
                                     remoteBackupVisible = true
                                 },
                                 WorkspacePouchAction(
                                     id: "purlory.workspace.vault-v2",
                                     label: "평문 보관함 (Vault v2) · 동기화",
                                     symbol: "folder.badge.gearshape",
                                     enabled: { !projectSession.isTransitioning }
                                 ) {
                                     editorRequests.pouch?.dismissTools()
                                     vaultPanelVisible = true
                                 },
                                 WorkspacePouchAction(
                                     id: "purlory.workspace.settings",
                                     label: "설정",
                                     symbol: "gearshape"
                                 ) { openSettings() },
                                 pouchTool(
                                     .context,
                                     id: "purlory.workspace.context",
                                     label: "제안에 쓰인 내용",
                                     symbol: "text.alignleft"
                                 ),
                                 WorkspacePouchAction(
                                     id: "purlory.workspace.source-search",
                                     label: "원문 검색",
                                     symbol: "doc.text.magnifyingglass"
                                 ) {
                                     spatial.openSearch()
                                 },
                                 WorkspacePouchAction(
                                     id: "purlory.workspace.source-inspection",
                                     label: "원문 확인·질문",
                                     symbol: "text.bubble"
                                 ) {
                                     SourceSearchPanel.present(session: projectSession, requests: editorRequests)
                                 }
                             ] + WorkspaceModePresentation.options(for: activeWritingMode).map { option in
                                 WorkspacePouchAction(
                                     id: "purlory.workspace.mode.\(option.mode.rawValue)",
                                     label: option.label,
                                     symbol: option.mode == .write ? "pencil" : "map",
                                     selected: { projectSession.workspaceMode == option.mode }
                                 ) {
                                     WorkspaceModeSelection
                                         .select(option.mode, session: projectSession) { editorRequests.focusEditor() }
                                 }
                             }, showsEdgeIndex: false)
            .sheet(isPresented: $diagnosticsVisible) {
                VStack(alignment: .leading, spacing: 16) {
                    HStack { Text("문장 진단 상태").purloryUIFont(12, .semibold)
                        Spacer()
                        Button("닫기") { diagnosticsVisible = false }.keyboardShortcut(.cancelAction)
                    }
                    if let writingDiagnostics { WritingDiagnosticsStatusView(runtime: writingDiagnostics) }
                }.padding(20).frame(width: 420).background(theme.editorSurfaceC)
            }
    }

    private func pouchTool(_ tile: WorkspaceTileID, id: String, label: String, symbol: String) -> WorkspacePouchAction {
        WorkspacePouchAction(
            id: id,
            label: tile == .navigator ? (spatial.layout.contains(.navigator) ? "파일 목록 숨기기" : "파일 목록 보이기") : label,
            symbol: symbol,
            selected: { spatial.layout.contains(tile) }
        ) {
            spatial.toggle(tile)
            if tile == .navigator { sidebarVisible = spatial.layout.contains(.navigator) }
            editorRequests.focusEditor()
        }
    }

    private func spatialTool(_ tile: WorkspaceTileID, theme: PurloryTheme) -> some View {
        SpatialToolTile(spatial: spatial, tile: tile, title: spatialToolTitle(tile), theme: theme) { isActiveTool in
            switch tile {
            case .search:
                WorkspaceSearchPane(session: projectSession, requests: editorRequests, spatial: spatial, theme: theme) {
                    appearance = colorScheme == .dark ? "light" : "dark"
                }
            case .margin:
                livingMarginPanel(theme: theme, active: isActiveTool)
            case .characters:
                WorkspaceCharacterCards(
                    session: projectSession,
                    requests: editorRequests,
                    completion: completion,
                    model: spatial,
                    indexer: indexer,
                    theme: theme
                )
            case .map:
                StoryMapWorkspacePanel(session: projectSession, indexer: indexer, completion: completion,
                                       requests: editorRequests, theme: theme)
            case .outline:
                DocumentOutlineView(
                    controller: outline,
                    requests: editorRequests,
                    session: projectSession,
                    theme: theme
                )
            case .narrative:
                WorkspaceNarrativeCards(
                    session: projectSession,
                    requests: editorRequests,
                    indexer: indexer,
                    completion: completion,
                    model: spatial,
                    theme: theme
                )
            case .review:
                WorkspaceReviewPane(session: projectSession, requests: editorRequests, indexer: indexer, theme: theme)
            default:
                ProjectWriterToolsView(session: projectSession, completion: completion, editorRequests: editorRequests,
                                       section: tile == .characters ? .bible :
                                           (tile == .narrative ? .narrative : .context), theme: theme, spatial: spatial,
                                       indexer: indexer)
            }
        }
    }

    private func spatialToolTitle(_ tile: WorkspaceTileID) -> String {
        switch tile {
        case .characters: "인물"
        case .narrative: "서사 흐름"
        case .margin: "마진 노트"
        case .map: "이야기 지도"
        case .outline: "문서 개요"
        case .review: "검토"
        case .search: "검색"
        default: "참고 기록"
        }
    }

    private func showAssistance(_ mode: WorkspaceAssistance.Mode, theme: PurloryTheme) {
        guard let assistance else { return }
        if mode == .coauthor {
            editorRequests.pouch?.dismissTools()
            WorkspaceAssistancePanel.present(.coauthor, model: assistance, requests: editorRequests, theme: theme)
        } else if let editor = editorRequests.nativeEditor {
            Task { await assistance.runInline(mode, editor: editor) }
        }
    }

    private var outlineVisible: Bool {
        activeWritingMode == .general && projectSession.workspaceMode == .outline
    }

    private var mapVisible: Bool {
        activeWritingMode == .fiction && projectSession.workspaceMode == .map
    }

    private func updateOutlinePosition(identity: ProjectRuntimeIdentity?) {
        guard let identity, outline.prepared?.identity == identity else {
            if outline.currentHeadingID != nil {
                outline.notePosition(nil, identity: identity)
            }
            return
        }
        let offset = editorRequests.nativeEditor?.outlineSourcePosition(identity: identity)
        outline.notePosition(offset, identity: identity)
    }

    private func livingMarginPanel(theme: PurloryTheme, active: Bool = false) -> some View {
        VStack(spacing: 0) {
            if let writingDiagnostics {
                WritingDiagnosticsStatusView(runtime: writingDiagnostics)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                Divider()
            }
            LivingMarginView(model: livingMargin, mode: activeWritingMode, theme: theme,
                             onJumpToEvidence: navigateMarginEvidence,
                             onAction: writingQualityAction, supportsAction: { $0.kind == .writingQuality },
                             spatial: spatial)
            if let error = editorRequests.sourceNavigationError {
                Text(error).purloryUIFont(11).foregroundStyle(theme.workspaceMutedC).padding(12)
            }
            if editorRequests.sourceReturnPoint?.key.projectID == projectSession.projectPresentation?.id {
                Button("집필 위치로 돌아가기") { editorRequests.returnToWriting(in: projectSession) }
                    .purloryUIFont(11).padding(12)
                    .accessibilityIdentifier("purlory.living-margin.return")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WorkspacePaperSurface(theme: theme, identifier: "purlory.living-margin",
                                          surface: active ? theme.activeToolSurface : theme.inactiveToolSurface,
                                          cornerRadius: PurloryRadius.paper))
    }

    private func navigateMarginEvidence(_ insight: MarginInsight, _ anchor: EvidenceAnchor) {
        if insight.kind == .writingQuality {
            guard let writingDiagnostics else {
                editorRequests.sourceNavigationError = "원문 위치를 확인할 수 없어요. 새 제안을 확인해 주세요."
                return
            }
            _ = writingDiagnostics.navigateMarginEvidence(
                insightID: insight.id,
                evidence: anchor,
                requests: editorRequests
            )
        } else {
            guard let project = projectSession.projectPresentation, let reference = OriginalSourceReference.exact(
                anchor,
                in: project
            ) else { return }
            let inspection = ProjectSourceInspection(session: projectSession)
            if let token = inspection.capture() { editorRequests.jump(
                to: reference,
                inspection: inspection,
                token: token,
                in: projectSession
            ) }
        }
    }

    private var writingQualityAction: ((MarginInsight, MarginAction) -> Void)? {
        guard let writingDiagnostics else { return nil }
        return { insight, action in
            guard insight.kind == .writingQuality else { return }
            do { try writingDiagnostics.performMarginAction(insightID: insight.id, action: action) }
            catch {} // The runtime publishes a safe, localized action status.
        }
    }

    private var activeWritingMode: WritingMode {
        projectSession.projectPresentation?.mode ?? .general
    }
}

/// Observes `SpatialWorkspaceController.selectedTile` inside each tool tile host so active luminance updates
/// independently of layout changes.
private struct SpatialToolTile<Content: View>: View {
    @Bindable var spatial: SpatialWorkspaceController
    let tile: WorkspaceTileID
    let title: String
    let theme: PurloryTheme
    @ViewBuilder let content: (_ isActiveTool: Bool) -> Content

    var body: some View {
        let isActiveTool = spatial.selectedTile == tile
        VStack(spacing: 0) {
            SpatialTileHeader(tile: tile, title: title, theme: theme, active: isActiveTool, actions: [])
                .frame(height: SpatialTileHeaderView.height)
            content(isActiveTool)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(
            WorkspacePaperSurface(
                theme: theme,
                identifier: "purlory.tool-surface.\(tile.id)",
                surface: isActiveTool ? theme.activeToolSurface : theme.inactiveToolSurface,
                cornerRadius: PurloryRadius.paper
            )
        )
        .shadow(color: .black.opacity(theme.isDark ? 0.24 : 0.05), radius: 10, y: 2)
        .animation(WorkspaceHTMLStyle.animation(0.16), value: isActiveTool)
    }
}

private struct ProjectToolUnavailableView: View {
    let theme: PurloryTheme

    var body: some View {
        VStack(alignment: .leading) {
            Text("이 프로젝트 도구는 아직 사용할 수 없어요.")
                .purloryUIFont(11)
                .foregroundStyle(theme.workspaceMutedC)
                .padding(14)
            Spacer(minLength: 0)
        }
    }
}

struct WorkspaceToolDescriptor: Equatable {
    let title: String
    let subtitle: String
    let systemImage: String
}

enum WorkspaceToolPresentation {
    static func isVisible(_ rawSection: String) -> Bool {
        switch SidebarSection(rawValue: rawSection) {
        case .bible, .narrative, .context: true
        case .files, .margin, .none: false
        }
    }

    static func descriptor(for rawSection: String) -> WorkspaceToolDescriptor {
        switch SidebarSection(rawValue: rawSection) {
        case .margin:
            WorkspaceToolDescriptor(
                title: "리빙 마진",
                subtitle: "원고 옆에서 확인할 제안",
                systemImage: "sparkles"
            )
        case .bible:
            WorkspaceToolDescriptor(
                title: "인물과 작품 정보",
                subtitle: "저장된 장르와 인물 설정",
                systemImage: "book.closed"
            )
        case .narrative:
            WorkspaceToolDescriptor(
                title: "작가 수정과 기록",
                subtitle: "저장된 판정과 대화 기록",
                systemImage: "arrow.triangle.branch"
            )
        case .context:
            WorkspaceToolDescriptor(
                title: "제안에 쓰인 내용",
                subtitle: "참조한 원문과 저장된 선택",
                systemImage: "text.magnifyingglass"
            )
        case .files, .none:
            WorkspaceToolDescriptor(
                title: "글 도구",
                subtitle: "원고를 돕는 보조 도구",
                systemImage: "sidebar.right"
            )
        }
    }
}

/// Selection helpers mutate presentation state only. The close button itself restores
/// editor focus so callers that merely update stored presentation state stay side-effect free.
enum WorkspaceToolSelection {
    static func showLivingMargin(currentSection: inout String) {
        currentSection = SidebarSection.margin.rawValue
    }

    static func hide(currentSection: inout String) {
        currentSection = SidebarSection.files.rawValue
    }
}

/// Resolves project evidence without projecting the manuscript into a legacy entry.
@MainActor
enum LivingMarginWorkspaceBridge {
    @discardableResult
    static func jump(
        to anchor: EvidenceAnchor,
        in session: ProjectSession,
        sequence: Int
    ) -> EditorSearchJump? {
        guard let project = session.projectPresentation,
              !project.trashedDocumentIDs.contains(anchor.documentID),
              let document = project.documents.first(where: { $0.id == anchor.documentID }),
              let query = anchor.resolvedQuery(in: document.body)
        else { return nil }

        session.selectDocument(document.id)
        return EditorSearchJump(
            documentID: document.id,
            query: query,
            sequence: sequence
        )
    }
}

/// Lazily owns the outline controller without republishing its changes to `WorkspaceSurface`.
@MainActor
final class DocumentOutlineHolder: ObservableObject {
    let controller: DocumentOutlineController

    init(controller: DocumentOutlineController = DocumentOutlineController()) {
        self.controller = controller
    }
}

/// Keep source revision observation out of the workspace container and its chrome.
private struct WorkspaceOutlineObservation: View {
    let session: ProjectSession
    @ObservedObject var outline: DocumentOutlineController
    let onPreparedChange: (ProjectRuntimeIdentity?) -> Void
    var body: some View {
        Color.clear
            .task(id: session.runtimeIdentity) {
                outline.update(session.projectPresentation?.mode == .general ? session.selectedDocumentSnapshot : nil)
            }
            .onChange(of: outline.prepared) { _, prepared in
                onPreparedChange(prepared?.identity)
            }
    }
}
