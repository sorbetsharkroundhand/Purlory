import AppKit
import PurloryDocumentEngine
import PurloryFoundation
import PurloryIntelligence
import SwiftUI

struct WorkspaceCharacterCards: View {
    @Bindable var session: ProjectSession
    @ObservedObject var requests: ProjectEditorRequests
    @Bindable var completion: CompletionController
    @Bindable var model: SpatialWorkspaceController
    var indexer: BackgroundIndexer?
    let theme: PurloryTheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @State private var hoveringFooter = false
    private var increaseContrast: Bool {
        colorSchemeContrast == .increased || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }

    private struct Record: Identifiable {
        let documentID: WritingDocumentID
        let card: CharacterCard
        var id: UUID {
            card.id
        }
    }

    private var records: [Record] {
        guard let project = session.projectPresentation else { return [] }
        var seen: Set<UUID> = []
        return project.documents.filter { !project.trashedDocumentIDs.contains($0.id) }.flatMap { document in
            let writer = try? WriterDocumentData.decode(
                project.userData[WriterDocumentData.key(for: document.id)],
                documentID: document.id
            )
            return (writer?.characters ?? []).filter { seen.insert($0.id).inserted }.map { Record(
                documentID: document.id,
                card: $0
            ) }
        }
    }

    private func knowledge(for documentID: WritingDocumentID) -> KnowledgeSnapshot? {
        guard let indexer, let snapshot = indexer.snapshot,
              snapshot.entryID == documentID.rawValue else { return nil }
        return snapshot
    }

