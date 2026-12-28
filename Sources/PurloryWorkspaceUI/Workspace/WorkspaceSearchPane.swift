import AppKit
import PurloryDocumentEngine
import PurloryFoundation
import PurloryIntelligence
import SwiftUI

enum WorkspaceSearchScope: String, CaseIterable {
    case document = "현재 문서", project = "프로젝트", commands = "도구·명령"
}

struct WorkspaceSearchRequest: Equatable {
    var sequence = 0
    var scope: WorkspaceSearchScope = .project
    var query: String?
    var documentID: WritingDocumentID?
}

struct WorkspaceSearchResult: Identifiable {
    enum Action {
        case command(WorkspaceCommandItem.Action)
        case native(ProjectDocumentKey, NSRange, String)
    }

    let id: String
    let title: String
    let detail: String
    let highlightRanges: [NSRange]
    let action: Action

    init(
        id: String,
        title: String,
        detail: String,
        highlightRanges: [NSRange] = [],
        action: Action
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.highlightRanges = highlightRanges
        self.action = action
    }
}

/// One persistent, explicit search surface with Dual FTS5 local source indexing,
/// Kiwi lemmatization, BM25 ranking, query syntax feedback, and pagination.
@MainActor final class WorkspaceSearchModel: ObservableObject {
    static let pageSize = 50

    @Published var query = ""
    @Published var scope: WorkspaceSearchScope = .project
    @Published private(set) var results: [WorkspaceSearchResult] = []
    @Published var selection = 0
    @Published private(set) var searching = false
    @Published private(set) var loadingMore = false
    @Published private(set) var hasMore = false
    @Published private(set) var totalSourceCount = 0
    @Published private(set) var loadedSourceCount = 0
    @Published private(set) var parsedQuery: ParsedSearchQuery?
    @Published private(set) var message: String?
    var documentID: WritingDocumentID?
    private var task: Task<Void, Never>?
    private var loadMoreTask: Task<Void, Never>?
    private var ticket = 0
    private var activeIdentity: ProjectRuntimeIdentity?
    private var activeQuery = ""
    private var activeOrigin: WritingDocumentID?

    func cancel() {
        ticket += 1
        task?.cancel()
        task = nil
        loadMoreTask?.cancel()
        loadMoreTask = nil
        searching = false
        loadingMore = false
    }

