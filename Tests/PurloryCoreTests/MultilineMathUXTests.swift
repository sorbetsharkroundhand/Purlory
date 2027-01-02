import AppKit
@testable import PurloryCore
@testable import PurloryDocumentEngine
@testable import PurloryWorkspaceUI
import XCTest

/// Regression coverage for GitHub Issue #324:
/// Unified multiline display math rendering, single rounded box & single badge,
/// compact vertical height, clean edit-mode height reset, dedicated non-overlapping
/// live preview slot, and predictable multiline LaTeX rendering without mutating source.
@MainActor
final class MultilineMathUXTests: XCTestCase {
    private func makeEditor(width: CGFloat = 700, height: CGFloat = 900) -> BlockTextView {
        let storage = NSTextStorage()
        let layoutManager = PurloryLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(
            containerSize: NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        )
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)
        let view = BlockTextView(
            frame: NSRect(x: 0, y: 0, width: width, height: height),
            textContainer: container
        )
        storage.delegate = view
        view.allowsUndo = true

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width + 60, height: height),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: width + 60, height: height))
        window.contentView?.addSubview(view)
        window.makeFirstResponder(view)
        addTeardownBlock { @MainActor in
            window.contentView = nil
            window.close()
        }
        return view
    }

    private func paragraphRanges(in view: BlockTextView) -> [NSRange] {
        let ns = view.string as NSString
        guard ns.length > 0 else { return [] }
        var result: [NSRange] = []
        var loc = 0
        while loc < ns.length {
            let para = ns.paragraphRange(for: NSRange(location: loc, length: 0))
            result.append(para)
            loc = para.upperBound
        }
        return result
    }

    private func ensureFullLayout(_ view: BlockTextView) {
        if let lm = view.layoutManager, let tc = view.textContainer {
            lm.ensureLayout(for: tc)
        }
    }

    private func bitmapColor(
        atViewPoint point: NSPoint,
        in bitmap: NSBitmapImageRep,
        view: NSView
    ) -> NSColor? {
        let scaleX = CGFloat(bitmap.pixelsWide) / max(1, view.bounds.width)
        let scaleY = CGFloat(bitmap.pixelsHigh) / max(1, view.bounds.height)
        let px = min(max(0, Int(round(point.x * scaleX))), bitmap.pixelsWide - 1)
        let py = min(max(0, Int(round(point.y * scaleY))), bitmap.pixelsHigh - 1)
        return bitmap.colorAt(x: px, y: py)?.usingColorSpace(.sRGB)
    }

    // MARK: 1. Compact rendered height & zero inter-line paragraph spacing bloat

    func testCollapsedMultilineMathHasCompactRenderedHeightWithoutInterLineSpacingBloat() throws {
        let view = makeEditor()
        view.load(markdown: "$$\na + b\nc + d\n$$\nTail")
        let ns = view.string as NSString
        let tailLoc = ns.range(of: "Tail").location
        view.setSelectedRange(NSRange(location: tailLoc, length: 0))
        view.refreshRenderedBlocks()
        ensureFullLayout(view)

        let paras = paragraphRanges(in: view)
        XCTAssertEqual(paras.count, 5)
        let groupRange = NSRange(location: paras[0].location, length: paras[3].upperBound - paras[0].location)
        let storage = try XCTUnwrap(view.textStorage)

        // Verify no inter-line 10pt+10pt paragraph spacing bloat inside the group.
        let openStyle = try XCTUnwrap(storage.attribute(
            .paragraphStyle,
            at: paras[0].location,
            effectiveRange: nil
        ) as? NSParagraphStyle)
        let mid1Style = try XCTUnwrap(storage.attribute(
            .paragraphStyle,
            at: paras[1].location,
            effectiveRange: nil
        ) as? NSParagraphStyle)
        let mid2Style = try XCTUnwrap(storage.attribute(
            .paragraphStyle,
            at: paras[2].location,
            effectiveRange: nil
        ) as? NSParagraphStyle)
        let closeStyle = try XCTUnwrap(storage.attribute(
            .paragraphStyle,
            at: paras[3].location,
            effectiveRange: nil
        ) as? NSParagraphStyle)

        XCTAssertGreaterThan(openStyle.paragraphSpacingBefore, 0, "First line should keep outer top spacing")
        XCTAssertEqual(openStyle.paragraphSpacing, 0, "Opening line must not add inter-line bottom spacing")
        XCTAssertEqual(mid1Style.paragraphSpacingBefore, 0, "Interior lines must not add top spacing")
        XCTAssertEqual(mid1Style.paragraphSpacing, 0, "Interior lines must not add bottom spacing")
        XCTAssertEqual(mid2Style.paragraphSpacingBefore, 0, "Interior lines must not add top spacing")
        XCTAssertEqual(mid2Style.paragraphSpacing, 0, "Interior lines must not add bottom spacing")
        XCTAssertEqual(closeStyle.paragraphSpacingBefore, 0, "Closing line must not add inter-line top spacing")
        XCTAssertGreaterThan(closeStyle.paragraphSpacing, 0, "Closing line should keep outer bottom spacing")

        for idx in 0 ..< 4 {
            let style = try XCTUnwrap(storage.attribute(
                .paragraphStyle,
                at: paras[idx].location,
                effectiveRange: nil
            ) as? NSParagraphStyle)
            XCTAssertEqual(style.lineSpacing, 0, "Collapsed math members must not inflate with body lineSpacing")
        }

        // Verify total rendered height is compact (proportional to actual rendered image + padding, far below old
        // ~238pt bloat).
        let render = try XCTUnwrap(view.mathRenders.first)
        XCTAssertEqual(render.range, groupRange)
        let expectedCoreHeight = view.displayHeight(of: render.image) + BlockTextView.mathBoxMargin * 2 + 4
        let groupContentRect = try XCTUnwrap(view.mathSourceRectInView(groupRange))
        let tailRect = try XCTUnwrap(view.mathSourceRectInView(paras[4]))
        let occupiedVerticalSpan = tailRect.minY - groupContentRect.minY

        XCTAssertEqual(
            groupContentRect.height,
            expectedCoreHeight,
            accuracy: 6,
            "Collapsed multiline math box height (\(groupContentRect.height)pt) should tightly match equation + padding (\(expectedCoreHeight)pt)"
        )
        XCTAssertLessThan(
            occupiedVerticalSpan,
            expectedCoreHeight + 20,
            "Collapsed multiline math vertical span (\(occupiedVerticalSpan)pt) should stay compact around rendered equation (\(expectedCoreHeight)pt)"
        )
        XCTAssertLessThan(
            occupiedVerticalSpan,
            110,
            "Collapsed 4-line multiline math must eliminate the ~238pt vertical void"
        )
    }

    func testCollapsedSingleEquationMultilineMathDoesNotForce28ptPerMemberFloor() throws {
        let view = makeEditor()
        view.load(markdown: "$$\na + b\n$$\nTail")
        let ns = view.string as NSString
        view.setSelectedRange(NSRange(location: ns.range(of: "Tail").location, length: 0))
        view.refreshRenderedBlocks()
        ensureFullLayout(view)

        let paras = paragraphRanges(in: view)
        let storage = try XCTUnwrap(view.textStorage)
        for idx in 0 ..< 3 {
            let style = try XCTUnwrap(storage.attribute(
                .paragraphStyle,
                at: paras[idx].location,
                effectiveRange: nil
            ) as? NSParagraphStyle)
            XCTAssertLessThan(
                style.minimumLineHeight,
                28,
                "Collapsed single-equation 3-line group must not force a 28pt floor on every member"
            )
            XCTAssertGreaterThan(
                style.maximumLineHeight,
                0,
                "Collapsed members must cap line height to prevent natural font bloat"
            )
        }

        let groupRange = NSRange(location: paras[0].location, length: paras[2].upperBound - paras[0].location)
        let groupContentRect = try XCTUnwrap(view.mathSourceRectInView(groupRange))
        let tailRect = try XCTUnwrap(view.mathSourceRectInView(paras[3]))
        XCTAssertLessThan(groupContentRect.height, 60)
        XCTAssertLessThan(tailRect.minY - groupContentRect.minY, 68)
    }

    // MARK: 2. Edit-mode height reset & clean re-collapse

    func testEnteringAndExitingEditModeResetsAndRestoresGroupLineHeightsCleanly() throws {
        let view = makeEditor()
        view.load(markdown: "$$\na + b\nc + d\n$$\nTail")
        let ns = view.string as NSString
        let tailLoc = ns.range(of: "Tail").location
        view.setSelectedRange(NSRange(location: tailLoc, length: 0))
        view.refreshRenderedBlocks()
        ensureFullLayout(view)

        let paras = paragraphRanges(in: view)
        let storage = try XCTUnwrap(view.textStorage)

        // Initially collapsed: rendered height overrides are active.
        XCTAssertEqual(view.mathRenders.count, 1)
        for idx in 0 ..< 4 {
            let collapsedStyle = try XCTUnwrap(storage.attribute(
                .paragraphStyle,
                at: paras[idx].location,
                effectiveRange: nil
            ) as? NSParagraphStyle)
            XCTAssertGreaterThan(collapsedStyle.minimumLineHeight, 0)
        }

        // Enter edit mode by placing caret inside `a + b`.
        let abLoc = ns.range(of: "a + b").location
        view.setSelectedRange(NSRange(location: abLoc, length: 0))
        view.refreshRenderedBlocks()
        ensureFullLayout(view)

        XCTAssertTrue(view.mathRenders.isEmpty, "Entering edit mode should reveal source lines")
        for idx in 0 ..< 4 {
            let editStyle = try XCTUnwrap(storage.attribute(
                .paragraphStyle,
                at: paras[idx].location,
                effectiveRange: nil
            ) as? NSParagraphStyle)
            XCTAssertEqual(
                editStyle.minimumLineHeight,
                0,
                "Entering edit mode must clear temporary rendered minimumLineHeight on member \(idx)"
            )
            XCTAssertEqual(
                editStyle.maximumLineHeight,
                idx == 0 || idx == 3 ? 1 : 0,
                "Only hidden fence paragraphs may retain a compact height on member \(idx)"
            )
            XCTAssertLessThanOrEqual(editStyle.lineSpacing, 5, "Edit-mode math lines should use compact line spacing")
        }
        // Interior lines must still have zero inter-line paragraph spacing in edit mode.
        let editOpen = try XCTUnwrap(storage.attribute(
            .paragraphStyle,
            at: paras[0].location,
            effectiveRange: nil
        ) as? NSParagraphStyle)
        let editMid = try XCTUnwrap(storage.attribute(
            .paragraphStyle,
            at: paras[1].location,
            effectiveRange: nil
        ) as? NSParagraphStyle)
        let editClose = try XCTUnwrap(storage.attribute(
            .paragraphStyle,
            at: paras[3].location,
            effectiveRange: nil
        ) as? NSParagraphStyle)
        XCTAssertEqual(editOpen.paragraphSpacing, 0)
        XCTAssertEqual(editMid.paragraphSpacingBefore, 0)
        XCTAssertEqual(editMid.paragraphSpacing, 0)
        XCTAssertEqual(editClose.paragraphSpacingBefore, 0)

        // Leave edit mode: must re-collapse cleanly.
        view.setSelectedRange(NSRange(location: tailLoc, length: 0))
        view.refreshRenderedBlocks()
        ensureFullLayout(view)

        XCTAssertEqual(view.mathRenders.count, 1)
        for idx in 0 ..< 4 {
            let recollapsed = try XCTUnwrap(storage.attribute(
                .paragraphStyle,
                at: paras[idx].location,
                effectiveRange: nil
            ) as? NSParagraphStyle)
            XCTAssertGreaterThan(recollapsed.minimumLineHeight, 0)
            XCTAssertGreaterThan(recollapsed.maximumLineHeight, 0)
        }
    }

    // MARK: 3. Dedicated non-overlapping live preview placement & dismissal

    func testLivePreviewOccupiesDedicatedNonOverlappingSlotBelowMathBlockAndDismissesCleanly() throws {
        let view = makeEditor()
        view.load(markdown: "$$\na + b\nc + d\n$$\nBody after math")
        let ns = view.string as NSString
        let abLoc = ns.range(of: "a + b").location
        let tailLoc = ns.range(of: "Body after math").location

        // Enter edit mode.
        view.setSelectedRange(NSRange(location: abLoc, length: 0))
        view.refreshRenderedBlocks()
        ensureFullLayout(view)

        let paras = paragraphRanges(in: view)
        let groupRange = NSRange(location: paras[0].location, length: paras[3].upperBound - paras[0].location)

        // Present live preview synchronously.
        view.presentMathPreview(source: "\na + b\nc + d\n", in: groupRange)
        ensureFullLayout(view)

        let host = try XCTUnwrap(
            view.mediaState.mathPreviewHost,
            "Live preview host should be created while editing math"
        )
        XCTAssertTrue(host.superview === view, "Live preview should be attached to the editor view")
        XCTAssertGreaterThan(host.frame.width, 20)
        XCTAssertGreaterThan(host.frame.height, 20)

        // Compute the actual source editing lines bounding rect (using glyph bounds of each source line).
        let lm = try XCTUnwrap(view.layoutManager)
        let tc = try XCTUnwrap(view.textContainer)
        var sourceLinesRect = NSRect.null
        for idx in 0 ..< 4 {
            let contentRange = NSRange(
                location: paras[idx].location,
                length: (view.paragraphContent(paras[idx]) as NSString).length
            )
            let glyphs = lm.glyphRange(forCharacterRange: contentRange, actualCharacterRange: nil)
            let rect = lm.boundingRect(forGlyphRange: glyphs, in: tc)
                .offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
            sourceLinesRect = sourceLinesRect.union(rect)
        }
        let nextProseRect = try XCTUnwrap(view.paragraphRectInView(paras[4]))

        XCTAssertFalse(
            host.frame.intersects(sourceLinesRect),
            "Live preview \(host.frame) must not intersect math source editing lines \(sourceLinesRect)"
        )
        XCTAssertGreaterThanOrEqual(
            host.frame.minY,
            sourceLinesRect.maxY,
            "Dedicated live preview slot should sit strictly below the math source lines"
        )
        XCTAssertFalse(
            host.frame.intersects(nextProseRect),
            "Live preview \(host.frame) must not overlap following prose \(nextProseRect)"
        )
        XCTAssertLessThanOrEqual(
            host.frame.maxY,
            nextProseRect.minY,
            "Live preview must stay above the following prose paragraph"
        )

        // Exiting edit mode dismisses the preview and reclaims the reserved slot spacing.
        view.setSelectedRange(NSRange(location: tailLoc, length: 0))
        view.refreshRenderedBlocks()
        ensureFullLayout(view)

        XCTAssertNil(
            view.mediaState.mathPreviewHost?.superview,
            "Preview should be dismissed after leaving math edit mode"
        )
        let storage = try XCTUnwrap(view.textStorage)
        let closeAfterDismiss = try XCTUnwrap(storage.attribute(
            .paragraphStyle,
            at: paras[3].location,
            effectiveRange: nil
        ) as? NSParagraphStyle)
        XCTAssertLessThanOrEqual(
            closeAfterDismiss.paragraphSpacing,
            12,
            "Reserved preview slot spacing must be reclaimed on dismissal"
        )
    }

    // MARK: 4. Unified single rounded box (continuous background across group, separated across adjacent groups)

    func testMultilineMathDrawsOneUnifiedBackgroundBoxAndSeparatesAdjacentGroups() throws {
        let view = makeEditor(width: 600, height: 600)
        view.load(markdown: "$$\na + b\nc + d\n$$\n$$\ne + f\n$$")
        // Focus first group so it is in edit mode (not collapsed into rendered image).
        let ns = view.string as NSString
        let abLoc = ns.range(of: "a + b").location
        view.setSelectedRange(NSRange(location: abLoc, length: 0))
        view.refreshRenderedBlocks()
        ensureFullLayout(view)

        let paras = paragraphRanges(in: view)
        XCTAssertEqual(paras.count, 7)

        // Render editor into bitmap and verify there is NO canvas-colored gap between line 0 and line 1
        // inside the first unified math group.
        view.drawsBackground = true
        view.backgroundColor = .white
        view.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)

        let lm = try XCTUnwrap(view.layoutManager)
        let tc = try XCTUnwrap(view.textContainer)
        let line0Glyphs = lm.glyphRange(
            forCharacterRange: NSRange(location: paras[0].location, length: 2),
            actualCharacterRange: nil
        )
        let line1Glyphs = lm.glyphRange(
            forCharacterRange: NSRange(location: paras[1].location, length: 5),
            actualCharacterRange: nil
        )
        let line0Rect = lm.lineFragmentRect(forGlyphAt: line0Glyphs.location, effectiveRange: nil)
            .offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
        let line1Rect = lm.lineFragmentRect(forGlyphAt: line1Glyphs.location, effectiveRange: nil)
            .offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)

        // Sample a vertical strip near the left interior edge of the math box (x = origin.x + 12)
        // where no text glyphs exist, from midY of line 0 to midY of line 1.
        let sampleX = view.textContainerOrigin.x + tc.lineFragmentPadding + 10
        let startY = Int(round(line0Rect.midY))
        let endY = Int(round(line1Rect.midY))
        XCTAssertGreaterThan(endY, startY)

        let expectedFill = try XCTUnwrap(bitmapColor(
            atViewPoint: NSPoint(x: sampleX, y: CGFloat(startY)),
            in: bitmap,
            view: view
        ))
        let canvasColor = try XCTUnwrap(bitmapColor(
            atViewPoint: NSPoint(x: sampleX, y: view.bounds.height - 10),
            in: bitmap,
            view: view
        ))
        // Sanity check that the math box background is visibly distinct from the blank canvas.
        let boxDelta = abs(expectedFill.redComponent - canvasColor.redComponent)
            + abs(expectedFill.greenComponent - canvasColor.greenComponent)
            + abs(expectedFill.blueComponent - canvasColor.blueComponent)
        XCTAssertGreaterThan(boxDelta, 0.01, "Math edit box should fill with distinct background color")

        // Every point vertically between line 0 and line 1 inside the group must match the unified box fill (no gap!).
        for y in startY ... endY {
            let px = try XCTUnwrap(bitmapColor(atViewPoint: NSPoint(x: sampleX, y: CGFloat(y)), in: bitmap, view: view))
            let diff = abs(px.redComponent - expectedFill.redComponent)
                + abs(px.greenComponent - expectedFill.greenComponent)
                + abs(px.blueComponent - expectedFill.blueComponent)
            XCTAssertLessThan(diff, 0.02, "Found visual box split/gap at y=\(y) inside unified multiline math group")
        }
    }

    // MARK: 5. Predictable multiline LaTeX rendering without mutating Markdown source

    func testPlainMultilineLatexRendersStackedRowsWithoutMutatingMarkdownSource() throws {
        let single = MathRenderer.render(latex: "a + b", color: .black, fontSize: 18)
        XCTAssertNil(single.error)
        let singleImage = try XCTUnwrap(single.image)

        let plainMultiline = MathRenderer.render(latex: "a + b\nc + d", color: .black, fontSize: 18)
        XCTAssertNil(plainMultiline.error, "Plain multiline LaTeX should render without error")
        let multiImage = try XCTUnwrap(plainMultiline.image)

        XCTAssertGreaterThan(
            multiImage.size.height,
            singleImage.size.height * 1.4,
            "Plain multi-line `a + b\\nc + d` (\(multiImage.size.height)pt) must render taller than single-line `a + b` (\(singleImage.size.height)pt) instead of collapsing horizontally"
        )

        // Explicit environments & explicit `\\` must continue rendering cleanly.
        let explicitSamples = [
            #"\begin{aligned}a &= b \\ c &= d\end{aligned}"#,
            #"\begin{gather}a + b \\ c + d\end{gather}"#,
            #"\begin{cases}x & x > 0 \\ 0 & x \le 0\end{cases}"#,
            #"\begin{pmatrix}1 & 2 \\ 3 & 4\end{pmatrix}"#,
            "a + b \\\\\nc + d",
            "\\frac{\n  a + b\n}{\n  c + d\n}"
        ]
        for sample in explicitSamples {
            let rendered = MathRenderer.render(latex: sample, color: .black, fontSize: 18)
            XCTAssertNil(rendered.error, "Explicit LaTeX sample failed: \(sample) -> \(rendered.error ?? "")")
            XCTAssertNotNil(rendered.image, "Explicit LaTeX sample produced nil image: \(sample)")
        }

        // Underlying Markdown source in BlockTextView must remain completely unmodified.
        let view = makeEditor()
        let rawMarkdown = "$$\na + b\nc + d\n$$\nTail"
        view.load(markdown: rawMarkdown)
        let ns = view.string as NSString
        view.setSelectedRange(NSRange(location: ns.range(of: "Tail").location, length: 0))
        view.refreshRenderedBlocks()

        XCTAssertEqual(view.mathRenders.count, 1)
        XCTAssertEqual(
            view.serialize(),
            rawMarkdown,
            "Render-only multiline normalization must never mutate Markdown source"
        )
    }

    func testMathVisualGroupsMergeContiguousMultilineBlockAndSeparateAdjacentOrStandaloneBlocks() throws {
        let view = makeEditor()
        view.load(markdown: "$$x^2$$\n$$\na + b\nc + d\n$$\n$$\ne + f\n$$")
        let storage = try XCTUnwrap(view.textStorage)
        let lm = try XCTUnwrap(view.layoutManager as? PurloryLayoutManager)
        let paras = paragraphRanges(in: view)
        XCTAssertEqual(paras.count, 8)

        let fullRange = NSRange(location: 0, length: storage.length)
        let groups = lm.mathVisualGroups(in: fullRange, storage: storage, view: view)
        XCTAssertEqual(
            groups.count,
            3,
            "Standalone single-line math + two back-to-back multiline groups must form 3 distinct visual boxes"
        )

        // Group 0: standalone single-line `$$x^2$$`
        XCTAssertEqual(groups[0].range, paras[0])
        XCTAssertEqual(groups[0].badgeParagraphLocation, paras[0].location)
        XCTAssertFalse(groups[0].isMultilineGroup)

        // Group 1: 4-line `$$\na + b\nc + d\n$$` -> ONE unified box, ONE badge on first (`open`) line only
        let group1Expected = NSRange(location: paras[1].location, length: paras[4].upperBound - paras[1].location)
        XCTAssertEqual(groups[1].range, group1Expected)
        XCTAssertEqual(groups[1].badgeParagraphLocation, paras[1].location)
        XCTAssertTrue(groups[1].isMultilineGroup)

        // Group 2: 3-line `$$\ne + f\n$$` -> distinct second unified box, ONE badge on its own `open` line
        let group2Expected = NSRange(location: paras[5].location, length: paras[7].upperBound - paras[5].location)
        XCTAssertEqual(groups[2].range, group2Expected)
        XCTAssertEqual(groups[2].badgeParagraphLocation, paras[5].location)
        XCTAssertTrue(groups[2].isMultilineGroup)

        // Partial glyph redraw anchored strictly on an interior `mid` line still resolves the full group and keeps
        // badge on `open`.
        let midOnlyGroups = lm.mathVisualGroups(in: paras[2], storage: storage, view: view)
        let group1FromMid = try XCTUnwrap(midOnlyGroups.first { NSIntersectionRange($0.range, paras[2]).length > 0 })
        XCTAssertEqual(group1FromMid.range, group1Expected)
        XCTAssertEqual(group1FromMid.badgeParagraphLocation, paras[1].location)
    }

    func testRenderingSourcePreservesExplicitLatexAndNormalizesPlainMultilineDisplayOnly() {
        XCTAssertEqual(
            MathRenderer.renderingSource("a + b\nc + d", labelMode: .display),
            "\\begin{gather}a + b \\\\ c + d\\end{gather}"
        )
        XCTAssertEqual(
            MathRenderer.renderingSource("\n  a + b \n  c + d \n", labelMode: .display),
            "\\begin{gather}a + b \\\\ c + d\\end{gather}"
        )
        // Inline mode never wraps in a display gather environment.
        XCTAssertEqual(
            MathRenderer.renderingSource("a + b\nc + d", labelMode: .text),
            "a + b\nc + d"
        )
        // Single-line display source stays verbatim.
        XCTAssertEqual(
            MathRenderer.renderingSource("a + b", labelMode: .display),
            "a + b"
        )
        // Explicit environments, explicit `\\`, and multi-line single expressions stay verbatim.
        let verbatimSamples = [
            #"\begin{aligned}a &= b \\ c &= d\end{aligned}"#,
            #"\begin{gather}a + b \\ c + d\end{gather}"#,
            #"\begin{cases}x & x > 0 \\ 0 & x \le 0\end{cases}"#,
            #"\begin{pmatrix}1 & 2 \\ 3 & 4\end{pmatrix}"#,
            "a + b \\\\\nc + d",
            "\\frac{\n  a + b\n}{\n  c + d\n}"
        ]
        for sample in verbatimSamples {
            XCTAssertEqual(
                MathRenderer.renderingSource(sample, labelMode: .display),
                sample,
                "Explicit LaTeX must be preserved verbatim: \(sample)"
            )
        }
    }

    func testEmptyMultilineMathScaffoldPreviewShowsHintWithoutOverlappingSourceLines() throws {
        let view = makeEditor()
        view.load(markdown: "$$\n\n$$\nAfter")
        let paras = paragraphRanges(in: view)
        let groupRange = NSRange(location: paras[0].location, length: paras[2].upperBound - paras[0].location)

        view.setSelectedRange(NSRange(location: paras[1].location, length: 0))
        view.refreshRenderedBlocks()
        ensureFullLayout(view)

        view.presentMathPreview(source: "\n\n", in: groupRange)
        ensureFullLayout(view)

        let host = try XCTUnwrap(view.mediaState.mathPreviewHost)
        XCTAssertTrue(host.superview === view)
        XCTAssertFalse(host.rootView.isError, "Empty multiline scaffold should show hint, not syntax error")
        XCTAssertNotNil(host.rootView.message)

        let sourceRect = try XCTUnwrap(view.mathSourceRectInView(groupRange))
        let afterRect = try XCTUnwrap(view.paragraphRectInView(paras[3]))
        XCTAssertFalse(host.frame.intersects(sourceRect))
        XCTAssertGreaterThanOrEqual(host.frame.minY, sourceRect.maxY)
        XCTAssertLessThanOrEqual(host.frame.maxY, afterRect.minY)
    }

    func testSingleLineDisplayMathPreviewDoesNotOverlapSourceOrFollowingProseAndAdaptsTheme() throws {
        let view = makeEditor()
        view.load(markdown: "$$E = mc^2$$\nFollowing prose line")
        let paras = paragraphRanges(in: view)
        XCTAssertEqual(paras.count, 2)

        view.setSelectedRange(NSRange(location: 1, length: 0))
        view.refreshRenderedBlocks()
        ensureFullLayout(view)

        view.presentMathPreview(source: "E = mc^2", in: paras[0])
        ensureFullLayout(view)

        let host = try XCTUnwrap(view.mediaState.mathPreviewHost)
        XCTAssertTrue(host.superview === view)
        let sourceRect = try XCTUnwrap(view.mathSourceRectInView(paras[0]))
        let proseRect = try XCTUnwrap(view.mathSourceRectInView(paras[1]))
        XCTAssertFalse(host.frame.intersects(sourceRect))
        XCTAssertGreaterThanOrEqual(host.frame.minY, sourceRect.maxY)
        XCTAssertFalse(host.frame.intersects(proseRect))
        XCTAssertLessThanOrEqual(host.frame.maxY, proseRect.minY)

        // Switching theme and restyling updates the live preview immediately without losing placement.
        view.palette = .dark
        view.restyleAll()
        ensureFullLayout(view)
        let updatedHost = try XCTUnwrap(view.mediaState.mathPreviewHost)
        XCTAssertTrue(updatedHost.superview === view)
        XCTAssertEqual(updatedHost.rootView.theme, .dark)
        let updatedSource = try XCTUnwrap(view.mathSourceRectInView(paras[0]))
        let updatedProse = try XCTUnwrap(view.mathSourceRectInView(paras[1]))
        XCTAssertFalse(updatedHost.frame.intersects(updatedSource))
        XCTAssertFalse(updatedHost.frame.intersects(updatedProse))
    }

    func testAdjacentUnrenderedMultilineMathGroupsDrawSeparateBoxesWithGapBetweenThem() throws {
        let view = makeEditor(width: 600, height: 600)
        // Two back-to-back empty multiline math blocks (both unrendered) must draw two distinct rounded boxes.
        view.load(markdown: "$$\n\n$$\n$$\n\n$$")
        view.refreshRenderedBlocks()
        ensureFullLayout(view)

        let paras = paragraphRanges(in: view)
        XCTAssertEqual(paras.count, 6)
        let group1Rect = try XCTUnwrap(view.mathSourceRectInView(
            NSRange(location: paras[0].location, length: paras[2].upperBound - paras[0].location)
        ))
        let group2Rect = try XCTUnwrap(view.mathSourceRectInView(
            NSRange(location: paras[3].location, length: paras[5].upperBound - paras[3].location)
        ))
        XCTAssertGreaterThan(
            group2Rect.minY - group1Rect.maxY,
            BlockTextView.mathBoxVerticalInset * 2,
            "Adjacent multiline math groups must have enough outer spacing to keep their rounded boxes visually separated"
        )

        view.drawsBackground = true
        view.backgroundColor = .white
        view.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)

        let tc = try XCTUnwrap(view.textContainer)
        let sampleX = view.textContainerOrigin.x + tc.lineFragmentPadding + 10
        let gapY = (group1Rect.maxY + group2Rect.minY) / 2
        let gapColor = try XCTUnwrap(bitmapColor(atViewPoint: NSPoint(x: sampleX, y: gapY), in: bitmap, view: view))
        let canvasColor = try XCTUnwrap(bitmapColor(
            atViewPoint: NSPoint(x: sampleX, y: view.bounds.height - 10),
            in: bitmap,
            view: view
        ))
        let diffFromCanvas = abs(gapColor.redComponent - canvasColor.redComponent)
            + abs(gapColor.greenComponent - canvasColor.greenComponent)
            + abs(gapColor.blueComponent - canvasColor.blueComponent)
        XCTAssertLessThan(
            diffFromCanvas,
            0.01,
            "Midpoint between two adjacent multiline math groups must be blank canvas, not merged box fill"
        )
    }
}

