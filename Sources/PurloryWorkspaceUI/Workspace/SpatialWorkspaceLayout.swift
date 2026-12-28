import Foundation
import PurloryFoundation

enum WorkspaceTileID: Hashable, Codable, Identifiable {
    case document(WritingDocumentID)
    case mirror(WritingDocumentID, UUID)
    case scrivenings
    case navigator, characters, narrative, margin, context, outline, map, review, search, inspector
    case insertionPreview

    var id: String {
        switch self {
        case .document(let id): "document.\(id.rawValue.uuidString)"
        case .mirror(let id, let view): "mirror.\(id.rawValue.uuidString).\(view.uuidString)"
        case .scrivenings: "scrivenings"
        case .navigator: "navigator"
        case .characters: "characters"
        case .narrative: "narrative"
        case .margin: "margin"
        case .context: "context"
        case .outline: "outline"
        case .map: "map"
        case .review: "review"
        case .search: "search"
        case .inspector: "inspector"
        case .insertionPreview: "insertion-preview"
        }
    }

    var documentID: WritingDocumentID? {
        switch self {
        case .document(let id), .mirror(let id, _): id
        default: nil
        }
    }

    var viewID: UUID? {
        if case .mirror(_, let id) = self { id } else { nil }
    }

    var manuscriptView: Bool {
        documentID != nil
    }

    var isTool: Bool {
        documentID == nil && self != .navigator && self != .scrivenings && self != .insertionPreview
    }

    var minimumWidth: Double {
        switch self { case .navigator: 165
        case .document, .mirror, .scrivenings, .insertionPreview: 260
        case .search, .inspector: 300
        default: 210 }
    }

    var maximumWidth: Double {
        switch self { case .navigator: 320
        case .document, .mirror, .scrivenings: 1600
        default: 420 }
    }

    var idealWidth: Double? {
        switch self { case .navigator: 254
        case .document, .mirror, .scrivenings, .insertionPreview: nil
        case .search, .inspector: 340
        default: 256 }
    }
}

enum SpatialDropTarget: Equatable {
    case start, end
    case before(WorkspaceTileID), after(WorkspaceTileID)
    case above(WorkspaceTileID), below(WorkspaceTileID)
    case tab(WorkspaceTileID, index: Int)
    case documentList

    var tile: WorkspaceTileID? {
        switch self {
        case .before(let id), .after(let id), .above(let id), .below(let id), .tab(let id, _): id
        case .documentList: .navigator
        case .start, .end: nil
        }
    }
}

struct SpatialWorkspaceSlot: Equatable, Codable {
    var tile: WorkspaceTileID
    var weight: Double = 1
    var views: [WorkspaceTileID]
    var tabs: [WritingDocumentID] {
        views.compactMap(\.documentID)
    }

    func view(for id: WritingDocumentID) -> WorkspaceTileID {
        views.first { $0.documentID == id } ?? .document(id)
    }

    init(tile: WorkspaceTileID, weight: Double = 1, tabs: [WritingDocumentID]? = nil) {
        self.tile = tile
        self.weight = weight
        views = tile.documentID.map { active in
            (tabs ?? [active]).map { $0 == active ? tile : .document($0) }
        } ?? []
    }

    private enum CodingKeys: String, CodingKey { case tile, weight, views, tabs }
    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(tile, forKey: .tile)
        try values.encode(weight, forKey: .weight)
        try values.encode(views, forKey: .views)
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let tile = try values.decode(WorkspaceTileID.self, forKey: .tile)
        self.init(tile: tile, weight: try values.decodeIfPresent(Double.self, forKey: .weight) ?? 1,
                  tabs: try values.decodeIfPresent([WritingDocumentID].self, forKey: .tabs))
        if let saved = try values.decodeIfPresent([WorkspaceTileID].self, forKey: .views) { views = saved }
    }

    func contains(_ candidate: WorkspaceTileID) -> Bool {
        if candidate.documentID != nil { return views.contains(candidate) }
        return tile == candidate
    }
}

struct SpatialWorkspaceColumn: Equatable, Codable, Identifiable {
    var id = UUID()
    var width: Double?
    var slots: [SpatialWorkspaceSlot]

    mutating func normalize() {
        guard !slots.isEmpty else { return }
        for index in slots.indices where !slots[index].weight.isFinite || slots[index].weight <= 0 {
            slots[index].weight = 1
        }
        let scale = slots.map(\.weight).max() ?? 1
        let sum = slots.reduce(0) { $0 + $1.weight / scale }
        for index in slots.indices {
            slots[index].weight = (slots[index].weight / scale) / sum
        }
        if let width, !width.isFinite { self.width = nil }
    }
}

