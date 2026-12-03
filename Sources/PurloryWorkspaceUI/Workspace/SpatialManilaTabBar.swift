import AppKit
import SwiftUI
import PurloryFoundation
import PurloryDocumentEngine

struct SpatialManilaTabBar: NSViewRepresentable {
    @Bindable var session: ProjectSession
    @Bindable var model: SpatialWorkspaceController
    let documentID: WritingDocumentID
    let theme: PurloryTheme

    func makeNSView(context: Context) -> SpatialManilaTabBarView { SpatialManilaTabBarView() }
    func updateNSView(_ view: SpatialManilaTabBarView, context: Context) {
        let slot = model.layout.slot(containing: .document(documentID))
        let activeID = slot?.tile.documentID ?? documentID
        let isActiveTile = (model.selectedTile == nil ? session.selectedDocumentID == activeID : model.selectedTile == .document(activeID))
        let editorFocused = (model.selectedTile == nil || model.selectedTile == .document(activeID))
            && session.selectedDocumentID == activeID
        view.configure(documents: (slot?.tabs ?? [documentID]).compactMap { session.documentPresentation($0) },
            active: activeID, theme: theme, quiet: model.whisperTyping,
            typewriter: model.typewriter, focus: model.focusDimming, canCreate: session.isEditorEditable,
            editorFocused: editorFocused, isActiveTile: isActiveTile,
            activate: { model.whisperTyping = false; model.open($0) }, close: { _ = model.close(.document($0)) },
            create: { model.open(documentID); _ = session.createDocument() },
            toggleTypewriter: { model.typewriter.toggle() }, toggleFocus: { model.focusDimming.toggle() })
        if case .tab(let anchor, let index) = model.previewTarget, slot?.contains(anchor) == true {
            view.showInsertion(at: index)
        } else { view.showInsertion(at: nil) }
    }
}