extension MultilineMathUXTests {
    func testGraphHasOneOwnerAcrossNarrowRestyleAndAdjacentTallFormula() async throws {
        let view = makeEditor(width: 470)
        let source = "$$\nf(x)=x^3-3ax\ng(x)=3x^2-3a\n$$\n$$y=\\frac{a}{x}$$\nAfter"
        view.load(markdown: source)
        let paras = paragraphRanges(in: view)
        view.setSelectedRange(NSRange(location: paras[1].location, length: 0))
        let graph = try await waitForGraph(in: view)
        let host = try XCTUnwrap(view.mediaState.mathPreviewHost)
        graph.toggle()
        graph.setParameter("a", value: -2, quality: .settled)
        XCTAssertEqual(graph.values, ["a": -2])
        view.setFrameSize(NSSize(width: 310, height: 900))
        view.palette = .dark
        view.restyleAll()
        ensureFullLayout(view)
        XCTAssertTrue(graph.isExpanded)
        XCTAssertTrue(host === view.mediaState.mathPreviewHost)
        XCTAssertLessThanOrEqual(host.frame.maxX, view.bounds.maxX)
        XCTAssertLessThanOrEqual(host.frame.maxY, try XCTUnwrap(view.mathSourceRectInView(paras[4])).minY)
        view.setSelectedRange(NSRange(location: paras[4].location, length: 0))
        _ = try await waitForGraph(in: view)
        XCTAssertFalse(graph.isExpanded)
        XCTAssertEqual(graph.values, ["a": 1])
        graph.toggle()
        XCTAssertLessThanOrEqual(host.frame.maxY, try XCTUnwrap(view.mathSourceRectInView(paras[5])).minY)
        view.window?.makeFirstResponder(nil)
        view.refreshRenderedBlocks()
        XCTAssertNil(host.superview)
        XCTAssertNil(graph.program)
        XCTAssertEqual(view.serialize(), source)
    }
}

