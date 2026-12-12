import Foundation
import PurloryFoundation
import PurloryDocumentEngine
import PurloryInference

public enum SourceSearchScope: String, CaseIterable, Sendable { case here, chapter, project }
public enum SourceSearchPurpose: Sendable { case inspection, beforeCursor }

public struct SourceSearchOptions: Equatable, Sendable {
    public var scope: SourceSearchScope
    public var purpose: SourceSearchPurpose
    public var offset: Int
    public var limit: Int
    public var enableLemmatization: Bool
    public var enableRanking: Bool

    public init(
        scope: SourceSearchScope = .project,
        purpose: SourceSearchPurpose = .inspection,
        offset: Int = 0,
        limit: Int = 50,
        enableLemmatization: Bool = true,
        enableRanking: Bool = true
    ) {
        self.scope = scope
        self.purpose = purpose
        self.offset = offset
        self.limit = limit
        self.enableLemmatization = enableLemmatization
        self.enableRanking = enableRanking
    }
}

public struct SourceSearchPage: Equatable, Sendable {
    public let query: ParsedSearchQuery
    public let hits: [SourceSearchHit]
    public let offset: Int
    public let limit: Int
    public let totalCount: Int
    public let hasMore: Bool
    public let usedIndex: Bool
    public let usedLemmatization: Bool

    public var nextOffset: Int? {
        hasMore ? offset + hits.count : nil
    }

    public init(
        query: ParsedSearchQuery,
        hits: [SourceSearchHit],
        offset: Int,
        limit: Int,
        totalCount: Int,
        hasMore: Bool,
        usedIndex: Bool,
        usedLemmatization: Bool
    ) {
        self.query = query
        self.hits = hits
        self.offset = offset
        self.limit = limit
        self.totalCount = totalCount
        self.hasMore = hasMore
        self.usedIndex = usedIndex
        self.usedLemmatization = usedLemmatization
    }
}

public struct SourceSearchHit: Identifiable, Equatable, Sendable {
    public enum Reason: Sendable, Equatable {
        case literal
        case lemma
        case title
        case confirmedName
    }

    public let projectID: WritingProjectID
    public let documentID: WritingDocumentID
    public let title: String
    public let evidence: EvidenceAnchor
    public let revision: String
    public let matchedText: String
    public let matchedRange: NSRange
    public let reason: Reason
    public let score: Double
    public let sceneHeading: String?
    public let snippet: String
    public let highlightRanges: [NSRange]

    public var id: String {
        "\(projectID.rawValue)|\(documentID.rawValue)|\(matchedRange.location)|\(revision)"
    }

    package init(
        projectID: WritingProjectID,
        documentID: WritingDocumentID,
        title: String,
        evidence: EvidenceAnchor,
        revision: String,
        matchedText: String,
        matchedRange: NSRange,
        reason: Reason,
        score: Double = 0,
        sceneHeading: String? = nil,
        snippet: String? = nil,
        highlightRanges: [NSRange] = []
    ) {
        self.projectID = projectID
        self.documentID = documentID
        self.title = title
        self.evidence = evidence
        self.revision = revision
        self.matchedText = matchedText
        self.matchedRange = matchedRange
        self.reason = reason
        self.score = score
        self.sceneHeading = sceneHeading
        self.snippet = snippet ?? evidence.quote
        self.highlightRanges = highlightRanges
    }

    /// Core identity and original-evidence equality preserves compatibility with AskEvidencePacket
    /// and literal-vs-indexed oracle comparisons.
    public static func == (lhs: SourceSearchHit, rhs: SourceSearchHit) -> Bool {
        lhs.projectID == rhs.projectID
            && lhs.documentID == rhs.documentID
            && lhs.title == rhs.title
            && lhs.evidence == rhs.evidence
            && lhs.revision == rhs.revision
            && lhs.matchedText == rhs.matchedText
            && lhs.matchedRange == rhs.matchedRange
            && lhs.reason == rhs.reason
    }
}

/// Explicit model-free retrieval over immutable originals; never called during prediction.
public enum SourceSearch {
    // MARK: - Legacy Literal + Confirmed-Name API (Oracle Compatible)

    public static func results(
        query raw: String, in project: WritingProject, origin: WritingDocumentID,
        cursor: Int, scope: SourceSearchScope, purpose: SourceSearchPurpose = .inspection,
        limit: Int = 100
    ) throws -> [SourceSearchHit] {
        try results(query: raw, in: project, origin: origin, cursor: cursor, scope: scope,
            purpose: purpose, limit: limit, preparation: nil)
    }

    /// An explicit search may prepare the local index. Failure leaves the complete
    /// literal path available; cancellation still retires the request immediately.
    public static func results(
        query raw: String, in project: WritingProject, origin: WritingDocumentID,
        cursor: Int, scope: SourceSearchScope, purpose: SourceSearchPurpose = .inspection,
        limit: Int = 100, index: ProjectSourceIndex
    ) async throws -> [SourceSearchHit] {
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, query.utf16.count <= 500, limit > 0 else { return [] }
        let preparation: SourceIndexPreparation?
        do { preparation = try await index.prepare(terms: [query] + aliases(for: query, in: project), in: project) }
        catch is CancellationError { throw CancellationError() }
        catch { preparation = nil }
        try Task.checkCancellation()
        return try results(query: query, in: project, origin: origin, cursor: cursor, scope: scope,
            purpose: purpose, limit: limit, preparation: preparation)
    }

