import AppKit
import Combine
import PurloryDocumentEngine
import PurloryFoundation
import SwiftUI

@MainActor final class AnnotationOverlay {
    private weak var editor: BlockTextView?
    private weak var session: ProjectSession?
    private weak var model: SpatialWorkspaceController?
    private let key: ProjectDocumentKey
    private var notes: [WriterAnnotation] = []
    private var marks: [MemoButton] = []
    private var observer: AnyCancellable?
    private var popover: NSPopover?
    private var hideTask: Task<Void, Never>?
    private var ranges: [NSRange] = []
    private var scheduled = false

    init(_ editor: BlockTextView, key: ProjectDocumentKey, session: ProjectSession, model: SpatialWorkspaceController) {
        self.editor = editor
        self.key = key
        self.session = session
        self.model = model
        let name = AnnotationStore.key(key.documentID)
        observer = session.activeProjectChanges.map { $0?.id == key.projectID ? $0?.userData[name] : nil }
            .removeDuplicates().sink { [weak self] data in
                self?.notes = (try? AnnotationStore.read(data, for: key.documentID).notes) ?? []
                self?.scheduleLayout()
            }
    }

    func detach() {
        observer?.cancel()
        hideTask?.cancel()
        popover?.close()
        notes.removeAll()
        marks.forEach { $0.removeFromSuperview() }
        marks.removeAll()
    }

