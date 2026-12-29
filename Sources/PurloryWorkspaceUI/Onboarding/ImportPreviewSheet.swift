import AppKit
import PurloryDocumentEngine
import PurloryFoundation
import SwiftUI

enum ImportFormat: String, CaseIterable {
    case vault = "Vault v2 평문 폴더"
    case text = "Markdown (.md) / TXT"
    case epub = "EPUB 전자책"
    case legacy = "이전 Purlory 보관함 (사본 이관)"
    case library = "Purlory 프로젝트"

    var available: Bool {
        self != .epub
    }

    func accepts(_ kind: ImportPreview.Kind) -> Bool {
        switch (self, kind) {
        case (.vault, .vault), (.text, .manuscript), (.legacy, .legacy), (.library, .project): true
        default: false
        }
    }
}

/// The file picker and drop target enter the same inspection path. Nothing is published
/// while previewing, changing the selection or dismissing this sheet.
struct ImportPreviewSheet: View {
    let coordinator: ImportProjectCoordinator
    let requests: ProjectEditorRequests
    let runtime: VaultWorkspaceRuntime?
    let close: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dark: Bool?
    @State private var previews: [ImportPreview] = []
    @State private var selected: ImportPreview?
    @State private var mode: WritingMode = .fiction
    @State private var direct = false
    @State private var operation: Task<Void, Never>?
    @State private var committing = false
    @State private var errorMessage: String?
    @State private var targeted = false
    @State private var hovered = false
    @State private var format: ImportFormat = .vault

    private var isDark: Bool {
        dark ?? (scheme == .dark)
    }

    private var theme: PurloryTheme {
        isDark ? .dark : .light
    }

    static func present(coordinator: ImportProjectCoordinator, requests: ProjectEditorRequests,
                        runtime: VaultWorkspaceRuntime?) {
        guard let parent = NSApp.keyWindow ?? NSApp.mainWindow, parent.attachedSheet == nil else { return }
        let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        let view = Self(coordinator: coordinator, requests: requests, runtime: runtime) { [weak parent, weak sheet] in
            if let sheet { parent?.endSheet(sheet) }
        }
        sheet.contentViewController = NSHostingController(rootView: view.frame(width: min(1184, parent.frame.width),
                                                                               height: min(670, parent.frame.height)))
        parent.beginSheet(sheet)
    }

