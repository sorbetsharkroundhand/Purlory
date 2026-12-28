import AppKit
import Combine
import PurloryDocumentEngine
import SwiftUI

@MainActor final class WorkspaceAssistancePanel: NSWindowController, NSWindowDelegate {
    private(set) static var active: WorkspaceAssistancePanel?
    static var activeTheme: PurloryTheme? {
        active?.theme
    }

    private let model: WorkspaceAssistance
    private let requests: ProjectEditorRequests
    private(set) var theme: PurloryTheme = .light
    private var panelWidth: CGFloat = 460
    private var hostingView: NSHostingView<AnyView>?
    private let backdrop = WorkspaceModalBackdrop()
    private var closing = false
    private var monitor: Any?
    private var subscriptions: Set<AnyCancellable> = []
    static func present(
        _ mode: WorkspaceAssistance.Mode,
        model: WorkspaceAssistance,
        requests: ProjectEditorRequests,
        theme: PurloryTheme,
        palette: PaletteSettings = .shared
    ) {
        guard let editor = requests.nativeEditor, editor.window != nil else { return }
        active?.close()
        if mode == .coauthor {
            guard let session = requests.registeredSession else { return }
            SourceSearchPanel.present(session: session, requests: requests)?
                .showDraft(model, theme: theme, focus: true)
            return
        }
        do { try model.capture(mode, editor: editor) } catch { return }
        presentCaptured(mode, model: model, requests: requests, editor: editor, theme: theme, palette: palette)
    }

    static func presentCaptured(
        _ mode: WorkspaceAssistance.Mode,
        model: WorkspaceAssistance,
        requests: ProjectEditorRequests,
        editor: BlockTextView? = nil,
        theme: PurloryTheme,
        palette: PaletteSettings = .shared
    ) {
        guard let targetEditor = editor ?? requests.nativeEditor, let parent = targetEditor.window else { return }
        active?.close()
        let panel = WorkspaceAssistancePanel(model: model, requests: requests)
        panel.theme = theme
        active = panel
        let width = min(460, max(300, parent.frame.width - 32))
        panel.panelWidth = width
        panel.window?.title = mode.rawValue
        let host = NSHostingView(rootView: AnyView(WorkspaceAssistanceView(
            model: model,
            theme: theme,
            close: { [weak panel] in panel?.close() }
        ).frame(width: width)))
        panel.hostingView = host
        panel.window?.contentView = host
        panel.applyTheme(theme)
        panel.window?.setContentSize(NSSize(
            width: width,
            height: mode == .coauthor ? 210 : (mode == .polish ? 230 : 150)
        ))
        panel.backdrop.show(over: parent, opacity: 0.5)
        if let window = panel.window {
            window.setFrameOrigin(.init(
                x: parent.frame.midX - width / 2,
                y: parent.frame.midY - window.frame.height / 2
            ))
            parent.addChildWindow(window, ordered: .above)
            window.makeKeyAndOrderFront(nil)
        }
        panel.fit()
        NotificationCenter.default.publisher(for: NSWindow.willCloseNotification, object: parent)
            .sink { [weak panel] _ in panel?.close() }.store(in: &panel.subscriptions)
        Publishers.CombineLatest4(palette.$preset, palette.$enabled, palette.$light, palette.$dark)
            .dropFirst()
            .sink { [weak panel] preset, enabled, light, dark in
                guard let panel, !panel.closing else { return }
                let resolved = enabled
                    ? PurloryTheme.of(panel.theme.isDark ? .dark : .light, palette: panel.theme.isDark ? dark : light)
                    : PurloryTheme.of(panel.theme.isDark ? .dark : .light, preset: preset)
                panel.applyTheme(resolved)
            }
            .store(in: &panel.subscriptions)
        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
            .sink { [weak panel] _ in
                guard let panel, !panel.closing else { return }
                panel.applyTheme(panel.theme)
            }
            .store(in: &panel.subscriptions)
    }

