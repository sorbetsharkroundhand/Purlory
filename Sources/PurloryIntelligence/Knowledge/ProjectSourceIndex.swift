import Foundation
import PurloryDocumentEngine
import PurloryFoundation
import PurloryStorage

package struct SourceIndexPreparation {
    package let candidates: [String: Set<WritingDocumentID>]
    package let outlines: [WritingDocumentID: DocumentOutline]
    package let revisions: [WritingDocumentID: String]
}

package struct DualSearchPreparation {
    package let ranked: DualFTS5SearchResult
    package let outlines: [WritingDocumentID: DocumentOutline]
    package let revisions: [WritingDocumentID: String]
    package let bodyTokens: [WritingDocumentID: [KoreanLemmaToken]]
    package let titleTokens: [WritingDocumentID: [KoreanLemmaToken]]
    package let notesTokens: [WritingDocumentID: [KoreanLemmaToken]]
    package let notesByDocument: [WritingDocumentID: String]
    package let tagsByDocument: [WritingDocumentID: Set<String>]
    package let positiveQueryLemmas: [String: [String]]
    package let negatedQueryLemmas: [String: [String]]
    package let usedLemmatization: Bool
}

/// Explicit source search preparation, isolated from editor and prediction work.
public actor ProjectSourceIndex {
    private enum Unavailable: Error { case memoryPressure }
    private static let indexFormatVersion = "v2"
    private static let maxCachedSearchSessions = 8

    private struct SearchSessionCacheKey: Hashable {
        let projectID: WritingProjectID
        let query: String
        let effectiveOrigin: WritingDocumentID?
        let effectiveCursor: Int
        let scope: SourceSearchScope
        let purpose: SourceSearchPurpose
        let enableLemmatization: Bool
        let enableRanking: Bool
    }

    private struct SearchSessionFingerprint {
        struct DocumentStamp {
            let id: WritingDocumentID
            let source: DocumentSource
            let title: String
            let kind: WritingDocument.Kind
        }

        let title: String
        let mode: WritingMode
        let trashedDocumentIDs: Set<WritingDocumentID>
        let documents: [DocumentStamp]
        let userData: [String: Data]
        let energyConstrained: Bool

        init(project: WritingProject, energyConstrained: Bool) {
            title = project.title
            mode = project.mode
            trashedDocumentIDs = project.trashedDocumentIDs
            documents = project.documents.map {
                DocumentStamp(id: $0.id, source: $0.source, title: $0.title, kind: $0.kind)
            }
            userData = project.userData
            self.energyConstrained = energyConstrained
        }

        func matches(project: WritingProject, energyConstrained: Bool) -> Bool {
            guard self.energyConstrained == energyConstrained,
                  title == project.title,
                  mode == project.mode,
                  trashedDocumentIDs == project.trashedDocumentIDs,
                  documents.count == project.documents.count
            else { return false }
            for (stamp, doc) in zip(documents, project.documents) {
                guard stamp.id == doc.id,
                      stamp.source.isSameVersion(as: doc.source),
                      stamp.title == doc.title,
                      stamp.kind == doc.kind
                else { return false }
            }
            return userData == project.userData
        }
    }

    private struct CachedSearchSession {
        let key: SearchSessionCacheKey
        let fingerprint: SearchSessionFingerprint
        let session: SourceSearch.RankedSearchSession
    }

    private let store: ProjectStore
    private let tokenizer: KoreanSearchTokenizer
    private var memoryPressurePaused = false
    private var thermalOrLowPowerPaused = false

    private struct Prepared {
        let source: DocumentSource
        let title: String
        let kind: WritingDocument.Kind
        let writerData: Data?
        let hasKiwiLemmas: Bool
        let row: IndexedSource
        let outline: DocumentOutline
        let bodyTokens: [KoreanLemmaToken]
        let titleTokens: [KoreanLemmaToken]
        let notesTokens: [KoreanLemmaToken]
        let notes: String
        let tags: Set<String>
    }

    private var projectID: WritingProjectID?
    private var prepared: [WritingDocumentID: Prepared] = [:]
    private var projectPersistences: [WritingProjectID: any ProjectPersistence] = [:]
    private var cachedSearchSessions: [CachedSearchSession] = []
    package private(set) var lastPreparedDocumentCount = 0
    package private(set) var searchSessionCacheHitCount = 0
    package private(set) var searchSessionCacheMissCount = 0

    public init(store: ProjectStore) {
        self.store = store
        tokenizer = KoreanSearchTokenizer.shared
    }

    package init(store: ProjectStore, tokenizer: KoreanSearchTokenizer) {
        self.store = store
        self.tokenizer = tokenizer
    }

    public func registerPersistence(_ persistence: (any ProjectPersistence)?, for projectID: WritingProjectID) {
        if let persistence {
            projectPersistences[projectID] = persistence
        } else {
            projectPersistences.removeValue(forKey: projectID)
        }
        if self.projectID == projectID {
            prepared.removeAll()
        }
        cachedSearchSessions.removeAll { $0.key.projectID == projectID }
    }

    private func withIntelligenceFile<Result: Sendable>(
        projectID: WritingProjectID,
        name: String,
        companions: [String],
        operation: @Sendable (URL) throws -> Result
    ) async throws -> Result {
        if let persistence = projectPersistences[projectID] {
            return try await persistence.withIntelligenceFile(
                projectID: projectID,
                documentID: nil,
                name: name,
                companions: companions,
                operation: operation
            )
        }
        return try await store.withIntelligenceFile(
            projectID: projectID,
            name: name,
            companions: companions,
            operation: operation
        )
    }

    public func releaseMemory() {
        prepared.removeAll()
        cachedSearchSessions.removeAll()
        projectID = nil
    }

    package func setMemoryPressurePaused(_ paused: Bool) {
        memoryPressurePaused = paused
        if paused {
            releaseMemory()
            let tokenizer = tokenizer
            Task { await tokenizer.releaseMemory() }
        }
    }

    package func setThermalOrLowPowerPaused(_ paused: Bool) async {
        thermalOrLowPowerPaused = paused
        cachedSearchSessions.removeAll()
    }

    package func rankedSearchSession(
        query raw: String,
        in project: WritingProject,
        origin: WritingDocumentID,
        cursor: Int,
        options: SourceSearchOptions
    ) async throws -> SourceSearch.RankedSearchSession {
        try Task.checkCancellation()
        let parsed = SearchQueryParser.parse(raw)
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.utf16.count <= 500,
              !parsed.isEmpty,
              project.documents.contains(where: { $0.id == origin }),
              !project.trashedDocumentIDs.contains(origin)
        else {
            return SourceSearch.emptyRankedSession(
                query: parsed,
                usedIndex: false,
                usedLemmatization: false
            )
        }

        let effectiveOrigin: WritingDocumentID? = (options.scope == .project && options.purpose == .inspection)
            ? nil
            : origin
        let effectiveCursor: Int = (options.scope != .project || options.purpose == .beforeCursor)
            ? cursor
            : 0
        let cacheKey = SearchSessionCacheKey(
            projectID: project.id,
            query: trimmed,
            effectiveOrigin: effectiveOrigin,
            effectiveCursor: effectiveCursor,
            scope: options.scope,
            purpose: options.purpose,
            enableLemmatization: options.enableLemmatization,
            enableRanking: options.enableRanking
        )
        let energyConstrained = isEnergyConstrained()

        if !memoryPressurePaused,
           let hitIndex = cachedSearchSessions.firstIndex(where: { $0.key == cacheKey }) {
            let entry = cachedSearchSessions.remove(at: hitIndex)
            if entry.fingerprint.matches(project: project, energyConstrained: energyConstrained) {
                cachedSearchSessions.append(entry)
                lastPreparedDocumentCount = 0
                searchSessionCacheHitCount += 1
                return entry.session
            }
        }

        searchSessionCacheMissCount += 1
        let aliasList = SourceSearch.singleTermAliases(for: parsed, in: project)

        let preparation: DualSearchPreparation?
        do {
            preparation = try await prepareSearch(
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
        let session = try SourceSearch.buildRankedSession(
            query: raw,
            in: project,
            origin: origin,
            cursor: cursor,
            options: options,
            preparation: preparation
        )

        if preparation != nil, !memoryPressurePaused, !Task.isCancelled {
            let entry = CachedSearchSession(
                key: cacheKey,
                fingerprint: SearchSessionFingerprint(
                    project: project,
                    energyConstrained: energyConstrained
                ),
                session: session
            )
            cachedSearchSessions.removeAll { $0.key == cacheKey }
            cachedSearchSessions.append(entry)
            if cachedSearchSessions.count > Self.maxCachedSearchSessions {
                cachedSearchSessions.removeFirst(cachedSearchSessions.count - Self.maxCachedSearchSessions)
            }
        }

        return session
    }

    package func prepare(terms: [String], in project: WritingProject) async throws -> SourceIndexPreparation {
        try Task.checkCancellation()
        guard !memoryPressurePaused else { throw Unavailable.memoryPressure }
        let next = try await synchronizePrepared(in: project, includeKiwiLemmas: false)
        let rows = next.values.map(\.row), outlines = next.mapValues(\.outline)
        let candidates = try await withIntelligenceFile(
            projectID: project.id,
            name: IntelligenceDatabase.fileName,
            companions: IntelligenceDatabase.companions
        ) { url in
            try IntelligenceDatabase.withConnection(at: url) { database in
                try database.reconcileSources(rows)
                return try database.sourceCandidates(terms: terms)
            }
        }
        try Task.checkCancellation()
        guard !memoryPressurePaused else { throw Unavailable.memoryPressure }
        return SourceIndexPreparation(
            candidates: candidates,
            outlines: outlines,
            revisions: next.mapValues { String(ProjectDigest.hash(Data($0.row.body.utf8)).prefix(16)) }
        )
    }

    package func prepareSearch(
        query: ParsedSearchQuery,
        aliases: [String],
        enableLemmatization: Bool,
        in project: WritingProject
    ) async throws -> DualSearchPreparation {
        try Task.checkCancellation()
        guard !memoryPressurePaused else { throw Unavailable.memoryPressure }
        let useKiwi = enableLemmatization && !isEnergyConstrained()
        let next = try await synchronizePrepared(in: project, includeKiwiLemmas: useKiwi)

        var positiveQueryLemmas: [String: [String]] = [:]
        var negatedQueryLemmas: [String: [String]] = [:]
        var termQueries: [DualFTS5TermQuery] = []

        for term in query.positiveTerms {
            try Task.checkCancellation()
            let exactTerm: String? = (term.text.unicodeScalars.count >= 3 && IndexedSource.hasSafeTrigrams(term.text))
                ? term.text
                : nil
            var lemmaTerms: [String] = []
            if useKiwi, !term.isPhrase {
                let lemmas = try await tokenizer.queryLemmas(for: term.text)
                if !lemmas.isEmpty {
                    positiveQueryLemmas[term.text] = lemmas
                    lemmaTerms = lemmas
                }
            }
            termQueries.append(DualFTS5TermQuery(exactTerm: exactTerm, lemmaTerms: lemmaTerms))
        }
        if useKiwi {
            for term in query.negatedTerms where !term.isPhrase {
                try Task.checkCancellation()
                let lemmas = try await tokenizer.queryLemmas(for: term.text)
                if !lemmas.isEmpty {
                    negatedQueryLemmas[term.text] = lemmas
                }
            }
        }

        let rows = next.values.map(\.row)
        let termQueriesSnapshot = termQueries
        let ranked = try await withIntelligenceFile(
            projectID: project.id,
            name: IntelligenceDatabase.fileName,
            companions: IntelligenceDatabase.companions
        ) { url in
            try IntelligenceDatabase.withConnection(at: url) { database in
                try database.reconcileSources(rows)
                return try database.rankedDualSearch(termQueries: termQueriesSnapshot)
            }
        }
        try Task.checkCancellation()
        guard !memoryPressurePaused else { throw Unavailable.memoryPressure }
        return DualSearchPreparation(
            ranked: ranked,
            outlines: next.mapValues(\.outline),
            revisions: next.mapValues { String(ProjectDigest.hash(Data($0.row.body.utf8)).prefix(16)) },
            bodyTokens: next.mapValues(\.bodyTokens),
            titleTokens: next.mapValues(\.titleTokens),
            notesTokens: next.mapValues(\.notesTokens),
            notesByDocument: next.mapValues(\.notes),
            tagsByDocument: next.mapValues(\.tags),
            positiveQueryLemmas: positiveQueryLemmas,
            negatedQueryLemmas: negatedQueryLemmas,
            usedLemmatization: useKiwi
        )
    }

    private func isEnergyConstrained() -> Bool {
        if thermalOrLowPowerPaused { return true }
        let process = ProcessInfo.processInfo
        return process.isLowPowerModeEnabled
            || process.thermalState == .serious
            || process.thermalState == .critical
    }

    private func synchronizePrepared(
        in project: WritingProject,
        includeKiwiLemmas: Bool
    ) async throws -> [WritingDocumentID: Prepared] {
        if projectID != project.id {
            prepared.removeAll()
            cachedSearchSessions.removeAll()
            projectID = project.id
        }
        var next: [WritingDocumentID: Prepared] = [:]
        var count = 0

        for document in project.documents where !project.trashedDocumentIDs.contains(document.id) {
            try Task.checkCancellation()
            let writerBytes = project.userData[WriterDocumentData.key(for: document.id)]
            if let cached = prepared[document.id],
               cached.source.isSameVersion(as: document.source),
               cached.title == document.title,
               cached.kind == document.kind,
               cached.writerData == writerBytes,
               (!includeKiwiLemmas || cached.hasKiwiLemmas) {
                next[document.id] = cached
                continue
            }

            let body = document.body
            let outline = DocumentOutline.parse(body)
            let headings = Self.extractHeadingsText(from: outline)
            let metadata = Self.extractMetadata(for: document, writerBytes: writerBytes)

            let titleTokens: [KoreanLemmaToken]
            let headingsTokens: [KoreanLemmaToken]
            let bodyTokens: [KoreanLemmaToken]
            let notesTokens: [KoreanLemmaToken]
            if includeKiwiLemmas {
                titleTokens = try await tokenizer.tokenize(document.title, respectEnergyPolicy: true)
                headingsTokens = try await tokenizer.tokenize(headings, respectEnergyPolicy: true)
                bodyTokens = try await tokenizer.tokenize(body, respectEnergyPolicy: true)
                notesTokens = try await tokenizer.tokenize(metadata.notes, respectEnergyPolicy: true)
            } else {
                titleTokens = KoreanSearchTokenizer.fallbackTokens(in: document.title)
                headingsTokens = KoreanSearchTokenizer.fallbackTokens(in: headings)
                bodyTokens = KoreanSearchTokenizer.fallbackTokens(in: body)
                notesTokens = KoreanSearchTokenizer.fallbackTokens(in: metadata.notes)
            }

            let titleLemmas = KoreanSearchTokenizer.indexText(from: titleTokens)
            let headingsLemmas = KoreanSearchTokenizer.indexText(from: headingsTokens)
            let bodyLemmas = KoreanSearchTokenizer.indexText(from: bodyTokens)
            let notesLemmas = KoreanSearchTokenizer.indexText(from: notesTokens)
            let tagsText = metadata.tags.sorted().joined(separator: " ")

            let digestInput = [
                Self.indexFormatVersion,
                includeKiwiLemmas ? "kiwi" : "fallback",
                document.title,
                document.kind.rawValue,
                headings,
                body,
                metadata.notes,
                tagsText
            ].joined(separator: "\u{1F}")
            let digest = ProjectDigest.hash(Data(digestInput.utf8))

            let safeAll = IndexedSource.hasSafeTrigrams(document.title)
                && IndexedSource.hasSafeTrigrams(headings)
                && IndexedSource.hasSafeTrigrams(body)
                && IndexedSource.hasSafeTrigrams(metadata.notes)

            let row = IndexedSource(
                scope: .project(projectID: project.id, documentID: document.id),
                title: document.title,
                headings: headings,
                body: body,
                notes: metadata.notes,
                tags: tagsText,
                titleLemmas: titleLemmas,
                headingsLemmas: headingsLemmas,
                bodyLemmas: bodyLemmas,
                notesLemmas: notesLemmas,
                digest: digest,
                literalFallback: !safeAll
            )

            next[document.id] = Prepared(
                source: document.source,
                title: document.title,
                kind: document.kind,
                writerData: writerBytes,
                hasKiwiLemmas: includeKiwiLemmas,
                row: row,
                outline: outline,
                bodyTokens: bodyTokens,
                titleTokens: titleTokens,
                notesTokens: notesTokens,
                notes: metadata.notes,
                tags: metadata.tags
            )
            count += 1
        }

        try Task.checkCancellation()
        prepared = next
        lastPreparedDocumentCount = count
        return next
    }

    package static func extractHeadingsText(from outline: DocumentOutline) -> String {
        var seen: Set<String> = []
        var headings: [String] = []
        for scene in outline.scenes {
            for heading in scene.headingPath where !heading.isEmpty {
                if seen.insert(heading).inserted {
                    headings.append(heading)
                }
            }
        }
        return headings.joined(separator: "\n")
    }

    package static func extractMetadata(
        for document: WritingDocument,
        writerBytes: Data?
    ) -> (notes: String, tags: Set<String>) {
        var noteParts: [String] = []
        var tags: Set<String> = []

        // Document kind tags (English + Korean aliases)
        tags.insert(document.kind.rawValue.lowercased())
        switch document.kind {
        case .manuscript: tags.insert("원고")
        case .note: tags.insert("메모")
        case .reference: tags.insert("참고")
        }

        // Inline #hashtags in body (distinguished from Markdown headings `# Title` which have space after `#`)
        for tag in extractInlineTags(from: document.body) {
            tags.insert(tag.lowercased())
        }

        // WriterDocumentData metadata (characters, notes, traits, genre, decisions)
        if let writer = try? WriterDocumentData.decode(writerBytes, documentID: document.id) {
            if let genre = writer.genre?.trimmingCharacters(in: .whitespacesAndNewlines), !genre.isEmpty {
                noteParts.append(genre)
                tags.insert(genre.lowercased())
            }
            for card in writer.characters where card.autoRegistered != true {
                for field in [
                    card.name,
                    card.aliases,
                    card.role ?? "",
                    card.note,
                    card.motivation ?? "",
                    card.goal ?? "",
                    card.conflict ?? "",
                    card.epiphany ?? ""
                ] {
                    let trimmed = field.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { noteParts.append(trimmed) }
                }
                for trait in card.traits ?? [] {
                    let trimmed = trait.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        noteParts.append(trimmed)
                        tags.insert(trimmed.lowercased())
                    }
                }
            }
            for decision in writer.decisions {
                let text = decision.statement.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { noteParts.append(text) }
            }
        }

        return (noteParts.joined(separator: "\n"), tags)
    }

    package static func extractInlineTags(from body: String) -> [String] {
        guard body.contains("#") else { return [] }
        var tags: [String] = []
        var index = body.startIndex
        var prevIsBoundary = true
        while index < body.endIndex {
            let ch = body[index]
            if ch == "#", prevIsBoundary {
                let start = body.index(after: index)
                if start < body.endIndex, !body[start].isWhitespace, body[start] != "#" {
                    var end = start
                    while end < body.endIndex {
                        let c = body[end]
                        if c
                            .isWhitespace || c == "#" || c == "," || c == "." || c == "!" || c == "?" || c == ";" ||
                            c ==
                            ":" || c == ")" || c == "]" || c == "\"" || c == "'" {
                            break
                        }
                        end = body.index(after: end)
                    }
                    let tag = String(body[start ..< end])
                    if !tag.isEmpty, tag.count <= 64 {
                        tags.append(tag)
                    }
                    index = end
                    prevIsBoundary = false
                    continue
                }
            }
            prevIsBoundary = ch.isWhitespace || ch == "(" || ch == "[" || ch == "\"" || ch == "'"
            index = body.index(after: index)
        }
        return tags
    }
}

struct IndexedSource {
    let scope: StoryMemoryScope
    let title: String
    let headings: String
    let body: String
    let notes: String
    let tags: String
    let titleLemmas: String
    let headingsLemmas: String
    let bodyLemmas: String
    let notesLemmas: String
    let digest: String
    let literalFallback: Bool

    /// Foundation's case-insensitive Unicode search is broader than SQLite's fold.
    /// Only ASCII and composed Hangul letters prove trigram exclusion. Other scripts,
    /// decomposed marks and short terms keep the literal search fallback.
    static func hasSafeTrigrams(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { scalar in
            if scalar.value == 0 { return false }
            if scalar.isASCII || (0xAC00 ... 0xD7A3).contains(scalar.value) { return true }
            return !CharacterSet.letters.contains(scalar) && !CharacterSet.nonBaseCharacters.contains(scalar)
        }
    }
}