extension MultilineMathUXTests {
    func testGraphResamplesOnceWhenSplitWidthSettlesAndLabelsUnnamedCurves() async throws {
        let view = makeEditor(width: 510)
        let body = "$$\ny=ax\ny=x^2\n$$\nAfter"
        view.load(markdown: body)
        view.commitDeferredTextContainerWidth()
        view.setSelectedRange(NSRange(location: 4, length: 0))
        let graph = try await waitForGraph(in: view)
        let host = try XCTUnwrap(view.mediaState.mathPreviewHost)
        graph.toggle()
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while graph.scene == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNotNil(graph.scene)
        XCTAssertEqual(host.rootView.labels, ["y1", "y2"])
        let initialWidth = host.frame.width
        let trace = EditorInputTraceRecorder()
        view.inputTraceRecorder = trace
        view.isLiveReflowAnimating = true
        for width in [470, 430, 390] {
            view.setFrameSize(NSSize(width: width, height: 900))
            view.repositionMathPreviewIfNeeded()
            XCTAssertEqual(host.frame.width, initialWidth, accuracy: 0.5)
        }
        view.isLiveReflowAnimating = false
        ensureFullLayout(view)
        view.repositionMathPreviewIfNeeded()
        view.repositionMathPreviewIfNeeded()
        XCTAssertLessThan(host.frame.width, initialWidth)
        try await Task.sleep(for: .milliseconds(250))
        let samples = trace.finish().samples.filter { $0.kind == "phase.begin.graphSample" }
        XCTAssertEqual(samples.count, 1)
        XCTAssertEqual(view.serialize(), body)
    }
}

