import AppKit
import PurloryDocumentEngine
import PurloryFoundation
import SwiftUI
import UniformTypeIdentifiers

private final class ExportSheetWindow: NSWindow {
    override var canBecomeKey: Bool {
        true
    }
}

struct ExportPreview: View {
    enum Format: String, CaseIterable {
        case epub = "EPUB 3 전자책", markdown = "통합 Markdown (.md)", print = "PDF · 인쇄"
        var ext: String {
            self == .epub ? "epub" : "md"
        }
    }

    let session: ProjectSession
    let selected: ManuscriptExportSnapshot
    let manuscript: ManuscriptExportSnapshot?
    let close: () -> Void
    @State var format: Format
    @State private var whole = false
    @State private var output: ManuscriptExportSnapshot.Rendered?
    @State private var error: String?
    @State private var destination: URL?
    @State private var printing: Task<Void, Never>?
    @State private var approval: ExportDestination.Identity?
    private var snapshot: ManuscriptExportSnapshot {
        whole ? manuscript ?? selected : selected
    }

    static func present(session: ProjectSession, documentID: WritingDocumentID, format: Format) {
        guard let parent = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        if let editor = parent.firstResponder as? BlockTextView, editor.hasMarkedText() {
            editor.unmarkText()
            editor.didChangeText()
            guard !editor.hasMarkedText() else { return }
        }
        do {
            let author = CompletionSettings.shared.authorName
            let current = try ManuscriptExportSnapshot(session: session, documentID: documentID,
                                                       whole: false, author: author)
            let all = try? ManuscriptExportSnapshot(session: session, documentID: documentID,
                                                    whole: true, author: author)
            let sheet = ExportSheetWindow(
                contentRect: .zero,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            sheet.isOpaque = false
            sheet.backgroundColor = .clear
            sheet.title = "원고 내보내기와 인쇄"
            sheet.isReleasedWhenClosed = false
            let view = Self(session: session, selected: current, manuscript: all, close: { [weak parent, weak sheet] in
                if let sheet { parent?.endSheet(sheet) }
            }, format: format)
            sheet.contentViewController = NSHostingController(rootView: view.frame(width: min(800, parent.frame.width),
                                                                                   height: min(
                                                                                       520,
                                                                                       parent.frame.height
                                                                                   )))
            parent.beginSheet(sheet)
        } catch { session.reportError(error) }
    }

    @Environment(\.colorScheme) private var colorScheme
    private var theme: PurloryTheme {
        colorScheme == .dark ? .dark : .light
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("원고 내보내기와 인쇄").font(.system(size: 15.5, weight: .semibold))
                Spacer()
                Button("닫기", action: close).keyboardShortcut(.cancelAction)
                    .buttonStyle(ExportPill(theme: theme))
            }.padding(.horizontal, 22).frame(height: 65)
            Divider()
            HStack(spacing: 0) {
                VStack(spacing: 12) {
                    ScrollView { settings }
                    HStack {
                        Button("시스템 인쇄 (⌘P)…") { publish(as: .print) }
                            .keyboardShortcut("p").buttonStyle(ExportPill(theme: theme))
                        Button {
                            publish(as: format)
                        } label: {
                            Text(format == .print ? "PDF 저장 및 인쇄…" :
                                "\(format == .epub ? "EPUB" : "Markdown") 파일로 내보내기…")
                                .frame(maxWidth: .infinity)
                        }.keyboardShortcut(.defaultAction).buttonStyle(ExportPill(theme: theme, primary: true))
                    }.disabled(output == nil || printing != nil)
                }.padding(.vertical, 20).padding(.horizontal, 22).frame(maxWidth: 419)
                Divider()
                preview.padding(22).background(theme.activeToolSurfaceC)
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(theme.inkC)
        .background(theme.editorSurfaceC)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(theme.paperRimC))
        .onChange(of: format) { _, _ in destination = nil
            approval = nil
        }
        .onDisappear { printing?.cancel() }
        .onChange(of: whole) { _, _ in output = nil
            printing?.cancel()
            destination = nil
            approval = nil
        }
        .task(id: whole) {
            let input = snapshot
            error = nil
            let work = Task.detached(priority: .userInitiated) { try input.render() }
            do {
                let value = try await withTaskCancellationHandler { try await work.value }
                    onCancel: { work.cancel() }
                try Task.checkCancellation()
                try input.validate(session)
                output = value
            } catch is CancellationError {} catch { self.error = error.localizedDescription }
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 6) {
                ForEach(Format.allCases, id: \.self) { option in
                    Button(option.rawValue) { format = option }
                        .buttonStyle(ExportPill(theme: theme, selected: format == option))
                        .accessibilityAddTraits(format == option ? .isSelected : [])
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("출간 범위 · 활성 흐름 기준").fontWeight(.semibold)
                Picker("내보낼 범위", selection: $whole) {
                    Text("현재 문서").tag(false)
                    if let manuscript { Text("원고 전체 · \(manuscript.documents.count)개 장면").tag(true) }
                }.pickerStyle(.segmented).labelsHidden()
                Text(whole ? "내비게이터 순서대로 원고를 묶습니다. 휴지통, 설정·자료 노트, 마진 메모와 다른 갈림길 초고는 제외됩니다." :
                    "현재 문서의 본문만 내보냅니다. 마진 메모는 제외됩니다.")
                    .font(.system(size: 11.5)).foregroundStyle(theme.ink2C).lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(theme.sepC))
            LabeledContent("작품 제목", value: snapshot.title).lineLimit(1)
            LabeledContent("저자 필명", value: snapshot.author.isEmpty ? "미지정" : snapshot.author).lineLimit(1)
            if let output {
                LabeledContent("이미지·수식 포함", value: "이미지 \(output.mediaCount) · 수식 \(output.mathCount)")
            }
            if format != .print {
                HStack {
                    Text(destination?.path ?? suggestedName).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("저장 위치 변경") { chooseDestination() }
                }
            }
            if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private var preview: some View {
        VStack(spacing: 16) {
            Text("\(snapshot.title)  ·  \(format == .epub ? "EPUB 3" : format.rawValue)")
                .font(.system(size: 10, design: .monospaced)).lineLimit(1).foregroundStyle(theme.ink2C)
            ScrollView {
                if let output {
                    Text(output.document.title).font(PurloryFonts.serifUI(20, .semibold)).padding(.bottom)
                    ForEach(output.preview.indices, id: \.self) { index in
                        switch output.preview[index] {
                        case .text(let text):
                            Text(text).font(PurloryFonts.serifUI(14, .regular))
                                .lineSpacing(8).frame(maxWidth: .infinity, alignment: .leading)
                        case .formula(let data, let label):
                            if let image = NSImage(data: data) {
                                Image(nsImage: image).renderingMode(.template)
                                    .resizable().scaledToFit().frame(maxHeight: image.size.height)
                                    .accessibilityLabel(label)
                            } else { Text(label) }
                        case .plot(let data, let label):
                            if let image = NSImage(data: data) {
                                Image(nsImage: image).resizable().scaledToFit().accessibilityLabel(label)
                            } else { Text(label) }
                        }
                    }
                } else if error == nil { ProgressView() }
            }
            if let output {
                Text(
                    "—  \(snapshot.documents.count)개 문서  /  \(ByteCountFormatter.string(fromByteCount: Int64(output.byteCount), countStyle: .file))  —"
                )
                .font(.system(size: 10, design: .monospaced)).foregroundStyle(theme.ink2C)
            }
        }.padding(.vertical, 26).padding(.horizontal, 28)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.editorSurfaceC, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(theme.sepC))
    }

    private struct ExportPill: ButtonStyle {
        let theme: PurloryTheme
        var selected = false
        var primary = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.isEnabled) private var enabled
        @State private var hover = false

        func makeBody(configuration: Configuration) -> some View {
            configuration.label.font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                .padding(.horizontal, 12).frame(height: 32)
                .foregroundStyle(primary ? theme.editorSurfaceC : selected ? theme.selectedRowInkC : theme.inkC)
                .background(
                    primary ? theme.blueC : selected ? theme.activeBgC : hover ? theme.hoverC : theme.chipC,
                    in: Capsule()
                )
                .opacity(enabled ? 1 : 0.5)
                .scaleEffect(configuration.isPressed && !reduceMotion ? WorkspaceHTMLStyle.pressScale : 1)
                .onHover { hover = $0 }
                .animation(reduceMotion ? nil : WorkspaceHTMLStyle.animation(0.12), value: hover)
                .animation(reduceMotion ? nil : WorkspaceHTMLStyle.animation(0.12), value: configuration.isPressed)
        }
    }