/// Presentation only. Document IDs refer back to the sole ProjectSession owner.
struct SpatialWorkspaceLayout: Equatable, Codable {
    var columns: [SpatialWorkspaceColumn]
    var tiles: [WorkspaceTileID] {
        columns.flatMap { $0.slots.map(\.tile) }
    }

    var openDocuments: [WritingDocumentID] {
        var seen = Set<WritingDocumentID>()
        return columns.flatMap { $0.slots.flatMap(\.tabs) }.filter { seen.insert($0).inserted }
    }

    func occurrence(of id: WritingDocumentID) -> WorkspaceTileID? {
        tiles.first { $0.documentID == id } ?? allTiles.first { $0.documentID == id }
    }

    var allTiles: [WorkspaceTileID] {
        columns.flatMap { $0.slots.flatMap { slot in
            slot.tile.documentID == nil ? [slot.tile] : slot.views
        } }
    }

    var isSingleManuscript: Bool {
        tiles.count == 1 && (tiles.first?.documentID != nil || tiles.first == .scrivenings)
    }

    init(documents: [WritingDocumentID], selected: WritingDocumentID?, navigatorVisible: Bool = true) {
        columns = navigatorVisible ? [.init(
            width: WorkspaceTileID.navigator.idealWidth,
            slots: [.init(tile: .navigator)]
        )] : []
        guard let first = selected.flatMap({ documents.contains($0) ? $0 : nil }) ?? documents.first else { return }
        openDocument(first)
        if let next = documents.first(where: { $0 != first }) { openDocument(next) }
        activate(first)
    }

    func contains(_ tile: WorkspaceTileID) -> Bool {
        location(of: tile) != nil
    }

    func slot(containing tile: WorkspaceTileID) -> SpatialWorkspaceSlot? {
        guard let (column, row) = location(of: tile) else { return nil }
        return columns[column].slots[row]
    }

    private func location(of tile: WorkspaceTileID) -> (Int, Int)? {
        for column in columns.indices {
            if let row = columns[column].slots.firstIndex(where: { $0.contains(tile) }) { return (column, row) }
        }
        return nil
    }

    @discardableResult mutating func activate(_ id: WritingDocumentID) -> Bool {
        guard let view = occurrence(of: id) else { return false }
        return activate(view)
    }

    @discardableResult mutating func activate(_ view: WorkspaceTileID) -> Bool {
        guard let (column, row) = location(of: view) else { return false }
        columns[column].slots[row].tile = view
        return true
    }

    mutating func openDocument(_ id: WritingDocumentID, in preferred: WritingDocumentID? = nil) {
        if activate(id) { return }
        if let (column, row) = preferred.flatMap({ occurrence(of: $0).flatMap { location(of: $0) } })
            ?? openDocuments.last.flatMap({ occurrence(of: $0).flatMap { location(of: $0) } }) {
            columns[column].slots[row].views.append(.document(id))
            columns[column].slots[row].tile = .document(id)
            return
        }
        let position = columns.lastIndex { $0.slots.contains { $0.tile.documentID != nil } }
            .map { $0 + 1 } ?? columns.endIndex
        columns.insert(.init(width: nil, slots: [.init(tile: .document(id))]), at: position)
    }

    mutating func openAll(_ documents: [WritingDocumentID]) {
        for id in documents {
            if occurrence(of: id) == nil { columns.append(.init(width: nil, slots: [.init(tile: .document(id))])) }
            else if let view = occurrence(of: id), let slot = slot(containing: view), slot.tabs.count > 1 {
                move(view, to: .end)
            }
        }
    }

    mutating func openScrivenings() {
        if contains(.scrivenings) { return }
        if let docColumn = columns.firstIndex(where: { $0.slots.contains { $0.tile.documentID != nil } }) {
            columns[docColumn] = SpatialWorkspaceColumn(width: nil, slots: [.init(tile: .scrivenings)])
            // Remove any secondary document columns while Scrivenings owns the continuous editorial stream.
            for idx in columns.indices.reversed() where idx != docColumn {
                columns[idx].slots.removeAll { $0.tile.documentID != nil }
                columns[idx].normalize()
            }
            columns.removeAll { $0.slots.isEmpty }
        } else {
            let insertion = columns.firstIndex(where: { $0.slots.contains { $0.tile == .navigator } })
                .map { $0 + 1 } ?? 0
            columns.insert(.init(width: nil, slots: [.init(tile: .scrivenings)]), at: insertion)
        }
    }

    mutating func closeScrivenings(restoring fallback: WritingDocumentID?) {
        guard contains(.scrivenings) else { return }
        if let col = columns.firstIndex(where: { $0.slots.contains { $0.tile == .scrivenings } }),
           let fallback {
            columns[col] = SpatialWorkspaceColumn(width: nil, slots: [.init(tile: .document(fallback))])
        } else {
            remove(.scrivenings)
            if openDocuments.isEmpty, let fallback {
                openDocument(fallback)
            }
        }
    }

