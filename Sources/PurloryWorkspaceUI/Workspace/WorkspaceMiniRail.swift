import AppKit
import PurloryFoundation
import QuartzCore
import SwiftUI

/// Stage 2 of Stitch's 3-stage sidebar collapse (`#mini-rail` in `03 · 기본 집필과 문서 메뉴`):
/// `width: 46px; padding: 10px 4px 8px 4px; margin-right: 10px; border-radius: 18px; background: var(--wash)`.
/// Runs full height flush with the paper sheets and hosts the exact Stitch icon roster
/// (expand + divider + 7 mode buttons at top, 2 utility buttons `settings` + `contrast` at bottom).
struct WorkspaceMiniRailView: View {
    static let width: CGFloat = 46
    static let marginRight: CGFloat = 10
    static let totalReserve: CGFloat = width + marginRight

    @Bindable var session: ProjectSession
    @Bindable var spatial: SpatialWorkspaceController
    let requests: ProjectEditorRequests
    let theme: PurloryTheme
    let onExpandSidebar: () -> Void
    let onToggleTheme: (NSWindow?, CGPoint?) -> Void
    let onOpenVersions: () -> Void
    let onOpenSettings: () -> Void

    private var activeMode: WritingMode {
        session.projectPresentation?.mode ?? .general
    }

    private var isWritingPrimary: Bool {
        !spatial.layout.contains(.search)
            && !spatial.layout.contains(.map)
            && !spatial.layout.contains(.outline)
            && !spatial.layout.contains(.characters)
            && !spatial.layout.contains(.review)
            && !spatial.layout.contains(.margin)
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 4) {
                miniButton(
                    id: "purlory.workspace.navigator-toggle",
                    label: "사이드바 펼치기",
                    symbol: "chevron.right",
                    symbolSize: 13
                ) {
                    onExpandSidebar()
                }

                Rectangle()
                    .fill(theme.sepC)
                    .frame(width: 20, height: 1)
                    .padding(.vertical, 4)
                    .accessibilityHidden(true)

                miniButton(
                    id: "purlory.workspace.mode.write",
                    label: "집필 원고",
                    symbol: "book",
                    selected: isWritingPrimary
                ) {
                    WorkspaceModeSelection.select(.write, session: session) { requests.focusEditor() }
                    for tile in [WorkspaceTileID.search, .characters, .review, .margin]
                        where spatial.layout.contains(tile) {
                        _ = spatial.close(tile)
                    }
                    requests.focusEditor()
                }

                miniButton(
                    id: "purlory.workspace.sidebar.search",
                    label: "검색",
                    symbol: "magnifyingglass",
                    selected: spatial.layout.contains(.search),
                    enabled: session.isEditorEditable
                ) {
                    spatial.openSearch()
                }

                miniButton(
                    id: activeMode == .fiction ? "purlory.workspace.mode.map" : "purlory.workspace.mode.outline",
                    label: activeMode == .fiction ? "이야기 지도" : "문서 개요",
                    symbol: activeMode == .fiction ? "checklist" : "list.bullet.indent",
                    selected: activeMode == .fiction ? spatial.layout.contains(.map) : spatial.layout.contains(.outline)
                ) {
                    let target: WorkspaceMode = activeMode == .fiction
                        ? (spatial.layout.contains(.map) ? .write : .map)
                        : (spatial.layout.contains(.outline) ? .write : .outline)
                    WorkspaceModeSelection.select(target, session: session) { requests.focusEditor() }
                }

                miniButton(
                    id: "purlory.workspace.characters",
                    label: "인물·작품 설정",
                    symbol: "person.2",
                    selected: spatial.layout.contains(.characters)
                ) {
                    spatial.toggle(.characters)
                    requests.focusEditor()
                }

                miniButton(
                    id: "purlory.workspace.review",
                    label: "서사 검토",
                    symbol: "eye",
                    selected: spatial.layout.contains(.review)
                ) {
                    spatial.toggle(.review)
                    requests.focusEditor()
                }

                miniButton(
                    id: "purlory.workspace.margin",
                    label: "마진 노트",
                    symbol: "square.and.pencil",
                    selected: spatial.layout.contains(.margin)
                ) {
                    spatial.toggle(.margin)
                    requests.focusEditor()
                }

                miniButton(
                    id: "purlory.workspace.versions",
                    label: "버전 기록",
                    symbol: "clock.arrow.circlepath",
                    enabled: session.isEditorEditable
                        && session.selectedDocumentPresentation?.kind == .manuscript
                        && requests.nativeEditor?.hasMarkedText() != true
                ) {
                    requests.pouch?.dismissTools()
                    onOpenVersions()
                }
            }

