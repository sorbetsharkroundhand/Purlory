import AppKit
import PurloryDocumentEngine
import PurloryFoundation
import PurloryInference
import QuartzCore
import SwiftUI

struct SpatialWorkspaceCanvas: NSViewRepresentable {
    @Bindable var model: SpatialWorkspaceController
    let theme: PurloryTheme
    let content: (WorkspaceTileID) -> AnyView
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.purloryWorkspaceAccessibilityOptions) private var accessibilityOptions

    func makeNSView(context: Context) -> SpatialCanvasScrollView {
        let scroll = SpatialCanvasScrollView()
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = scroll.canvas
        scroll.canvas.setAccessibilityIdentifier("purlory.workspace.tiles")
        scroll.canvas.setAccessibilityElement(true)
        scroll.canvas.setAccessibilityRole(.group)
        scroll.canvas.setAccessibilityLabel("문서와 도구 타일 작업 공간")
        return scroll
    }

    func updateNSView(_ view: SpatialCanvasScrollView, context: Context) {
        view.canvas.model = model
        model.canvas = view.canvas
        view.canvas.reduceMotion = accessibilityOptions.resolvedReduceMotion(system: systemReduceMotion)
        view.canvas.accessibilityOptions = accessibilityOptions
        view.canvas.theme = theme
        if view.canvas.updateHosts(content: content) {
            view.needsLayout = true
        }
    }
}

final class SpatialCanvasScrollView: NSScrollView {
    let canvas = SpatialWorkspaceCanvasView()
    override func layout() {
        super.layout()
        canvas.viewport = contentView.bounds.size
        canvas.layoutTiles()
    }
}

