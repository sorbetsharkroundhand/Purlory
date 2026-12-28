import AppKit
import PurloryDocumentEngine
import PurloryFoundation
import SwiftUI

struct SpatialManilaTabBar: NSViewRepresentable {
    @Bindable var session: ProjectSession
    @Bindable var model: SpatialWorkspaceController
    let documentID: WritingDocumentID
    let theme: PurloryTheme
    var occurrence: WorkspaceTileID?
    var leadingInset: CGFloat = 0
    var showsCreateTab: Bool = true
    var showsSplitActions: Bool = false
    var showNavigator: (() -> Void)?
    var onToggleSplit: (() -> Void)?
    var onCloseSheet: (() -> Void)?

    func makeNSView(context: Context) -> SpatialManilaTabBarView {
        SpatialManilaTabBarView()
    }

    func updateNSView(_ view: SpatialManilaTabBarView, context: Context) {
        let viewID = occurrence ?? .document(documentID)
        let slot = model.layout.slot(containing: viewID)
        view.occurrence = viewID
        let activeID = slot?.tile.documentID ?? documentID
        let isActiveTile = (model.selectedTile == nil ? session.selectedDocumentID == activeID : model
            .selectedTile == viewID)
        let editorFocused = (model.selectedTile == nil || model.selectedTile == viewID)
            && session.selectedDocumentID == activeID
        view.configure(
            documents: (slot?.tabs ?? [documentID]).compactMap { session.documentPresentation($0) },
            active: activeID,
            theme: theme,
            quiet: false,
            typewriter: model.typewriter,
            focus: model.focusDimming,
            canCreate: showsCreateTab && session.isEditorEditable,
            editorFocused: editorFocused,
            isActiveTile: isActiveTile,
            leadingInset: leadingInset,
            showsSplitActions: showsSplitActions,
            showNavigator: showNavigator,
            activate: {
                model.whisperTyping = false
                model.openView(slot?.view(for: $0) ?? .document($0))
            },
            close: { _ = model.close(slot?.view(for: $0) ?? .document($0)) },
            create: {
                model.openView(viewID)
                _ = session.createDocument()
            },
            toggleTypewriter: { model.typewriter.toggle() },
            toggleFocus: { model.focusDimming.toggle() },
            toggleSplit: onToggleSplit,
            closeSheet: onCloseSheet
        )
        for tab in view.tabs {
            tab.occurrence = slot?.view(for: tab.documentID)
        }
        if case .tab(let anchor, let index) = model.previewTarget, slot?.contains(anchor) == true {
            view.showInsertion(at: index)
        } else {
            view.showInsertion(at: nil)
        }
    }
}

/// Stitch `HybridMultiDoc` single-row transparent sheet header (`padding: 12 16 6 16`, height 46pt).
/// Hosts concentric pill tabs on the sheet surface itself with zero recessed gray strip,
/// `+` on the primary sheet, and `vertical_split` + `close` on secondary split sheets.
final class SpatialManilaTabBarView: NSView {
    static let height: CGFloat = 46
    static let topPadding: CGFloat = 12
    static let horizontalPadding: CGFloat = 16
    static let pillHeight: CGFloat = 28

    private let scroll = NSScrollView()
    private let strip = FlippedView()
    private let reopenNavigator = TabBarActionButton(frame: .zero)
    private let plus = TabBarActionButton(frame: .zero)
    private let splitToggle = TabBarActionButton(frame: .zero)
    private let closeSheetButton = TabBarActionButton(frame: .zero)
    private(set) var tabs: [SpatialManilaTabButton] = []
    var occurrence: WorkspaceTileID?
    private var active: WritingDocumentID?
    private(set) var isActiveTile = true
    private var theme: PurloryTheme = .light
    private var leadingInset: CGFloat = 0
    private var showsCreateTab = true
    private var showsSplitActions = false
    private var showNavigator: (() -> Void)?
    private var create: (() -> Void)?
    private var toggleSplit: (() -> Void)?
    private var closeSheet: (() -> Void)?
    private var revealActive = true

    private struct RenderedTab: Equatable {
        let id: WritingDocumentID
        let title: String
        let kind: WritingDocument.Kind
    }

