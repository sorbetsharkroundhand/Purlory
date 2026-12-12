import AppKit
import Foundation
import Observation
import PurloryDocumentEngine
import PurloryFoundation
import PurloryStorage

/// Describes which ordered subset of scenes is currently open in Scrivenings continuous mode.
public struct ScriveningsScope: Hashable, Codable, Sendable {
    public enum Kind: Hashable, Codable, Sendable {
        case folder(UUID)
        case selection([WritingDocumentID])
        case allManuscripts
    }

    public var kind: Kind
    public var title: String

    public init(kind: Kind, title: String) {
        self.kind = kind
        self.title = title
    }
}

/// Manages ordered multi-scene state, lazy virtualization windowing, scroll-stable height anchoring,
/// per-scene dirty save isolation, and cursor-bounded Ghost prefix assembly for Scrivenings mode.
///
/// Persistent `WritingDocumentID` is strictly distinct from content digest (`contentHash`), and
/// off-screen clean scenes remain lightweight virtualized slots rather than materialized `NSTextView` hosts.
@Observable
@MainActor
public final class ScriveningsController {
    public struct SceneSlot: Identifiable, Equatable, Sendable {
        public let id: WritingDocumentID
        public var title: String
        public var kind: WritingDocument.Kind
        public var contentHash: String
        public var utf16Length: Int
        public var newlineCount: Int
        public var estimatedHeight: CGFloat
        public var measuredHeight: CGFloat?
        public var isDirty: Bool
        public var isMaterialized: Bool

        public var resolvedHeight: CGFloat {
            measuredHeight ?? estimatedHeight
        }
    }

    public enum BoundaryDirection: Equatable, Sendable {
        case previous
        case next
    }

    public struct CursorBoundedContext: Equatable, Sendable {
        public let activeSceneID: WritingDocumentID
        public let activeSceneIndex: Int
        public let localCaretUTF16: Int
        public let streamCaretUTF16: Int
        public let prefix: String
        public let prefixStartUTF16: Int
        public let includedSceneIDs: [WritingDocumentID]
    }

    public static let defaultHeaderHeight: CGFloat = 38
    public static let defaultMinimumEditorHeight: CGFloat = 56
    public static let defaultInterSceneSpacing: CGFloat = 8

    public private(set) var scope: ScriveningsScope?
    public private(set) var projectID: WritingProjectID?
    public private(set) var slots: [SceneSlot] = []
    public private(set) var materializedSceneIDs: Set<WritingDocumentID> = []
    public private(set) var focusedSceneID: WritingDocumentID?
    public private(set) var composingSceneIDs: Set<WritingDocumentID> = []
    public private(set) var dirtySceneIDs: Set<WritingDocumentID> = []

    /// Number of off-screen scenes hydrated above and below the visible viewport.
    public var prefetchSceneCount: Int
    public var availableWidth: CGFloat = 760
    public var baseFontSize: CGFloat = CGFloat(CompletionSettings.defaultFontSize)
    public var lineSpacing: CGFloat = CGFloat(CompletionSettings.defaultLineSpacing)

    @ObservationIgnored private var cachedFrames: [WritingDocumentID: CGRect] = [:]
    @ObservationIgnored private var cachedTotalHeight: CGFloat = 0
    @ObservationIgnored private var cachedSources: [WritingDocumentID: DocumentSource] = [:]
    /// Monotonic counter of SHA-256 content-hash computations for hot-path regression verification.
    @ObservationIgnored public private(set) var digestComputationCount: Int = 0

    public init(prefetchSceneCount: Int = 2) {
        self.prefetchSceneCount = max(0, prefetchSceneCount)
    }

    // MARK: - Deterministic Document & Manifest Ordering

    /// Resolves non-trashed scene IDs in exact `project.documents` order for the requested scope.
    static func orderedDocumentIDs(
        for scope: ScriveningsScope,
        in project: WritingProject,
        navigation: ProjectNavigation?
    ) -> [WritingDocumentID] {
        let activeDocs = project.documents.filter { !project.trashedDocumentIDs.contains($0.id) }
        switch scope.kind {
        case .folder(let folderID):
            guard let navigation else { return [] }
            let includedFolders = navigation.descendants(of: folderID)
                .subtracting(navigation.trashedFolders)
            guard !includedFolders.isEmpty else { return [] }
            return activeDocs.compactMap { doc in
                guard let parentFolder = navigation.documentFolders[doc.id],
                      includedFolders.contains(parentFolder)
                else { return nil }
                return doc.id
            }

        case .selection(let ids):
            let allowed = Set(ids)
            return activeDocs.compactMap { allowed.contains($0.id) ? $0.id : nil }

        case .allManuscripts:
            let manuscripts = activeDocs.filter { $0.kind == .manuscript }
            return (manuscripts.isEmpty ? activeDocs : manuscripts).map(\.id)
        }
    }