/// Hosts stay siblings for their entire lifetime. Column/row changes only change their frames.
final class SpatialWorkspaceCanvasView: NSView {
    weak var model: SpatialWorkspaceController?
    var theme: PurloryTheme = .light
    var viewport = CGSize.zero
    var reduceMotion = false
    var accessibilityOptions = WorkspaceAccessibilityOptions()
    private var motionReduced: Bool {
        reduceMotion || accessibilityOptions
            .resolvedReduceMotion(system: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    private var projectID: WritingProjectID?
    private var lastTheme: PurloryTheme?
    private var animateLayout = false
    private var lastLayout: SpatialWorkspaceLayout?
    private var geometryLayout: SpatialWorkspaceLayout?
    private var geometryViewport = CGSize.zero
    private var newTiles: Set<WorkspaceTileID> = []
    private var targetFrames: [WorkspaceTileID: CGRect] = [:]
    private struct FrameTransition {
        let view: NSView
        let target: CGRect
        var spring: WorkspaceSpringRect
        var updated: Double
        let remove: Bool
    }

    // The resolved SwiftUI preference owns motion policy. The clock seam permits
    // deterministic geometry checks without depending on runner display cadence.
    var frameAnimationTime: () -> Double = { ProcessInfo.processInfo.systemUptime }
    private var frameTransitions: [ObjectIdentifier: FrameTransition] = [:]
    private var frameTimer: WorkspaceDisplayClock?
    private var dragMonitor: Any?
    private var dragTracking = false
    private var draggingCursor = false
    private var dragSequence: UInt64 = 0
    private var grabbedTile: WorkspaceTileID?
    private var grabStart = CGPoint.zero
    private var wakeMonitor: Any?
    private var scrollObserver: NSObjectProtocol?
    private var windowResignObserver: NSObjectProtocol?
    private var revealedSequence = 0
    private var dragPill: NSPanel?
    private var dragOverlay = SpatialDragIndicatorOverlayView()
    private var transitions: [(panel: NSPanel, host: NSView?)] = []
    private var handles: [String: SpatialResizeHandle] = [:]
    private struct Resize {
        let origin: SpatialWorkspaceLayout
        let start: CGPoint
        let axis: SpatialResizeAxis
        let column: Int
        let startWidth: Double
        let direction: Double
        let height: Double
    }

    private var resize: Resize?
    private(set) var hosts: [WorkspaceTileID: NSHostingView<AnyView>] = [:]
    private(set) var layoutTilesCount = 0
    private(set) var geometry = SpatialWorkspaceGeometry(
        layout: SpatialWorkspaceLayout(documents: [], selected: nil), viewport: .zero
    )
    override var isFlipped: Bool {
        true
    }

    @discardableResult
    func updateHosts(content: (WorkspaceTileID) -> AnyView) -> Bool {
        guard let model else { return false }
        var changed = viewport == .zero
        if projectID != model.projectID {
            stopFrameTransitions()
            resize = nil
            for host in hosts.values {
                host.removeFromSuperview()
            }
            hosts.removeAll()
            projectID = model.projectID
            lastLayout = nil
            targetFrames.removeAll()
            geometryLayout = nil
            stopDragPresentation()
            changed = true
        }
        if draggingCursor && !model.isDragging {
            stopDragPresentation()
            changed = true
        }
        let updateExisting = lastTheme != theme
        if updateExisting { changed = true }
        lastTheme = theme
        let nextLayout = model.presentationLayout
        let layoutChanged = lastLayout != nextLayout
        if layoutChanged { changed = true }
        animateLayout = lastLayout != nil && layoutChanged && resize == nil
        lastLayout = nextLayout
        var retained = Set(model.retainedTiles)
        retained.formUnion(model.layout.allTiles)
        if let dragged = model.draggedTile { retained.insert(dragged) }
        for key in Array(hosts.keys) where !retained.contains(key) {
            guard let host = hosts.removeValue(forKey: key) else { continue }
            targetFrames.removeValue(forKey: key)
            frameTransitions.removeValue(forKey: ObjectIdentifier(host))
            host.removeFromSuperview()
            changed = true
        }
        for tile in retained {
            let host: NSHostingView<AnyView>
            if let existing = hosts[tile] {
                host = existing
                if updateExisting { host.rootView = content(tile) }
            } else {
                host = NSHostingView(rootView: content(tile))
                host.sizingOptions = []
                host.wantsLayer = true
                host.layer?.masksToBounds = false
                host.layer?.cornerRadius = 0
                host.setAccessibilityIdentifier("purlory.tile.\(tile.id)")
                hosts[tile] = host
                if let firstHandle = handles.values.first(where: { $0.superview === self }) {
                    addSubview(host, positioned: .below, relativeTo: firstHandle)
                } else {
                    addSubview(host)
                }
                newTiles.insert(tile)
                changed = true
            }
        }
        let needsLayoutPass = changed
            || geometryLayout != nextLayout
            || geometryViewport != viewport
            || model.isDragging
            || dragTracking
            || revealedSequence != model.revealSequence
            || !newTiles.isEmpty
            || !frameTransitions.isEmpty
            || !dragOverlay.isHidden
        if needsLayoutPass, layoutTiles() { changed = true }
        return changed
    }

    @discardableResult
    func layoutTiles() -> Bool {
        guard let model, viewport.width > 0, viewport.height > 0 else { return false }
        var didMutate = false
        let presentation = model.presentationLayout
        if geometryLayout != presentation || geometryViewport != viewport {
            geometry = SpatialWorkspaceGeometry(layout: presentation, viewport: viewport)
            geometryLayout = presentation
            geometryViewport = viewport
            _ = updateContentSize()
            didMutate = true
        }
        let cornerRadius: CGFloat = 0
        for (tile, host) in hosts {
            if let layer = host.layer, layer.cornerRadius != cornerRadius {
                layer.cornerRadius = cornerRadius
                didMutate = true
            }
            let wasHidden = host.isHidden
            let nowHidden = geometry.tiles[tile] == nil
            if wasHidden != nowHidden {
                host.isHidden = nowHidden
                didMutate = true
            }
            guard let rect = geometry.tiles[tile] else {
                if frameTransitions.removeValue(forKey: ObjectIdentifier(host)) != nil {
                    didMutate = true
                }
                continue
            }
            if wasHidden {
                if frameTransitions.removeValue(forKey: ObjectIdentifier(host)) != nil {
                    didMutate = true
                }
                if setFrame(rect, preservingViewportIn: host) {
                    didMutate = true
                }
            }
            if wasHidden && !model.isDragging && !motionReduced {
                /// Dissolve only the body; tab chrome and the paper frame stay stationary.
                func editorScroll(_ view: NSView) -> NSScrollView? {
                    if let editor = view as? BlockTextView { return editor.enclosingScrollView }
                    return view.subviews.lazy.compactMap(editorScroll).first
                }
                if let body = editorScroll(host) {
                    body.alphaValue = 0
                    WorkspaceHTMLStyle.animate(0.12) { body.animator().alphaValue = 1 }
                    didMutate = true
                }
            }
            // Invariant: Keep all frames strictly unchanged while dragging.
            if model.isDragging || dragTracking {
                continue
            }
            let isNewTile = newTiles.contains(tile)
            guard targetFrames[tile] != rect || isNewTile else { continue }
            targetFrames[tile] = rect
            didMutate = true
            if animateLayout, !motionReduced {
                if isNewTile {
                    _ = setFrame(rect, preservingViewportIn: host)
                    if tile.documentID != nil {
                        WorkspaceHTMLStyle.animateInkIn(host.layer)
                    } else if tile == .navigator {
                        WorkspaceHTMLStyle.animateToolIn(host.layer, fromOffsetX: -12)
                    } else {
                        WorkspaceHTMLStyle.animateToolIn(host.layer, fromOffsetX: 12)
                    }
                }
                transition(host, to: rect)
            } else {
                frameTransitions.removeValue(forKey: ObjectIdentifier(host))
                _ = setFrame(rect, preservingViewportIn: host)
            }
        }
        if !newTiles.isEmpty {
            newTiles.removeAll()
            didMutate = true
        }
        animateLayout = false
        if revealedSequence != model.revealSequence, let tile = model.tileToReveal, let rect = geometry.tiles[tile] {
            revealedSequence = model.revealSequence
            _ = scrollToVisible(rect)
            didMutate = true
        }
        if updateContentSize() { didMutate = true }
        if updateResizeHandles() { didMutate = true }
        if updateDragOverlay() { didMutate = true }
        guard didMutate else { return false }
        layoutTilesCount += 1
        needsDisplay = true
        model.pouchGeometryDidChange?()
        return true
    }

    private func transition(_ view: NSView, to target: CGRect, remove: Bool = false) {
        let key = ObjectIdentifier(view)
        var spring = frameTransitions[key]?.spring ?? WorkspaceSpringRect(frame: view.frame)
        spring.frame = view.frame
        frameTransitions[key] = .init(view: view, target: target, spring: spring,
                                      updated: frameAnimationTime(), remove: remove)
        guard frameTimer == nil else { return }
        frameTimer = WorkspaceDisplayClock(view: self) { [weak self] in
            guard let self else { return false }
            stepFrames()
            return !frameTransitions.isEmpty
        }
    }

    func stepFrames() {
        let now = frameAnimationTime()
        for (key, var value) in frameTransitions {
            value.spring.advance(to: value.target, elapsed: now - value.updated)
            value.updated = now
            if motionReduced || value.spring.isSettled(at: value.target) {
                setFrame(value.target, preservingViewportIn: value.view)
                if value.remove { value.view.removeFromSuperview() }
                frameTransitions.removeValue(forKey: key)
            } else {
                setFrame(value.spring.frame, preservingViewportIn: value.view)
                frameTransitions[key] = value
            }
        }
        updateResizeHandles()
        updateContentSize()
        model?.pouchGeometryDidChange?()
        if frameTransitions.isEmpty { frameTimer?.invalidate()
            frameTimer = nil
        }
    }

    @discardableResult
    private func setFrame(_ frame: CGRect, preservingViewportIn view: NSView) -> Bool {
        guard view.frame != frame else { return false }
        var positions: [(WritingScrollView, CGPoint)] = []
        func capture(_ child: NSView) {
            if let scroll = child as? WritingScrollView, scroll.window != nil {
                if !scroll.workspaceTypewriter { positions.append((scroll, scroll.contentView.bounds.origin)) }
                return
            }
            child.subviews.forEach(capture)
        }
        capture(view)
        view.frame = frame
        guard !positions.isEmpty else { return true }
        // NSTextView can force the selection into view when its width changes.
        // Chrome reflow preserves the reader's live viewport, including new scroll input.
        view.layoutSubtreeIfNeeded()
        for (scroll, origin) in positions where !scroll.workspaceTypewriter {
            let clip = scroll.contentView
            var bounds = clip.bounds
            bounds.origin = origin
            clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
            scroll.reflectScrolledClipView(clip)
        }
        return true
    }

    @discardableResult
    private func updateContentSize() -> Bool {
        var changed = false
        // Only actual objects participate in the scroll extent, never overlays.
        let bottom = hosts.values.filter { !$0.isHidden }.map { $0.frame.maxY + SpatialWorkspaceGeometry.bottomInset }
            .max() ?? 0
        let size = CGSize(width: geometry.contentSize.width, height: max(geometry.contentSize.height, bottom))
        if frame.size != size { setFrameSize(size)
            changed = true
        }
        if dragOverlay.superview != nil, dragOverlay.frame.size != size {
            dragOverlay.frame = CGRect(origin: .zero, size: size)
            changed = true
        }
        return changed
    }

    private func stopFrameTransitions(finish: Bool = true) {
        frameTimer?.invalidate()
        frameTimer = nil
        if !finish {
            for (tile, host) in hosts where frameTransitions[ObjectIdentifier(host)] != nil {
                targetFrames.removeValue(forKey: tile)
            }
        }
        for value in frameTransitions.values {
            if value.remove { value.view.removeFromSuperview() }
            else if finish { setFrame(value.target, preservingViewportIn: value.view) }
        }
        frameTransitions.removeAll()
    }

    @discardableResult
    private func updateResizeHandles() -> Bool {
        guard let model else { return false }
        var changed = false
        let interactive = !model.isDragging
        let presentation = model.presentationLayout
        var required: Set<String> = []
        func place(_ identifier: String, axis: SpatialResizeAxis, frame: CGRect) {
            required.insert(identifier)
            let handle = handles[identifier] ?? SpatialResizeHandle()
            if handle.superview == nil {
                handles[identifier] = handle
                if dragOverlay.superview === self {
                    addSubview(handle, positioned: .below, relativeTo: dragOverlay)
                } else {
                    addSubview(handle, positioned: .above, relativeTo: nil)
                }
                handle.toolTip = "드래그하여 크기 조절 · 행 경계 더블클릭: 50:50"
                handle.setAccessibilityIdentifier(identifier)
                handle.setAccessibilityRole(.splitter)
                handle.setAccessibilityLabel("창 크기 조절")
                changed = true
            }
            if handle.canvas !== self { handle.canvas = self
                changed = true
            }
            if handle.axis != axis { handle.axis = axis
                changed = true
            }
            if handle.theme != theme { handle.theme = theme
                changed = true
            }
            if handle.isInteractive != interactive { handle.isInteractive = interactive
                changed = true
            }
            if handle.isHidden { handle.isHidden = false
                changed = true
            }
            if handle.frame != frame { handle.frame = frame
                changed = true
            }
        }
        for (column, targetRect) in geometry.columns.enumerated() {
            let slot = presentation.columns.indices.contains(column) ? presentation.columns[column].slots.first?
                .tile : nil
            let rect = slot.flatMap { hosts[$0]?.frame } ?? targetRect
            if column < geometry.columns.count - 1 {
                let colGap = SpatialWorkspaceGeometry.columnGap
                let handleWidth = max(6, colGap)
                place("purlory.tile.column-resize.\(column)", axis: .column(column),
                      frame: CGRect(
                          x: rect.maxX + colGap / 2 - handleWidth / 2,
                          y: targetRect.minY,
                          width: handleWidth,
                          height: targetRect.height
                      ))
            }
            guard presentation.columns.indices.contains(column) else { continue }
            let slots = presentation.columns[column].slots
            for row in 0 ..< max(0, slots.count - 1) {
                if let tile = hosts[slots[row].tile]?.frame ?? geometry.tiles[slots[row].tile] {
                    let rowGap = SpatialWorkspaceGeometry.rowGap
                    let handleHeight = max(6, rowGap)
                    place("purlory.tile.row-resize.\(column).\(row)", axis: .row(column, row),
                          frame: CGRect(
                              x: rect.minX,
                              y: tile.maxY + rowGap / 2 - handleHeight / 2,
                              width: rect.width,
                              height: handleHeight
                          ))
                }
            }
        }
        for identifier in Array(handles.keys) where !required.contains(identifier) {
            handles.removeValue(forKey: identifier)?.removeFromSuperview()
            changed = true
        }
        return changed
    }

    func beginResize(_ axis: SpatialResizeAxis, event: NSEvent) {
        guard let model, !model.isDragging else { return }
        let origin = model.layout
        switch axis {
        case .column(let left):
            guard origin.columns.indices.contains(left + 1) else { return }
            let rightFixed = origin.columns[left].width == nil && origin.columns[left + 1].width != nil
            let target = rightFixed ? left + 1 : left
            resize = Resize(origin: origin, start: convert(event.locationInWindow, from: nil), axis: axis,
                            column: target, startWidth: origin.columns[target].width ?? geometry.columns[target].width,
                            direction: rightFixed ? -1 : 1, height: 0)
        case .row(let column, _):
            guard geometry.columns.indices.contains(column) else { return }
            resize = Resize(origin: origin, start: convert(event.locationInWindow, from: nil), axis: axis,
                            column: column, startWidth: 0, direction: 1, height: geometry.columns[column].height)
        }
    }

    func continueResize(_ event: NSEvent) {
        guard let resize, let model else { return }
        let point = convert(event.locationInWindow, from: nil)
        var value = resize.origin
        switch resize.axis {
        case .column:
            value.setColumnWidth(
                resize.column,
                width: resize.startWidth + (point.x - resize.start.x) * resize.direction
            )
        case .row(let column, let row):
            value.resizeRows(column: column, row: row, delta: point.y - resize.start.y, height: resize.height)
        }
        model.setLayout(value, persist: false)
        layoutTiles()
    }

    func finishResize() {
        guard resize != nil else { return }
        resize = nil
        model?.commit()
    }

    func beginPanelDrag(_ tile: WorkspaceTileID, event: NSEvent, fromNavigator: Bool = false) {
        guard let model, event.buttonNumber == 0 else { return }
        model.cancelDrag()
        stopDragPresentation()
        stopFrameTransitions(finish: false)
        animateLayout = false
        dragSequence &+= 1
        grabbedTile = tile
        grabStart = screenPoint(for: event)
        dragTracking = true
        layoutTiles()
        if !fromNavigator, let id = tile.documentID { model.onActivate?(id) }
        var base = geometry
        for (key, host) in hosts where !host.isHidden {
            base.tiles[key] = host.frame
        }
        for (index, column) in model.presentationLayout.columns.enumerated()
            where base.columns.indices.contains(index) {
            let frames = column.slots.compactMap { base.tiles[$0.tile] }
            if let first = frames.first {
                base.columns[index] = frames.dropFirst().reduce(first) { $0.union($1) }
            }
        }
        base.contentSize = frame.size
        model.beginDrag(
            tile,
            at: canvasPoint(for: event),
            fromNavigator: fromNavigator,
            initialFrame: hosts[tile]?.frame ?? base.tiles[tile],
            baseGeometry: base
        )
        // The source header stays in place as a placeholder; continue tracking at the app
        // boundary, like the HTML's document mousemove/mouseup handlers.
        dragMonitor = NSEvent.addLocalMonitorForEvents(matching: [
            .leftMouseDragged,
            .leftMouseUp,
            .keyDown
        ]) { [weak self] event in
            guard let self, dragTracking else { return event }
            switch event.type {
            case .leftMouseDragged:
                continuePanelDrag(event)
                return nil
            case .leftMouseUp:
                let moved = self.model?.isDragging == true
                finishPanelDrag(event)
                // Let a navigator row finish its ordinary click when no drag began.
                return moved ? nil : event
            case .keyDown where event.keyCode == 53:
                cancelInteraction()
                return nil
            default: return event
            }
        }
    }

    func continuePanelDrag(_ event: NSEvent) {
        guard dragTracking, let model else { return }
        if event.window === window { autoscroll(with: event) }
        let canvasPoint = canvasPoint(for: event)
        if model.isDragging, model.isTabDrop || model.isDocumentListDrop, canvasPoint == model.pointer { return }
        let wasDragging = model.isDragging, previous = model.previewTarget
        let pointer = screenPoint(for: event)
        let beginning = !wasDragging && hypot(pointer.x - grabStart.x, pointer.y - grabStart.y) > 5
        let sourceHost = grabbedTile.flatMap { hosts[$0] }
        let sourceFrame = beginning ? sourceHost.map { screenFrame(of: $0) } : nil
        let sourceImage = beginning && !model.dragFromNavigator && !motionReduced
            ? sourceHost.flatMap { snapshot($0) } : nil
        let baseGeometry = model.baseDragGeometry ?? geometry
        let tabTarget: SpatialDropTarget? = if grabbedTile?.documentID != nil {
            if !model.dragFromNavigator, let navigator = hosts[.navigator], !navigator.isHidden,
               navigator.frame.contains(canvasPoint) {
                .documentList
            } else { tabDropTarget(at: canvasPoint) }
        } else { nil }
        model.updateDrag(to: canvasPoint, geometry: baseGeometry, tabTarget: tabTarget)
        if !wasDragging, model.isDragging {
            NSCursor.closedHand.push()
            draggingCursor = true
            if !model.dragFromNavigator, let host = sourceHost {
                host.alphaValue = 0.35
            }
            if !model.isTabDrop { showDragPill(model.draggedTile, at: pointer)
                positionDragPill(event)
            }
            if !model.dragFromNavigator, !model.isTabDrop, let host = sourceHost, let origin = sourceFrame {
                frameTransitions.removeValue(forKey: ObjectIdentifier(host))
                let width = origin.width * min(0.35, max(0.08, 96 / origin.width))
                let height = origin.height * min(0.28, max(0.06, 36 / origin.height))
                let destination = CGRect(
                    x: pointer.x + 45 - width / 2,
                    y: pointer.y - height / 2,
                    width: width,
                    height: height
                )
                animateTile(host, from: origin, to: destination, duration: 0.12, hidingHost: false, image: sourceImage)
            }
        }
        if model.isDragging {
            updateDocumentListHighlight()
            if !model.isTabDrop, dragPill == nil { showDragPill(model.draggedTile, at: pointer) }
            if model.isTabDrop { dragPill?.orderOut(nil) }
            else { dragPill?.orderFrontRegardless() }
            updateNavigatorDrop(event)
            if previous != model.previewTarget || !wasDragging {
                updateDragOverlay()
            }
            positionDragPill(event)
        }
    }

    private func tabDropTarget(at point: CGPoint) -> SpatialDropTarget? {
        func find(_ view: NSView) -> SpatialManilaTabBarView? {
            (view as? SpatialManilaTabBarView) ?? view.subviews.lazy.compactMap(find).first
        }
        for host in hosts.values where !host.isHidden && host.frame.contains(point) {
            if let bar = find(host), !bar.isHidden, bar.alphaValue > 0,
               let target = bar.dropTarget(at: bar.convert(point, from: self)) { return target }
        }
        return nil
    }

    private func updateDocumentListHighlight() {
        let layer = hosts[.navigator]?.layer
        layer?.borderWidth = model?.isDocumentListDrop == true ? 2 : 0
        layer?.borderColor = theme.novel.cgColor
    }

    @discardableResult
    private func updateDragOverlay() -> Bool {
        guard let model, model.isDragging else {
            var changed = false
            if !dragOverlay.isHidden { dragOverlay.isHidden = true
                changed = true
            }
            if dragOverlay.sourcePlaceholderRect != nil { dragOverlay.sourcePlaceholderRect = nil
                changed = true
            }
            if dragOverlay.indicator != nil { dragOverlay.indicator = nil
                changed = true
            }
            return changed
        }
        var changed = false
        if dragOverlay.superview == nil || subviews.last !== dragOverlay {
            addSubview(dragOverlay, positioned: .above, relativeTo: nil)
            changed = true
        }
        if dragOverlay.frame != bounds { dragOverlay.frame = bounds
            changed = true
        }
        if dragOverlay.theme != theme { dragOverlay.theme = theme
            changed = true
        }
        if dragOverlay.isHidden { dragOverlay.isHidden = false
            changed = true
        }
        let baseGeometry = model.baseDragGeometry ?? geometry
        let placeholderRect: CGRect? = if !model.dragFromNavigator, let dragged = model.draggedTile {
            hosts[dragged]?.frame ?? baseGeometry.tiles[dragged]
        } else {
            nil
        }
        if dragOverlay.sourcePlaceholderRect != placeholderRect {
            dragOverlay.sourcePlaceholderRect = placeholderRect
            changed = true
        }
        let nextIndicator = model.previewTarget.flatMap { baseGeometry.dropIndicator(for: $0) }
        if dragOverlay.indicator != nextIndicator {
            dragOverlay.indicator = nextIndicator
            changed = true
        }
        if changed { dragOverlay.needsDisplay = true }
        return changed
    }

    private weak var navigatorController: ProjectNavigatorController?

    private func updateNavigatorDrop(_ event: NSEvent) {
        guard let model, model.dragFromNavigator, let source = model.draggedTile?.documentID,
              let navigator = hosts[.navigator] else {
            navigatorController?.preview(nil)
            navigatorController = nil
            model?.previewNavigator(nil)
            return
        }
        let windowPoint = window?.convertPoint(fromScreen: screenPoint(for: event)) ?? event.locationInWindow
        if let (owner, destination) = ProjectNavigatorController.destination(
            for: .document(source),
            at: windowPoint,
            in: navigator
        ) {
            if navigatorController !== owner { navigatorController?.preview(nil) }
            navigatorController = owner
            owner.preview(destination)
            model.previewNavigator(.init(source: source, target: source, after: false))
            return
        }
        navigatorController?.preview(nil)
        navigatorController = nil
        func rows(_ view: NSView) -> [SpatialNavigatorDragView] {
            (view as? SpatialNavigatorDragView).map { [$0] } ?? view.subviews.flatMap(rows)
        }
        for row in rows(navigator) where row.documentID != source {
            let point = row.convert(canvasPoint(for: event), from: self)
            if row.bounds.contains(point) {
                model.previewNavigator(.init(source: source, target: row.documentID, after: point.y > row.bounds.midY))
                return
            }
        }
        model.previewNavigator(nil)
    }

    func finishPanelDrag(_ event: NSEvent) {
        guard dragTracking, let model else { return }
        if model.isDragging { continuePanelDrag(event) }
        if model.dragFromNavigator, let source = model.draggedTile?.documentID,
           let owner = navigatorController, let destination = owner.dropIndicator,
           let project = owner.session?.activeProject?.id, let epoch = owner.session?.activationEpoch {
            navigatorController = nil
            owner.preview(nil)
            model.cancelDrag()
            stopDragPresentation()
            owner.performDrop(.document(source), destination: destination, project: project, epoch: epoch)
            animateLayout = true
            layoutTiles()
            return
        }
        if model.dragFromNavigator, model.navigatorDrop == nil,
           let navigator = hosts[.navigator], !navigator.isHidden,
           navigator.frame.contains(canvasPoint(for: event)) {
            navigatorController?.preview(nil)
            navigatorController = nil
            model.cancelDrag()
            stopDragPresentation()
            animateLayout = true
            layoutTiles()
            return
        }
        let tile = model.draggedTile
        let origin = dragPill?.frame
        let sequence = dragSequence
        model.endDrag()
        stopDragPresentation()
        if let tile {
            hosts[tile]?.isHidden = false
            hosts[tile]?.alphaValue = 1
        }
        animateLayout = true
        layoutTiles()
        if let tile, let origin, !motionReduced {
            let project = projectID
            DispatchQueue.main.async { [weak self] in
                guard let self, window != nil, projectID == project, dragSequence == sequence,
                      self.model?.isDragging != true, let host = hosts[tile],
                      let destination = geometry.tiles[tile] else { return }
                frameTransitions.removeValue(forKey: ObjectIdentifier(host))
                targetFrames[tile] = destination
                setFrame(destination, preservingViewportIn: host)
                host.isHidden = false
                host.layoutSubtreeIfNeeded()
                animateTile(host, from: origin, to: screenFrame(of: host), duration: 0.18, hidingHost: true)
            }
        }
    }

    func cancelInteraction() {
        dragSequence &+= 1
        navigatorController?.preview(nil)
        navigatorController = nil
        if let resize { model?.setLayout(resize.origin, persist: false)
            self.resize = nil
        }
        model?.cancelDrag()
        stopDragPresentation()
        for host in hosts.values {
            host.isHidden = false
            host.alphaValue = 1
        }
        animateLayout = true
        layoutTiles()
    }

    private func showDragPill(_ tile: WorkspaceTileID?, at pointer: CGPoint) {
        guard let tile else { return }
        let panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 180, height: 36),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        func header(_ view: NSView) -> SpatialTileHeaderView? {
            (view as? SpatialTileHeaderView) ?? view.subviews.compactMap(header).first
        }
        func tabTitle(_ view: NSView) -> String? {
            if let tab = view as? SpatialManilaTabButton, tab.documentID == tile.documentID { return tab.title }
            return view.subviews.lazy.compactMap(tabTitle).first
        }
        let title = hosts[tile].flatMap(tabTitle) ?? hosts[tile].flatMap(header)?.title.stringValue ?? "원고"
        let symbol: String = switch tile {
        case .navigator: "folder"
        case .characters: "person.2"
        case .narrative: "arrow.triangle.branch"
        case .margin: "sparkles"
        default: "doc.text"
        }
        let label = NSTextField(labelWithString: title)
        label.font = PurloryFonts.ui(11, weight: .medium)
        label.textColor = theme.ink
        label.lineBreakMode = .byTruncatingTail
        let labelWidth = min(160, label.fittingSize.width)
        let panelSize = NSSize(width: labelWidth + 47, height: 36)
        panel.setContentSize(panelSize)
        let contentBounds = panel.contentView?.bounds ?? NSRect(origin: .zero, size: panelSize)
        let surface = NSVisualEffectView(frame: contentBounds)
        surface.wantsLayer = true
        surface.material = .popover
        surface.blendingMode = .behindWindow
        surface.state = .active
        surface.layer?.cornerRadius = 10
        surface.layer?.masksToBounds = true
        surface.layer?.backgroundColor = theme.pill.cgColor
        let icon = NSImageView(frame: .init(x: 13, y: 11, width: 14, height: 14))
        icon.image = WorkspaceIcons.image(symbol)
        icon.contentTintColor = theme.novel
        label.frame = CGRect(x: 34, y: 9, width: labelWidth, height: 18)
        surface.addSubview(icon)
        surface.addSubview(label)
        panel.contentView = surface
        dragPill = panel
        panel.alphaValue = motionReduced ? 0.96 : 0
        panel.setFrameOrigin(.init(x: pointer.x + 12, y: pointer.y - 18))
        panel.orderFrontRegardless()
        if !motionReduced {
            let grow = CABasicAnimation(keyPath: "transform.scale")
            grow.fromValue = 0.65
            grow.toValue = 1
            grow.duration = 0.22
            grow.timingFunction = WorkspaceHTMLStyle.calm
            surface.layer?.add(grow, forKey: "pill.grow")
            WorkspaceHTMLStyle.animate(0.18) { panel.animator().alphaValue = 0.96 }
        }
    }

    private func positionDragPill(_ event: NSEvent) {
        let screen = screenPoint(for: event)
        dragPill?.setFrameOrigin(CGPoint(x: screen.x + 12, y: screen.y - 18))
    }

    private func stopDragPresentation() {
        if let grabbedTile, let host = hosts[grabbedTile] {
            host.alphaValue = 1
        }
        dragTracking = false
        grabbedTile = nil
        hosts[.navigator]?.layer?.borderWidth = 0
        dragOverlay.isHidden = true
        dragOverlay.sourcePlaceholderRect = nil
        dragOverlay.indicator = nil
        if draggingCursor { NSCursor.pop()
            draggingCursor = false
        }
        for transition in transitions {
            transition.host?.alphaValue = 1
            transition.panel.orderOut(nil)
            transition.panel.close()
        }
        transitions.removeAll()
        if let dragMonitor { NSEvent.removeMonitor(dragMonitor)
            self.dragMonitor = nil
        }
        dragPill?.orderOut(nil)
        dragPill?.close()
        dragPill = nil
    }

    private func screenFrame(of host: NSView) -> CGRect {
        window?.convertToScreen(host.convert(host.bounds, to: nil)) ?? .zero
    }

    private func screenPoint(for event: NSEvent) -> CGPoint {
        event.window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
    }

    private func canvasPoint(for event: NSEvent) -> CGPoint {
        guard let window else { return .zero }
        return convert(window.convertPoint(fromScreen: screenPoint(for: event)), from: nil)
    }

    private func snapshot(_ host: NSView) -> NSImage? {
        guard host.bounds.width > 0, host.bounds.height > 0,
              let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let image = NSImage(size: host.bounds.size)
        image.addRepresentation(bitmap)
        return image
    }

    private func animateTile(
        _ host: NSView,
        from origin: CGRect,
        to target: CGRect,
        duration: Double,
        hidingHost: Bool,
        image captured: NSImage? = nil
    ) {
        guard !motionReduced,
              origin.width > 0, target.width > 0, let image = captured ?? snapshot(host) else { return }
        var from = origin
        if hidingHost {
            let width = target.width * min(0.45, max(0.08, origin.width / target.width))
            let height = target.height * min(0.35, max(0.06, origin.height / target.height))
            from = .init(x: origin.midX - width / 2, y: origin.midY - height / 2, width: width, height: height)
        }
        let ghost = NSPanel(
            contentRect: from,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        ghost.isReleasedWhenClosed = false
        ghost.ignoresMouseEvents = true
        ghost.isOpaque = false
        ghost.backgroundColor = .clear
        ghost.level = .floating
        let imageView = NSImageView(frame: CGRect(origin: .zero, size: origin.size))
        imageView.image = image
        imageView.imageScaling = .scaleAxesIndependently
        imageView.wantsLayer = true
        imageView.layer?.masksToBounds = true
        imageView.layer?.cornerRadius = hidingHost ? 0 : 10
        let rounding = CABasicAnimation(keyPath: "cornerRadius")
        rounding.fromValue = hidingHost ? 10 : 0
        rounding.toValue = hidingHost ? 0 : 10
        rounding.duration = duration
        rounding.timingFunction = WorkspaceHTMLStyle.calm
        imageView.layer?.add(rounding, forKey: "tile.rounding")
        ghost.contentView = imageView
        let sequence = dragSequence, project = projectID
        transitions.append((ghost, hidingHost ? host : nil))
        if hidingHost { host.alphaValue = 0
            ghost.alphaValue = 0.45
        } else { ghost.alphaValue = 0.92 }
        ghost.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 1, 0.5, 1)
            ghost.animator().setFrame(target, display: true)
            ghost.animator().alphaValue = hidingHost ? 1 : 0
        } completionHandler: { [weak self, weak host, weak ghost] in
            MainActor.assumeIsolated {
                if hidingHost, let self, self.dragSequence == sequence, self.projectID == project,
                   self.transitions.contains(where: { $0.panel === ghost }) {
                    host?.alphaValue = 1
                }
                ghost?.orderOut(nil)
                ghost?.close()
                self?.transitions.removeAll { $0.panel === ghost }
            }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            stopFrameTransitions()
            model?.cancelDrag()
            stopDragPresentation()
            if let wakeMonitor { NSEvent.removeMonitor(wakeMonitor)
                self.wakeMonitor = nil
            }
            if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver)
                self.scrollObserver = nil
            }
            if let windowResignObserver { NotificationCenter.default.removeObserver(windowResignObserver)
                self.windowResignObserver = nil
            }
        } else if wakeMonitor == nil {
            window?.acceptsMouseMovedEvents = true
            wakeMonitor = NSEvent.addLocalMonitorForEvents(matching: [
                .mouseMoved,
                .leftMouseDown
            ]) { [weak self] event in
                if let self, event.window === self.window {
                    model?
                        .notePointer(at: window?.convertPoint(toScreen: event.locationInWindow) ?? event
                            .locationInWindow)
                    if event.type == .leftMouseDown {
                        model?.whisperTyping = false
                        let point = convert(event.locationInWindow, from: nil)
                        if visibleRect.contains(point) {
                            var hit = hitTest(point)
                            while let view = hit, !(view is WorkspacePouchView) {
                                hit = view.superview
                            }
                            if hit == nil {
                                let tile = hosts.first { !$0.value.isHidden && $0.value.frame.contains(point) }?.key
                                model?.selectTile(tile)
                            }
                        }
                    }
                }
                return event
            }
            if let clip = enclosingScrollView?.contentView {
                clip.postsBoundsChangedNotifications = true
                scrollObserver = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification,
                                                                        object: clip, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        if self.dragTracking, let model = self.model, model.isDragging, let window = self.window {
                            let mouseInWindow = window.convertPoint(fromScreen: NSEvent.mouseLocation)
                            let canvasPt = self.convert(mouseInWindow, from: nil)
                            let baseGeom = model.baseDragGeometry ?? self.geometry
                            let tabTarget: SpatialDropTarget? = if self.grabbedTile?.documentID != nil {
                                if !model.dragFromNavigator, let nav = self.hosts[.navigator], !nav.isHidden,
                                   nav.frame.contains(canvasPt) {
                                    .documentList
                                } else {
                                    self.tabDropTarget(at: canvasPt)
                                }
                            } else {
                                nil
                            }
                            model.updateDrag(to: canvasPt, geometry: baseGeom, tabTarget: tabTarget)
                            self.updateDragOverlay()
                        }
                        self.model?.pouchGeometryDidChange?()
                    }
                }
            }
            if let window {
                windowResignObserver = NotificationCenter.default.addObserver(
                    forName: NSWindow.didResignKeyNotification,
                    object: window,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, self.dragTracking else { return }
                        self.cancelInteraction()
                    }
                }
            }
        }
    }

    func pouchPlacement() -> WorkspacePouchPlacement? {
        guard let button = model?.pouchAnchor, button.window === window else { return nil }
        let measured = model?.pouchContentHeight ?? 0
        let height: CGFloat
        if let section = model?.pouchSection {
            let contentHeight = measured > 0 ? measured : WorkspacePouchStyle.estimatedContentHeight(for: section)
            height = max(80, contentHeight + WorkspacePouchStyle.bodyInsets)
        } else {
            height = 0
        }
        var anchor = button.convert(button.bounds, to: self)
        if anchor.maxX <= visibleRect.minX {
            // Left capsule rail anchor opens the toolbox card cleanly beside the rail inside the canvas.
            let clampedY = max(visibleRect.minY + 8, min(anchor.minY, max(visibleRect.minY + 8, visibleRect.maxY - 36)))
            anchor = CGRect(x: visibleRect.minX + 8, y: clampedY, width: 28, height: 28)
        } else if let index = model?.pouchController?.index, index.isExpanded, index.geometry?.opensInward == true {
            // Keep the detail card beside the rail when the display edge makes it open inward,
            // clamped inside the visible canvas when anchored at the left rail edge.
            anchor.origin.x = max(visibleRect.minX + 8, anchor.origin.x - 84)
        }
        return WorkspacePouchPlacement(anchor: anchor, visible: visibleRect, toolHeight: height)
    }

    func header(for tile: WorkspaceTileID) -> SpatialTileHeaderView? {
        func find(_ view: NSView) -> SpatialTileHeaderView? {
            if let header = view as? SpatialTileHeaderView { return header }
            for child in view.subviews {
                if let header = find(child) { return header }
            }
            return nil
        }
        return hosts[tile].flatMap(find)
    }
}