    func update(session: ProjectSession, requests: ProjectEditorRequests, spatial: SpatialWorkspaceController) {
        cancel()
        results = []
        selection = 0
        hasMore = false
        totalSourceCount = 0
        loadedSourceCount = 0
        parsedQuery = nil
        message = nil
        guard let project = session.activeProject, let identity = session.runtimeIdentity else { return }
        let origin = documentID.flatMap { session.document($0) != nil ? $0 : nil } ?? identity.key.documentID
        documentID = origin
        let key = ProjectDocumentKey(projectID: project.id, documentID: origin)
        let editor = requests.editor(for: key)
        let native = editor?.hasMarkedText() == true ? nil : editor?.string
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines), scope = scope
        guard query.utf16.count <= 500 else { message = "검색어를 조금 줄여 주세요."
            return
        }
        let parsed = SearchQueryParser.parse(query)
        parsedQuery = query.isEmpty ? nil : parsed
        activeIdentity = identity
        activeQuery = query
        activeOrigin = origin
        let typewriter = spatial.typewriter, focus = spatial.focusDimming, current = ticket
        let sourceIndex = session.sourceSearchIndex
        searching = true
        task = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(140))
                let worker = Task.detached(priority: .userInitiated) {
                    try await Self.buildFirstPage(
                        project: project,
                        origin: origin,
                        native: native,
                        query: query,
                        scope: scope,
                        typewriter: typewriter,
                        focus: focus,
                        sourceIndex: sourceIndex
                    )
                }
                let built = try await withTaskCancellationHandler { try await worker.value }
                    onCancel: { worker.cancel() }
                try Task.checkCancellation()
                guard let self, ticket == current else { return }
                guard session.runtimeIdentity == identity, session.activeProject?.id == project.id else {
                    searching = false
                    task = nil
                    return
                }
                if scope == .document, !query.isEmpty {
                    results = built.results
                    await Task.yield()
                    try Task.checkCancellation()
                    guard ticket == current, session.runtimeIdentity == identity else { return }
                    let page = try await Self.buildFirstPage(
                        project: project, origin: origin, native: nil, query: query, scope: .project,
                        typewriter: typewriter, focus: focus, sourceIndex: sourceIndex
                    )
                    try Task.checkCancellation()
                    guard ticket == current, session.runtimeIdentity == identity else { return }
                    results.append(contentsOf: page.results.filter { result in
                        guard case .command(.source(let reference)) = result.action else { return false }
                        return native == nil || reference.key.documentID != origin
                    })
                    hasMore = page.hasMore
                    totalSourceCount = page.totalSourceCount
                    loadedSourceCount = page.loadedSourceCount
                    parsedQuery = page.parsedQuery
                    searching = false
                    task = nil
                    return
                }
                results = built.results
                hasMore = built.hasMore
                totalSourceCount = built.totalSourceCount
                loadedSourceCount = built.loadedSourceCount
                parsedQuery = built.parsedQuery
                searching = false
                task = nil
            } catch {
                guard let self, ticket == current else { return }
                searching = false
                task = nil
                if !(error is CancellationError) { message = "검색을 다시 시도해 주세요." }
            }
        }
    }

    func loadMore(session: ProjectSession) {
        guard scope != .commands,
              !searching,
              !loadingMore,
              hasMore,
              !activeQuery.isEmpty,
              let origin = activeOrigin,
              let identity = activeIdentity,
              session.runtimeIdentity == identity,
              let project = session.activeProject else { return }
        let current = ticket
        let offset = loadedSourceCount
        let query = activeQuery
        let sourceIndex = session.sourceSearchIndex
        loadingMore = true
        loadMoreTask?.cancel()
        loadMoreTask = Task { [weak self] in
            do {
                try Task.checkCancellation()
                let worker = Task.detached(priority: .userInitiated) {
                    try await SourceSearch.search(
                        query: query,
                        in: project,
                        origin: origin,
                        cursor: 0,
                        options: SourceSearchOptions(
                            scope: .project,
                            purpose: .inspection,
                            offset: offset,
                            limit: Self.pageSize,
                            enableLemmatization: true,
                            enableRanking: true
                        ),
                        index: sourceIndex
                    )
                }
                let page = try await withTaskCancellationHandler { try await worker.value }
                    onCancel: { worker.cancel() }
                try Task.checkCancellation()
                guard let self, ticket == current,
                      session.runtimeIdentity == identity,
                      session.activeProject?.id == project.id else { return }
                var seen = Set(results.map(\.id))
                var merged = results
                for hit in page.hits {
                    if scope == .document, hit.documentID == origin, results.first?.id.hasPrefix("native.") == true {
                        continue
                    }
                    let mapped = Self.makeResult(from: hit, projectID: project.id)
                    if seen.insert(mapped.id).inserted {
                        merged.append(mapped)
                    }
                }
                results = merged
                loadedSourceCount = offset + page.hits.count
                totalSourceCount = page.totalCount
                hasMore = page.hasMore
                loadingMore = false
                loadMoreTask = nil
            } catch {
                guard let self, ticket == current else { return }
                loadingMore = false
                loadMoreTask = nil
                if !(error is CancellationError) { message = "추가 결과를 불러올 수 없어요." }
            }
        }
    }

    private struct BuiltSearchPage {
        let results: [WorkspaceSearchResult]
        let hasMore: Bool
        let totalSourceCount: Int
        let loadedSourceCount: Int
        let parsedQuery: ParsedSearchQuery?
    }

    private nonisolated static func buildFirstPage(
        project: WritingProject,
        origin: WritingDocumentID,
        native: String?,
        query: String,
        scope: WorkspaceSearchScope,
        typewriter: Bool,
        focus: Bool,
        sourceIndex: ProjectSourceIndex
    ) async throws -> BuiltSearchPage {
        try Task.checkCancellation()
        if scope == .document {
            guard !query.isEmpty, let native else {
                return BuiltSearchPage(
                    results: [],
                    hasMore: false,
                    totalSourceCount: 0,
                    loadedSourceCount: 0,
                    parsedQuery: nil
                )
            }
            let text = native as NSString, revision = DocumentOutline.stableHash(native)
            var offset = 0, matches: [WorkspaceSearchResult] = []
            while offset < text.length {
                try Task.checkCancellation()
                let range = text.range(of: query, options: .caseInsensitive,
                                       range: NSRange(location: offset, length: text.length - offset))
                guard range.location != NSNotFound else { break }
                offset = range.upperBound
                let start = max(0, range.location - 24), end = min(text.length, range.upperBound + 48)
                let context = text.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: end - start))
                let snippet = text.substring(with: context).replacingOccurrences(of: "\n", with: " ")
                let highlight = NSRange(location: range.location - context.location, length: range.length)
                matches.append(.init(id: "native.\(range.location)",
                                     title: snippet,
                                     detail: "본문 · \(matches.count + 1)번째 일치",
                                     highlightRanges: [highlight],
                                     action: .native(
                                         .init(projectID: project.id, documentID: origin),
                                         range,
                                         revision
                                     )))
            }
            return BuiltSearchPage(
                results: matches,
                hasMore: false,
                totalSourceCount: matches.count,
                loadedSourceCount: matches.count,
                parsedQuery: nil
            )
        }

        let parsed = query.isEmpty ? nil : SearchQueryParser.parse(query)
        let commandQuery = parsed?.hasStructuredSyntax == true
            ? (parsed?.positiveTerms.first?.text ?? "")
            : query

        var results: [WorkspaceSearchResult] = []
        if scope == .commands || !(parsed?.hasStructuredSyntax ?? false) {
            results = WorkspaceCommandSearch.items(in: project, query: commandQuery, typewriter: typewriter,
                                                   focus: focus, includeSources: false, limit: 100)
                .filter { scope != .commands || $0.kind == .command }
                .map { WorkspaceSearchResult(id: $0.id, title: $0.title,
                                             detail: "\($0.kind.rawValue) · \($0.detail)", action: .command($0.action))
                }
        }

        if scope == .project, !query.isEmpty {
            let page = try await SourceSearch.search(
                query: query,
                in: project,
                origin: origin,
                cursor: 0,
                options: SourceSearchOptions(
                    scope: .project,
                    purpose: .inspection,
                    offset: 0,
                    limit: Self.pageSize,
                    enableLemmatization: true,
                    enableRanking: true
                ),
                index: sourceIndex
            )
            for hit in page.hits {
                results.append(makeResult(from: hit, projectID: project.id))
            }
            return BuiltSearchPage(
                results: results,
                hasMore: page.hasMore,
                totalSourceCount: page.totalCount,
                loadedSourceCount: page.hits.count,
                parsedQuery: page.query
            )
        }
        return BuiltSearchPage(
            results: results,
            hasMore: false,
            totalSourceCount: 0,
            loadedSourceCount: 0,
            parsedQuery: parsed
        )
    }

    private nonisolated static func makeResult(from hit: SourceSearchHit,
                                               projectID: WritingProjectID) -> WorkspaceSearchResult {
        let reference = OriginalSourceReference(
            key: .init(projectID: projectID, documentID: hit.documentID),
            revision: hit.revision,
            evidence: .init(documentID: hit.documentID, quote: hit.matchedText, utf16Hint: hit.matchedRange.location),
            selection: .passage
        )
        let kindLabel: String = switch hit.reason {
        case .literal: "원문"
        case .lemma: "활용형"
        case .title: "제목"
        case .confirmedName: "이름·별칭"
        }
        let detail = hit.sceneHeading.map { "\(kindLabel) · \(hit.title) › \($0)" } ?? "\(kindLabel) · \(hit.title)"
        let title = hit.snippet.isEmpty ? hit.evidence.quote.replacingOccurrences(of: "\n", with: " ") : hit.snippet
        return WorkspaceSearchResult(
            id: hit.id,
            title: title,
            detail: detail,
            highlightRanges: hit.highlightRanges,
            action: .command(.source(reference))
        )
    }

    func move(_ delta: Int) {
        guard !results.isEmpty else { return }
        selection = (selection + delta + results.count) % results.count
    }

    func activate(session: ProjectSession, requests: ProjectEditorRequests, spatial: SpatialWorkspaceController,
                  toggleTheme: () -> Void) {
        guard results.indices.contains(selection), let project = session.activeProject else { return }
        switch results[selection].action {
        case .native(let key, let range, let revision):
            guard key.projectID == project.id, let editor = requests.editor(for: key),
                  !editor.hasMarkedText(), DocumentOutline.stableHash(editor.string) == revision,
                  range.upperBound <= editor.string.utf16.count else {
                message = "문서가 바뀌었습니다. 새 검색 결과를 선택해 주세요."
                return
            }
            guard editor.window?.makeFirstResponder(editor) == true else { return }
            editor.setSelectedRange(range)
            editor.scrollRangeToVisible(range)
            editor.showFindIndicator(for: range)
        case .command(let action):
            switch action {
            case .typewriter: spatial.typewriter.toggle()
            case .focus: spatial.focusDimming.toggle()
            case .openAll: spatial.openAll()
            case .theme: toggleTheme()
            case .tool(let tile):
                if tile == .inspector { spatial.openPouchTools() }
                else if !spatial.layout.contains(tile) { spatial.toggle(tile) }
                else { spatial.selectTile(tile) }
            case .document(let id): spatial.open(id)
            case .character(let id, let card):
                spatial.open(id)
                if !spatial.layout.contains(.characters) { spatial.toggle(.characters) }
                spatial.expandedItem = card.uuidString
                spatial.selectTile(.characters)
                spatial.pouchSection = .object
            case .source(let reference):
                let inspection = ProjectSourceInspection(session: session)
                guard let token = inspection.capture(),
                      requests.jump(to: reference, inspection: inspection, token: token, in: session) else {
                    message = requests.sourceNavigationError ?? "원문 위치를 확인할 수 없습니다."
                    return
                }
            }
        }
    }
}

