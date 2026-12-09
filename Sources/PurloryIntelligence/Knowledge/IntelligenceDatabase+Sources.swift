import Foundation
import SQLite3
import PurloryFoundation

package struct DualFTS5SearchResult: Sendable, Equatable {
    /// Raw SQLite FTS5 `bm25()` scores from `source_fts` (trigram). Lower (more negative) = better match.
    package let exactBM25: [WritingDocumentID: Double]
    /// Raw SQLite FTS5 `bm25()` scores from `source_lemma_fts` (`unicode61` over Kiwi lemmas). Lower = better match.
    package let lemmaBM25: [WritingDocumentID: Double]
    /// Documents requiring literal scan fallback due to non-trigram-safe scripts/marks.
    package let literalFallbackDocuments: Set<WritingDocumentID>
    /// All indexed document IDs currently in the database for this project.
    package let indexedDocuments: Set<WritingDocumentID>
}

extension IntelligenceDatabase {
    /// Column weights for SQLite FTS5 `bm25()`: title (10) > scene headings (6) > body (1) > notes/metadata (0.5).
    static let bm25WeightSQL = "10.0, 6.0, 1.0, 0.5"

    func reconcileSources(_ sources: [IndexedSource]) throws {
        try transaction {
            var existing: [String: String] = [:]
            try query("SELECT scope,digest FROM sources") { existing[Self.text($0, 0)] = Self.text($0, 1) }
            let live = Set(sources.map { Self.scopeKey($0.scope) })
            for source in sources {
                try Task.checkCancellation()
                let key = Self.scopeKey(source.scope)
                guard existing[key] != source.digest else { continue }
                if existing[key] != nil { try removeFTSRows(key) }
                try execute(
                    """
                    INSERT INTO sources(
                        scope, document_id, digest,
                        title, headings, body, notes, tags,
                        title_lemmas, headings_lemmas, body_lemmas, notes_lemmas,
                        literal_fallback
                    ) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)
                    ON CONFLICT(scope) DO UPDATE SET
                        digest=excluded.digest,
                        title=excluded.title,
                        headings=excluded.headings,
                        body=excluded.body,
                        notes=excluded.notes,
                        tags=excluded.tags,
                        title_lemmas=excluded.title_lemmas,
                        headings_lemmas=excluded.headings_lemmas,
                        body_lemmas=excluded.body_lemmas,
                        notes_lemmas=excluded.notes_lemmas,
                        literal_fallback=excluded.literal_fallback
                    """,
                    [
                        .text(key),
                        .text(source.scope.documentID.rawValue.uuidString),
                        .text(source.digest),
                        .text(source.title),
                        .text(source.headings),
                        .text(source.body),
                        .text(source.notes),
                        .text(source.tags),
                        .text(source.titleLemmas),
                        .text(source.headingsLemmas),
                        .text(source.bodyLemmas),
                        .text(source.notesLemmas),
                        .integer(source.literalFallback ? 1 : 0),
                    ]
                )
                try execute(
                    """
                    INSERT INTO source_fts(rowid, title, headings, body, notes)
                    SELECT id, title, headings, body, notes FROM sources WHERE scope=?
                    """,
                    [.text(key)]
                )
                try execute(
                    """
                    INSERT INTO source_lemma_fts(rowid, title_lemmas, headings_lemmas, body_lemmas, notes_lemmas)
                    SELECT id, title_lemmas, headings_lemmas, body_lemmas, notes_lemmas FROM sources WHERE scope=?
                    """,
                    [.text(key)]
                )
            }
            for key in Set(existing.keys).subtracting(live) {
                try removeFTSRows(key)
                try execute("DELETE FROM sources WHERE scope=?", [.text(key)])
            }
        }
    }

    private func removeFTSRows(_ key: String) throws {
        try execute(
            """
            INSERT INTO source_fts(source_fts, rowid, title, headings, body, notes)
            SELECT 'delete', id, title, headings, body, notes FROM sources WHERE scope=?
            """,
            [.text(key)]
        )
        try execute(
            """
            INSERT INTO source_lemma_fts(source_lemma_fts, rowid, title_lemmas, headings_lemmas, body_lemmas, notes_lemmas)
            SELECT 'delete', id, title_lemmas, headings_lemmas, body_lemmas, notes_lemmas FROM sources WHERE scope=?
            """,
            [.text(key)]
        )
    }

