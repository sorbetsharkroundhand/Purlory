import Foundation
import PurloryDocumentEngine
import PurloryFoundation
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
    package let materializedHitCount: Int

    public var nextOffset: Int? {
        guard hasMore, !hits.isEmpty else { return nil }
        let (next, overflow) = offset.addingReportingOverflow(hits.count)
        return overflow ? nil : next
    }

    public init(
        query: ParsedSearchQuery,
        hits: [SourceSearchHit],
        offset: Int,
        limit: Int,
        totalCount: Int,
        hasMore: Bool,
        usedIndex: Bool,
        usedLemmatization: Bool,
        materializedHitCount: Int? = nil
    ) {
        self.query = query
        self.hits = hits
        self.offset = offset
        self.limit = limit
        self.totalCount = totalCount
        self.hasMore = hasMore
        self.usedIndex = usedIndex
        self.usedLemmatization = usedLemmatization
        self.materializedHitCount = materializedHitCount ?? hits.count
    }

    public static func == (lhs: SourceSearchPage, rhs: SourceSearchPage) -> Bool {
        lhs.query == rhs.query
            && lhs.hits == rhs.hits
            && lhs.offset == rhs.offset
            && lhs.limit == rhs.limit
            && lhs.totalCount == rhs.totalCount
            && lhs.hasMore == rhs.hasMore
            && lhs.usedIndex == rhs.usedIndex
            && lhs.usedLemmatization == rhs.usedLemmatization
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

    package struct RankedMatchReference: Equatable {
        package enum Kind: Equatable {
            case occurrence
            case filterOnly(anchorRange: NSRange)
            case titleOrNotes(isTitleHit: Bool, anchorRange: NSRange)
        }

        package let projectID: WritingProjectID
        package let documentID: WritingDocumentID
        package let documentIndex: Int
        package let title: String
        package let matchedRange: NSRange
        package let region: Range<Int>
        package let reason: SourceSearchHit.Reason
        package let reasonPriority: Int
        package let score: Double
        package let revision: String
        package let kind: Kind

        package var stableID: String {
            "\(projectID.rawValue)|\(documentID.rawValue)|\(matchedRange.location)|\(revision)"
        }
    }

    package struct RankedSearchSession {
        package let query: ParsedSearchQuery
        package let rankedReferences: [RankedMatchReference]
        package let uniqueDocumentReferences: [RankedMatchReference]
        package let outlinesByDocument: [WritingDocumentID: DocumentOutline]
        package let positiveQueryLemmas: [String: [String]]
        package let titleTokensByDocument: [WritingDocumentID: [KoreanLemmaToken]]
        package let notesTokensByDocument: [WritingDocumentID: [KoreanLemmaToken]]
        package let notesByDocument: [WritingDocumentID: String]
        package let usedIndex: Bool
        package let usedLemmatization: Bool
    }

    public static func search(
        query raw: String,
        in project: WritingProject,
        origin: WritingDocumentID,
        cursor: Int,
        options: SourceSearchOptions = SourceSearchOptions()
    ) throws -> SourceSearchPage {
        try Task.checkCancellation()
        guard options.offset >= 0, options.limit > 0 else {
            return SourceSearchPage(
                query: SearchQueryParser.parse(raw),
                hits: [],
                offset: max(0, options.offset),
                limit: max(0, options.limit),
                totalCount: 0,
                hasMore: false,
                usedIndex: false,
                usedLemmatization: false,
                materializedHitCount: 0
            )
        }
        let session = try buildRankedSession(
            query: raw,
            in: project,
            origin: origin,
            cursor: cursor,
            options: options,
            preparation: nil
        )
        return materializePage(
            from: session,
            in: project,
            origin: origin,
            cursor: cursor,
            options: options
        )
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
        guard options.offset >= 0, options.limit > 0 else {
            return SourceSearchPage(
                query: SearchQueryParser.parse(raw),
                hits: [],
                offset: max(0, options.offset),
                limit: max(0, options.limit),
                totalCount: 0,
                hasMore: false,
                usedIndex: false,
                usedLemmatization: false,
                materializedHitCount: 0
            )
        }
        let session = try await index.rankedSearchSession(
            query: raw,
            in: project,
            origin: origin,
            cursor: cursor,
            options: options
        )
        try Task.checkCancellation()
        return materializePage(
            from: session,
            in: project,
            origin: origin,
            cursor: cursor,
            options: options
        )
    }

    package static func emptyRankedSession(
        query: ParsedSearchQuery,
        usedIndex: Bool,
        usedLemmatization: Bool
    ) -> RankedSearchSession {
        RankedSearchSession(
            query: query,
            rankedReferences: [],
            uniqueDocumentReferences: [],
            outlinesByDocument: [:],
            positiveQueryLemmas: [:],
            titleTokensByDocument: [:],
            notesTokensByDocument: [:],
            notesByDocument: [:],
            usedIndex: usedIndex,
            usedLemmatization: usedLemmatization
        )
    }

    package static func singleTermAliases(
        for parsed: ParsedSearchQuery,
        in project: WritingProject
    ) -> [String] {
        if parsed.positiveTerms.count == 1, !parsed.positiveTerms[0].isPhrase, parsed.filters.isEmpty {
            return aliases(for: parsed.positiveTerms[0].text, in: project)
        }
        return []
    }

    package static func buildRankedSession(
        query raw: String,
        in project: WritingProject,
        origin: WritingDocumentID,
        cursor: Int,
        options: SourceSearchOptions,
        preparation: DualSearchPreparation?
    ) throws -> RankedSearchSession {
        try Task.checkCancellation()
        let parsed = SearchQueryParser.parse(raw)
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.utf16.count <= 500,
              !parsed.isEmpty,
              let originIndex = project.documents.firstIndex(where: { $0.id == origin }),
              !project.trashedDocumentIDs.contains(origin)
        else {
            return emptyRankedSession(
                query: parsed,
                usedIndex: preparation != nil,
                usedLemmatization: preparation?.usedLemmatization ?? false
            )
        }

        let aliasList = singleTermAliases(for: parsed, in: project)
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

        var allRefs: [RankedMatchReference] = []
        var titleOrNotesDocs: Set<WritingDocumentID> = []
        var titleTokensByDoc: [WritingDocumentID: [KoreanLemmaToken]] = [:]
        var notesTokensByDoc: [WritingDocumentID: [KoreanLemmaToken]] = [:]
        var notesByDoc: [WritingDocumentID: String] = [:]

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

            let metadata: (notes: String, tags: Set<String>) = if let notes = preparation?.notesByDocument[document.id],
                                                                  let tags = preparation?.tagsByDocument[document.id] {
                (notes, tags)
            } else {
                ProjectSourceIndex.extractMetadata(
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
            guard !regions.isEmpty || (options.scope == .project && sceneFilters.isEmpty && body.isEmpty)
            else { continue }

            let bodyTokens = preparation?.bodyTokens[document.id] ?? []
            let titleTokens = preparation?.titleTokens[document.id] ?? []
            let notesTokens = preparation?.notesTokens[document.id] ?? []

            // Negation check (-term, -"phrase") against scoped content (including Kiwi lemmas on title, body, and
            // notes)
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

            // Filter-only query (no positive terms): emit an anchored reference per matching document
            if parsed.positiveTerms.isEmpty {
                let region = regions.first ?? (0 ..< 0)
                let anchorRange = openingAnchorRange(in: ns, region: region)
                let hasBodyAnchor = anchorRange.length > 0
                allRefs.append(RankedMatchReference(
                    projectID: project.id,
                    documentID: document.id,
                    documentIndex: documentIndex,
                    title: document.title,
                    matchedRange: hasBodyAnchor ? anchorRange : NSRange(location: 0, length: 0),
                    region: region,
                    reason: .title,
                    reasonPriority: 4,
                    score: 10.0,
                    revision: revision,
                    kind: .filterOnly(anchorRange: anchorRange)
                ))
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
                let region = regions.first ?? (0 ..< 0)
                let anchorRange = openingAnchorRange(in: ns, region: region)
                let hasBodyAnchor = anchorRange.length > 0
                let isTitleHit = titleMatchedAllTerms
                let tierScore = isTitleHit ? 100.0 : (notesMatchedAllTerms ? 2.0 : 5.0)
                if titleOrNotesDocs.insert(document.id).inserted {
                    if !titleTokens.isEmpty { titleTokensByDoc[document.id] = titleTokens }
                    if !notesTokens.isEmpty { notesTokensByDoc[document.id] = notesTokens }
                    if !metadata.notes.isEmpty { notesByDoc[document.id] = metadata.notes }
                }
                allRefs.append(RankedMatchReference(
                    projectID: project.id,
                    documentID: document.id,
                    documentIndex: documentIndex,
                    title: document.title,
                    matchedRange: hasBodyAnchor ? anchorRange : NSRange(location: 0, length: 0),
                    region: region,
                    reason: .title,
                    reasonPriority: isTitleHit ? 4 : 1,
                    score: tierScore + ftsBM25Score,
                    revision: revision,
                    kind: .titleOrNotes(isTitleHit: isTitleHit, anchorRange: anchorRange)
                ))
            } else {
                let titleBonus = titleMatchedAllTerms ? 80.0 : 0.0
                for occ in deduped {
                    let scene = sceneContaining(occ.range.location, in: outline)
                    let onHeading = isOnHeadingLine(at: occ.range.location, in: ns)
                    let headingBonus: Double = onHeading ? 50.0 : (sceneHeadingMatches(
                        scene,
                        terms: parsed.positiveTerms
                    ) ? 20.0 : 0.0)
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
                    allRefs.append(RankedMatchReference(
                        projectID: project.id,
                        documentID: document.id,
                        documentIndex: documentIndex,
                        title: document.title,
                        matchedRange: occ.range,
                        region: occ.region,
                        reason: occ.reason,
                        reasonPriority: titleMatchedAllTerms ? max(priority, 4) : priority,
                        score: totalScore,
                        revision: revision,
                        kind: .occurrence
                    ))
                }
            }
        }

        if options.enableRanking {
            allRefs.sort { lhs, rhs in
                let scoreDiff = lhs.score - rhs.score
                if abs(scoreDiff) > 1e-9 { return lhs.score > rhs.score }
                if lhs.reasonPriority != rhs.reasonPriority { return lhs.reasonPriority > rhs.reasonPriority }
                if lhs.documentIndex != rhs.documentIndex { return lhs.documentIndex < rhs.documentIndex }
                if lhs.matchedRange.location != rhs.matchedRange.location {
                    return lhs.matchedRange.location < rhs.matchedRange.location
                }
                return lhs.stableID < rhs.stableID
            }
        }

        var seenDocs: Set<WritingDocumentID> = []
        var uniqueDocRefs: [RankedMatchReference] = []
        for ref in allRefs where seenDocs.insert(ref.documentID).inserted {
            uniqueDocRefs.append(ref)
        }

        return RankedSearchSession(
            query: parsed,
            rankedReferences: allRefs,
            uniqueDocumentReferences: uniqueDocRefs,
            outlinesByDocument: outlines,
            positiveQueryLemmas: preparation?.positiveQueryLemmas ?? [:],
            titleTokensByDocument: titleTokensByDoc,
            notesTokensByDocument: notesTokensByDoc,
            notesByDocument: notesByDoc,
            usedIndex: usedIndex,
            usedLemmatization: usedLemmatization
        )
    }

    package static func materializePage(
        from session: RankedSearchSession,
        in project: WritingProject,
        origin: WritingDocumentID,
        cursor: Int,
        options: SourceSearchOptions
    ) -> SourceSearchPage {
        let clampedOffset = max(0, options.offset)
        let clampedLimit = max(0, options.limit)
        guard options.offset >= 0, clampedLimit > 0 else {
            return SourceSearchPage(
                query: session.query,
                hits: [],
                offset: clampedOffset,
                limit: clampedLimit,
                totalCount: session.rankedReferences.count,
                hasMore: false,
                usedIndex: session.usedIndex,
                usedLemmatization: session.usedLemmatization,
                materializedHitCount: 0
            )
        }

        let totalCount = session.rankedReferences.count
        let startIndex = min(clampedOffset, totalCount)
        let endIndex = startIndex + min(clampedLimit, totalCount - startIndex)
        let pageHits = materializeHits(
            session.rankedReferences[startIndex ..< endIndex],
            from: session,
            in: project,
            origin: origin,
            cursor: cursor,
            options: options
        )
        return SourceSearchPage(
            query: session.query,
            hits: pageHits,
            offset: clampedOffset,
            limit: clampedLimit,
            totalCount: totalCount,
            hasMore: endIndex < totalCount,
            usedIndex: session.usedIndex,
            usedLemmatization: session.usedLemmatization,
            materializedHitCount: pageHits.count
        )
    }

    package static func materializeUniqueDocumentSlice(
        from session: RankedSearchSession,
        in project: WritingProject,
        origin: WritingDocumentID,
        cursor: Int,
        options: SourceSearchOptions,
        offset: Int,
        limit: Int
    ) -> [SourceSearchHit] {
        guard limit > 0, offset >= 0 else { return [] }
        let total = session.uniqueDocumentReferences.count
        let start = min(offset, total)
        let end = start + min(limit, total - start)
        return materializeHits(
            session.uniqueDocumentReferences[start ..< end],
            from: session,
            in: project,
            origin: origin,
            cursor: cursor,
            options: options
        )
    }

    private static func materializeHits<S: Sequence>(
        _ refs: S,
        from session: RankedSearchSession,
        in project: WritingProject,
        origin: WritingDocumentID,
        cursor: Int,
        options: SourceSearchOptions
    ) -> [SourceSearchHit] where S.Element == RankedMatchReference {
        var nsCache: [WritingDocumentID: NSString] = [:]
        var hits: [SourceSearchHit] = []

        for ref in refs {
            let doc: WritingDocument? = if ref.documentIndex >= 0,
                                           ref.documentIndex < project.documents.count,
                                           project.documents[ref.documentIndex].id == ref.documentID {
                project.documents[ref.documentIndex]
            } else {
                project.documents.first { $0.id == ref.documentID }
            }
            guard let doc else { continue }

            let ns: NSString
            if let cachedNS = nsCache[doc.id] {
                ns = cachedNS
            } else {
                let body = options.purpose == .beforeCursor && doc.id == origin
                    ? prefix(doc.body, upTo: cursor)
                    : doc.body
                let bridged = body as NSString
                nsCache[doc.id] = bridged
                ns = bridged
            }
            let outline = session.outlinesByDocument[doc.id] ?? DocumentOutline.parse(ns as String)

            switch ref.kind {
            case .filterOnly(let anchorRange):
                let hasBodyAnchor = anchorRange.length > 0
                let context = hasBodyAnchor
                    ? evidenceContextRange(in: ns, region: ref.region, match: anchorRange)
                    : NSRange(location: 0, length: 0)
                let scene = hasBodyAnchor ? sceneContaining(anchorRange.location, in: outline) : nil
                let quote = hasBodyAnchor ? ns.substring(with: context) : ref.title
                let matchedText = hasBodyAnchor ? ns.substring(with: anchorRange) : ref.title
                let snippet = hasBodyAnchor
                    ? buildHighlightedSnippet(in: ns, region: ref.region, match: anchorRange).0
                    : ref.title
                hits.append(SourceSearchHit(
                    projectID: ref.projectID,
                    documentID: ref.documentID,
                    title: ref.title,
                    evidence: EvidenceAnchor(
                        documentID: ref.documentID,
                        sceneHash: scene?.contentHash,
                        quote: quote,
                        utf16Hint: hasBodyAnchor ? context.location : 0
                    ),
                    revision: ref.revision,
                    matchedText: matchedText,
                    matchedRange: ref.matchedRange,
                    reason: .title,
                    score: ref.score,
                    sceneHeading: sceneHeadingLabel(for: scene),
                    snippet: snippet,
                    highlightRanges: []
                ))

            case .titleOrNotes(let isTitleHit, let anchorRange):
                let hasBodyAnchor = anchorRange.length > 0
                let context = hasBodyAnchor
                    ? evidenceContextRange(in: ns, region: ref.region, match: anchorRange)
                    : NSRange(location: 0, length: 0)
                let scene = hasBodyAnchor ? sceneContaining(anchorRange.location, in: outline) : nil
                let bodyPreview = hasBodyAnchor ? ns.substring(with: context) : ""
                let titleTokens = session.titleTokensByDocument[ref.documentID] ?? []
                let notesTokens = session.notesTokensByDocument[ref.documentID] ?? []
                let notes = session.notesByDocument[ref.documentID] ?? ""
                let (snippet, highlights) = isTitleHit
                    ? buildTitleSnippet(
                        title: ref.title,
                        terms: session.query.positiveTerms,
                        titleTokens: titleTokens,
                        positiveQueryLemmas: session.positiveQueryLemmas,
                        bodyPreview: bodyPreview
                    )
                    : buildNotesSnippet(
                        notes: notes,
                        terms: session.query.positiveTerms,
                        notesTokens: notesTokens,
                        positiveQueryLemmas: session.positiveQueryLemmas
                    )
                let quote = hasBodyAnchor ? bodyPreview : (snippet.isEmpty ? ref.title : snippet)
                let matchedText = hasBodyAnchor ? ns.substring(with: anchorRange) : ref.title
                hits.append(SourceSearchHit(
                    projectID: ref.projectID,
                    documentID: ref.documentID,
                    title: ref.title,
                    evidence: EvidenceAnchor(
                        documentID: ref.documentID,
                        sceneHash: scene?.contentHash,
                        quote: quote,
                        utf16Hint: hasBodyAnchor ? context.location : 0
                    ),
                    revision: ref.revision,
                    matchedText: matchedText,
                    matchedRange: ref.matchedRange,
                    reason: .title,
                    score: ref.score,
                    sceneHeading: sceneHeadingLabel(for: scene),
                    snippet: snippet,
                    highlightRanges: highlights
                ))

            case .occurrence:
                let context = evidenceContextRange(in: ns, region: ref.region, match: ref.matchedRange)
                let scene = sceneContaining(ref.matchedRange.location, in: outline)
                let (snippet, highlights) = buildHighlightedSnippet(in: ns, region: ref.region, match: ref.matchedRange)
                hits.append(SourceSearchHit(
                    projectID: ref.projectID,
                    documentID: ref.documentID,
                    title: ref.title,
                    evidence: EvidenceAnchor(
                        documentID: ref.documentID,
                        sceneHash: scene?.contentHash,
                        quote: ns.substring(with: context),
                        utf16Hint: context.location
                    ),
                    revision: ref.revision,
                    matchedText: ns.substring(with: ref.matchedRange),
                    matchedRange: ref.matchedRange,
                    reason: ref.reason,
                    score: ref.score,
                    sceneHeading: sceneHeadingLabel(for: scene),
                    snippet: snippet,
                    highlightRanges: highlights
                ))
            }
        }
        return hits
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
        if scope == .project { return [0 ..< ns.length] }
        guard let index = outline.sceneIndex(at: boundedCursor) else { return [] }
        let scene = outline.scenes[index]
        if scope == .here { return [scene.utf16Range] }
        let group = HierarchicalMemory.chapterGroups(in: outline).first { $0.scenes.contains(scene) }
        if let first = group?.scenes.first, let last = group?.scenes.last {
            return [first.utf16Range.lowerBound ..< last.utf16Range.upperBound]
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
            guard matchesPos, !matchesNeg else { continue }
            for base in baseRegions {
                let lower = max(base.lowerBound, scene.utf16Range.lowerBound)
                let upper = min(base.upperBound, scene.utf16Range.upperBound)
                if lower < upper {
                    matchedRanges.append(lower ..< upper)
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
        let labels: [String] = switch kind {
        case .manuscript: ["manuscript", "원고"]
        case .note: ["note", "메모"]
        case .reference: ["reference", "참고"]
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
                if !notes.isEmpty, matchesTextOrLemmas(
                    term: neg,
                    text: notes,
                    tokens: notesTokens,
                    queryLemmas: lemmas
                ) {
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
                    if tr.location >= 0, NSMaxRange(tr) <= titleLength {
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
                project.userData[WriterDocumentData.key(for: document.id)], documentID: document.id
            ) else { continue }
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