    @discardableResult mutating func close(_ tile: WorkspaceTileID) -> Bool {
        guard contains(tile),
              tile.documentID == nil || allTiles.filter({ $0.documentID != nil }).count > 1 || contains(.scrivenings)
        else { return false }
        remove(tile)
        return true
    }

    mutating func toggle(_ tile: WorkspaceTileID) {
        guard tile.documentID == nil else { return }
        if contains(tile) { remove(tile)
            return
        }
        if tile.isTool, let previous = tiles.first(where: { $0.isTool }),
           let (column, row) = location(of: previous) {
            columns[column].slots[row].tile = tile
            if columns[column].slots.count == 1 { columns[column].width = tile.idealWidth }
            return
        }
        if tile == .navigator {
            columns.insert(.init(width: WorkspaceTileID.navigator.idealWidth, slots: [.init(tile: tile)]), at: 0)
        } else if let last = columns.indices.last,
                  !columns[last].slots.contains(where: { $0.tile.documentID != nil || $0.tile == .navigator }) {
            let weight = 1 / Double(columns[last].slots.count + 1)
            columns[last].slots.append(.init(tile: tile, weight: weight))
            columns[last].normalize()
        } else {
            columns.append(.init(width: tile.idealWidth, slots: [.init(tile: tile)]))
        }
    }

    /// Used only by a reversible drag transaction; unlike close, a temporary layout may be empty.
    mutating func remove(_ tile: WorkspaceTileID) {
        for index in columns.indices {
            for row in columns[index].slots.indices {
                guard let tab = columns[index].slots[row].views.firstIndex(of: tile) else { continue }
                columns[index].slots[row].views.remove(at: tab)
                if columns[index].slots[row].tile == tile, !columns[index].slots[row].tabs.isEmpty {
                    let neighbor = min(tab, columns[index].slots[row].tabs.count - 1)
                    columns[index].slots[row].tile = columns[index].slots[row].views[neighbor]
                }
            }
            columns[index].slots.removeAll { $0.tile == tile || ($0.tile.documentID != nil && $0.tabs.isEmpty) }
            columns[index].normalize()
        }
        columns.removeAll { $0.slots.isEmpty }
        rebalanceEditorialWidths()
    }

    private static func isEditorialColumn(_ column: SpatialWorkspaceColumn) -> Bool {
        column.slots.contains { $0.tile.documentID != nil || $0.tile == .scrivenings }
    }

    /// Ensure the editorial stage always retains at least one flexible column and that a sole
    /// surviving manuscript column clears any fixed split width left behind after closing/merging.
    private mutating func rebalanceEditorialWidths() {
        let editorialIndices = columns.indices.filter { Self.isEditorialColumn(columns[$0]) }
        guard !editorialIndices.isEmpty else { return }
        if editorialIndices.count == 1 {
            columns[editorialIndices[0]].width = nil
        } else if editorialIndices.allSatisfy({ columns[$0].width != nil }),
                  let trailing = editorialIndices.last {
            columns[trailing].width = nil
        }
    }

    mutating func move(_ tile: WorkspaceTileID, to target: SpatialDropTarget, swapSingleColumns: Bool = false) {
        if target == .documentList {
            if tile.documentID != nil { _ = close(tile) }
            return
        }
        if case .tab(let anchor, let index) = target {
            moveTab(tile, to: anchor, index: index)
            rebalanceEditorialWidths()
            return
        }
        guard target.tile != tile else { return }
        if swapSingleColumns, case .before = target, swapColumns(tile, target.tile) { return }
        if swapSingleColumns, case .after = target, swapColumns(tile, target.tile) { return }
        remove(tile)
        let newColumn = SpatialWorkspaceColumn(width: tile.idealWidth, slots: [.init(tile: tile)])
        switch target {
        case .start: columns.insert(newColumn, at: 0)
        case .end: columns.append(newColumn)
        case .before(let anchor), .after(let anchor), .above(let anchor), .below(let anchor):
            guard let (column, row) = location(of: anchor) else {
                columns.append(newColumn)
                rebalanceEditorialWidths()
                return
            }
            switch target {
            case .before: columns.insert(newColumn, at: column)
            case .after: columns.insert(newColumn, at: column + 1)
            case .above, .below:
                let half = max(0.25, columns[column].slots[row].weight / 2)
                columns[column].slots[row].weight = half
                let insertion = target == .above(anchor) ? row : row + 1
                columns[column].slots.insert(.init(tile: tile, weight: half), at: insertion)
                columns[column].normalize()
            default: break
            }
        case .tab, .documentList: break
        }
        rebalanceEditorialWidths()
    }