    private static func results(
        query raw: String, in project: WritingProject, origin: WritingDocumentID,
        cursor: Int, scope: SourceSearchScope, purpose: SourceSearchPurpose,
        limit: Int, preparation: SourceIndexPreparation?
    ) throws -> [SourceSearchHit] {
        try Task.checkCancellation()
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, query.utf16.count <= 500, limit > 0,
              let originIndex = project.documents.firstIndex(where: { $0.id == origin }),
              !project.trashedDocumentIDs.contains(origin) else { return [] }
        let terms = [query] + aliases(for: query, in: project)
        var results: [SourceSearchHit] = [], seen: Set<String> = []
        var outlines = preparation?.outlines ?? [:], revisions = preparation?.revisions ?? [:]
        if purpose == .beforeCursor { outlines[origin] = nil }
        // Literal originals outrank sorted alias expansions, then stored document/offset order.
        for (termIndex, term) in terms.enumerated() {
            for (documentIndex, document) in project.documents.enumerated() {
                try Task.checkCancellation()
                guard !project.trashedDocumentIDs.contains(document.id),
                      scope == .project || document.id == origin,
                      purpose != .beforeCursor || documentIndex <= originIndex,
                      preparation?.candidates[term]?.contains(document.id) != false else { continue }
                let body = purpose == .beforeCursor && document.id == origin
                    ? prefix(document.body, upTo: cursor) : document.body
                let ns = body as NSString
                let outline = outlines[document.id] ?? DocumentOutline.parse(body)
                outlines[document.id] = outline
                let ranges = scopedRanges(in: ns, outline: outline, cursor: cursor, scope: scope)
                for region in ranges {
                    var start = region.lowerBound
                    while start < region.upperBound {
                        try Task.checkCancellation()
                        let match = ns.range(of: term, options: .caseInsensitive,
                            range: NSRange(location: start, length: region.upperBound - start))
                        guard match.location != NSNotFound else { break }
                        start = NSMaxRange(match)
                        let identity = "\(document.id.rawValue)|\(match.location)"
                        guard seen.insert(identity).inserted else { continue }
                        let context = evidenceContextRange(in: ns, region: region, match: match)
                        let scene = sceneContaining(match.location, in: outline)
                        let revision = revisions[document.id] ?? DocumentOutline.stableHash(document.body)
                        revisions[document.id] = revision
                        let (snippet, highlights) = buildHighlightedSnippet(in: ns, region: region, match: match)
                        results.append(SourceSearchHit(
                            projectID: project.id,
                            documentID: document.id,
                            title: document.title,
                            evidence: EvidenceAnchor(
                                documentID: document.id,
                                sceneHash: scene?.contentHash,
                                quote: ns.substring(with: context),
                                utf16Hint: context.location
                            ),
                            revision: revision,
                            matchedText: ns.substring(with: match),
                            matchedRange: match,
                            reason: termIndex == 0 ? .literal : .confirmedName,
                            score: termIndex == 0 ? 20.0 : 5.0,
                            sceneHeading: sceneHeadingLabel(for: scene),
                            snippet: snippet,
                            highlightRanges: highlights
                        ))
                        if results.count == limit { return results }
                    }
                }
            }
        }
        return results
    }

    // MARK: - Phase 2 Overhauled Search (Dual FTS5 + Kiwi Lemmatization + BM25 + Query Syntax + Pagination)

    public static func search(
        query raw: String,
        in project: WritingProject,
        origin: WritingDocumentID,
        cursor: Int,
        options: SourceSearchOptions = SourceSearchOptions()
    ) throws -> SourceSearchPage {
        try executeSearch(query: raw, in: project, origin: origin, cursor: cursor, options: options, preparation: nil)
    }

