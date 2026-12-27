import AppKit
@testable import PurloryCore
@testable import PurloryDocumentEngine
@testable import PurloryFoundation
@testable import PurloryWorkspaceUI
import QuartzCore
import SwiftUI
import XCTest

@MainActor
final class WorkspaceCraftPolishTests: XCTestCase {
    func testActiveTabWidthFitsShortTitlesWithoutTruncation() throws {
        let bar = SpatialManilaTabBarView(frame: CGRect(x: 0, y: 0, width: 740, height: SpatialManilaTabBarView.height))
        let docs = [
            WritingDocument(id: WritingDocumentID(), title: "인간문제", body: "", kind: .manuscript),
            WritingDocument(id: WritingDocumentID(), title: "Untitled", body: "", kind: .manuscript),
            WritingDocument(id: WritingDocumentID(), title: "Chapter 1", body: "", kind: .manuscript)
        ]
        bar.configure(
            documents: docs,
            active: docs[2].id,
            theme: .dark,
            quiet: false,
            typewriter: false,
            focus: false,
            canCreate: true,
            activate: { _ in },
            close: { _ in },
            create: {},
            toggleTypewriter: {},
            toggleFocus: {}
        )
        bar.layoutSubtreeIfNeeded()
        let activeTab = try XCTUnwrap(bar.tabs.last)
        let measured = ceil(("Chapter 1" as NSString).size(withAttributes: [.font: PurloryFonts.ui(
            11.5,
            weight: .semibold
        )]).width)
        XCTAssertGreaterThanOrEqual(activeTab.bounds.width - 27 - 29, measured)
    }

    func testHeaderAndTabBarShareUnifiedHeightAndCenteredControls() throws {
        XCTAssertEqual(SpatialManilaTabBarView.height, 46)
        XCTAssertEqual(SpatialTileHeaderView.height, 32)
        let bar = SpatialManilaTabBarView(frame: CGRect(x: 0, y: 0, width: 740, height: SpatialManilaTabBarView.height))
        let doc = WritingDocument(id: WritingDocumentID(), title: "Chapter 1", body: "", kind: .manuscript)
        bar.configure(
            documents: [doc],
            active: doc.id,
            theme: .dark,
            quiet: false,
            typewriter: false,
            focus: false,
            canCreate: false,
            showsSplitActions: true,
            activate: { _ in },
            close: { _ in },
            create: {},
            toggleTypewriter: {},
            toggleFocus: {}
        )
        bar.layoutSubtreeIfNeeded()
        for identifier in ["purlory.sheet.split-toggle", "purlory.sheet.close"] {
            let button = try XCTUnwrap(find(identifier, in: bar))
            XCTAssertEqual(button.frame.minY, SpatialManilaTabBarView.topPadding, accuracy: 0.5)
            XCTAssertEqual(button.frame.height, SpatialManilaTabBarView.pillHeight, accuracy: 0.5)
        }
    }

    func testActiveTabTracksEditorFocusState() throws {
        let bar = SpatialManilaTabBarView(frame: CGRect(x: 0, y: 0, width: 740, height: SpatialManilaTabBarView.height))
        let doc = WritingDocument(id: WritingDocumentID(), title: "Chapter 1", body: "", kind: .manuscript)
        bar.configure(
            documents: [doc],
            active: doc.id,
            theme: .dark,
            quiet: false,
            typewriter: false,
            focus: false,
            canCreate: true,
            editorFocused: false,
            activate: { _ in },
            close: { _ in },
            create: {},
            toggleTypewriter: {},
            toggleFocus: {}
        )
        let tab = try XCTUnwrap(bar.tabs.first)
        XCTAssertFalse(tab.editorFocused)

        bar.configure(
            documents: [doc],
            active: doc.id,
            theme: .dark,
            quiet: false,
            typewriter: false,
            focus: false,
            canCreate: true,
            editorFocused: true,
            activate: { _ in },
            close: { _ in },
            create: {},
            toggleTypewriter: {},
            toggleFocus: {}
        )
        XCTAssertTrue(tab.editorFocused)
    }