            Spacer(minLength: 8)

            // Exact Stitch `#mini-rail` footer: 2 buttons (`settings`, `contrast`).
            VStack(spacing: 4) {
                miniButton(
                    id: "purlory.workspace.settings",
                    label: "환경설정",
                    symbol: "gearshape",
                    symbolSize: 13
                ) {
                    onOpenSettings()
                }

                WorkspaceSidebarUtilityButton(
                    identifier: "purlory.workspace.theme",
                    label: "화면 테마 전환",
                    symbol: "circle.lefthalf.filled",
                    theme: theme,
                    symbolSize: 13,
                    cornerRadius: 11,
                    rotatesOnDark: true,
                    pulsesOnClick: true,
                    actionWithOrigin: onToggleTheme
                )
                .frame(width: 34, height: 34)
            }
        }
        .padding(.top, 10)
        .padding(.bottom, 8)
        .padding(.horizontal, 4)
        .frame(width: Self.width)
        .frame(maxHeight: .infinity)
        .background(
            WorkspacePaperSurface(
                theme: theme,
                identifier: "purlory.workspace.mini-rail",
                surface: theme.washSurface,
                cornerRadius: PurloryRadius.miniRail,
                preserveAlpha: true
            )
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("purlory.workspace.mini-rail")
        .accessibilityLabel("최소화 사이드바")
    }

    private func miniButton(
        id: String,
        label: String,
        symbol: String,
        symbolSize: CGFloat = 13.5,
        selected: Bool = false,
        enabled: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        WorkspaceSidebarUtilityButton(
            identifier: id,
            label: label,
            symbol: symbol,
            theme: theme,
            symbolSize: symbolSize,
            cornerRadius: 11,
            selected: selected,
            enabled: enabled,
            action: action
        )
        .frame(width: 34, height: 34)
    }
}

/// Pure Gaussian edge bulge curve matching Stitch's `#gaussian-edge-path` formula.
enum WorkspaceGaussianEdgeCurve {
    static let amplitude: CGFloat = 46
    static let sigmaRatio: CGFloat = 0.21
    static let minRatio: CGFloat = 0.22
    static let maxRatio: CGFloat = 0.78
    static let steps = 40

    static func clampedCenterY(height: CGFloat, cursorRatio: CGFloat) -> CGFloat {
        let clamped = max(minRatio, min(maxRatio, cursorRatio.isFinite ? cursorRatio : 0.5))
        return clamped * max(1, height)
    }

    static func samplePoints(height: CGFloat, cursorRatio: CGFloat) -> [CGPoint] {
        let h = max(1, height)
        let cy = clampedCenterY(height: h, cursorRatio: cursorRatio)
        let sigma = sigmaRatio * h
        let denom = 2 * sigma * sigma
        let g0 = exp(-pow(0 - cy, 2) / denom)
        let g1 = exp(-pow(h - cy, 2) / denom)

        var points: [CGPoint] = [CGPoint(x: 0, y: 0)]
        for i in 1 ..< steps {
            let t = CGFloat(i) / CGFloat(steps)
            let y = t * h
            let base = g0 * (1 - t) + g1 * t
            let raw = exp(-pow(y - cy, 2) / denom)
            let normalized = (1 - base) > 0.0001 ? max(0, (raw - base) / (1 - base)) : 0
            points.append(CGPoint(x: normalized * amplitude, y: y))
        }
        points.append(CGPoint(x: 0, y: h))
        return points
    }

    static func cgPath(height: CGFloat, cursorRatio: CGFloat) -> CGPath {
        let points = samplePoints(height: height, cursorRatio: cursorRatio)
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: first)
        for point in points.dropFirst() {
            path.addLine(to: point)
        }
        path.closeSubpath()
        return path
    }
}