final class SpatialDragIndicatorOverlayView: NSView {
    var theme: PurloryTheme = .light
    var sourcePlaceholderRect: CGRect?
    var indicator: SpatialWorkspaceGeometry.DropIndicator?
    override var isFlipped: Bool {
        true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        if let rect = sourcePlaceholderRect {
            let path = NSBezierPath(rect: rect.insetBy(dx: 1, dy: 1))
            let pattern: [CGFloat] = [5, 4]
            path.setLineDash(pattern, count: pattern.count, phase: 0)
            path.lineWidth = 1.5
            theme.sepStrong.withAlphaComponent(0.75).setStroke()
            path.stroke()
        }
        guard let indicator else { return }
        switch indicator {
        case .line(let rect):
            let path = NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5)
            theme.novel.setFill()
            path.fill()
        case .groupHighlight(let rect):
            let highlight = rect.insetBy(dx: 1, dy: 1)
            let path = NSBezierPath(rect: highlight)
            theme.novel.withAlphaComponent(0.08).setFill()
            path.fill()
            path.lineWidth = 2
            theme.novel.setStroke()
            path.stroke()
        }
    }
}

struct SpatialDocumentTile: View {
    @Bindable var session: ProjectSession
    let requests: ProjectEditorRequests
    @Bindable var completion: CompletionController
    @Bindable var model: SpatialWorkspaceController
    let documentID: WritingDocumentID
    let theme: PurloryTheme
    var editorBridge: ProjectEditorBridge?
    let positionStore: WritingPositionStore
    @AppStorage(PurloryUserDefaultsKeys.chromeHidden) private var chromeHidden = false
    @State private var longParagraphOpen = false