    /// Trigram body candidate lookup preserved for legacy literal-oracle callers.
    func sourceCandidates(terms: [String]) throws -> [String: Set<WritingDocumentID>] {
        var fallback: Set<WritingDocumentID> = []
        try query("SELECT document_id FROM sources WHERE literal_fallback=1") { row in
            if let id = UUID(uuidString: Self.text(row, 0)) { fallback.insert(.init(rawValue: id)) }
        }
        var candidates: [String: Set<WritingDocumentID>] = [:]
        for term in Set(terms) where term.unicodeScalars.count >= 3 && IndexedSource.hasSafeTrigrams(term) {
            guard let escaped = SearchQueryParser.escapeFTS5Token(term) else { continue }
            let match = "body : \(escaped)"
            var documents = fallback
            try query(
                "SELECT sources.document_id FROM source_fts JOIN sources ON sources.id=source_fts.rowid WHERE source_fts MATCH ?",
                [.text(match)]
            ) { row in
                if let id = UUID(uuidString: Self.text(row, 0)) { documents.insert(.init(rawValue: id)) }
            }
            candidates[term] = documents
        }
        return candidates
    }

    /// Dual FTS5 ranked lookup combining trigram exact/substring BM25 and Kiwi-lemmatized `unicode61` BM25.
    func rankedDualSearch(exactTerms: [String], lemmaGroups: [[String]]) throws -> DualFTS5SearchResult {
        var fallback: Set<WritingDocumentID> = []
        var indexed: Set<WritingDocumentID> = []
        try query("SELECT document_id, literal_fallback FROM sources") { row in
            if let id = UUID(uuidString: Self.text(row, 0)) {
                let docID = WritingDocumentID(rawValue: id)
                indexed.insert(docID)
                if sqlite3_column_int64(row, 1) != 0 {
                    fallback.insert(docID)
                }
            }
        }

        var exactBM25: [WritingDocumentID: Double] = [:]
        let trigramSafeTerms = exactTerms.filter {
            $0.unicodeScalars.count >= 3 && IndexedSource.hasSafeTrigrams($0)
        }
        if !trigramSafeTerms.isEmpty {
            let clauses = trigramSafeTerms.compactMap { SearchQueryParser.escapeFTS5Token($0) }
            if !clauses.isEmpty {
                let matchExpr = clauses.joined(separator: " AND ")
                try query(
                    """
                    SELECT sources.document_id, bm25(source_fts, \(Self.bm25WeightSQL))
                    FROM source_fts
                    JOIN sources ON sources.id = source_fts.rowid
                    WHERE source_fts MATCH ?
                    """,
                    [.text(matchExpr)]
                ) { row in
                    if let id = UUID(uuidString: Self.text(row, 0)) {
                        exactBM25[WritingDocumentID(rawValue: id)] = Self.double(row, 1)
                    }
                }
            }
        }

        var lemmaBM25: [WritingDocumentID: Double] = [:]
        let nonEmptyGroups = lemmaGroups.map { group in
            group.compactMap { SearchQueryParser.escapeFTS5Token($0) }
        }.filter { !$0.isEmpty }
        if !nonEmptyGroups.isEmpty {
            // Every query term group is ANDed; multiple lemmas from one query term are ANDed inside the group.
            let groupClauses = nonEmptyGroups.map { group in
                group.count == 1 ? group[0] : "(" + group.joined(separator: " AND ") + ")"
            }
            let matchExpr = groupClauses.joined(separator: " AND ")
            try query(
                """
                SELECT sources.document_id, bm25(source_lemma_fts, \(Self.bm25WeightSQL))
                FROM source_lemma_fts
                JOIN sources ON sources.id = source_lemma_fts.rowid
                WHERE source_lemma_fts MATCH ?
                """,
                [.text(matchExpr)]
            ) { row in
                if let id = UUID(uuidString: Self.text(row, 0)) {
                    lemmaBM25[WritingDocumentID(rawValue: id)] = Self.double(row, 1)
                }
            }
        }

        return DualFTS5SearchResult(
            exactBM25: exactBM25,
            lemmaBM25: lemmaBM25,
            literalFallbackDocuments: fallback,
            indexedDocuments: indexed
        )
    }
}