    /// Resolves non-trashed scene IDs in exact `VaultV2Manifest.documents` order.
    public static func orderedDocumentIDs(
        in manifest: VaultV2Manifest,
        folderPath: String? = nil,
        selection: [WritingDocumentID]? = nil
    ) -> [WritingDocumentID] {
        let normalizedFolder = folderPath?.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? ""
        let selectionSet = selection.map(Set.init)

        return manifest.documents.compactMap { entry in
            guard !manifest.trashedDocumentIDs.contains(entry.id) else { return nil }
            if let selectionSet, !selectionSet.contains(entry.id) {
                return nil
            }
            if !normalizedFolder.isEmpty {
                let entryFolder = entry.folderPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let matches = entryFolder == normalizedFolder || entryFolder.hasPrefix(normalizedFolder + "/")
                guard matches else { return nil }
            }
            return entry.id
        }
    }

    // MARK: - Loading & Slot Synchronization

    /// Loads or refreshes the ordered scene slots from the active project while preserving
    /// cached measured heights, focus, and dirty flags for surviving persistent scene IDs.
    func load(
        scope: ScriveningsScope,
        project: WritingProject,
        navigation: ProjectNavigation?,
        availableWidth: CGFloat? = nil
    ) {
        var widthChanged = false
        if let availableWidth, availableWidth.isFinite, availableWidth > 0 {
            if abs(self.availableWidth - availableWidth) > 0.5 {
                widthChanged = true
            }
            self.availableWidth = availableWidth
        }
        let projectChanged = projectID != project.id
        let previousByID = projectChanged
            ? [WritingDocumentID: SceneSlot]()
            : Dictionary(uniqueKeysWithValues: slots.map { ($0.id, $0) })

        if projectChanged {
            cachedSources.removeAll()
        }

        if self.scope != scope {
            self.scope = scope
        }
        if self.projectID != project.id {
            self.projectID = project.id
        }

        let orderedIDs = Self.orderedDocumentIDs(for: scope, in: project, navigation: navigation)
        let docsByID = Dictionary(uniqueKeysWithValues: project.documents.map { ($0.id, $0) })

        var nextSlots: [SceneSlot] = []
        nextSlots.reserveCapacity(orderedIDs.count)

        for id in orderedIDs {
            guard let doc = docsByID[id] else { continue }
            let previous = previousByID[id]
            // O(1) fast path: skip UTF-8 byte access, newline scans, and SHA-256 when DocumentSource is unchanged.
            if !projectChanged,
               let previous,
               let cachedSource = cachedSources[id],
               cachedSource.isSameVersion(as: doc.source) {
                var reused = previous
                reused.title = doc.title
                reused.kind = doc.kind
                if widthChanged {
                    reused.estimatedHeight = Self.estimateSceneHeight(
                        utf16Length: reused.utf16Length,
                        newlineCount: reused.newlineCount,
                        availableWidth: self.availableWidth,
                        baseFontSize: baseFontSize,
                        lineSpacing: lineSpacing
                    )
                    reused.measuredHeight = nil
                }
                nextSlots.append(reused)
                continue
            }

            let bodyUTF16 = doc.source.utf16Length
            let newlines = doc.source.newlineCount
            let contentHash = computeDigest(for: doc.body)
            cachedSources[id] = doc.source

            let estimated = Self.estimateSceneHeight(
                utf16Length: bodyUTF16,
                newlineCount: newlines,
                availableWidth: self.availableWidth,
                baseFontSize: baseFontSize,
                lineSpacing: lineSpacing
            )
            let preservedMeasured = (!widthChanged && previous?.contentHash == contentHash)
                ? previous?.measuredHeight
                : nil
            nextSlots.append(SceneSlot(
                id: id,
                title: doc.title,
                kind: doc.kind,
                contentHash: contentHash,
                utf16Length: bodyUTF16,
                newlineCount: newlines,
                estimatedHeight: estimated,
                measuredHeight: preservedMeasured,
                isDirty: previous?.isDirty ?? false,
                isMaterialized: previous?.isMaterialized ?? false
            ))
        }

        let validIDs = Set(nextSlots.map(\.id))
        cachedSources = cachedSources.filter { validIDs.contains($0.key) }

        if projectChanged {
            materializedSceneIDs.removeAll()
            composingSceneIDs.removeAll()
            dirtySceneIDs.removeAll()
            focusedSceneID = nextSlots.first?.id
        } else {
            materializedSceneIDs.formIntersection(validIDs)
            composingSceneIDs.formIntersection(validIDs)
            dirtySceneIDs.formIntersection(validIDs)
            if let focused = focusedSceneID, !validIDs.contains(focused) {
                focusedSceneID = nextSlots.first?.id
            } else if focusedSceneID == nil {
                focusedSceneID = nextSlots.first?.id
            }
        }

        if slots != nextSlots || widthChanged || projectChanged {
            slots = nextSlots
            recomputeLayoutFrames()
        }
    }