    private var isActiveTile: Bool {
        model.selectedTile == nil ? session.selectedDocumentID == documentID : model
            .selectedTile == .document(documentID)
    }

    var body: some View {
        let active = isActiveTile
        let paperSurface = active ? theme.editorSurface : theme.inactiveEditorSurface
        let canvasSurface = active ? theme.editorSurfaceC : theme.inactiveEditorSurfaceC
        VStack(spacing: 0) {
            documentHeader.opacity(chromeHidden ? 0 : 1).allowsHitTesting(!chromeHidden)
            EditorPane(projectSession: session, editorRequests: requests, completion: completion,
                       settings: completion.settings, theme: theme, editorBridge: editorBridge,
                       positionStore: positionStore, documentID: documentID, showsChrome: false,
                       canvasSurface: canvasSurface)
            SpatialDocumentFooterBar(
                session: session,
                requests: requests,
                completion: completion,
                model: model,
                documentID: documentID,
                theme: theme,
                chromeHidden: chromeHidden,
                longParagraphOpen: $longParagraphOpen
            )
        }
        .background(WorkspacePaperSurface(theme: theme, surface: paperSurface, cornerRadius: PurloryRadius.paper))
        .overlay(
            RoundedRectangle(cornerRadius: PurloryRadius.paper, style: .continuous)
                .strokeBorder(theme.paperRimC, lineWidth: 1)
                .allowsHitTesting(false)
        )
        .shadow(color: .black.opacity(theme.isDark ? 0.24 : 0.055), radius: 12, y: 2)
        .animation(WorkspaceHTMLStyle.animation(0.16), value: active)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("purlory.document-tile.\(documentID.rawValue.uuidString)")
    }

