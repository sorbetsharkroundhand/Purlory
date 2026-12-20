import Foundation
import PurloryFoundation
import PurloryIntelligence

public struct ProjectSearchResult: Equatable, Identifiable, Sendable {
    public let projectID: WritingProjectID
    public let documentID: WritingDocumentID
    public let title: String
    public let snippet: String?
    public let query: String
    public let score: Double
    public let highlightRanges: [NSRange]

    public var id: WritingDocumentID {
        documentID
    }

    public init(
        projectID: WritingProjectID,
        documentID: WritingDocumentID,
        title: String,
        snippet: String?,
        query: String,
        score: Double = 0,
        highlightRanges: [NSRange] = []
    ) {
        self.projectID = projectID
        self.documentID = documentID
        self.title = title
        self.snippet = snippet
        self.query = query
        self.score = score
        self.highlightRanges = highlightRanges
    }

    public static func == (lhs: ProjectSearchResult, rhs: ProjectSearchResult) -> Bool {
        lhs.projectID == rhs.projectID
            && lhs.documentID == rhs.documentID
            && lhs.title == rhs.title
            && lhs.snippet == rhs.snippet
            && lhs.query == rhs.query
    }
}

public struct ProjectSearchPage: Equatable, Sendable {
    public let query: ParsedSearchQuery
    public let results: [ProjectSearchResult]
    public let offset: Int
    public let limit: Int
    public let totalCount: Int
    public let hasMore: Bool
    public let usedIndex: Bool
    public let usedLemmatization: Bool
    package let materializedResultCount: Int

    public var nextOffset: Int? {
        guard hasMore, !results.isEmpty else { return nil }
        let (next, overflow) = offset.addingReportingOverflow(results.count)
        return overflow ? nil : next
    }

    public init(
        query: ParsedSearchQuery,
        results: [ProjectSearchResult],
        offset: Int,
        limit: Int,
        totalCount: Int,
        hasMore: Bool,
        usedIndex: Bool,
        usedLemmatization: Bool,
        materializedResultCount: Int? = nil
    ) {
        self.query = query
        self.results = results
        self.offset = offset
        self.limit = limit
        self.totalCount = totalCount
        self.hasMore = hasMore
        self.usedIndex = usedIndex
        self.usedLemmatization = usedLemmatization
        self.materializedResultCount = materializedResultCount ?? results.count
    }

    public static func == (lhs: ProjectSearchPage, rhs: ProjectSearchPage) -> Bool {
        lhs.query == rhs.query
            && lhs.results == rhs.results
            && lhs.offset == rhs.offset
            && lhs.limit == rhs.limit
            && lhs.totalCount == rhs.totalCount
            && lhs.hasMore == rhs.hasMore
            && lhs.usedIndex == rhs.usedIndex
            && lhs.usedLemmatization == rhs.usedLemmatization
    }
}

public enum ProjectSearch {
    /// Ranked, Kiwi-lemmatized, query-syntax-aware, paginated document-level project search.
    public static func search(
        query rawQuery: String,
        in project: WritingProject,
        offset: Int = 0,
        limit: Int = 50,
        index: ProjectSourceIndex? = nil
    ) async throws -> ProjectSearchPage {
        try Task.checkCancellation()
        let parsed = SearchQueryParser.parse(rawQuery)
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty,
              query.utf16.count <= 500,
              !parsed.isEmpty,
              offset >= 0,
              limit > 0,
              let origin = project.documents.first(where: { !project.trashedDocumentIDs.contains($0.id) })?.id
        else {
            return ProjectSearchPage(
                query: parsed,
                results: [],
                offset: max(0, offset),
                limit: max(0, limit),
                totalCount: 0,
                hasMore: false,
                usedIndex: false,
                usedLemmatization: false
            )
        }

        let options = SourceSearchOptions(
            scope: .project,
            purpose: .inspection,
            offset: offset,
            limit: limit,
            enableLemmatization: true,
            enableRanking: true
        )
        let session: SourceSearch.RankedSearchSession = if let index {
            try await index.rankedSearchSession(
                query: query,
                in: project,
                origin: origin,
                cursor: 0,
                options: options
            )
        } else {
            try SourceSearch.buildRankedSession(
                query: query,
                in: project,
                origin: origin,
                cursor: 0,
                options: options,
                preparation: nil
            )
        }

        let total = session.uniqueDocumentReferences.count
        let start = min(offset, total)
        let end = start + min(limit, total - start)
        let sliceHits = SourceSearch.materializeUniqueDocumentSlice(
            from: session,
            in: project,
            origin: origin,
            cursor: 0,
            options: options,
            offset: offset,
            limit: limit
        )
        let results = sliceHits.map { hit in
            ProjectSearchResult(
                projectID: hit.projectID,
                documentID: hit.documentID,
                title: hit.title,
                snippet: hit.snippet,
                query: query,
                score: hit.score,
                highlightRanges: hit.highlightRanges
            )
        }
        return ProjectSearchPage(
            query: parsed,
            results: results,
            offset: offset,
            limit: limit,
            totalCount: total,
            hasMore: end < total,
            usedIndex: session.usedIndex,
            usedLemmatization: session.usedLemmatization,
            materializedResultCount: results.count
        )
    }

    public static func results(query rawQuery: String, in project: WritingProject,
                               index: ProjectSourceIndex) async -> [ProjectSearchResult] {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, !Task.isCancelled else { return [] }
        let preparation = try? await index.prepare(terms: [query], in: project)
        guard !Task.isCancelled else { return [] }
        return results(query: query, in: project, candidates: preparation?.candidates[query])
    }

    public static func results(
        query rawQuery: String,
        in project: WritingProject
    ) -> [ProjectSearchResult] {
        results(query: rawQuery, in: project, candidates: nil)
    }

    private static func results(query rawQuery: String, in project: WritingProject,
                                candidates: Set<WritingDocumentID>?) -> [ProjectSearchResult] {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }

        let documents = project.documents
        return documents.compactMap { document in
            guard !project.trashedDocumentIDs.contains(document.id),
                  document.title.range(of: query, options: .caseInsensitive) != nil
                  || (candidates?.contains(document.id) != false && document.body.range(
                      of: query,
                      options: .caseInsensitive
                  ) != nil)
            else { return nil }

            return ProjectSearchResult(
                projectID: project.id,
                documentID: document.id,
                title: document.title,
                snippet: SourceAnchor.searchSnippet(document.body, query: query),
                query: query
            )
        }
    }
}
