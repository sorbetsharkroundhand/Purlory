import AppKit
import PurloryDocumentEngine
import PurloryFoundation
import PurloryInference
import PurloryStorage
import SwiftUI

/// Continuous scrollable container hosting stacked, lazily materialized `ScriveningsSceneHostView` instances.
///
/// Off-screen scenes remain lightweight virtualized slots in `ScriveningsController`; only scenes within
/// the visible viewport + prefetch window (plus focused/IME-composing/dirty pinned hosts) materialize a
/// `BlockTextView` and isolated `NSTextStorage`.
@MainActor
public final class ScriveningsScrollView: NSScrollView {
    public let controller: ScriveningsController

    private final class FlippedStreamCanvas: NSView {
        override var isFlipped: Bool {
            true
        }

        override var isOpaque: Bool {
            true
        }
    }

    private let streamCanvas = FlippedStreamCanvas(frame: .zero)
    private(set) var materializedHosts: [WritingDocumentID: ScriveningsSceneHostView] = [:]

    public var theme: PurloryTheme = .light {
        didSet {
            guard theme != oldValue else { return }
            applyPresentationToMaterializedHosts()
        }
    }

    public var increaseContrast: Bool = false {
        didSet {
            guard increaseContrast != oldValue else { return }
            applyPresentationToMaterializedHosts()
        }
    }

    public var lineSpacing: CGFloat = CGFloat(CompletionSettings.defaultLineSpacing) {
        didSet {
            guard abs(lineSpacing - oldValue) > 0.1 else { return }
            updateTypographyMetrics()
        }
    }

    public var baseFontSize: CGFloat = CGFloat(CompletionSettings.defaultFontSize) {
        didSet {
            guard abs(baseFontSize - oldValue) > 0.1 else { return }
            updateTypographyMetrics()
        }
    }

    public var proseLayout: EditorProseLayout = .spaced {
        didSet {
            guard proseLayout != oldValue else { return }
            applyPresentationToMaterializedHosts()
        }
    }

    public var isEditable: Bool = true {
        didSet {
            guard isEditable != oldValue else { return }
            applyPresentationToMaterializedHosts()
        }
    }

    public weak var projectSession: ProjectSession?
    public weak var completionController: CompletionController?
    public weak var editorRequests: ProjectEditorRequests?
    public var vaultStore: VaultV2Store?
    public var assetCatalog: ProjectAssetCatalog?
    public var assetImporter: (@MainActor (Data, String) async throws -> ProjectAssetCatalog)?

    /// Supplies the authoritative body text for a scene when materializing its host or building Ghost prefix.
    public var bodyProvider: ((WritingDocumentID) -> String)?
    /// Called when focus moves to a scene inside the Scrivenings stream.
    public var onActiveSceneChanged: ((WritingDocumentID) -> Void)?

    private var scrollObserver: ScriveningsObserverToken?
    private var contrastObserver: ScriveningsObserverToken?
    private var lastLaidOutWidth: CGFloat = 0
    private var isReconciling = false

    public var currentScrollY: CGFloat {
        contentView.bounds.origin.y
    }

