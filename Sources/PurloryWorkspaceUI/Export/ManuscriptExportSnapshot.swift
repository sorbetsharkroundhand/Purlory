import Foundation
import PurloryDocumentEngine
import PurloryFoundation
import PurloryStorage

/// Only live working copies enter the snapshot. Version bodies, writing notes, and layout
/// occurrences are separate from the binder and must never be traversed as chapter sources.
struct ManuscriptExportSnapshot {
    struct Rendered {
        let document: WritingDocument
        let mediaCount: Int
        let mathCount: Int
        let byteCount: Int
    }

    enum Failure: LocalizedError {
        case unavailable, changed, conflictingReferences
        var errorDescription: String? {
            switch self {
            case .unavailable: "내보낼 원고가 없습니다."
            case .changed: "원고나 저장 위치가 바뀌었습니다. 미리보기를 다시 열어 주세요."
            case .conflictingReferences: "서로 다른 이미지를 같은 참조 이름으로 사용한 문서가 있습니다. 이름을 구분해 주세요."
            }
        }
    }

    let identity: ProjectRuntimeIdentity
    let epoch: UInt64
    let title: String
    let author: String
    let documents: [WritingDocument]
    let assets: ProjectAssetCatalog
    let whole: Bool
    private let order: NavigatorSortMode

    @MainActor private static func sortOrder(in session: ProjectSession) -> NavigatorSortMode {
        session.presentationPreferences.string(forKey: PurloryUserDefaultsKeys.navigatorSortMode)
            .flatMap(NavigatorSortMode.init(rawValue:)) ?? .manual
    }

    @MainActor init(session: ProjectSession, documentID: WritingDocumentID, whole: Bool, author: String) throws {
        guard session.phase == .ready, !session.isTransitioning,
              let project = session.activeProject, let identity = session.runtimeIdentity,
              let assets = session.assetCatalog, assets.projectID == project.id,
              let current = session.document(documentID) else { throw Failure.unavailable }
        self.identity = identity
        self.assets = assets
        epoch = session.activationEpoch
        self.whole = whole
        self.author = author
        order = Self.sortOrder(in: session)
        title = whole ? project.title : current.title
        if whole {
            let nav = try ProjectNavigation.read(project)
            var eligible: [WritingDocumentID: WritingDocument] = [:]
            for document in project.documents where document.kind == .manuscript {
                guard eligible.updateValue(document, forKey: document.id) == nil else { throw Failure.unavailable }
            }
            documents = nav.rows(in: project, collapsed: [], sortMode: order).compactMap { row in
                guard case .document(let id) = row.node else { return nil }
                return eligible.removeValue(forKey: id)
            }
        } else {
            documents = [current]
        }
        guard !documents.isEmpty else { throw Failure.unavailable }
    }

    @MainActor func validate(_ session: ProjectSession) throws {
        guard session.phase == .ready, !session.isTransitioning, session.activationEpoch == epoch,
              session.runtimeIdentity == identity, session.assetCatalog == assets,
              !whole || Self.sortOrder(in: session) == order else { throw Failure.changed }
    }

    func render() throws -> Rendered {
        var chapters: [String] = []
        var references: [String: ImageReferenceParser.Definition] = [:]
        for document in documents {
            try Task.checkCancellation()
            if whole {
                for (name, definition) in ImageReferenceParser.collectDefinitions(in: document.body) {
                    if let other = references.updateValue(definition, forKey: name), other != definition {
                        throw Failure.conflictingReferences
                    }
                }
                let heading = document.title.components(separatedBy: .newlines).joined(separator: " ")
                chapters.append("# " + heading + "\n\n" + document.body)
            } else { chapters.append(document.body) }
        }
        var document = documents[0]
        document.title = title
        if whole { document.body = chapters.joined(separator: "\n\n") }
        let body = document.body
        try Self.validateMedia(in: body, assets: assets)
        var mathCount = 0, media: Set<String> = [], fence = MarkdownFenceTracker()
        let definitions = ImageReferenceParser.collectDefinitions(in: body)
        for line in body.split(separator: "\n", omittingEmptySubsequences: false) {
            try Task.checkCancellation()
            if fence.consumeLine(line) { continue }
            if let image = ImageReferenceParser.parse(String(line), definitions: definitions) {
                media.insert(image.destinationRaw)
            } else { mathCount += MathScanner.regions(in: String(line)).count }
        }
        return Rendered(document: document, mediaCount: media.count, mathCount: mathCount,
                        byteCount: body.utf8.count + media.reduce(0) { $0 + (assets.data(for: $1)?.count ?? 0) })
    }

    static func validateMedia(in body: String, assets: ProjectAssetCatalog) throws {
        let definitions = ImageReferenceParser.collectDefinitions(in: body)
        var fence = MarkdownFenceTracker()
        var missing: Set<String> = []
        for line in body.split(separator: "\n", omittingEmptySubsequences: false) {
            try Task.checkCancellation()
            if fence.consumeLine(line) { continue }
            guard let image = ImageReferenceParser.parse(String(line), definitions: definitions) else { continue }
            switch image.destinationKind {
            case .remote: continue
            case .managedRelative(let path):
                if assets.data(for: path) == nil { missing.insert(path) }
            case .externalFile, .blocked: throw ProjectStoreError.unsafePath(image.destinationRaw)
            }
        }
        if !missing.isEmpty { throw EpubExporter.ExportError.missingAssets(missing.sorted()) }
    }
}