    public func slot(for id: WritingDocumentID) -> SceneSlot? {
        slots.first(where: { $0.id == id })
    }

    public func index(of id: WritingDocumentID) -> Int? {
        slots.firstIndex(where: { $0.id == id })
    }

    public var totalContentHeight: CGFloat {
        cachedTotalHeight
    }

    public func slotFrame(for id: WritingDocumentID) -> CGRect? {
        cachedFrames[id]
    }

    // MARK: - Height Estimation & Scroll-Stable Anchoring

    /// Fast height estimate for off-screen virtualized scene placeholders, accounting for both wrapped length and explicit line breaks.
    public static func estimateSceneHeight(
        utf16Length: Int,
        newlineCount: Int = 0,
        availableWidth: CGFloat,
        baseFontSize: CGFloat = CGFloat(CompletionSettings.defaultFontSize),
        lineSpacing: CGFloat = CGFloat(CompletionSettings.defaultLineSpacing),
        headerHeight: CGFloat = defaultHeaderHeight
    ) -> CGFloat {
        let safeWidth = max(260, availableWidth)
        let inset = EditorMetrics.workspaceSideInset(forWidth: safeWidth, windowWidth: safeWidth)
        let measure = max(180, safeWidth - inset * 2)
        let approxCharWidth = max(8, baseFontSize * 0.62)
        let charsPerLine = max(14, measure / approxCharWidth)
        let wrappedLines = ceil(Double(max(1, utf16Length)) / Double(charsPerLine))
        let estimatedLines = max(2.0, wrappedLines, Double(newlineCount + 1))
        let lineHeight = baseFontSize * 1.45 + lineSpacing
        let editorHeight = max(defaultMinimumEditorHeight, CGFloat(estimatedLines) * lineHeight + 28)
        return ceil(headerHeight + editorHeight)
    }

    public func updateLayoutMetrics(availableWidth: CGFloat, baseFontSize: CGFloat, lineSpacing: CGFloat) {
        let widthChanged = abs(self.availableWidth - availableWidth) > 0.5
        let typoChanged = abs(self.baseFontSize - baseFontSize) > 0.1 || abs(self.lineSpacing - lineSpacing) > 0.1
        guard widthChanged || typoChanged else { return }

        self.availableWidth = max(220, availableWidth)
        self.baseFontSize = baseFontSize
        self.lineSpacing = lineSpacing

        for idx in slots.indices {
            slots[idx].estimatedHeight = Self.estimateSceneHeight(
                utf16Length: slots[idx].utf16Length,
                newlineCount: slots[idx].newlineCount,
                availableWidth: self.availableWidth,
                baseFontSize: self.baseFontSize,
                lineSpacing: self.lineSpacing
            )
            // Invalidate stale measured height on width/font changes so hosts re-measure accurately.
            slots[idx].measuredHeight = nil
        }
        recomputeLayoutFrames()
    }

