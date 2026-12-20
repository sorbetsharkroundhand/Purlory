import Foundation
import PurloryCore
import PurloryIntelligence

/// Deterministic offline Korean search latency & inflection recall benchmark (no LLM weights required).
enum SearchBenchmark {
    struct Metrics: Codable {
        let documentCount: Int
        let totalUTF16Chars: Int
        let coldIndexMS: Double
        let warmQueryMedianMS: Double
        let warmQueryP95MS: Double
        let incrementalReindexMS: Double
        let paginationTotalHits: Int
        let paginationPages: Int
        let paginationUniqueHits: Int
        let paginationTotalMS: Double
        let inflectionRecallMatched: Int
        let inflectionRecallExpected: Int
        let inflectionRecallRate: Double
        let rankingTitleFirstPassed: Bool
    }

    static func run(documentCount: Int, runs: Int) async -> Bool {
        let docsCount = max(6, documentCount)
        let queryRuns = max(3, runs)
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("purlory-search-bench-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        do {
            try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
            let store = ProjectStore(root: tempRoot)
            var project = buildSyntheticNovel(documentCount: docsCount)
            try await store.save(project)

            let origin = project.documents[0].id
            let totalUTF16 = project.documents.reduce(0) { $0 + $1.body.utf16.count }
            let index = ProjectSourceIndex(store: store)

            // 1. Cold Dual-FTS5 + Kiwi index build
            let coldStart = ContinuousClock.now
            _ = try await SourceSearch.search(
                query: "달리다",
                in: project,
                origin: origin,
                cursor: 0,
                options: SourceSearchOptions(scope: .project, offset: 0, limit: 50),
                index: index
            )
            let coldMS = milliseconds(since: coldStart)

            // 2. Korean inflection recall suite
            let recallCases: [(query: String, expectedSubstrings: [String])] = [
                ("달리다", ["달렸", "달리고", "달리는"]),
                ("걷다", ["걸었", "걸으며"]),
                ("예쁘다", ["예뻤", "예쁜"]),
                ("공부하다", ["공부했", "공부하는"]),
                ("항구", ["항구"]),
                ("도망", ["도망"])
            ]
            var recallMatched = 0
            var recallExpected = 0
            for testCase in recallCases {
                let page = try await SourceSearch.search(
                    query: testCase.query,
                    in: project,
                    origin: origin,
                    cursor: 0,
                    options: SourceSearchOptions(scope: .project, offset: 0, limit: 100),
                    index: index
                )
                let matchedTexts = page.hits.map(\.matchedText)
                for expected in testCase.expectedSubstrings {
                    recallExpected += 1
                    if matchedTexts.contains(where: { $0.contains(expected) }) {
                        recallMatched += 1
                    }
                }
            }
            let recallRate = recallExpected > 0 ? Double(recallMatched) / Double(recallExpected) : 0

            // 3. BM25 title > scene heading > body ranking verification
            let rankPage = try await SourceSearch.search(
                query: "등대",
                in: project,
                origin: origin,
                cursor: 0,
                options: SourceSearchOptions(scope: .project, offset: 0, limit: 20),
                index: index
            )
            let titleDocID = project.documents[docsCount - 1].id
            let rankingTitleFirstPassed = rankPage.hits.first?.documentID == titleDocID

            // 4. Warm query latency across mixed Korean inflection, 2-char, exact phrase, negation, and scoped filters
            let benchQueries = [
                "달리다",
                "항구",
                "\"차가운 바람\" -폭풍",
                "바람 tag:추격",
                "달리다 scene:부두",
                "등대"
            ]
            var latencies: [Double] = []
            latencies.reserveCapacity(benchQueries.count * queryRuns)
            for _ in 0 ..< queryRuns {
                for query in benchQueries {
                    let start = ContinuousClock.now
                    _ = try await SourceSearch.search(
                        query: query,
                        in: project,
                        origin: origin,
                        cursor: 0,
                        options: SourceSearchOptions(scope: .project, offset: 0, limit: 50),
                        index: index
                    )
                    latencies.append(milliseconds(since: start))
                }
            }
            latencies.sort()
            let medianMS = percentile(latencies, p: 0.50)
            let p95MS = percentile(latencies, p: 0.95)

            // 5. Incremental single-document edit re-index latency
            project.documents[0].body += "\n새로운 장면에서 주인공은 다시 힘껏 달렸다."
            let incStart = ContinuousClock.now
            _ = try await SourceSearch.search(
                query: "달리다",
                in: project,
                origin: origin,
                cursor: 0,
                options: SourceSearchOptions(scope: .project, offset: 0, limit: 50),
                index: index
            )
            let incrementalMS = milliseconds(since: incStart)

            // 6. Deterministic pagination past 250+ hits
            let pageStart = ContinuousClock.now
            var collectedIDs: [String] = []
            var offset = 0
            var pageCount = 0
            var reportedTotal = 0
            while true {
                let page = try await SourceSearch.search(
                    query: "나침반",
                    in: project,
                    origin: origin,
                    cursor: 0,
                    options: SourceSearchOptions(scope: .project, offset: offset, limit: 50),
                    index: index
                )
                reportedTotal = page.totalCount
                collectedIDs.append(contentsOf: page.hits.map(\.id))
                pageCount += 1
                guard page.hasMore, let next = page.nextOffset else { break }
                offset = next
            }
            let paginationMS = milliseconds(since: pageStart)
            let uniqueCount = Set(collectedIDs).count

            let metrics = Metrics(
                documentCount: docsCount,
                totalUTF16Chars: totalUTF16,
                coldIndexMS: round2(coldMS),
                warmQueryMedianMS: round2(medianMS),
                warmQueryP95MS: round2(p95MS),
                incrementalReindexMS: round2(incrementalMS),
                paginationTotalHits: reportedTotal,
                paginationPages: pageCount,
                paginationUniqueHits: uniqueCount,
                paginationTotalMS: round2(paginationMS),
                inflectionRecallMatched: recallMatched,
                inflectionRecallExpected: recallExpected,
                inflectionRecallRate: round2(recallRate * 100),
                rankingTitleFirstPassed: rankingTitleFirstPassed
            )

            print("== PurloryBench Korean Search Overhaul (#322) ==")
            print("Corpus            : \(metrics.documentCount) docs · \(metrics.totalUTF16Chars) UTF-16 chars")
            print(String(format: "Cold Dual Index   : %.2f ms", metrics.coldIndexMS))
            print(String(format: "Incremental Edit  : %.2f ms (1 modified doc)", metrics.incrementalReindexMS))
            print(String(format: "Warm Query Latency: median %.2f ms · p95 %.2f ms (%d queries)",
                         metrics.warmQueryMedianMS, metrics.warmQueryP95MS, latencies.count))
            print(String(format: "Inflection Recall : %.1f%% (%d/%d)",
                         metrics.inflectionRecallRate, metrics.inflectionRecallMatched,
                         metrics.inflectionRecallExpected))
            print("BM25 Title Rank   : \(metrics.rankingTitleFirstPassed ? "PASS" : "FAIL")")
            print(String(format: "Pagination (>200) : %d hits (%d unique) across %d pages in %.2f ms",
                         metrics.paginationTotalHits, metrics.paginationUniqueHits, metrics.paginationPages,
                         metrics.paginationTotalMS))

            return metrics.inflectionRecallMatched == metrics.inflectionRecallExpected
                && metrics.rankingTitleFirstPassed
                && metrics.paginationTotalHits > 200
                && metrics.paginationUniqueHits == metrics.paginationTotalHits
        } catch {
            print("Search benchmark failed: \(error)")
            return false
        }
    }