    private struct RenderedConfiguration: Equatable {
        let tabs: [RenderedTab]
        let active: WritingDocumentID
        let theme: PurloryTheme
        let canCreate: Bool
        let editorFocused: Bool
        let isActiveTile: Bool
        let leadingInset: CGFloat
        let showsReopenNavigator: Bool
        let showsSplitActions: Bool
    }

    private var renderedConfiguration: RenderedConfiguration?
    private let insertion = InsertionMarker()
    private var insertionIndex: Int?

    override var isFlipped: Bool {
        true
    }

    override var mouseDownCanMoveWindow: Bool {
        false
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel("원고 서류철")
        setAccessibilityIdentifier("purlory.binder.tabs")
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.horizontalScrollElasticity = .none
        scroll.verticalScrollElasticity = .none
        scroll.documentView = strip
        addSubview(reopenNavigator)
        addSubview(scroll)
        strip.addSubview(plus)
        insertion.wantsLayer = true
        insertion.isHidden = true
        insertion.setAccessibilityElement(false)
        strip.addSubview(insertion)
        addSubview(splitToggle)
        addSubview(closeSheetButton)

        configureButton(
            reopenNavigator,
            symbol: "sidebar.left",
            label: "문서 목록 보이기",
            id: "purlory.binder.show-navigator",
            action: #selector(openNavigator)
        )
        reopenNavigator.isHidden = true

        configureButton(
            plus,
            symbol: "plus",
            label: "새 원고",
            id: "purlory.binder.new",
            action: #selector(newDocument)
        )

        configureButton(
            splitToggle,
            symbol: "rectangle.split.2x1",
            label: "나란히 보기 끄기",
            id: "purlory.sheet.split-toggle",
            action: #selector(invokeToggleSplit)
        )
        splitToggle.isHidden = true

        configureButton(
            closeSheetButton,
            symbol: "xmark",
            label: "참조 시트 닫기",
            id: "purlory.sheet.close",
            action: #selector(invokeCloseSheet)
        )
        closeSheetButton.isHidden = true
    }

    required init?(coder: NSCoder) {
        nil
    }

    private func configureButton(
        _ button: TabBarActionButton,
        symbol: String,
        label: String,
        id: String,
        action: Selector
    ) {
        button.target = self
        button.action = action
        button.isBordered = false
        button.title = ""
        button.imagePosition = .imageOnly
        button.refusesFirstResponder = true
        button.image = WorkspaceIcons.image(symbol, size: 12)
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.setAccessibilityIdentifier(id)
    }

