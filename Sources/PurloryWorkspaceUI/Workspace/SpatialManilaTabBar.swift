import AppKit
import PurloryDocumentEngine
import PurloryFoundation
import SwiftUI

struct SpatialManilaTabBar: NSViewRepresentable {
    @Bindable var session: ProjectSession
    @Bindable var model: SpatialWorkspaceController
    let documentID: WritingDocumentID
    let theme: PurloryTheme
    var leadingInset: CGFloat = 0
    var showNavigator: (() -> Void)?

    func makeNSView(context: Context) -> SpatialManilaTabBarView {
        SpatialManilaTabBarView()
    }

    func updateNSView(_ view: SpatialManilaTabBarView, context: Context) {
        let slot = model.layout.slot(containing: .document(documentID))
        let activeID = slot?.tile.documentID ?? documentID
        let isActiveTile = (model.selectedTile == nil ? session.selectedDocumentID == activeID : model
            .selectedTile == .document(activeID))
        let editorFocused = (model.selectedTile == nil || model.selectedTile == .document(activeID))
            && session.selectedDocumentID == activeID
        // Keep the docked tab strip immune to typing-driven whisperTyping updates so tab chrome never flickers or
        // jitters.
        view.configure(documents: (slot?.tabs ?? [documentID]).compactMap { session.documentPresentation($0) },
                       active: activeID, theme: theme, quiet: false,
                       typewriter: model.typewriter, focus: model.focusDimming, canCreate: session.isEditorEditable,
                       editorFocused: editorFocused, isActiveTile: isActiveTile,
                       leadingInset: leadingInset,
                       showNavigator: showNavigator,
                       activate: { model.whisperTyping = false
                           model.open($0)
                       }, close: { _ = model.close(.document($0)) },
                       create: { model.open(documentID)
                           _ = session.createDocument()
                       },
                       toggleTypewriter: { model.typewriter.toggle() }, toggleFocus: { model.focusDimming.toggle() })
        if case .tab(let anchor, let index) = model.previewTarget, slot?.contains(anchor) == true {
            view.showInsertion(at: index)
        } else { view.showInsertion(at: nil) }
    }
}

/// Calm, minimal docked document tabs aligned flush to the opaque editorial surface with hairline dividers.
/// The scrolling strip owns tab hit testing; the canvas owns drag capture.
final class SpatialManilaTabBarView: NSView {
    static let height: CGFloat = 32
    private let scroll = NSScrollView()
    private let strip = FlippedView()
    private let reopenNavigator = TabBarActionButton(frame: .zero)
    private let plus = TabBarActionButton(frame: .zero)
    private let typewriter = TabBarActionButton(frame: .zero)
    private let focus = TabBarActionButton(frame: .zero)
    private(set) var tabs: [SpatialManilaTabButton] = []
    private var active: WritingDocumentID?
    private(set) var isActiveTile = true
    private var theme: PurloryTheme = .light
    private var leadingInset: CGFloat = 0
    private var showNavigator: (() -> Void)?
    private var create: (() -> Void)?
    private var toggleTypewriter: (() -> Void)?
    private var toggleFocus: (() -> Void)?
    private var revealActive = true
    private struct RenderedTab: Equatable {
        let id: WritingDocumentID
        let title: String
    }

    private struct RenderedConfiguration: Equatable {
        let tabs: [RenderedTab]
        let active: WritingDocumentID
        let theme: PurloryTheme
        let typewriter: Bool
        let focus: Bool
        let canCreate: Bool
        let editorFocused: Bool
        let isActiveTile: Bool
        let leadingInset: CGFloat
        let showsReopenNavigator: Bool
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
        addSubview(typewriter)
        addSubview(focus)
        configureButton(
            reopenNavigator,
            symbol: "sidebar.left",
            label: "문서 목록 보이기",
            id: "purlory.binder.show-navigator",
            action: #selector(openNavigator)
        )
        reopenNavigator.isHidden = true
        configureButton(plus, symbol: "plus", label: "새 원고", id: "purlory.binder.new", action: #selector(newDocument))
        configureButton(
            typewriter,
            symbol: "align.vertical.center",
            label: "타자기 모드",
            id: "purlory.binder.typewriter",
            action: #selector(changeTypewriter)
        )
        configureButton(
            focus,
            symbol: "circle.lefthalf.filled",
            label: "문단 집중 모드",
            id: "purlory.binder.focus",
            action: #selector(changeFocus)
        )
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
        button.image = WorkspaceIcons.image(symbol, size: 11)
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.setAccessibilityIdentifier(id)
    }