struct WorkspaceSearchPane: View {
    @Bindable var session: ProjectSession
    @ObservedObject var requests: ProjectEditorRequests
    @Bindable var spatial: SpatialWorkspaceController
    let theme: PurloryTheme
    let toggleTheme: () -> Void
    @StateObject private var search = WorkspaceSearchModel()
    @State private var searchFieldFocused = false
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    private var increaseContrast: Bool {
        colorSchemeContrast == .increased || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }

    private var scopeTitle: String {
        guard search.scope == .document else { return "문서·인물·원문·도구" }
        return (search.documentID ?? session.selectedDocumentID).flatMap { session.document($0)?.title } ?? "현재 문서"
    }

    private var resultCountText: String {
        if search.results.isEmpty { return "0개" }
        if search.hasMore, search.totalSourceCount > search.loadedSourceCount {
            return "\(search.selection + 1) / \(search.results.count) (원문 \(search.totalSourceCount)개)"
        }
        return "\(search.selection + 1) / \(search.results.count)"
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.workspaceMutedC)
                    WorkspaceSearchField(
                        query: $search.query,
                        theme: theme,
                        focusSequence: spatial.searchRequest.sequence,
                        onFocusChange: { searchFieldFocused = $0 },
                        activate: activate,
                        move: { search.move($0) },
                        cancel: { spatial.dismissObject?(.search) }
                    )
                    if !search.query.isEmpty {
                        Button {
                            search.query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(theme.workspaceMutedC)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("검색어 지우기")
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(theme.chipC, in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(
                            searchFieldFocused ? theme.blueC : (increaseContrast ? theme.sepStrongC : .clear),
                            lineWidth: searchFieldFocused ? 1.5 : (increaseContrast ? 1 : 0)
                        )
                )

                WorkspaceSearchScopeControl(selection: $search.scope, theme: theme)

                if let parsed = search.parsedQuery, parsed.hasStructuredSyntax || !parsed.warnings.isEmpty {
                    queryOperatorFeedback(parsed)
                }

                HStack {
                    Text(scopeTitle).lineLimit(1)
                    Spacer(minLength: 4)
                    if search.searching || search.loadingMore { ProgressView().controlSize(.mini) }
                    Text(resultCountText)
                    Button { advance(-1) } label: { Image(systemName: "chevron.up") }.help("이전 결과")
                    Button { advance(1) } label: { Image(systemName: "chevron.down") }.help("다음 결과")
                }.purloryUIFont(10).foregroundStyle(theme.ink2C).buttonStyle(.plain)
                if let message = search.message { Text(message).purloryUIFont(11).foregroundStyle(theme.dangerC) }
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(Array(search.results.enumerated()), id: \.element.id) { index, result in
                                let selected = search.selection == index
                                Button { search.selection = index
                                    activate()
                                } label: {
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(highlightedTitle(for: result))
                                            .purloryUIFont(12, .medium)
                                            .foregroundStyle(theme.inkC)
                                            .lineLimit(2)
                                        Text(result.detail).purloryUIFont(10)
                                            .foregroundStyle(selected || increaseContrast ? theme.ink2C : theme.ink2C
                                                .opacity(0.80))
                                            .lineLimit(2)
                                    }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
                                        .background(selected ? theme.activeBgC : .clear,
                                                    in: RoundedRectangle(
                                                        cornerRadius: PurloryRadius.paper,
                                                        style: .continuous
                                                    ))
                                }.buttonStyle(.plain).id(index)
                            }
                            if search.hasMore {
                                let remaining = max(0, search.totalSourceCount - search.loadedSourceCount)
                                Button {
                                    search.loadMore(session: session)
                                } label: {
                                    HStack(spacing: 6) {
                                        if search.loadingMore {
                                            ProgressView().controlSize(.mini)
                                        }
                                        Text(search.loadingMore ? "불러오는 중…" : "결과 더 보기 (\(remaining)개 남음)")
                                            .purloryUIFont(11, .medium)
                                    }
                                    .foregroundStyle(theme.blueC)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 8)
                                    .background(theme.chipC, in: Capsule())
                                }
                                .buttonStyle(WorkspacePillButtonStyle(theme: theme))
                                .disabled(search.loadingMore)
                                .accessibilityIdentifier("purlory.workspace.search.load-more")
                                .padding(.top, 4)
                            }
                            if search.results.isEmpty, !search.searching {
                                Text(search.query.isEmpty ? "검색어를 입력해 주세요" : "일치하는 결과가 없습니다")
                                    .purloryUIFont(12).foregroundStyle(theme.ink2C).padding(.vertical, 24)
                            }
                        }
                    }.onChange(of: search.selection) { _, index in proxy.scrollTo(index) }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 4)

            Text("↑↓ 선택 · Enter 열기 · ⌘G 다음 찾기")
                .purloryUIFont(9.5)
                .foregroundStyle(theme.workspaceMutedC.opacity(increaseContrast ? 1.0 : 0.62))
                .frame(maxWidth: .infinity)
                .frame(height: 30)
                .padding(.horizontal, 14)
        }
        .focusedValue(\.hasPurloryEditor, true)
        .accessibilityIdentifier("purlory.workspace.search")
        .onAppear { configure()
            spatial.advanceSearch = { advance($0) }
        }
        .onDisappear { search.cancel()
            spatial.advanceSearch = nil
        }
        .onChange(of: spatial.searchRequest) { _, _ in configure() }
        .onChange(of: search.query) { _, _ in update() }
        .onChange(of: search.scope) { _, _ in update() }
        .onChange(of: session.runtimeIdentity) { _, _ in update() }
        .onChange(of: session.isTransitioning) { _, value in if value { search.cancel() } else { update() } }
        .onChange(of: spatial.typewriter) { _, _ in update() }
        .onChange(of: spatial.focusDimming) { _, _ in update() }
    }

    private func queryOperatorFeedback(_ parsed: ParsedSearchQuery) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            let badges = operatorLabels(for: parsed)
            if !badges.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(badges, id: \.self) { label in
                            Text(label)
                                .purloryUIFont(9.5, .medium)
                                .foregroundStyle(theme.ink2C)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(theme.chipC, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        }
                    }
                }
            }
            if let warning = parsed.warnings.first {
                Text(warning)
                    .purloryUIFont(10)
                    .foregroundStyle(theme.dangerC)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func operatorLabels(for parsed: ParsedSearchQuery) -> [String] {
        var labels: [String] = []
        for term in parsed.positiveTerms where term.isPhrase {
            labels.append("구문 \"\(term.text)\"")
        }
        for term in parsed.negatedTerms {
            labels.append("제외 \(term.text)")
        }
        for filter in parsed.filters {
            let prefix = filter.isNegated ? "-" : ""
            labels.append("\(prefix)\(filter.field.rawValue):\(filter.value)")
        }
        return labels
    }

    private func highlightedTitle(for result: WorkspaceSearchResult) -> AttributedString {
        var attributed = AttributedString(result.title)
        guard !result.highlightRanges.isEmpty else { return attributed }
        let ns = result.title as NSString
        for range in result.highlightRanges {
            guard range.location >= 0, NSMaxRange(range) <= ns.length,
                  let swiftRange = Range(range, in: result.title),
                  let lower = AttributedString.Index(swiftRange.lowerBound, within: attributed),
                  let upper = AttributedString.Index(swiftRange.upperBound, within: attributed) else { continue }
            attributed[lower ..< upper].backgroundColor = theme.blueC.opacity(0.18)
            attributed[lower ..< upper].foregroundColor = theme.inkC
        }
        return attributed
    }

    private func configure() {
        search.scope = spatial.searchRequest.scope
        search.documentID = spatial.searchRequest.documentID ?? session.selectedDocumentID
        if let query = spatial.searchRequest.query { search.query = query }
        update()
    }

    private func update() {
        search.update(session: session, requests: requests, spatial: spatial)
    }

    private func activate() {
        search.activate(
            session: session,
            requests: requests,
            spatial: spatial,
            toggleTheme: toggleTheme
        )
    }

    private func advance(_ delta: Int) {
        search.move(delta)
        activate()
    }
}

