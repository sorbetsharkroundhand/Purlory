import AppKit
import Combine
import Observation
import PurloryFoundation

struct SpatialNavigatorDrop: Equatable {
    let source: WritingDocumentID
    let target: WritingDocumentID
    let after: Bool
}

struct WorkspaceEntityEvent: Equatable {
    let name: String
    let note: String
    let reference: OriginalSourceReference
}

@Observable
@MainActor final class SpatialWorkspaceController {
    // Native consumers need synchronous value events before ownership changes.
    private let _entityEventsEvents = CurrentValueSubject<[WorkspaceEntityEvent], Never>([])
    var entityEventsChanges: AnyPublisher<[WorkspaceEntityEvent], Never> {
        _entityEventsEvents.eraseToAnyPublisher()
    }

    private let _whisperTypingEvents = CurrentValueSubject<Bool, Never>(false)
    var whisperTypingChanges: AnyPublisher<Bool, Never> {
        _whisperTypingEvents.eraseToAnyPublisher()
    }

    private let _isDraggingEvents = CurrentValueSubject<Bool, Never>(false)
    var isDraggingChanges: AnyPublisher<Bool, Never> {
        _isDraggingEvents.eraseToAnyPublisher()
    }

    let presentationWillChange = PassthroughSubject<Void, Never>()
    let presentationDidChange = PassthroughSubject<Void, Never>()

    private(set) var layout = SpatialWorkspaceLayout(documents: [], selected: nil) {
        willSet { presentationWillChange.send() } didSet { presentationDidChange.send() }
    }

    private(set) var previewTarget: SpatialDropTarget? {
        willSet { presentationWillChange.send() }
    }

    private(set) var pointer = CGPoint.zero
    private(set) var isDragging = false {
        willSet { presentationWillChange.send()
            _isDraggingEvents.send(newValue)
        }
    }

    var typewriter = false {
        willSet { presentationWillChange.send() } didSet { persist()
            presentationDidChange.send()
        }
    }

    var focusDimming = false {
        willSet { presentationWillChange.send() } didSet { persist()
            presentationDidChange.send()
        }
    }

    private struct FocusReturn: Codable {
        let navigator: Bool
        let typewriter: Bool
    }

    private var focusReturn: FocusReturn?

    func toggleWritingFocus() {
        let document = activeView
        if focusDimming {
            let previous = focusReturn
            focusReturn = nil
            focusDimming = false
            if let previous {
                typewriter = previous.typewriter
                if previous.navigator, !layout.contains(.navigator) { toggle(.navigator) }
            }
        } else {
            focusReturn = FocusReturn(navigator: layout.contains(.navigator), typewriter: typewriter)
            typewriter = true
            focusDimming = true
            if layout.contains(.navigator) { toggle(.navigator) }
        }
        if let document { selectTile(document) }
    }

    var whisperTyping = false {
        willSet {
            guard whisperTyping != newValue else { return }
            presentationWillChange.send()
            _whisperTypingEvents.send(newValue)
        }
    }

    /// Stage 2 → Stage 3 of Stitch's 3-stage sidebar collapse:
    /// typing while the full sidebar is collapsed auto-hides the 46pt mini rail.
    private(set) var miniRailHiddenByWriting = false {
        willSet {
            guard miniRailHiddenByWriting != newValue else { return }
            presentationWillChange.send()
        }
    }

    private(set) var isActivelyTypingForEdgePeek = false {
        willSet {
            guard isActivelyTypingForEdgePeek != newValue else { return }
            presentationWillChange.send()
        }
    }

    @ObservationIgnored private var miniRailIdleTask: Task<Void, Never>?

    var showsMiniRail: Bool {
        !layout.contains(.navigator) && !miniRailHiddenByWriting && !focusDimming
    }

    var showsLeftEdgePeek: Bool {
        !layout.contains(.navigator) && (miniRailHiddenByWriting || focusDimming) && !isActivelyTypingForEdgePeek
    }

    func revealMiniRail() {
        miniRailIdleTask?.cancel()
        miniRailIdleTask = nil
        isActivelyTypingForEdgePeek = false
        miniRailHiddenByWriting = false
        whisperTyping = false
    }