/// Opaque paper tabs. The scrolling strip owns tab hit testing; the canvas owns drag capture.
final class SpatialManilaTabBarView: NSView {
    static let height: CGFloat = 32
    private let scroll = NSScrollView()
    private let strip = FlippedView()
    private let plus = TabBarActionButton(frame: .zero)
    private let typewriter = TabBarActionButton(frame: .zero)
    private let focus = TabBarActionButton(frame: .zero)
    private(set) var tabs: [SpatialManilaTabButton] = []
    private var active: WritingDocumentID?
    private(set) var isActiveTile = true
    private var theme: PurloryTheme = .light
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
        let quiet: Bool
        let typewriter: Bool
        let focus: Bool
        let canCreate: Bool
        let editorFocused: Bool
        let isActiveTile: Bool
    }
    private var renderedConfiguration: RenderedConfiguration?
    private let insertion = InsertionMarker()
    private var insertionIndex: Int?
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true); setAccessibilityRole(.tabGroup)
        setAccessibilityLabel("원고 서류철"); setAccessibilityIdentifier("purlory.binder.tabs")
        scroll.drawsBackground = false; scroll.borderType = .noBorder
        scroll.hasHorizontalScroller = false; scroll.hasVerticalScroller = false
        scroll.horizontalScrollElasticity = .none; scroll.verticalScrollElasticity = .none
        scroll.documentView = strip
        addSubview(scroll); strip.addSubview(plus)
        insertion.wantsLayer = true; insertion.isHidden = true; insertion.setAccessibilityElement(false)
        strip.addSubview(insertion)
        addSubview(typewriter); addSubview(focus)
        configureButton(plus, symbol: "plus", label: "새 원고", id: "purlory.binder.new", action: #selector(newDocument))
        configureButton(typewriter, symbol: "align.vertical.center", label: "타자기 모드", id: "purlory.binder.typewriter", action: #selector(changeTypewriter))
        configureButton(focus, symbol: "circle.lefthalf.filled", label: "문단 집중 모드", id: "purlory.binder.focus", action: #selector(changeFocus))
    }
    required init?(coder: NSCoder) { nil }

    private func configureButton(_ button: TabBarActionButton, symbol: String, label: String, id: String, action: Selector) {
        button.target = self; button.action = action; button.isBordered = false
        button.title = ""; button.imagePosition = .imageOnly
        button.refusesFirstResponder = true
        button.image = WorkspaceIcons.image(symbol, size: 11)
        button.toolTip = label; button.setAccessibilityLabel(label); button.setAccessibilityIdentifier(id)
    }

    func configure(documents: [WritingDocument], active: WritingDocumentID, theme: PurloryTheme, quiet: Bool,
                   typewriter: Bool, focus: Bool, canCreate: Bool, editorFocused: Bool = true,
                   isActiveTile: Bool = true,
                   activate: @escaping (WritingDocumentID) -> Void, close: @escaping (WritingDocumentID) -> Void,
                   create: @escaping () -> Void, toggleTypewriter: @escaping () -> Void, toggleFocus: @escaping () -> Void) {
        self.create = create
        self.toggleTypewriter = toggleTypewriter; self.toggleFocus = toggleFocus
        let nextConfig = RenderedConfiguration(
            tabs: documents.map { RenderedTab(id: $0.id, title: $0.title.isEmpty ? "제목 없음" : $0.title) },
            active: active,
            theme: theme,
            quiet: quiet,
            typewriter: typewriter,
            focus: focus,
            canCreate: canCreate,
            editorFocused: editorFocused,
            isActiveTile: isActiveTile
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
        revealActive = revealActive || self.active != active || tabs.map(\.documentID) != documents.map(\.id)
        self.active = active; self.theme = theme; self.isActiveTile = isActiveTile
        let singleTab = documents.count <= 1
        let previous = Dictionary(uniqueKeysWithValues: tabs.map { ($0.documentID, $0) })
        for tab in tabs where !documents.contains(where: { $0.id == tab.documentID }) { tab.removeFromSuperview() }
        tabs = documents.map { document in
            let tab = previous[document.id] ?? SpatialManilaTabButton(documentID: document.id)
            tab.title = document.title.isEmpty ? "제목 없음" : document.title
            tab.active = document.id == active; tab.editorFocused = editorFocused
            tab.isActiveTile = isActiveTile; tab.isSingleTab = singleTab; tab.theme = theme
            tab.activate = { activate(document.id) }; tab.close = { close(document.id) }
            tab.alphaValue = quiet && !tab.active ? 0.35 : 1
            tab.setAccessibilityLabel(tab.title)
            tab.setAccessibilityValue(NSNumber(value: tab.active))
            tab.toolTip = tab.title
            if tab.superview == nil { strip.addSubview(tab) }
            tab.refresh(); return tab
        }
        for (index, tab) in tabs.enumerated() {
            // A selected tab supplies its own silhouette; separators belong only
            // between neighboring inactive labels on the shared strip.
            tab.showsTrailingSeparator = !singleTab && !tab.active && index + 1 < tabs.count && !tabs[index + 1].active
            tab.needsDisplay = true
        }
        plus.isEnabled = canCreate; plus.quiet = quiet
        self.typewriter.selected = typewriter; self.typewriter.quiet = quiet
        self.focus.selected = focus; self.focus.quiet = quiet
        for button in [plus, self.typewriter, self.focus] {
            button.theme = theme; button.refresh()
            button.setAccessibilityValue(NSNumber(value: button.selected))
        }
        insertion.layer?.backgroundColor = theme.novel.cgColor
        if let activeTab = tabs.first(where: \.active) {
            strip.addSubview(activeTab, positioned: .above, relativeTo: nil)
        }
        strip.addSubview(insertion, positioned: .above, relativeTo: nil)
        needsLayout = true; needsDisplay = true
    }

    func showInsertion(at index: Int?) {
        guard insertionIndex != index else { return }
        insertionIndex = index; insertion.isHidden = index == nil; needsLayout = true
    }

    override func layout() {
        super.layout()
        let barHeight = bounds.height > 0 ? bounds.height : Self.height
        let buttonY = floor((barHeight - 26) / 2)
        scroll.frame = CGRect(x: 0, y: 0, width: max(0, bounds.width - 64), height: barHeight)
        typewriter.frame = CGRect(x: max(0, bounds.width - 60), y: buttonY, width: 26, height: 26)
        focus.frame = CGRect(x: max(0, bounds.width - 32), y: buttonY, width: 26, height: 26)
        var x: CGFloat = 4
        for tab in tabs {
            let measured = (tab.title as NSString).size(withAttributes: [.font: PurloryFonts.ui(11.5, weight: .semibold)]).width
            let width = min(220, max(112, ceil(measured) + 64))
            tab.frame = CGRect(x: x, y: 0, width: width, height: barHeight)
            x += width - 1
        }
        plus.frame = CGRect(x: x + 3, y: buttonY, width: 26, height: 26)
        strip.frame = CGRect(x: 0, y: 0, width: max(scroll.bounds.width, x + 34), height: barHeight)
        if let index = insertionIndex {
            let edge = tabs.indices.contains(index) ? tabs[index].frame.minX : (tabs.last?.frame.maxX ?? 4)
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
        if tabs.count <= 1 {
            // Single-tab headers sit flush on the tile's paper surface with no recessed strip or divider.
            tileSurface.setFill(); bounds.fill()
            return
        }
        theme.cardSurface.setFill(); bounds.fill()
        theme.borderHairline.setStroke()
        let line = NSBezierPath(); line.lineWidth = 1 / (window?.backingScaleFactor ?? 2)
        line.move(to: CGPoint(x: 0, y: bounds.maxY - line.lineWidth / 2))
        line.line(to: CGPoint(x: bounds.maxX, y: bounds.maxY - line.lineWidth / 2)); line.stroke()
    }

    func dropTarget(at point: CGPoint) -> SpatialDropTarget? {
        guard bounds.contains(point), let active else { return nil }
        let local = strip.convert(point, from: self)
        let index = tabs.firstIndex { local.x < $0.frame.midX } ?? tabs.count
        return .tab(.document(active), index: index)
    }

    @objc private func newDocument() { create?() }
    @objc private func changeTypewriter() { toggleTypewriter?() }
    @objc private func changeFocus() { toggleFocus?() }
    private final class FlippedView: NSView { override var isFlipped: Bool { true } }
    private final class InsertionMarker: NSView { override func hitTest(_ point: NSPoint) -> NSView? { nil } }
    private final class TabBarActionButton: WorkspaceHTMLButton {
        var quiet = false
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func refresh() {
            super.refresh()
            let active = selected || isHighlighted
            layer?.backgroundColor = (active ? theme.ink.withAlphaComponent(0.08) : (hovered ? theme.hover : .clear)).cgColor
            contentTintColor = selected ? theme.blue : (isEnabled ? theme.ink : theme.ink2)
            if quiet {
                alphaValue = 0.35
            } else if selected || hovered || isHighlighted || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
                alphaValue = 1.0
            } else {
                alphaValue = 0.55
            }
        }
    }
}

final class SpatialManilaTabButton: NSButton {
    let documentID: WritingDocumentID
    var active = false
    var editorFocused = true
    var isActiveTile = true
    var isSingleTab = false
    var showsTrailingSeparator = false
    var theme: PurloryTheme = .light
    var activate: (() -> Void)?
    var close: (() -> Void)?
    private let closeButton = WorkspacePouchButton(frame: .zero)
    private var hovered = false
    private var tracking: NSTrackingArea?
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(documentID: WritingDocumentID) {
        self.documentID = documentID
        super.init(frame: .zero)
        isBordered = false; setButtonType(.momentaryChange)
        target = self; action = #selector(selectTab)
        setAccessibilityRole(.radioButton)
        setAccessibilityIdentifier("purlory.binder.tab.\(documentID.rawValue.uuidString)")
        closeButton.isBordered = false; closeButton.draggable = false; closeButton.refusesFirstResponder = true
        closeButton.title = ""; closeButton.imagePosition = .imageOnly
        closeButton.target = self; closeButton.action = #selector(closeTab)
        closeButton.image = WorkspaceIcons.image("xmark", size: 9)
        closeButton.toolTip = "원고 탭 닫기"; closeButton.setAccessibilityLabel("원고 탭 닫기")
        closeButton.setAccessibilityIdentifier("purlory.binder.close.\(documentID.rawValue.uuidString)")
        addSubview(closeButton)
    }
    required init?(coder: NSCoder) { nil }
    func refresh() {
        closeButton.theme = theme; closeButton.refresh()
        closeButton.alphaValue = hovered || window?.firstResponder === self ? 1 : 0
        needsDisplay = true; needsLayout = true
    }
    override func layout() {
        super.layout()
        let top: CGFloat = isSingleTab ? 0 : 4
        let bodyMidY = top + (bounds.height - top) / 2
        closeButton.frame = CGRect(x: bounds.width - 26, y: floor(bodyMidY - 10), width: 20, height: 20)
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let next = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(next); tracking = next
    }
    override func mouseEntered(with event: NSEvent) { hovered = true; refresh() }
    override func mouseExited(with event: NSEvent) { hovered = false; refresh() }
    override func becomeFirstResponder() -> Bool { let accepted = super.becomeFirstResponder(); refresh(); return accepted }
    override func resignFirstResponder() -> Bool { let accepted = super.resignFirstResponder(); refresh(); return accepted }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    @objc private func selectTab() { activate?() }
    @objc private func closeTab() { close?() }
    override func otherMouseUp(with event: NSEvent) { if event.buttonNumber == 2 { close?() } else { super.otherMouseUp(with: event) } }
    override func mouseDown(with event: NSEvent) {
        let canvas = enclosingSpatialCanvas
        activate?()
        canvas?.beginPanelDrag(.document(documentID), event: event)
    }
    override func mouseDragged(with event: NSEvent) { enclosingSpatialCanvas?.continuePanelDrag(event) }
    override func mouseUp(with event: NSEvent) { enclosingSpatialCanvas?.finishPanelDrag(event) }
    override func cancelOperation(_ sender: Any?) { enclosingSpatialCanvas?.cancelInteraction() }

    override func draw(_ dirtyRect: NSRect) {
        let pixel = 1 / (window?.backingScaleFactor ?? 2)
        let top: CGFloat = isSingleTab ? 0 : 4
        let bottom = bounds.height
        let left: CGFloat = 6, right = bounds.width - 6, r: CGFloat = 6
        let bodyMidY = top + (bottom - top) / 2
        let tileSurface = isActiveTile ? theme.editorSurface : theme.inactiveEditorSurface
        if active {
            if !isSingleTab {
                // Clear the strip's bottom hairline across this tab so the continuous paper seam owns the transition.
                theme.cardSurface.setFill()
                CGRect(x: 0, y: bottom - pixel, width: bounds.width, height: pixel).fill()

                let path = NSBezierPath()
                path.move(to: CGPoint(x: 0, y: bottom))
                path.curve(to: CGPoint(x: left, y: bottom - r), controlPoint1: CGPoint(x: left, y: bottom), controlPoint2: CGPoint(x: left, y: bottom))
                path.line(to: CGPoint(x: left, y: top + r))
                path.curve(to: CGPoint(x: left + r, y: top), controlPoint1: CGPoint(x: left, y: top), controlPoint2: CGPoint(x: left, y: top))
                path.line(to: CGPoint(x: right - r, y: top))
                path.curve(to: CGPoint(x: right, y: top + r), controlPoint1: CGPoint(x: right, y: top), controlPoint2: CGPoint(x: right, y: top))
                path.line(to: CGPoint(x: right, y: bottom - r))
                path.curve(to: CGPoint(x: bounds.width, y: bottom), controlPoint1: CGPoint(x: right, y: bottom), controlPoint2: CGPoint(x: right, y: bottom))
                tileSurface.setFill(); path.fill()

                let half = pixel / 2
                let seam = NSBezierPath()
                seam.lineWidth = pixel
                seam.move(to: CGPoint(x: 0, y: bottom - half))
                seam.curve(
                    to: CGPoint(x: left + half, y: bottom - r),
                    controlPoint1: CGPoint(x: left + half, y: bottom - half),
                    controlPoint2: CGPoint(x: left + half, y: bottom - half)
                )
                seam.line(to: CGPoint(x: left + half, y: top + r))
                seam.curve(
                    to: CGPoint(x: left + r, y: top + half),
                    controlPoint1: CGPoint(x: left + half, y: top + half),
                    controlPoint2: CGPoint(x: left + half, y: top + half)
                )
                seam.line(to: CGPoint(x: right - r, y: top + half))
                seam.curve(
                    to: CGPoint(x: right - half, y: top + r),
                    controlPoint1: CGPoint(x: right - half, y: top + half),
                    controlPoint2: CGPoint(x: right - half, y: top + half)
                )
                seam.line(to: CGPoint(x: right - half, y: bottom - r))
                seam.curve(
                    to: CGPoint(x: bounds.width, y: bottom - half),
                    controlPoint1: CGPoint(x: right - half, y: bottom - half),
                    controlPoint2: CGPoint(x: right - half, y: bottom - half)
                )
                theme.borderHairline.setStroke()
                seam.stroke()
            }

            theme.novel.withAlphaComponent(editorFocused ? 1.0 : 0.25).setFill()
            NSBezierPath(ovalIn: CGRect(x: 15, y: round(bodyMidY - 3), width: 6, height: 6)).fill()
        } else if !isSingleTab && showsTrailingSeparator {
            theme.borderHairline.setFill()
            CGRect(x: bounds.width - 1, y: floor((bounds.height - 14) / 2), width: pixel, height: 14).fill()
        }
        let textX: CGFloat = active ? 27 : 15
        let paragraph = NSMutableParagraphStyle(); paragraph.lineBreakMode = .byTruncatingTail
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let inactiveColor = theme.workspaceMuted.withAlphaComponent(increaseContrast ? 1.0 : (hovered ? 0.96 : 0.78))
        (title as NSString).draw(in: CGRect(x: textX, y: floor(bodyMidY - 8) + 1, width: max(0, bounds.width - textX - 29), height: 17),
            withAttributes: [.font: PurloryFonts.ui(11.5, weight: active ? .semibold : .regular),
                .foregroundColor: active ? theme.ink : inactiveColor, .paragraphStyle: paragraph])
        if window?.firstResponder === self {
            NSColor.keyboardFocusIndicatorColor.setStroke()
            let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 8, dy: 6), xRadius: 4, yRadius: 4)
            ring.lineWidth = 2; ring.stroke()
        }
    }
}