    public static func search(
        query raw: String,
        in project: WritingProject,
        origin: WritingDocumentID,
        cursor: Int,
        options: SourceSearchOptions = SourceSearchOptions(),
        index: ProjectSourceIndex
    ) async throws -> SourceSearchPage {
        try Task.checkCancellation()
        let parsed = SearchQueryParser.parse(raw)
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf16.count <= 500, !parsed.isEmpty, options.limit > 0, options.offset >= 0 else {
            return SourceSearchPage(
                query: parsed,
                hits: [],
                offset: max(0, options.offset),
                limit: max(0, options.limit),
                totalCount: 0,
                hasMore: false,
                usedIndex: false,
                usedLemmatization: false
            )
        }

        let aliasList: [String]
        if parsed.positiveTerms.count == 1, !parsed.positiveTerms[0].isPhrase, parsed.filters.isEmpty {
            aliasList = aliases(for: parsed.positiveTerms[0].text, in: project)
        } else {
            aliasList = []
        }

        let preparation: DualSearchPreparation?
        do {
            preparation = try await index.prepareSearch(
                query: parsed,
                aliases: aliasList,
                enableLemmatization: options.enableLemmatization,
                in: project
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            preparation = nil
        }

        try Task.checkCancellation()
        return try executeSearch(
            query: raw,
            in: project,
            origin: origin,
            cursor: cursor,
            options: options,
            preparation: preparation
        )
    }

    private struct RankedCandidateHit {
        let hit: SourceSearchHit
        let documentIndex: Int
        let reasonPriority: Int
    }

    private static func executeSearch(
        query raw: String,
        in project: WritingProject,
        origin: WritingDocumentID,
        cursor: Int,
        options: SourceSearchOptions,
        preparation: DualSearchPreparation?
    ) throws -> SourceSearchPage {
        try Task.checkCancellation()
        let parsed = SearchQueryParser.parse(raw)
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.utf16.count <= 500,
              !parsed.isEmpty,
              options.limit > 0,
              options.offset >= 0,
              let originIndex = project.documents.firstIndex(where: { $0.id == origin }),
              !project.trashedDocumentIDs.contains(origin)
        else {
            return SourceSearchPage(
                query: parsed,
                hits: [],
                offset: max(0, options.offset),
                limit: max(0, options.limit),
                totalCount: 0,
                hasMore: false,
                usedIndex: preparation != nil,
                usedLemmatization: preparation?.usedLemmatization ?? false
            )
        }

        let aliasList: [String]
        if parsed.positiveTerms.count == 1, !parsed.positiveTerms[0].isPhrase, parsed.filters.isEmpty {
            aliasList = aliases(for: parsed.positiveTerms[0].text, in: project)
        } else {
            aliasList = []
        }

        let usedIndex = preparation != nil
        let usedLemmatization = preparation?.usedLemmatization ?? false

        // Per-term Dual FTS5 intersection: each trigram-safe positive term evaluates
        // `(exactDocs(t) ∪ lemmaDocs(t) ∪ fallback)` and intersects across terms, so mixed
        // lemma + substring/phrase multi-term queries never falsely prune valid documents.
        let ftsCandidateIDs: Set<WritingDocumentID>? = {
            guard let preparation,
                  !parsed.positiveTerms.isEmpty,
                  aliasList.isEmpty,
                  !preparation.ranked.indexedDocuments.isEmpty else { return nil }
            return preparation.ranked.candidateDocuments
        }()

        var outlines = preparation?.outlines ?? [:]
        var revisions = preparation?.revisions ?? [:]
        if options.purpose == .beforeCursor { outlines[origin] = nil }

        let tagFilters = parsed.filters.filter { $0.field == .tag }
        let titleFilters = parsed.filters.filter { $0.field == .title }
        let kindFilters = parsed.filters.filter { $0.field == .kind }
        let sceneFilters = parsed.filters.filter { $0.field == .scene }

        var allHits: [RankedCandidateHit] = []

        for (documentIndex, document) in project.documents.enumerated() {
            try Task.checkCancellation()
            guard !project.trashedDocumentIDs.contains(document.id),
                  options.scope == .project || document.id == origin,
                  options.purpose != .beforeCursor || documentIndex <= originIndex else { continue }

            if let ftsCandidateIDs, !ftsCandidateIDs.contains(document.id) { continue }

            let body = options.purpose == .beforeCursor && document.id == origin
                ? prefix(document.body, upTo: cursor) : document.body
            let ns = body as NSString
            let outline = outlines[document.id] ?? DocumentOutline.parse(body)
            outlines[document.id] = outline
            let revision = revisions[document.id] ?? DocumentOutline.stableHash(document.body)
            revisions[document.id] = revision

            let metadata: (notes: String, tags: Set<String>)
            if let notes = preparation?.notesByDocument[document.id],
               let tags = preparation?.tagsByDocument[document.id] {
                metadata = (notes, tags)
            } else {
                metadata = ProjectSourceIndex.extractMetadata(
                    for: document,
                    writerBytes: project.userData[WriterDocumentData.key(for: document.id)]
                )
            }

            // Document-level filters: tag:, title:, kind:
            guard matchesTagFilters(tagFilters, tags: metadata.tags),
                  matchesTitleFilters(titleFilters, title: document.title),
                  matchesKindFilters(kindFilters, kind: document.kind) else { continue }

            // Scoped + scene: filtered UTF-16 regions
            var regions = scopedRanges(in: ns, outline: outline, cursor: cursor, scope: options.scope)
            if !sceneFilters.isEmpty {
                regions = applySceneFilters(sceneFilters, to: regions, outline: outline)
            }
            guard !regions.isEmpty || (options.scope == .project && sceneFilters.isEmpty && body.isEmpty) else { continue }

            let bodyTokens = preparation?.bodyTokens[document.id] ?? []
            let titleTokens = preparation?.titleTokens[document.id] ?? []
            let notesTokens = preparation?.notesTokens[document.id] ?? []

            // Negation check (-term, -"phrase") against scoped content (including Kiwi lemmas on title, body, and notes)
            if matchesAnyNegation(
                parsed.negatedTerms,
                title: document.title,
                notes: (options.scope == .project && sceneFilters.isEmpty) ? metadata.notes : "",
                ns: ns,
                regions: regions,
                bodyTokens: bodyTokens,
                titleTokens: titleTokens,
                notesTokens: notesTokens,
                negatedQueryLemmas: preparation?.negatedQueryLemmas ?? [:],
                includeTitleAndNotes: options.scope == .project && sceneFilters.isEmpty
            ) {
                continue
            }

            // Compute SQLite FTS5 BM25 document score (negated because SQLite bm25() returns negative values)
            let exactBM25Mag = preparation?.ranked.exactBM25[document.id].map { max(0.0, -$0) } ?? 0.0
            let lemmaBM25Mag = preparation?.ranked.lemmaBM25[document.id].map { max(0.0, -$0) } ?? 0.0
            let ftsBM25Score = max(exactBM25Mag, lemmaBM25Mag * 0.9)

            // Filter-only query (no positive terms): emit an anchored hit per matching region/document
            if parsed.positiveTerms.isEmpty {
                let region = regions.first ?? (0..<0)
                let anchorRange = openingAnchorRange(in: ns, region: region)
                let hasBodyAnchor = anchorRange.length > 0
                let context = hasBodyAnchor ? evidenceContextRange(in: ns, region: region, match: anchorRange) : NSRange(location: 0, length: 0)
                let scene = hasBodyAnchor ? sceneContaining(anchorRange.location, in: outline) : nil
                let quote = hasBodyAnchor ? ns.substring(with: context) : document.title
                let matchedText = hasBodyAnchor ? ns.substring(with: anchorRange) : document.title
                let snippet = hasBodyAnchor ? buildHighlightedSnippet(in: ns, region: region, match: anchorRange).0 : document.title
                let hit = SourceSearchHit(
                    projectID: project.id,
                    documentID: document.id,
                    title: document.title,
                    evidence: EvidenceAnchor(
                        documentID: document.id,
                        sceneHash: scene?.contentHash,
                        quote: quote,
                        utf16Hint: hasBodyAnchor ? context.location : 0
                    ),
                    revision: revision,
                    matchedText: matchedText,
                    matchedRange: hasBodyAnchor ? anchorRange : NSRange(location: 0, length: 0),
                    reason: .title,
                    score: 10.0,
                    sceneHeading: sceneHeadingLabel(for: scene),
                    snippet: snippet,
                    highlightRanges: []
                )
                allHits.append(RankedCandidateHit(hit: hit, documentIndex: documentIndex, reasonPriority: 4))
                continue
            }

            // Collect hits for every positive term, verifying AND semantics across all positive terms.
            let allowTitleAndNotes = options.scope == .project && sceneFilters.isEmpty
            var titleMatchedAllTerms = allowTitleAndNotes
            var notesMatchedAllTerms = allowTitleAndNotes && !metadata.notes.isEmpty
            var perDocOccurrences: [OccurrenceCandidate] = []
            var allPositiveTermsSatisfied = true

            for term in parsed.positiveTerms {
                try Task.checkCancellation()
                let queryLemmas = (usedLemmatization && !term.isPhrase)
                    ? (preparation?.positiveQueryLemmas[term.text] ?? [])
                    : []

                let titleHit = allowTitleAndNotes && matchesTextOrLemmas(
                    term: term,
                    text: document.title,
                    tokens: titleTokens,
                    queryLemmas: queryLemmas
                )
                if !titleHit { titleMatchedAllTerms = false }

                let notesHit = allowTitleAndNotes && !metadata.notes.isEmpty && matchesTextOrLemmas(
                    term: term,
                    text: metadata.notes,
                    tokens: notesTokens,
                    queryLemmas: queryLemmas
                )
                if !notesHit { notesMatchedAllTerms = false }

                var termOccurrences: [OccurrenceCandidate] = []

                // 1. Exact / Literal occurrences in scoped body regions
                for region in regions {
                    var start = region.lowerBound
                    while start < region.upperBound {
                        try Task.checkCancellation()
                        let match = ns.range(
                            of: term.text,
                            options: .caseInsensitive,
                            range: NSRange(location: start, length: region.upperBound - start)
                        )
                        guard match.location != NSNotFound else { break }
                        start = NSMaxRange(match)
                        termOccurrences.append(OccurrenceCandidate(
                            range: match,
                            region: region,
                            reason: .literal,
                            isPhrase: term.isPhrase
                        ))
                    }
                }

                // 2. Kiwi-lemmatized occurrences in scoped body regions (for unquoted terms)
                if !queryLemmas.isEmpty, !bodyTokens.isEmpty {
                    let targetLemmas = Set(queryLemmas)
                    for token in bodyTokens {
                        guard targetLemmas.contains(token.lemma) else { continue }
                        let range = token.range.nsRange
                        guard range.length > 0, NSMaxRange(range) <= ns.length else { continue }
                        guard let region = regions.first(where: {
                            range.location >= $0.lowerBound && NSMaxRange(range) <= $0.upperBound
                        }) else { continue }
                        termOccurrences.append(OccurrenceCandidate(
                            range: range,
                            region: region,
                            reason: .lemma,
                            isPhrase: false
                        ))
                    }
                }

                // 3. Unambiguous confirmed character alias occurrences
                if !aliasList.isEmpty {
                    for alias in aliasList {
                        for region in regions {
                            var start = region.lowerBound
                            while start < region.upperBound {
                                try Task.checkCancellation()
                                let match = ns.range(
                                    of: alias,
                                    options: .caseInsensitive,
                                    range: NSRange(location: start, length: region.upperBound - start)
                                )
                                guard match.location != NSNotFound else { break }
                                start = NSMaxRange(match)
                                termOccurrences.append(OccurrenceCandidate(
                                    range: match,
                                    region: region,
                                    reason: .confirmedName,
                                    isPhrase: false
                                ))
                            }
                        }
                    }
                }

                let termSatisfied = !termOccurrences.isEmpty || titleHit || notesHit
                if !termSatisfied {
                    allPositiveTermsSatisfied = false
                    break
                }
                perDocOccurrences.append(contentsOf: termOccurrences)
            }

            guard allPositiveTermsSatisfied else { continue }

            // Deduplicate overlapping occurrences within the same document, keeping highest-priority reason
            let deduped = deduplicateOccurrences(perDocOccurrences)

            if deduped.isEmpty {
                // Title-only or notes-only match: anchor safely into document opening when body is non-empty,
                // or fall back to a zero-length anchor with title/notes evidence when body is empty.
                let region = regions.first ?? (0..<0)
                let anchorRange = openingAnchorRange(in: ns, region: region)
                let hasBodyAnchor = anchorRange.length > 0
                let context = hasBodyAnchor
                    ? evidenceContextRange(in: ns, region: region, match: anchorRange)
                    : NSRange(location: 0, length: 0)
                let scene = hasBodyAnchor ? sceneContaining(anchorRange.location, in: outline) : nil
                let isTitleHit = titleMatchedAllTerms
                let tierScore = isTitleHit ? 100.0 : (notesMatchedAllTerms ? 2.0 : 5.0)
                let bodyPreview = hasBodyAnchor ? ns.substring(with: context) : ""
                let (snippet, highlights) = isTitleHit
                    ? buildTitleSnippet(
                        title: document.title,
                        terms: parsed.positiveTerms,
                        titleTokens: titleTokens,
                        positiveQueryLemmas: preparation?.positiveQueryLemmas ?? [:],
                        bodyPreview: bodyPreview
                    )
                    : buildNotesSnippet(
                        notes: metadata.notes,
                        terms: parsed.positiveTerms,
                        notesTokens: notesTokens,
                        positiveQueryLemmas: preparation?.positiveQueryLemmas ?? [:]
                    )
                let quote = hasBodyAnchor ? bodyPreview : (snippet.isEmpty ? document.title : snippet)
                let matchedText = hasBodyAnchor ? ns.substring(with: anchorRange) : document.title
                let hit = SourceSearchHit(
                    projectID: project.id,
                    documentID: document.id,
                    title: document.title,
                    evidence: EvidenceAnchor(
                        documentID: document.id,
                        sceneHash: scene?.contentHash,
                        quote: quote,
                        utf16Hint: hasBodyAnchor ? context.location : 0
                    ),
                    revision: revision,
                    matchedText: matchedText,
                    matchedRange: hasBodyAnchor ? anchorRange : NSRange(location: 0, length: 0),
                    reason: .title,
                    score: tierScore + ftsBM25Score,
                    sceneHeading: sceneHeadingLabel(for: scene),
                    snippet: snippet,
                    highlightRanges: highlights
                )
                allHits.append(RankedCandidateHit(
                    hit: hit,
                    documentIndex: documentIndex,
                    reasonPriority: isTitleHit ? 4 : 1
                ))
            } else {
                let titleBonus = titleMatchedAllTerms ? 80.0 : 0.0
                for occ in deduped {
                    let context = evidenceContextRange(in: ns, region: occ.region, match: occ.range)
                    let scene = sceneContaining(occ.range.location, in: outline)
                    let onHeading = isOnHeadingLine(at: occ.range.location, in: ns)
                    let headingBonus: Double = onHeading ? 50.0 : (sceneHeadingMatches(scene, terms: parsed.positiveTerms) ? 20.0 : 0.0)
                    let matchTier: Double
                    let priority: Int
                    switch occ.reason {
                    case .title:
                        matchTier = 100.0
                        priority = 4
                    case .literal:
                        matchTier = occ.isPhrase ? 30.0 : 20.0
                        priority = 3
                    case .lemma:
                        matchTier = 10.0
                        priority = 2
                    case .confirmedName:
                        matchTier = 5.0
                        priority = 1
                    }
                    let totalScore = titleBonus + headingBonus + matchTier + ftsBM25Score
                    let (snippet, highlights) = buildHighlightedSnippet(in: ns, region: occ.region, match: occ.range)
                    let hit = SourceSearchHit(
                        projectID: project.id,
                        documentID: document.id,
                        title: document.title,
                        evidence: EvidenceAnchor(
                            documentID: document.id,
                            sceneHash: scene?.contentHash,
                            quote: ns.substring(with: context),
                            utf16Hint: context.location
                        ),
                        revision: revision,
                        matchedText: ns.substring(with: occ.range),
                        matchedRange: occ.range,
                        reason: occ.reason,
                        score: totalScore,
                        sceneHeading: sceneHeadingLabel(for: scene),
                        snippet: snippet,
                        highlightRanges: highlights
                    )
                    allHits.append(RankedCandidateHit(
                        hit: hit,
                        documentIndex: documentIndex,
                        reasonPriority: titleMatchedAllTerms ? max(priority, 4) : priority
                    ))
                }
            }
        }

        if options.enableRanking {
            allHits.sort { lhs, rhs in
                let scoreDiff = lhs.hit.score - rhs.hit.score
                if abs(scoreDiff) > 1e-9 { return lhs.hit.score > rhs.hit.score }
                if lhs.reasonPriority != rhs.reasonPriority { return lhs.reasonPriority > rhs.reasonPriority }
                if lhs.documentIndex != rhs.documentIndex { return lhs.documentIndex < rhs.documentIndex }
                if lhs.hit.matchedRange.location != rhs.hit.matchedRange.location {
                    return lhs.hit.matchedRange.location < rhs.hit.matchedRange.location
                }
                return lhs.hit.id < rhs.hit.id
            }
        }

        let totalCount = allHits.count
        let startIndex = min(options.offset, totalCount)
        let endIndex = min(startIndex + options.limit, totalCount)
        let pageHits = allHits[startIndex..<endIndex].map(\.hit)
        let hasMore = endIndex < totalCount

        return SourceSearchPage(
            query: parsed,
            hits: pageHits,
            offset: options.offset,
            limit: options.limit,
            totalCount: totalCount,
            hasMore: hasMore,
            usedIndex: usedIndex,
            usedLemmatization: usedLemmatization
        )
    }

    // MARK: - Helpers

    private struct OccurrenceCandidate {
        let range: NSRange
        let region: Range<Int>
        let reason: SourceSearchHit.Reason
        let isPhrase: Bool

        var priority: Int {
            switch reason {
            case .title: 4
            case .literal: isPhrase ? 4 : 3
            case .lemma: 2
            case .confirmedName: 1
            }
        }
    }

    private static func deduplicateOccurrences(_ candidates: [OccurrenceCandidate]) -> [OccurrenceCandidate] {
        // Sort stronger reasons first, then by ascending location so exact hits win over overlapping lemma hits.
        let ordered = candidates.sorted { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
            if lhs.range.location != rhs.range.location { return lhs.range.location < rhs.range.location }
            return lhs.range.length > rhs.range.length
        }
        var accepted: [OccurrenceCandidate] = []
        for candidate in ordered {
            let overlaps = accepted.contains { existing in
                existing.range.location == candidate.range.location
                    || NSIntersectionRange(existing.range, candidate.range).length > 0
            }
            if !overlaps {
                accepted.append(candidate)
            }
        }
        return accepted.sorted { $0.range.location < $1.range.location }
    }

    private static func scopedRanges(
        in ns: NSString,
        outline: DocumentOutline,
        cursor: Int,
        scope: SourceSearchScope
    ) -> [Range<Int>] {
        let boundedCursor = min(max(0, cursor), ns.length)
        if scope == .project { return [0..<ns.length] }
        guard let index = outline.sceneIndex(at: boundedCursor) else { return [] }
        let scene = outline.scenes[index]
        if scope == .here { return [scene.utf16Range] }
        let group = HierarchicalMemory.chapterGroups(in: outline).first { $0.scenes.contains(scene) }
        if let first = group?.scenes.first, let last = group?.scenes.last {
            return [first.utf16Range.lowerBound..<last.utf16Range.upperBound]
        }
        return []
    }

    private static func applySceneFilters(
        _ filters: [ParsedSearchQuery.Filter],
        to baseRegions: [Range<Int>],
        outline: DocumentOutline
    ) -> [Range<Int>] {
        let positive = filters.filter { !$0.isNegated }
        let negated = filters.filter { $0.isNegated }
        var matchedRanges: [Range<Int>] = []
        for scene in outline.scenes {
            let headingJoined = scene.headingPath.joined(separator: " ")
            let matchesPos = positive.allSatisfy { filter in
                headingJoined.range(of: filter.value, options: .caseInsensitive) != nil
            }
            let matchesNeg = negated.contains { filter in
                headingJoined.range(of: filter.value, options: .caseInsensitive) != nil
            }
            guard matchesPos && !matchesNeg else { continue }
            for base in baseRegions {
                let lower = max(base.lowerBound, scene.utf16Range.lowerBound)
                let upper = min(base.upperBound, scene.utf16Range.upperBound)
                if lower < upper {
                    matchedRanges.append(lower..<upper)
                }
            }
        }
        return matchedRanges
    }

    private static func matchesTagFilters(_ filters: [ParsedSearchQuery.Filter], tags: Set<String>) -> Bool {
        for filter in filters {
            let needle = filter.value.lowercased()
            let hit = tags.contains { $0 == needle || $0.localizedCaseInsensitiveContains(needle) }
            if filter.isNegated ? hit : !hit { return false }
        }
        return true
    }

    private static func matchesTitleFilters(_ filters: [ParsedSearchQuery.Filter], title: String) -> Bool {
        for filter in filters {
            let hit = title.range(of: filter.value, options: .caseInsensitive) != nil
            if filter.isNegated ? hit : !hit { return false }
        }
        return true
    }

    private static func matchesKindFilters(_ filters: [ParsedSearchQuery.Filter], kind: WritingDocument.Kind) -> Bool {
        let labels: [String]
        switch kind {
        case .manuscript: labels = ["manuscript", "원고"]
        case .note: labels = ["note", "메모"]
        case .reference: labels = ["reference", "참고"]
        }
        for filter in filters {
            let needle = filter.value.lowercased()
            let hit = labels.contains { $0 == needle || $0.localizedCaseInsensitiveContains(needle) }
            if filter.isNegated ? hit : !hit { return false }
        }
        return true
    }

    private static func matchesTextOrLemmas(
        term: ParsedSearchQuery.Term,
        text: String,
        tokens: [KoreanLemmaToken],
        queryLemmas: [String]
    ) -> Bool {
        if text.range(of: term.text, options: .caseInsensitive) != nil { return true }
        guard !term.isPhrase, !queryLemmas.isEmpty, !tokens.isEmpty else { return false }
        let present = Set(tokens.map(\.lemma))
        return queryLemmas.allSatisfy { present.contains($0) }
    }

    private static func matchesAnyNegation(
        _ negatedTerms: [ParsedSearchQuery.Term],
        title: String,
        notes: String,
        ns: NSString,
        regions: [Range<Int>],
        bodyTokens: [KoreanLemmaToken],
        titleTokens: [KoreanLemmaToken],
        notesTokens: [KoreanLemmaToken],
        negatedQueryLemmas: [String: [String]],
        includeTitleAndNotes: Bool
    ) -> Bool {
        for neg in negatedTerms {
            let lemmas = neg.isPhrase ? [] : (negatedQueryLemmas[neg.text] ?? [])
            if includeTitleAndNotes {
                if matchesTextOrLemmas(term: neg, text: title, tokens: titleTokens, queryLemmas: lemmas) {
                    return true
                }
                if !notes.isEmpty, matchesTextOrLemmas(term: neg, text: notes, tokens: notesTokens, queryLemmas: lemmas) {
                    return true
                }
            }
            for region in regions {
                let found = ns.range(
                    of: neg.text,
                    options: .caseInsensitive,
                    range: NSRange(location: region.lowerBound, length: region.upperBound - region.lowerBound)
                )
                if found.location != NSNotFound { return true }
            }
            if !lemmas.isEmpty, !bodyTokens.isEmpty {
                let target = Set(lemmas)
                for token in bodyTokens where target.contains(token.lemma) {
                    let r = token.range.nsRange
                    if regions.contains(where: { r.location >= $0.lowerBound && NSMaxRange(r) <= $0.upperBound }) {
                        return true
                    }
                }
            }
        }
        return false
    }

    private static func sceneContaining(_ location: Int, in outline: DocumentOutline) -> DocumentOutline.Scene? {
        outline.sceneIndex(at: location).flatMap {
            outline.scenes[$0].utf16Range.contains(location) ? outline.scenes[$0] : nil
        }
    }

    private static func sceneHeadingLabel(for scene: DocumentOutline.Scene?) -> String? {
        guard let scene else { return nil }
        let parts = scene.headingPath.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " › ")
    }