    func configure(
        documents: [WritingDocument],
        active: WritingDocumentID,
        theme: PurloryTheme,
        quiet: Bool = false,
        typewriter: Bool,
        focus: Bool,
        canCreate: Bool,
        editorFocused: Bool = true,
        isActiveTile: Bool = true,
        leadingInset: CGFloat = 0,
        showsSplitActions: Bool = false,
        showNavigator: (() -> Void)? = nil,
        activate: @escaping (WritingDocumentID) -> Void,
        close: @escaping (WritingDocumentID) -> Void,
        create: @escaping () -> Void,
        toggleTypewriter: @escaping () -> Void,
        toggleFocus: @escaping () -> Void,
        toggleSplit: (() -> Void)? = nil,
        closeSheet: (() -> Void)? = nil
    ) {
        _ = quiet
        _ = typewriter
        _ = focus
        _ = toggleTypewriter
        _ = toggleFocus
        self.create = create
        self.showNavigator = showNavigator
        self.toggleSplit = toggleSplit
        self.closeSheet = closeSheet

        let nextConfig = RenderedConfiguration(
            tabs: documents.map { RenderedTab(
                id: $0.id,
                title: $0.title.isEmpty ? "제목 없음" : $0.title,
                kind: $0.kind
            ) },
            active: active,
            theme: theme,
            canCreate: canCreate,
            editorFocused: editorFocused,
            isActiveTile: isActiveTile,
            leadingInset: leadingInset,
            showsReopenNavigator: showNavigator != nil,
            showsSplitActions: showsSplitActions
        )
        if renderedConfiguration == nextConfig {
            for tab in tabs {
                let id = tab.documentID
                tab.activate = { activate(id) }
                tab.close = { close(id) }
            }
            return
        }
        renderedConfiguration = nextConfig
        self.leadingInset = leadingInset
        showsCreateTab = canCreate
        self.showsSplitActions = showsSplitActions
        reopenNavigator.isHidden = showNavigator == nil
        plus.isHidden = !canCreate
        splitToggle.isHidden = !showsSplitActions
        closeSheetButton.isHidden = !showsSplitActions
        revealActive = revealActive || self.active != active || tabs.map(\.documentID) != documents.map(\.id)
        self.active = active
        self.theme = theme
        self.isActiveTile = isActiveTile

        let singleTab = documents.count <= 1
        let previous = Dictionary(uniqueKeysWithValues: tabs.map { ($0.documentID, $0) })
        for tab in tabs where !documents.contains(where: { $0.id == tab.documentID }) {
            tab.removeFromSuperview()
        }
        tabs = documents.map { document in
            let tab = previous[document.id] ?? SpatialManilaTabButton(documentID: document.id)
            tab.title = document.title.isEmpty ? "제목 없음" : document.title
            tab.documentKind = document.kind
            tab.active = document.id == active
            tab.editorFocused = editorFocused
            tab.isActiveTile = isActiveTile
            tab.isSingleTab = singleTab
            tab.theme = theme
            tab.activate = { activate(document.id) }
            tab.close = { close(document.id) }
            tab.alphaValue = 1
            tab.setAccessibilityLabel(tab.title)
            tab.setAccessibilityValue(NSNumber(value: tab.active))
            tab.toolTip = tab.title
            if tab.superview == nil { strip.addSubview(tab) }
            tab.refresh()
            return tab
        }
        for (index, tab) in tabs.enumerated() {
            tab.showsLeadingSeparator = false
            tab.showsTrailingSeparator = false
            _ = index
            tab.needsDisplay = true
        }
        plus.isEnabled = canCreate
        splitToggle.selected = showsSplitActions
        splitToggle.usesSteelAccent = true
        for button in [reopenNavigator, plus, splitToggle, closeSheetButton] {
            button.theme = theme
            button.refresh()
            button.setAccessibilityValue(NSNumber(value: button.selected))
        }
        insertion.layer?.backgroundColor = theme.selectedRowInk.cgColor
        if let activeTab = tabs.first(where: \.active) {
            strip.addSubview(activeTab, positioned: .above, relativeTo: nil)
        }
        strip.addSubview(insertion, positioned: .above, relativeTo: nil)
        needsLayout = true
        needsDisplay = true
    }