    func noteWritingIdleForEdgePeek() {
        miniRailIdleTask?.cancel()
        miniRailIdleTask = nil
        isActivelyTypingForEdgePeek = false
    }

    var expandedItem: String? {
        willSet { presentationWillChange.send() }
    }

    private(set) var selectedTile: WorkspaceTileID? {
        willSet { presentationWillChange.send() }
    }

    private(set) var scriveningsScope: ScriveningsScope? {
        willSet { presentationWillChange.send() } didSet { presentationDidChange.send() }
    }

    var pouchSection: WorkspacePouchSection? {
        willSet { presentationWillChange.send() }
        didSet { if pouchSection != nil { pouchOpenSequence &+= 1 } }
    }

    private(set) var pouchOpenSequence = 0
    var searchRequest = WorkspaceSearchRequest() {
        willSet { presentationWillChange.send() }
    }

    private(set) var revealSequence = 0 {
        willSet { presentationWillChange.send() }
    }

    private(set) var tileToReveal: WorkspaceTileID?
    @ObservationIgnored weak var canvas: SpatialWorkspaceCanvasView?
    @ObservationIgnored weak var pouchController: WorkspacePouchController?
    @ObservationIgnored weak var pouchAnchor: NSView?
    private(set) var pouchContentHeight: CGFloat = 0
    func setPouchContentHeight(_ height: CGFloat, for tile: WorkspaceTileID?) {
        guard height.isFinite, height > 0, abs(pouchContentHeight - ceil(height)) > 0.5 else { return }
        pouchContentHeight = ceil(height)
        pouchGeometryDidChange?()
    }

    func seedPouchContentHeightIfNeeded(_ height: CGFloat) {
        guard pouchContentHeight == 0, height.isFinite, height > 0 else { return }
        pouchContentHeight = ceil(height)
    }

    @ObservationIgnored var pouchGeometryDidChange: (() -> Void)?
    @ObservationIgnored var dismissObject: ((WorkspaceTileID) -> Void)?
    @ObservationIgnored var onClose: ((WorkspaceTileID) -> Void)?
    @ObservationIgnored var advanceSearch: ((Int) -> Void)?
    private func reveal(_ tile: WorkspaceTileID) {
        tileToReveal = tile
        revealSequence += 1
    }

    func selectTile(_ tile: WorkspaceTileID?) {
        guard selectedTile != tile else { return }
        selectedTile = tile
        if tile?.documentID != nil { lastManuscript = tile }
    }

    func openSearch(scope: WorkspaceSearchScope = .project, query: String? = nil) {
        if !layout.contains(.search) { toggle(.search) }
        selectTile(.search)
        searchRequest = .init(sequence: searchRequest.sequence + 1, scope: scope,
                              query: query, documentID: activeDocumentID)
        reveal(.search)
    }

    func openPouchTools() {
        whisperTyping = false
        pouchSection = .overview
    }

    var navigatorDrop: SpatialNavigatorDrop? {
        willSet { if navigatorDrop != newValue { presentationWillChange.send() } }
    }

    var resonatingTerm: String? {
        willSet { if resonatingTerm != newValue { presentationWillChange.send() } }
    }

    var activeParagraph = ""
    var entityTerms: [String] = [] {
        willSet { if entityTerms != newValue { presentationWillChange.send() } }
    }

    var entityEvents: [WorkspaceEntityEvent] = [] {
        willSet { presentationWillChange.send()
            _entityEventsEvents.send(newValue)
        }
    }

    private(set) var toast: String? {
        willSet { presentationWillChange.send() }
    }

