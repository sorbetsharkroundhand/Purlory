import Combine
import Foundation
import PurloryFoundation
import PurloryIntelligence

struct SourceSearchInput: Sendable {
    let query: String
    let project: WritingProject
    let origin: ProjectRuntimeIdentity
    let cursor: Int
    let scope: SourceSearchScope
}

/// One explicit search surface, fenced by both runtime ownership and query sequence.
/// Supports deterministic pagination beyond 200+ hits and structured query syntax feedback.
@MainActor
final class SourceSearchController: ObservableObject {
    typealias Builder = @Sendable (SourceSearchInput) async throws -> [SourceSearchHit]
    typealias PageBuilder = @Sendable (SourceSearchInput, Int, Int) async throws -> SourceSearchPage
    static let defaultPageSize = 50

    @Published private(set) var hits: [SourceSearchHit] = []
    @Published private(set) var totalHitCount = 0
    @Published private(set) var hasMore = false
    @Published private(set) var isSearching = false
    @Published private(set) var isLoadingMore = false
    @Published private(set) var isInvalidated = false
    @Published private(set) var parsedQuery: ParsedSearchQuery?
    private(set) var preparedInput: SourceSearchInput?
    private(set) var errorMessage: String?
    var didChange: (() -> Void)?
    var didInvalidate: (() -> Void)?
    private let session: ProjectSession
    private let origin: ProjectRuntimeIdentity
    private let cursor: Int
    private let delay: Duration
    private let pageSize: Int
    private let buildPage: PageBuilder
    private var ticket = 0
    private var task: Task<Void, Never>?
    private var loadMoreTask: Task<Void, Never>?
    private var subscriptions: Set<AnyCancellable> = []

    init(
        session: ProjectSession,
        origin: ProjectRuntimeIdentity,
        cursor: Int,
        delay: Duration = .milliseconds(120),
        pageSize: Int = SourceSearchController.defaultPageSize,
        build: Builder? = nil
    ) {
        self.session = session
        self.origin = origin
        self.cursor = cursor
        self.delay = delay
        self.pageSize = max(1, pageSize)
        let index = session.sourceSearchIndex
        if let build {
            self.buildPage = { input, offset, limit in
                let all = try await build(input)
                let start = min(offset, all.count)
                let end = min(start + limit, all.count)
                return SourceSearchPage(
                    query: SearchQueryParser.parse(input.query),
                    hits: Array(all[start..<end]),
                    offset: offset,
                    limit: limit,
                    totalCount: all.count,
                    hasMore: end < all.count,
                    usedIndex: false,
                    usedLemmatization: false
                )
            }
        } else {
            self.buildPage = { input, offset, limit in
                try await SourceSearch.search(
                    query: input.query,
                    in: input.project,
                    origin: input.origin.key.documentID,
                    cursor: input.cursor,
                    options: SourceSearchOptions(
                        scope: input.scope,
                        purpose: .inspection,
                        offset: offset,
                        limit: limit,
                        enableLemmatization: true,
                        enableRanking: true
                    ),
                    index: index
                )
            }
        }
        session.runtimeIdentityChanges.dropFirst().sink { [weak self] identity in
            if identity != origin { self?.invalidate() }
        }.store(in: &subscriptions)
        session.isTransitioningChanges.dropFirst().sink { [weak self] transitioning in
            if transitioning { self?.invalidate() }
        }.store(in: &subscriptions)
    }

    func search(query raw: String, scope: SourceSearchScope) {
        cancelRequest()
        guard !isInvalidated, session.runtimeIdentity == origin, session.isEditorEditable,
              let project = session.activeProject else { invalidate(); return }
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { didChange?(); return }
        guard query.utf16.count <= 500 else {
            errorMessage = "검색어를 조금 줄여 주세요."; didChange?(); return
        }
        let parsed = SearchQueryParser.parse(query)
        parsedQuery = parsed
        let input = SourceSearchInput(query: query, project: project, origin: origin, cursor: cursor, scope: scope)
        let current = ticket, delay = delay, buildPage = buildPage, pageSize = pageSize
        isSearching = true; didChange?()
        task = Task { [weak self] in
            do {
                try await Task.sleep(for: delay)
                try Task.checkCancellation()
                let worker = Task.detached(priority: .userInitiated) {
                    try await buildPage(input, 0, pageSize)
                }
                let page = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                guard let self, self.ticket == current, !self.isInvalidated,
                      self.session.runtimeIdentity == input.origin else { return }
                self.task = nil
                self.isSearching = false
                self.preparedInput = input
                self.parsedQuery = page.query
                self.hits = page.hits
                self.totalHitCount = page.totalCount
                self.hasMore = page.hasMore
                self.didChange?()
            } catch {
                guard let self, self.ticket == current, !self.isInvalidated else { return }
                self.task = nil; self.isSearching = false
                if !(error is CancellationError) { self.errorMessage = "검색할 수 없어요. 다시 시도해 주세요." }
                self.didChange?()
            }
        }
    }

    /// Loads the next deterministic page of hits off the main thread without stalling the UI.
    func loadMore() {
        guard !isInvalidated,
              !isSearching,
              !isLoadingMore,
              hasMore,
              let input = preparedInput,
              session.runtimeIdentity == input.origin else { return }
        let current = ticket
        let nextOffset = hits.count
        let pageSize = pageSize
        let buildPage = buildPage
        isLoadingMore = true
        didChange?()
        loadMoreTask?.cancel()
        loadMoreTask = Task { [weak self] in
            do {
                try Task.checkCancellation()
                let worker = Task.detached(priority: .userInitiated) {
                    try await buildPage(input, nextOffset, pageSize)
                }
                let page = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                guard let self, self.ticket == current, !self.isInvalidated,
                      self.session.runtimeIdentity == input.origin else { return }
                self.loadMoreTask = nil
                self.isLoadingMore = false
                var existingIDs = Set(self.hits.map(\.id))
                var merged = self.hits
                for hit in page.hits where existingIDs.insert(hit.id).inserted {
                    merged.append(hit)
                }
                self.hits = merged
                self.totalHitCount = page.totalCount
                self.hasMore = page.hasMore
                self.didChange?()
            } catch {
                guard let self, self.ticket == current, !self.isInvalidated else { return }
                self.loadMoreTask = nil
                self.isLoadingMore = false
                if !(error is CancellationError) {
                    self.errorMessage = "추가 결과를 불러올 수 없어요. 다시 시도해 주세요."
                }
                self.didChange?()
            }
        }
    }

    func dismiss() { invalidate(); subscriptions.removeAll() }

    private func cancelRequest() {
        ticket += 1
        task?.cancel(); task = nil
        loadMoreTask?.cancel(); loadMoreTask = nil
        hits = []
        totalHitCount = 0
        hasMore = false
        preparedInput = nil
        parsedQuery = nil
        isSearching = false
        isLoadingMore = false
        errorMessage = nil
    }

    private func invalidate() {
        guard !isInvalidated else { return }
        cancelRequest(); isInvalidated = true
        didChange?(); didInvalidate?()
    }
}