    public init(controller: ScriveningsController = ScriveningsController()) {
        self.controller = controller
        super.init(frame: .zero)

        hasVerticalScroller = true
        hasHorizontalScroller = false
        autohidesScrollers = true
        borderType = .noBorder
        drawsBackground = true
        backgroundColor = theme.editorSurface
        automaticallyAdjustsContentInsets = false

        streamCanvas.wantsLayer = true
        streamCanvas.layer?.backgroundColor = theme.editorSurface.cgColor
        streamCanvas.setAccessibilityIdentifier("purlory.scrivenings.stream")
        documentView = streamCanvas

        setAccessibilityElement(false)
        setAccessibilityIdentifier("purlory.scrivenings.scroll")

        contentView.postsBoundsChangedNotifications = true
        scrollObserver = ScriveningsObserverToken(
            center: NotificationCenter.default,
            token: NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: contentView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.reconcileVisibleHosts()
                }
            }
        )
        contrastObserver = ScriveningsObserverToken(
            center: NSWorkspace.shared.notificationCenter,
            token: NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.applyPresentationToMaterializedHosts()
                }
            }
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    // MARK: - Stream Lifecycle & Layout

    public func reloadStream() {
        // Pre-seed canvas height and tile scrollers when bounds exist so legacy-scrollbar
        // Macs reserve vertical scroller width before hosts are materialized and measured.
        if bounds.width > 0 {
            updateCanvasSize()
            tile()
        }
        let width = effectiveStreamWidth
        controller.updateLayoutMetrics(
            availableWidth: width,
            baseFontSize: baseFontSize,
            lineSpacing: lineSpacing
        )
        lastLaidOutWidth = width

        // Drop hosts whose persistent scene IDs are no longer in the ordered stream.
        let validIDs = Set(controller.slots.map(\.id))
        for id in Array(materializedHosts.keys) where !validIDs.contains(id) {
            if let removed = materializedHosts.removeValue(forKey: id) {
                removed.textView.ghostText = nil
                removed.removeFromSuperview()
            }
        }

        // Refresh titles on surviving materialized hosts.
        for slot in controller.slots {
            if let host = materializedHosts[slot.id], host.sceneTitle != slot.title {
                host.sceneTitle = slot.title
            }
        }

        updateCanvasSize()
        reconcileVisibleHosts()

        // If measured heights toggled a legacy vertical scroller, settle host widths once
        // during load instead of triggering a full-scene relayout on the writer's first keystroke.
        if bounds.width > 0 {
            tile()
            let settledWidth = effectiveStreamWidth
            if abs(settledWidth - lastLaidOutWidth) > 0.5 {
                lastLaidOutWidth = settledWidth
                controller.updateLayoutMetrics(
                    availableWidth: settledWidth,
                    baseFontSize: baseFontSize,
                    lineSpacing: lineSpacing
                )
                for (id, host) in materializedHosts {
                    let measured = host.relayoutAndMeasure(forWidth: settledWidth, notifyParent: false)
                    _ = controller.recordMeasuredHeight(
                        measured,
                        for: id,
                        currentScrollY: currentScrollY,
                        viewportHeight: effectiveVisibleRect.height
                    )
                }
                updateCanvasSize()
                positionMaterializedHosts()
            }
        }
    }

    /// Synchronizes external body updates (e.g. Vault v2 reload or undoable workspace edit)
    /// into materialized hosts without interrupting active IME composition.
    public func syncExternalBodiesIfNeeded() {
        var needsRelayout = false
        for slot in controller.slots {
            guard let host = materializedHosts[slot.id],
                  !host.textView.hasMarkedText(),
                  let externalBody = bodyProvider?(slot.id)
            else { continue }
            let liveBody = host.textView.serialize()
            if !liveBody.utf16.elementsEqual(externalBody.utf16) {
                host.loadMarkdown(externalBody)
                let measured = host.relayoutAndMeasure(forWidth: effectiveStreamWidth, notifyParent: false)
                let adjustedScroll = controller.recordMeasuredHeight(
                    measured,
                    for: slot.id,
                    currentScrollY: currentScrollY,
                    viewportHeight: effectiveVisibleRect.height
                )
                if abs(adjustedScroll - currentScrollY) > 0.5 {
                    scrollToOffset(adjustedScroll)
                }
                needsRelayout = true
            }
        }
        if needsRelayout {
            updateCanvasSize()
            positionMaterializedHosts()
        }
    }

    public func scrollToOffset(_ y: CGFloat) {
        let maxScroll = max(0, streamCanvas.frame.height - contentView.bounds.height)
        let clamped = min(max(0, y), maxScroll)
        contentView.scroll(to: NSPoint(x: 0, y: clamped))
        reflectScrolledClipView(contentView)
    }

    public func scrollToScene(_ sceneID: WritingDocumentID) {
        guard let rect = controller.slotFrame(for: sceneID) else { return }
        scrollToOffset(rect.minY)
        reconcileVisibleHosts()
    }

    override public func layout() {
        super.layout()
        let width = effectiveStreamWidth
        if abs(width - lastLaidOutWidth) > 0.5 {
            lastLaidOutWidth = width
            controller.updateLayoutMetrics(
                availableWidth: width,
                baseFontSize: baseFontSize,
                lineSpacing: lineSpacing
            )
            updateCanvasSize()
            for (id, host) in materializedHosts {
                let measured = host.relayoutAndMeasure(forWidth: width, notifyParent: false)
                _ = controller.recordMeasuredHeight(
                    measured,
                    for: id,
                    currentScrollY: currentScrollY,
                    viewportHeight: contentView.bounds.height
                )
            }
            positionMaterializedHosts()
            reconcileVisibleHosts()
        } else {
            updateCanvasSize()
        }
    }

    /// Releases dirty scene pins once `ProjectSession` autosave finishes (`savePhase == .saved`)
    /// so edited off-screen scenes can dehydrate cleanly. VaultV2-backed streams retain dirty pins
    /// until `saveDirtyScenes(to:)` confirms per-scene disk persistence.
    public func syncSessionSavePhase(_ savePhase: ProjectSavePhase) {
        guard vaultStore == nil, savePhase == .saved, !controller.dirtySceneIDs.isEmpty else { return }
        controller.markAllClean()
        reconcileVisibleHosts()
    }

    /// Reconciles materialized `BlockTextView` hosts against the current visible viewport + prefetch window.
    public func reconcileVisibleHosts() {
        guard !isReconciling else { return }
        isReconciling = true
        defer { isReconciling = false }

        // Synchronize live IME composition state from every materialized host before deciding dehydration.
        var liveComposingIDs: Set<WritingDocumentID> = []
        for (id, host) in materializedHosts {
            let composing = host.textView.hasMarkedText()
            controller.setComposing(composing, for: id)
            if composing {
                liveComposingIDs.insert(id)
            }
        }

        let visible = effectiveVisibleRect
        let targetIDs = controller.targetMaterializedSceneIDs(
            for: visible,
            extraPinnedIDs: liveComposingIDs
        )

        // 1. Dehydrate clean, unfocused, non-composing hosts outside the hydration window.
        for id in Array(materializedHosts.keys) where !targetIDs.contains(id) {
            guard let host = materializedHosts[id] else { continue }
            // Extra belt-and-suspenders guard: NEVER dehydrate active first responder or active IME.
            if host.textView.hasMarkedText() || window?.firstResponder === host.textView {
                continue
            }
            host.textView.ghostText = nil
            host.removeFromSuperview()
            materializedHosts.removeValue(forKey: id)
        }

        // 2. Materialize newly entering scenes in order and compensate scroll if above viewport.
        var didChangeHeight = false
        for slot in controller.slots where targetIDs.contains(slot.id) {
            if materializedHosts[slot.id] == nil {
                let host = materializeHost(for: slot)
                let measured = host.relayoutAndMeasure(forWidth: effectiveStreamWidth, notifyParent: false)
                let adjustedScroll = controller.recordMeasuredHeight(
                    measured,
                    for: slot.id,
                    currentScrollY: currentScrollY,
                    viewportHeight: visible.height
                )
                if abs(adjustedScroll - currentScrollY) > 0.5 {
                    updateCanvasSize()
                    scrollToOffset(adjustedScroll)
                }
                didChangeHeight = true
            }
        }

        controller.updateMaterializedState(Set(materializedHosts.keys))
        if didChangeHeight {
            updateCanvasSize()
        }
        positionMaterializedHosts()
    }

    // MARK: - Host Materialization & Wiring

    @discardableResult
    private func ensureHostMaterialized(for sceneID: WritingDocumentID) -> ScriveningsSceneHostView? {
        if let existing = materializedHosts[sceneID] {
            return existing
        }
        guard let slot = controller.slot(for: sceneID) else { return nil }
        let host = materializeHost(for: slot)
        let measured = host.relayoutAndMeasure(forWidth: effectiveStreamWidth, notifyParent: false)
        let adjustedScroll = controller.recordMeasuredHeight(
            measured,
            for: slot.id,
            currentScrollY: currentScrollY,
            viewportHeight: effectiveVisibleRect.height
        )
        controller.updateMaterializedState(Set(materializedHosts.keys))
        updateCanvasSize()
        if abs(adjustedScroll - currentScrollY) > 0.5 {
            scrollToOffset(adjustedScroll)
        }
        positionMaterializedHosts()
        return host
    }

    private func materializeHost(for slot: ScriveningsController.SceneSlot) -> ScriveningsSceneHostView {
        let sceneIndex = controller.index(of: slot.id) ?? 0
        let identity: EditorDocumentIdentity = if let projectID = controller.projectID ?? projectSession?.activeProject?
            .id {
            .project(ProjectDocumentKey(projectID: projectID, documentID: slot.id))
        } else {
            .legacy(slot.id.rawValue)
        }

        let host = ScriveningsSceneHostView(
            sceneID: slot.id,
            sceneIndex: sceneIndex,
            title: slot.title,
            documentIdentity: identity,
            theme: theme,
            lineSpacing: lineSpacing,
            baseFontSize: baseFontSize,
            proseLayout: proseLayout,
            increaseContrast: increaseContrast,
            isEditable: isEditable,
            assetCatalog: assetCatalog ?? projectSession?.assetCatalog,
            assetImporter: assetImporter
        )

        let body = readSceneBody(for: slot.id)
        host.loadMarkdown(body)

        host.onDidActivate = { [weak self] id, editor in
            self?.handleHostActivated(id, editor: editor)
        }
        host.onTextDidChange = { [weak self] id, source, editor in
            self?.handleHostTextDidChange(id, source: source, editor: editor)
        }
        host.onComposingDidChange = { [weak self] id, composing, editor in
            guard let self else { return }
            controller.setComposing(composing, for: id)
            if composing {
                if editor.ghostText != nil { editor.ghostText = nil }
                if completionController?.hasSuggestion == true {
                    completionController?.dismissSuggestion()
                }
            }
        }
        host.onSelectionDidChange = { [weak self] id, editor in
            self?.handleHostSelectionDidChange(id, editor: editor)
        }
        host.onDidEndEditing = { [weak self] id, _ in
            guard let self, controller.focusedSceneID == id else { return }
            completionController?.dismissSuggestion()
        }
        host.onHeightDidChange = { [weak self] id, height in
            self?.handleHostHeightDidChange(id, newHeight: height)
        }
        host.onBoundaryCommand = { [weak self] id, direction, preferredX in
            self?.handleBoundaryNavigation(from: id, direction: direction, preferredX: preferredX) ?? false
        }
        host.onCompletionCommand = { [weak self] id, editor, selector in
            self?.handleCompletionCommand(for: id, editor: editor, selector: selector) ?? false
        }

        streamCanvas.addSubview(host)
        materializedHosts[slot.id] = host
        if let frame = controller.slotFrame(for: slot.id) {
            host.frame = frame
        }
        return host
    }

    private func handleHostActivated(_ sceneID: WritingDocumentID, editor: BlockTextView) {
        let previousFocused = controller.focusedSceneID
        controller.setFocusedScene(sceneID)

        if previousFocused != sceneID {
            if let previousFocused, let oldHost = materializedHosts[previousFocused] {
                oldHost.textView.ghostText = nil
                oldHost.textView.showConversationPrompt(nil)
            }
            completionController?.noteDocumentSwitch(to: sceneID.rawValue)
            if let projectSession, projectSession.selectedDocumentID != sceneID {
                projectSession.selectDocument(sceneID)
            }
            onActiveSceneChanged?(sceneID)
        }

        if let editorRequests {
            editorRequests.nativeEditor = editor
            if let projectID = controller.projectID ?? projectSession?.activeProject?.id {
                let key = ProjectDocumentKey(projectID: projectID, documentID: sceneID)
                editorRequests.nativeEditorKey = key
                editorRequests.register(editor, for: key, session: projectSession)
            }
        }

        attachCompletionCallbacks(to: editor, sceneID: sceneID)
    }

    private func handleHostTextDidChange(
        _ sceneID: WritingDocumentID,
        source: DocumentSource,
        editor: BlockTextView
    ) {
        controller.setComposing(editor.hasMarkedText(), for: sceneID)
        controller.noteSceneEdited(sceneID: sceneID, source: source, session: projectSession)
        _ = forwardGhostEditIfAllowed(for: sceneID, textView: editor)
    }

    private func handleHostSelectionDidChange(_ sceneID: WritingDocumentID, editor: BlockTextView) {
        controller.setComposing(editor.hasMarkedText(), for: sceneID)
        guard controller.focusedSceneID == sceneID,
              let completion = completionController,
              window == nil || window?.firstResponder === editor
        else { return }

        let range = editor.selectedRange()
        if range.length > 0 {
            completion.dismissSuggestion()
        } else {
            completion.noteSelectionChange(caretLocation: range.location)
        }
    }

    private func handleHostHeightDidChange(_ sceneID: WritingDocumentID, newHeight: CGFloat) {
        let adjustedScroll = controller.recordMeasuredHeight(
            newHeight,
            for: sceneID,
            currentScrollY: currentScrollY,
            viewportHeight: effectiveVisibleRect.height
        )
        updateCanvasSize()
        positionMaterializedHosts()
        if abs(adjustedScroll - currentScrollY) > 0.5 {
            scrollToOffset(adjustedScroll)
        }
    }

    private func handleBoundaryNavigation(
        from sceneID: WritingDocumentID,
        direction: ScriveningsController.BoundaryDirection,
        preferredX: CGFloat
    ) -> Bool {
        if let currentHost = materializedHosts[sceneID], currentHost.textView.hasMarkedText() {
            return false
        }
        guard let targetID = controller.adjacentSceneID(from: sceneID, direction: direction) else {
            return false
        }

        controller.setFocusedScene(targetID)
        guard let targetHost = ensureHostMaterialized(for: targetID) else { return false }

        if let window {
            window.makeFirstResponder(targetHost.textView)
        } else {
            handleHostActivated(targetID, editor: targetHost.textView)
        }

        switch direction {
        case .previous:
            targetHost.textView.scriveningsPlaceCaretOnLastVisualLine(preferredX: preferredX)
        case .next:
            targetHost.textView.scriveningsPlaceCaretOnFirstVisualLine(preferredX: preferredX)
        }

        let caretInHost = targetHost.convert(
            targetHost.textView.scriveningsCaretRectInSelf(),
            from: targetHost.textView
        )
        let caretInStream = streamCanvas.convert(caretInHost, from: targetHost)
        streamCanvas.scrollToVisible(caretInStream.insetBy(dx: 0, dy: -36))
        reconcileVisibleHosts()
        return true
    }

    // MARK: - Cursor-Bounded Ghost Completion Forwarding & Acceptance

    /// Forwards an edit to `CompletionController` using strictly cursor-bounded Scrivenings context.
    /// Returns `false` and never triggers Ghost when Hangul IME `hasMarkedText()` is active.
    @discardableResult
    func forwardGhostEditIfAllowed(
        for sceneID: WritingDocumentID,
        textView: BlockTextView
    ) -> Bool {
        guard !textView.hasMarkedText() else {
            textView.ghostText = nil
            completionController?.dismissSuggestion()
            return false
        }
        guard let completion = completionController else { return false }
        guard !completion.isMemoryPressurePaused,
              completion.settings.autocompleteEnabled,
              completion.settings.authorization == .enabled else {
            if completion.hasSuggestion {
                completion.noteEdit(
                    prefix: "",
                    caretLocation: textView.selectedRange().location,
                    isComposing: false,
                    caretAtParagraphEnd: false
                )
            } else if textView.ghostText != nil {
                textView.ghostText = nil
            }
            return false
        }
        if let window, window.firstResponder !== textView { return false }

        let ns = textView.string as NSString
        let caret = textView.selectedRange().location
        guard caret != NSNotFound, caret <= ns.length else { return false }

        let paragraph = ns.paragraphRange(for: NSRange(location: caret, length: 0))
        let block = textView.blockInfo(in: paragraph).block
        let allowed = block.supportsInlineFormatting
        let atParagraphEnd = allowed && Self.isCaretAtParagraphEnd(ns, caret: caret)

        guard let context = controller.cursorBoundedPrefix(
            for: sceneID,
            caretUTF16: caret,
            characterLimit: completion.effectiveContextCharacters,
            bodyProvider: { [weak self] id in
                self?.readSceneBody(for: id) ?? ""
            }
        ) else { return false }

        completion.noteEdit(
            prefix: context.prefix,
            caretLocation: context.localCaretUTF16,
            isComposing: false,
            caretAtParagraphEnd: atParagraphEnd
        )
        return true
    }

    private func attachCompletionCallbacks(to editor: BlockTextView, sceneID: WritingDocumentID) {
        guard let completion = completionController else { return }
        let graph = editor.mediaState.graphSession
        completion.observeForegroundCompletion(owner: graph) { [weak graph] busy in
            graph?.foregroundChanged(busy)
        }
        completion.suggestionDidChange = { [weak self, weak editor] suggestion in
            guard let self, controller.focusedSceneID == sceneID else { return }
            editor?.ghostText = suggestion
        }
        completion.conversationSuggestionDidChange = { [weak self, weak editor] block in
            guard let self, controller.focusedSceneID == sceneID else { return }
            editor?.showConversationPrompt(
                block.map {
                    NSRange(location: $0.utf16Range.lowerBound, length: $0.utf16Range.count)
                }
            )
        }
    }

    private func handleCompletionCommand(
        for sceneID: WritingDocumentID,
        editor: BlockTextView,
        selector: Selector
    ) -> Bool {
        guard controller.focusedSceneID == sceneID,
              let completion = completionController
        else { return false }

        if selector == #selector(NSStandardKeyBindingResponding.insertTab(_:)) {
            guard let accepted = completion.acceptSuggestion() else { return false }
            editor.breakUndoCoalescing()
            editor.insertText(accepted, replacementRange: editor.selectedRange())
            editor.breakUndoCoalescing()
            editor.postGhostAnnouncement("제안을 수락했어요")
            return true
        }

        if selector == #selector(NSStandardKeyBindingResponding.insertNewline(_:)) {
            completion.acceptConversationSuggestion()
            return false
        }

        if selector == #selector(NSStandardKeyBindingResponding.moveRight(_:)) {
            let range = editor.selectedRange()
            guard range.length == 0,
                  let word = completion.acceptWord(insertionLocation: range.location)
            else { return false }
            editor.breakUndoCoalescing()
            editor.insertText(word, replacementRange: range)
            editor.breakUndoCoalescing()
            if let remaining = editor.ghostText, !remaining.isEmpty {
                editor.postGhostAnnouncement("한 단어를 수락했어요 — 남은 제안: \(remaining.prefix(60))")
            } else {
                editor.postGhostAnnouncement("제안 전체를 수락했어요")
            }
            return true
        }

        if selector == #selector(NSStandardKeyBindingResponding.cancelOperation(_:))
            || selector == #selector(NSStandardKeyBindingResponding.complete(_:)) {
            if completion.hasSuggestion {
                completion.dismissSuggestion()
                editor.postGhostAnnouncement("제안을 거절했어요")
                return true
            }
            if completion.hasConversationSuggestion {
                completion.dismissConversationSuggestion(remember: true)
                return true
            }
            return false
        }

        return false
    }

    // MARK: - Private Helpers

    private var effectiveStreamWidth: CGFloat {
        let candidate = contentView.bounds.width > 0 ? contentView.bounds.width : bounds.width
        return max(260, candidate > 0 ? candidate : controller.availableWidth)
    }

    private var effectiveVisibleRect: CGRect {
        let visible = documentVisibleRect
        if visible.height > 0 && visible.width > 0 {
            return visible
        }
        let fallbackSize = bounds.size.height > 0 ? bounds.size : CGSize(width: effectiveStreamWidth, height: 600)
        return CGRect(origin: contentView.bounds.origin, size: fallbackSize)
    }

    private func updateCanvasSize() {
        let width = effectiveStreamWidth
        let bottomGutter = max(120, effectiveVisibleRect.height * 0.25)
        let targetHeight = max(effectiveVisibleRect.height, controller.totalContentHeight + bottomGutter)
        let targetSize = CGSize(width: width, height: targetHeight)
        if streamCanvas.frame.size != targetSize {
            streamCanvas.setFrameSize(targetSize)
        }
    }

    private func positionMaterializedHosts() {
        for (id, host) in materializedHosts {
            guard let frame = controller.slotFrame(for: id) else { continue }
            if host.frame != frame {
                host.frame = frame
            }
        }
    }

    private func applyPresentationToMaterializedHosts() {
        backgroundColor = theme.editorSurface
        streamCanvas.layer?.backgroundColor = theme.editorSurface.cgColor
        for host in materializedHosts.values {
            host.applyPresentation(
                theme: theme,
                lineSpacing: lineSpacing,
                baseFontSize: baseFontSize,
                proseLayout: proseLayout,
                increaseContrast: increaseContrast,
                isEditable: isEditable
            )
        }
    }

    private func updateTypographyMetrics() {
        controller.updateLayoutMetrics(
            availableWidth: effectiveStreamWidth,
            baseFontSize: baseFontSize,
            lineSpacing: lineSpacing
        )
        applyPresentationToMaterializedHosts()
        updateCanvasSize()
        positionMaterializedHosts()
    }

    private func readSceneBody(for sceneID: WritingDocumentID) -> String {
        if let host = materializedHosts[sceneID] {
            return host.textView.serialize()
        }
        if let bodyProvider {
            return bodyProvider(sceneID)
        }
        return projectSession?.document(sceneID)?.body ?? ""
    }

    private static func isCaretAtParagraphEnd(_ storage: NSString, caret: Int) -> Bool {
        let paragraph = storage.paragraphRange(for: NSRange(location: caret, length: 0))
        guard paragraph.upperBound > caret else { return true }
        let tail = storage.substring(with: NSRange(location: caret, length: paragraph.upperBound - caret))
        return tail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

private final class ScriveningsObserverToken {
    let center: NotificationCenter
    let token: NSObjectProtocol

    init(center: NotificationCenter, token: NSObjectProtocol) {
        self.center = center
        self.token = token
    }

    deinit {
        center.removeObserver(token)
    }
}

// MARK: - SwiftUI Representable & Docked Workspace Tile

struct ScriveningsEditorSurface: NSViewRepresentable {
    @Bindable var projectSession: ProjectSession
    let editorRequests: ProjectEditorRequests
    @Bindable var completion: CompletionController
    @ObservedObject var settings: CompletionSettings
    let scope: ScriveningsScope
    let theme: PurloryTheme
    let controller: ScriveningsController
    var vaultStore: VaultV2Store?
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    func makeNSView(context: Context) -> ScriveningsScrollView {
        let scrollView = ScriveningsScrollView(controller: controller)
        context.coordinator.lastExternalRevision = projectSession.externalSourceRevision
        configure(scrollView, coordinator: context.coordinator)
        scrollView.reloadStream()
        return scrollView
    }

    func updateNSView(_ scrollView: ScriveningsScrollView, context: Context) {
        let externalRevision = projectSession.externalSourceRevision
        let savePhase = projectSession.savePhase
        let previousIDs = controller.slots.map(\.id)
        configure(scrollView, coordinator: context.coordinator)
        let nextIDs = controller.slots.map(\.id)
        if previousIDs != nextIDs || scrollView.materializedHosts.isEmpty {
            scrollView.reloadStream()
        } else if externalRevision != context.coordinator.lastExternalRevision {
            scrollView.syncExternalBodiesIfNeeded()
        }
        scrollView.syncSessionSavePhase(savePhase)
        context.coordinator.lastExternalRevision = externalRevision
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class Coordinator {
        var lastExternalRevision: UInt64 = 0
        private var cachedNavProjectID: WritingProjectID?
        private var cachedNavData: Data?
        private var cachedNavDocumentIDs: [WritingDocumentID] = []
        private var cachedNavTrashedIDs: Set<WritingDocumentID> = []
        private var cachedNavigation: ProjectNavigation?
        private(set) var navigationDecodeCount: Int = 0

        func memoizedNavigation(for project: WritingProject) -> ProjectNavigation? {
            let rawData = project.userData[ProjectNavigation.key]
            let docIDs = project.documents.map(\.id)
            if cachedNavProjectID == project.id,
               cachedNavData == rawData,
               cachedNavDocumentIDs == docIDs,
               cachedNavTrashedIDs == project.trashedDocumentIDs {
                return cachedNavigation
            }
            navigationDecodeCount += 1
            let decoded = try? ProjectNavigation.read(project)
            cachedNavProjectID = project.id
            cachedNavData = rawData
            cachedNavDocumentIDs = docIDs
            cachedNavTrashedIDs = project.trashedDocumentIDs
            cachedNavigation = decoded
            return decoded
        }
    }

    private func configure(_ scrollView: ScriveningsScrollView, coordinator: Coordinator) {
        scrollView.projectSession = projectSession
        scrollView.vaultStore = vaultStore
        scrollView.completionController = completion
        scrollView.editorRequests = editorRequests
        scrollView.assetCatalog = projectSession.assetCatalog
        scrollView.theme = theme
        scrollView.increaseContrast = colorSchemeContrast == .increased
        scrollView.lineSpacing = CGFloat(settings.effectiveLineSpacing)
        scrollView.baseFontSize = CGFloat(settings.editorFontSize)
        scrollView.proseLayout = projectSession.projectPresentation?.mode == .fiction ? .continuous : .spaced
        scrollView.isEditable = projectSession.phase == .ready && !projectSession.isTransitioning
        scrollView.bodyProvider = { [weak projectSession] id in
            projectSession?.document(id)?.body ?? ""
        }

        // Observe metadata-only `projectPresentation` (plus `externalSourceRevision` in `updateNSView`)
        // so ordinary in-scene body edits never trigger redundant SwiftUI `updateNSView` passes.
        if let project = projectSession.projectPresentation {
            let navigation = coordinator.memoizedNavigation(for: project)
            controller.load(scope: scope, project: project, navigation: navigation)
        }
    }
}

/// Docked single-material tile hosting Scrivenings continuous multi-scene editing inside `#327` layout.
struct SpatialScriveningsTile: View {
    @Bindable var session: ProjectSession
    let requests: ProjectEditorRequests
    @Bindable var completion: CompletionController
    @Bindable var model: SpatialWorkspaceController
    let theme: PurloryTheme
    var vaultStore: VaultV2Store?
    @State private var scrivenings = ScriveningsController()
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @AppStorage(PurloryUserDefaultsKeys.chromeHidden) private var chromeHidden = false

    private var increaseContrast: Bool {
        colorSchemeContrast == .increased || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }

    private var isActiveTile: Bool {
        model.selectedTile == nil || model.selectedTile == .scrivenings
    }

    private var resolvedScope: ScriveningsScope {
        model.scriveningsScope ?? ScriveningsScope(
            kind: .allManuscripts,
            title: session.projectPresentation?.title ?? "연속 편집"
        )
    }

    var body: some View {
        let active = isActiveTile
        let paperSurface = active ? theme.editorSurface : theme.inactiveEditorSurface
        VStack(spacing: 0) {
            if !chromeHidden {
                scriveningsHeader(active: active)
            }
            ScriveningsEditorSurface(
                projectSession: session,
                editorRequests: requests,
                completion: completion,
                settings: completion.settings,
                scope: resolvedScope,
                theme: theme,
                controller: scrivenings,
                vaultStore: vaultStore
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if !chromeHidden, !model.whisperTyping {
                scriveningsFooter
            }
        }
        .background(WorkspacePaperSurface(theme: theme, surface: paperSurface, cornerRadius: 0))
        .animation(WorkspaceHTMLStyle.animation(0.16), value: active)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("purlory.scrivenings.tile")
    }

    private func scriveningsHeader(active: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "doc.on.doc")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(theme.novelC)
            Text(resolvedScope.title)
                .purloryUIFont(11.5, .medium)
                .foregroundStyle(active ? theme.inkC : theme.ink2C)
                .lineLimit(1)
            Text("\(scrivenings.slots.count)개 장면")
                .font(PurloryFonts.monoUI(9.5))
                .foregroundStyle(increaseContrast ? theme.ink2C : theme.ink3C)
            Spacer(minLength: 8)
            Button {
                model.closeScrivenings(activating: scrivenings.focusedSceneID ?? session.selectedDocumentID)
                requests.focusEditor()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .semibold))
                    Text("단일 문서")
                        .purloryUIFont(10.5)
                }
                .foregroundStyle(theme.ink2C)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("연속 편집 닫기 · 단일 문서로 돌아가기")
            .accessibilityIdentifier("purlory.scrivenings.close")
        }
        .padding(.horizontal, 14)
        .frame(height: SpatialManilaTabBarView.height)
        .background(active ? theme.editorSurfaceC : theme.inactiveEditorSurfaceC)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(increaseContrast ? theme.sepStrongC : theme.borderHairlineC)
                .frame(height: 1)
        }
    }

    private var scriveningsFooter: some View {
        let totalUTF16 = scrivenings.slots.reduce(0) { $0 + $1.utf16Length }
        let focusedTitle = scrivenings.focusedSceneID
            .flatMap { scrivenings.slot(for: $0)?.title }
            ?? ""
        return HStack(spacing: 8) {
            if !focusedTitle.isEmpty {
                Text(focusedTitle)
                    .purloryUIFont(10)
                    .foregroundStyle(increaseContrast ? theme.ink2C : theme.ink3C)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text("\(scrivenings.slots.count)개 장면 · \(totalUTF16.formatted())자")
                .font(PurloryFonts.monoUI(10))
                .foregroundStyle(increaseContrast ? theme.footerInkC : theme.workspaceMutedC)
        }
        .padding(.horizontal, 14)
        .frame(height: 30)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(increaseContrast ? theme.sepStrongC : theme.borderHairlineC)
                .frame(height: 1)
        }
    }
}