/// Stage 3 left-edge Gaussian bulge hotspot (`#left-edge-hotspot` / `#left-edge-peek`).
/// Matches Stitch CSS 1:1: left-anchored `scaleX(0.06 -> 1)` in 260ms `cubic-bezier(.22,1,.36,1)`,
/// opacity 200ms, chevron opacity 180ms + `top` 140ms `--ease`, `drop-shadow(4px 0 14px rgba(0,0,0,.16))`,
/// and zero-lag 120Hz cursor curve tracking.
struct WorkspaceGaussianEdgePeek: NSViewRepresentable {
    let active: Bool
    let theme: PurloryTheme
    var reduceMotion: Bool = false
    let onReveal: () -> Void

    func makeNSView(context: Context) -> EdgePeekView {
        EdgePeekView()
    }

    func updateNSView(_ view: EdgePeekView, context: Context) {
        view.active = active
        view.theme = theme
        view.reduceMotion = reduceMotion
        view.onReveal = onReveal
        view.refreshVisibility(animated: false)
    }

    final class EdgePeekView: NSView {
        static let hotspotWidth: CGFloat = 38
        static let peekWidth: CGFloat = 56
        var active = false
        var theme: PurloryTheme = .light
        var reduceMotion = false
        var onReveal: (() -> Void)?
        private var hovered = false
        private var lastVisible = false
        private var cursorRatio: CGFloat = 0.5
        private var tracking: NSTrackingArea?
        private let shapeLayer = CAShapeLayer()
        private let chevronView = NSImageView()

        override var isFlipped: Bool {
            true
        }

        override var mouseDownCanMoveWindow: Bool {
            false
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
            true
        }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = false
            setAccessibilityIdentifier("purlory.workspace.left-edge-peek")
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            setAccessibilityLabel("클릭해 최소화 메뉴 열기")

            // Left-center origin matches CSS `transform-origin: left center`.
            shapeLayer.anchorPoint = CGPoint(x: 0, y: 0.5)
            shapeLayer.lineWidth = 1
            shapeLayer.opacity = 0
            shapeLayer.transform = CATransform3DMakeScale(0.06, 1, 1)
            shapeLayer.shadowColor = NSColor.black.cgColor
            shapeLayer.shadowOpacity = 0.16
            shapeLayer.shadowOffset = CGSize(width: 4, height: 0)
            shapeLayer.shadowRadius = 14
            layer?.addSublayer(shapeLayer)

            chevronView.wantsLayer = true
            chevronView.image = WorkspaceIcons.image("chevron.right", size: 13, weight: .medium)
            chevronView.alphaValue = 0
            chevronView.setAccessibilityElement(false)
            addSubview(chevronView)
        }

        required init?(coder: NSCoder) {
            nil
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard active, bounds.width > 0 else { return nil }
            let local = convert(point, from: superview)
            return CGRect(x: 0, y: 0, width: Self.hotspotWidth, height: bounds.height).contains(local) ? self : nil
        }

        override func updateTrackingAreas() {
            if let tracking { removeTrackingArea(tracking) }
            super.updateTrackingAreas()
            let rect = CGRect(x: 0, y: 0, width: Self.hotspotWidth, height: bounds.height)
            let next = NSTrackingArea(
                rect: rect,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
                owner: self
            )
            addTrackingArea(next)
            tracking = next
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            shapeLayer.bounds = bounds
            shapeLayer.position = CGPoint(x: 0, y: bounds.midY)
            CATransaction.commit()
            updateCurve(animateChevron: false)
        }

        override func mouseEntered(with event: NSEvent) {
            guard active else { return }
            hovered = true
            updateCursor(from: event)
            updateCurve(animateChevron: false)
            refreshVisibility(animated: true)
        }

        override func mouseMoved(with event: NSEvent) {
            guard active else { return }
            let becameHovered = !hovered
            hovered = true
            updateCursor(from: event)
            updateCurve(animateChevron: !becameHovered)
            if becameHovered {
                refreshVisibility(animated: true)
            }
        }

        override func mouseExited(with event: NSEvent) {
            hovered = false
            refreshVisibility(animated: true)
        }

        override func mouseDown(with event: NSEvent) {
            guard active else { return }
            hovered = false
            refreshVisibility(animated: true)
            onReveal?()
        }

