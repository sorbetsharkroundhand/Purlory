import Combine
import Foundation
@testable import PurloryCore
@testable import PurloryDocumentEngine
@testable import PurloryFoundation
@testable import PurloryIntelligence
@testable import PurloryStorage
import PurloryStorageTestSupport
@testable import PurloryWorkspaceUI
import SQLite3
import XCTest

final class KoreanSearchOverhaulTests: XCTestCase {
    // MARK: - 1. Korean Inflection Recall via Kiwi & 2-Char / English Parity

    func testKoreanInflectionRecallMatchesBaseAndConjugatedFormsBidirectionally() async throws {
        let root = try temporaryProjectRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)

        let doc1 = WritingDocument(
            id: WritingDocumentID(),
            title: "추격전",
            body: "민준은 빗속을 필사적으로 달렸다. 잠시 뒤 다시 달리고 또 달리는 발소리가 울렸다.",
            kind: .manuscript
        )
        let doc2 = WritingDocument(
            id: WritingDocumentID(),
            title: "산책",
            body: "서연은 조용한 해변을 오래 걸었다. 저녁 노을이 정말 예뻤다. 도서관에서 영어 공부를 했다. English exact substring match.",
            kind: .manuscript
        )
        let doc3 = WritingDocument(
            id: WritingDocumentID(),
            title: "부두의 새벽",
            body: "항구에서 마지막 배가 떠났다. 그들은 밤새 도망쳤다.",
            kind: .manuscript
        )
        let project = WritingProject(
            id: WritingProjectID(),
            title: "한국어 검색 회귀",
            mode: .fiction,
            documents: [doc1, doc2, doc3]
        )
        try await store.save(project)
        let index = ProjectSourceIndex(store: store)