    private static func sceneHeadingMatches(_ scene: DocumentOutline.Scene?, terms: [ParsedSearchQuery.Term]) -> Bool {
        guard let label = sceneHeadingLabel(for: scene) else { return false }
        return terms.contains { label.range(of: $0.text, options: .caseInsensitive) != nil }
    }

    private static func isOnHeadingLine(at utf16Location: Int, in ns: NSString) -> Bool {
        guard utf16Location >= 0, utf16Location < ns.length else { return false }
        let lineRange = ns.lineRange(for: NSRange(location: utf16Location, length: 0))
        let line = ns.substring(with: lineRange)
        return DocumentOutline.headingLine(line[...]) != nil
    }

    private static func evidenceContextRange(in ns: NSString, region: Range<Int>, match: NSRange) -> NSRange {
        let low = max(region.lowerBound, match.location - 24)
        let high = min(region.upperBound, NSMaxRange(match) + 24)
        return ns.rangeOfComposedCharacterSequences(for: NSRange(location: low, length: max(0, high - low)))
    }

    private static func openingAnchorRange(in ns: NSString, region: Range<Int>) -> NSRange {
        guard region.lowerBound < region.upperBound else { return NSRange(location: region.lowerBound, length: 0) }
        var start = region.lowerBound
        while start < region.upperBound {
            let charRange = ns.rangeOfComposedCharacterSequence(at: start)
            let piece = ns.substring(with: charRange)
            if !piece.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { break }
            start = NSMaxRange(charRange)
        }
        guard start < region.upperBound else {
            return ns.rangeOfComposedCharacterSequence(at: region.lowerBound)
        }
        let lineRange = ns.lineRange(for: NSRange(location: start, length: 0))
        let maxEnd = min(region.upperBound, min(NSMaxRange(lineRange), start + 24))
        let raw = NSRange(location: start, length: max(1, maxEnd - start))
        var candidate = ns.rangeOfComposedCharacterSequences(for: raw)
        while candidate.length > 1 {
            let lastChar = ns.substring(with: NSRange(location: NSMaxRange(candidate) - 1, length: 1))
            if lastChar == "\n" || lastChar == "\r" {
                candidate.length -= 1
            } else {
                break
            }
        }
        return candidate
    }