    func showInsertion(at index: Int?) {
        guard insertionIndex != index else { return }
        insertionIndex = index
        insertion.isHidden = index == nil
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let pillY = Self.topPadding
        let pillH = Self.pillHeight
        var scrollStartX = max(Self.horizontalPadding, leadingInset)
        if !reopenNavigator.isHidden {
            reopenNavigator.frame = CGRect(x: scrollStartX, y: pillY, width: 28, height: pillH)
            scrollStartX += 32
        } else {
            reopenNavigator.frame = .zero
        }

        let trailingReserved: CGFloat
        if showsSplitActions {
            closeSheetButton.frame = CGRect(
                x: max(0, bounds.width - Self.horizontalPadding - 28),
                y: pillY,
                width: 28,
                height: pillH
            )
            splitToggle.frame = CGRect(
                x: max(0, closeSheetButton.frame.minX - 2 - 28),
                y: pillY,
                width: 28,
                height: pillH
            )
            trailingReserved = Self.horizontalPadding + 28 + 2 + 28 + 8
        } else {
            splitToggle.frame = .zero
            closeSheetButton.frame = .zero
            trailingReserved = Self.horizontalPadding
        }

        scroll.frame = CGRect(
            x: scrollStartX,
            y: pillY,
            width: max(0, bounds.width - scrollStartX - trailingReserved),
            height: pillH
        )

        var x: CGFloat = 0
        for tab in tabs {
            let measured = (tab.title as NSString).size(withAttributes: [.font: PurloryFonts.ui(
                11.5,
                weight: .semibold
            )]).width
            let extraPadding: CGFloat = tab.showsCloseAffordance ? 68 : 54
            let width = min(220, max(96, ceil(measured) + extraPadding))
            tab.frame = CGRect(x: x, y: 0, width: width, height: pillH)
            x += width
        }
        if !plus.isHidden {
            plus.frame = CGRect(x: x + 4, y: 0, width: 28, height: pillH)
            strip.frame = CGRect(x: 0, y: 0, width: max(scroll.bounds.width, x + 36), height: pillH)
        } else {
            plus.frame = .zero
            strip.frame = CGRect(x: 0, y: 0, width: max(scroll.bounds.width, x), height: pillH)
        }
        if let index = insertionIndex {
            let edge = tabs.indices.contains(index) ? tabs[index].frame.minX : (tabs.last?.frame.maxX ?? 0)
            insertion.frame = CGRect(x: edge, y: 3, width: 2, height: pillH - 6)
        }
        if revealActive, let tab = tabs.first(where: \.active) {
            let trailing: CGFloat = (!plus.isHidden && tab === tabs.last) ? 36 : 0
            tab.scrollToVisible(CGRect(x: 0, y: 0, width: tab.bounds.width + trailing, height: tab.bounds.height))
            revealActive = false
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        // Stitch `HybridMultiDoc`: transparent sheet header sitting flush on the 24pt paper sheet.
        // Zero recessed gray background strip so the 24pt continuous corner radius stays pure.
        if NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
            theme.sepStrong.withAlphaComponent(0.35).setFill()
            CGRect(
                x: Self.horizontalPadding,
                y: bounds.maxY - 1,
                width: max(0, bounds.width - Self.horizontalPadding * 2),
                height: 1
            ).fill()
        }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        guard let active else { return }
        enclosingSpatialCanvas?.beginPanelDrag(occurrence ?? .document(active), event: event)
    }

    override func mouseDragged(with event: NSEvent) {
        enclosingSpatialCanvas?.continuePanelDrag(event)
    }

    override func mouseUp(with event: NSEvent) {
        enclosingSpatialCanvas?.finishPanelDrag(event)
    }

    override func cancelOperation(_ sender: Any?) {
        enclosingSpatialCanvas?.cancelInteraction()
    }

    func dropTarget(at point: CGPoint) -> SpatialDropTarget? {
        guard bounds.contains(point), let active else { return nil }
        let local = strip.convert(point, from: self)
        let index = tabs.firstIndex { local.x < $0.frame.midX } ?? tabs.count
        return .tab(occurrence ?? .document(active), index: index)
    }

    @objc private func openNavigator() {
        showNavigator?()
    }

    @objc private func newDocument() {
        create?()
    }

    @objc private func invokeToggleSplit() {
        toggleSplit?()
    }

    @objc private func invokeCloseSheet() {
        closeSheet?()
    }

    private final class FlippedView: NSView {
        override var isFlipped: Bool {
            true
        }
    }

    private final class InsertionMarker: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }
    }

    private final class TabBarActionButton: WorkspaceHTMLButton {
        var usesSteelAccent = false
        override var mouseDownCanMoveWindow: Bool {
            false
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
            true
        }

        override func layout() {
            super.layout()
            let r = min(bounds.width, bounds.height) / 2
            layer?.cornerRadius = r > 0 ? r : 14
            layer?.masksToBounds = true
        }

        override func refresh() {
            super.refresh()
            let r = min(bounds.width, bounds.height) / 2
            layer?.cornerRadius = r > 0 ? r : 14
            layer?.masksToBounds = true
            if selected, usesSteelAccent {
                layer?.backgroundColor = theme.selectedRowInk.withAlphaComponent(theme.isDark ? 0.18 : 0.16).cgColor
                contentTintColor = theme.selectedRowInk
                alphaValue = 1.0
            } else {
                let active = selected || isHighlighted
                layer?.backgroundColor = (active ? theme.pressSurface : (hovered ? theme.pressSurface : .clear)).cgColor
                contentTintColor = (hovered || active) ? theme.ink : theme.workspaceMuted
                alphaValue = (selected || hovered || isHighlighted || NSWorkspace.shared
                    .accessibilityDisplayShouldIncreaseContrast) ? 1.0 : 0.85
            }
        }
    }
}

