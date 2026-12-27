import AppKit
import PurloryFoundation
import SwiftUI

/// Stitch 03 expands the selected row in place. Fall back to the header for a hidden or clipped row.
extension SpatialWorkspaceCanvasView {
    func canShowMenuBelowRow(_ id: WritingDocumentID) -> Bool {
        guard let host = hosts[.navigator], !host.isHidden else { return false }
        func visible(_ view: NSView) -> Bool {
            if let row = view as? ProjectNavigatorRowDragView, row.node == .document(id) {
                let rect = row.convert(row.bounds, to: host)
                return !row.visibleRect.isEmpty && host.bounds.height - rect.maxY >= 224
            }
            return view.subviews.contains(where: visible)
        }
        return visible(host)
    }
}

struct WorkspaceDocumentMenu: View {
    let session: ProjectSession
    let requests: ProjectEditorRequests
    let model: SpatialWorkspaceController
    let document: WritingDocument
    let theme: PurloryTheme
    let dismiss: () -> Void
    let rename: () -> Void
    @StateObject private var navigator = ProjectNavigatorController()
    @State private var hovered: String?

    var body: some View {
        let node = ProjectNavigationNode.document(document.id)
        let navigation = navigator.organization
        VStack(spacing: 2) {
            Button {
                dismiss()
                ProjectNavigatorActions.openBeside(document.id, in: session, model: model)
            } label: {
                row("옆에서 열기", "rectangle.split.2x1", shortcut: "⌥⌘O")
            }
            .accessibilityIdentifier("purlory.document.beside")
            Button {
                dismiss()
                rename()
            } label: { row("이름 바꾸기", "pencil.line") }
            Button {
                let menu = NSMenu()
                for kind in [WritingDocument.Kind.manuscript, .note, .reference] {
                    let item = NavigatorMenuAction.item(kind.navigatorTitle, symbol: kind.navigatorSymbol) {
                        apply(.kind(document.id, kind))
                    }
                    item.state = kind == document.kind ? .on : .off
                    menu.addItem(item)
                }
                menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
            } label: { row("종류 변경", "square.grid.2x2") }
            Button {
                let menu = NSMenu()
                menu.autoenablesItems = false
                let root = NavigatorMenuAction.item("최상위로 이동", symbol: nil) { apply(.drop(node, .root)) }
                root.isEnabled = navigation.parent(of: node) != nil
                menu.addItem(root)
                for folder in navigation.folders where !navigation.trashedFolders.contains(folder.id) {
                    let item = NavigatorMenuAction.item(navigation.path(folder.id), symbol: "folder") {
                        apply(.drop(node, .inside(.folder(folder.id))))
                    }
                    item.isEnabled = navigation.parent(of: node) != folder.id
                    menu.addItem(item)
                }
                menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
            } label: { row("폴더로 이동", "folder") }
            Button { apply(.trash(node)) } label: { row("휴지통으로 옮기기", "trash") }
                .padding(.top, 2)
        }
        .buttonStyle(.plain)
        .padding(12)
        .frame(maxWidth: 192)
        .background(theme.isDark ? Color(nsColor: NSColor(hex: 0x26292D)) : theme.editorSurfaceC,
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .background(MenuBounds(model: model))
        .shadow(color: .black.opacity(0.15), radius: 14, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("purlory.document.actions")
        .onAppear { navigator.configure(session: session, requests: requests, completion: nil) }
    }

    private func apply(_ edit: ProjectNavigationEdit) {
        dismiss()
        navigator.perform(edit)
    }

    private func row(_ title: String, _ symbol: String, shortcut: String? = nil) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).frame(width: 14)
            Text(title)
            Spacer(minLength: 0)
            if let shortcut { Text(shortcut).purloryUIFont(10).foregroundStyle(theme.workspaceMutedC) }
        }
        .purloryUIFont(12)
        .lineLimit(1)
        .foregroundStyle(theme.ink2C)
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(hovered == title ? theme.hoverC : .clear, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onHover { hovered = $0 ? title : nil }
    }
}

private struct MenuBounds: NSViewRepresentable {
    let model: SpatialWorkspaceController
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.setAccessibilityIdentifier("purlory.document.menu.bounds")
        model.documentMenuBounds = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}
