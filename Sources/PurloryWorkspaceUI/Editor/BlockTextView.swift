import AppKit
import Combine
import PurloryDocumentEngine
import PurloryFoundation
import PurloryIntelligence
import PurloryStorage
import SwiftMath
import SwiftUI
import UniformTypeIdentifiers

/// Native editor state shared by the codec, decoration, attachment, overlay and input roles.
/// Keep all accepted text, IME and undo ownership on this single NSTextView instance.
@MainActor
final class BlockTextView: NSTextView {
    var headingField: ManuscriptTitleField?
    var inputTraceRecorder: EditorInputTraceRecorder?
    var workspaceInteraction: (any EditorWorkspaceInteraction)?
    var trackingTextSelection = false
    var workspaceTrackingArea: NSTrackingArea?
    var documentUndoManager: UndoManager?
    weak var peerRegistry: ProjectEditorRequests?
    var deferredPresentation: (() -> Void)?
    var pendingPeerEdit: (range: NSRange, delta: Int)?
    var needsPeerSnapshot = false
    override var undoManager: UndoManager? {
        documentUndoManager ?? super.undoManager
    }

    var automaticallyFocusOnAttachment = true
    var editorDidActivate: (() -> Void)?
    let writingProjectionCapture = WritingEditorProjectionCapture()
    /// Native binding ownership is independent of the session's current runtime generation.
    var writingDocumentIdentity: EditorDocumentIdentity? {
        didSet {
            if oldValue != writingDocumentIdentity {
                cancelMathPreview()
                mediaState.graphSession.documentChanged()
                mediaState.savedPlots.cancel()
                writingProjectionCapture.sourceDidLoad?()
            }
        }
    }

    let writingDecorations = WritingDiagnosticsDecorationLayer()
    var usesProjectAssets = false
    var projectAssetCatalog: ProjectAssetCatalog? {
        didSet {
            if projectAssetCatalog != nil { usesProjectAssets = true }
            if oldValue != projectAssetCatalog { projectImageCache.removeAll() }
        }
    }

    var projectAssetImporter: (@MainActor (Data, String) async throws -> ProjectAssetCatalog)?
    var projectImageCache = ImageLRU(budgetBytes: 128 * 1024 * 1024)

    struct ProjectImageOperation {
        let importer: @MainActor (Data, String) async throws -> ProjectAssetCatalog
        let body: String
        let selection: NSRange
        let projectID: WritingProjectID
    }

    /// Encapsulated sub-states separating serialization, media rendering, and overlay lifecycles.
    var serializationCache = EditorSerializationCache()
    var mediaState = EditorMediaRenderState()
    var overlayState = EditorOverlayState()

    var palette: PurloryTheme = .light

    /// Raw Markdown source editing mode toggle (⌘/).
    var isSourceMode = false {
        didSet {
            if isSourceMode {
                cancelGraphPreview()
                mediaState.savedPlots.cancel()
                mediaState.mathRenders.removeAll()
            }
        }
    }

    private var graphWindowObserver: AnyCancellable?

    func observeGraphWindow() {
        if window != nil, mediaState.mayHaveSavedPlots {
            DispatchQueue.main.async { [weak self] in self?.refreshPlotSnapshots() }
        }
        graphWindowObserver = window.map { window in
            let center = NotificationCenter.default
            return center.publisher(for: NSWindow.willBeginSheetNotification)
                .merge(with: center.publisher(for: NSWindow.willCloseNotification),
                       center.publisher(for: NSWindow.didEndSheetNotification))
                .sink { [weak self, weak window] notification in
                    guard let self, notification.object as? NSWindow === window else { return }
                    if notification.name == NSWindow.didEndSheetNotification {
                        // AppKit restores the responder after dismissing the sheet.
                        DispatchQueue.main.async { [weak self] in
                            guard let self, isEditingMath, !hasMarkedText() else { return }
                            mediaState.lastRefreshKey = nil
                            refreshRenderedBlocks()
                        }
                    } else {
                        cancelGraphPreview()
                    }
                }
        }
    }

    func restoreGraphFocus() {
        guard let window, window.firstResponder !== self, ownsMathFocus,
              (window.firstResponder as? NSTextView)?.hasMarkedText() != true else { return }
        window.makeFirstResponder(self)
    }

    func cancelGraphPreview() {
        cancelMathPreview()
        restoreGraphFocus()
        mediaState.graphSession.cancel()
        // Drop the stale controls immediately without measuring or touching TextKit during IME.
        if let host = mediaState.mathPreviewHost, host.superview === self,
           host.rootView.expanded || host.rootView.explanation != nil {
            host.rootView.refreshGraph()
        }
    }

    /// Block metadata snapshot for an empty trailing paragraph (held only in typingAttributes).
    var tailBlockInfo:
        (block: String?, checked: Bool, marker: String?, indent: Int, codeLang: String?) = (nil, false, nil, 0, nil)

