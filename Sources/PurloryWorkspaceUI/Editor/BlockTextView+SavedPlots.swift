import AppKit
import PurloryDocumentEngine

extension BlockTextView {
    var plotScale: CGFloat {
        max(1, window?.backingScaleFactor ?? 1)
    }

    var plotPalette: MathPlotPalette {
        MathPlotPalette(theme: palette, contrast: resolvedIncreaseContrast)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if !mediaState.savedPlots.visible.isEmpty {
            refreshPlotSnapshots()
            needsDisplay = true
        }
    }

    /// The render list is ordered and disjoint. Seeking a viewport must not
    /// revisit every group on cold open, during scrolling or on theme changes.
    private func firstRenderIndex(at offset: Int) -> Int {
        let renders = mediaState.mathRenders
        var low = 0, high = renders.count
        while low < high {
            let middle = (low + high) / 2
            if renders[middle].range.upperBound <= offset { low = middle + 1 }
            else { high = middle }
        }
        return low
    }

    func mathRender(at offset: Int) -> MathRender? {
        let index = firstRenderIndex(at: offset)
        guard index < mediaState.mathRenders.count else { return nil }
        let render = mediaState.mathRenders[index]
        return NSLocationInRange(offset, render.range) ? render : nil
    }

    func plotDrawnRect(forParagraphAt location: Int) -> NSRect? {
        guard !isSourceMode, let render = mathRender(at: location), let plot = render.plot,
              let row = mathSourceRectInView(render.range) else { return nil }
        return plot.rect(in: row)
    }

    func refreshPlotSnapshots() {
        let snapshots = mediaState.savedPlots
        guard !isLiveReflowAnimating else { return }
        guard !isSourceMode, !hasMarkedText(), window != nil, !mediaState.mathRenders.isEmpty,
              let viewport = visibleTextRange() ?? plotViewport() else {
            snapshots.cancel()
            return
        }
        let start = firstRenderIndex(at: viewport.location)
        var requests: [SavedPlotSnapshots.Request] = []
        for render in mediaState.mathRenders[start...] {
            if render.range.location >= viewport.upperBound { break }
            guard let plot = render.plot,
                  let key = SavedPlotKey(plot, palette: plotPalette, scale: plotScale) else { continue }
            requests.append(.init(key: key, range: render.range, source: plot.source))
        }
        if requests.isEmpty { snapshots.cancel() }
        else { snapshots.update(requests, editor: self) }
    }

    /// Scrivenings can embed an editor in a larger scrolling document.
    private func plotViewport() -> NSRange? {
        guard let layoutManager, let textContainer, !visibleRect.isEmpty else { return nil }
        let rect = visibleRect.offsetBy(dx: -textContainerOrigin.x, dy: -textContainerOrigin.y)
        let glyphs = layoutManager.glyphRange(forBoundingRect: rect, in: textContainer)
        guard glyphs.length > 0 else { return nil }
        return layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
    }

    /// NSTextView also tracks mouse movement inside the embedded preview.
    /// Keep its I-beam outside the graph while preserving the normal text path.
    func graphCursor(at locationInWindow: NSPoint) -> NSCursor? {
        if let host = mediaState.mathPreviewHost as? MathPreviewHost, host.superview === self,
           let cursor = host.graphCursor(at: locationInWindow) { return cursor }
        guard !mediaState.savedPlots.visible.isEmpty else { return nil }
        let point = convert(locationInWindow, from: nil)
        guard visibleRect.contains(point), savedPlot(at: point) != nil else { return nil }
        return .pointingHand
    }

    func clickablePlotRect(_ request: SavedPlotSnapshots.Request) -> NSRect? {
        guard isEditable, !isSourceMode, !hasMarkedText(),
              mathRender(at: request.range.location)?.range == request.range else { return nil }
        return plotDrawnRect(forParagraphAt: request.range.location)
    }

    private func savedPlot(at point: NSPoint) -> SavedPlotSnapshots.Request? {
        mediaState.savedPlots.visible.first { clickablePlotRect($0)?.contains(point) == true }
    }

    func activateSavedPlot(at point: NSPoint) -> Bool {
        guard let window, let request = savedPlot(at: point), window.makeFirstResponder(self) else { return false }
        clearImageSelection()
        let local = request.source.directiveRange?.upperBound ?? 0
        let location = min(request.range.upperBound - 1, request.range.location + local + 1)
        setSelectedRange(NSRange(location: location, length: 0))
        mediaState.lastRefreshKey = nil
        refreshRenderedBlocks()
        return true
    }

    func drawSavedPlot(_ plot: SavedPlot, in rect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let path = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
        path.addClip()
        palette.editorSurface.setFill()
        rect.fill()
        let key = SavedPlotKey(plot, palette: plotPalette, scale: plotScale)
        let snapshot = key.flatMap { mediaState.savedPlots.cache.lookup($0) }
        if case .rendered(let image) = snapshot {
            NSImage(cgImage: image, size: plot.size).draw(
                in: rect, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil
            )
        } else {
            let loading = key != nil && snapshot == nil
            if loading, !mediaState.savedPlots.isBusy { mediaState.savedPlots.requestRefresh(in: self) }
            let label = NSAttributedString(string: loading ? "그래프 불러오는 중…" : "그래프를 표시할 수 없습니다",
                                           attributes: [
                                               .font: NSFont.systemFont(ofSize: 12),
                                               .foregroundColor: palette.mutedInk
                                           ])
            label.draw(at: NSPoint(x: rect.midX - label.size().width / 2, y: rect.midY - label.size().height / 2))
        }
        palette.sep.setStroke()
        path.stroke()
    }
}

private final class SavedPlotElement: NSAccessibilityElement {
    weak var editor: BlockTextView?
    var request: SavedPlotSnapshots.Request?

    override func accessibilityPerformPress() -> Bool {
        guard Thread.isMainThread, let editor, let request else { return false }
        return MainActor.assumeIsolated {
            guard editor.mediaState.savedPlots.visible.contains(where: {
                $0.range == request.range && $0.key == request.key
            }), let rect = editor.plotDrawnRect(forParagraphAt: request.range.location) else { return false }
            return editor.activateSavedPlot(at: NSPoint(x: rect.midX, y: rect.midY))
        }
    }
}

extension BlockTextView {
    func savedPlotAccessibilityChildren() -> [NSAccessibilityElement] {
        guard let window else { return [] }
        return mediaState.savedPlots.visible.compactMap { request in
            guard let rect = plotDrawnRect(forParagraphAt: request.range.location),
                  rect.intersects(visibleRect) else { return nil }
            let element = SavedPlotElement()
            element.editor = self
            element.request = request
            element.setAccessibilityParent(self)
            element.setAccessibilityRole(.button)
            element.setAccessibilityLabel("고정된 그래프 탐색, " + request.source.equationSource)
            element.setAccessibilityValue(request.key.directive)
            element.setAccessibilityFrame(window.convertToScreen(convert(rect, to: nil)))
            return element
        }
    }
}