        // Base form "달리다" recalls inflected forms "달렸다", "달리고", "달리는"
        let basePage = try await SourceSearch.search(
            query: "달리다",
            in: project,
            origin: doc1.id,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, limit: 20),
            index: index
        )
        XCTAssertTrue(basePage.usedIndex)
        XCTAssertTrue(basePage.usedLemmatization)
        let matchedTexts = basePage.hits.map(\.matchedText)
        XCTAssertTrue(matchedTexts.contains { $0.contains("달렸") }, "Expected '달렸다' in \(matchedTexts)")
        XCTAssertTrue(
            matchedTexts.contains { $0.contains("달리") && $0.contains("고") },
            "Expected '달리고' in \(matchedTexts)"
        )
        XCTAssertTrue(
            matchedTexts.contains { $0.contains("달리") && $0.contains("는") },
            "Expected '달리는' in \(matchedTexts)"
        )
        XCTAssertTrue(basePage.hits.allSatisfy { $0.documentID == doc1.id })

        // Reverse direction: inflected query "달렸다" also recalls "달리고" / "달리는" via shared lemma
        let inflectedPage = try await SourceSearch.search(
            query: "달렸다",
            in: project,
            origin: doc1.id,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, limit: 20),
            index: index
        )
        XCTAssertGreaterThanOrEqual(inflectedPage.hits.count, 3)
        // Exact match "달렸다" must rank before lemma-only hits ("달리고", "달리는")
        XCTAssertEqual(inflectedPage.hits.first?.matchedText, "달렸다")
        XCTAssertEqual(inflectedPage.hits.first?.reason, .literal)
        XCTAssertTrue(inflectedPage.hits.dropFirst().contains { $0.reason == .lemma })

        // Irregular verb ("걷다" <-> "걸었다") and adjective ("예쁘다" <-> "예뻤다")
        let walkPage = try await SourceSearch.search(
            query: "걷다",
            in: project,
            origin: doc1.id,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, limit: 20),
            index: index
        )
        XCTAssertEqual(walkPage.hits.first?.documentID, doc2.id)
        XCTAssertTrue(walkPage.hits.first?.matchedText.contains("걸었") == true)

        let prettyPage = try await SourceSearch.search(
            query: "예쁘다",
            in: project,
            origin: doc1.id,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, limit: 20),
            index: index
        )
        XCTAssertEqual(prettyPage.hits.first?.documentID, doc2.id)
        XCTAssertTrue(prettyPage.hits.first?.matchedText.contains("예뻤") == true)

        // 2-character Korean queries ("항구", "도망") work reliably even though trigram requires >=3 chars
        let harborPage = try await SourceSearch.search(
            query: "항구",
            in: project,
            origin: doc1.id,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, limit: 20),
            index: index
        )
        XCTAssertEqual(harborPage.hits.map(\.documentID), [doc3.id])
        XCTAssertEqual(harborPage.hits.first?.matchedText, "항구")

        let escapePage = try await SourceSearch.search(
            query: "도망",
            in: project,
            origin: doc1.id,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, limit: 20),
            index: index
        )
        XCTAssertEqual(escapePage.hits.first?.documentID, doc3.id)

        // English exact substring parity
        let englishPage = try await SourceSearch.search(
            query: "substr",
            in: project,
            origin: doc1.id,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, limit: 20),
            index: index
        )
        XCTAssertEqual(englishPage.hits.map(\.documentID), [doc2.id])
        XCTAssertEqual(englishPage.hits.first?.matchedText, "substr")
        XCTAssertEqual(englishPage.hits.first?.reason, .literal)
    }

    // MARK: - 2. BM25 Field Weight Ranking & Deduped Merge

    func testBM25RankingPrioritizesTitleAndSceneHeadingOverIncidentalBodyAndNotes() async throws {
        let root = try temporaryProjectRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)

        let filler = String(repeating: "조용한 새벽 공기가 골목마다 천천히 가라앉았다. ", count: 12)
        let notesDoc = WritingDocument(
            id: WritingDocumentID(),
            title: "인물 메모",
            body: "이 문서는 배경 설명만 담고 있다. " + filler,
            kind: .note
        )
        let bodyDoc = WritingDocument(
            id: WritingDocumentID(),
            title: "평범한 일상",
            body: filler + "멀리 등대 불빛이 잠깐 스쳤다. " + filler,
            kind: .manuscript
        )
        let headingDoc = WritingDocument(
            id: WritingDocumentID(),
            title: "제2장 여정",
            body: "# 2부\n## 등대 아래서\n" + filler + "차가운 바닷바람이 불었다.",
            kind: .manuscript
        )
        let titleDoc = WritingDocument(
            id: WritingDocumentID(),
            title: "등대의 비밀",
            body: filler + "그곳에는 오래된 일지가 남아 있었다.",
            kind: .manuscript
        )

        var project = WritingProject(
            id: WritingProjectID(),
            title: "BM25 순위 검증",
            mode: .fiction,
            documents: [notesDoc, bodyDoc, headingDoc, titleDoc]
        )
        project.userData[WriterDocumentData.key(for: notesDoc.id)] = try WriterDocumentData(
            documentID: notesDoc.id,
            characters: [CharacterCard(name: "관리인", note: "오래된 등대 지기")]
        ).encoded()
        try await store.save(project)

        let index = ProjectSourceIndex(store: store)
        let page = try await SourceSearch.search(
            query: "등대",
            in: project,
            origin: notesDoc.id,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, limit: 20),
            index: index
        )

        // Order must be: titleDoc > headingDoc > bodyDoc (notesDoc last if matched)
        let orderedDocIDs = page.hits.reduce(into: [WritingDocumentID]()) { acc, hit in
            if !acc.contains(hit.documentID) { acc.append(hit.documentID) }
        }
        XCTAssertGreaterThanOrEqual(orderedDocIDs.count, 3)
        XCTAssertEqual(orderedDocIDs[0], titleDoc.id, "Document title match must rank first")
        XCTAssertEqual(orderedDocIDs[1], headingDoc.id, "Scene heading match must outrank incidental body hit")
        XCTAssertEqual(orderedDocIDs[2], bodyDoc.id, "Incidental body hit must rank after title and scene heading")

        // Deduped merge: when exact + lemma both match the same range, only one hit is emitted with .literal
        let dedupDoc = WritingDocument(
            id: WritingDocumentID(),
            title: "중복 확인",
            body: "그는 달리다 멈췄고, 다시 달렸다.",
            kind: .manuscript
        )
        let dedupProject = WritingProject(
            id: WritingProjectID(),
            title: "중복 병합",
            mode: .fiction,
            documents: [dedupDoc]
        )
        try await store.save(dedupProject)
        let dedupPage = try await SourceSearch.search(
            query: "달리다",
            in: dedupProject,
            origin: dedupDoc.id,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, limit: 20),
            index: index
        )
        XCTAssertEqual(
            dedupPage.hits.count,
            2,
            "Exact '달리다' and lemma '달렸다' must appear once each without duplicate ranges"
        )
        XCTAssertEqual(dedupPage.hits[0].matchedText, "달리다")
        XCTAssertEqual(dedupPage.hits[0].reason, .literal)
        XCTAssertEqual(dedupPage.hits[1].matchedText, "달렸다")
        XCTAssertEqual(dedupPage.hits[1].reason, .lemma)
        XCTAssertGreaterThan(dedupPage.hits[0].score, dedupPage.hits[1].score)
    }

    // MARK: - 3. Structured Query Syntax & Safe Malformed Fallback

    func testQuerySyntaxSupportsExactPhraseNegationTagSceneAndMalformedFallback() async throws {
        // Parser unit checks
        let parsed = SearchQueryParser.parse("\"차가운 바람\" -폭풍 tag:추격 scene:\"항구의 밤\"")
        XCTAssertTrue(parsed.hasStructuredSyntax)
        XCTAssertEqual(parsed.positiveTerms, [.init(text: "차가운 바람", isPhrase: true, isNegated: false)])
        XCTAssertEqual(parsed.negatedTerms, [.init(text: "폭풍", isPhrase: false, isNegated: true)])
        XCTAssertEqual(parsed.filters, [
            .init(field: .tag, value: "추격", isNegated: false),
            .init(field: .scene, value: "항구의 밤", isNegated: false)
        ])
        XCTAssertTrue(parsed.warnings.isEmpty)

        // Malformed inputs must never throw and must fall back safely with warnings
        for malformed in [
            "\"닫히지 않은 따옴표",
            "\"\"",
            "-",
            "tag:",
            "scene:",
            "AND OR NOT NEAR * ^ ( ) : \"unclosed -",
            "\"차가운 바람\" AND (foo:bar)"
        ] {
            let safe = SearchQueryParser.parse(malformed)
            XCTAssertEqual(safe.raw, malformed)
        }

        // End-to-end execution against Dual FTS5 index
        let root = try temporaryProjectRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)

        let docA = WritingDocument(
            id: WritingDocumentID(),
            title: "제1장 부두",
            body: "# 1부\n## 항구의 밤\n차가운 바람이 불었다. 그는 골목으로 달렸다. #추격\n## 새벽의 시장\n차가운 바람과 시장 사람들.",
            kind: .manuscript
        )
        let docB = WritingDocument(
            id: WritingDocumentID(),
            title: "제2장 태풍",
            body: "# 1부\n## 항구의 밤\n차가운 바람과 거센 폭풍이 몰아쳤다. #추격",
            kind: .manuscript
        )
        let docC = WritingDocument(
            id: WritingDocumentID(),
            title: "제3장 회상",
            body: "# 2부\n## 도서관\n바람은 차가웠지만 차가운 공기와 바람이 따로 불었다. #회상",
            kind: .manuscript
        )
        let project = WritingProject(
            id: WritingProjectID(),
            title: "연산자 검색",
            mode: .fiction,
            documents: [docA, docB, docC]
        )
        try await store.save(project)
        let index = ProjectSourceIndex(store: store)

        // Exact phrase + negation: matches docA, excludes docB (has 폭풍) and docC (no exact phrase "차가운 바람")
        let phraseNegPage = try await SourceSearch.search(
            query: "\"차가운 바람\" -폭풍",
            in: project,
            origin: docA.id,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, limit: 20),
            index: index
        )
        XCTAssertEqual(Set(phraseNegPage.hits.map(\.documentID)), [docA.id])
        XCTAssertTrue(phraseNegPage.hits.allSatisfy { $0.matchedText == "차가운 바람" })

        // Scoped scene: filter limits matches strictly to the "항구의 밤" scene inside docA (excludes "새벽의 시장")
        let scenePage = try await SourceSearch.search(
            query: "\"차가운 바람\" scene:\"항구의 밤\" -폭풍",
            in: project,
            origin: docA.id,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, limit: 20),
            index: index
        )
        XCTAssertEqual(scenePage.hits.count, 1)
        XCTAssertEqual(scenePage.hits.first?.documentID, docA.id)
        XCTAssertTrue(scenePage.hits.first?.sceneHeading?.contains("항구의 밤") == true)

        // tag: filter matches inline #추격 and excludes #회상
        let tagPage = try await SourceSearch.search(
            query: "바람 tag:추격 -폭풍",
            in: project,
            origin: docA.id,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, limit: 20),
            index: index
        )
        XCTAssertEqual(Set(tagPage.hits.map(\.documentID)), [docA.id])

        // Malformed query with unclosed quote still returns safe results instead of SQLite FTS5 error
        let unclosedPage = try await SourceSearch.search(
            query: "\"차가운 바람",
            in: project,
            origin: docA.id,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, limit: 20),
            index: index
        )
        XCTAssertFalse(unclosedPage.hits.isEmpty)
        XCTAssertFalse(unclosedPage.query.warnings.isEmpty)

        // Raw FTS5 syntax metacharacters never throw an error
        let ftsCharsPage = try await SourceSearch.search(
            query: "AND OR NOT NEAR * ^ ( ) : -",
            in: project,
            origin: docA.id,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, limit: 20),
            index: index
        )
        XCTAssertTrue(ftsCharsPage.hits.isEmpty)
    }

    // MARK: - 4. Deterministic Pagination Past 200+ Hits & Highlighted Snippets

    func testDeterministicPaginationStreamsBeyond200HitsWithoutDuplicatesOrTruncation() async throws {
        let root = try temporaryProjectRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)

        // Create 5 documents x 52 occurrences = 260 total hits (well beyond old 100/200 caps)
        let documents = (0 ..< 5).map { docIndex in
            let lines = (0 ..< 52).map { lineIndex in
                "문서\(docIndex) 줄\(lineIndex): 어두운 골목 끝에서 은빛 나침반이 반짝였다."
            }.joined(separator: "\n")
            return WritingDocument(
                id: WritingDocumentID(),
                title: "제\(docIndex + 1)장",
                body: lines,
                kind: .manuscript
            )
        }
        let project = WritingProject(
            id: WritingProjectID(),
            title: "대용량 페이지네이션",
            mode: .fiction,
            documents: documents
        )
        try await store.save(project)
        let index = ProjectSourceIndex(store: store)

        var collected: [SourceSearchHit] = []
        var offset = 0
        let pageSize = 50
        var pages = 0

        while true {
            let page = try await SourceSearch.search(
                query: "나침반",
                in: project,
                origin: documents[0].id,
                cursor: 0,
                options: SourceSearchOptions(scope: .project, offset: offset, limit: pageSize),
                index: index
            )
            XCTAssertEqual(page.totalCount, 260)
            XCTAssertEqual(page.offset, offset)
            collected.append(contentsOf: page.hits)
            pages += 1

            for hit in page.hits {
                XCTAssertFalse(hit.snippet.isEmpty)
                XCTAssertFalse(hit.highlightRanges.isEmpty, "Each hit must carry highlight ranges inside snippet")
                let snippetNS = hit.snippet as NSString
                for range in hit.highlightRanges {
                    XCTAssertGreaterThanOrEqual(range.location, 0)
                    XCTAssertLessThanOrEqual(NSMaxRange(range), snippetNS.length)
                    XCTAssertEqual(snippetNS.substring(with: range), "나침반")
                }
            }

            if !page.hasMore {
                XCTAssertNil(page.nextOffset)
                break
            }
            let next = try XCTUnwrap(page.nextOffset)
            XCTAssertGreaterThan(next, offset)
            offset = next
            XCTAssertLessThanOrEqual(pages, 10)
        }

        XCTAssertEqual(pages, 6)
        XCTAssertEqual(collected.count, 260, "Must stream all 260 hits without 100/200 cap truncation")
        XCTAssertEqual(Set(collected.map(\.id)).count, 260, "Zero duplicates across pages")

        // Repeated page fetch must be strictly deterministic
        let replay = try await SourceSearch.search(
            query: "나침반",
            in: project,
            origin: documents[0].id,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, offset: 150, limit: 50),
            index: index
        )
        XCTAssertEqual(replay.hits.map(\.id), Array(collected[150 ..< 200]).map(\.id))
    }

    // MARK: - 5. Incremental Update, Cancellation, Schema Upgrade v1->v2 & Corrupt DB Recovery

    func testIncrementalIndexingCancellationSchemaUpgradeAndCorruptRebuildRecovery() async throws {
        let root = try temporaryProjectRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)

        let doc1 = WritingDocument(id: WritingDocumentID(), title: "1장", body: "그는 바다로 달렸다.", kind: .manuscript)
        let doc2 = WritingDocument(id: WritingDocumentID(), title: "2장", body: "조용한 산길이 이어졌다.", kind: .manuscript)
        var project = WritingProject(
            id: WritingProjectID(),
            title: "마이그레이션 및 복구",
            mode: .fiction,
            documents: [doc1, doc2],
            userData: ["writer.durable": Data("keep-me".utf8)]
        )
        try await store.save(project)

        // Seed a legacy v1 knowledge.sqlite3 with a valid sidecar record
        let dbURL = root.appendingPathComponent("\(project.id.rawValue.uuidString)/Intelligence/knowledge.sqlite3")
        try FileManager.default.createDirectory(
            at: dbURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        var sidecar = KnowledgeSidecar(scope: .project(projectID: project.id, documentID: doc1.id))
        sidecar.generation = 42
        let sidecarData = try JSONEncoder().encode(sidecar)
        try executeSQLite(at: dbURL) { db in
            try exec(db, "CREATE TABLE sidecars(scope TEXT PRIMARY KEY, metadata BLOB NOT NULL)")
            try exec(
                db,
                "CREATE TABLE scene_records(scope TEXT NOT NULL, hash TEXT NOT NULL, digest TEXT NOT NULL, payload BLOB NOT NULL, PRIMARY KEY(scope,hash))"
            )
            try exec(
                db,
                "CREATE TABLE sources(id INTEGER PRIMARY KEY, scope TEXT NOT NULL UNIQUE, document_id TEXT NOT NULL, digest TEXT NOT NULL, body TEXT NOT NULL, literal_fallback INTEGER NOT NULL)"
            )
            try exec(
                db,
                "CREATE VIRTUAL TABLE source_fts USING fts5(body, content='sources', content_rowid='id', tokenize='trigram')"
            )
            try exec(db, "PRAGMA user_version=1")
            var stmt: OpaquePointer?
            let key = "\(project.id.rawValue.uuidString)/\(doc1.id.rawValue.uuidString)"
            XCTAssertEqual(
                sqlite3_prepare_v2(db, "INSERT INTO sidecars(scope,metadata) VALUES(?,?)", -1, &stmt, nil),
                SQLITE_OK
            )
            defer { sqlite3_finalize(stmt) }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            _ = key.withCString { sqlite3_bind_text(stmt, 1, $0, -1, transient) }
            _ = sidecarData.withUnsafeBytes { sqlite3_bind_blob(
                stmt,
                2,
                $0.baseAddress,
                Int32(sidecarData.count),
                transient
            ) }
            XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
        }

        // Running search upgrades v1 -> v2 while preserving sidecars and building Dual FTS5
        let index = ProjectSourceIndex(store: store)
        let upgraded = try await SourceSearch.search(
            query: "달리다",
            in: project,
            origin: doc1.id,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, limit: 20),
            index: index
        )
        XCTAssertTrue(upgraded.usedIndex)
        XCTAssertEqual(upgraded.hits.map(\.documentID), [doc1.id])

        // Verify user_version == 2 and sidecars survived intact
        let repo = KnowledgeSidecarRepository(projectStore: store)
        let preservedSidecar = await repo.load(scope: .project(projectID: project.id, documentID: doc1.id))
        XCTAssertEqual(preservedSidecar.generation, 42)
        try executeSQLite(at: dbURL) { db in
            XCTAssertEqual(try scalarInt(db, "PRAGMA user_version"), 2)
            XCTAssertEqual(try scalarInt(db, "SELECT count(*) FROM sqlite_master WHERE name='source_lemma_fts'"), 1)
        }

        // Repeated search reuses cached preparations (0 documents re-prepared)
        _ = try await SourceSearch.search(
            query: "달리다",
            in: project,
            origin: doc1.id,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, limit: 20),
            index: index
        )
        let repeatedCount = await index.lastPreparedDocumentCount
        XCTAssertEqual(repeatedCount, 0)

        // Incremental edit: editing only doc2 prepares exactly 1 document
        project.documents[1].body = "조용한 산길에서 힘차게 달리고 있었다."
        let afterEdit = try await SourceSearch.search(
            query: "달리다",
            in: project,
            origin: doc1.id,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, limit: 20),
            index: index
        )
        let editedCount = await index.lastPreparedDocumentCount
        XCTAssertEqual(editedCount, 1)
        XCTAssertEqual(Set(afterEdit.hits.map(\.documentID)), [doc1.id, doc2.id])

        // Corrupt derived DB rebuild recovery without touching durable writer data
        try Data("corrupted derived sqlite bytes".utf8).write(to: dbURL, options: .atomic)
        let recovered = try await SourceSearch.search(
            query: "달리다",
            in: project,
            origin: doc1.id,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, limit: 20),
            index: index
        )
        XCTAssertTrue(recovered.usedIndex)
        XCTAssertEqual(Set(recovered.hits.map(\.documentID)), [doc1.id, doc2.id])
        let loadedProject = try await store.load(id: project.id)
        XCTAssertEqual(loadedProject.userData["writer.durable"], Data("keep-me".utf8))

        // Cancellation stops search immediately
        let cancelledTask = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await SourceSearch.search(
                query: "달리다",
                in: project,
                origin: doc1.id,
                cursor: 0,
                options: SourceSearchOptions(scope: .project, limit: 20),
                index: index
            )
        }
        do {
            _ = try await cancelledTask.value
            XCTFail("Cancelled search must throw CancellationError")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    // MARK: - 6. Controller Pagination & Stale-Safe Fencing

    @MainActor
    func testSourceSearchControllerPaginatesBeyondFirstPageAndResetsOnNewQuery() async throws {
        let f = try await LegacyBoundaryFixture()
        defer { f.cleanUp() }

        let body = (0 ..< 120).map { "문장 \($0): 은하수가 밤하늘에 펼쳐졌다." }.joined(separator: "\n")
        f.session.updateSelectedDocumentBody(body)
        let identity = try XCTUnwrap(f.session.runtimeIdentity)

        let controller = SourceSearchController(
            session: f.session,
            origin: identity,
            cursor: 0,
            delay: .zero,
            pageSize: 40
        )
        defer { controller.dismiss() }

        let firstReady = expectation(description: "First page loaded")
        let sub1 = controller.$hits.filter { $0.count == 40 }.prefix(1).sink { _ in firstReady.fulfill() }
        controller.search(query: "은하수", scope: .project)
        await fulfillment(of: [firstReady], timeout: 10)
        XCTAssertEqual(controller.hits.count, 40)
        XCTAssertEqual(controller.totalHitCount, 120)
        XCTAssertTrue(controller.hasMore)

        let secondReady = expectation(description: "Second page appended")
        let sub2 = controller.$hits.filter { $0.count == 80 }.prefix(1).sink { _ in secondReady.fulfill() }
        controller.loadMore()
        await fulfillment(of: [secondReady], timeout: 10)
        XCTAssertEqual(controller.hits.count, 80)
        XCTAssertTrue(controller.hasMore)
        XCTAssertEqual(Set(controller.hits.map(\.id)).count, 80)

        let thirdReady = expectation(description: "Third page completes results")
        let sub3 = controller.$hits.filter { $0.count == 120 }.prefix(1).sink { _ in thirdReady.fulfill() }
        controller.loadMore()
        await fulfillment(of: [thirdReady], timeout: 10)
        XCTAssertEqual(controller.hits.count, 120)
        XCTAssertFalse(controller.hasMore)
        XCTAssertEqual(Set(controller.hits.map(\.id)).count, 120)
        withExtendedLifetime((sub1, sub2, sub3)) {}
    }

    // MARK: - 7. Cursor-Bounded Lemmatization, Thermal/Low-Power Policy, Compound Verbs & ProjectSearch.search

    func testBeforeCursorThermalPolicyCompoundPredicatesAndRankedProjectSearch() async throws {
        let root = try temporaryProjectRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)

        let doc1 = WritingDocument(
            id: WritingDocumentID(),
            title: "첫 번째 노트",
            body: "민준은 과거에 힘껏 달렸다.\n여기서 멈췄다.\n미래의 민준은 다시 달리고 있었다.",
            kind: .note
        )
        let doc2 = WritingDocument(
            id: WritingDocumentID(),
            title: "항구의 기억",
            body: "도서관에서 밤늦게까지 공부했다. 항구에서 달렸다.",
            kind: .manuscript
        )
        let doc3 = WritingDocument(
            id: WritingDocumentID(),
            title: "고요한 오후",
            body: "항구에는 잔잔한 파도만 일렁였고 모두가 행복했다.",
            kind: .manuscript
        )
        let project = WritingProject(
            id: WritingProjectID(),
            title: "심화 회귀",
            mode: .fiction,
            documents: [doc1, doc2, doc3]
        )
        try await store.save(project)
        let index = ProjectSourceIndex(store: store)

        // 1. beforeCursor strictly excludes lemmatized hits after cursor and in future documents
        let cursor = NSMaxRange((doc1.body as NSString).range(of: "여기서 멈췄다."))
        let beforePage = try await SourceSearch.search(
            query: "달리다",
            in: project,
            origin: doc1.id,
            cursor: cursor,
            options: SourceSearchOptions(scope: .project, purpose: .beforeCursor, limit: 20),
            index: index
        )
        XCTAssertEqual(beforePage.hits.count, 1)
        XCTAssertEqual(beforePage.hits.first?.documentID, doc1.id)
        XCTAssertEqual(beforePage.hits.first?.matchedText, "달렸다")

        // 2. Compound predicates ("공부하다" <-> "공부했다", "행복하다" <-> "행복했다")
        let studyPage = try await SourceSearch.search(
            query: "공부하다",
            in: project,
            origin: doc1.id,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, limit: 20),
            index: index
        )
        XCTAssertEqual(studyPage.hits.map(\.documentID), [doc2.id])

        let happyPage = try await SourceSearch.search(
            query: "행복하다",
            in: project,
            origin: doc1.id,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, limit: 20),
            index: index
        )
        XCTAssertEqual(happyPage.hits.map(\.documentID), [doc3.id])

        // 3. Lemmatized negation: "항구 -달리다" excludes doc2 ("항구에서 달렸다") and keeps doc3
        let lemmaNegPage = try await SourceSearch.search(
            query: "항구 -달리다",
            in: project,
            origin: doc1.id,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, limit: 20),
            index: index
        )
        XCTAssertEqual(Set(lemmaNegPage.hits.map(\.documentID)), [doc3.id])

        // 4. title: and kind: filters
        let kindPage = try await SourceSearch.search(
            query: "달리다 kind:메모",
            in: project,
            origin: doc1.id,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, limit: 20),
            index: index
        )
        XCTAssertEqual(Set(kindPage.hits.map(\.documentID)), [doc1.id])

        let titlePage = try await SourceSearch.search(
            query: "항구 title:고요한",
            in: project,
            origin: doc1.id,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, limit: 20),
            index: index
        )
        XCTAssertEqual(Set(titlePage.hits.map(\.documentID)), [doc3.id])

        // 5. ProjectSearch.search ranks title match ("항구의 기억") above body-only match ("고요한 오후") and paginates
        let docPage1 = try await ProjectSearch.search(query: "항구", in: project, offset: 0, limit: 1, index: index)
        XCTAssertEqual(docPage1.totalCount, 2)
        XCTAssertTrue(docPage1.hasMore)
        XCTAssertEqual(docPage1.results.map(\.documentID), [doc2.id])
        let docPage2 = try await ProjectSearch.search(query: "항구", in: project, offset: 1, limit: 1, index: index)
        XCTAssertEqual(docPage2.totalCount, 2)
        XCTAssertFalse(docPage2.hasMore)
        XCTAssertEqual(docPage2.results.map(\.documentID), [doc3.id])

        // 6. Thermal / low-power pause gracefully disables heavy Kiwi lemmatization while keeping exact search
        // functional
        await index.setThermalOrLowPowerPaused(true)
        let constrainedPage = try await SourceSearch.search(
            query: "항구",
            in: project,
            origin: doc1.id,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, limit: 20),
            index: index
        )
        XCTAssertFalse(constrainedPage.usedLemmatization)
        XCTAssertEqual(Set(constrainedPage.hits.map(\.documentID)), [doc2.id, doc3.id])
        await index.setThermalOrLowPowerPaused(false)
    }

    // MARK: - 8. Audit Regressions: Mixed Multi-Term Dual FTS5, Empty-Body Title, Notes Lemmatization

    func testMixedMultiTermLemmaAndSubstringOrPhraseDoesNotFalselyPrune() async throws {
        let root = try temporaryProjectRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)

        let target = WritingDocument(
            id: WritingDocumentID(),
            title: "혼합 검색 대상",
            body: "민준은 차가운 바람 속을 끝까지 달렸다. 단서 코드는 xxabcdefyy 였다.",
            kind: .manuscript
        )
        let distractor1 = WritingDocument(
            id: WritingDocumentID(),
            title: "오답 1",
            body: "민준은 공원을 달렸다. 다른 코드는 zzzzzz 였다.",
            kind: .manuscript
        )
        let distractor2 = WritingDocument(
            id: WritingDocumentID(),
            title: "오답 2",
            body: "차가운 바람과 xxabcdefyy 단서만 남아 있다.",
            kind: .manuscript
        )
        let project = WritingProject(
            id: WritingProjectID(),
            title: "혼합 다중 항 회귀",
            mode: .fiction,
            documents: [target, distractor1, distractor2]
        )
        try await store.save(project)
        let index = ProjectSourceIndex(store: store)

        // Term 1 ("달리다") matches ONLY via Kiwi lemma ("달렸다");
        // Term 2 ("abcdef") matches ONLY via trigram substring ("xxabcdefyy").
        let mixedSubstring = try await SourceSearch.search(
            query: "달리다 abcdef",
            in: project,
            origin: target.id,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, limit: 20),
            index: index
        )
        XCTAssertTrue(mixedSubstring.usedIndex)
        XCTAssertEqual(Set(mixedSubstring.hits.map(\.documentID)), [target.id],
                       "Mixed lemma + trigram-substring multi-term query must not falsely prune valid document")

        // Term 1 ("달리다") matches ONLY via Kiwi lemma ("달렸다");
        // Term 2 ("차가운 바람") is a quoted phrase (trigram only, no lemma expansion).
        let mixedPhrase = try await SourceSearch.search(
            query: "달리다 \"차가운 바람\"",
            in: project,
            origin: target.id,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, limit: 20),
            index: index
        )
        XCTAssertTrue(mixedPhrase.usedIndex)
        XCTAssertEqual(Set(mixedPhrase.hits.map(\.documentID)), [target.id],
                       "Mixed lemma + quoted phrase multi-term query must not falsely prune valid document")
    }

    func testEmptyBodyTitleHitsAndNotesKiwiLemmatizationWorkConsistently() async throws {
        let root = try temporaryProjectRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)

        let emptyExactStub = WritingDocument(
            id: WritingDocumentID(),
            title: "달리다 초고",
            body: "",
            kind: .manuscript
        )
        let emptyInflectedStub = WritingDocument(
            id: WritingDocumentID(),
            title: "어둠 속을 달렸다",
            body: "",
            kind: .manuscript
        )
        let notesDoc = WritingDocument(
            id: WritingDocumentID(),
            title: "등장인물 설정",
            body: "이 문서 본문에는 일반적인 배경 묘사만 적혀 있다.",
            kind: .note
        )
        let notesExcludeDoc = WritingDocument(
            id: WritingDocumentID(),
            title: "항구 메모",
            body: "조용한 항구 풍경 묘사.",
            kind: .note
        )
        let notesKeepDoc = WritingDocument(
            id: WritingDocumentID(),
            title: "항구 기록",
            body: "조용한 항구 풍경 묘사.",
            kind: .note
        )

        var project = WritingProject(
            id: WritingProjectID(),
            title: "빈 본문 및 메모 표제어 회귀",
            mode: .fiction,
            documents: [emptyExactStub, emptyInflectedStub, notesDoc, notesExcludeDoc, notesKeepDoc]
        )
        project.userData[WriterDocumentData.key(for: notesDoc.id)] = try WriterDocumentData(
            documentID: notesDoc.id,
            characters: [CharacterCard(name: "서연", note: "어린 시절 바닷가를 매일 힘껏 달렸다.")]
        ).encoded()
        project.userData[WriterDocumentData.key(for: notesExcludeDoc.id)] = try WriterDocumentData(
            documentID: notesExcludeDoc.id,
            characters: [CharacterCard(name: "선원", note: "폭풍을 피해 밤새 달렸다.")]
        ).encoded()
        project.userData[WriterDocumentData.key(for: notesKeepDoc.id)] = try WriterDocumentData(
            documentID: notesKeepDoc.id,
            characters: [CharacterCard(name: "등대지기", note: "항상 자리를 지킨다.")]
        ).encoded()
        try await store.save(project)
        let index = ProjectSourceIndex(store: store)

        // Empty-body title matches (both exact "달리다 초고" and inflected "어둠 속을 달렸다") AND inflected notes match ("달렸다")
        // must all be returned
        let page = try await SourceSearch.search(
            query: "달리다",
            in: project,
            origin: notesDoc.id,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, limit: 20),
            index: index
        )
        let matchedDocIDs = Set(page.hits.map(\.documentID))
        XCTAssertTrue(matchedDocIDs.contains(emptyExactStub.id), "Empty-body exact title hit must not be dropped")
        XCTAssertTrue(
            matchedDocIDs.contains(emptyInflectedStub.id),
            "Empty-body inflected title hit must not be dropped"
        )
        XCTAssertTrue(
            matchedDocIDs.contains(notesDoc.id),
            "Inflected Korean term in character notes must match via Kiwi lemmas"
        )

        // Empty-body title hit must still have valid snippet & title highlight
        let emptyHit = try XCTUnwrap(page.hits.first { $0.documentID == emptyExactStub.id })
        XCTAssertEqual(emptyHit.reason, .title)
        XCTAssertFalse(emptyHit.snippet.isEmpty)
        XCTAssertFalse(emptyHit.highlightRanges.isEmpty)

        // Lemmatized negation ("항구 -달리다") must also exclude notesExcludeDoc whose notes contain inflected "달렸다"
        let negNotesPage = try await SourceSearch.search(
            query: "항구 -달리다",
            in: project,
            origin: notesDoc.id,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, limit: 20),
            index: index
        )
        let negDocIDs = Set(negNotesPage.hits.map(\.documentID))
        XCTAssertFalse(negDocIDs.contains(notesExcludeDoc.id), "Negated inflected term in notes must exclude document")
        XCTAssertTrue(negDocIDs.contains(notesKeepDoc.id))
    }

    // MARK: - 9. Paginated Search Session Cache & Deferred Snippet Materialization (#370)

    func testPaginatedSourceSearchReusesCachedRankedSessionAndDefersSnippetMaterialization() async throws {
        let root = try temporaryProjectRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)

        var docs: [WritingDocument] = []
        for idx in 0 ..< 26 {
            var lines = ["# 제\(idx + 1)장"]
            for lineIdx in 0 ..< 12 {
                lines.append("장면 \(idx + 1)-\(lineIdx + 1): 오래된 은빛 나침반이 조용히 북쪽을 가리켰다.")
            }
            docs.append(WritingDocument(
                id: WritingDocumentID(),
                title: "제\(idx + 1)장 여정",
                body: lines.joined(separator: "\n"),
                kind: .manuscript
            ))
        }
        var project = WritingProject(
            id: WritingProjectID(),
            title: "페이지네이션 캐시 검증",
            mode: .fiction,
            documents: docs
        )
        try await store.save(project)

        let index = ProjectSourceIndex(store: store)
        let origin = docs[0].id

        // Page 1: 1 session cache miss, materializes ONLY 20 hits (not all 312).
        let page1 = try await SourceSearch.search(
            query: "나침반",
            in: project,
            origin: origin,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, offset: 0, limit: 20),
            index: index
        )
        XCTAssertEqual(page1.totalCount, 312)
        XCTAssertEqual(page1.hits.count, 20)
        XCTAssertEqual(page1.materializedHitCount, 20)
        XCTAssertTrue(page1.hasMore)
        let missesAfterPage1 = await index.searchSessionCacheMissCount
        let hitsAfterPage1 = await index.searchSessionCacheHitCount
        XCTAssertEqual(missesAfterPage1, 1)
        XCTAssertEqual(hitsAfterPage1, 0)

        // Pages 2 and 3 reuse the cached ranked session (0 misses, 2 hits, 0 re-prepared docs).
        let page2 = try await SourceSearch.search(
            query: "나침반",
            in: project,
            origin: origin,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, offset: 20, limit: 20),
            index: index
        )
        let page3 = try await SourceSearch.search(
            query: "나침반",
            in: project,
            origin: origin,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, offset: 40, limit: 20),
            index: index
        )
        XCTAssertEqual(page2.hits.count, 20)
        XCTAssertEqual(page2.materializedHitCount, 20)
        XCTAssertEqual(page3.hits.count, 20)
        XCTAssertEqual(page3.materializedHitCount, 20)
        let missesAfterPage3 = await index.searchSessionCacheMissCount
        let hitsAfterPage3 = await index.searchSessionCacheHitCount
        let preparedOnCacheHit = await index.lastPreparedDocumentCount
        XCTAssertEqual(missesAfterPage3, 1)
        XCTAssertEqual(hitsAfterPage3, 2)
        XCTAssertEqual(preparedOnCacheHit, 0)

        // Exact parity with unindexed/fresh pagination across all three pages.
        let unindexed1 = try SourceSearch.search(
            query: "나침반",
            in: project,
            origin: origin,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, offset: 0, limit: 20)
        )
        let unindexed2 = try SourceSearch.search(
            query: "나침반",
            in: project,
            origin: origin,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, offset: 20, limit: 20)
        )
        let unindexed3 = try SourceSearch.search(
            query: "나침반",
            in: project,
            origin: origin,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, offset: 40, limit: 20)
        )
        XCTAssertEqual(page1.hits.map(\.id), unindexed1.hits.map(\.id))
        XCTAssertEqual(page2.hits.map(\.id), unindexed2.hits.map(\.id))
        XCTAssertEqual(page3.hits.map(\.id), unindexed3.hits.map(\.id))

        // Editing 1 document invalidates the cached session and reflects the new hit immediately.
        project.documents[0].body += "\n추가 장면: 나침반이 한번 더 빛났다."
        let afterEdit = try await SourceSearch.search(
            query: "나침반",
            in: project,
            origin: origin,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, offset: 0, limit: 20),
            index: index
        )
        XCTAssertEqual(afterEdit.totalCount, 313)
        let missesAfterEdit = await index.searchSessionCacheMissCount
        let preparedAfterEdit = await index.lastPreparedDocumentCount
        XCTAssertEqual(missesAfterEdit, 2)
        XCTAssertEqual(preparedAfterEdit, 1)

        // releaseMemory() clears cached ranked sessions cleanly.
        await index.releaseMemory()
        _ = try await SourceSearch.search(
            query: "나침반",
            in: project,
            origin: origin,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, offset: 0, limit: 20),
            index: index
        )
        let missesAfterRelease = await index.searchSessionCacheMissCount
        XCTAssertEqual(missesAfterRelease, 3)
    }

    func testProjectSearchPaginationCollapsesDocumentsBeforeMaterializingPageSnippets() async throws {
        let root = try temporaryProjectRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)

        var docs: [WritingDocument] = []
        for idx in 0 ..< 40 {
            let repeated = String(repeating: "항구의 오래된 유물 조각을 조사했다.\n", count: 8)
            docs.append(WritingDocument(
                id: WritingDocumentID(),
                title: idx == 39 ? "유물 핵심 기록" : "기록 \(idx + 1)",
                body: repeated,
                kind: .manuscript
            ))
        }
        let project = WritingProject(
            id: WritingProjectID(),
            title: "문서 단위 페이지네이션",
            mode: .fiction,
            documents: docs
        )
        try await store.save(project)

        let index = ProjectSourceIndex(store: store)

        let fullOracle = try await ProjectSearch.search(
            query: "유물",
            in: project,
            offset: 0,
            limit: 50,
            index: index
        )
        XCTAssertEqual(fullOracle.totalCount, 40)
        XCTAssertEqual(fullOracle.results.first?.documentID, docs[39].id)
        let missesAfterOracle = await index.searchSessionCacheMissCount
        XCTAssertEqual(missesAfterOracle, 1)

        // Request 10-doc slices; session cache hits AND only 10 snippets materialize per page (out of 320 total
        // occurrences).
        let page1 = try await ProjectSearch.search(
            query: "유물",
            in: project,
            offset: 0,
            limit: 10,
            index: index
        )
        let page2 = try await ProjectSearch.search(
            query: "유물",
            in: project,
            offset: 10,
            limit: 10,
            index: index
        )
        XCTAssertEqual(page1.totalCount, 40)
        XCTAssertEqual(page1.results.count, 10)
        XCTAssertEqual(page1.materializedResultCount, 10)
        XCTAssertTrue(page1.hasMore)
        XCTAssertEqual(page2.results.count, 10)
        XCTAssertEqual(page2.materializedResultCount, 10)
        XCTAssertEqual(page1.results.map(\.documentID), Array(fullOracle.results[0 ..< 10]).map(\.documentID))
        XCTAssertEqual(page2.results.map(\.documentID), Array(fullOracle.results[10 ..< 20]).map(\.documentID))

        let hitsAfterPages = await index.searchSessionCacheHitCount
        XCTAssertEqual(hitsAfterPages, 2)
    }

    // MARK: - 10. Pagination Boundary Safety: limit<=0 & Int.max Overflow (#374)

    func testSearchZeroLimitAndNegativeOffsetExitEarlyWithoutLooping() async throws {
        let root = try temporaryProjectRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)

        let docs = [
            WritingDocument(id: WritingDocumentID(), title: "1장", body: "나침반이 북쪽을 가리켰다. 나침반을 잡았다.", kind: .manuscript),
            WritingDocument(id: WritingDocumentID(), title: "2장", body: "낡은 나침반이 반짝였다.", kind: .manuscript)
        ]
        let project = WritingProject(id: WritingProjectID(), title: "경계 검증", mode: .fiction, documents: docs)
        try await store.save(project)
        let index = ProjectSourceIndex(store: store)

        // Sync limit: 0 must not return hasMore: true or self-pointing nextOffset == 0
        let syncZero = try SourceSearch.search(
            query: "나침반",
            in: project,
            origin: docs[0].id,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, offset: 0, limit: 0)
        )
        XCTAssertTrue(syncZero.hits.isEmpty)
        XCTAssertEqual(syncZero.totalCount, 0)
        XCTAssertFalse(syncZero.hasMore)
        XCTAssertNil(syncZero.nextOffset)
        XCTAssertEqual(syncZero.materializedHitCount, 0)

        // Indexed async limit: 0 and negative offset must exit BEFORE ranking / cache miss
        let asyncZero = try await SourceSearch.search(
            query: "나침반",
            in: project,
            origin: docs[0].id,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, offset: 0, limit: 0),
            index: index
        )
        XCTAssertTrue(asyncZero.hits.isEmpty)
        XCTAssertEqual(asyncZero.totalCount, 0)
        XCTAssertFalse(asyncZero.hasMore)
        XCTAssertNil(asyncZero.nextOffset)
        let missesAfterZero = await index.searchSessionCacheMissCount
        XCTAssertEqual(missesAfterZero, 0, "Invalid limit: 0 must exit before building/caching ranked session")

        let asyncNeg = try await SourceSearch.search(
            query: "나침반",
            in: project,
            origin: docs[0].id,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, offset: -5, limit: 10),
            index: index
        )
        XCTAssertTrue(asyncNeg.hits.isEmpty)
        XCTAssertFalse(asyncNeg.hasMore)
        XCTAssertNil(asyncNeg.nextOffset)
        let missesAfterNeg = await index.searchSessionCacheMissCount
        XCTAssertEqual(missesAfterNeg, 0, "Invalid negative offset must exit before building/caching ranked session")

        // Defensive nextOffset invariant even on synthetic empty page with hasMore: true
        let synthetic = SourceSearchPage(
            query: SearchQueryParser.parse("나침반"),
            hits: [],
            offset: 0,
            limit: 0,
            totalCount: 3,
            hasMore: true,
            usedIndex: false,
            usedLemmatization: false
        )
        XCTAssertNil(synthetic.nextOffset)
        let syntheticProject = ProjectSearchPage(
            query: SearchQueryParser.parse("나침반"),
            results: [],
            offset: 0,
            limit: 0,
            totalCount: 2,
            hasMore: true,
            usedIndex: false,
            usedLemmatization: false
        )
        XCTAssertNil(syntheticProject.nextOffset)
    }

    func testSearchPositiveOffsetWithIntMaxLimitDoesNotOverflow() async throws {
        let root = try temporaryProjectRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)

        let docs = [
            WritingDocument(id: WritingDocumentID(), title: "1장", body: "나침반 하나, 나침반 둘, 나침반 셋.", kind: .manuscript),
            WritingDocument(id: WritingDocumentID(), title: "2장", body: "나침반 넷.", kind: .manuscript)
        ]
        let project = WritingProject(id: WritingProjectID(), title: "오버플로 검증", mode: .fiction, documents: docs)
        try await store.save(project)
        let index = ProjectSourceIndex(store: store)

        let syncOverflowSafe = try SourceSearch.search(
            query: "나침반",
            in: project,
            origin: docs[0].id,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, offset: 1, limit: Int.max)
        )
        XCTAssertEqual(syncOverflowSafe.totalCount, 4)
        XCTAssertEqual(syncOverflowSafe.hits.count, 3)
        XCTAssertFalse(syncOverflowSafe.hasMore)
        XCTAssertNil(syncOverflowSafe.nextOffset)

        let asyncOverflowSafe = try await SourceSearch.search(
            query: "나침반",
            in: project,
            origin: docs[0].id,
            cursor: 0,
            options: SourceSearchOptions(scope: .project, offset: 2, limit: Int.max),
            index: index
        )
        XCTAssertEqual(asyncOverflowSafe.totalCount, 4)
        XCTAssertEqual(asyncOverflowSafe.hits.count, 2)
        XCTAssertFalse(asyncOverflowSafe.hasMore)
        XCTAssertNil(asyncOverflowSafe.nextOffset)

        let projectOverflowSafe = try await ProjectSearch.search(
            query: "나침반",
            in: project,
            offset: 1,
            limit: Int.max,
            index: index
        )
        XCTAssertEqual(projectOverflowSafe.totalCount, 2)
        XCTAssertEqual(projectOverflowSafe.results.count, 1)
        XCTAssertFalse(projectOverflowSafe.hasMore)
        XCTAssertNil(projectOverflowSafe.nextOffset)
    }

    // MARK: - SQLite Helpers

    private func executeSQLite(at url: URL, _ body: (OpaquePointer) throws -> Void) throws {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
        defer { sqlite3_close(handle) }
        try body(try XCTUnwrap(handle))
    }

    private func exec(_ db: OpaquePointer, _ sql: String) throws {
        let code = sqlite3_exec(db, sql, nil, nil, nil)
        guard code == SQLITE_OK else {
            throw NSError(domain: "SQLiteTest", code: Int(code), userInfo: [
                NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))
            ])
        }
    }

    private func scalarInt(_ db: OpaquePointer, _ sql: String) throws -> Int {
        var stmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, sql, -1, &stmt, nil), SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_ROW)
        return Int(sqlite3_column_int64(stmt, 0))
    }
}