    @ObservationIgnored private var toastTask: Task<Void, Never>?
    func showToast(_ message: String) {
        toastTask?.cancel()
        toast = message
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(2200))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    @ObservationIgnored weak var documentMenuBounds: NSView?
    var inlineDocumentMenu: WritingDocumentID?
    private(set) var activeDocumentID: WritingDocumentID?
    private(set) var restoredPreference = false
    @ObservationIgnored private var whisperOrigin = CGPoint.zero
    func noteTyping(at point: CGPoint) {
        whisperOrigin = point
        if !whisperTyping { whisperTyping = true }
        if pouchSection != nil { pouchSection = nil }
        if !layout.contains(.navigator) {
            miniRailHiddenByWriting = true
            isActivelyTypingForEdgePeek = true
            miniRailIdleTask?.cancel()
            miniRailIdleTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(1200))
                guard !Task.isCancelled else { return }
                self?.isActivelyTypingForEdgePeek = false
            }
        }
    }

    func notePointer(at point: CGPoint) {
        if whisperTyping, hypot(point.x - whisperOrigin.x, point.y - whisperOrigin.y) > 48 { whisperTyping = false }
    }

    @ObservationIgnored var onCommit: ((SpatialWorkspaceLayout) -> Void)?
    @ObservationIgnored var onTileReorder: ((SpatialWorkspaceLayout) -> Void)?
    @ObservationIgnored var onActivate: ((WritingDocumentID) -> Void)?
    @ObservationIgnored var onNavigationOrder: (([WritingDocumentID]) -> Void)?
    private(set) var projectID: WritingProjectID?
    @ObservationIgnored private var defaults: UserDefaults
    @ObservationIgnored private var validDocuments: [WritingDocumentID] = []
    @ObservationIgnored private var drag: DragSession?
    @ObservationIgnored private var loading = false

    private struct DragSession {
        let draggedTileID: WorkspaceTileID
        let originLayout: SpatialWorkspaceLayout
        let initialFrame: CGRect?
        let grabOffset: CGPoint
        let startPoint: CGPoint
        let fromNavigator: Bool
        var currentPointerInCanvas: CGPoint
        var activeDropTarget: SpatialDropTarget?
        var lastTarget: SpatialDropTarget?
        var baseGeometrySnapshot: SpatialWorkspaceGeometry?
    }

    private struct Preference: Codable {
        var version = 2
        var lastManuscript: WorkspaceTileID?
        var layout: SpatialWorkspaceLayout
        var typewriter: Bool
        var focusDimming: Bool
        var focusReturn: FocusReturn?
    }

    private(set) var undoStack: [SpatialWorkspaceLayout] = []
    private(set) var redoStack: [SpatialWorkspaceLayout] = []

    var canRedoLayout: Bool {
        !redoStack.isEmpty
    }

    func undoLayout() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(layout)
        layout = previous
        commit()
    }

    func redoLayout() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(layout)
        layout = next
        commit()
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var draggedTile: WorkspaceTileID? {
        isDragging ? drag?.draggedTileID : nil
    }

    var dragFromNavigator: Bool {
        drag?.fromNavigator == true
    }

    var isTabDrop: Bool {
        if case .tab = previewTarget { true } else { false }
    }

    var isDocumentListDrop: Bool {
        previewTarget == .documentList
    }

    var retainedTiles: [WorkspaceTileID] {
        drag?.originLayout.allTiles ?? layout.allTiles
    }

    var baseDragGeometry: SpatialWorkspaceGeometry? {
        drag?.baseGeometrySnapshot
    }

    var presentationLayout: SpatialWorkspaceLayout {
        layout
    }

    func configure(project: WritingProject, selected: WritingDocumentID?, defaults: UserDefaults? = nil) {
        if let defaults { self.defaults = defaults }
        let previousDocument = projectID == project.id ? activeDocumentID : nil
        if previousDocument != selected || projectID != project.id { inlineDocumentMenu = nil }
        activeDocumentID = selected
        let nextDocuments = project.documents.filter { !project.trashedDocumentIDs.contains($0.id) }.map(\.id)
        if nextDocuments != validDocuments { cancelDrag() }
        validDocuments = nextDocuments
        if projectID != project.id {
            cancelDrag()
            loading = true
            projectID = project.id
            undoStack.removeAll()
            redoStack.removeAll()
            selectedTile = nil
            lastManuscript = nil
            scriveningsScope = nil
            pouchSection = nil
            searchRequest = .init()
            advanceSearch = nil
            if let data = self.defaults.data(forKey: preferenceKey),
               let saved = try? JSONDecoder().decode(Preference.self, from: data), (1 ... 2).contains(saved.version) {
                layout = saved.layout
                if let view = saved.lastManuscript, layout.tiles.contains(view) { lastManuscript = view }
                typewriter = saved.typewriter
                focusDimming = saved.focusDimming
                focusReturn = saved.focusReturn
                restoredPreference = true
            } else {
                restoredPreference = false
                layout = SpatialWorkspaceLayout(documents: validDocuments, selected: selected,
                                                navigatorVisible: self.defaults
                                                    .object(forKey: "purlory.sidebarVisible") as? Bool ?? true)
                typewriter = false
                focusDimming = false
                focusReturn = nil
            }
            whisperTyping = false
            expandedItem = nil
            toastTask?.cancel()
            toast = nil
            entityEvents = []
            loading = false
        }
        guard !isDragging else { return }
        var normalized = layout
        if scriveningsScope == nil, normalized.contains(.scrivenings) {
            normalized.closeScrivenings(restoring: selected ?? validDocuments.first)
        }
        normalized.normalize(validDocuments: validDocuments)
        if scriveningsScope == nil, let selected, validDocuments.contains(selected) {
            normalized.openDocument(selected, in: previousDocument)
        }
        if normalized != layout { layout = normalized }
        persist()
    }

    func openBeside(_ id: WritingDocumentID) {
        guard validDocuments.contains(id), let active = activeDocumentID,
              let anchor = activeView ?? layout.occurrence(of: active), !isDragging else { return }
        inlineDocumentMenu = nil
        let next: WorkspaceTileID
        if active == id {
            next = .mirror(id, UUID())
            layout.move(next, to: .after(anchor))
        } else {
            next = layout.occurrence(of: id) ?? .document(id)
            if !layout.contains(next) || layout.slot(containing: anchor)?.contains(next) == true {
                layout.move(next, to: .after(anchor))
            }
        }
        openView(next)
    }

    private(set) var lastManuscript: WorkspaceTileID?
    var activeView: WorkspaceTileID? {
        guard let activeDocumentID else { return nil }
        if let lastManuscript, lastManuscript.documentID == activeDocumentID,
           layout.tiles.contains(lastManuscript) { return lastManuscript }
        return layout.occurrence(of: activeDocumentID)
    }

    func openView(_ view: WorkspaceTileID) {
        guard let id = view.documentID, validDocuments.contains(id), layout.activate(view) else { return }
        activeDocumentID = id
        selectTile(view)
        commit()
        reveal(view)
        onActivate?(id)
    }

    func open(_ id: WritingDocumentID) {
        guard validDocuments.contains(id) else { return }
        cancelDrag()
        if scriveningsScope != nil || layout.contains(.scrivenings) {
            scriveningsScope = nil
            layout.closeScrivenings(restoring: id)
        }
        if activeDocumentID == id, let activeView { openView(activeView)
            return
        }
        layout.openDocument(id, in: activeDocumentID)
        if let view = layout.occurrence(of: id) { openView(view) }
    }

    func openScrivenings(_ scope: ScriveningsScope) {
        cancelDrag()
        scriveningsScope = scope
        layout.openScrivenings()
        selectTile(.scrivenings)
        commit()
        reveal(.scrivenings)
    }

    func openScrivenings(folderID: UUID, title: String) {
        openScrivenings(ScriveningsScope(kind: .folder(folderID), title: title.isEmpty ? "연속 편집" : title))
    }

    func openScrivenings(documents: [WritingDocumentID], title: String = "연속 편집") {
        let valid = documents.filter { validDocuments.contains($0) }
        guard !valid.isEmpty else { return }
        openScrivenings(ScriveningsScope(kind: .selection(valid), title: title))
    }

    func closeScrivenings(activating documentID: WritingDocumentID? = nil) {
        cancelDrag()
        let fallback = documentID.flatMap { validDocuments.contains($0) ? $0 : nil }
            ?? activeDocumentID.flatMap { validDocuments.contains($0) ? $0 : nil }
            ?? validDocuments.first
        scriveningsScope = nil
        layout.closeScrivenings(restoring: fallback)
        if let fallback {
            activeDocumentID = fallback
            selectTile(.document(fallback))
            commit()
            reveal(.document(fallback))
            onActivate?(fallback)
        } else {
            commit()
        }
    }

    func openAll() {
        cancelDrag()
        layout.openAll(validDocuments)
        commit()
        showToast("\(validDocuments.count)개 파일을 나란히 펼쳤습니다")
    }

    func toggle(_ tile: WorkspaceTileID) {
        // Decode old layouts/commands, but never recreate the retired settings object.
        if tile == .inspector { openPouchTools()
            return
        }
        cancelDrag()
        let previous = tile.isTool ? layout.tiles.first(where: { $0.isTool }) : nil
        layout.toggle(tile)
        if let previous, !layout.contains(previous) { onClose?(previous) }
        if tile == .navigator {
            miniRailIdleTask?.cancel()
            miniRailIdleTask = nil
            isActivelyTypingForEdgePeek = false
            miniRailHiddenByWriting = false
        }
        if layout.contains(tile) { selectTile(tile)
            reveal(tile)
        } else if selectedTile == tile { selectTile(nil) }
        commit()
    }

    @discardableResult func close(_ tile: WorkspaceTileID) -> Bool {
        cancelDrag()
        guard layout.contains(tile) else { return false }
        let wasActive = activeView == tile
        let siblings = layout.slot(containing: tile)?.views ?? []
        guard layout.close(tile) else { showToast("최소 1개의 원고는 열려 있어야 합니다")
            return false
        }
        if selectedTile == tile { selectTile(nil) }
        if wasActive {
            let next = siblings.compactMap { layout.slot(containing: $0)?.tile.documentID }.first
                ?? layout.tiles.compactMap(\.documentID).first
            activeDocumentID = next
            if let next { selectTile(layout.occurrence(of: next))
                onActivate?(next)
            }
        }
        commit()
        onClose?(tile)
        return true
    }

    func setLayout(_ value: SpatialWorkspaceLayout, persist: Bool = true) {
        layout = value
        if persist { commit() }
    }

    func beginDrag(
        _ tile: WorkspaceTileID,
        at point: CGPoint,
        fromNavigator: Bool = false,
        initialFrame: CGRect? = nil,
        baseGeometry: SpatialWorkspaceGeometry? = nil
    ) {
        cancelDrag()
        if let id = tile
            .documentID { guard validDocuments.contains(id), fromNavigator || layout.contains(tile) else { return } }
        else { guard layout.contains(tile) else { return } }
        let offset = initialFrame.map { CGPoint(x: point.x - $0.minX, y: point.y - $0.minY) } ?? .zero
        drag = DragSession(
            draggedTileID: tile,
            originLayout: layout,
            initialFrame: initialFrame,
            grabOffset: offset,
            startPoint: point,
            fromNavigator: fromNavigator,
            currentPointerInCanvas: point,
            activeDropTarget: nil,
            lastTarget: nil,
            baseGeometrySnapshot: baseGeometry
        )
        pointer = point
    }

    func updateDrag(to point: CGPoint, geometry: SpatialWorkspaceGeometry, tabTarget: SpatialDropTarget? = nil) {
        guard var drag else { return }
        pointer = point
        drag.currentPointerInCanvas = point
        if drag.baseGeometrySnapshot == nil {
            drag.baseGeometrySnapshot = geometry
        }
        if !isDragging {
            guard hypot(point.x - drag.startPoint.x, point.y - drag.startPoint.y) > 5 else {
                self.drag = drag
                return
            }
            isDragging = true
        }
        var hitGeometry = drag.baseGeometrySnapshot ?? geometry
        if let source = drag.originLayout.slot(containing: drag.draggedTileID), source.tabs.count > 1,
           let sibling = source.views.first(where: { $0 != drag.draggedTileID }),
           let rect = hitGeometry.tiles[drag.draggedTileID] {
            hitGeometry.tiles.removeValue(forKey: drag.draggedTileID)
            hitGeometry.tiles[sibling] = rect
        }
        let originLayout = drag.originLayout
        let draggedTileID = drag.draggedTileID
        let nextTarget = tabTarget ?? hitGeometry.dropTarget(
            at: point,
            dragging: draggedTileID,
            fromNavigator: drag.fromNavigator,
            lastTarget: drag.activeDropTarget,
            tabsInTile: { originLayout.slot(containing: $0)?.tabs.count ?? 1 },
            isSameSlot: { originLayout.slot(containing: $0)?.contains(draggedTileID) == true }
        )
        drag.activeDropTarget = nextTarget
        if previewTarget != nextTarget {
            previewTarget = nextTarget
        }
        if let nextTarget { drag.lastTarget = nextTarget }
        // Invariant: Keep layout identical to originLayout throughout the entire drag session.
        if layout != drag.originLayout { layout = drag.originLayout }
        self.drag = drag
    }

    func endDrag() {
        guard let drag else { return }
        guard isDragging else { self.drag = nil
            return
        }
        if drag.fromNavigator, let navigatorDrop {
            var order = validDocuments.filter { $0 != navigatorDrop.source }
            if let target = order.firstIndex(of: navigatorDrop.target) {
                order.insert(navigatorDrop.source, at: target + (navigatorDrop.after ? 1 : 0))
                validDocuments = order
                layout = drag.originLayout
                self.drag = nil
                isDragging = false
                previewTarget = nil
                self.navigatorDrop = nil
                persist()
                onNavigationOrder?(order)
                return
            }
        }
        // Only commit a valid activeDropTarget (or remembered tab drop if explicitly tested);
        // invalid regions or returning to the origin without a target restore the original layout.
        let target: SpatialDropTarget? = if let active = previewTarget {
            active
        } else if case .tab = drag.lastTarget {
            drag.lastTarget
        } else {
            nil
        }
        if target == .documentList {
            cancelDrag()
            if !drag.fromNavigator, drag.draggedTileID.documentID != nil { _ = close(drag.draggedTileID) }
            return
        }
        var nextLayout = drag.originLayout
        if let target {
            nextLayout.move(drag.draggedTileID, to: target, swapSingleColumns: drag.fromNavigator)
        } else if drag.fromNavigator, let id = drag.draggedTileID.documentID {
            let canvasBounds = CGRect(origin: .zero, size: drag.baseGeometrySnapshot?.contentSize ?? .zero)
            if canvasBounds.contains(drag.currentPointerInCanvas) {
                nextLayout.openDocument(id)
            }
        }
        let layoutChanged = nextLayout != drag.originLayout
        let reordered: Bool = switch target {
        case .tab, .none: false
        default: layoutChanged
        }
        self.drag = nil
        isDragging = false
        previewTarget = nil
        navigatorDrop = nil
        if layoutChanged {
            undoStack.append(drag.originLayout)
            redoStack.removeAll()
            layout = nextLayout
            commit()
            if reordered { onTileReorder?(layout) }
            if let id = drag.draggedTileID.documentID { activeDocumentID = id
                onActivate?(id)
            }
        } else {
            layout = drag.originLayout
        }
    }

    func cancelDrag() {
        if let drag, isDragging { layout = drag.originLayout }
        drag = nil
        isDragging = false
        previewTarget = nil
        navigatorDrop = nil
    }

    func previewNavigator(_ drop: SpatialNavigatorDrop?) {
        if navigatorDrop != drop { navigatorDrop = drop }
        if drop != nil, previewTarget != nil { previewTarget = nil }
    }

    func commit() {
        persist()
        onCommit?(layout)
    }

    private var preferenceKey: String {
        "purlory.spatial-workspace.\(projectID?.rawValue.uuidString ?? "none")"
    }

    private func persist() {
        guard projectID != nil, !loading, !isDragging else { return }
        if let data = try? JSONEncoder().encode(Preference(
            lastManuscript: activeView,
            layout: layout,
            typewriter: typewriter,
            focusDimming: focusDimming,
            focusReturn: focusReturn
        )) {
            defaults.set(data, forKey: preferenceKey)
        }
    }
}