    private var suggestedName: String {
        let title = snapshot.title.replacingOccurrences(of: "/", with: "-")
        return (title.isEmpty ? "Untitled" : title) + "." + format.ext
    }

    private func chooseDestination() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: format.ext) ?? .plainText]
        panel.nameFieldStringValue = suggestedName
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let file = panel.url else { return }
        do {
            try snapshot.validate(session)
            approval = try ExportDestination.Identity(file)
            destination = file
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func publish(as kind: Format) {
        guard let output else { return }
        let input = snapshot
        do {
            try input.validate(session)
            if kind == .print {
                printing = Task {
                    defer { printing = nil }
                    let worker = Task.detached(priority: .userInitiated) { try output.publication.pieces() }
                    do {
                        let pieces = try await withTaskCancellationHandler { try await worker.value }
                            onCancel: { worker.cancel() }
                        try Task.checkCancellation()
                        try input.validate(session)
                        let page = NSTextView(frame: NSRect(x: 0, y: 0, width: 620, height: 792))
                        page.isVerticallyResizable = true
                        page.textStorage?.setAttributedString(PublicationBody.printText(pieces, width: 600))
                        page.sizeToFit()
                        page.printView(nil)
                    } catch is CancellationError {} catch { self.error = error.localizedDescription }
                }
                return
            }
            if destination == nil { chooseDestination() }
            guard let destination, let approval else { return }
            try input.validate(session)
            try approval.validate(destination)
            close()
            Task {
                let worker = Task.detached(priority: .userInitiated) {
                    if kind == .epub {
                        try EpubExporter.publish(output.document, assets: input.assets, to: destination,
                                                 author: input.author, expected: approval)
                    } else {
                        try MarkdownExporter.publish(output.document, assets: input.assets, to: destination,
                                                     expected: approval)
                    }
                }
                do { try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() } }
                catch is CancellationError {} catch { session.reportError(error) }
            }
        } catch { self.error = error.localizedDescription }
    }
}
