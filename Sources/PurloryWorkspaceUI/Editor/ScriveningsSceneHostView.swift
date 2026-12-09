import AppKit
import PurloryDocumentEngine
import PurloryFoundation
import PurloryInference
import PurloryStorage

/// Auto-sizing host for a single materialized scene inside a Scrivenings stream.
///
/// Renders a calm editorial hairline divider + scene header above an isolated TextKit 1 `BlockTextView`.
/// Strictly opaque surface (zero vibrancy / zero stacked glass) aligned to `#325` themes and `#327` docked chrome.
@MainActor
final class ScriveningsSceneHostView: NSView, NSTextViewDelegate {
    let sceneID: WritingDocumentID
    let sceneIndex: Int
    let textView: BlockTextView

    private let hairlineView = NSView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let indexLabel = NSTextField(labelWithString: "")

    var theme: PurloryTheme = .light {
        didSet {
            guard theme != oldValue else { return }
            applyPresentation()
        }
    }
    var increaseContrast: Bool = false {
        didSet {
            guard increaseContrast != oldValue else { return }
            applyPresentation()
        }
    }
    var showsTopDivider: Bool = true {
        didSet { hairlineView.isHidden = !showsTopDivider }
    }
    var sceneTitle: String = "" {
        didSet { titleLabel.stringValue = sceneTitle.isEmpty ? "제목 없음" : sceneTitle }
    }

    var isSynchronizingExternalText = false

    // Host lifecycle & interaction callbacks routed back to ScriveningsScrollView / ScriveningsController.
    var onDidActivate: ((WritingDocumentID, BlockTextView) -> Void)?
    var onTextDidChange: ((WritingDocumentID, DocumentSource, BlockTextView) -> Void)?
    var onSelectionDidChange: ((WritingDocumentID, BlockTextView) -> Void)?
    var onDidEndEditing: ((WritingDocumentID, BlockTextView) -> Void)?
    var onHeightDidChange: ((WritingDocumentID, CGFloat) -> Void)?
    var onBoundaryCommand: ((WritingDocumentID, ScriveningsController.BoundaryDirection, CGFloat) -> Bool)?
    var onCompletionCommand: ((WritingDocumentID, BlockTextView, Selector) -> Bool)?