    var body: some View {
        let allNames = Dictionary(uniqueKeysWithValues: records.map { ($0.card.id, $0.card.name) })
        let hasCandidates = indexer != nil
            && session.projectPresentation?.mode == .fiction
            && session.selectedDocumentID.map {
                indexer?.candidatesEntryID == $0.rawValue && indexer?.characterCandidates.isEmpty == false
            } == true
        return VStack(spacing: 0) {
            if records.isEmpty, !hasCandidates {
                VStack(spacing: 8) {
                    Image(systemName: "person.2")
                        .font(.system(size: 18, weight: .light))
                        .foregroundStyle(theme.inkC.opacity(theme.isDark ? 0.18 : 0.22))
                    Text("아직 등록한 인물이 없어요")
                        .purloryUIFont(11.5, .medium)
                        .foregroundStyle(theme.ink2C)
                    Text("아래 편집 버튼이나 주머니의 인물·작품 도구에서 추가할 수 있어요.")
                        .purloryUIFont(10.5)
                        .foregroundStyle(theme.workspaceMutedC)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 260)
                    Button {
                        model.selectTile(.characters)
                        model.pouchSection = .object
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "plus")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text("인물 추가")
                                .purloryUIFont(10.5, .medium)
                        }
                        .foregroundStyle(theme.ink2C)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(theme.chipC, in: Capsule())
                        .overlay(Capsule().strokeBorder(theme.sepStrongC, lineWidth: 0.5))
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)
                    .accessibilityIdentifier("purlory.characters.empty-add")
                }
                .padding(20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        if let indexer, session.projectPresentation?.mode == .fiction,
                           let selectedID = session.selectedDocumentID {
                            ProjectCandidateReviewList(
                                indexer: indexer,
                                session: session,
                                documentID: selectedID,
                                theme: theme
                            )
                        }
                        ForEach(records) { record in
                            let card = record.card
                            let snap = knowledge(for: record.documentID)
                            let understanding = snap
                                .map { CharacterSummarizer.understanding(of: card.id, snapshot: $0) } ?? []
                            let chronicle = snap.map { CharacterSummarizer.chronicle(of: card.id, snapshot: $0) } ?? []
                            let knowledgeLines = snap
                                .map { CharacterSummarizer.knowledgeLines(of: card.id, snapshot: $0) } ?? []
                            let relations = snap.map { CharacterSummarizer.relationLines(
                                of: card.id,
                                snapshot: $0,
                                names: allNames
                            ) } ?? []
                            let conversations = snap.map { CharacterSummarizer.conversationLines(
                                of: card,
                                snapshot: $0,
                                names: allNames
                            ) } ?? []
                            WorkspaceCompactCard(
                                model: model,
                                id: card.id.uuidString,
                                title: card.name.isEmpty ? "새 인물" : card.name,
                                term: card.name,
                                theme: theme,
                                initial: String(card.name.prefix(1)),
                                role: card.role ?? "",
                                sourceDocumentID: record.documentID
                            ) {
                                Text(card.note.isEmpty ? "아직 적은 소개가 없어요." : card.note).lineSpacing(5).fixedSize(
                                    horizontal: false,
                                    vertical: true
                                )
                                if card.hasNarrativeArc {
                                    DisclosureGroup("서사 동학 (동기·목표·갈등)") {
                                        VStack(alignment: .leading, spacing: 3) {
                                            ForEach(narrativeArcRows(for: card), id: \.label) { row in
                                                HStack(alignment: .top, spacing: 4) {
                                                    Text(row.label)
                                                        .purloryUIFont(9.5, .semibold)
                                                        .foregroundStyle(theme.novelC)
                                                    Text(row.value)
                                                        .purloryUIFont(10)
                                                        .foregroundStyle(theme.ink2C)
                                                        .fixedSize(horizontal: false, vertical: true)
                                                }
                                            }
                                        }.padding(.top, 2)
                                    }.purloryUIFont(10, .medium).foregroundStyle(theme.ink2C)
                                }
                                if !understanding.isEmpty {
                                    VStack(alignment: .leading, spacing: 3) {
                                        ForEach(understanding, id: \.self) { line in
                                            HStack(alignment: .top, spacing: 4) {
                                                Image(systemName: "sparkle").font(.system(size: 8.5))
                                                    .foregroundStyle(theme.novelC).padding(
                                                        .top,
                                                        2
                                                    )
                                                Text(line).purloryUIFont(10).foregroundStyle(theme.ink2C)
                                            }
                                        }
                                    }.padding(.top, 2)
                                }
                                if !chronicle.isEmpty {
                                    DisclosureGroup("연대기 (\(chronicle.count))") {
                                        VStack(alignment: .leading, spacing: 3) {
                                            ForEach(Array(chronicle.enumerated()), id: \.offset) { _, line in
                                                Text(line).purloryUIFont(10).foregroundStyle(theme.ink2C)
                                            }
                                        }.padding(.top, 2)
                                    }.purloryUIFont(10, .medium).foregroundStyle(theme.ink2C)
                                }
                                if !knowledgeLines.isEmpty {
                                    jumpableSection(
                                        "아는 것 (\(knowledgeLines.count))",
                                        items: knowledgeLines,
                                        documentID: record.documentID
                                    )
                                }
                                if !relations.isEmpty {
                                    jumpableSection(
                                        "관계 (\(relations.count))",
                                        items: relations,
                                        documentID: record.documentID
                                    )
                                }
                                if !conversations.isEmpty {
                                    jumpableSection(
                                        "대화 (\(conversations.count))",
                                        items: conversations,
                                        documentID: record.documentID
                                    )
                                }
                                HStack(alignment: .top, spacing: 4) {
                                    Text((card.traits ?? []).map { "#\($0)" }.joined(separator: "  "))
                                        .purloryUIFont(9.5).foregroundStyle(theme.workspaceMutedC)
                                    Spacer(minLength: 4)
                                    Button("편집") {
                                        session.selectDocument(record.documentID)
                                        model.selectTile(.characters)
                                        model.pouchSection = .object
                                    }.buttonStyle(.plain).purloryUIFont(10, .medium).foregroundStyle(theme.ink2C)
                                    if !card.name.isEmpty {
                                        Button("본문 이동 →") {
                                            if let reference = reference(for: record) {
                                                jump(reference)
                                            } else {
                                                requests.issueJump(documentID: record.documentID, query: card.name)
                                            }
                                        }.buttonStyle(.plain).purloryUIFont(10, .medium).foregroundStyle(theme.novelC)
                                    }
                                }
                            }
                            .contextMenu {
                                Button("인물 편집…") { session.selectDocument(record.documentID)
                                    model.selectTile(.characters)
                                    model.pouchSection = .object
                                }
                                Button("작품 정보 편집…") { model.selectTile(.characters)
                                    model.pouchSection = .object
                                }
                            }
                            .accessibilityAction(named: Text("인물 편집")) { session.selectDocument(record.documentID)
                                model.selectTile(.characters)
                                model.pouchSection = .object
                            }
                        }
                    }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Rectangle().fill(theme.sepC).frame(height: 0.5)
            HStack(spacing: 6) {
                Button {
                    model.selectTile(.characters)
                    model.pouchSection = .object
                } label: {
                    Label("인물·작품 편집", systemImage: "slider.horizontal.3").purloryUIFont(10.5, .medium)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(theme.ink2C)
                .accessibilityIdentifier("purlory.characters.edit-sheet")
                Spacer(minLength: 4)
                if let indexer, session.projectPresentation?.mode == .fiction {
                    ManualIndexButton(indexer: indexer, theme: theme)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 30)
            .contentShape(Rectangle())
            .opacity(hoveringFooter || increaseContrast ? 0.96 : 0.72)
            .onHover { hoveringFooter = $0 }
            .animation(WorkspaceHTMLStyle.animation(0.24), value: hoveringFooter)
        }
        .contextMenu { Button("작품 정보 편집…") { model.selectTile(.characters)
            model.pouchSection = .object
        } }
    }

