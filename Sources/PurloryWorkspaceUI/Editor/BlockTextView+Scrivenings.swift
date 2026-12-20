import AppKit
import PurloryDocumentEngine
import PurloryFoundation
import PurloryInference
import PurloryStorage

/// Scrivenings stacked auto-sizing host helpers and visual-line boundary navigation.
/// Kept isolated in this extension to preserve single-document BlockTextView behavior untouched.
extension BlockTextView {
    /// Creates an isolated TextKit 1 `BlockTextView` for a single scene inside a Scrivenings stream.
    /// Every materialized scene owns its own `NSTextStorage`, `PurloryLayoutManager`, and `UndoManager`.
    static func makeScriveningsHost(
        documentIdentity: EditorDocumentIdentity,
        theme: PurloryTheme,
        lineSpacing: CGFloat,
        baseFontSize: CGFloat,
        proseLayout: EditorProseLayout,
        increaseContrast: Bool,
        isEditable: Bool,
        assetCatalog: ProjectAssetCatalog?,
        assetImporter: (@MainActor (Data, String) async throws -> ProjectAssetCatalog)?
    ) -> BlockTextView {
        let storage = NSTextStorage()
        let layoutManager = PurloryLayoutManager()
        layoutManager.allowsNonContiguousLayout = true
        storage.addLayoutManager(layoutManager)

        let container = NSTextContainer(
            containerSize: NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude)
        )
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)

        let textView = BlockTextView(frame: NSRect(x: 0, y: 0, width: 680, height: 64), textContainer: container)
        textView.documentUndoManager = UndoManager()
        textView.editorialWorkspaceStyle = true
        // Never steal focus when lazily materializing an off-screen/prefetch scene.
        textView.automaticallyFocusOnAttachment = false
        textView.writingDocumentIdentity = documentIdentity
        textView
            .setAccessibilityIdentifier("purlory.scrivenings.editor.\(documentIdentity.documentID.rawValue.uuidString)")
        storage.delegate = textView

        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.isVerticallyResizable = false
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]

        textView.isEditable = isEditable
        textView.isRichText = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 48, height: 14)
        textView.insertionPointColor = theme.caret
        textView.selectedTextAttributes = [.backgroundColor: NSColor.clear]
        textView.usesFindBar = false
        textView.isIncrementalSearchingEnabled = false
        textView.registerForDraggedTypes(
            textView.registeredDraggedTypes + [.fileURL, .png, .tiff]
        )

        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false

        textView.isRestylingPresentation = true
        textView.palette = theme
        textView.lineSpacing = lineSpacing
        textView.baseFontSize = baseFontSize
        textView.proseLayout = proseLayout
        textView.increaseContrast = increaseContrast
        textView.isRestylingPresentation = false

        if case .project = documentIdentity {
            textView.usesProjectAssets = true
        } else {
            textView.usesProjectAssets = false
        }
        textView.projectAssetCatalog = assetCatalog
        textView.projectAssetImporter = assetImporter

        return textView
    }

    /// Computes the unclamped vertical height required to display all lines of this scene
    /// at the given host width without nested scrollbars.
    func scriveningsUnclampedHeight(forWidth width: CGFloat) -> CGFloat {
        guard let layoutManager, let textContainer else { return 0 }
        let safeWidth = max(220, width)
        let inset = EditorMetrics.workspaceSideInset(
            forWidth: safeWidth,
            windowWidth: window?.frame.width ?? safeWidth
        )
        let containerWidth = max(120, safeWidth - inset * 2)
        if abs(textContainerInset.width - inset) > 0.5 {
            textContainerInset = NSSize(width: inset, height: textContainerInset.height)
        }
        if abs(textContainer.size.width - containerWidth) > 0.5 {
            textContainer.size = NSSize(width: containerWidth, height: CGFloat.greatestFiniteMagnitude)
        }

        layoutManager.ensureLayout(for: textContainer)
        let used = layoutManager.usedRect(for: textContainer)
        let extra = layoutManager.extraLineFragmentRect
        let contentHeight = extra.height > 0 ? max(used.maxY, extra.maxY) : used.maxY
        return contentHeight + textContainerInset.height * 2
    }

    /// Computes the exact auto-sizing vertical height required to display all lines of this scene
    /// at the given host width without nested scrollbars.
    func scriveningsMeasuredHeight(forWidth width: CGFloat, minimumHeight: CGFloat = 56) -> CGFloat {
        ceil(max(minimumHeight, scriveningsUnclampedHeight(forWidth: width)))
    }

    /// Ensures container width matches `width` and measures ONLY `range` via `ensureLayout(forCharacterRange:)`,
    /// avoiding full-scene layout on per-keystroke edits in long Scrivenings scenes.
    func scriveningsSpanMeasuredHeight(forCharacterRange range: NSRange, width: CGFloat) -> CGFloat {
        guard let layoutManager, let textContainer else { return baseFontSize * 1.45 + lineSpacing }
        let safeWidth = max(220, width)
        let inset = EditorMetrics.workspaceSideInset(
            forWidth: safeWidth,
            windowWidth: window?.frame.width ?? safeWidth
        )
        let containerWidth = max(120, safeWidth - inset * 2)
        if abs(textContainerInset.width - inset) > 0.5 {
            textContainerInset = NSSize(width: inset, height: textContainerInset.height)
        }
        if abs(textContainer.size.width - containerWidth) > 0.5 {
            textContainer.size = NSSize(width: containerWidth, height: CGFloat.greatestFiniteMagnitude)
        }

        let ns = string as NSString
        guard ns.length > 0 else {
            layoutManager.ensureLayout(forCharacterRange: NSRange(location: 0, length: 0))
            let extra = layoutManager.extraLineFragmentRect
            return extra.height > 0 ? extra.height : (baseFontSize * 1.45 + lineSpacing)
        }

        let clampedLoc = min(max(0, range.location), ns.length)
        let clampedLen = min(max(0, range.length), ns.length - clampedLoc)
        let clamped = NSRange(location: clampedLoc, length: clampedLen)
        guard clamped.length > 0 else {
            let tailStart = max(0, ns.length - 1)
            layoutManager.ensureLayout(forCharacterRange: NSRange(location: tailStart, length: ns.length - tailStart))
            let extra = layoutManager.extraLineFragmentRect
            return extra.height > 0 ? extra.height : (baseFontSize * 1.45 + lineSpacing)
        }

        layoutManager.ensureLayout(forCharacterRange: clamped)
        let glyphRange = layoutManager.glyphRange(forCharacterRange: clamped, actualCharacterRange: nil)
        guard glyphRange.length > 0 else {
            let extra = layoutManager.extraLineFragmentRect
            return extra.height > 0 ? extra.height : (baseFontSize * 1.45 + lineSpacing)
        }
        let firstLine = layoutManager.lineFragmentRect(forGlyphAt: glyphRange.location, effectiveRange: nil)
        let lastLine = layoutManager.lineFragmentRect(forGlyphAt: NSMaxRange(glyphRange) - 1, effectiveRange: nil)
        var bottomY = lastLine.maxY
        if clamped.upperBound == ns.length, ns.character(at: ns.length - 1) == 0x0A {
            let extra = layoutManager.extraLineFragmentRect
            if extra.height > 0 {
                bottomY = max(bottomY, extra.maxY)
            }
        }
        return max(0, bottomY - firstLine.minY)
    }

    /// Returns true only when the collapsed caret rests on the first visual line and Hangul IME is inactive.
    func scriveningsIsCaretOnFirstVisualLine() -> Bool {
        guard !hasMarkedText() else { return false }
        let selection = selectedRange()
        guard selection.length == 0 else { return false }
        let nsLength = (string as NSString).length
        guard nsLength > 0 else { return true }
        guard let layoutManager, let textContainer else { return selection.location == 0 }

        layoutManager.ensureLayout(for: textContainer)
        let glyphCount = layoutManager.numberOfGlyphs
        guard glyphCount > 0 else { return true }

        let firstLineRect = layoutManager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
        guard let caretLineRect = scriveningsLineFragmentRect(forCharacterIndex: selection.location) else {
            return selection.location == 0
        }
        return abs(caretLineRect.minY - firstLineRect.minY) <= 1.0
    }

    /// Returns true only when the collapsed caret rests on the last visual line and Hangul IME is inactive.
    func scriveningsIsCaretOnLastVisualLine() -> Bool {
        guard !hasMarkedText() else { return false }
        let selection = selectedRange()
        guard selection.length == 0 else { return false }
        let nsLength = (string as NSString).length
        guard nsLength > 0 else { return true }
        guard let layoutManager, let textContainer else { return selection.location >= nsLength }

        layoutManager.ensureLayout(for: textContainer)
        let glyphCount = layoutManager.numberOfGlyphs
        guard glyphCount > 0 else { return true }

        let extra = layoutManager.extraLineFragmentRect
        let lastLineRect = extra.height > 0
            ? extra
            : layoutManager.lineFragmentRect(forGlyphAt: glyphCount - 1, effectiveRange: nil)
        guard let caretLineRect = scriveningsLineFragmentRect(forCharacterIndex: selection.location) else {
            return selection.location >= nsLength
        }
        return abs(caretLineRect.maxY - lastLineRect.maxY) <= 1.0
    }

    /// Current caret visual x-coordinate in this text view's coordinate space for vertical column affinity.
    func scriveningsCaretVisualX() -> CGFloat {
        let origin = textContainerOrigin
        guard let layoutManager, let textContainer else { return origin.x }
        layoutManager.ensureLayout(for: textContainer)
        let nsLength = (string as NSString).length
        let caret = min(max(0, selectedRange().location), nsLength)
        guard nsLength > 0 else { return origin.x }

        let glyphCount = layoutManager.numberOfGlyphs
        guard glyphCount > 0 else { return origin.x }

        if caret == nsLength {
            let extra = layoutManager.extraLineFragmentUsedRect
            if extra.height > 0 {
                return origin.x + extra.minX
            }
            let lastLine = layoutManager.lineFragmentUsedRect(forGlyphAt: glyphCount - 1, effectiveRange: nil)
            return origin.x + lastLine.maxX
        }

        let glyphIndex = min(layoutManager.glyphIndexForCharacter(at: caret), glyphCount - 1)
        let location = layoutManager.location(forGlyphAt: glyphIndex)
        return origin.x + location.x
    }

    /// Places the collapsed caret on the first visual line, honoring horizontal affinity when provided.
    func scriveningsPlaceCaretOnFirstVisualLine(preferredX: CGFloat?) {
        let nsLength = (string as NSString).length
        guard nsLength > 0, let preferredX, let layoutManager, let textContainer else {
            setSelectedRange(NSRange(location: 0, length: 0))
            return
        }
        layoutManager.ensureLayout(for: textContainer)
        guard layoutManager.numberOfGlyphs > 0 else {
            setSelectedRange(NSRange(location: 0, length: 0))
            return
        }
        let firstLine = layoutManager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
        let containerX = max(0, preferredX - textContainerOrigin.x)
        let point = NSPoint(x: containerX, y: firstLine.midY)
        let index = scriveningsInsertionIndex(atContainerPoint: point, in: layoutManager, container: textContainer)
        setSelectedRange(NSRange(location: min(index, nsLength), length: 0))
    }

    /// Places the collapsed caret on the last visual line, honoring horizontal affinity when provided.
    func scriveningsPlaceCaretOnLastVisualLine(preferredX: CGFloat?) {
        let nsLength = (string as NSString).length
        guard nsLength > 0, let preferredX, let layoutManager, let textContainer else {
            setSelectedRange(NSRange(location: nsLength, length: 0))
            return
        }
        layoutManager.ensureLayout(for: textContainer)
        let glyphCount = layoutManager.numberOfGlyphs
        guard glyphCount > 0 else {
            setSelectedRange(NSRange(location: nsLength, length: 0))
            return
        }
        let extra = layoutManager.extraLineFragmentRect
        if extra.height > 0 {
            setSelectedRange(NSRange(location: nsLength, length: 0))
            return
        }
        let lastLine = layoutManager.lineFragmentRect(forGlyphAt: glyphCount - 1, effectiveRange: nil)
        let containerX = max(0, preferredX - textContainerOrigin.x)
        let point = NSPoint(x: containerX, y: lastLine.midY)
        let index = scriveningsInsertionIndex(atContainerPoint: point, in: layoutManager, container: textContainer)
        setSelectedRange(NSRange(location: min(index, nsLength), length: 0))
    }

    /// Returns the caret rectangle in this text view's coordinate space for smooth parent scrolling.
    func scriveningsCaretRectInSelf() -> NSRect {
        let origin = textContainerOrigin
        guard let layoutManager, let textContainer else {
            return NSRect(x: origin.x, y: origin.y, width: 2, height: max(18, baseFontSize * 1.4))
        }
        layoutManager.ensureLayout(for: textContainer)
        let caret = min(max(0, selectedRange().location), (string as NSString).length)
        let lineRect = scriveningsLineFragmentRect(forCharacterIndex: caret)
            ?? NSRect(x: 0, y: 0, width: 2, height: max(18, baseFontSize * 1.4))
        let x = scriveningsCaretVisualX()
        return NSRect(x: x, y: origin.y + lineRect.minY, width: 2, height: max(18, lineRect.height))
    }

    // MARK: - Private Geometry Helpers

    private func scriveningsLineFragmentRect(forCharacterIndex charIndex: Int) -> NSRect? {
        guard let layoutManager, let textContainer else { return nil }
        layoutManager.ensureLayout(for: textContainer)
        let nsLength = (string as NSString).length
        let glyphCount = layoutManager.numberOfGlyphs
        guard glyphCount > 0 else {
            let extra = layoutManager.extraLineFragmentRect
            return extra.height > 0 ? extra : nil
        }

        let clamped = min(max(0, charIndex), nsLength)
        if clamped == nsLength {
            let extra = layoutManager.extraLineFragmentRect
            if extra.height > 0 {
                return extra
            }
            return layoutManager.lineFragmentRect(forGlyphAt: glyphCount - 1, effectiveRange: nil)
        }

        let glyphIndex = min(layoutManager.glyphIndexForCharacter(at: clamped), glyphCount - 1)
        return layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
    }

    private func scriveningsInsertionIndex(
        atContainerPoint point: NSPoint,
        in layoutManager: NSLayoutManager,
        container: NSTextContainer
    ) -> Int {
        var fraction: CGFloat = 0
        let glyphIndex = layoutManager.glyphIndex(
            for: point,
            in: container,
            fractionOfDistanceThroughGlyph: &fraction
        )
        let nsLength = (string as NSString).length
        guard glyphIndex < layoutManager.numberOfGlyphs else { return nsLength }
        let charIndex = layoutManager.characterIndexForGlyph(at: glyphIndex)
        if fraction > 0.5, charIndex < nsLength {
            let range = (string as NSString).rangeOfComposedCharacterSequence(at: charIndex)
            let next = range.upperBound
            if next <= nsLength, (string as NSString).character(at: charIndex) != 0x0A {
                return next
            }
        }
        return charIndex
    }
}