    func configure(documents: [WritingDocument], active: WritingDocumentID, theme: PurloryTheme, quiet: Bool = false,
                   typewriter: Bool, focus: Bool, canCreate: Bool, editorFocused: Bool = true,
                   isActiveTile: Bool = true, leadingInset: CGFloat = 0, showNavigator: (() -> Void)? = nil,
                   activate: @escaping (WritingDocumentID) -> Void, close: @escaping (WritingDocumentID) -> Void,
                   create: @escaping () -> Void, toggleTypewriter: @escaping () -> Void,
                   toggleFocus: @escaping () -> Void) {
        _ = quiet
        self.create = create
        self.showNavigator = showNavigator
        self.toggleTypewriter = toggleTypewriter
        self.toggleFocus = toggleFocus
        let nextConfig = RenderedConfiguration(
            tabs: documents.map { RenderedTab(id: $0.id, title: $0.title.isEmpty ? "제목 없음" : $0.title) },
            active: active,
            theme: theme,
            typewriter: typewriter,
            focus: focus,
            canCreate: canCreate,
            editorFocused: editorFocused,
            isActiveTile: isActiveTile,
            leadingInset: leadingInset,
            showsReopenNavigator: showNavigator != nil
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
        reopenNavigator.isHidden = showNavigator == nil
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
            tab.showsLeadingSeparator = !singleTab && tab.active && index > 0
            tab
                .showsTrailingSeparator = !singleTab &&
                (tab.active || (index + 1 < tabs.count && !tabs[index + 1].active))
            tab.needsDisplay = true
        }
        plus.isEnabled = canCreate
        self.typewriter.selected = typewriter
        self.focus.selected = focus
        for button in [reopenNavigator, plus, self.typewriter, self.focus] {
            button.theme = theme
            button.refresh()
            button.setAccessibilityValue(NSNumber(value: button.selected))
        }
        insertion.layer?.backgroundColor = theme.novel.cgColor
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
        let barHeight = bounds.height > 0 ? bounds.height : Self.height
        let buttonY = floor((barHeight - 26) / 2)
        var scrollStartX = max(0, leadingInset)
        if !reopenNavigator.isHidden {
            reopenNavigator.frame = CGRect(x: scrollStartX, y: buttonY, width: 26, height: 26)
            scrollStartX += 30
        } else {
            reopenNavigator.frame = .zero
        }
        scroll.frame = CGRect(x: scrollStartX, y: 0, width: max(0, bounds.width - scrollStartX - 64), height: barHeight)
        typewriter.frame = CGRect(x: max(0, bounds.width - 60), y: buttonY, width: 26, height: 26)
        focus.frame = CGRect(x: max(0, bounds.width - 32), y: buttonY, width: 26, height: 26)
        var x: CGFloat = 0
        for tab in tabs {
            let measured = (tab.title as NSString).size(withAttributes: [.font: PurloryFonts.ui(
                11.5,
                weight: .semibold
            )]).width
            let width = min(220, max(112, ceil(measured) + 64))
            tab.frame = CGRect(x: x, y: 0, width: width, height: barHeight)
            x += width
        }
        plus.frame = CGRect(x: x + 4, y: buttonY, width: 26, height: 26)
        strip.frame = CGRect(x: 0, y: 0, width: max(scroll.bounds.width, x + 34), height: barHeight)
        if let index = insertionIndex {
            let edge = tabs.indices.contains(index) ? tabs[index].frame.minX : (tabs.last?.frame.maxX ?? 0)
            insertion.frame = CGRect(x: edge, y: floor((barHeight - 22) / 2), width: 2, height: 22)
        }
        if revealActive, let tab = tabs.first(where: \.active) {
            let trailing: CGFloat = tab === tabs.last ? 34 : 0
            tab.scrollToVisible(CGRect(x: 0, y: 0, width: tab.bounds.width + trailing, height: tab.bounds.height))
            revealActive = false
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let tileSurface = isActiveTile ? theme.editorSurface : theme.inactiveEditorSurface
        let path = NSBezierPath(roundedRect: bounds, xRadius: PurloryRadius.paper, yRadius: PurloryRadius.paper)
        if tabs.count <= 1 {
            tileSurface.setFill()
            path.fill()
            return
        }
        theme.cardSurface.setFill()
        path.fill()
        if NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
            theme.sepStrong.setFill()
            CGRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).fill()
        }
    }

    func dropTarget(at point: CGPoint) -> SpatialDropTarget? {
        guard bounds.contains(point), let active else { return nil }
        let local = strip.convert(point, from: self)
        let index = tabs.firstIndex { local.x < $0.frame.midX } ?? tabs.count
        return .tab(.document(active), index: index)
    }

