import AppKit
import PurloryFoundation
import SwiftUI

struct SpatialNavigatorPane: View {
    @Bindable var session: ProjectSession
    @ObservedObject var requests: ProjectEditorRequests
    @Bindable var model: SpatialWorkspaceController
    var completion: CompletionController?
    let theme: PurloryTheme
    let onClose: () -> Void
    var body: some View {
        // Stitch 03.png: sidebar sits flush on the rounded 24pt frame housing (no separate floating box).
        ProjectNavigatorView(session: session, editorRequests: requests, theme: theme,
                             onClose: onClose, spatial: model, completion: completion)
            .background(
                WorkspacePaperSurface(
                    theme: theme,
                    identifier: "purlory.navigator.surface",
                    surface: theme.cardSurface,
                    cornerRadius: 0
                )
            )
    }
}

struct SpatialNavigatorDragRegion: NSViewRepresentable {
    let documentID: WritingDocumentID
    let onClick: () -> Void
    func makeNSView(context: Context) -> SpatialNavigatorDragView {
        SpatialNavigatorDragView()
    }

    func updateNSView(_ view: SpatialNavigatorDragView, context: Context) {
        view.documentID = documentID
        view.onClick = onClick
        view.setAccessibilityIdentifier("purlory.navigator.drag.\(documentID.rawValue.uuidString)")
        view.setAccessibilityElement(false)
        view.toolTip = "위·아래로 순서 변경 · 작업 공간에 끌어다 놓아 열기"
    }
}

final class SpatialNavigatorDragView: NSView {
    var documentID = WritingDocumentID()
    var onClick: (() -> Void)?
    override var isFlipped: Bool {
        true
    }

    override var mouseDownCanMoveWindow: Bool {
        false
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        enclosingSpatialCanvas?.beginPanelDrag(.document(documentID), event: event, fromNavigator: true)
    }

    override func mouseDragged(with event: NSEvent) {
        enclosingSpatialCanvas?.continuePanelDrag(event)
    }

    override func mouseUp(with event: NSEvent) {
        let moved = enclosingSpatialCanvas?.model?.isDragging == true
        enclosingSpatialCanvas?.finishPanelDrag(event)
        if !moved { onClick?() }
    }

    override func cancelOperation(_ sender: Any?) {
        enclosingSpatialCanvas?.cancelInteraction()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }
}