extension MultilineMathUXTests {
    func testMalformedNeighborCannotDismissTheActiveGraphDuringRestyle() async throws {
        let view = makeEditor(width: 530)
        let source = "$$y=ax$$\n$$\\frac{1{$$\nAfter"
        view.load(markdown: source)
        view.setSelectedRange(NSRange(location: 2, length: 0))
        let graph = try await waitForGraph(in: view)
        let host = try XCTUnwrap(view.mediaState.mathPreviewHost)
        graph.toggle()
        graph.setParameter("a", value: 2, quality: .settled)
        graph.focusControl()
        let focused = try XCTUnwrap(view.window?.firstResponder)
        XCTAssertFalse(focused === view)
        let selection = view.selectedRange()
        view.invalidateMediaIndex()
        view.restyleAll()
        ensureFullLayout(view)
        XCTAssertEqual(view.mathRenderErrors.count, 1)
        XCTAssertTrue(graph.isExpanded)
        XCTAssertEqual(graph.values["a"], 2)
        XCTAssertTrue(host === view.mediaState.mathPreviewHost)
        XCTAssertTrue(view.window?.firstResponder === focused)
        XCTAssertEqual(view.selectedRange(), selection)
        XCTAssertEqual(view.serialize(), source)
    }
}

extension MultilineMathUXTests {
    func testSavedPlotsReserveSpaceOnColdLoadIncludingAdjacentGroupsAndEOF() throws {
        let view = makeEditor()
        let block = "$$\n% plot: v=1, a=2\ny=ax\n$$"
        let source = "Intro\n" + block + "\n" + block
        view.load(markdown: source)
        view.setSelectedRange(NSRange(location: 0, length: 0))
        view.refreshRenderedBlocks()
        ensureFullLayout(view)
        XCTAssertEqual(view.mathRenders.count, 2)
        XCTAssertNil(view.overlayState.mathPreviewReservedRange)
        XCTAssertNil(view.mediaState.mathPreviewHost)
        for render in view.mathRenders {
            let row = try XCTUnwrap(view.mathSourceRectInView(render.range))
            let equation = try XCTUnwrap(view.mathDrawnRect(forParagraphAt: render.range.location))
            XCTAssertGreaterThanOrEqual(row.maxY - equation.maxY, (row.width - 32) / 2.5)
        }
        XCTAssertEqual(view.serialize(), source)
    }
}