    /// Records a measured host height and returns the scroll-offset-compensated `scrollY`
    /// so height adjustments occurring above the current viewport never cause scroll jitter.
    @discardableResult
    public func recordMeasuredHeight(
        _ newHeight: CGFloat,
        for sceneID: WritingDocumentID,
        currentScrollY: CGFloat,
        viewportHeight: CGFloat
    ) -> CGFloat {
        guard newHeight.isFinite, newHeight > 0,
              let idx = slots.firstIndex(where: { $0.id == sceneID })
        else { return currentScrollY }

        let oldHeight = slots[idx].resolvedHeight
        let clampedNew = ceil(max(Self.defaultHeaderHeight + Self.defaultMinimumEditorHeight, newHeight))
        let delta = clampedNew - oldHeight
        guard abs(delta) > 0.5 else {
            if slots[idx].measuredHeight == nil {
                slots[idx].measuredHeight = clampedNew
            }
            return currentScrollY
        }

        let previousFrame = cachedFrames[sceneID]
        slots[idx].measuredHeight = clampedNew
        recomputeLayoutFrames()

        _ = viewportHeight
        // Anchor scroll position only when an unfocused scene above the viewport changes height.
        if let previousFrame,
           previousFrame.minY < currentScrollY - 0.5,
           sceneID != focusedSceneID {
            return max(0, currentScrollY + delta)
        }
        return currentScrollY
    }

    // MARK: - Lazy Virtualization Window

    public func setFocusedScene(_ sceneID: WritingDocumentID?) {
        focusedSceneID = sceneID
    }

    public func setComposing(_ composing: Bool, for sceneID: WritingDocumentID) {
        if composing {
            composingSceneIDs.insert(sceneID)
        } else {
            composingSceneIDs.remove(sceneID)
        }
    }

    /// Computes the exact set of scene IDs that MUST be materialized for the given visible rect:
    /// visible scenes + bounded prefetch window + pinned hosts (focused / active IME composing / dirty).
    public func targetMaterializedSceneIDs(
        for visibleRect: CGRect,
        extraPinnedIDs: Set<WritingDocumentID> = []
    ) -> Set<WritingDocumentID> {
        guard !slots.isEmpty else { return [] }

        var firstVisible: Int?
        var lastVisible: Int?
        let minY = visibleRect.minY
        let maxY = visibleRect.maxY

        for (idx, slot) in slots.enumerated() {
            guard let frame = cachedFrames[slot.id] else { continue }
            if frame.maxY >= minY && frame.minY <= maxY {
                if firstVisible == nil { firstVisible = idx }
                lastVisible = idx
            }
        }

        let range: ClosedRange<Int>
        if let firstVisible, let lastVisible {
            let lower = max(0, firstVisible - prefetchSceneCount)
            let upper = min(slots.count - 1, lastVisible + prefetchSceneCount)
            range = lower...upper
        } else {
            // Fallback when viewport rect is empty or out of bounds: hydrate near top or focused index.
            let anchor = focusedSceneID.flatMap(index(of:)) ?? 0
            let lower = max(0, anchor - prefetchSceneCount)
            let upper = min(slots.count - 1, anchor + prefetchSceneCount)
            range = lower...upper
        }

        var result = Set(slots[range].map(\.id))

        // Hard safety pins: NEVER dehydrate the focused host, an IME-composing host, or a dirty unsaved host.
        let validIDs = Set(slots.map(\.id))
        if let focusedSceneID, validIDs.contains(focusedSceneID) {
            result.insert(focusedSceneID)
        }
        result.formUnion(composingSceneIDs.intersection(validIDs))
        result.formUnion(dirtySceneIDs.intersection(validIDs))
        result.formUnion(extraPinnedIDs.intersection(validIDs))
        return result
    }

    public func updateMaterializedState(_ materialized: Set<WritingDocumentID>) {
        materializedSceneIDs = materialized
        for idx in slots.indices {
            slots[idx].isMaterialized = materialized.contains(slots[idx].id)
        }
    }

    // MARK: - Cross-Scene Navigation Ordering

    public func adjacentSceneID(
        from sceneID: WritingDocumentID,
        direction: BoundaryDirection
    ) -> WritingDocumentID? {
        guard let idx = slots.firstIndex(where: { $0.id == sceneID }) else { return nil }
        switch direction {
        case .previous:
            return idx > 0 ? slots[idx - 1].id : nil
        case .next:
            return idx + 1 < slots.count ? slots[idx + 1].id : nil
        }
    }

    // MARK: - Per-Scene Dirty Save Isolation (ProjectSession & Vault v2)