    func scheduleLayout() {
        guard !scheduled, !notes.isEmpty || !marks.isEmpty else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.scheduled = false
            self?.refresh()
        }
    }

    private func refresh() {
        guard let editor, !editor.hasMarkedText(), let scroll = editor.enclosingScrollView,
              let session, session.activeProject?.id == key.projectID,
              let document = session.document(key.documentID),
              let interaction = editor.workspaceInteraction as? WorkspaceEditorInteraction else { return }
        let old = ranges
        ranges.removeAll()
        var groups: [Int: [WriterAnnotation]] = [:]
        let rows = editor.writingProjectionCapture.nativeRows
        for note in notes where !note.detached {
            guard let text = try? document.source.substring(in: note.range),
                  text.utf16.elementsEqual(note.quote.utf16),
                  let range = rows.inspectionRange(forSource: note.range),
                  range.upperBound <= editor.string.utf16.count else { continue }
            ranges.append(range)
            let start = (editor.string as NSString).paragraphRange(for: range).location
            groups[start, default: []].append(note)
        }
        if old != ranges { editor.needsDisplay = true }
        var index = 0
        for offset in groups.keys.sorted() {
            guard let group = groups[offset], let rect = interaction.paragraphRect(at: offset) else { continue }
            for pip in [false, true] {
                let owner: NSView = pip ? scroll : editor
                let button: MemoButton
                if index < marks.count { button = marks[index] }
                else {
                    button = MemoButton(pip: pip)
                    marks.append(button)
                    owner.addSubview(button)
                }
                index += 1
                let y = pip ? 12 + CGFloat(offset) / CGFloat(max(1, rows.nativeLength)) * max(
                    0,
                    scroll.bounds.height - 24
                )
                    : rect.minY + 15.5
                let center = CGPoint(x: pip ? scroll.bounds.maxX - 11.5 : min(editor.bounds.maxX - 26, rect.maxX + 22),
                                     y: owner.isFlipped ? y : owner.bounds.height - y)
                let frame = CGRect(x: center.x - 10, y: center.y - 10, width: 20, height: 20)
                if button.frame != frame { button.frame = frame }
                button.color = editor.palette.blue
                button.setAccessibilityLabel("작가 메모 \(group.count)개")
                button.preview = { [weak self, weak button] in
                    guard let button else { return }
                    self?.show(group: group, from: button)
                }
                button.exit = { [weak self] in self?.scheduleHide() }
                button.jump = { [weak editor] in
                    guard let editor, !editor.hasMarkedText(), offset < editor.string.utf16.count else { return }
                    editor.scrollRangeToVisible(NSRange(location: offset, length: 1))
                }
            }
        }
        while marks.count > index {
            marks.removeLast().removeFromSuperview()
        }
    }

    func drawBackground(in dirty: CGRect) {
        guard !ranges.isEmpty, let editor, let layout = editor.layoutManager,
              let container = editor.textContainer else { return }
        for range in ranges where range.upperBound <= editor.string.utf16.count {
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            layout.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange:
                NSRange(location: NSNotFound, length: 0), in: container) { rect, _ in
                    let box = rect.offsetBy(dx: editor.textContainerOrigin.x, dy: editor.textContainerOrigin.y)
                    guard box.intersects(dirty) else { return }
                    editor.palette.blue.withAlphaComponent(0.13).setFill()
                    NSBezierPath(roundedRect: box.insetBy(dx: -2, dy: 0), xRadius: 3, yRadius: 3).fill()
                    editor.palette.blue.withAlphaComponent(0.48).setFill()
                    NSRect(x: box.minX, y: box.maxY - 1.5, width: box.width, height: 1.5).fill()
                }
        }
    }

    func compose() {
        guard let editor, let session, let identity = session.runtimeIdentity, identity.key == key,
              !editor.hasMarkedText(), let document = session.document(key.documentID) else { return }
        let selection = editor.selectedRange()
        let rows = editor.writingProjectionCapture.nativeRows
        guard selection.length > 0, let start = rows.sourceOffset(forNative: selection.location),
              let end = rows.sourceOffset(forNative: selection.upperBound), end > start, end - start <= 2048,
              let quote = try? document.source.substring(in: NSRange(location: start, length: end - start)),
              rows.inspectionRange(forSource: NSRange(location: start, length: end - start)) == selection,
              let rect = editor.selectionHighlightRect() else {
            model?.showToast("메모를 남길 본문 구절을 짧게 선택해 주세요.")
            return
        }
        editor.hideSelectionToolbar()
        let entry = WriterAnnotation(id: UUID(), quote: quote, body: "", location: start, length: end - start,
                                     line: 1, detached: false, createdAt: Date())
        let composer = AnnotationComposer(quote: quote, theme: editor.palette, dismiss: { [weak self] in
            self?.popover?.close()
        }, save: { [weak self, weak session] body in
            guard let session else { return false }
            var note = entry
            note.body = body
            do {
                try session.saveAnnotation(note, replacing: nil, identity: identity)
                self?.popover?.close()
                return true
            } catch { return false }
        })
        present(composer, at: rect, in: editor, edge: .maxY, editing: true)
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(170)) } catch { return }
            if self?.popover?.behavior == .applicationDefined { self?.popover?.close() }
        }
    }

    private func show(group: [WriterAnnotation], from button: MemoButton) {
        guard let editor, let session,
              popover?.isShown != true || popover?.behavior == .applicationDefined else { return }
        let identity = session.runtimeIdentity, target = key
        let card = VStack(alignment: .leading, spacing: 10) {
            ForEach(group) { note in
                Text("“\(note.quote)”").lineLimit(2).foregroundStyle(editor.palette.blueC)
                    .padding(5).background(editor.palette.blueC.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
                Text(note.body).font(.system(size: 12)).textSelection(.enabled)
                HStack {
                    Text("작가 메모")
                    Spacer()
                    Button("삭제") { [weak self, weak session] in
                        guard let session, let identity, identity.key == self?.key else { return }
                        do {
                            try session.saveAnnotation(note, replacing: note, identity: identity, deleting: true)
                            self?.popover?.close()
                        } catch { session.reportError(error) }
                    }.disabled(identity?.key != target).buttonStyle(.plain)
                }
            }
        }.font(.system(size: 11)).padding(12).frame(width: 256)
            .foregroundStyle(editor.palette.inkC).background(editor.palette.pillC)
            .onHover { [weak self] inside in
                if inside { self?.hideTask?.cancel() } else { self?.scheduleHide() }
            }
        present(card, at: button.bounds, in: button, edge: .minX, editing: false)
    }

    private func present(_ content: some View, at rect: CGRect, in owner: NSView, edge: NSRectEdge, editing: Bool) {
        hideTask?.cancel()
        popover?.close()
        let panel = NSPopover()
        panel.behavior = editing ? .transient : .applicationDefined
        panel.animates = false
        panel.contentViewController = NSHostingController(rootView: content)
        popover = panel
        panel.show(relativeTo: rect, of: owner, preferredEdge: edge)
    }
}

@MainActor private final class MemoButton: NSButton {
    let pip: Bool
    var color = NSColor.controlAccentColor {
        didSet { needsDisplay = true }
    }

    var jump: (() -> Void)?
    var preview: (() -> Void)?
    var exit: (() -> Void)?
    private var tracking: NSTrackingArea?
    private var hovered = false
    init(pip: Bool) {
        self.pip = pip
        super.init(frame: .zero)
        refusesFirstResponder = true
        isBordered = false
        target = self
        action = #selector(activate)
        setAccessibilityIdentifier(pip ? "purlory.annotation.pip" : "purlory.annotation.dot")
    }

    required init?(coder: NSCoder) {
        nil
    }

    @objc private func activate() {
        jump?()
        preview?()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect],
                                  owner: self)
        tracking = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
        preview?()
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
        exit?()
    }

    override func draw(_ dirtyRect: NSRect) {
        let size: CGFloat = pip ? (hovered ? 10.15 : 7) : (hovered ? 11.52 : 9)
        let box = bounds.insetBy(dx: (bounds.width - size) / 2, dy: (bounds.height - size) / 2)
        let spread: CGFloat = hovered ? 4 : 3
        color.withAlphaComponent(hovered ? 0.26 : 0.18).setFill()
        NSBezierPath(ovalIn: box.insetBy(dx: -spread, dy: -spread)).fill()
        color.setFill()
        NSBezierPath(ovalIn: box).fill()
    }
}