    private func narrativeArcRows(for card: CharacterCard) -> [(label: String, value: String)] {
        let candidates: [(String, String?)] = [
            ("동기", card.motivation),
            ("목표", card.goal),
            ("갈등", card.conflict),
            ("변화", card.epiphany)
        ]
        return candidates.compactMap { label, raw in
            guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
                return nil
            }
            return (label: label, value: trimmed)
        }
    }

    private func jumpableSection(_ title: String, items: [(text: String, jump: String?)],
                                 documentID: WritingDocumentID) -> some View {
        DisclosureGroup(title) {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    if let query = item.jump {
                        Button {
                            jumpQuery(query, documentID: documentID)
                        } label: {
                            HStack(alignment: .top, spacing: 4) {
                                Text(item.text).purloryUIFont(10).foregroundStyle(theme.ink2C)
                                    .multilineTextAlignment(.leading)
                                Image(systemName: "arrow.up.forward").font(.system(size: 8))
                                    .foregroundStyle(theme.novelC)
                            }
                        }.buttonStyle(.plain)
                    } else {
                        Text(item.text).purloryUIFont(10).foregroundStyle(theme.ink2C)
                    }
                }
            }.padding(.top, 2)
        }.purloryUIFont(10, .medium).foregroundStyle(theme.ink2C)
    }

    private func jumpQuery(_ query: String, documentID: WritingDocumentID) {
        guard let project = session.activeProject,
              let doc = project.documents.first(where: { $0.id == documentID }) else { return }
        let resolved = SourceAnchor.resilientQuery(for: query, in: doc.body) ?? query
        if let ref = OriginalSourceReference.exact(
            EvidenceAnchor(documentID: documentID, quote: resolved),
            in: project
        ) {
            jump(ref)
        } else {
            requests.issueJump(documentID: documentID, query: resolved)
        }
    }

    private func reference(for record: Record) -> OriginalSourceReference? {
        guard let project = session.projectPresentation,
              let document = project.documents.first(where: { $0.id == record.documentID }),
              !record.card.name.isEmpty else { return nil }
        let source = document.body as NSString, name = source.range(of: record.card.name)
        guard name.location != NSNotFound else { return nil }
        let paragraph = source.paragraphRange(for: name)
        return .exact(
            .init(documentID: document.id, quote: source.substring(with: paragraph), utf16Hint: paragraph.location),
            in: project
        )
    }

    private func jump(_ reference: OriginalSourceReference) {
        let inspection = ProjectSourceInspection(session: session)
        if let token = inspection.capture() { requests.jump(
            to: reference,
            inspection: inspection,
            token: token,
            in: session
        ) }
    }
}

