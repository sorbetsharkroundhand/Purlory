import AppKit
import PurloryDocumentEngine
import PurloryFoundation
import SwiftUI
import UniformTypeIdentifiers

struct ExportPreview: View {
    enum Format: String, CaseIterable {
        case markdown = "Markdown (.md)", epub = "EPUB 전자책", print = "인쇄"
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
            let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
            sheet.title = "PURLORY · EXPORT & SYSTEM PRINT"
            sheet.isReleasedWhenClosed = false
            let view = Self(session: session, selected: current, manuscript: all, close: { [weak parent, weak sheet] in
                if let sheet { parent?.endSheet(sheet) }
            }, format: format)
            sheet.contentViewController = NSHostingController(rootView: view.frame(width: min(920, parent.frame.width),
                                                                                   height: min(
                                                                                       576,
                                                                                       parent.frame.height
                                                                                   )))
            parent.beginSheet(sheet)
        } catch { session.reportError(error) }
    }

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Picker("형식", selection: $format) {
                    ForEach(Format.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                Button("시스템 인쇄 대화상자 열기 (⌘P)", systemImage: "printer") { publish(as: .print) }
                    .keyboardShortcut("p").disabled(output == nil)
            }
            HStack(spacing: 18) {
                settings
                preview
            }
        }
        .padding(20)
        .onChange(of: format) { _, _ in destination = nil
            approval = nil
        }
        .onChange(of: whole) { _, _ in output = nil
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
        VStack(alignment: .leading, spacing: 14) {
            Text("EXPORT CONFIGURATION").font(.caption).foregroundStyle(.secondary)
            Text(format == .print ? "인쇄 설정" : "\(format == .epub ? "EPUB" : "Markdown") 내보내기 설정").font(.title2.bold())
            Text("내보낼 범위").font(.caption)
            Picker("내보낼 범위", selection: $whole) {
                Text("현재 문서 (\(selected.title))").tag(false)
                if let manuscript { Text("원고 전체 · \(manuscript.title)").tag(true) }
            }.pickerStyle(.segmented).labelsHidden()
            HStack {
                VStack(alignment: .leading) { Text("도서 제목").font(.caption)
                    Text(snapshot.title).lineLimit(1)
                }
                Spacer()
                VStack(alignment: .leading) { Text("작가 필명 (설정 연동)").font(.caption)
                    Text(snapshot.author)
                }
            }
            if format != .print {
                Text("저장 위치").font(.caption)
                HStack {
                    Text(destination?.path ?? suggestedName).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("변경") { chooseDestination() }
                }
            }
            if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            Spacer()
            Divider()
            HStack {
                Button("취소", action: close).keyboardShortcut(.cancelAction)
                Spacer()
                Button(format == .print ? "인쇄" : "\(format == .epub ? "EPUB" : "Markdown") 내보내기") {
                    publish(as: format)
                }.keyboardShortcut(.defaultAction).disabled(output == nil)
            }
        }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
    }

    private var preview: some View {
        VStack(spacing: 16) {
            HStack {
                Text("OUTPUT PREVIEW · \(format == .epub ? "EPUB 3" : format.rawValue)")
                Spacer()
                if let output {
                    Text("\(snapshot.documents.count) CHAPTERS · \(output.mediaCount) MEDIA · \(output.mathCount) MATH")
                }
            }.font(.caption2)
            ScrollView {
                if let output {
                    Text(output.document.title).font(.title2.bold()).padding(.bottom)
                    Text(String(output.document.body.prefix(4000))).font(.system(size: 15, design: .serif))
                        .lineSpacing(8).frame(maxWidth: .infinity, alignment: .leading)
                } else if error == nil { ProgressView() }
            }.padding(24).background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            if let output {
                Text("예상 용량 \(ByteCountFormatter.string(fromByteCount: Int64(output.byteCount), countStyle: .file))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .underPageBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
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
                let page = NSTextView(frame: NSRect(x: 0, y: 0, width: 620, height: 792))
                let body = output.document.body
                let style = NSMutableParagraphStyle()
                style.lineSpacing = 6
                page.textStorage?.setAttributedString(NSAttributedString(
                    string: body.isEmpty ? "(빈 원고)" : body,
                    attributes: [.font: PurloryFonts.serif(12), .foregroundColor: NSColor.black, .paragraphStyle: style]
                ))
                page.printView(nil)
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