    func testDarkSurfacesMaintainThreeStepElevationAndReadableChromeTokens() {
        let dark = PurloryTheme.dark
        XCTAssertEqual(dark.frameSurface.hexValue, 0x151719)
        XCTAssertEqual(dark.workspaceSurface.hexValue, 0x0C0F11)
        XCTAssertEqual(dark.editorSurface.hexValue, 0x1E2023)
        XCTAssertEqual(dark.cardSurface.hexValue, 0x191C1E)
        XCTAssertLessThan(dark.workspaceSurface.relativeLuminance, dark.frameSurface.relativeLuminance)
        XCTAssertLessThan(dark.frameSurface.relativeLuminance, dark.cardSurface.relativeLuminance)
        XCTAssertLessThan(dark.cardSurface.relativeLuminance, dark.editorSurface.relativeLuminance)

        for theme in [PurloryTheme.light, .dark] {
            XCTAssertGreaterThanOrEqual(theme.footerInk.contrastRatio(against: theme.editorSurface), 4.5)
            XCTAssertGreaterThanOrEqual(theme.footerInk.contrastRatio(against: theme.cardSurface), 4.5)
        }

        let darkGlassBackdrop = NSColor(hex: 0x3A3A3D)
        let lightGlassBackdrop = NSColor(hex: 0xD8D6D0)
        let darkIconOverGlass = composite(PurloryTheme.dark.glassIconIdle, over: darkGlassBackdrop)
        let lightIconOverGlass = composite(PurloryTheme.light.glassIconIdle, over: lightGlassBackdrop)
        XCTAssertGreaterThanOrEqual(darkIconOverGlass.contrastRatio(against: darkGlassBackdrop), 3.0)
        XCTAssertGreaterThanOrEqual(lightIconOverGlass.contrastRatio(against: lightGlassBackdrop), 3.0)
    }

    func testWorkspaceHeadingsFollowLawOfProximity() throws {
        let editor = BlockTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        editor.editorialWorkspaceStyle = true
        editor.palette = .dark
        editor.baseFontSize = 18.5

        let h1 = editor.styleAttributes(for: .h1, checked: false)
        let h1Style = try XCTUnwrap(h1[.paragraphStyle] as? NSParagraphStyle)
        XCTAssertEqual(h1Style.paragraphSpacingBefore, round(18.5 * 1.35))
        XCTAssertEqual(h1Style.paragraphSpacing, round(18.5 * 0.55))
        XCTAssertGreaterThanOrEqual(h1Style.paragraphSpacingBefore, h1Style.paragraphSpacing * 2.0)

        let h2 = editor.styleAttributes(for: .h2, checked: false)
        let h2Style = try XCTUnwrap(h2[.paragraphStyle] as? NSParagraphStyle)
        XCTAssertEqual(h2Style.paragraphSpacingBefore, round(18.5 * 1.15))
        XCTAssertEqual(h2Style.paragraphSpacing, round(18.5 * 0.45))
        XCTAssertGreaterThanOrEqual(h2Style.paragraphSpacingBefore, h2Style.paragraphSpacing * 2.0)
        XCTAssertEqual(try XCTUnwrap(h2[.font] as? NSFont).pointSize, 18.5 * 1.12, accuracy: 0.01)
        XCTAssertEqual(h2[.foregroundColor] as? NSColor, editor.palette.workspaceMuted)
    }

    func testPouchIndexUsesRetinaHairlineContourAndLegibleGlassIcons() throws {
        let view = WorkspacePouchIndexView(frame: CGRect(x: 0, y: 0, width: 84, height: 400))
        view.configure(
            theme: .dark,
            actions: [
                WorkspacePouchAction(
                    id: "selected",
                    label: "Selected",
                    symbol: "folder",
                    selected: { true },
                    perform: {}
                ),
                WorkspacePouchAction(
                    id: "idle",
                    label: "Idle",
                    symbol: "magnifyingglass",
                    selected: { false },
                    perform: {}
                )
            ]
        )
        let contour = try XCTUnwrap(view.layer?.sublayers?.compactMap { $0 as? CAShapeLayer }.first)
        XCTAssertLessThanOrEqual(contour.lineWidth, 0.5)

        let scroll = try XCTUnwrap(view.subviews.compactMap { $0 as? NSScrollView }.first)
        let buttons = try XCTUnwrap(scroll.documentView?.subviews.compactMap { $0 as? NSButton })
        XCTAssertEqual(buttons.count, 2)
        XCTAssertEqual(buttons[1].contentTintColor, PurloryTheme.dark.glassIconIdle)
    }

