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
    var onComposingDidChange: ((WritingDocumentID, Bool, BlockTextView) -> Void)?
    var onSelectionDidChange: ((WritingDocumentID, BlockTextView) -> Void)?
    var onDidEndEditing: ((WritingDocumentID, BlockTextView) -> Void)?
    var onHeightDidChange: ((WritingDocumentID, CGFloat) -> Void)?
    var onBoundaryCommand: ((WritingDocumentID, ScriveningsController.BoundaryDirection, CGFloat) -> Bool)?
    var onCompletionCommand: ((WritingDocumentID, BlockTextView, Selector) -> Bool)?

    private struct TrackedParagraphMetrics {
        let location: Int
        let height: CGFloat
        let newlineCount: Int
    }

    private var lastReportedHeight: CGFloat = 0
    private var lastUnclampedEditorHeight: CGFloat = ScriveningsController.defaultMinimumEditorHeight
    private var lastMeasuredEditorHeight: CGFloat = ScriveningsController.defaultMinimumEditorHeight
    private var lastLaidOutWidth: CGFloat = 0
    private var trackedParagraph: TrackedParagraphMetrics?
    private var trackedStorageGeneration: UInt64 = 0
    private var deferredExactMeasureTask: Task<Void, Never>?
    private(set) var fullRelayoutCount = 0

    override var isFlipped: Bool {
        true
    }

    override var isOpaque: Bool {
        true
    }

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
        sceneTitle = title
        showsTopDivider = sceneIndex > 0

        textView = BlockTextView.makeScriveningsHost(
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
            onDidActivate?(self.sceneID, textView)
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
        hairlineView.layer?.backgroundColor = (resolvedContrast ? self.theme.sepStrong : self.theme.borderHairline)
            .cgColor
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

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            deferredExactMeasureTask?.cancel()
            deferredExactMeasureTask = nil
        }
    }

    /// Computes exact total host height (header + measured auto-sizing `BlockTextView`) for `width`.
    @discardableResult
    func relayoutAndMeasure(forWidth width: CGFloat? = nil, notifyParent: Bool) -> CGFloat {
        fullRelayoutCount += 1
        deferredExactMeasureTask?.cancel()
        deferredExactMeasureTask = nil

        let hostWidth = max(220, width ?? bounds.width)
        lastLaidOutWidth = hostWidth
        let headerHeight = ScriveningsController.defaultHeaderHeight
        layoutHeader(forWidth: hostWidth)

        let unclampedHeight = textView.scriveningsUnclampedHeight(forWidth: hostWidth)
        let editorHeight = ceil(max(ScriveningsController.defaultMinimumEditorHeight, unclampedHeight))
        lastUnclampedEditorHeight = unclampedHeight
        lastMeasuredEditorHeight = editorHeight
        let editorFrame = CGRect(x: 0, y: headerHeight, width: hostWidth, height: editorHeight)
        if textView.frame != editorFrame {
            textView.frame = editorFrame
        }
        captureTrackedParagraph(forWidth: hostWidth, newlineCount: currentStorageNewlineCount())
        trackedStorageGeneration = textView.storageEditGeneration

        let totalHeight = ceil(headerHeight + editorHeight)
        if abs(totalHeight - lastReportedHeight) > 0.5 {
            lastReportedHeight = totalHeight
            if notifyParent {
                onHeightDidChange?(sceneID, totalHeight)
            }
        }
        return totalHeight
    }

    private func layoutHeader(forWidth hostWidth: CGFloat) {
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
    }

    private func currentStorageNewlineCount() -> Int {
        if let index = textView.mediaParagraphIndex,
           index.utf16Length == (textView.textStorage?.length ?? 0) {
            return index.newlineCount
        }
        var count = 0
        for unit in textView.string.utf16 where unit == 0x000A {
            count += 1
        }
        return count
    }

    private func captureTrackedParagraph(forWidth width: CGFloat, newlineCount: Int) {
        let ns = textView.string as NSString
        let caret = min(max(0, textView.selectedRange().location), ns.length)
        let para = ns.paragraphRange(for: NSRange(location: caret, length: 0))
        let height = textView.scriveningsSpanMeasuredHeight(forCharacterRange: para, width: width)
        trackedParagraph = TrackedParagraphMetrics(
            location: para.location,
            height: height,
            newlineCount: newlineCount
        )
    }

    private func applyIncrementalEditorHeight(
        _ nextUnclampedHeight: CGFloat,
        hostWidth: CGFloat,
        scheduleExactReconcile: Bool
    ) {
        let headerHeight = ScriveningsController.defaultHeaderHeight
        lastUnclampedEditorHeight = max(0, nextUnclampedHeight)
        let clampedEditorHeight = ceil(max(ScriveningsController.defaultMinimumEditorHeight, lastUnclampedEditorHeight))
        lastMeasuredEditorHeight = clampedEditorHeight
        let editorFrame = CGRect(x: 0, y: headerHeight, width: hostWidth, height: clampedEditorHeight)
        if textView.frame != editorFrame {
            textView.frame = editorFrame
        }
        let totalHeight = ceil(headerHeight + clampedEditorHeight)
        if abs(totalHeight - lastReportedHeight) > 0.5 {
            lastReportedHeight = totalHeight
            onHeightDidChange?(sceneID, totalHeight)
        }
        if scheduleExactReconcile {
            scheduleDeferredExactMeasure()
        }
    }

    private func scheduleDeferredExactMeasure() {
        deferredExactMeasureTask?.cancel()
        deferredExactMeasureTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let self, !self.textView.hasMarkedText() else { return }
            relayoutAndMeasure(notifyParent: true)
        }
    }

    /// Incrementally updates scene height after typing without running full-scene `ensureLayout(for: textContainer)`.
    private func updateHeightIncrementallyAfterEdit() {
        let hostWidth = max(220, bounds.width > 0 ? bounds.width : lastLaidOutWidth)
        let ns = textView.string as NSString
        let caret = min(max(0, textView.selectedRange().location), ns.length)
        let caretPara = ns.paragraphRange(for: NSRange(location: caret, length: 0))
        let editRange = textView.mediaState.lastEditedCharacterRange ?? NSRange(location: caret, length: 0)
        let editStart = min(max(0, editRange.location), ns.length)
        let editEnd = min(max(editStart, editRange.upperBound), ns.length)
        let firstAffectedPara = ns.paragraphRange(for: NSRange(location: editStart, length: 0))
        let lastAffectedPara = ns.paragraphRange(for: NSRange(location: editEnd, length: 0))
        let currentNewlines = currentStorageNewlineCount()

        guard let tracked = trackedParagraph else {
            if ns.length <= 8192 {
                relayoutAndMeasure(forWidth: hostWidth, notifyParent: true)
            } else {
                captureTrackedParagraph(forWidth: hostWidth, newlineCount: currentNewlines)
                trackedStorageGeneration = textView.storageEditGeneration
                scheduleDeferredExactMeasure()
            }
            return
        }

        // Fast path (~95% of typing): edit stayed within the same paragraph with unchanged newline count.
        if currentNewlines == tracked.newlineCount,
           firstAffectedPara.location == tracked.location,
           lastAffectedPara.location == tracked.location {
            let newParaHeight = textView.scriveningsSpanMeasuredHeight(
                forCharacterRange: firstAffectedPara,
                width: hostWidth
            )
            let delta = newParaHeight - tracked.height
            let updatedCaretHeight = caretPara.location == firstAffectedPara.location
                ? newParaHeight
                : textView.scriveningsSpanMeasuredHeight(forCharacterRange: caretPara, width: hostWidth)
            trackedParagraph = TrackedParagraphMetrics(
                location: caretPara.location,
                height: updatedCaretHeight,
                newlineCount: currentNewlines
            )
            trackedStorageGeneration = textView.storageEditGeneration
            guard abs(delta) > 0.5 else { return }
            applyIncrementalEditorHeight(
                lastUnclampedEditorHeight + delta,
                hostWidth: hostWidth,
                scheduleExactReconcile: true
            )
            return
        }

        // Multi-line insertion starting in tracked paragraph (Enter or pasted/programmatic lines):
        // measure ONLY the affected span instead of forcing full-scene layout.
        if currentNewlines > tracked.newlineCount,
           firstAffectedPara.location == tracked.location {
            let span = NSRange(
                location: firstAffectedPara.location,
                length: max(0, lastAffectedPara.upperBound - firstAffectedPara.location)
            )
            if span.length <= 8192 {
                let newSpanHeight = textView.scriveningsSpanMeasuredHeight(forCharacterRange: span, width: hostWidth)
                let delta = newSpanHeight - tracked.height
                let caretParaHeight = textView.scriveningsSpanMeasuredHeight(
                    forCharacterRange: caretPara,
                    width: hostWidth
                )
                trackedParagraph = TrackedParagraphMetrics(
                    location: caretPara.location,
                    height: caretParaHeight,
                    newlineCount: currentNewlines
                )
                trackedStorageGeneration = textView.storageEditGeneration
                applyIncrementalEditorHeight(
                    lastUnclampedEditorHeight + delta,
                    hostWidth: hostWidth,
                    scheduleExactReconcile: true
                )
                return
            }
        }

        // Line deletion / merge or distant programmatic replacement.
        if ns.length <= 8192 {
            relayoutAndMeasure(forWidth: hostWidth, notifyParent: true)
        } else {
            let lineHeight = textView.baseFontSize * 1.45 + textView.lineSpacing
            let estimatedDelta = CGFloat(currentNewlines - tracked.newlineCount) * lineHeight
            let caretParaHeight = textView.scriveningsSpanMeasuredHeight(forCharacterRange: caretPara, width: hostWidth)
            trackedParagraph = TrackedParagraphMetrics(
                location: caretPara.location,
                height: caretParaHeight,
                newlineCount: currentNewlines
            )
            trackedStorageGeneration = textView.storageEditGeneration
            applyIncrementalEditorHeight(
                lastUnclampedEditorHeight + estimatedDelta,
                hostWidth: hostWidth,
                scheduleExactReconcile: true
            )
        }
    }

    override func layout() {
        super.layout()
        guard bounds.width > 0 else { return }
        if abs(bounds.width - lastLaidOutWidth) > 0.5 || lastReportedHeight <= 0 {
            relayoutAndMeasure(forWidth: bounds.width, notifyParent: true)
        } else {
            layoutHeader(forWidth: bounds.width)
            let headerHeight = ScriveningsController.defaultHeaderHeight
            let editorFrame = CGRect(x: 0, y: headerHeight, width: bounds.width, height: lastMeasuredEditorHeight)
            if textView.frame != editorFrame {
                textView.frame = editorFrame
            }
        }
    }

    // MARK: - NSTextViewDelegate

    func textDidChange(_ notification: Notification) {
        guard !isSynchronizingExternalText,
              let editor = notification.object as? BlockTextView,
              editor === textView
        else { return }

        if editor.hasMarkedText() {
            onComposingDidChange?(sceneID, true, editor)
            return
        }

        let source = editor.serializedSource()
        updateHeightIncrementallyAfterEdit()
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
            || isUndoingOrRedoing {
            DispatchQueue.main.async { [weak self, weak editor] in
                guard let self, let editor, editor === textView else { return }
                finishSelectionChange(editor, suppressInlineMathCollapse: isUndoingOrRedoing)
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
        if !editor.hasMarkedText(), editor.storageEditGeneration == trackedStorageGeneration {
            let width = max(220, bounds.width > 0 ? bounds.width : lastLaidOutWidth)
            captureTrackedParagraph(forWidth: width, newlineCount: currentStorageNewlineCount())
        }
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