    private func applyTheme(_ next: PurloryTheme) {
        theme = next
        window?.appearance = NSAppearance(named: next.isDark ? .darkAqua : .aqua)
        hostingView?.rootView = AnyView(
            WorkspaceAssistanceView(model: model, theme: next, close: { [weak self] in self?.close() })
                .frame(width: panelWidth)
        )
    }

    static func dismissIfMatches(_ model: WorkspaceAssistance) {
        if active?.model === model { active?.close() }
    }

    private init(model: WorkspaceAssistance, requests: ProjectEditorRequests) {
        self.model = model
        self.requests = requests
        let panel = WorkspaceModalPanel(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        super.init(window: panel)
        panel.delegate = self
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .leftMouseDown, event.window !== window { close()
                return nil
            }
            if event.type == .keyDown, event.keyCode == 53,
               (window?.firstResponder as? NSTextView)?.hasMarkedText() != true { close()
                return nil
            }
            return event
        }
        model.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in self?.fit() }
        }.store(in: &subscriptions)
        model.$contextVersion.dropFirst().sink { [weak self] _ in self?.close() }.store(in: &subscriptions)
    }

    private func fit() {
        guard !closing, let window, let content = window.contentView, let parent = window.parent else { return }
        content.layoutSubtreeIfNeeded()
        let height = max(140, min(parent.frame.height - 64, content.fittingSize.height))
        let frame = CGRect(x: parent.frame.midX - window.frame.width / 2, y: parent.frame.midY - height / 2,
                           width: window.frame.width, height: height)
        window.setFrame(frame, display: true)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func close() {
        if !closing { window?.close() }
    }

    func windowWillClose(_ notification: Notification) {
        guard !closing else { return }
        closing = true
        model.cancel()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        subscriptions.removeAll()
        backdrop.close()
        if let window { window.parent?.removeChildWindow(window) }
        if Self.active === self { Self.active = nil }
        requests.focusEditor()
    }
}

