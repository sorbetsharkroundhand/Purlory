import AppKit
import PurloryDocumentEngine
import SwiftUI

/// Math/image rendering state, incremental paragraph render index, and preview lifecycle owned by `BlockTextView`.
@MainActor
struct EditorMediaRenderState {
    struct LastRefreshKey: Equatable {
        var storageEditGeneration: UInt64
        var selection: NSRange
        var focused: Bool
        var selectedImageLocation: Int?
        var isSourceMode: Bool
        var collapsedInlineMath: Bool
        var palette: PurloryTheme
        var baseFontSize: CGFloat
        var lineSpacing: CGFloat
        var proseLayout: EditorProseLayout
        var increaseContrast: Bool
        var boundsWidth: CGFloat
    }

    var paragraphIndex: ParagraphRenderIndex?
    var dirtyRanges: [NSRange] = []
    var indexBuildCount = 0
    var lastIndexUpdateParagraphs = 0
    var lastRenderParagraphCount = 0
    var lastSelectionRange: NSRange?
    var lastEditedCharacterRange: NSRange?
    /// Expected post-edit span for a pure insertion into an indexed multiline body.
    var pendingMathBodyInsertion: NSRange?
    var lastRefreshKey: LastRefreshKey?

    /// Rendered display-math paragraphs (single or multi-line groups) drawn by `PurloryLayoutManager`.
    var mathRenders: [MathRender] = []
    var mathEditingRegion: (group: NSRange, equation: NSRange, revision: UInt64)?
    var mayHaveSavedPlots = false
    /// Keep only the tail metric after viewport eviction. Reflow never needs to
    /// parse the offscreen equation or retain its image to resize a saved slot.
    var plotTails: [NSRange: (range: NSRange, share: CGFloat)] = [:]
    var plotColumn: CGFloat = 0
    var savedPlots: SavedPlotSnapshots {
        graphSession.savedPlots
    }

    /// Invalid math paragraph start UTF-16 offset → parse error description.
    var mathRenderErrors: [Int: String] = [:]
    var previousMathGroups: [NSRange] = []
    var previousClearRanges: [NSRange] = []
    var visibleRefreshTask: Task<Void, Never>?

    /// Rendered image paragraphs drawn by `PurloryLayoutManager`.
    var imageRenders: [ImageRender] = []
    var selectedImageLocation: Int?
    var resizePreview: (loc: Int, width: Int)?
    var imageBox: ImageBoxOverlay?
    var imageDropIndicatorY: CGFloat?
    var imageDefinitions: [String: ImageReferenceParser.Definition] = [:]
    var imageDefinitionsDirty = false

    /// Conservative flag indicating unconsumed display math / image markers (`$$` / `![`) may exist.
    var mayHaveMarkers = true
    /// Conservative flag indicating raw inline `$...$` spans may exist.
    var mayHaveInlineMath = true

    let graphSession: MathGraphSession

    init(graphSession: MathGraphSession = .init()) {
        self.graphSession = graphSession
    }

    var mathPreviewHost: NSHostingView<MathPreviewView>?
    var mathPreviewTask: Task<Void, Never>?
    var mathPreviewPending: (source: MathGraphSource, para: NSRange)?
    var mathActionLocation: Int?

    mutating func cancelAsyncWork() {
        mathPreviewHost?.removeFromSuperview()
        mathPreviewHost = nil
        graphSession.documentChanged()
        savedPlots.cancel()
        visibleRefreshTask?.cancel()
        visibleRefreshTask = nil
        mathPreviewTask?.cancel()
        mathPreviewTask = nil
        mathPreviewPending = nil
    }
}