private struct WorkspaceSearchScopeControl: View {
    @Binding var selection: WorkspaceSearchScope
    let theme: PurloryTheme

    var body: some View {
        let trackFill = Color(nsColor: NSColor(hex: theme.isDark ? 0xF2EFE9 : 0x191816, alpha: 0.045))
        let activeFill = theme.isDark
            ? Color(nsColor: NSColor(hex: 0xF2EFE9, alpha: 0.12))
            : Color.white.opacity(0.92)
        let activeBorder = theme.isDark
            ? Color(nsColor: NSColor(hex: 0xF2EFE9, alpha: 0.14))
            : Color(nsColor: NSColor(hex: 0x191816, alpha: 0.10))

        HStack(spacing: 2) {
            ForEach(WorkspaceSearchScope.allCases, id: \.self) { scope in
                let selected = selection == scope
                Button {
                    selection = scope
                } label: {
                    Text(scope.rawValue)
                        .purloryUIFont(10.5, selected ? .semibold : .regular)
                        .foregroundStyle(selected ? theme.inkC : theme.ink3C)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(
                            RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                .fill(selected ? activeFill : .clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                .strokeBorder(selected ? activeBorder : .clear, lineWidth: 0.5)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("purlory.workspace.search.scope.\(scope.rawValue)")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .frame(maxWidth: .infinity)
        .frame(height: 26)
        .background(trackFill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(theme.sepC, lineWidth: 0.5)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("검색 범위")
    }
}

private final class PurlorySearchField: NSSearchField {
    var onFocusChange: ((Bool) -> Void)?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            DispatchQueue.main.async { [weak self] in self?.onFocusChange?(true) }
        }
        return accepted
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        DispatchQueue.main.async { [weak self] in self?.onFocusChange?(false) }
    }
}

private struct WorkspaceSearchField: NSViewRepresentable {
    @Binding var query: String
    let theme: PurloryTheme
    let focusSequence: Int
    let onFocusChange: (Bool) -> Void
    let activate: () -> Void
    let move: (Int) -> Void
    let cancel: () -> Void
    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> PurlorySearchField {
        let field = PurlorySearchField()
        field.delegate = context.coordinator
        field.onFocusChange = onFocusChange
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = PurloryFonts.ui(12)
        (field.cell as? NSSearchFieldCell)?.searchButtonCell = nil
        (field.cell as? NSSearchFieldCell)?.cancelButtonCell = nil
        (field.cell as? NSTextFieldCell)?.usesSingleLineMode = true
        field.sendsSearchStringImmediately = true
        field.maximumRecents = 0
        field.setAccessibilityIdentifier("purlory.workspace.search.query")
        applyTheme(field)
        return field
    }

    func updateNSView(_ field: PurlorySearchField, context: Context) {
        context.coordinator.parent = self
        field.onFocusChange = onFocusChange
        applyTheme(field)
        if (field.currentEditor() as? NSTextView)?.hasMarkedText() != true, field.stringValue != query {
            field.stringValue = query
        }
        if context.coordinator.focusSequence != focusSequence {
            context.coordinator.focusSequence = focusSequence
            DispatchQueue.main.async { [weak field] in
                guard let field else { return }
                field.window?.makeFirstResponder(field)
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PurlorySearchField, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? nsView.intrinsicContentSize.width, height: nsView.intrinsicContentSize.height)
    }

    private func applyTheme(_ field: PurlorySearchField) {
        field.appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
        field.textColor = theme.ink
        field.placeholderAttributedString = NSAttributedString(
            string: "문장, \"구문\", -제외, scene:, tag:",
            attributes: [.font: PurloryFonts.ui(12), .foregroundColor: theme.workspaceMuted]
        )
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: WorkspaceSearchField
        var focusSequence = -1
        init(_ parent: WorkspaceSearchField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSSearchField,
                  (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
            parent.query = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch command {
            case #selector(NSResponder.insertNewline(_:)): parent.activate()
            case #selector(NSResponder.moveDown(_:)): parent.move(1)
            case #selector(NSResponder.moveUp(_:)): parent.move(-1)
            case #selector(NSResponder.cancelOperation(_:)): parent.cancel()
            default: return false
            }
            return true
        }
    }
}