        override func accessibilityPerformPress() -> Bool {
            guard active else { return false }
            onReveal?()
            return true
        }

        private func updateCursor(from event: NSEvent) {
            let local = convert(event.locationInWindow, from: nil)
            if bounds.height > 0 {
                cursorRatio = local.y / bounds.height
            }
        }

        private func updateCurve(animateChevron: Bool) {
            let h = max(1, bounds.height)
            let newPath = WorkspaceGaussianEdgeCurve.cgPath(height: h, cursorRatio: cursorRatio)
            let cy = WorkspaceGaussianEdgeCurve.clampedCenterY(height: h, cursorRatio: cursorRatio)
            let targetChevronFrame = CGRect(x: 11, y: floor(cy - 8), width: 16, height: 16)

            // Instant 120Hz curve tracking (zero laggy implicit CA animations on mousemove).
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            shapeLayer.path = newPath
            CATransaction.commit()

            let motionReduced = reduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            if animateChevron, !motionReduced, let chevronLayer = chevronView.layer {
                let currentPos = chevronLayer.presentation()?.position ?? chevronLayer.position
                chevronView.frame = targetChevronFrame
                let targetPos = chevronLayer.position
                if abs(currentPos.y - targetPos.y) > 0.25 {
                    let glide = CABasicAnimation(keyPath: "position")
                    glide.fromValue = NSValue(point: currentPos)
                    glide.toValue = NSValue(point: targetPos)
                    glide.duration = 0.14
                    glide.timingFunction = WorkspaceHTMLStyle.calm
                    chevronLayer.add(glide, forKey: "peek.chevron.top")
                }
            } else {
                chevronView.layer?.removeAnimation(forKey: "peek.chevron.top")
                chevronView.frame = targetChevronFrame
            }
        }

        func refreshVisibility(animated: Bool) {
            if !active { hovered = false }
            isHidden = !active
            let visible = active && hovered
            let fill = theme.editorSurface.blended(withFraction: 0.14, of: theme.frameSurface) ?? theme.editorSurface
            let stroke = theme.ink.withAlphaComponent(0.12)

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            shapeLayer.fillColor = fill.cgColor
            shapeLayer.strokeColor = stroke.cgColor
            CATransaction.commit()
            chevronView.contentTintColor = theme.ink2

            // Never cancel an in-flight hover transition just because SwiftUI re-rendered.
            guard visible != lastVisible || !active else { return }
            lastVisible = visible

            let motionReduced = reduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            let targetTransform = visible ? CATransform3DIdentity : CATransform3DMakeScale(0.06, 1, 1)
            let targetOpacity: Float = visible ? 1 : 0

            if animated, !motionReduced {
                let scaleAnim = CABasicAnimation(keyPath: "transform")
                scaleAnim.fromValue = shapeLayer.presentation()?.transform ?? shapeLayer.transform
                scaleAnim.toValue = targetTransform
                scaleAnim.duration = 0.26
                scaleAnim.timingFunction = WorkspaceHTMLStyle.calm

                let opacityAnim = CABasicAnimation(keyPath: "opacity")
                opacityAnim.fromValue = shapeLayer.presentation()?.opacity ?? shapeLayer.opacity
                opacityAnim.toValue = targetOpacity
                opacityAnim.duration = 0.20
                opacityAnim.timingFunction = WorkspaceHTMLStyle.calm

                CATransaction.begin()
                CATransaction.setDisableActions(true)
                shapeLayer.transform = targetTransform
                shapeLayer.opacity = targetOpacity
                CATransaction.commit()

                shapeLayer.add(scaleAnim, forKey: "peek.scale")
                shapeLayer.add(opacityAnim, forKey: "peek.opacity")

                WorkspaceHTMLStyle.animate(0.18) {
                    chevronView.animator().alphaValue = visible ? 1 : 0
                }
            } else {
                shapeLayer.removeAnimation(forKey: "peek.scale")
                shapeLayer.removeAnimation(forKey: "peek.opacity")
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                shapeLayer.transform = targetTransform
                shapeLayer.opacity = targetOpacity
                CATransaction.commit()
                chevronView.alphaValue = visible ? 1 : 0
            }
        }
    }
}