    private var slotTabCount: Int {
        model.layout.slot(containing: .document(documentID))?.tabs.count ?? 1
    }

    @ViewBuilder
    private var documentHeader: some View {
        let needsTrafficLightClearance = !model.layout.contains(.navigator)
            && (model.layout.columns.first?.slots.contains { $0.tile == .document(documentID) } == true)
        if slotTabCount > 1 {
            SpatialManilaTabBar(
                session: session,
                model: model,
                documentID: documentID,
                theme: theme,
                leadingInset: needsTrafficLightClearance ? 86 : 0,
                showNavigator: needsTrafficLightClearance ? {
                    model.toggle(.navigator)
                    requests.focusEditor()
                } : nil
            )
            .frame(height: SpatialManilaTabBarView.height)
        } else {
            // Stitch 03.png / 08.png minimal opaque sheet header: breadcrumb + search / focus / more.
            let projectTitle = session.projectPresentation?.title ?? "프로젝트"
            let docTitle = session.documentPresentation(documentID)?.title ?? "제목 없음"
            let focusActive = model.focusDimming
            HStack(spacing: 10) {
                if !model.layout.contains(.navigator) {
                    Button {
                        model.toggle(.navigator)
                        requests.focusEditor()
                    } label: {
                        Image(systemName: "sidebar.left")
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 26, height: 24)
                    }
                    .buttonStyle(WorkspacePillButtonStyle(theme: theme))
                    .help("문서 목록 보이기")
                    .accessibilityLabel("문서 목록 보이기")
                }

                HStack(spacing: 6) {
                    Text(projectTitle)
                        .foregroundStyle(theme.workspaceMutedC)
                    Text("/")
                        .foregroundStyle(theme.workspaceMutedC.opacity(0.6))
                    Text(docTitle.isEmpty ? "제목 없음" : docTitle)
                        .foregroundStyle(focusActive ? theme.inkC : theme.ink2C)
                }
                .purloryUIFont(12, .medium)
                .lineLimit(1)
                .opacity(model.whisperTyping ? 0.25 : 0.92)
                .animation(WorkspaceHTMLStyle.animation(WorkspaceHTMLStyle.quickDuration), value: model.whisperTyping)
                .background(
                    WorkspaceAccessibilityProbe(
                        identifier: "purlory.binder.tab.\(documentID.rawValue.uuidString)",
                        label: docTitle.isEmpty ? "제목 없음" : docTitle,
                        value: "1",
                        role: .radioButton
                    )
                )

                Spacer(minLength: 12)

                if focusActive {
                    Text("FOCUS · LOCAL GHOST \(completion.settings.autocompleteEnabled ? "ON" : "OFF")")
                        .font(PurloryFonts.monoUI(9.5, .medium))
                        .foregroundStyle(theme.workspaceMutedC)
                        .padding(.trailing, 4)
                }

                Button {
                    model.openSearch()
                } label: {
                    HStack(spacing: 5) {
                        Text("검색")
                            .purloryUIFont(12, .medium)
                        Text("⌘F")
                            .font(PurloryFonts.monoUI(10))
                            .foregroundStyle(theme.workspaceMutedC)
                    }
                    .foregroundStyle(theme.ink2C)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(model.layout.contains(.search) ? theme.activeBgC : .clear, in: Capsule())
                }
                .buttonStyle(WorkspacePillButtonStyle(theme: theme))
                .accessibilityIdentifier("purlory.source-search.show")

                if model.typewriter {
                    WorkspaceActionButton(
                        identifier: "purlory.binder.typewriter",
                        label: "타자기 모드",
                        symbol: "align.vertical.center",
                        theme: theme,
                        selected: true
                    ) {
                        model.typewriter.toggle()
                        requests.focusEditor()
                    }
                    .frame(width: 26, height: 26)
                    .background(theme.activeBgC, in: Capsule())
                } else {
                    WorkspaceActionButton(
                        identifier: "purlory.binder.typewriter",
                        label: "타자기 모드",
                        symbol: "align.vertical.center",
                        theme: theme,
                        selected: false
                    ) {
                        model.typewriter.toggle()
                        requests.focusEditor()
                    }
                    .frame(width: 0, height: 0)
                    .opacity(0.001)
                }

                Button {
                    model.focusDimming.toggle()
                    requests.focusEditor()
                } label: {
                    Text(focusActive ? "집중 종료" : "집중 집필")
                        .purloryUIFont(12, .medium)
                        .foregroundStyle(focusActive ? theme.selectedRowInkC : theme.ink2C)
                        .padding(.horizontal, 11)
                        .frame(height: 26)
                        .background(focusActive ? theme.activeBgC : .clear, in: Capsule())
                }
                .buttonStyle(WorkspacePillButtonStyle(theme: theme))
                .background(
                    WorkspaceActionButton(
                        identifier: "purlory.binder.focus",
                        label: focusActive ? "집중 종료" : "집중 집필",
                        symbol: "circle.lefthalf.filled",
                        theme: theme,
                        selected: focusActive
                    ) {
                        model.focusDimming.toggle()
                        requests.focusEditor()
                    }
                    .opacity(0.001)
                )

                Button {
                    requests.pouch?.toggleTools()
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(theme.ink2C)
                        .frame(width: 28, height: 26)
                        .background(model.pouchSection != nil ? theme.activeBgC : .clear, in: Capsule())
                }
                .buttonStyle(WorkspacePillButtonStyle(theme: theme))
                .help("집필 도구")
                .accessibilityLabel("집필 도구")
            }
            .padding(.leading, needsTrafficLightClearance ? 86 : 24)
            .padding(.trailing, 24)
            .frame(height: 44)
            .contentShape(Rectangle())
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("purlory.binder.tabs")
        }
    }
}