struct ProjectCandidateReviewList: View {
    @Bindable var indexer: BackgroundIndexer
    @Bindable var session: ProjectSession
    let documentID: WritingDocumentID
    let theme: PurloryTheme

    init(indexer: BackgroundIndexer, session: ProjectSession, documentID: WritingDocumentID, theme: PurloryTheme) {
        self.indexer = indexer
        self.session = session
        self.documentID = documentID
        self.theme = theme
    }

    init(indexer: BackgroundIndexer, session: ProjectSession, snapshot: ProjectDocumentSnapshot, theme: PurloryTheme) {
        self.init(indexer: indexer, session: session, documentID: snapshot.identity.key.documentID, theme: theme)
    }

    private func candidateDetail(_ candidate: CharacterDetector.Candidate) -> String {
        var pieces = ["언급 \(candidate.mentions)회 · 씬 \(candidate.sceneCount)곳"]
        pieces.append("신뢰 \(candidate.confidence.rawValue)")
        if !candidate.aliasForms.isEmpty {
            pieces.append("표기: \(candidate.aliasForms.joined(separator: "·"))")
        }
        return pieces.joined(separator: " · ")
    }

    var body: some View {
        if indexer.candidatesEntryID == documentID.rawValue,
           !indexer.characterCandidates.isEmpty {
            VStack(spacing: 4) {
                ForEach(indexer.characterCandidates, id: \.name) { candidate in
                    HStack(spacing: 8) {
                        Image(systemName: "person.crop.circle.badge.questionmark")
                            .font(.system(size: 12))
                            .foregroundStyle(theme.novelC)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(
                                candidate.aliasOfKnown.map {
                                    "'\(candidate.name)' — '\($0)'의 별칭일까요?"
                                } ?? "'\(candidate.name)' — 인물로 등록할까요?"
                            )
                            .purloryUIFont(11, .medium)
                            .foregroundStyle(theme.inkC)
                            Text(candidateDetail(candidate))
                                .purloryUIFont(9.5)
                                .foregroundStyle(theme.ink3C)
                        }
                        Spacer(minLength: 4)
                        if let owner = candidate.aliasOfKnown {
                            Button("별칭") {
                                guard let identity = session.runtimeIdentity,
                                      identity.key.documentID == documentID else { return }
                                indexer.approveCandidateAsAlias(candidate, of: owner, in: session, identity: identity)
                            }
                            .purloryUIFont(10.5, .semibold)
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                            .tint(theme.novelC)
                        }
                        if candidate.aliasOfKnown == nil {
                            Button("등록") {
                                guard let identity = session.runtimeIdentity,
                                      identity.key.documentID == documentID else { return }
                                indexer.approveCandidate(candidate, in: session, identity: identity)
                            }
                            .purloryUIFont(10.5, .semibold)
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                            .tint(theme.novelC)
                        } else {
                            Button("새 인물") {
                                guard let identity = session.runtimeIdentity,
                                      identity.key.documentID == documentID else { return }
                                indexer.approveCandidate(candidate, in: session, identity: identity)
                            }
                            .purloryUIFont(10.5)
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                        Button("무시") {
                            guard let identity = session.runtimeIdentity,
                                  identity.key.documentID == documentID else { return }
                            indexer.rejectCandidate(candidate, in: session, identity: identity)
                        }
                        .purloryUIFont(10.5)
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    .padding(7)
                    .background(
                        RoundedRectangle(cornerRadius: PurloryRadius.md, style: .continuous)
                            .fill(theme.novelBgC)
                    )
                }
            }
        }
    }
}