private struct AnnotationComposer: View {
    let quote: String
    let theme: PurloryTheme
    let dismiss: () -> Void
    let save: (String) -> Bool
    @State private var bodyText = ""
    @State private var failed = false
    @FocusState private var typing: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack { Text("선택 구절 메모").bold()
                Spacer()
                Text("⌘↵ 저장")
            }
            Text("“\(quote)”").lineLimit(1).padding(5).foregroundStyle(theme.blueC)
            TextEditor(text: $bodyText).focused($typing).frame(height: 66)
                .accessibilityLabel("이 구절에 남길 메모를 입력하세요")
            if failed { Text("원문이 바뀌어 저장할 수 없습니다. 메모를 복사한 후 다시 선택해 주세요.") }
            HStack {
                Spacer()
                Button("취소", action: dismiss).keyboardShortcut(.cancelAction)
                Button("저장") { failed = !save(bodyText.trimmingCharacters(in: .whitespacesAndNewlines)) }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(12).font(.system(size: 12)).frame(width: 272)
            .foregroundStyle(theme.inkC).background(theme.pillC).onAppear { typing = true }
    }
}

/// Keep the original quote available even if the entire source selection was deleted.
private struct DetachedNoteToggle: NSViewRepresentable {
    let count: Int
    @Binding var expanded: Bool

    final class ToggleButton: NSButton {
        var toggle: (() -> Void)?
        @objc func pressed() {
            toggle?()
        }
    }

    func makeNSView(context: Context) -> ToggleButton {
        let button = ToggleButton()
        button.isBordered = false
        button.refusesFirstResponder = true
        button.alignment = .left
        button.target = button
        button.action = #selector(ToggleButton.pressed)
        button.setAccessibilityIdentifier("purlory.annotation.detached")
        return button
    }

    func updateNSView(_ button: ToggleButton, context: Context) {
        button.title = "원문 연결이 끊긴 메모 \(count)개"
        button.image = NSImage(
            systemSymbolName: expanded ? "chevron.down" : "chevron.right",
            accessibilityDescription: nil
        )
        button.imagePosition = .imageLeading
        button.setAccessibilityLabel(button.title + (expanded ? " 접기" : " 펼치기"))
        button.toggle = { expanded.toggle() }
    }
}

struct DetachedAnnotations: View {
    @State private var expanded = false
    let session: ProjectSession
    let requests: ProjectEditorRequests

    var body: some View {
        if let identity = session.runtimeIdentity, let project = session.activeProject,
           let file = try? AnnotationStore.read(project.userData[AnnotationStore.key(identity.key.documentID)],
                                                for: identity.key.documentID) {
            let detached = file.notes.filter(\.detached)
            if !detached.isEmpty {
                DetachedNoteToggle(count: detached.count, expanded: $expanded)
                    .frame(height: 28).padding(.horizontal, 12)
                if expanded {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(detached) { note in
                                Text("“\(note.quote)”").foregroundStyle(.secondary).lineLimit(2)
                                Text(note.body).textSelection(.enabled)
                                HStack {
                                    Button("선택한 구절에 연결") { reconnect(note, identity: identity) }
                                    Spacer()
                                    Button("삭제") {
                                        do { try session.saveAnnotation(note, replacing: note, identity: identity,
                                                                        deleting: true) } catch {
                                            session.reportError(error)
                                        }
                                    }
                                }
                            }
                        }
                    }.frame(maxHeight: 180).padding(12).font(.system(size: 12))
                }
            }
        }
    }

    private func reconnect(_ old: WriterAnnotation, identity: ProjectRuntimeIdentity) {
        guard let editor = requests.editor(for: identity.key), !editor.hasMarkedText(),
              let doc = session.document(identity.key.documentID) else { return }
        let rows = editor.writingProjectionCapture.nativeRows
        let selected = editor.selectedRange()
        guard selected.length > 0, let start = rows.sourceOffset(forNative: selected.location),
              let end = rows.sourceOffset(forNative: selected.upperBound), end > start, end - start <= 2048,
              rows.inspectionRange(forSource: NSRange(location: start, length: end - start)) == selected,
              let quote = try? doc.source.substring(in: NSRange(location: start, length: end - start)) else {
            requests.spatialWorkspace?.showToast("메모를 연결할 본문 구절을 선택해 주세요.")
            return
        }
        let note = WriterAnnotation(id: old.id, quote: quote, body: old.body, location: start, length: end - start,
                                    line: 1, detached: false, createdAt: old.createdAt)
        do { try session.saveAnnotation(note, replacing: old, identity: identity) }
        catch { session.reportError(error) }
    }
}