    func testCaretBaselineOnMidDocumentEmptyLinesMatchesTypedBaseline() throws {
        let storage = NSTextStorage()
        let layoutManager = PurloryLayoutManager()
        let container = NSTextContainer(containerSize: NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        storage.addLayoutManager(layoutManager)
        layoutManager.addTextContainer(container)

        let editor = BlockTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), textContainer: container)
        storage.delegate = editor
        editor.editorialWorkspaceStyle = true
        editor.proseLayout = .continuous
        editor.palette = .dark
        editor.baseFontSize = 18.5
        editor.lineSpacing = 11.5
        editor.textContainerInset = NSSize(width: 48, height: 60)

        let window = NSWindow(contentRect: editor.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = editor
        defer { window.contentView = nil
            window.close()
        }
        window.makeFirstResponder(editor)

        // Case 1: mid-document empty paragraph after H1
        editor.load(markdown: "# 자료 형태는 어떻게 될까요?\n\nkey 형태\n")
        let ns = editor.string as NSString
        let emptyLoc = ns.range(of: "\n\n").location + 1
        let keyLoc = ns.range(of: "key 형태").location

        editor.setSelectedRange(NSRange(location: keyLoc, length: 0))
        editor.syncTypingAttributes()
        editor.refreshActiveLineHighlight()
        let typedGeom = try XCTUnwrap(editor.caretLineGeometry())

        editor.setSelectedRange(NSRange(location: emptyLoc, length: 0))
        editor.syncTypingAttributes()
        editor.refreshActiveLineHighlight()
        let emptyGeom = try XCTUnwrap(editor.caretLineGeometry())

        let bodyDefaultBaseline = layoutManager.defaultBaselineOffset(for: editor.bodyFont)
        XCTAssertEqual(
            emptyGeom.baselineY - emptyGeom.fragment.minY,
            typedGeom.baselineY - typedGeom.fragment.minY,
            accuracy: 0.1
        )
        XCTAssertEqual(emptyGeom.baselineY - emptyGeom.fragment.minY, bodyDefaultBaseline, accuracy: 0.1)
        XCTAssertFalse(editor.caretView.isHidden)
        XCTAssertLessThanOrEqual(editor.caretView.frame.maxY, typedGeom.fragment.minY)

        // Case 2: mid-document empty heading paragraph with paragraphSpacingBefore > 0
        let emptyPara = ns.paragraphRange(for: NSRange(location: emptyLoc, length: 0))
        editor.applyBlock(.h1, to: emptyPara, registerUndo: false)
        editor.setSelectedRange(NSRange(location: emptyLoc, length: 0))
        editor.syncTypingAttributes()
        editor.refreshActiveLineHighlight()
        let emptyH1Geom = try XCTUnwrap(editor.caretLineGeometry())
        let h1Font = try XCTUnwrap(editor.styleAttributes(for: .h1, checked: false)[.font] as? NSFont)
        let expectedH1Offset = round(18.5 * 1.35) + layoutManager.defaultBaselineOffset(for: h1Font)
        XCTAssertEqual(emptyH1Geom.baselineY - emptyH1Geom.fragment.minY, expectedH1Offset, accuracy: 0.1)

        // Case 3: mid-document empty soft-break line (U+2028)
        editor.load(markdown: "첫줄\u{2028}\u{2028}다음줄\n")
        let softNS = editor.string as NSString
        let secondBreakLoc = softNS.range(of: "\u{2028}\u{2028}").location + 1
        editor.setSelectedRange(NSRange(location: secondBreakLoc, length: 0))
        editor.syncTypingAttributes()
        editor.refreshActiveLineHighlight()
        let softGeom = try XCTUnwrap(editor.caretLineGeometry())
        XCTAssertEqual(softGeom.baselineY - softGeom.fragment.minY, bodyDefaultBaseline, accuracy: 0.1)
    }

    private func composite(_ foreground: NSColor, over background: NSColor) -> NSColor {
        let fg = foreground.usingColorSpace(.sRGB)!
        let bg = background.usingColorSpace(.sRGB)!
        let alpha = fg.alphaComponent
        return NSColor(
            srgbRed: bg.redComponent * (1 - alpha) + fg.redComponent * alpha,
            green: bg.greenComponent * (1 - alpha) + fg.greenComponent * alpha,
            blue: bg.blueComponent * (1 - alpha) + fg.blueComponent * alpha,
            alpha: 1
        )
    }

    private func find(_ id: String, in view: NSView) -> NSView? {
        if view.accessibilityIdentifier() == id { return view }
        return view.subviews.lazy.compactMap { self.find(id, in: $0) }.first
    }
}