    var body: some View {
        ZStack {
            InkRibbon(dark: isDark).ignoresSafeArea()
            Color.black.opacity(0.08).ignoresSafeArea()
            ScrollView {
                VStack(spacing: 0) {
                    header
                    Divider()
                    VStack(alignment: .leading, spacing: 16) {
                        dropZone
                        formats
                        report
                        if let errorMessage {
                            Text(errorMessage).foregroundStyle(theme.dangerC).textSelection(.enabled)
                        }
                    }.padding(.horizontal, 24).padding(.vertical, 20)
                    Divider()
                    footer
                }
                .frame(maxWidth: 740)
                .background(
                    theme.editorSurfaceC.opacity(0.84),
                    in: RoundedRectangle(cornerRadius: 26, style: .continuous)
                )
                .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(
                    theme.paperRimC,
                    lineWidth: 1
                ))
                .shadow(color: .black.opacity(isDark ? 0.30 : 0.09), radius: 24, y: 10)
                .inkSettle(1)
                .frame(maxWidth: .infinity).padding(.horizontal, 24).padding(.vertical, 64)
            }.defaultScrollAnchor(.center)
            VStack {
                HStack {
                    Text("원고 가져오기").font(PurloryFonts.monoUI(10.5)).foregroundStyle(theme.mutedInkC)
                    Spacer()
                    InkThemeButton(theme: theme) { dark = !isDark }
                }.padding(.horizontal, 28).padding(.top, 20)
                Spacer()
            }
        }
        .buttonStyle(.plain).purloryUIFont(12).foregroundStyle(theme.inkC)
        .environment(\.colorScheme, isDark ? .dark : .light)
        .onExitCommand { cancel() }
        .onDisappear { operation?.cancel() }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 5) {
                Text("SAFE IMPORT & COPY MIGRATION").font(PurloryFonts.monoUI(10.5)).foregroundStyle(theme.mutedInkC)
                Text("기존 원고 가져오기 · 무손실 검증").purloryUIFont(17, .semibold)
                Text(direct ? "직접 연결하면 이후 편집 내용은 원본 보관함에 저장됩니다." :
                    "원본 폴더나 이전 entries.json을 덮어쓰지 않고 검증된 새 프로젝트 사본으로 활성화합니다.")
                    .foregroundStyle(theme.ink2C).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            pill("닫기", action: cancel).disabled(committing)
        }.padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 16)
    }

    private func pill(_ title: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).purloryUIFont(12, active ? .semibold : .medium).padding(.horizontal, 13).frame(height: 34)
                .foregroundStyle(active ? theme.selectedRowInkC : theme.ink2C)
                .background(active ? theme.activeBgC : theme.hoverC, in: Capsule())
        }.inkHover(active, duration: 0.14, reduced: reduceMotion)
    }

    private var dropZone: some View {
        HStack(spacing: 14) {
            Image(systemName: "folder.badge.gearshape").font(.system(size: 18))
                .frame(width: 40, height: 40).foregroundStyle(theme.selectedRowInkC)
                .background(theme.activeBgC, in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 5) {
                if previews.count > 1 {
                    Menu(selected?.url.lastPathComponent ?? "가져올 원고 선택") {
                        ForEach(previews, id: \.url) { item in
                            Button(item.url.lastPathComponent) { select(item) }
                        }
                    }
                } else {
                    Text(selected?.url.path ?? "여기에 원고 파일이나 보관함을 끌어다 놓으세요")
                        .purloryUIFont(13, .semibold).lineLimit(1).truncationMode(.middle)
                }
                Text(selected?.excerpt ?? "Purlory · Vault v2 · Markdown · TXT")
                    .foregroundStyle(theme.mutedInkC).lineLimit(2)
            }
            Spacer()
            pill(selected == nil ? "파일·폴더 선택…" : "다시 선택…") { inspect(ProjectImportPanel.chooseSources()) }
        }.padding(.horizontal, 20).padding(.vertical, 18)
            .background(targeted || hovered ? theme.activeBgC : theme.hoverC, in: RoundedRectangle(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).stroke(theme.blueC.opacity(targeted || hovered ? 1 : 0.48),
                                                               style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
            .inkHover(targeted || hovered, duration: 0.16, reduced: reduceMotion)
            .onHover { hovered = $0 }
            .dropDestination(for: URL.self) { urls, _ in
                guard !urls.isEmpty, operation == nil else { return false }
                inspect(urls)
                return true
            } isTargeted: { targeted = $0 }
            .disabled(operation != nil)
    }

    private var formats: some View {
        HStack(spacing: 6) {
            ForEach(
                ImportFormat.allCases.filter { $0 != .library || previews.contains(where: { $0.kind == .project }) },
                id: \.self
            ) { item in
                let active = format == item
                Button {
                    select(previews.last { item.accepts($0.kind) })
                    format = item
                } label: {
                    Text((active ? "✓ " : "") + item.rawValue).purloryUIFont(10.5, .medium)
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .foregroundStyle(active ? theme.selectedRowInkC : theme.ink2C)
                        .background(active ? theme.activeBgC : theme.chipC, in: Capsule())
                }.disabled(!item.available || operation != nil)
                    .help(item.available ? item.rawValue : "현재 EPUB은 내보내기만 지원합니다.")
                    .inkHover(active, duration: 0.14, reduced: reduceMotion)
            }
        }
    }

    private var report: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if operation != nil { ProgressView().controlSize(.small) }
                else { Image(systemName: "checkmark.shield").foregroundStyle(theme.blueC) }
                Text(committing ? "원본 재확인 및 프로젝트 검증 중" : "사전 무결성 및 보안 검사").fontWeight(.semibold)
            }
            status("원고 위치 및 심볼릭 링크 검사", selected == nil ? "선택 대기" : "미리보기 확인")
            status("본문 형식 및 원본 변경 확인", selected == nil ? "선택 대기" : "가져올 때 재확인")
            status("활성화 실패 시 이전 프로젝트 상태 보존", direct ? "직접 연결" : "사본으로 이관")
        }.padding(.vertical, 14).padding(.horizontal, 16)
            .background(theme.hoverC, in: RoundedRectangle(cornerRadius: 16))
    }

    private func status(_ label: String, _ value: String) -> some View {
        HStack { Text("· " + label)
            Spacer()
            Text(value).font(PurloryFonts.monoUI(11)).foregroundStyle(theme.selectedRowInkC)
        }
        .foregroundStyle(theme.ink2C)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Group {
                if selected?.kind == .vault, runtime != nil {
                    pill("사본 가져오기", active:!direct) { direct = false }
                    pill("원본에 직접 연결", active: direct) { direct = true }
                } else if selected?.kind == .vault || selected?.kind == .project {
                    Text("기존 프로젝트의 글쓰기 모드 유지")
                } else {
                    pill("소설 프로젝트로 열기", active: mode == .fiction) { mode = .fiction }
                    pill("일반 글쓰기로 열기", active: mode == .general) { mode = .general }
                }
            }.disabled(operation != nil)
            Spacer()
            pill("취소", action: cancel).disabled(committing)
            InkAction(theme: theme, height: 36) {
                if let selected { confirm(selected) }
            } label: { Text(direct ? "원본에 직접 연결" : "검증된 사본으로 가져오기").purloryUIFont(12, .semibold) }
                .accessibilityIdentifier("purlory.import.confirm")
                .disabled(selected == nil || operation != nil)
                .opacity(selected == nil ? 0.55 : 1)
        }.padding(.horizontal, 24).padding(.top, 14).padding(.bottom, 18)
    }

    private func select(_ item: ImportPreview?) {
        direct = false
        selected = item
        if let item, let match = ImportFormat.allCases.first(where: { $0.accepts(item.kind) }) { format = match }
    }

    private func inspect(_ urls: [URL]) {
        guard operation == nil, !urls.isEmpty else { return }
        select(nil)
        errorMessage = nil
        operation = Task {
            defer { operation = nil }
            for url in urls {
                do {
                    previews.removeAll { $0.url == url }
                    let item = try await ImportPreview.inspect(url)
                    try Task.checkCancellation()
                    previews.append(item)
                    select(item)
                } catch is CancellationError { return }
                catch { errorMessage = "\(url.lastPathComponent) · \(error.localizedDescription)" }
            }
        }
    }

    private func confirm(_ item: ImportPreview) {
        guard operation == nil, selected == item, format.accepts(item.kind) else { return }
        committing = true
        operation = Task {
            defer { operation = nil
                committing = false
            }
            do {
                try await coordinator.commit(item, mode: mode, direct: direct ? runtime : nil)
                close()
                requests.focusEditor()
            } catch {
                previews.removeAll { $0.url == item.url }
                select(nil)
                errorMessage = error.localizedDescription
            }
        }
    }

    private func cancel() {
        guard !committing else { return }
        operation?.cancel()
        close()
    }
}