/// SwiftUI draws the breadcrumb. Reuse the tab's native drag, cancellation and activation handling.
struct SpatialBreadcrumbButton: NSViewRepresentable {
    let documentID: WritingDocumentID
    let title: String
    var hasTab = false
    let activate: () -> Void

    func makeNSView(context: Context) -> SpatialManilaTabButton {
        SpatialManilaTabButton(documentID: documentID, breadcrumb: true)
    }

    func updateNSView(_ view: SpatialManilaTabButton, context: Context) {
        view.activate = activate
        let role = hasTab ? "breadcrumb" : "tab"
        view.setAccessibilityIdentifier("purlory.binder.\(role).\(documentID.rawValue.uuidString)")
        view.setAccessibilityLabel(title)
        view.setAccessibilityValue(NSNumber(value: true))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SpatialManilaTabButton, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

final class SpatialManilaTabButton: NSButton {
    let documentID: WritingDocumentID
    var occurrence: WorkspaceTileID?
    var documentKind: WritingDocument.Kind = .manuscript
    var active = false
    var editorFocused = true
    var isActiveTile = true
    var isSingleTab = false
    var showsLeadingSeparator = false
    var showsTrailingSeparator = false
    var theme: PurloryTheme = .light
    var activate: (() -> Void)?
    var close: (() -> Void)?
    private let closeButton = WorkspacePouchButton(frame: .zero)
    private let pillLayer = CALayer()
    private var hovered = false
    private var hasRenderedPill = false
    private var lastPillColor: CGColor?
    private var tracking: NSTrackingArea?

    var showsCloseAffordance: Bool {
        !isSingleTab && active
    }

    override var isFlipped: Bool {
        true
    }

    override var mouseDownCanMoveWindow: Bool {
        false
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    private let breadcrumb: Bool

    init(documentID: WritingDocumentID, breadcrumb: Bool = false) {
        self.breadcrumb = breadcrumb
        self.documentID = documentID
        super.init(frame: .zero)
        wantsLayer = true
        isBordered = false
        setButtonType(.momentaryChange)
        target = self
        action = #selector(selectTab)
        setAccessibilityRole(.radioButton)
        setAccessibilityIdentifier("purlory.binder.tab.\(documentID.rawValue.uuidString)")
        guard !breadcrumb else { return }
        pillLayer.cornerCurve = .continuous
        pillLayer.masksToBounds = true
        layer?.insertSublayer(pillLayer, at: 0)
        closeButton.isBordered = false
        closeButton.draggable = false
        closeButton.refusesFirstResponder = true
        closeButton.title = ""
        closeButton.imagePosition = .imageOnly
        closeButton.target = self
        closeButton.action = #selector(closeTab)
        closeButton.image = WorkspaceIcons.image("xmark", size: 9)
        closeButton.toolTip = "원고 탭 닫기"
        closeButton.setAccessibilityLabel("원고 탭 닫기")
        closeButton.setAccessibilityIdentifier("purlory.binder.close.\(documentID.rawValue.uuidString)")
        addSubview(closeButton)
    }

    required init?(coder: NSCoder) {
        nil
    }

    func refresh() {
        closeButton.theme = theme
        closeButton.refresh()
        closeButton.isHidden = isSingleTab
        closeButton.alphaValue = !isSingleTab && (active || hovered || window?.firstResponder === self) ? 0.65 : 0
        updatePillLayer(animated: hasRenderedPill)
        hasRenderedPill = true
        needsDisplay = true
        needsLayout = true
    }

    private func updatePillLayer(animated: Bool) {
        guard !breadcrumb else { return }
        let pillRect = bounds.insetBy(dx: 2, dy: 0)
        let targetColor: CGColor = active
            ? theme.pressSurface.cgColor
            : (hovered ? theme.washSurface.cgColor : NSColor.clear.cgColor)
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let borderColor: CGColor = (active && increaseContrast)
            ? theme.sepStrong.cgColor
            : NSColor.clear.cgColor
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if animated && !reduceMotion && lastPillColor != targetColor {
            let fade = CABasicAnimation(keyPath: "backgroundColor")
            fade.fromValue = pillLayer.presentation()?.backgroundColor ?? pillLayer.backgroundColor
            fade.toValue = targetColor
            fade.duration = WorkspaceHTMLStyle.pillTabDuration
            fade.timingFunction = WorkspaceHTMLStyle.calm
            pillLayer.add(fade, forKey: "stitch.tab-pill")
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pillLayer.frame = pillRect
        pillLayer.cornerRadius = min(pillRect.width, pillRect.height) / 2
        pillLayer.backgroundColor = targetColor
        pillLayer.borderColor = borderColor
        pillLayer.borderWidth = (active && increaseContrast) ? 1 : 0
        CATransaction.commit()
        lastPillColor = targetColor
    }

    override func layout() {
        super.layout()
        let bodyMidY = bounds.height / 2
        closeButton.frame = CGRect(x: bounds.width - 23, y: floor(bodyMidY - 9), width: 18, height: 18)
        updatePillLayer(animated: false)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let next = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self
        )
        addTrackingArea(next)
        tracking = next
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        refresh()
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        refresh()
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        refresh()
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        refresh()
        return accepted
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    @objc private func selectTab() {
        activate?()
    }

    @objc private func closeTab() {
        close?()
    }

    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2 { close?() } else { super.otherMouseUp(with: event) }
    }

    override func mouseDown(with event: NSEvent) {
        let canvas = enclosingSpatialCanvas
        activate?()
        canvas?.beginPanelDrag(occurrence ?? .document(documentID), event: event)
    }

    override func mouseDragged(with event: NSEvent) {
        enclosingSpatialCanvas?.continuePanelDrag(event)
    }

    override func mouseUp(with event: NSEvent) {
        enclosingSpatialCanvas?.finishPanelDrag(event)
    }

    override func cancelOperation(_ sender: Any?) {
        enclosingSpatialCanvas?.cancelInteraction()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !breadcrumb else { return }
        let bodyMidY = bounds.height / 2
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast

        if active {
            let dotColor = isActiveTile
                ? theme.selectedRowInk.withAlphaComponent(editorFocused ? 1.0 : 0.55)
                : theme.selectedRowInk.withAlphaComponent(0.75)
            dotColor.setFill()
            NSBezierPath(ovalIn: CGRect(x: 11, y: round(bodyMidY - 2.5), width: 5, height: 5)).fill()
        }

        var cursorX: CGFloat = active ? 21 : 12
        let iconTint = active
            ? theme.ink
            : theme.workspaceMuted.withAlphaComponent(increaseContrast ? 1.0 : (hovered ? 0.95 : 0.80))
        if let rawIcon = WorkspaceIcons.image(documentKind.navigatorSymbol, size: 11.5, weight: .regular) {
            let tinted = NSImage(size: rawIcon.size, flipped: false) { rect in
                rawIcon.draw(in: rect)
                iconTint.set()
                rect.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: CGRect(x: cursorX, y: floor(bodyMidY - 6.5), width: 13, height: 13))
            cursorX += 18
        }

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let inactiveColor = theme.workspaceMuted.withAlphaComponent(increaseContrast ? 1.0 : (hovered ? 0.96 : 0.80))
        let trailingSpace: CGFloat = showsCloseAffordance ? 25 : 10
        (title as NSString).draw(
            in: CGRect(
                x: cursorX,
                y: floor(bodyMidY - 8),
                width: max(0, bounds.width - cursorX - trailingSpace),
                height: 17
            ),
            withAttributes: [
                .font: PurloryFonts.ui(11.5, weight: active ? .semibold : .regular),
                .foregroundColor: active ? theme.ink : inactiveColor,
                .paragraphStyle: paragraph
            ]
        )
        if window?.firstResponder === self {
            NSColor.keyboardFocusIndicatorColor.setStroke()
            let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 3, dy: 2), xRadius: 12, yRadius: 12)
            ring.lineWidth = 2
            ring.stroke()
        }
    }
}