    /// Marks ONLY the edited scene dirty and writes ONLY that scene's body to `ProjectSession`.
    /// Neighboring scenes in the stream are never touched or re-serialized.
    /// Uses O(1) `DocumentSource` length/newline metadata without materializing strings or running SHA-256 on keystrokes.
    public func noteSceneEdited(
        sceneID: WritingDocumentID,
        source: DocumentSource,
        session: ProjectSession?
    ) {
        guard let idx = slots.firstIndex(where: { $0.id == sceneID }) else { return }
        if let cached = cachedSources[sceneID], cached.isSameVersion(as: source) {
            return
        }

        cachedSources[sceneID] = source
        slots[idx].utf16Length = source.utf16Length
        slots[idx].newlineCount = source.newlineCount
        slots[idx].isDirty = true
        dirtySceneIDs.insert(sceneID)

        if let session, let projectID = session.activeProject?.id {
            let key = ProjectDocumentKey(projectID: projectID, documentID: sceneID)
            session.updateDocumentSource(source, for: key, activationEpoch: session.activationEpoch)
        }
    }

    /// Computes and caches the SHA-256 content hash lazily for a scene when explicitly required outside keystrokes.
    public func resolvedContentHash(for sceneID: WritingDocumentID) -> String? {
        guard let idx = slots.firstIndex(where: { $0.id == sceneID }) else { return nil }
        if let source = cachedSources[sceneID], slots[idx].isDirty {
            let hash = computeDigest(for: source.string)
            slots[idx].contentHash = hash
            return hash
        }
        return slots[idx].contentHash
    }

    /// Marks specific scenes clean after persistence completes, allowing off-screen dehydration.
    public func markClean(_ ids: some Sequence<WritingDocumentID>) {
        let targetIDs = Set(ids)
        guard !targetIDs.isEmpty else { return }
        dirtySceneIDs.subtract(targetIDs)
        for idx in slots.indices where targetIDs.contains(slots[idx].id) && slots[idx].isDirty {
            slots[idx].isDirty = false
        }
    }

    /// Marks all currently dirty scenes clean after `ProjectSession` autosave completes.
    public func markAllClean() {
        guard !dirtySceneIDs.isEmpty else { return }
        dirtySceneIDs.removeAll()
        for idx in slots.indices where slots[idx].isDirty {
            slots[idx].isDirty = false
        }
    }

    /// Writes ONLY dirty scenes to `VaultV2Store`, leaving all clean neighboring `.md` files
    /// completely untouched on disk (preserving bytes, SHA-256 hashes, inodes, and mtimes).
    @discardableResult
    public func saveDirtyScenes(
        to vaultStore: VaultV2Store,
        bodyProvider: (WritingDocumentID) -> String?
    ) async throws -> [WritingDocumentID] {
        let orderedDirtyIDs = slots.compactMap { dirtySceneIDs.contains($0.id) ? $0.id : nil }
        guard !orderedDirtyIDs.isEmpty else { return [] }

        var savedIDs: [WritingDocumentID] = []
        for sceneID in orderedDirtyIDs {
            try Task.checkCancellation()
            let versionBeforeWrite = cachedSources[sceneID]
            guard let body = bodyProvider(sceneID) else { continue }
            let savedEntry = try await vaultStore.updateDocument(id: sceneID, body: body)
            savedIDs.append(sceneID)

            // Sync slot contentHash and clear dirty bit only if no newer edit arrived while the async vault write was in flight.
            if let idx = slots.firstIndex(where: { $0.id == sceneID }) {
                let unchangedDuringWrite: Bool
                if let versionBeforeWrite, let currentVersion = cachedSources[sceneID] {
                    unchangedDuringWrite = currentVersion.isSameVersion(as: versionBeforeWrite)
                } else {
                    unchangedDuringWrite = true
                }
                if unchangedDuringWrite {
                    slots[idx].contentHash = savedEntry.contentHash
                    slots[idx].isDirty = false
                    dirtySceneIDs.remove(sceneID)
                }
            }
        }
        return savedIDs
    }

    // MARK: - Cursor-Bounded Ghost Context (Strict No-Future-Knowledge)