    private var lastReportedHeight: CGFloat = 0

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    init(
        sceneID: WritingDocumentID,
        sceneIndex: Int,
        title: String,
        documentIdentity: EditorDocumentIdentity,
        theme: PurloryTheme,
        lineSpacing: CGFloat,
        baseFontSize: CGFloat,
        proseLayout: EditorProseLayout,
        increaseContrast: Bool,
        isEditable: Bool,
        assetCatalog: ProjectAssetCatalog?,
        assetImporter: (@MainActor (Data, String) async throws -> ProjectAssetCatalog)?
    ) {
        self.sceneID = sceneID
        self.sceneIndex = sceneIndex
        self.theme = theme
        self.increaseContrast = increaseContrast
        self.sceneTitle = title
        self.showsTopDivider = sceneIndex > 0

        self.textView = BlockTextView.makeScriveningsHost(
            documentIdentity: documentIdentity,
            theme: theme,
            lineSpacing: lineSpacing,
            baseFontSize: baseFontSize,
            proseLayout: proseLayout,
            increaseContrast: increaseContrast,
            isEditable: isEditable,
            assetCatalog: assetCatalog,
            assetImporter: assetImporter
        )
        super.init(frame: .zero)

        wantsLayer = true
        layer?.masksToBounds = false
        layer?.cornerRadius = 0

        setAccessibilityElement(false)
        setAccessibilityIdentifier("purlory.scrivenings.scene.\(sceneID.rawValue.uuidString)")

        hairlineView.wantsLayer = true
        hairlineView.isHidden = !showsTopDivider
        hairlineView.setAccessibilityIdentifier("purlory.scrivenings.divider.\(sceneIndex)")
        addSubview(hairlineView)

        titleLabel.stringValue = title.isEmpty ? "제목 없음" : title
        titleLabel.font = PurloryFonts.ui(11, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setAccessibilityIdentifier("purlory.scrivenings.header.\(sceneID.rawValue.uuidString)")
        addSubview(titleLabel)

        indexLabel.stringValue = "\(sceneIndex + 1)"
        indexLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular)
        indexLabel.alignment = .right
        indexLabel.maximumNumberOfLines = 1
        addSubview(indexLabel)

        textView.delegate = self
        textView.editorDidActivate = { [weak self] in
            guard let self else { return }
            self.onDidActivate?(self.sceneID, self.textView)
        }
        addSubview(textView)

        applyPresentation()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    func loadMarkdown(_ markdown: String) {
        isSynchronizingExternalText = true
        textView.load(markdown: markdown)
        isSynchronizingExternalText = false
        relayoutAndMeasure(notifyParent: false)
    }

    func applyPresentation(
        theme: PurloryTheme? = nil,
        lineSpacing: CGFloat? = nil,
        baseFontSize: CGFloat? = nil,
        proseLayout: EditorProseLayout? = nil,
        increaseContrast: Bool? = nil,
        isEditable: Bool? = nil
    ) {
        if let theme { self.theme = theme }
        if let increaseContrast { self.increaseContrast = increaseContrast }

        let resolvedContrast = self.increaseContrast || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        layer?.backgroundColor = self.theme.editorSurface.cgColor
        hairlineView.layer?.backgroundColor = (resolvedContrast ? self.theme.sepStrong : self.theme.borderHairline).cgColor
        titleLabel.textColor = resolvedContrast ? self.theme.ink2 : self.theme.ink3
        indexLabel.textColor = resolvedContrast ? self.theme.ink3 : self.theme.mutedInk

        let wasRestyling = textView.isRestylingPresentation
        textView.isRestylingPresentation = true
        var needsRestyle = false
        if textView.palette != self.theme {
            textView.palette = self.theme
            textView.insertionPointColor = self.theme.caret
            needsRestyle = true
        }
        if let lineSpacing, textView.lineSpacing != lineSpacing {
            textView.lineSpacing = lineSpacing
            needsRestyle = true
        }
        if let baseFontSize, textView.baseFontSize != baseFontSize {
            textView.baseFontSize = baseFontSize
            needsRestyle = true
        }
        if let proseLayout, textView.proseLayout != proseLayout {
            textView.proseLayout = proseLayout
            needsRestyle = true
        }
        if textView.increaseContrast != self.increaseContrast {
            textView.increaseContrast = self.increaseContrast
            needsRestyle = true
        }
        if let isEditable {
            if !isEditable, textView.hasMarkedText() {
                textView.unmarkText()
                textView.didChangeText()
            }
            textView.isEditable = isEditable
        }
        textView.isRestylingPresentation = wasRestyling

        if needsRestyle {
            textView.restyleAll()
            relayoutAndMeasure(notifyParent: true)
        }
    }

    /// Computes exact total host height (header + measured auto-sizing `BlockTextView`) for `width`.
    @discardableResult
    func relayoutAndMeasure(forWidth width: CGFloat? = nil, notifyParent: Bool) -> CGFloat {
        let hostWidth = max(220, width ?? bounds.width)
        let headerHeight = ScriveningsController.defaultHeaderHeight
        let sideInset = EditorMetrics.workspaceSideInset(
            forWidth: hostWidth,
            windowWidth: window?.frame.width ?? hostWidth
        )
        let contentWidth = max(120, hostWidth - sideInset * 2)

        hairlineView.frame = CGRect(x: sideInset, y: 6, width: contentWidth, height: 1)
        let indexWidth: CGFloat = 28
        titleLabel.frame = CGRect(
            x: sideInset,
            y: 14,
            width: max(60, contentWidth - indexWidth - 8),
            height: 16
        )
        indexLabel.frame = CGRect(
            x: sideInset + contentWidth - indexWidth,
            y: 15,
            width: indexWidth,
            height: 14
        )

        let editorHeight = textView.scriveningsMeasuredHeight(
            forWidth: hostWidth,
            minimumHeight: ScriveningsController.defaultMinimumEditorHeight
        )
        let editorFrame = CGRect(x: 0, y: headerHeight, width: hostWidth, height: editorHeight)
        if textView.frame != editorFrame {
            textView.frame = editorFrame
        }

        let totalHeight = ceil(headerHeight + editorHeight)
        if abs(totalHeight - lastReportedHeight) > 0.5 {
            lastReportedHeight = totalHeight
            if notifyParent {
                onHeightDidChange?(sceneID, totalHeight)
            }
        }
        return totalHeight
    }

    override func layout() {
        super.layout()
        guard bounds.width > 0 else { return }
        relayoutAndMeasure(forWidth: bounds.width, notifyParent: true)
    }

    // MARK: - NSTextViewDelegate

    func textDidChange(_ notification: Notification) {
        guard !isSynchronizingExternalText,
              let editor = notification.object as? BlockTextView,
              editor === textView
        else { return }

        let source = editor.serializedSource()
        relayoutAndMeasure(notifyParent: true)
        onTextDidChange?(sceneID, source, editor)
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard !isSynchronizingExternalText,
              let editor = notification.object as? BlockTextView,
              editor === textView
        else { return }

        let isUndoingOrRedoing = editor.undoManager?.isUndoing == true
            || editor.undoManager?.isRedoing == true
        if (editor.layoutManager as? PurloryLayoutManager)?.processingStorageEdit == true
            || editor.activeTextChangeDepth > 0
            || editor.activePasteDepth > 0
            || isUndoingOrRedoing
        {
            DispatchQueue.main.async { [weak self, weak editor] in
                guard let self, let editor, editor === self.textView else { return }
                self.finishSelectionChange(editor, suppressInlineMathCollapse: isUndoingOrRedoing)
            }
            return
        }
        finishSelectionChange(editor, suppressInlineMathCollapse: false)
    }

    private func finishSelectionChange(_ editor: BlockTextView, suppressInlineMathCollapse: Bool) {
        editor.syncTypingAttributes()
        editor.syncImageSelection()
        editor.refreshRenderedBlocks(collapseInlineMath: !suppressInlineMathCollapse)
        editor.scheduleEditingOverlayRefresh()
        editor.updateSelectionToolbar()
        editor.workspaceInteraction?.selectionDidChange()
        onSelectionDidChange?(sceneID, editor)
    }

    func textDidEndEditing(_ notification: Notification) {
        guard let editor = notification.object as? BlockTextView, editor === textView else { return }
        onDidEndEditing?(sceneID, editor)
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard let editor = textView as? BlockTextView, editor === self.textView else { return false }

        // Hangul IME safety: never intercept arrow boundary jumps or Ghost shortcuts during active composition.
        if editor.hasMarkedText() {
            return false
        }

        if commandSelector == #selector(NSStandardKeyBindingResponding.moveUp(_:)) {
            if editor.scriveningsIsCaretOnFirstVisualLine() {
                let x = editor.scriveningsCaretVisualX()
                return onBoundaryCommand?(sceneID, .previous, x) ?? false
            }
            return false
        }

        if commandSelector == #selector(NSStandardKeyBindingResponding.moveDown(_:)) {
            if editor.scriveningsIsCaretOnLastVisualLine() {
                let x = editor.scriveningsCaretVisualX()
                return onBoundaryCommand?(sceneID, .next, x) ?? false
            }
            return false
        }

        return onCompletionCommand?(sceneID, editor, commandSelector) ?? false
    }
}
