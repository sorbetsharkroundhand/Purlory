import CryptoKit
import Foundation
import PurloryDocumentEngine
import PurloryFoundation
import PurloryIntelligence

struct StoryMapProjection: Equatable {
    enum Order: String, CaseIterable { case manuscript, chronology }
    enum Kind { case scene, event }
    struct Row: Equatable, Identifiable {
        let id: String
        let kind: Kind
        let title: String
        let sceneID: String
        let sourceRange: Range<Int>
        let evidence: EvidenceAnchor
        let characterIDs: Set<UUID>
        let threadIDs: Set<String>
        let laneSlots: [Int]
        let progressRatio: Double
        let lengthRatio: Double
        let eventCount: Int

        init(
            id: String,
            kind: Kind,
            title: String,
            sceneID: String,
            sourceRange: Range<Int>,
            evidence: EvidenceAnchor,
            characterIDs: Set<UUID>,
            threadIDs: Set<String>,
            laneSlots: [Int],
            progressRatio: Double = 0,
            lengthRatio: Double = 0,
            eventCount: Int = 0
        ) {
            self.id = id
            self.kind = kind
            self.title = title
            self.sceneID = sceneID
            self.sourceRange = sourceRange
            self.evidence = evidence
            self.characterIDs = characterIDs
            self.threadIDs = threadIDs
            self.laneSlots = laneSlots
            self.progressRatio = progressRatio
            self.lengthRatio = lengthRatio
            self.eventCount = eventCount
        }
    }

    struct Character: Equatable, Identifiable { let id: UUID
        let title: String
    }

    struct Thread: Equatable, Identifiable { let id: String
        let title: String
        let slot: Int
    }