    /// Builds Ghost completion prefix context strictly up to `(sceneID, caretUTF16)`.
    /// Includes prior scenes `0..<k` (within `characterLimit`) and `scene k[0..<caretUTF16]`,
    /// while STRICTLY EXCLUDING `scene k[caretUTF16...]` and all future scenes `(k+1)...`.
    public func cursorBoundedPrefix(
        for sceneID: WritingDocumentID,
        caretUTF16: Int,
        characterLimit: Int,
        bodyProvider: (WritingDocumentID) -> String
    ) -> CursorBoundedContext? {
        guard let activeIndex = slots.firstIndex(where: { $0.id == sceneID }) else { return nil }
        let limit = max(1, characterLimit)

        let activeNS = bodyProvider(sceneID) as NSString
        let clampedCaret = max(0, min(caretUTF16, activeNS.length))
        // Strictly slice ONLY [0..<clampedCaret]; text after the caret is never read into context.
        let activeBeforeCaret = activeNS.substring(to: clampedCaret)

        let separator = "\n\n"
        let separatorLen = (separator as NSString).length

        var streamCaretUTF16 = clampedCaret
        if activeIndex > 0 {
            for priorIndex in 0..<activeIndex {
                streamCaretUTF16 += slots[priorIndex].utf16Length + separatorLen
            }
        }

        // Fast path: active scene prefix alone satisfies the budget -> snap to 512-unit grid for KV LCP stability.
        if (activeBeforeCaret as NSString).length >= limit {
            let sliced = Self.gridSnappedSuffix(of: activeBeforeCaret as NSString, limit: limit)
            let prefixStart = max(0, streamCaretUTF16 - (sliced as NSString).length)
            return CursorBoundedContext(
                activeSceneID: sceneID,
                activeSceneIndex: activeIndex,
                localCaretUTF16: clampedCaret,
                streamCaretUTF16: streamCaretUTF16,
                prefix: sliced,
                prefixStartUTF16: prefixStart,
                includedSceneIDs: [sceneID]
            )
        }

        // Walk strictly backward across prior scenes 0..<activeIndex; never touch (activeIndex + 1)...
        var segments: [String] = [activeBeforeCaret]
        var included: [WritingDocumentID] = [sceneID]
        var accumulatedLength = (activeBeforeCaret as NSString).length

        if activeIndex > 0 {
            for priorIndex in stride(from: activeIndex - 1, through: 0, by: -1) {
                let remaining = limit - accumulatedLength
                guard remaining > separatorLen else { break }

                let priorID = slots[priorIndex].id
                let priorBody = bodyProvider(priorID)
                guard !priorBody.isEmpty else { continue }

                let budgetForPrior = remaining - separatorLen
                let priorNS = priorBody as NSString
                let chunk: String
                if priorNS.length <= budgetForPrior {
                    chunk = priorBody
                } else {
                    chunk = Self.gridSnappedSuffix(of: priorNS, limit: budgetForPrior)
                }

                segments.append(chunk)
                included.append(priorID)
                accumulatedLength += (chunk as NSString).length + separatorLen
                if priorNS.length > budgetForPrior {
                    break
                }
            }
        }

        let orderedSegments = segments.reversed()
        let orderedIncluded = Array(included.reversed())
        let combinedPrefix = orderedSegments.joined(separator: separator)
        let prefixStart = max(0, streamCaretUTF16 - (combinedPrefix as NSString).length)

        return CursorBoundedContext(
            activeSceneID: sceneID,
            activeSceneIndex: activeIndex,
            localCaretUTF16: clampedCaret,
            streamCaretUTF16: streamCaretUTF16,
            prefix: combinedPrefix,
            prefixStartUTF16: prefixStart,
            includedSceneIDs: orderedIncluded
        )
    }

    // MARK: - Private Layout & String Helpers

    private func computeDigest(for body: String) -> String {
        digestComputationCount += 1
        return ProjectDigest.hash(Data(body.utf8))
    }

    private func recomputeLayoutFrames() {
        var frames: [WritingDocumentID: CGRect] = [:]
        frames.reserveCapacity(slots.count)
        var y: CGFloat = 0
        for (index, slot) in slots.enumerated() {
            let height = slot.resolvedHeight
            frames[slot.id] = CGRect(x: 0, y: y, width: availableWidth, height: height)
            y += height
            if index + 1 < slots.count {
                y += Self.defaultInterSceneSpacing
            }
        }
        cachedFrames = frames
        cachedTotalHeight = max(0, y)
    }

    private static func gridSnappedSuffix(of source: NSString, limit: Int) -> String {
        let total = source.length
        let raw = max(0, total - limit)
        guard raw > 0 else { return source as String }
        var start = (raw / 512) * 512
        if start < total {
            start = source.rangeOfComposedCharacterSequence(at: start).location
        }
        let searchLength = min(256, total - start)
        if searchLength > 0 {
            let newline = source.range(
                of: "\n",
                options: [],
                range: NSRange(location: start, length: searchLength)
            )
            if newline.location != NSNotFound, newline.location + 1 < total {
                start = newline.location + 1
            }
        }
        return source.substring(with: NSRange(location: start, length: total - start))
    }
}