    private static func buildHighlightedSnippet(
        in ns: NSString,
        region: Range<Int>,
        match: NSRange
    ) -> (String, [NSRange]) {
        let low = max(region.lowerBound, match.location - 40)
        let high = min(region.upperBound, NSMaxRange(match) + 40)
        let window = ns.rangeOfComposedCharacterSequences(for: NSRange(location: low, length: max(0, high - low)))
        let rawSlice = ns.substring(with: window)
        // Replacing "\n" with " " preserves exact UTF-16 length (both are 1 UTF-16 code unit).
        let flattened = rawSlice.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        let needsPrefix = window.location > region.lowerBound
        let needsSuffix = NSMaxRange(window) < region.upperBound
        let prefix = needsPrefix ? "…" : ""
        let suffix = needsSuffix ? "…" : ""
        let snippet = prefix + flattened + suffix
        let prefixUTF16 = prefix.utf16.count
        let relativeStart = max(0, match.location - window.location) + prefixUTF16
        let snippetLength = (snippet as NSString).length
        let clampedLength = min(match.length, max(0, snippetLength - relativeStart))
        let highlights = clampedLength > 0 ? [NSRange(location: relativeStart, length: clampedLength)] : []
        return (snippet, highlights)
    }

    private static func buildTitleSnippet(
        title: String,
        terms: [ParsedSearchQuery.Term],
        titleTokens: [KoreanLemmaToken],
        positiveQueryLemmas: [String: [String]],
        bodyPreview: String
    ) -> (String, [NSRange]) {
        let cleanPreview = bodyPreview.replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let snippet = cleanPreview.isEmpty ? title : "\(title) — \(cleanPreview)"
        let ns = snippet as NSString
        let titleLength = (title as NSString).length
        var highlights: [NSRange] = []
        for term in terms {
            let r = ns.range(of: term.text, options: .caseInsensitive, range: NSRange(location: 0, length: titleLength))
            if r.location != NSNotFound {
                highlights.append(r)
            } else if !term.isPhrase, let lemmas = positiveQueryLemmas[term.text], !lemmas.isEmpty {
                let target = Set(lemmas)
                for token in titleTokens where target.contains(token.lemma) {
                    let tr = token.range.nsRange
                    if tr.location >= 0 && NSMaxRange(tr) <= titleLength {
                        highlights.append(tr)
                    }
                }
            }
        }
        return (snippet, highlights)
    }