    let revision: String
    let sourceLength: Int
    let scenes: [Row]
    let rows: [Row]
    let characters: [Character]
    let threads: [Thread]
    static func build(_ document: ProjectDocumentSnapshot, knowledge: KnowledgeSnapshot? = nil,
                      knowledgeOrigin: ProjectRuntimeIdentity? = nil, order: Order = .manuscript) async throws -> Self {
        try Task.checkCancellation()
        let revision = SHA256.hash(data: Data(document.body.utf8)).map { String(format: "%02x", $0) }.joined()
        let length = document.body.utf16.count
        func result(scenes: [Row], rows: [Row], characters: [Character] = [], threads: [Thread] = []) -> Self {
            .init(
                revision: revision,
                sourceLength: length,
                scenes: scenes,
                rows: rows,
                characters: characters,
                threads: threads
            )
        }
        guard document.mode == .fiction, document.kind == .manuscript else { return result(scenes: [], rows: []) }
        let scope = StoryMemoryScope.project(
            projectID: document.identity.key.projectID,
            documentID: document.identity.key.documentID
        )
        let verified = knowledge.flatMap { value -> KnowledgeSnapshot? in
            guard knowledgeOrigin == document.identity, value.entryID == scope.documentID.rawValue,
                  let original = value.storyKnowledge, original.scope == scope,
                  original.sourceRevision == revision, original.sourceLength == length else { return nil }
            return value
        }
        let outline = verified?.outline ?? DocumentOutline.parse(document.body)
        let text = document.body as NSString
        let denominator = Double(max(1, length))
        var scenes: [Row] = []
        for (index, scene) in outline.scenes.enumerated() {
            if index.isMultiple(of: 32) { await Task.yield()
                try Task.checkCancellation()
            }
            let range = scene.utf16Range
            guard range.lowerBound >= 0, range.upperBound <= length, !range.isEmpty else { continue }
            let source = text.substring(with: NSRange(location: range.lowerBound, length: range.count))
            guard DocumentOutline.stableHash(source) == scene.contentHash else { continue }
            var quote = "", count = 0
            for scalar in source.unicodeScalars {
                guard count + scalar.utf16.count <= 256 else { break }
                quote.unicodeScalars.append(scalar)
                count += scalar.utf16.count
                if scalar == "\n" { break }
            }
            guard !quote.isEmpty else { continue }
            let id = "scene:\(range.lowerBound)",
                path = scene.headingPath.filter { !$0.isEmpty }.joined(separator: " › ")
            let meta = verified?.sceneMetaByHash[scene.contentHash]
            let writerTitle = meta?.titleUserEdited == true ? meta?.title : nil
            let title = writerTitle.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
                ?? (path.isEmpty ? "장면 \(index + 1)" : path)
            scenes.append(.init(id: id, kind: .scene, title: title,
                                sceneID: id, sourceRange: range,
                                evidence: .init(
                                    documentID: scope.documentID,
                                    quote: quote,
                                    utf16Hint: range.lowerBound
                                ),
                                characterIDs: [], threadIDs: [], laneSlots: [],
                                progressRatio: Double(range.lowerBound) / denominator,
                                lengthRatio: Double(range.count) / denominator,
                                eventCount: 0))
        }
        guard let verified, verified.canonicalEvents.count + outline.scenes.count <= 8192,
              verified.plotThreads.count <= 128,
              verified.canonicalEvents.reduce(0, { $0 + $1.perspectives.count }) <= 8192,
              verified.segmentsByScene.values.reduce(0, { $0 + $1.count }) <= 8192,
              verified.plotThreads.reduce(0, { $0 + $1.memberKeys.count }) <= 65536,
              Set(outline.scenes.map(\.contentHash)).count == outline.scenes.count else {
            return result(scenes: scenes, rows: scenes)
        }
        let byStart = Dictionary(uniqueKeysWithValues: scenes.map { ($0.sourceRange.lowerBound, $0) })
        let sourceByHash = Dictionary(uniqueKeysWithValues: outline.scenes.map { ($0.contentHash, $0.utf16Range) })
        let expanded = Set(outline.scenes.map { $0.contentHash + "-minor" })
        let graph = order == .manuscript ? GraphRow.flowRows(from: verified, expandedMinors: expanded) : GraphRow
            .chronoRows(from: verified)
        var mapped: [(GraphRow, Row)] = []
        var eventCountsBySceneID: [String: Int] = [:]
        for (index, row) in graph.enumerated() {
            if index.isMultiple(of: 32) { await Task.yield()
                try Task.checkCancellation()
            }
            switch row {
            case .sceneMarker(let info):
                if let scene = byStart[info.start] { mapped.append((row, scene)) }
            case .event(_, let event, _):
                guard let bounds = sourceByHash[event.sceneHash], let scene = byStart[bounds.lowerBound],
                      let quote = event.quote, !quote.isEmpty, quote.utf16.count <= 1024,
                      let original = SourceAnchor.uniqueOriginalRange(
                          for: quote,
                          in: document.body,
                          within: NSRange(location: bounds.lowerBound, length: bounds.count)
                      ) else { continue }
                let eventRange = original.location ..< (original.location + original.length)
                eventCountsBySceneID[scene.id, default: 0] += 1
                mapped.append((row, .init(id: "event:" + event.canonicalKey, kind: .event,
                                          title: event.summary, sceneID: scene.id, sourceRange: eventRange,
                                          evidence: .init(
                                              documentID: scope.documentID,
                                              quote: quote,
                                              utf16Hint: original.location
                                          ),
                                          characterIDs: Set(event.participants),
                                          threadIDs: Set(verified.threadIDsByEvent[event.canonicalKey] ?? []),
                                          laneSlots: [],
                                          progressRatio: Double(eventRange.lowerBound) / denominator,
                                          lengthRatio: Double(eventRange.count) / denominator,
                                          eventCount: 1)))
            default: break
            }
        }
        try Task.checkCancellation()
        scenes = scenes.map { scene in
            .init(id: scene.id, kind: scene.kind, title: scene.title, sceneID: scene.sceneID,
                  sourceRange: scene.sourceRange, evidence: scene.evidence,
                  characterIDs: scene.characterIDs, threadIDs: scene.threadIDs, laneSlots: scene.laneSlots,
                  progressRatio: scene.progressRatio, lengthRatio: scene.lengthRatio,
                  eventCount: eventCountsBySceneID[scene.id, default: 0])
        }
        let layout = ThreadGraphLayout.compute(rows: mapped.map { $0.0 }, threads: verified.plotThreads)
        let rows = mapped.map { graphRow, row -> Row in
            guard let key = graphRow.eventKey else {
                return .init(id: row.id, kind: row.kind, title: row.title, sceneID: row.sceneID,
                             sourceRange: row.sourceRange, evidence: row.evidence,
                             characterIDs: row.characterIDs, threadIDs: row.threadIDs, laneSlots: row.laneSlots,
                             progressRatio: row.progressRatio, lengthRatio: row.lengthRatio,
                             eventCount: eventCountsBySceneID[row.sceneID, default: 0])
            }
            return .init(
                id: row.id,
                kind: row.kind,
                title: row.title,
                sceneID: row.sceneID,
                sourceRange: row.sourceRange,
                evidence: row.evidence,
                characterIDs: row.characterIDs,
                threadIDs: row.threadIDs,
                laneSlots: layout.nodes[key]?.laneSlots ?? [],
                progressRatio: row.progressRatio,
                lengthRatio: row.lengthRatio,
                eventCount: row.eventCount
            )
        }
        let participants = rows.reduce(into: Set<UUID>()) { $0.formUnion($1.characterIDs) }
        try Task.checkCancellation()
        return result(scenes: scenes, rows: rows.contains(where: { $0.kind == .event }) ? rows : scenes,
                      characters: verified.characters.filter { participants.contains($0.id) }.map { .init(
                          id: $0.id,
                          title: $0.name
                      ) },
                      threads: layout.lanes.map { .init(id: $0.thread.id, title: $0.thread.title, slot: $0.slot) })
    }

    func filtered(threadID: String?, characterID: UUID?) -> [Row] {
        guard threadID != nil || characterID != nil else { return rows }
        let events = rows.filter { row in
            row.kind == .event && (threadID.map { row.threadIDs.contains($0) } ?? true)
                && (characterID.map { row.characterIDs.contains($0) } ?? true)
        }
        let ids = Set(events.map(\.id)), visibleScenes = Set(events.map(\.sceneID))
        return rows.filter { ids.contains($0.id) || ($0.kind == .scene && visibleScenes.contains($0.sceneID)) }
    }

    func currentScene(at offset: Int) -> Row? {
        guard offset >= 0, offset <= sourceLength else { return nil }
        var low = 0, high = scenes.count
        while low < high {
            let mid = low + (high - low) / 2
            if scenes[mid].sourceRange.lowerBound <= offset { low = mid + 1 } else { high = mid }
        }
        guard low > 0 else { return nil }
        let scene = scenes[low - 1]
        return offset < scene.sourceRange.upperBound || offset == sourceLength ? scene : nil
    }
}