extension MultilineMathUXTests {
    func testSavedPlotsSwitchToOneEditingFooterThenRestoreSavedGeometry() throws {
        let view = makeEditor()
        let block = "$$\n% plot: a=2\ny=ax\n$$"
        let source = "Intro\n" + block + "\n" + block + "\nTail"
        view.load(markdown: source)
        let first = try XCTUnwrap(view.mathRenders.first)
        let second = try XCTUnwrap(view.mathRenders.last)
        let plot = try XCTUnwrap(view.plotDrawnRect(forParagraphAt: first.range.location))
        let next = try XCTUnwrap(view.mathDrawnRect(forParagraphAt: second.range.location))
        let formula = try XCTUnwrap(view.mathDrawnRect(forParagraphAt: first.range.location))
        XCTAssertLessThan(formula.maxY + BlockTextView.mathBoxMargin, plot.minY)
        XCTAssertLessThan(plot.maxY, next.minY - BlockTextView.mathBoxMargin)
        XCTAssertTrue(view.activateSavedPlot(at: .init(x: plot.midX, y: plot.maxY - 5)))
        let pending = try XCTUnwrap(view.mediaState.mathPreviewPending)
        XCTAssertEqual(pending.para, first.range)
        XCTAssertNil(view.plotDrawnRect(forParagraphAt: first.range.location))
        view.presentMathPreview(source: pending.source, in: pending.para)
        XCTAssertEqual(view.overlayState.mathPreviewReservedRange, first.range)
        view.setSelectedRange(.init(location: 0, length: 0))
        view.refreshRenderedBlocks()
        XCTAssertNil(view.overlayState.mathPreviewReservedRange)
        XCTAssertEqual(view.plotDrawnRect(forParagraphAt: first.range.location), plot)
        XCTAssertEqual(view.serialize(), source)
        view.load(markdown: source, sourceMode: true)
        XCTAssertNil(view.plotDrawnRect(forParagraphAt: first.range.location))
        view.load(markdown: "Intro\n$$\n% plot: a=nan\ny=ax\n$$")
        XCTAssertNotNil(view.mathDrawnRect(forParagraphAt: first.range.location))
        XCTAssertNil(view.plotDrawnRect(forParagraphAt: first.range.location))
    }
}
