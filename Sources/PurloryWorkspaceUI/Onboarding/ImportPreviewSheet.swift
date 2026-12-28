import AppKit
import PurloryDocumentEngine
import PurloryFoundation
import SwiftUI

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
    @State private var typed = ""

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
            theme.workspaceSurfaceC.onTapGesture { if !committing { select(nil) } }
            ScrollView {
                VStack(alignment: .leading, spacing: 36) {
                    Text("가져올 원고를 선택하세요").font(.custom("AppleMyungjo", size: 32))
                    GeometryReader { frame in
                        HStack(spacing: 32) {
                            sources.frame(width: (frame.size.width - 32) * 5 / 12)
                            preview
                        }
                    }
                    .frame(height: 400)
                    .disabled(operation != nil)
                    if let errorMessage {
                        Text(errorMessage).foregroundStyle(theme.dangerC).textSelection(.enabled)
                    }
                }
                .padding(.vertical, 64).padding(.horizontal, 92)
            }
            .overlay(alignment: .topTrailing) {
                Button(isDark ? "Pearl" : "Obsidian", systemImage: isDark ? "sun.max" : "moon") { dark = !isDark }
                    .font(.system(size: 11)).padding(.horizontal, 12).padding(.vertical, 6)
                    .background(theme.cardSurfaceC, in: Capsule())
                    .padding(.top, 16).padding(.trailing, 24)
            }
            HStack {
                if selected == nil {
                    edge(next: false) { cancel() }
                }
                Spacer()
                if let selected {
                    edge(next: true) { confirm(selected) }.disabled(operation != nil)
                }
            }
            .padding(.horizontal, 24)
            if operation != nil { ProgressView().controlSize(.small) }
        }
        .buttonStyle(.plain)
        .foregroundStyle(theme.inkC)
        .environment(\.colorScheme, isDark ? .dark : .light)
        .onExitCommand { cancel() }
        .onDisappear { operation?.cancel() }
        .task(id: selected?.url) {
            typed = ""
            guard let selected else { return }
            if reduceMotion { typed = selected.excerpt
                return
            }
            var rest = selected.excerpt[...]
            while !rest.isEmpty {
                do { try await Task.sleep(for: .milliseconds(24)) } catch { return }
                typed.append(contentsOf: rest.prefix(2))
                rest = rest.dropFirst(2)
            }
        }
    }

    private func edge(next: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: next ? "chevron.right" : "chevron.left")
                .font(.system(size: 22, weight: .light))
                .frame(width: 56, height: 96)
                .foregroundStyle(next ? theme.editorSurfaceC : theme.inkC)
                .background(next ? theme.inkC : theme.cardSurfaceC, in: RoundedRectangle(cornerRadius: 16))
        }
        .accessibilityLabel(next ? "원고 불러오기" : "처음으로")
    }

    private var sources: some View {
        VStack(spacing: 12) {
            if !previews.isEmpty {
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(previews, id: \.url) { item in
                            Button { select(selected == item ? nil : item) } label: {
                                HStack(spacing: 14) {
                                    Text(item.kind == .manuscript ? item.url.pathExtension.uppercased() : "폴더")
                                        .font(.caption).frame(width: 40, height: 40)
                                        .background(theme.workspaceSurfaceC, in: RoundedRectangle(cornerRadius: 8))
                                    Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    if selected == item { Text("선택됨").font(.caption) }
                                }
                                .padding(16)
                                .background(selected == item ? theme.selectedRowBgC : theme.cardSurfaceC,
                                            in: RoundedRectangle(cornerRadius: 12))
                            }
                            .help(item.url.path)
                        }
                    }
                }
                .frame(maxHeight: 164)
            }
            VStack(spacing: 16) {
                Image(systemName: "folder.badge.arrow.up").font(.system(size: 28))
                Text(previews.isEmpty ? "여기에 원고 파일을 끌어다 놓으세요" : "다른 원고 파일을 더 끌어다 놓으세요")
                    .font(.system(size: 14, weight: .medium))
                Button(previews.isEmpty ? "내 컴퓨터에서 파일 고르기" : "파일 추가하기", systemImage: "doc.badge.plus") {
                    inspect(ProjectImportPanel.chooseSources())
                }
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(theme.editorSurfaceC, in: RoundedRectangle(cornerRadius: 12))
                Text("Purlory　·　Vault v2　·　.md　·　.txt").font(.system(size: 11))
            }
            .multilineTextAlignment(.center).padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.cardSurfaceC, in: RoundedRectangle(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 16).stroke(targeted ? theme.blueC : theme.sepStrongC,
                                                          style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: targeted)
            .dropDestination(for: URL.self) { urls, _ in
                guard !urls.isEmpty, operation == nil else { return false }
                inspect(urls)
                return true
            } isTargeted: { targeted = $0 }
        }
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: selected == nil ? 24 : 14) {
            if selected == nil { Text("가져오기 예시　 /　 Markdown").font(.caption) }
            Text(selected?.title ?? "05. 돌아오지 않는 편지")
                .font(.custom("AppleMyungjo", size: 26)).lineLimit(2)
            Text(selected == nil ? "우체통 안쪽에는 붉은 소인이 찍힌 봉투 하나가 비스듬히 기대어 있었다." : typed)
                .font(.custom("AppleMyungjo", size: 16)).lineSpacing(7)
                .frame(minHeight: 72, alignment: .topLeading)
            Divider()
            if selected?.kind == .vault, runtime != nil {
                Picker("보관함", selection: $direct) {
                    Text("사본 가져오기").tag(false)
                    Text("원본에 직접 연결").tag(true)
                }.pickerStyle(.segmented)
            } else if selected?.kind == .manuscript || selected?.kind == .legacy {
                Picker("원고 종류", selection: $mode) {
                    Text("소설").tag(WritingMode.fiction)
                    Text("일반").tag(WritingMode.general)
                }.pickerStyle(.segmented)
            }
            Text(direct ? "수정 내용이 원본 보관함에 저장됩니다." : "원본은 그대로 두고 사본을 확인합니다.")
                .font(.caption)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.workspaceSurfaceC, in: RoundedRectangle(cornerRadius: 12))
        .padding(28)
        .background(theme.cardSurfaceC, in: RoundedRectangle(cornerRadius: 16))
    }

    private func select(_ item: ImportPreview?) {
        direct = false
        selected = item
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
        guard operation == nil, selected == item else { return }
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