private struct SpatialDocumentFooterBar: View {
    @Bindable var session: ProjectSession
    let requests: ProjectEditorRequests
    @Bindable var completion: CompletionController
    @Bindable var model: SpatialWorkspaceController
    let documentID: WritingDocumentID
    let theme: PurloryTheme
    let chromeHidden: Bool
    @Binding var longParagraphOpen: Bool
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @State private var hoveringStats = false
    @State private var statsRevision = 0
    private var quietChrome: Bool {
        model.whisperTyping || chromeHidden
    }

    private var increaseContrast: Bool {
        colorSchemeContrast == .increased || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }

    var body: some View {
        let isActive = session.selectedDocumentID == documentID
        let stats = statistics
        HStack(spacing: 8) {
            if isActive && completion.longParagraph.count > 0 { // swiftlint:disable:this empty_count
                Button { longParagraphOpen.toggle() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "bolt.horizontal")
                            .font(.system(size: 9, weight: .semibold))
                        Text("긴 문단 \(completion.longParagraph.count)")
                            .font(PurloryFonts.monoUI(9))
                    }
                    .foregroundStyle(theme.novelC)
                    .padding(.vertical, 2)
                    .padding(.horizontal, 6)
                    .background(Capsule().fill(theme.novelBgC))
                }
                .buttonStyle(.plain)
                .help("긴 문단이 있어 입력이 느려질 수 있어요")
                .popover(isPresented: $longParagraphOpen, arrowEdge: .top) {
                    LongParagraphNotice(completion: completion, theme: theme, onDismiss: { longParagraphOpen = false })
                }
            }
            if isActive && session.savePhase == .failed {
                Button {
                    Task { try? await session.flush() }
                } label: {
                    Text("저장 실패 · 재시도")
                        .font(PurloryFonts.monoUI(9.5))
                        .foregroundStyle(theme.dangerC)
                }
                .buttonStyle(.plain)
                .help(session.lastErrorMessage ?? "프로젝트를 저장하지 못했습니다.")
            } else if isActive, let notice = session.lastErrorMessage {
                Text(notice)
                    .font(PurloryFonts.monoUI(9.5))
                    .foregroundStyle(theme.blueC)
                    .lineLimit(1)
            } else if isActive {
                Text(session.savePhase == .saving ? "저장 중…" : "이 Mac에 저장됨")
                    .font(PurloryFonts.uiFont(11, .regular))
                    .foregroundStyle(theme.workspaceMutedC)
                    .lineLimit(1)
            }
            if isActive, case .failed(let msg) = completion.engineState, completion.settings.autocompleteEnabled {
                Button {
                    completion.retryEngineLoad()
                } label: {
                    Text("자동완성 재시도")
                        .font(PurloryFonts.monoUI(9.5))
                        .foregroundStyle(theme.dangerC)
                }
                .buttonStyle(.plain)
                .help(msg)
            }
            Spacer(minLength: 8)
            if hoveringStats { Text(stats.detail).font(PurloryFonts.monoUI(9)).fixedSize() }
            if hasExplicitGoal || hoveringStats {
                Circle().stroke(
                    stats.progress > 0 ? theme.sepC : theme.sepStrongC,
                    lineWidth: stats.progress > 0 ? 1.5 : 1
                ).overlay {
                    Circle().trim(from: 0, to: stats.progress).stroke(
                        theme.novelC,
                        style: StrokeStyle(lineWidth: 1.5, lineCap: .round)
                    ).rotationEffect(.degrees(-90))
                }.frame(width: 11, height: 11).accessibilityLabel("집필 목표 \(Int(stats.progress * 100))퍼센트")
            }
            Text("\(stats.characters.formatted())자").font(PurloryFonts.monoUI(10.5)).fixedSize()
        }
        .foregroundStyle(hoveringStats ? theme
            .footerInkHoverC : (increaseContrast ? theme.footerInkC : theme.workspaceMutedC))
        .padding(.horizontal, 24)
        .frame(height: 36)
        .contentShape(Rectangle())
        .opacity(quietChrome ? 0 : (hoveringStats || increaseContrast ? 1.0 : 0.72))
        .allowsHitTesting(!quietChrome)
        .onHover { hoveringStats = $0 }
        .help(stats.detail)
        .animation(WorkspaceHTMLStyle.animation(0.24), value: hoveringStats)
        .animation(WorkspaceHTMLStyle.animation(0.12), value: quietChrome)
        .task { await Task.yield()
            statsRevision += 1
        }
    }

    private var hasExplicitGoal: Bool {
        session.presentationPreferences.integer(forKey: "purlory.writing-goal.\(documentID.rawValue.uuidString)") > 0
    }

    private var statistics: WorkspaceWritingStatistics {
        _ = statsRevision
        let goal = session.presentationPreferences
            .integer(forKey: "purlory.writing-goal.\(documentID.rawValue.uuidString)")
        let key = session.projectPresentation.map { ProjectDocumentKey(projectID: $0.id, documentID: documentID) }
        if !quietChrome { _ = session.activeProject }
        if let editor = key.flatMap({ requests.editor(for: $0) }) {
            return editor.writingStatistics(goal: goal)
        }
        if let source = (quietChrome ? session.documentPresentation(documentID) : session.document(documentID))?
            .source {
            return WorkspaceWritingStatistics(source: source, goal: goal)
        }
        return WorkspaceWritingStatistics(characters: 0, paragraphs: 1, goal: goal)
    }
}
