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

    public var id: WritingDocumentID { documentID }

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

    public var nextOffset: Int? {
        hasMore ? offset + results.count : nil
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
            offset: 0,
            limit: Int.max,
            enableLemmatization: true,
            enableRanking: true
        )
        let page: SourceSearchPage
        if let index {
            page = try await SourceSearch.search(
                query: query,
                in: project,
                origin: origin,
                cursor: 0,
                options: options,
                index: index
            )
        } else {
            page = try SourceSearch.search(
                query: query,
                in: project,
                origin: origin,
                cursor: 0,
                options: options
            )
        }

        // Collapse occurrence hits to unique documents while preserving BM25 ranking order.
        var seen: Set<WritingDocumentID> = []
        var documents: [ProjectSearchResult] = []
        for hit in page.hits where seen.insert(hit.documentID).inserted {
            documents.append(ProjectSearchResult(
                projectID: hit.projectID,
                documentID: hit.documentID,
                title: hit.title,
                snippet: hit.snippet,
                query: query,
                score: hit.score,
                highlightRanges: hit.highlightRanges
            ))
        }

        let total = documents.count
        let start = min(offset, total)
        let end = min(start + limit, total)
        let slice = Array(documents[start..<end])
        return ProjectSearchPage(
            query: parsed,
            results: slice,
            offset: offset,
            limit: limit,
            totalCount: total,
            hasMore: end < total,
            usedIndex: page.usedIndex,
            usedLemmatization: page.usedLemmatization
        )
    }

    public static func results(query rawQuery: String, in project: WritingProject, index: ProjectSourceIndex) async -> [ProjectSearchResult] {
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
                    || (candidates?.contains(document.id) != false && document.body.range(of: query, options: .caseInsensitive) != nil)
            else { return nil }

            return ProjectSearchResult(
                projectID: project.id,
                documentID: document.id,
                title: document.title,
                snippet: SourceAnchor.searchSnippet(document.body, query: query),
                query: query)
        }
    }
}