    /// Base body font size (pt) injected from settings; headings/code/math scale proportionally.
    var baseFontSize: CGFloat = 20 {
        didSet {
            guard baseFontSize != oldValue else { return }
            bodyFont = PurloryFonts.serif(baseFontSize)
            if window != nil, !isRestylingPresentation { rerenderInlineAtoms() }
        }
    }

    var bodyFont = PurloryFonts.serif(20)
    var fontScale: CGFloat {
        baseFontSize / 20
    }

    var editorialWorkspaceStyle = false

    var lineSpacing: CGFloat = CGFloat(CompletionSettings.defaultLineSpacing)
    var proseLayout: EditorProseLayout = .spaced
    var increaseContrast = false
    var systemIncreaseContrast: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }
    var resolvedIncreaseContrast: Bool {
        increaseContrast || systemIncreaseContrast()
    }

    var lastAppliedIncreaseContrast = false

    func refreshContrastPresentationIfNeeded() {
        let current = resolvedIncreaseContrast
        guard current != lastAppliedIncreaseContrast else { return }
        restyleAll()
    }

    var ghostAcceptHint: (frame: NSRect, caret: NSRange)?

    /// Current Ghost completion suggestion; nil/empty hides the overlay.
    var ghostText: String? {
        didSet {
            guard ghostText != oldValue else { return }
            ghostAcceptHint = nil
            refreshGhostSpacing()
            if let ghost = ghostText, !ghost.isEmpty, (oldValue == nil || oldValue?.isEmpty == true) {
                overlayState.ghostGeneration += 1
                announceGhostAppearance(ghost)
            }
            if let ghost = ghostText, !ghost.isEmpty, oldValue == nil {
                startGhostFadeIn()
            } else if ghostText == nil {
                overlayState.ghostFadeTask?.cancel()
                overlayState.ghostFadeTask = nil
                overlayState.ghostOpacity = 1
            }
            needsDisplay = true
        }
    }

    /// Re-entry guard during Markdown marker consumption and styling.
    var isTransforming = false
    /// Pure presentation restyle guard so theme/font updates do not dirty serialization or projection caches.
    var isRestylingPresentation = false
    /// True while the workspace canvas is animating a reflow (e.g., sidebar collapse/expand or mini-rail glide).
    /// Defers 230k-char `NSTextContainer` line re-wrapping until the glide settles so motion stays locked at 120Hz.
    var isLiveReflowAnimating = false {
        didSet {
            guard oldValue, !isLiveReflowAnimating else { return }
            if mediaState.mayHaveSavedPlots { mediaState.lastRefreshKey = nil }
            commitDeferredTextContainerWidth()
        }
    }

    var mathFontSize: CGFloat {
        baseFontSize
    }

    nonisolated static let mathBoxMargin: CGFloat = 10

    var nativeTextUpdateDepth = 0
    /// Active count of AppKit `shouldChangeText` transactions awaiting `didChangeText()`.
    /// Prevents selection notifications fired mid-paste/edit from starting re-entrant storage mutations.
    var activeTextChangeDepth = 0
    /// Active count of `readSelection(from:)` pasteboard reads (including multi-selection paste loops).
    /// Defers inline-math collapsing until AppKit finishes replacing every pasted range.
    var activePasteDepth = 0
    /// Post-paste character ranges actually mutated during an active `readSelection(from:)` call.
    var pastedEditRanges: [NSRange] = []
    /// Caret offset where inline-marker conversion explicitly reset `typingAttributes` to plain paragraph style.
    /// Prevents deferred selection notifications from re-inheriting bold/italic before the next edit or caret move.
    var cleanTypingCaretLocation: Int?
    /// Monotonic counter incremented on every `.editedCharacters` storage edit; lets post-redo
    /// selection/caret restores detect when a later edit in the same undo group supersedes them.
    var storageEditGeneration: UInt64 = 0
    final class PostUndoObserverToken {
        let token: NSObjectProtocol
        init(_ token: NSObjectProtocol) {
            self.token = token
        }

        deinit { NotificationCenter.default.removeObserver(token) }
    }

    var pendingPostUndoObserver: PostUndoObserverToken?
    var pendingPostUndoActions: [@MainActor () -> Void] = []
    var writingDecorationLookupCount = 0

    /// NSTextView exposes its text but omits the hosted preview from the accessibility tree.
    override func accessibilityChildren() -> [Any]? {
        var children = super.accessibilityChildren()
        if !mediaState.savedPlots.visible.isEmpty {
            children = (children ?? []) + savedPlotAccessibilityChildren()
        }
        guard let host = mediaState.mathPreviewHost, host.superview === self else { return children }
        return (children ?? []) + NSAccessibility.unignoredChildren(from: [host])
    }

    var ownsMathFocus: Bool {
        guard let responder = window?.firstResponder else { return false }
        if responder === self { return true }
        guard let host = mediaState.mathPreviewHost, host.superview === self else { return false }
        if let field = responder as? NSTextView, field.isFieldEditor,
           let owner = field.delegate as? NSView { return owner.isDescendant(of: host) }
        return (responder as? NSView)?.isDescendant(of: host) == true
    }

    var isEditingMath: Bool {
        guard ownsMathFocus else { return false }
        let ns = string as NSString
        let location = min(selectedRange().location, ns.length)
        return blockInfo(in: ns.paragraphRange(for: NSRange(location: location, length: 0))).block == .math
    }

    /// Native editing gestures take precedence over workspace dismissal.
    var ownsEscapeKey: Bool {
        hasMarkedText() || !(ghostText ?? "").isEmpty || mediaState.selectedImageLocation != nil
            || isEditingMath || workspaceInteraction?.ownsEscapeKey == true
    }

    static func handlesEditorEscape(_ responder: NSResponder?) -> Bool {
        if let editor = responder as? BlockTextView { return editor.ownsEscapeKey }
        if responder is GraphControl.View || responder is GraphValueField.Field { return true }
        guard let field = responder as? NSTextView, field.isFieldEditor,
              let owner = field.delegate as? NSView else { return false }
        return owner is GraphValueField.Field
    }

    var didInitialFocus = false
    var editorWindowDidChange: ((NSTextView) -> Void)?

    /// `<p align="center|right">...</p>` wrapper used for aligned prose paragraphs.
    static let alignWrapper: NSRegularExpression = {
        do {
            return try NSRegularExpression(pattern: #"^<p align="(center|right)">([^\n]*)</p>$"#)
        } catch {
            preconditionFailure("Invalid static regex: \(error)")
        }
    }()

    /// Key actions handled when an image block is selected as an atomic object.
    enum ImageObjectKeyAction: Equatable {
        case exitBefore
        case exitAfter
        case align(String)
        case adjustWidth(Int)
        case move(Int)
        case revealToolbar
    }

    var lastTypingKeyTimestamp: TimeInterval?
    var isHandlingSoftReturn = false

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        // Plain-text NSTextView otherwise disables Paste for bitmap-only clipboards
        // before our managed-image paste handler can run.
        [.purloryImageObject, .png, .tiff, .init(UTType.jpeg.identifier)] + super.readablePasteboardTypes
    }

    static let projectImageBytesType = NSPasteboard.PasteboardType("app.purlory.project-image-bytes")
    static let attachmentCharacter = "\u{FFFC}"

    /// Workspace find delegation invoked by `performTextFinderAction(_:)`.
    var workspaceFind: ((NSTextFinder.Action) -> Bool)?

    /// Custom high-contrast caret view positioned by `syncCaretView()`.
    lazy var caretView: NSView = {
        let view = NSView(frame: .zero)
        view.wantsLayer = true
        view.layer?.cornerRadius = 1
        view.isHidden = true
        addSubview(view)
        return view
    }()

    /// Inline pill prompting to record a detected conversation block.
    lazy var conversationPromptView: NSTextField = {
        let label = NSTextField(labelWithString: "")
        label.font = PurloryFonts.ui(10.5, weight: .medium)
        label.wantsLayer = true
        label.layer?.cornerRadius = 9
        label.layer?.borderWidth = 1
        label.alignment = .center
        label.isHidden = true
        addSubview(label)
        return label
    }()

    nonisolated static let ghostMaxLines = 3

    struct CaretLineGeometry {
        let fragment: NSRect
        let baselineY: CGFloat
    }

    // MARK: - Sub-state inspection facades (diagnostics, benchmarks & tests)

    var serialCacheRebuildCount: Int {
        serializationCache.rebuildCount
    }

    var serialDirtyRange: NSRange? {
        serializationCache.dirtyRange
    }

    var mediaParagraphIndex: ParagraphRenderIndex? {
        mediaState.paragraphIndex
    }

    var mediaIndexBuildCount: Int {
        mediaState.indexBuildCount
    }

    var lastMediaIndexUpdateParagraphs: Int {
        mediaState.lastIndexUpdateParagraphs
    }

    var lastMediaRenderParagraphCount: Int {
        mediaState.lastRenderParagraphCount
    }

    var mathRenders: [MathRender] {
        mediaState.mathRenders
    }

    var mathRenderErrors: [Int: String] {
        mediaState.mathRenderErrors
    }

    var imageRenders: [ImageRender] {
        mediaState.imageRenders
    }

    var selectedImageLocation: Int? {
        get { mediaState.selectedImageLocation }
        set { mediaState.selectedImageLocation = newValue }
    }

    var mayHaveInlineMathForTesting: Bool {
        get { mediaState.mayHaveInlineMath }
        set { mediaState.mayHaveInlineMath = newValue }
    }

    var ghostGeneration: Int {
        overlayState.ghostGeneration
    }

    var caretBlinkTimer: Timer? {
        overlayState.caretBlinkTimer
    }

    var workspaceSelectionPanel: NSPanel? {
        overlayState.workspaceSelectionPanel
    }
}
