import AppKit
import SwiftUI

/// Caret blink, active-line selection rect, ghost fade, floating toolbar, and conversation prompt state owned by
/// `BlockTextView`.
@MainActor
struct EditorOverlayState {
    var ghostAnchor: Int?
    var ghostReserve: CGFloat = 0
    var ghostOpacity: CGFloat = 1
    var ghostFadeTask: Task<Void, Never>?
    var ghostGeneration = 0

    struct OverlaySyncKey: Equatable {
        var storageEditGeneration: UInt64
        var selection: NSRange
        var selectionAffinity: NSSelectionAffinity
        var hasMarkedText: Bool
        var markedRange: NSRange
        var isFirstResponder: Bool
        var selectedImageLocation: Int?
        var boundsSize: CGSize
        var textContainerOrigin: CGPoint
        var containerWidth: CGFloat
        var fontSize: CGFloat
        var lineSpacing: CGFloat
    }

    var lastSelectionRect: NSRect?
    var lastDrawnOverlaySyncKey: OverlaySyncKey?
    var refreshingEditingOverlays = false
    var editingOverlayRefreshPending = false
    var pendingCaretBlinkRestart = false

    var toolbarHost: NSHostingView<SelectionToolbarView>?
    var workspaceSelectionPanel: NSPanel?
    var toolbarShowTask: Task<Void, Never>?
    var imageToolbarHost: NSHostingView<ImageObjectToolbarView>?
    var imageAltEditorHost: NSHostingView<ImageAltEditorView>?

    var caretBlinkTimer: Timer?
    var conversationPromptRange: NSRange?
    var mathPreviewReservedRange: NSRange?
    var mathPreviewSlotHeight: CGFloat = 0

    mutating func teardown() {
        caretBlinkTimer?.invalidate()
        caretBlinkTimer = nil
        lastDrawnOverlaySyncKey = nil
        ghostFadeTask?.cancel()
        ghostFadeTask = nil
        toolbarShowTask?.cancel()
        toolbarShowTask = nil
        mathPreviewReservedRange = nil
        mathPreviewSlotHeight = 0
    }
}