    private static func buildSyntheticNovel(documentCount: Int) -> WritingProject {
        var documents: [WritingDocument] = []
        documents.reserveCapacity(documentCount)

        for i in 0 ..< documentCount {
            if i == documentCount - 1 {
                // Dedicated title-match document placed LAST in document order to prove BM25 title > body ranking
                documents.append(WritingDocument(
                    id: WritingDocumentID(),
                    title: "등대의 비밀 기록",
                    body: "# 종장\n## 등대지기\n오래된 일지에는 바다와 별의 기록이 남아 있었다.\n" +
                        String(repeating: "고요한 밤바다 위로 물결이 잔잔하게 퍼져 나갔다. ", count: 20),
                    kind: .manuscript
                ))
                continue
            }

            var paragraphs: [String] = ["# 제\(i + 1)장"]
            if i % 3 == 0 {
                paragraphs.append("## 부두의 밤")
                paragraphs.append("민준은 차가운 바람을 맞으며 항구 골목을 필사적으로 달렸다. 잠시 숨을 고른 뒤 다시 달리고 또 달리는 발소리가 어둠 속에 울렸다. #추격")
            } else if i % 3 == 1 {
                paragraphs.append("## 해변 산책")
                paragraphs
                    .append("서연은 차가운 바람과 폭풍이 몰아치기 전 해변을 오래 걸었다. 파도 소리를 들으며 천천히 걸으며 노을이 정말 예뻤다고 생각했다. 예쁜 조개껍질을 주웠다. #회상")
            } else {
                paragraphs.append("## 도서관 기록실")
                paragraphs
                    .append("그들은 도서관에서 밤늦게까지 고문서를 공부했다. 매일 열심히 공부하는 동안 옛 항구에서 도망쳤던 선원의 흔적을 찾았고 멀리 등대 불빛을 떠올렸다. #단서")
            }

            // Guarantee >250 total occurrences of "나침반" across the corpus for pagination verification
            let compassLines = max(12, (280 / max(1, documentCount - 1)) + 2)
            for line in 0 ..< compassLines {
                paragraphs.append("장면 \(i + 1)-\(line + 1): 오래된 은빛 나침반이 조용히 북쪽을 가리키며 어둠 속에서 흔들렸다.")
            }

            documents.append(WritingDocument(
                id: WritingDocumentID(),
                title: "제\(i + 1)장 여정",
                body: paragraphs.joined(separator: "\n"),
                kind: .manuscript
            ))
        }

        return WritingProject(
            id: WritingProjectID(),
            title: "PurloryBench Synthetic Korean Novel",
            mode: .fiction,
            documents: documents
        )
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let elapsed = start.duration(to: .now)
        return Double(elapsed.components.seconds) * 1000.0
            + Double(elapsed.components.attoseconds) / 1e15
    }

    private static func percentile(_ sorted: [Double], p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let idx = min(sorted.count - 1, max(0, Int(Double(sorted.count - 1) * p)))
        return sorted[idx]
    }

    private static func round2(_ value: Double) -> Double {
        (value * 100).rounded() / 100
    }
}