    private static func buildNotesSnippet(
        notes: String,
        terms: [ParsedSearchQuery.Term],
        notesTokens: [KoreanLemmaToken],
        positiveQueryLemmas: [String: [String]]
    ) -> (String, [NSRange]) {
        let clean = notes.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let bounded = String(clean.prefix(120))
        let ns = bounded as NSString
        var highlights: [NSRange] = []
        for term in terms {
            let r = ns.range(of: term.text, options: .caseInsensitive)
            if r.location != NSNotFound {
                highlights.append(r)
            } else if !term.isPhrase, let lemmas = positiveQueryLemmas[term.text], !lemmas.isEmpty {
                let target = Set(lemmas)
                for token in notesTokens where target.contains(token.lemma) {
                    let surfaceRange = ns.range(of: token.surface, options: .caseInsensitive)
                    if surfaceRange.location != NSNotFound {
                        highlights.append(surfaceRange)
                    }
                }
            }
        }
        return (bounded, highlights)
    }

    private static func prefix(_ body: String, upTo cursor: Int) -> String {
        let ns = body as NSString, end = min(max(0, cursor), ns.length)
        guard end < ns.length else { return body }
        let boundary = ns.rangeOfComposedCharacterSequence(at: end).location
        return ns.substring(to: boundary)
    }

    private static func aliases(for query: String, in project: WritingProject) -> [String] {
        func folded(_ value: String) -> String {
            value.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        }
        var names: [UUID: Set<String>] = [:]
        for document in project.documents where !project.trashedDocumentIDs.contains(document.id) {
            guard let data = try? WriterDocumentData.decode(
                project.userData[WriterDocumentData.key(for: document.id)], documentID: document.id) else { continue }
            for card in data.characters where card.autoRegistered != true {
                for raw in [card.name] + card.aliases.split(separator: ",").map(String.init) {
                    let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !name.isEmpty, name.count <= 80 { names[card.id, default: []].insert(name) }
                }
            }
        }
        let matching = names.filter { $0.value.contains { folded($0) == folded(query) } }
        guard matching.count == 1, let identified = matching.first else { return [] }
        return identified.value.filter { name in
            folded(name) != folded(query) && names.values.filter {
                $0.contains { folded($0) == folded(name) }
            }.count == 1
        }.sorted()
    }
}
