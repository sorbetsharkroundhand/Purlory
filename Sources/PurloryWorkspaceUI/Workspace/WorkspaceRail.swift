import AppKit
import PurloryFoundation
import SwiftUI

/// Detached borderless non-activating child `NSPanel` hosting the 52pt obsidian capsule rail
/// outside the real main `NSWindow` body, mirroring `WorkspacePouchIndexController`.
/// Clicking any rail button never steals editor focus, selection, or Hangul IME composition.
struct WorkspaceCapsuleRailHost: NSViewRepresentable {
    let visible: Bool
    let session: ProjectSession
    let spatial: SpatialWorkspaceController
    let requests: ProjectEditorRequests
    let theme: PurloryTheme
    let onToggleTheme: () -> Void
    let onOpenVersions: () -> Void
    let onOpenSettings: () -> Void
    let onOpenEnvironment: () -> Void
    let onCompatibilityTrigger: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.coordinator = context.coordinator
        return view
    }

    func updateNSView(_ view: AnchorView, context: Context) {
        let rail = WorkspaceCapsuleRail(
            session: session,
            spatial: spatial,
            requests: requests,
            theme: theme,
            onToggleTheme: onToggleTheme,
            onOpenVersions: onOpenVersions,
            onOpenSettings: onOpenSettings,
            onOpenEnvironment: onOpenEnvironment,
            onCompatibilityTrigger: onCompatibilityTrigger
        )
        spatial.syncRailPanel = { [weak coordinator = context.coordinator] in
            coordinator?.refresh()
        }
        context.coordinator.update(
            parent: view.window,
            visible: visible,
            theme: theme,
            rail: rail
        )
    }

    static func dismantleNSView(_ view: AnchorView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    final class AnchorView: NSView {
        weak var coordinator: Coordinator?
        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            coordinator?.attach(to: window)
        }
    }

    @MainActor final class Coordinator: NSObject {
        static let gapFromWindow: CGFloat = 16
        static let shadowPad: CGFloat = 12
        private weak var parent: NSWindow?
        private var panel: RailPanel?
        private var host: NSHostingView<AnyView>?
        private var desiredVisible = true
        private var latestTheme: PurloryTheme = .dark
        private var latestRail: WorkspaceCapsuleRail?

        func attach(to window: NSWindow?) {
            if parent !== window {
                removeObservers()
                detachPanel()
                parent = window
                if let window {
                    installObservers(on: window)
                }
            }
            refresh()
        }

        func update(
            parent: NSWindow?,
            visible: Bool,
            theme: PurloryTheme,
            rail: WorkspaceCapsuleRail
        ) {
            desiredVisible = visible
            latestTheme = theme
            latestRail = rail
            if let parent, parent !== self.parent {
                attach(to: parent)
                return
            }
            refresh()
        }

        private func ensurePanel() -> RailPanel {
            if let panel { return panel }
            let next = RailPanel(
                contentRect: NSRect(x: 0, y: 0, width: WorkspaceCapsuleRail.width + Self.shadowPad * 2, height: 560),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            next.isReleasedWhenClosed = false
            next.isOpaque = false
            next.backgroundColor = .clear
            next.hasShadow = false
            next.hidesOnDeactivate = true
            next.isExcludedFromWindowsMenu = true
            next.isMovable = false
            next.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
            next.contentView?.setAccessibilityIdentifier("purlory.workspace.rail.panel")
            panel = next
            return next
        }

        func refresh() {
            guard let parent else { hidePanel()
                return
            }
            let shouldShow = desiredVisible
                && parent.isVisible
                && !parent.isMiniaturized
                && !parent.styleMask.contains(.fullScreen)
                && parent.attachedSheet == nil
            guard shouldShow, let latestRail else {
                hidePanel()
                return
            }

            let railPanel = ensurePanel()
            let wrapped = AnyView(
                latestRail
                    .padding(Self.shadowPad)
                    .fixedSize(horizontal: true, vertical: true)
            )
            if let host {
                host.rootView = wrapped
            } else {
                let nextHost = NSHostingView(rootView: wrapped)
                nextHost.wantsLayer = true
                nextHost.layer?.backgroundColor = NSColor.clear.cgColor
                nextHost.setAccessibilityIdentifier("purlory.workspace.rail.panel")
                railPanel.contentView = nextHost
                host = nextHost
            }

            let appearanceName: NSAppearance.Name = latestTheme.isDark ? .darkAqua : .aqua
            if railPanel.appearance?.name != appearanceName {
                railPanel.appearance = NSAppearance(named: appearanceName)
            }
            layoutPanel()
            if railPanel.parent !== parent {
                parent.addChildWindow(railPanel, ordered: .above)
            }
            if !railPanel.isVisible {
                railPanel.orderFront(nil)
            }
        }

        @objc private func handleParentGeometryOrVisibilityChange() {
            refresh()
        }

        private func layoutPanel() {
            guard let parent, let panel, let host else { return }
            let fitting = host.fittingSize
            let panelWidth = max(WorkspaceCapsuleRail.width + Self.shadowPad * 2, ceil(fitting.width))
            let panelHeight = max(200, ceil(fitting.height))
            let screenFrame = (parent.screen ?? NSScreen.main)?.visibleFrame
                ?? parent.frame.insetBy(dx: -200, dy: -200)
            var originX = parent.frame.minX - Self.gapFromWindow - WorkspaceCapsuleRail.width - Self.shadowPad
            if originX + Self.shadowPad < screenFrame.minX + 4 {
                originX = screenFrame.minX + 4 - Self.shadowPad
            }
            let originY = parent.frame.maxY - panelHeight + Self.shadowPad
            let target = NSRect(x: originX, y: originY, width: panelWidth, height: panelHeight)
            if panel.frame != target {
                panel.setFrame(target, display: true)
            }
            host.layoutSubtreeIfNeeded()
        }

        private func hidePanel() {
            guard let panel else { return }
            if panel.parent != nil {
                panel.parent?.removeChildWindow(panel)
            }
            if panel.isVisible {
                panel.orderOut(nil)
            }
        }

        private func detachPanel() {
            guard let panel else { return }
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }

        func teardown() {
            removeObservers()
            if let panel {
                panel.parent?.removeChildWindow(panel)
                panel.orderOut(nil)
                panel.close()
            }
            panel = nil
            host = nil
            parent = nil
        }

        private func installObservers(on window: NSWindow) {
            let center = NotificationCenter.default
            let names: [Notification.Name] = [
                NSWindow.didResizeNotification,
                NSWindow.didMoveNotification,
                NSWindow.willMiniaturizeNotification,
                NSWindow.didDeminiaturizeNotification,
                NSWindow.didEnterFullScreenNotification,
                NSWindow.didExitFullScreenNotification,
                NSWindow.willBeginSheetNotification,
                NSWindow.didEndSheetNotification,
                NSWindow.didBecomeKeyNotification,
                NSWindow.didChangeOcclusionStateNotification,
                NSWindow.willCloseNotification
            ]
            for name in names {
                center.addObserver(
                    self,
                    selector: #selector(handleParentGeometryOrVisibilityChange),
                    name: name,
                    object: window
                )
            }
        }

        private func removeObservers() {
            guard let parent else { return }
            NotificationCenter.default.removeObserver(self, name: nil, object: parent)
        }
    }

    final class RailPanel: NSPanel {
        override var canBecomeKey: Bool {
            false
        }

        override var canBecomeMain: Bool {
            false
        }
    }
}