struct WorkspaceAssistanceView: View {
    @ObservedObject var model: WorkspaceAssistance
    let theme: PurloryTheme
    let close: () -> Void
    var embedded = false
    var focusPrompt = false
    var canGenerate = true
    var prepareGeneration: (() -> Bool)?
    @FocusState private var promptFocused: Bool
    var body: some View {
        let secondaryInkC = Color(nsColor: theme.panelSecondaryInk())
        let proposalAccentC = Color(nsColor: theme.readableAccent(
            over: PurloryTheme.composited(theme.novelBg, over: theme.editorSurface)
        ))
        let applyAccentC = Color(nsColor: theme.readableAccent(
            over: PurloryTheme.composited(theme.chip, over: theme.statusbar.withAlphaComponent(1))
        ))
        VStack(spacing: 0) {
            if !embedded { HStack(spacing: 8) {
                WorkspaceIcon(name: "sparkles", size: 14).foregroundStyle(theme.novelC)
                Text(model.mode.rawValue).purloryUIFont(12, .semibold)
                Spacer()
                Button(action: close) { WorkspaceIcon(name: "xmark", size: 14).frame(width: 24, height: 24) }
                    .buttonStyle(.plain).foregroundStyle(theme.ink2C).accessibilityLabel("닫기")
            }.padding(.horizontal, 16).padding(.vertical, 10).background(theme.toolbarC) }
            VStack(alignment: .leading, spacing: 12) {
                if model.mode == .coauthor {
                    ZStack(alignment: .topLeading) {
                        if model.coauthorPrompt
                            .isEmpty { Text("어떤 장면을 이어 쓸까요?").purloryUIFont(12).foregroundStyle(secondaryInkC).padding(
                            .horizontal,
                            5
                        ).padding(.top, 8).allowsHitTesting(false) }
                        TextEditor(text: $model.coauthorPrompt).font(PurloryFonts.uiFont(12))
                            .scrollContentBackground(.hidden)
                            .focused($promptFocused).accessibilityIdentifier("purlory.coauthor.prompt")
                    }.padding(7).frame(height: embedded ? 64 : 76).background(
                        theme.chipC,
                        in: RoundedRectangle(cornerRadius: 8)
                    )
                }
                if model.mode == .polish, let original = model.capturedSelectionMarkdown, !original.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("선택한 원문")
                            .purloryUIFont(10.5, .semibold)
                            .foregroundStyle(secondaryInkC)
                        ScrollView {
                            Text(original)
                                .font(PurloryFonts.serifUI(12))
                                .lineSpacing(6)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("purlory.polish.original")
                        }
                        .frame(maxHeight: 110)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(embedded ? 8 : 12)
                    .background(theme.chipC, in: RoundedRectangle(cornerRadius: 8))
                }
                if model.mode == .polish || model.generating || !model.result.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        if model.mode == .polish {
                            Text("다듬은 제안")
                                .purloryUIFont(10.5, .semibold)
                                .foregroundStyle(proposalAccentC)
                        }
                        Group {
                            if embedded { resultText }
                            else { ScrollView { resultText }.frame(maxHeight: 176).fixedSize(
                                horizontal: false,
                                vertical: true
                            ) }
                        }
                    }.padding(embedded ? 8 : 12).background(theme.novelBgC, in: RoundedRectangle(cornerRadius: 8))
                }
                if let error = model
                    .errorMessage { Text(error).purloryUIFont(11).foregroundStyle(theme.dangerC).fixedSize(
                    horizontal: false,
                    vertical: true
                ) }
            }.padding(embedded ? 0 : 16)
            HStack(spacing: 8) {
                if !embedded, model.mode == .polish {
                    Button("취소", action: close)
                        .buttonStyle(.plain)
                        .purloryUIFont(12, .medium)
                        .foregroundStyle(theme.ink2C)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(theme.chipC, in: RoundedRectangle(cornerRadius: 8))
                        .accessibilityIdentifier("purlory.polish.cancel")
                }
                Spacer()
                if !model.generating, !model.result.isEmpty {
                    Button(model.mode == .margin ? "노트 추가" : (model.mode == .polish ? "다듬은 문장 적용" : "본문에 넣기")) {
                        if model.insert() { close() }
                    }
                    .buttonStyle(.plain).purloryUIFont(12, .semibold).foregroundStyle(applyAccentC)
                    .padding(.horizontal, 12).padding(.vertical, 4).background(
                        theme.chipC,
                        in: RoundedRectangle(cornerRadius: 8)
                    )
                    .accessibilityIdentifier("purlory.coauthor.insert")
                    .disabled(!model.canInsertResult)
                }
                Button(model.generating ? "중단" : "생성") {
                    if model.generating { model.cancel() }
                    else {
                        Task { @MainActor in
                            guard prepareGeneration?() ?? true else { return }
                            await model.generate(prompt: model.coauthorPrompt)
                        }
                    }
                }.buttonStyle(.plain).purloryUIFont(12, .semibold).foregroundStyle(theme.novelC.accessibleForegroundC)
                    .padding(.horizontal, 12).padding(.vertical, 4).background(
                        theme.novelC,
                        in: RoundedRectangle(cornerRadius: 8)
                    )
                    .disabled(!model
                        .generating &&
                        (!canGenerate ||
                            (model.mode == .coauthor && model.coauthorPrompt
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                                .isEmpty)))
                    .accessibilityIdentifier("purlory.coauthor.generate")
            }.padding(.horizontal, embedded ? 0 : 16).padding(.vertical, 10)
                .background(embedded ? Color.clear : theme.statusbarC)
        }.foregroundStyle(theme.inkC).background(embedded ? Color.clear : theme.editorSurfaceC)
            .clipShape(RoundedRectangle(cornerRadius: embedded ? 0 : 16))
            .onAppear { promptFocused = (!embedded || focusPrompt) && model.mode == .coauthor }
    }

    private var resultText: some View {
        Text(model.result.isEmpty ? "문장을 짓는 중…" : model.result)
            .font(PurloryFonts.serifUI(12)).lineSpacing(6).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}