    @objc private func openNavigator() {
        showNavigator?()
    }

    @objc private func newDocument() {
        create?()
    }

    @objc private func changeTypewriter() {
        toggleTypewriter?()
    }

    @objc private func changeFocus() {
        toggleFocus?()
    }

    private final class FlippedView: NSView { override var isFlipped: Bool {
        true
    } }
    private final class InsertionMarker: NSView { override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    } }
    private final class TabBarActionButton: WorkspaceHTMLButton {
        override var mouseDownCanMoveWindow: Bool {
            false
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
            true
        }

        override func refresh() {
            super.refresh()
            layer?.cornerRadius = PurloryRadius.pill
            let active = selected || isHighlighted
            layer?.backgroundColor = (active ? theme.activeBg : (hovered ? theme.hover : .clear)).cgColor
            contentTintColor = selected ? theme.blue : (isEnabled ? theme.ink : theme.ink2)
            if selected || hovered || isHighlighted || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
                alphaValue = 1.0
            } else {
                alphaValue = 0.55
            }
        }
    }
}

/// SwiftUI draws the breadcrumb. Reuse the tab's native drag, cancellation and activation handling.
struct SpatialBreadcrumbButton: NSViewRepresentable {
    let documentID: WritingDocumentID
    let title: String
    let activate: () -> Void

    func makeNSView(context: Context) -> SpatialManilaTabButton {
        SpatialManilaTabButton(documentID: documentID, breadcrumb: true)
    }

    func updateNSView(_ view: SpatialManilaTabButton, context: Context) {
        view.activate = activate
        view.setAccessibilityLabel(title)
        view.setAccessibilityValue(NSNumber(value: true))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SpatialManilaTabButton, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

final class SpatialManilaTabButton: NSButton {
    let documentID: WritingDocumentID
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
    private var hovered = false
    private var tracking: NSTrackingArea?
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
        isBordered = false
        setButtonType(.momentaryChange)
        target = self
        action = #selector(selectTab)
        setAccessibilityRole(.radioButton)
        setAccessibilityIdentifier("purlory.binder.tab.\(documentID.rawValue.uuidString)")
        guard !breadcrumb else { return }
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
        closeButton.alphaValue = hovered || window?.firstResponder === self ? 1 : 0
        needsDisplay = true
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let bodyMidY = bounds.height / 2
        closeButton.frame = CGRect(x: bounds.width - 26, y: floor(bodyMidY - 10), width: 20, height: 20)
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
        canvas?.beginPanelDrag(.document(documentID), event: event)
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
        let tileSurface = isActiveTile ? theme.editorSurface : theme.inactiveEditorSurface
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let hairlineColor = increaseContrast ? theme.sepStrong : theme.borderHairline

        if active {
            if !isSingleTab {
                let pillRect = bounds.insetBy(dx: 4, dy: 4)
                let pillPath = NSBezierPath(
                    roundedRect: pillRect,
                    xRadius: pillRect.height / 2,
                    yRadius: pillRect.height / 2
                )
                tileSurface.setFill()
                pillPath.fill()
                if increaseContrast {
                    hairlineColor.setStroke()
                    pillPath.lineWidth = 1
                    pillPath.stroke()
                }
            }

            theme.novel.withAlphaComponent(editorFocused ? 1.0 : 0.28).setFill()
            NSBezierPath(ovalIn: CGRect(x: 14, y: round(bodyMidY - 3), width: 6, height: 6)).fill()
        } else {
            if !isSingleTab, hovered {
                let pillRect = bounds.insetBy(dx: 4, dy: 4)
                theme.hover.setFill()
                NSBezierPath(roundedRect: pillRect, xRadius: pillRect.height / 2, yRadius: pillRect.height / 2).fill()
            }
        }
        let textX: CGFloat = active ? 26 : 14
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let inactiveColor = theme.workspaceMuted.withAlphaComponent(increaseContrast ? 1.0 : (hovered ? 0.96 : 0.78))
        (title as NSString).draw(
            in: CGRect(x: textX, y: floor(bodyMidY - 8), width: max(0, bounds.width - textX - 29), height: 17),
            withAttributes: [
                .font: PurloryFonts.ui(11.5, weight: active ? .semibold : .regular),
                .foregroundColor: active ? theme.ink : inactiveColor,
                .paragraphStyle: paragraph
            ]
        )
        if window?.firstResponder === self {
            NSColor.keyboardFocusIndicatorColor.setStroke()
            let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 4), xRadius: 3, yRadius: 3)
            ring.lineWidth = 2
            ring.stroke()
        }
    }
}