    private mutating func moveTab(_ tile: WorkspaceTileID, to anchor: WorkspaceTileID, index: Int) {
        guard let id = tile.documentID, anchor.documentID != nil,
              let (column, row) = location(of: anchor) else { return }
        // Capture a surviving destination member before removal can change its active tile or indices.
        let destination = columns[column].slots[row]
        if let old = destination.tabs.firstIndex(of: id) {
            guard destination.views[old] == tile else { return }
            var tabs = destination.views
            tabs.remove(at: old)
            tabs.insert(tile, at: min(tabs.count, max(0, index - (old < index ? 1 : 0))))
            columns[column].slots[row].views = tabs
            columns[column].slots[row].tile = tile
        } else {
            remove(tile)
            guard let (column, row) = location(of: anchor) else { return }
            columns[column].slots[row].views.insert(tile, at: min(destination.tabs.count, max(0, index)))
            columns[column].slots[row].tile = tile
        }
    }

    private mutating func swapColumns(_ tile: WorkspaceTileID, _ anchor: WorkspaceTileID?) -> Bool {
        guard let anchor,
              let from = columns
              .firstIndex(where: { $0.slots.count == 1 && $0.slots[0].tile == tile && $0.slots[0].tabs.count <= 1 }),
              let to = columns.firstIndex(where: { $0.slots.count == 1 && $0.slots[0].tile == anchor }),
              from != to else { return false }
        columns.swapAt(from, to)
        return true
    }

    mutating func setColumnWidth(_ column: Int, width: Double) {
        guard columns.indices.contains(column), width.isFinite,
              let tile = columns[column].slots.first?.tile else { return }
        columns[column].width = min(tile.maximumWidth, max(tile.minimumWidth, width)).rounded()
    }

    mutating func resizeRows(column: Int, row: Int, delta: Double, height: Double) {
        guard columns.indices.contains(column), columns[column].slots.indices.contains(row),
              columns[column].slots.indices.contains(row + 1), delta.isFinite, height.isFinite else { return }
        let combined = columns[column].slots[row].weight + columns[column].slots[row + 1].weight
        let top = columns[column].slots[row].weight + delta / max(200, height) * combined
        columns[column].slots[row].weight = min(combined * 0.8, max(combined * 0.2, top))
        columns[column].slots[row + 1].weight = combined - columns[column].slots[row].weight
    }

    mutating func equalizeRows(column: Int, row: Int) {
        guard columns.indices.contains(column), columns[column].slots.indices.contains(row),
              columns[column].slots.indices.contains(row + 1) else { return }
        let half = (columns[column].slots[row].weight + columns[column].slots[row + 1].weight) / 2
        columns[column].slots[row].weight = half
        columns[column].slots[row + 1].weight = half
    }

    func reorderedDocuments(_ original: [WritingDocumentID]) -> [WritingDocumentID] {
        let open = openDocuments.filter { original.contains($0) }
        var result = original, offset = 0
        for index in result.indices where open.contains(result[index]) {
            result[index] = open[offset]
            offset += 1
        }
        return result
    }

    mutating func normalize(validDocuments: [WritingDocumentID]) {
        let tool = tiles.last { $0.isTool && $0 != .inspector }
        var seen: Set<WorkspaceTileID> = [], columnIDs: Set<UUID> = []
        for index in columns.indices {
            if !columnIDs.insert(columns[index].id).inserted { columns[index].id = UUID() }
            columns[index].slots = columns[index].slots.compactMap { original in
                var slot = original
                // Keep the legacy enum case decodable without restoring a settings tile.
                if slot.tile == .insertionPreview || slot.tile == .inspector { return nil }
                if slot.tile.documentID != nil {
                    if !slot.views.contains(slot.tile) { slot.views.insert(slot.tile, at: 0) }
                    var members = Set<WritingDocumentID>()
                    slot.views = slot.views.filter { view in
                        guard let id = view.documentID, validDocuments.contains(id),
                              members.insert(id).inserted else { return false }
                        return seen.insert(view).inserted
                    }
                    guard let first = slot.views.first else { return nil }
                    if !slot.views.contains(slot.tile) { slot.tile = first }
                } else {
                    if slot.tile.isTool, slot.tile != tool { return nil }
                    slot.views = []
                    guard seen.insert(slot.tile).inserted else { return nil }
                }
                return slot
            }
            columns[index].normalize()
            if let width = columns[index].width { setColumnWidth(index, width: width) }
        }
        columns.removeAll { $0.slots.isEmpty }
        if openDocuments.isEmpty, !contains(.scrivenings), let first = validDocuments.first { openDocument(first) }
        rebalanceEditorialWidths()
    }
}