/// DESIGN.md §4 obsidian vertical capsule rail (52pt wide, 26pt outer capsule, 6pt inset, 20pt inner well, 16pt
/// selected key).
/// Native AppKit buttons refuse first responder so clicking any rail tool preserves editor caret, selection, and IME
/// state.
struct WorkspaceCapsuleRail: View {
    static let width: CGFloat = 52
    @Bindable var session: ProjectSession
    @Bindable var spatial: SpatialWorkspaceController
    let requests: ProjectEditorRequests
    let theme: PurloryTheme
    let onToggleTheme: () -> Void
    let onOpenVersions: () -> Void
    let onOpenSettings: () -> Void
    let onOpenEnvironment: () -> Void
    let onCompatibilityTrigger: () -> Void

    private var activeMode: WritingMode {
        session.projectPresentation?.mode ?? .general
    }

    private var isWritingPrimary: Bool {
        !spatial.layout.contains(.characters)
            && !spatial.layout.contains(.review)
            && !spatial.layout.contains(.search)
            && !spatial.layout.contains(.map)
            && !spatial.layout.contains(.outline)
    }

    var body: some View {
        VStack(spacing: 12) {
            VStack(spacing: 4) {
                railButton(
                    id: "purlory.workspace.pouch.index.environment",
                    label: "빠른 도구 · 집필 환경",
                    symbol: "star",
                    selected: spatial.pouchSection != nil,
                    action: onOpenEnvironment
                )
                railButton(
                    id: "purlory.workspace.mode.write",
                    label: "집필 원고",
                    symbol: "book",
                    selected: isWritingPrimary && spatial.pouchSection == nil
                ) {
                    WorkspaceModeSelection.select(.write, session: session) { requests.focusEditor() }
                }
                railButton(
                    id: "purlory.workspace.navigator-toggle",
                    label: spatial.layout.contains(.navigator) ? "문서 목록 숨기기" : "문서 목록 보이기",
                    symbol: "folder",
                    selected: false
                ) {
                    spatial.toggle(.navigator)
                    requests.focusEditor()
                }
                railButton(
                    id: "purlory.workspace.new-document",
                    label: "새 원고",
                    symbol: "square.and.arrow.down",
                    enabled: session.isEditorEditable
                ) {
                    ProjectCommandActions(session: session).newDocument(.manuscript)
                    requests.focusEditor()
                }
                railButton(
                    id: activeMode == .fiction ? "purlory.workspace.mode.map" : "purlory.workspace.mode.outline",
                    label: activeMode == .fiction ? "이야기 지도" : "문서 개요",
                    symbol: "slider.horizontal.3",
                    selected: activeMode == .fiction ? spatial.layout.contains(.map) : spatial.layout.contains(.outline)
                ) {
                    let target: WorkspaceMode = activeMode == .fiction
                        ? (spatial.layout.contains(.map) ? .write : .map)
                        : (spatial.layout.contains(.outline) ? .write : .outline)
                    WorkspaceModeSelection.select(target, session: session) { requests.focusEditor() }
                }
                railButton(
                    id: "purlory.workspace.margin",
                    label: "편집 · 마진 노트",
                    symbol: "pencil",
                    selected: spatial.layout.contains(.margin)
                ) {
                    spatial.toggle(.margin)
                    requests.focusEditor()
                }
                railButton(
                    id: "purlory.workspace.review",
                    label: "서사 검토 · 대조",
                    symbol: "eye",
                    selected: spatial.layout.contains(.review)
                ) {
                    spatial.toggle(.review)
                    requests.focusEditor()
                }
                railButton(
                    id: "purlory.workspace.characters",
                    label: "인물 · 작품 설정",
                    symbol: "person.2",
                    selected: spatial.layout.contains(.characters)
                ) {
                    spatial.toggle(.characters)
                    requests.focusEditor()
                }
                railButton(
                    id: "purlory.workspace.versions",
                    label: "버전 기록 · 비교",
                    symbol: "clock.arrow.circlepath",
                    enabled: session.isEditorEditable
                        && session.selectedDocumentPresentation?.kind == .manuscript
                        && requests.nativeEditor?.hasMarkedText() != true
                ) {
                    requests.pouch?.dismissTools()
                    onOpenVersions()
                }

                Rectangle()
                    .fill(Color.white.opacity(0.10))
                    .frame(width: 22, height: 1)
                    .padding(.vertical, 3)
                    .accessibilityHidden(true)

                railButton(
                    id: "purlory.workspace.theme",
                    label: "화면 테마 전환",
                    symbol: "circle.lefthalf.filled",
                    selected: false,
                    action: onToggleTheme
                )
                .background(
                    Circle()
                        .fill(Color.white.opacity(0.06))
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
                        .frame(width: 36, height: 36)
                        .allowsHitTesting(false)
                )
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
            .background(
                Capsule(style: .continuous)
                    .fill(theme.railSurfaceC)
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(theme.railRimC, lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(theme.isDark ? 0.30 : 0.16), radius: 10, y: 4)
            )

            // Separate bottom circular utility button matching Stitch 03.png.
            railUtilityButton(
                id: "purlory.workspace.settings",
                label: "환경설정",
                symbol: "gearshape",
                selected: false,
                action: onOpenSettings
            )

            // Keep compatibility trigger discoverable on the rail for UI smoke scripts and accessibility.
            railUtilityButton(
                id: "purlory.writer-tools.compatibility",
                label: "주머니 열기",
                symbol: "ellipsis",
                selected: spatial.pouchSection != nil,
                action: onCompatibilityTrigger
            )
            .frame(width: 1, height: 1)
            .opacity(0.001)
            .accessibilityHidden(false)
        }
        .frame(width: Self.width)
        .background(
            WorkspacePaperSurface(
                theme: theme,
                identifier: "purlory.workspace.rail",
                surface: .clear,
                cornerRadius: PurloryRadius.rail
            )
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("purlory.workspace.rail")
        .accessibilityLabel("작업 공간 레일")
    }

    private func railButton(
        id: String,
        label: String,
        symbol: String,
        selected: Bool = false,
        enabled: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        CapsuleRailButton(
            identifier: id,
            label: label,
            symbol: symbol,
            theme: theme,
            selected: selected,
            enabled: enabled,
            style: .darkCluster,
            action: action
        )
        .frame(width: 40, height: 40)
        .overlay(alignment: .leading) {
            if selected {
                // DESIGN.md §4 persistent side mark beside the active rail key.
                Capsule(style: .continuous)
                    .fill(theme.blueC)
                    .frame(width: 2, height: 14)
                    .offset(x: -4)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        .animation(WorkspaceHTMLStyle.animation(WorkspaceHTMLStyle.railSelectionDuration), value: selected)
    }

    private func railUtilityButton(
        id: String,
        label: String,
        symbol: String,
        selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        CapsuleRailButton(
            identifier: id,
            label: label,
            symbol: symbol,
            theme: theme,
            selected: selected,
            enabled: true,
            style: .floatingCircle,
            action: action
        )
        .frame(width: 46, height: 46)
        .background(
            Circle()
                .fill(theme.railSurfaceC)
                .overlay(Circle().strokeBorder(theme.railRimC, lineWidth: 1))
                .shadow(color: .black.opacity(theme.isDark ? 0.28 : 0.14), radius: 8, y: 3)
        )
    }
}

private struct CapsuleRailButton: NSViewRepresentable {
    enum Style {
        case darkCluster
        case floatingCircle
    }

    let identifier: String
    let label: String
    let symbol: String
    let theme: PurloryTheme
    let selected: Bool
    let enabled: Bool
    let style: Style
    let action: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(action: action)
    }

    func makeNSView(context: Context) -> RailIconButton {
        let button = RailIconButton(frame: .zero)
        button.target = context.coordinator
        button.action = #selector(Coordinator.invoke)
        return button
    }

    func updateNSView(_ button: RailIconButton, context: Context) {
        context.coordinator.action = action
        button.theme = theme
        button.selected = selected
        button.style = style
        button.isEnabled = enabled
        button.image = WorkspaceIcons.image(symbol, size: 16)
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.setAccessibilityIdentifier(identifier)
        button.setAccessibilityValue(NSNumber(value: selected))
        button.refresh()
    }

    @MainActor final class Coordinator: NSObject {
        var action: () -> Void
        init(action: @escaping () -> Void) {
            self.action = action
        }

        @objc func invoke() {
            action()
        }
    }

    final class RailIconButton: NSButton {
        var theme: PurloryTheme = .light
        var selected = false
        var style: Style = .darkCluster
        private var hovered = false

        override init(frame: NSRect) {
            super.init(frame: frame)
            title = ""
            isBordered = false
            refusesFirstResponder = true
            wantsLayer = true
            imagePosition = .imageOnly
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
        }

        required init?(coder: NSCoder) {
            nil
        }

        override func updateTrackingAreas() {
            trackingAreas.forEach(removeTrackingArea)
            super.updateTrackingAreas()
            addTrackingArea(.init(
                rect: .zero,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self
            ))
        }

        override func mouseEntered(with event: NSEvent) {
            hovered = true
            refresh()
        }

        override func mouseExited(with event: NSEvent) {
            hovered = false
            refresh()
        }

        override func highlight(_ flag: Bool) {
            super.highlight(flag)
            layer?.transform = (flag && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
                ? CATransform3DMakeScale(0.95, 0.95, 1)
                : CATransform3DIdentity
            refresh()
        }

        func refresh() {
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            CATransaction.begin()
            CATransaction.setAnimationDuration(reduceMotion ? 0 : WorkspaceHTMLStyle.quickDuration)
            CATransaction.setAnimationTimingFunction(WorkspaceHTMLStyle.calm)
            layer?.cornerCurve = .continuous
            layer?.cornerRadius = style == .darkCluster ? PurloryRadius.railSelectedKey : 23
            if selected, style == .darkCluster {
                layer?.backgroundColor = theme.railActiveBg.cgColor
                contentTintColor = theme.railActiveInk
            } else if hovered {
                layer?.backgroundColor = NSColor.white.withAlphaComponent(0.14).cgColor
                contentTintColor = NSColor.white
            } else {
                layer?.backgroundColor = NSColor.clear.cgColor
                contentTintColor = theme.railIconIdle.withAlphaComponent(isEnabled ? 0.92 : 0.35)
            }
            CATransaction.commit()
            needsDisplay = true
        }
    }
}
