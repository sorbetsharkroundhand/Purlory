import AppKit
import PurloryDocumentEngine
import PurloryFoundation
import PurloryInference
import QuartzCore
import SwiftUI

struct SpatialWorkspaceCanvas: NSViewRepresentable {
    @Bindable var model: SpatialWorkspaceController
    let theme: PurloryTheme
    var miniRail: (() -> AnyView)?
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
        if view.canvas.updateHosts(content: content, miniRail: miniRail) {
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
    private var geometryLeadingReserve: CGFloat = 0
    private var newTiles: Set<WorkspaceTileID> = []
    private var targetFrames: [WorkspaceTileID: CGRect] = [:]
    private weak var exitingNavigator: NSView?
    private var exitingNavigatorStartWidth: CGFloat = 254

    // Unified single-clock Stitch `#mini-rail` host (exact Stitch DOM order: #binder-sidebar -> #mini-rail -> stage).
    private var miniRailHost: NSHostingView<AnyView>?
    private var lastShowsMiniRail: Bool?
    private var miniRailWidth: CGFloat = 0
    private var miniRailMargin: CGFloat = 0
    private var miniRailTranslateX: CGFloat = -12
    private var miniRailAlpha: CGFloat = 0
    private var editorsInLiveReflow = false

    private struct MiniRailTransition {
        let fromWidth: CGFloat
        let toWidth: CGFloat
        let fromMargin: CGFloat
        let toMargin: CGFloat
        let fromTranslateX: CGFloat
        let toTranslateX: CGFloat
        let fromAlpha: CGFloat
        let toAlpha: CGFloat
        let started: Double
    }

    private var miniRailTransition: MiniRailTransition?

    private enum FrameMotion {
        /// Exact Stitch `--ease: cubic-bezier(0.22, 1, 0.36, 1)` ease-out curve.
        case stitchBezier(from: CGRect, started: Double, duration: Double, translateDuration: Double)
        /// Analytic critical damping used when reversing or retargeting an in-flight motion
        /// so velocity carries smoothly before gently reversing.
        case spring(WorkspaceSpringRect, updated: Double)
    }

    private struct FrameTransition {
        let view: NSView
        var target: CGRect
        var motion: FrameMotion
        let started: Double
        let alphaDuration: Double
        let startAlpha: CGFloat
        let targetAlpha: CGFloat
        let hideOnComplete: Bool
        let remove: Bool
        let clipsWhileTransitioning: Bool
    }

    // The resolved SwiftUI preference owns motion policy. The clock seam permits
    // deterministic geometry checks without depending on runner display cadence.
    var frameAnimationTime: () -> Double = { ProcessInfo.processInfo.systemUptime }
    private var frameTransitions: [ObjectIdentifier: FrameTransition] = [:]
    private var frameTimer: WorkspaceDisplayClock?
    private var dragMonitor: Any?
    private var dragTracking = false
    private weak var lockedWindow: NSWindow?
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
    func updateHosts(content: (WorkspaceTileID) -> AnyView, miniRail: (() -> AnyView)? = nil) -> Bool {
        guard let model else { return false }
        var changed = viewport == .zero
        if projectID != model.projectID {
            stopFrameTransitions()
            resize = nil
            for host in hosts.values {
                host.removeFromSuperview()
            }
            hosts.removeAll()
            miniRailHost?.removeFromSuperview()
            miniRailHost = nil
            lastShowsMiniRail = nil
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

        // Sync Stitch `#mini-rail` host on the exact same clock as `#binder-sidebar` and paper sheets.
        let showsMiniRail = miniRail != nil && model.showsMiniRail
        if let miniRail {
            if let existing = miniRailHost {
                if updateExisting { existing.rootView = miniRail() }
            } else {
                let host = NSHostingView(rootView: miniRail())
                host.sizingOptions = []
                host.wantsLayer = true
                host.layer?.masksToBounds = true
                host.layer?.cornerRadius = 0
                host.isHidden = !showsMiniRail
                host.alphaValue = showsMiniRail ? 1 : 0
                miniRailHost = host
                if let firstHandle = handles.values.first(where: { $0.superview === self }) {
                    addSubview(host, positioned: .below, relativeTo: firstHandle)
                } else {
                    addSubview(host)
                }
                changed = true
            }
        }
        let miniRailChanged = lastShowsMiniRail != showsMiniRail
        if miniRailChanged {
            let animateMiniRail = lastShowsMiniRail != nil && !motionReduced && resize == nil
            lastShowsMiniRail = showsMiniRail
            if animateMiniRail {
                miniRailTransition = MiniRailTransition(
                    fromWidth: miniRailWidth,
                    toWidth: showsMiniRail ? WorkspaceMiniRailView.width : 0,
                    fromMargin: miniRailMargin,
                    toMargin: showsMiniRail ? WorkspaceMiniRailView.marginRight : 0,
                    fromTranslateX: miniRailTranslateX,
                    toTranslateX: showsMiniRail ? 0 : -12,
                    fromAlpha: miniRailAlpha,
                    toAlpha: showsMiniRail ? 1 : 0,
                    started: frameAnimationTime()
                )
                ensureFrameTimerRunning()
            } else {
                miniRailTransition = nil
                miniRailWidth = showsMiniRail ? WorkspaceMiniRailView.width : 0
                miniRailMargin = showsMiniRail ? WorkspaceMiniRailView.marginRight : 0
                miniRailTranslateX = showsMiniRail ? 0 : -12
                miniRailAlpha = showsMiniRail ? 1 : 0
            }
            changed = true
        }

        let nextLayout = model.presentationLayout
        let layoutChanged = lastLayout != nextLayout
        if layoutChanged { changed = true }
        animateLayout = (lastLayout != nil && (layoutChanged || miniRailChanged)) && resize == nil
        lastLayout = nextLayout
        var retained = Set(model.retainedTiles)
        retained.formUnion(model.layout.allTiles)
        if let dragged = model.draggedTile { retained.insert(dragged) }
        for key in Array(hosts.keys) where !retained.contains(key) {
            guard let host = hosts.removeValue(forKey: key) else { continue }
            targetFrames.removeValue(forKey: key)
            if key == .navigator, animateLayout, !motionReduced, !host.isHidden {
                // Stitch `#binder-sidebar` collapse: width 254->0 (240ms --ease), opacity 1->0 (180ms), translate -12px
                // (260ms).
                if let previousExiting = exitingNavigator, previousExiting !== host {
                    frameTransitions.removeValue(forKey: ObjectIdentifier(previousExiting))
                    previousExiting.removeFromSuperview()
                }
                exitingNavigator = host
                exitingNavigatorStartWidth = max(1, host.frame.width)
                let collapsedRect = CGRect(
                    x: host.frame.minX - 12,
                    y: host.frame.minY,
                    width: 0,
                    height: host.frame.height
                )
                transition(
                    host,
                    to: collapsedRect,
                    duration: WorkspaceHTMLStyle.sidebarDuration,
                    translateDuration: WorkspaceHTMLStyle.sidebarTranslateDuration,
                    alphaDuration: WorkspaceHTMLStyle.surfaceInDuration,
                    targetAlpha: 0,
                    hideOnComplete: true,
                    remove: true,
                    clipsWhileTransitioning: true
                )
            } else {
                frameTransitions.removeValue(forKey: ObjectIdentifier(host))
                host.removeFromSuperview()
            }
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
            || miniRailTransition != nil
            || !dragOverlay.isHidden
        if needsLayoutPass, layoutTiles() { changed = true }
        return changed
    }

    private func currentSidebarSlotExtent() -> CGFloat {
        if let exiting = exitingNavigator, let active = frameTransitions[ObjectIdentifier(exiting)] {
            let ratio = max(0, min(1, exiting.frame.width / max(1, exitingNavigatorStartWidth)))
            return exiting.frame.width + SpatialWorkspaceGeometry.columnGap * ratio + (active.remove ? 0 : 0)
        }
        if let nav = hosts[.navigator], !nav.isHidden {
            let targetW = geometry.tiles[.navigator]?.width ?? max(1, nav.frame.width)
            let ratio = max(0, min(1, nav.frame.width / max(1, targetW)))
            return nav.frame.width + SpatialWorkspaceGeometry.columnGap * ratio
        }
        return 0
    }

    private func positionMiniRailHost() {
        guard let miniRailHost else { return }
        let sidebarExtent = currentSidebarSlotExtent()
        if miniRailWidth > 0.1 || miniRailAlpha > 0.001 {
            miniRailHost.isHidden = false
            miniRailHost.alphaValue = miniRailAlpha
            miniRailHost.layer?.masksToBounds = miniRailWidth < WorkspaceMiniRailView.width - 0.5
            let targetFrame = CGRect(
                x: sidebarExtent + miniRailTranslateX,
                y: 0,
                width: max(0, miniRailWidth),
                height: max(0, viewport.height)
            )
            if miniRailHost.frame != targetFrame {
                miniRailHost.frame = targetFrame
            }
        } else {
            miniRailHost.isHidden = true
            miniRailHost.alphaValue = 0
            miniRailHost.layer?.masksToBounds = true
            miniRailHost.frame = CGRect(x: sidebarExtent - 12, y: 0, width: 0, height: max(0, viewport.height))
        }
    }

    private func setEditorsLiveReflowAnimating(_ active: Bool) {
        guard editorsInLiveReflow != active else { return }
        editorsInLiveReflow = active
        func walk(_ view: NSView) {
            if let editor = view as? BlockTextView {
                editor.isLiveReflowAnimating = active
                return
            }
            for child in view.subviews {
                walk(child)
            }
        }
        for host in hosts.values {
            walk(host)
        }
    }

    private func ensureFrameTimerRunning() {
        setEditorsLiveReflowAnimating(true)
        guard frameTimer == nil else { return }
        frameTimer = WorkspaceDisplayClock(view: self) { [weak self] in
            guard let self else { return false }
            stepFrames()
            return !frameTransitions.isEmpty || miniRailTransition != nil
        }
    }

    @discardableResult
    func layoutTiles() -> Bool {
        guard let model, viewport.width > 0, viewport.height > 0 else { return false }
        var didMutate = false
        let settledReserve: CGFloat = (miniRailHost != nil && model.showsMiniRail)
            ? WorkspaceMiniRailView.totalReserve
            : 0
        let presentation = model.presentationLayout
        if geometryLayout != presentation || geometryViewport != viewport ||
            abs(geometryLeadingReserve - settledReserve) > 0.5 {
            geometry = SpatialWorkspaceGeometry(
                layout: presentation,
                viewport: viewport,
                leadingReserve: settledReserve
            )
            geometryLayout = presentation
            geometryViewport = viewport
            geometryLeadingReserve = settledReserve
            _ = updateContentSize()
            didMutate = true
        }
        positionMiniRailHost()
        let cornerRadius: CGFloat = 0
        for (tile, host) in hosts {
            let hostKey = ObjectIdentifier(host)
            if let layer = host.layer, layer.cornerRadius != cornerRadius {
                layer.cornerRadius = cornerRadius
                didMutate = true
            }
            let wasHidden = host.isHidden
            let nowHidden = geometry.tiles[tile] == nil
            if nowHidden {
                if var active = frameTransitions[hostKey], active.hideOnComplete, !motionReduced {
                    if abs(active.target.height - geometry.contentSize.height) > 0.5 {
                        active.target.size.height = geometry.contentSize.height
                        frameTransitions[hostKey] = active
                    }
                    continue
                }
                if !wasHidden, tile == .navigator, animateLayout, !motionReduced {
                    let collapsedRect = CGRect(
                        x: host.frame.minX - 12,
                        y: host.frame.minY,
                        width: 0,
                        height: host.frame.height
                    )
                    targetFrames.removeValue(forKey: tile)
                    host.layer?.masksToBounds = true
                    transition(
                        host,
                        to: collapsedRect,
                        duration: WorkspaceHTMLStyle.sidebarDuration,
                        translateDuration: WorkspaceHTMLStyle.sidebarTranslateDuration,
                        alphaDuration: WorkspaceHTMLStyle.surfaceInDuration,
                        targetAlpha: 0,
                        hideOnComplete: true,
                        clipsWhileTransitioning: true
                    )
                    didMutate = true
                } else {
                    if !wasHidden {
                        host.isHidden = true
                        host.alphaValue = 1
                        host.layer?.masksToBounds = false
                        didMutate = true
                    }
                    if frameTransitions.removeValue(forKey: hostKey) != nil {
                        didMutate = true
                    }
                }
                continue
            }
            guard let rect = geometry.tiles[tile] else { continue }
            if wasHidden {
                host.isHidden = false
                didMutate = true
                if frameTransitions.removeValue(forKey: hostKey) != nil {
                    didMutate = true
                }
                if tile == .navigator, animateLayout, !motionReduced {
                    let startRect = CGRect(x: rect.minX - 12, y: rect.minY, width: 0, height: rect.height)
                    host.layer?.masksToBounds = true
                    _ = setFrame(startRect, preservingViewportIn: host)
                    host.alphaValue = 0
                    targetFrames[tile] = rect
                    transition(
                        host,
                        to: rect,
                        duration: WorkspaceHTMLStyle.sidebarDuration,
                        translateDuration: WorkspaceHTMLStyle.sidebarTranslateDuration,
                        alphaDuration: WorkspaceHTMLStyle.surfaceInDuration,
                        targetAlpha: 1,
                        clipsWhileTransitioning: true
                    )
                    continue
                } else {
                    host.alphaValue = 1
                    host.layer?.masksToBounds = false
                    if setFrame(rect, preservingViewportIn: host) {
                        didMutate = true
                    }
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
                    if tile == .navigator {
                        // Stitch `#binder-sidebar` expand: smoothly widen 0->254 (240ms --ease), fade 0->1 (180ms),
                        // slide -12->0.
                        var startWidth: CGFloat = 0
                        var startAlpha: CGFloat = 0
                        var startX = rect.minX - 12
                        if let exiting = exitingNavigator {
                            startWidth = max(0, exiting.frame.width)
                            startAlpha = exiting.alphaValue
                            startX = exiting.frame.minX
                            frameTransitions.removeValue(forKey: ObjectIdentifier(exiting))
                            exiting.removeFromSuperview()
                            exitingNavigator = nil
                        }
                        host.layer?.masksToBounds = true
                        _ = setFrame(
                            CGRect(x: startX, y: rect.minY, width: startWidth, height: rect.height),
                            preservingViewportIn: host
                        )
                        host.alphaValue = startAlpha
                    } else {
                        _ = setFrame(rect, preservingViewportIn: host)
                        if tile.documentID != nil {
                            WorkspaceHTMLStyle.animateInkIn(host.layer)
                        } else {
                            WorkspaceHTMLStyle.animateToolIn(host.layer, fromOffsetX: 12)
                        }
                    }
                }
                let isMiniRailOnly = !model.layout
                    .contains(.navigator) && exitingNavigator == nil && miniRailTransition != nil
                let tileDuration = isMiniRailOnly ? WorkspaceHTMLStyle.miniRailDuration : WorkspaceHTMLStyle
                    .sidebarDuration
                transition(
                    host,
                    to: rect,
                    duration: tileDuration,
                    translateDuration: tile == .navigator ? WorkspaceHTMLStyle.sidebarTranslateDuration : tileDuration,
                    alphaDuration: WorkspaceHTMLStyle.surfaceInDuration,
                    targetAlpha: 1,
                    clipsWhileTransitioning: tile == .navigator
                )
            } else if !motionReduced, resize == nil, var active = frameTransitions[hostKey] {
                active.target = rect
                frameTransitions[hostKey] = active
            } else {
                frameTransitions.removeValue(forKey: hostKey)
                host.alphaValue = 1
                host.layer?.masksToBounds = false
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

    private func transition(
        _ view: NSView,
        to target: CGRect,
        duration: Double = WorkspaceHTMLStyle.sidebarDuration,
        translateDuration: Double? = nil,
        alphaDuration: Double = WorkspaceHTMLStyle.surfaceInDuration,
        targetAlpha: CGFloat = 1,
        hideOnComplete: Bool = false,
        remove: Bool = false,
        clipsWhileTransitioning: Bool = false
    ) {
        let key = ObjectIdentifier(view)
        let now = frameAnimationTime()
        let xDuration = max(0.01, translateDuration ?? duration)
        let motion: FrameMotion
        if let existing = frameTransitions[key], !existing.hideOnComplete, !hideOnComplete {
            // Mid-flight layout retargeting: carry the exact instantaneous velocity into a
            // critically damped spring so rapid reversals glide instead of jerking.
            switch existing.motion {
            case .spring(var spring, _):
                spring.frame = view.frame
                motion = .spring(spring, updated: now)
            case .stitchBezier(let from, let started, let prevDuration, _):
                let elapsed = max(0, now - started)
                let raw = min(1, elapsed / max(0.01, prevDuration))
                let eps = 0.002
                let r0 = max(0, raw - eps)
                let r1 = min(1, raw + eps)
                let dpdt = (WorkspaceHTMLStyle.progress(r1) - WorkspaceHTMLStyle.progress(r0))
                    / CGFloat(max(0.0001, (r1 - r0) * max(0.01, prevDuration)))
                let velocity = (
                    x: (existing.target.minX - from.minX) * dpdt,
                    y: (existing.target.minY - from.minY) * dpdt,
                    width: (existing.target.width - from.width) * dpdt,
                    height: (existing.target.height - from.height) * dpdt
                )
                motion = .spring(WorkspaceSpringRect(frame: view.frame, velocity: velocity), updated: now)
            }
        } else {
            motion = .stitchBezier(
                from: view.frame,
                started: now,
                duration: max(0.01, duration),
                translateDuration: xDuration
            )
        }
        if clipsWhileTransitioning { view.layer?.masksToBounds = true }
        frameTransitions[key] = .init(
            view: view,
            target: target,
            motion: motion,
            started: now,
            alphaDuration: max(0.01, alphaDuration),
            startAlpha: view.alphaValue,
            targetAlpha: targetAlpha,
            hideOnComplete: hideOnComplete,
            remove: remove,
            clipsWhileTransitioning: clipsWhileTransitioning
        )
        ensureFrameTimerRunning()
    }

    func stepFrames() {
        let now = frameAnimationTime()
        // 1. Step Stitch `#mini-rail` transition (`220ms` geometry/slide, `180ms` opacity,
        // `cubic-bezier(.22,1,.36,1)`).
        if let rail = miniRailTransition {
            if motionReduced {
                miniRailWidth = rail.toWidth
                miniRailMargin = rail.toMargin
                miniRailTranslateX = rail.toTranslateX
                miniRailAlpha = rail.toAlpha
                miniRailTransition = nil
            } else {
                let elapsed = max(0, now - rail.started)
                let rawGeom = min(1, elapsed / WorkspaceHTMLStyle.miniRailDuration)
                let rawAlpha = min(1, elapsed / WorkspaceHTMLStyle.surfaceInDuration)
                if rawGeom >= 1, rawAlpha >= 1 {
                    miniRailWidth = rail.toWidth
                    miniRailMargin = rail.toMargin
                    miniRailTranslateX = rail.toTranslateX
                    miniRailAlpha = rail.toAlpha
                    miniRailTransition = nil
                } else {
                    let eGeom = WorkspaceHTMLStyle.progress(rawGeom)
                    let eAlpha = WorkspaceHTMLStyle.progress(rawAlpha)
                    miniRailWidth = rail.fromWidth + (rail.toWidth - rail.fromWidth) * eGeom
                    miniRailMargin = rail.fromMargin + (rail.toMargin - rail.fromMargin) * eGeom
                    miniRailTranslateX = rail.fromTranslateX + (rail.toTranslateX - rail.fromTranslateX) * eGeom
                    miniRailAlpha = rail.fromAlpha + (rail.toAlpha - rail.fromAlpha) * eAlpha
                }
            }
        }

        // 2. Step `#binder-sidebar` and stage tile transitions on the exact same display frame.
        for (key, var value) in frameTransitions {
            var finished = motionReduced
            if !finished {
                switch value.motion {
                case .stitchBezier(let from, let started, let duration, let translateDuration):
                    let elapsed = max(0, now - started)
                    let rawProgress = min(1, elapsed / duration)
                    let rawX = min(1, elapsed / translateDuration)
                    if rawProgress >= 1, rawX >= 1 {
                        finished = true
                    } else {
                        let eased = WorkspaceHTMLStyle.progress(rawProgress)
                        let easedX = WorkspaceHTMLStyle.progress(rawX)
                        let frame = CGRect(
                            x: from.minX + (value.target.minX - from.minX) * easedX,
                            y: from.minY + (value.target.minY - from.minY) * eased,
                            width: from.width + (value.target.width - from.width) * eased,
                            height: from.height + (value.target.height - from.height) * eased
                        )
                        _ = setFrame(frame, preservingViewportIn: value.view)
                    }
                case .spring(var spring, let updated):
                    let elapsed = max(0, now - updated)
                    spring.advance(to: value.target, elapsed: elapsed)
                    if spring.isSettled(at: value.target) {
                        finished = true
                    } else {
                        value.motion = .spring(spring, updated: now)
                        frameTransitions[key] = value
                        _ = setFrame(spring.frame, preservingViewportIn: value.view)
                    }
                }
            }
            if finished {
                _ = setFrame(value.target, preservingViewportIn: value.view)
                value.view.alphaValue = value.hideOnComplete ? 1 : value.targetAlpha
                if value.clipsWhileTransitioning { value.view.layer?.masksToBounds = false }
                if value.hideOnComplete { value.view.isHidden = true }
                if value.remove {
                    if value.view === exitingNavigator { exitingNavigator = nil }
                    value.view.removeFromSuperview()
                }
                frameTransitions.removeValue(forKey: key)
            } else if value.startAlpha != value.targetAlpha {
                let alphaElapsed = max(0, now - value.started)
                let alphaProgress = min(1, alphaElapsed / value.alphaDuration)
                let alphaEased = WorkspaceHTMLStyle.progress(alphaProgress)
                value.view.alphaValue = value.startAlpha + (value.targetAlpha - value.startAlpha) * alphaEased
            }
        }

        // 3. Position `#mini-rail` right after the live `#binder-sidebar` edge (exact Stitch flex order).
        positionMiniRailHost()
        updateResizeHandles()
        updateContentSize()
        model?.pouchGeometryDidChange?()
        if frameTransitions.isEmpty, miniRailTransition == nil {
            frameTimer?.invalidate()
            frameTimer = nil
            setEditorsLiveReflowAnimating(false)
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
            if value.clipsWhileTransitioning { value.view.layer?.masksToBounds = false }
            if value.remove {
                if value.view === exitingNavigator { exitingNavigator = nil }
                value.view.removeFromSuperview()
            } else if finish {
                _ = setFrame(value.target, preservingViewportIn: value.view)
                value.view.alphaValue = value.hideOnComplete ? 1 : value.targetAlpha
                if value.hideOnComplete { value.view.isHidden = true }
            }
        }
        if let rail = miniRailTransition {
            if finish {
                miniRailWidth = rail.toWidth
                miniRailMargin = rail.toMargin
                miniRailTranslateX = rail.toTranslateX
                miniRailAlpha = rail.toAlpha
                positionMiniRailHost()
            }
            miniRailTransition = nil
        }
        frameTransitions.removeAll()
        if let exiting = exitingNavigator {
            exiting.removeFromSuperview()
            exitingNavigator = nil
        }
        setEditorsLiveReflowAnimating(false)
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

    /// The selected tool can own the click while the manuscript still owns the first responder.
    /// Dismiss through the header action so focus, layout persistence and mode changes stay in sync.
    func handleEscape(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.keyCode == 53,
              event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]),
              let window, let model, window.attachedSheet == nil, NSApp.modalWindow == nil,
              !dragTracking, !model.isDragging, resize == nil,
              (window.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
        if model.inlineDocumentMenu != nil {
            if !event.isARepeat { model.inlineDocumentMenu = nil }
            return true
        }
        guard let tile = model.selectedTile, model.layout.contains(tile),
              let dismiss = model.dismissObject,
              model.pouchSection == nil,
              model.pouchController?.isDragging != true,
              (window.firstResponder as? BlockTextView)?.ownsEscapeKey != true else { return false }
        switch tile {
        case .document, .mirror, .scrivenings, .navigator, .insertionPreview:
            return false
        case .search, .characters, .narrative, .margin, .context, .outline, .map, .review, .inspector:
            if !event.isARepeat { dismiss(tile) }
            return true
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // AppKit decides whether the transparent title bar can move before dispatching
        // mouseDown. Opt into window dragging only from the explicit frame handles.
        lockedWindow?.isMovable = true
        lockedWindow = nil
        if let window, window.isMovable {
            lockedWindow = window
            window.isMovable = false
        }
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
                .mouseMoved, .leftMouseDown, .rightMouseDown, .keyDown
            ]) { [weak self] event in
                if let self,
                   event.window === self.window || (event.type == .keyDown && self.window?.isKeyWindow == true) {
                    if event.type == .keyDown { return handleEscape(event) ? nil : event }
                    if model?.inlineDocumentMenu != nil, event.type != .mouseMoved {
                        let point = convert(event.locationInWindow, from: nil)
                        let insideMenu = model?.documentMenuBounds.map {
                            $0.bounds.contains($0.convert(event.locationInWindow, from: nil))
                        } ?? false
                        if !insideMenu,
                           hitTest(point)?.accessibilityIdentifier() != "purlory.document.menu" {
                            model?.inlineDocumentMenu = nil
                        }
                    }
                    model?
                        .notePointer(at: window?.convertPoint(toScreen: event.locationInWindow) ?? event
                            .locationInWindow)
                    if event.type == .leftMouseDown {
                        model?.whisperTyping = false
                        let point = convert(event.locationInWindow, from: nil)
                        if visibleRect.contains(point) {
                            let local = superview?.convert(event.locationInWindow, from: nil) ?? point
                            var hit = hitTest(local)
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
                        self?.model?.inlineDocumentMenu = nil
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

enum SpatialBreadcrumbVisibility {
    static func showsLabel(navigatorVisible: Bool) -> Bool {
        !navigatorVisible
    }

    static func labelOpacity(navigatorVisible: Bool, whisperTyping: Bool) -> Double {
        guard showsLabel(navigatorVisible: navigatorVisible) else { return 0 }
        return whisperTyping ? 0 : 1
    }
}

struct SpatialDocumentTile: View {
    @Bindable var session: ProjectSession
    let requests: ProjectEditorRequests
    @Bindable var completion: CompletionController
    @Bindable var model: SpatialWorkspaceController
    let documentID: WritingDocumentID
    let theme: PurloryTheme
    var occurrence: WorkspaceTileID?
    private var viewID: WorkspaceTileID {
        occurrence ?? .document(documentID)
    }

    var editorBridge: ProjectEditorBridge?
    let positionStore: WritingPositionStore
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @AppStorage(PurloryUserDefaultsKeys.chromeHidden) private var chromeHidden = false
    @AppStorage(PurloryUserDefaultsKeys.appearance) private var appearance = ""
    @Environment(\.purloryWorkspaceAccessibilityOptions) private var accessibilityOptions
    @State private var longParagraphOpen = false
    @State private var hoveringSheet = false

    private var increaseContrast: Bool {
        colorSchemeContrast == .increased || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }

    private var isActiveTile: Bool {
        model.selectedTile == nil ? session.selectedDocumentID == documentID : model
            .selectedTile == viewID
    }

    private var documentColumnIndex: Int? {
        let docColumns = model.layout.columns.filter { $0.slots.contains { $0.tile.documentID != nil } }
        return docColumns.firstIndex { $0.slots.contains { $0.contains(viewID) } }
    }

    private var isSecondarySplitColumn: Bool {
        (documentColumnIndex ?? 0) > 0
    }

    private var visibleDocumentColumnCount: Int {
        model.layout.columns.filter { $0.slots.contains { $0.tile.documentID != nil } }.count
    }

    private var isSecondarySheet: Bool {
        visibleDocumentColumnCount > 1 && !isActiveTile
    }

    var body: some View {
        let active = isActiveTile
        let paperSurface = active ? theme.editorSurface : theme.inactiveEditorSurface
        let canvasSurface = active ? theme.editorSurfaceC : theme.inactiveEditorSurfaceC
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                documentHeader
                if model.focusDimming, active {
                    HStack(spacing: 4) {
                        Text(model.typewriter ? "집중 집필 ⇧⌘D · 타자기 정렬" : "집중 집필 ⇧⌘D")
                            .font(.system(size: 11, weight: .medium)).lineLimit(1)
                            .padding(.horizontal, 10).frame(height: 22)
                            .foregroundStyle(theme.selectedRowInkC).background(theme.activeBgC, in: Capsule())
                        WorkspaceSidebarUtilityButton(identifier: "purlory.focus.theme", label: "테마 전환",
                                                      symbol: "circle.lefthalf.filled", theme: theme, symbolSize: 15,
                                                      actionWithOrigin: { window, origin in
                                                          let dark = !theme.isDark
                                                          let reduced = accessibilityOptions
                                                              .resolvedReduceMotion(system: NSWorkspace.shared
                                                                  .accessibilityDisplayShouldReduceMotion)
                                                          WorkspaceThemeTransition.perform(
                                                              in: window,
                                                              fromScreenPoint: origin,
                                                              targetDark: dark,
                                                              reduceMotion: reduced,
                                                              radial: true
                                                          ) {
                                                              appearance = dark ? "dark" : "light"
                                                          }
                                                      }).frame(width: 28, height: 28)
                    }.padding(.trailing, 16).padding(.top, 6)
                }
            }.opacity(chromeHidden ? 0 : 1).allowsHitTesting(!chromeHidden)
            EditorPane(projectSession: session, editorRequests: requests, completion: completion,
                       settings: completion.settings, theme: theme, editorBridge: editorBridge,
                       positionStore: positionStore, documentID: documentID, occurrence: viewID, showsChrome: false,
                       canvasSurface: canvasSurface)
                .id(session.projectPresentation?.id)
            SpatialDocumentFooterBar(
                session: session,
                requests: requests,
                completion: completion,
                model: model,
                documentID: documentID,
                theme: theme,
                chromeHidden: chromeHidden,
                isActiveSheet: active,
                folderPath: folderPath,
                longParagraphOpen: $longParagraphOpen
            )
        }
        .background {
            WorkspacePaperSurface(theme: theme, surface: paperSurface, cornerRadius: PurloryRadius.paper)
                .shadow(color: .black.opacity(theme.isDark ? 0.24 : 0.06), radius: 14, y: 4)
        }
        .overlay {
            if increaseContrast {
                RoundedRectangle(cornerRadius: PurloryRadius.paper, style: .continuous)
                    .strokeBorder(theme.paperRimC, lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .opacity(isSecondarySheet ? (hoveringSheet ? 0.98 : 0.92) : 1.0)
        .onHover { hoveringSheet = $0 }
        .animation(WorkspaceHTMLStyle.animation(0.18), value: active)
        .animation(WorkspaceHTMLStyle.animation(0.18), value: hoveringSheet)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("purlory.document-tile.\(documentID.rawValue.uuidString)")
    }

    @State private var folderPath: String?

    private func currentFolderPath() -> String? {
        guard let project = session.projectPresentation, let navigation = try? ProjectNavigation.read(project),
              let id = navigation.parent(of: .document(documentID)),
              let folder = navigation.folders.first(where: { $0.id == id }) else { return nil }
        if let split = folder.name.range(of: ". "), folder.name[..<split.lowerBound].last == "부" {
            return folder.name.replacingCharacters(in: split, with: "    /    ")
        }
        return navigation.path(id)
    }

    @ViewBuilder
    private var documentHeader: some View {
        let isSplitSecondary = visibleDocumentColumnCount > 1 && isSecondarySplitColumn
        SpatialManilaTabBar(
            session: session,
            model: model,
            documentID: documentID,
            theme: theme,
            occurrence: viewID,
            leadingInset: 0,
            showsCreateTab: !isSplitSecondary,
            showsSplitActions: isSplitSecondary,
            showNavigator: nil,
            onToggleSplit: isSplitSecondary ? {
                _ = model.close(viewID)
                requests.focusEditor()
            } : nil,
            onCloseSheet: isSplitSecondary ? {
                _ = model.close(viewID)
                requests.focusEditor()
            } : nil
        )
        .frame(height: SpatialManilaTabBarView.height)
        .onChange(of: session.projectPresentation?.userData[ProjectNavigation.key], initial: true) { _, _ in
            folderPath = currentFolderPath()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("purlory.document.header")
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
    var isActiveSheet: Bool = true
    var folderPath: String?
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
        let pathLabel = folderPath ?? session.projectPresentation?.title ?? ""
        HStack(spacing: 8) {
            Circle()
                .fill(isActiveSheet ? theme.selectedRowInkC : theme.workspaceMutedC.opacity(0.65))
                .frame(width: isActiveSheet ? 6 : 5, height: isActiveSheet ? 6 : 5)
                .accessibilityHidden(true)
            if !pathLabel.isEmpty {
                Text(pathLabel)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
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
                if !pathLabel.isEmpty {
                    Text("·")
                        .font(.system(size: 12))
                        .opacity(0.45)
                }
                Text(session.savePhase == .saving ? "저장 중…" : "이 Mac에 저장됨")
                    .font(.system(size: 12))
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
            Text("\(stats.characters.formatted())자").font(.system(size: 12)).fixedSize()
        }
        .foregroundStyle(hoveringStats ? theme
            .footerInkHoverC : (increaseContrast ? theme.inkC : theme.workspaceMutedC))
        .padding(.horizontal, 18)
        .frame(height: 40)
        .contentShape(Rectangle())
        .opacity(quietChrome ? 0 : 1)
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
