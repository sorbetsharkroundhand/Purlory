import AppKit
@testable import PurloryCore
@testable import PurloryDocumentEngine
@testable import PurloryFoundation
@testable import PurloryIntelligence
@testable import PurloryWorkspaceUI
import SwiftUI
import XCTest

@MainActor
final class Phase1CDockedLayoutTests: XCTestCase {
    func testDockedGeometryHasZeroInterPaneGapsAcrossMultiPaneLayouts() throws {
        let colGap = SpatialWorkspaceGeometry.columnGap
        let rowGap = SpatialWorkspaceGeometry.rowGap
        XCTAssertEqual(SpatialWorkspaceGeometry.inset, 0)
        XCTAssertEqual(colGap, 10)
        XCTAssertEqual(rowGap, 10)
        XCTAssertEqual(SpatialWorkspaceGeometry.topInset, 0)
        XCTAssertEqual(SpatialWorkspaceGeometry.bottomInset, 0)
        XCTAssertEqual(SpatialWorkspaceGeometry.dividerThickness, 1)

        let a = WritingDocumentID(), b = WritingDocumentID()
        let viewport = CGSize(width: 1200, height: 700)

        // 1-pane single manuscript fills the rounded frame viewport.
        let singleLayout = SpatialWorkspaceLayout(documents: [a], selected: a, navigatorVisible: false)
        let single = SpatialWorkspaceGeometry(layout: singleLayout, viewport: viewport)
        XCTAssertEqual(single.tiles[.document(a)], CGRect(origin: .zero, size: viewport))
        XCTAssertEqual(single.contentSize, viewport)
        XCTAssertTrue(single.columnDividers.isEmpty)
        XCTAssertTrue(single.rowDividers.isEmpty)

        // 2-pane horizontal (navigator + manuscript) separates with Stitch 10pt tonal gap.
        let twoPaneLayout = SpatialWorkspaceLayout(documents: [a], selected: a, navigatorVisible: true)
        let twoPane = SpatialWorkspaceGeometry(layout: twoPaneLayout, viewport: viewport)
        let nav2 = try XCTUnwrap(twoPane.tiles[.navigator])
        let doc2 = try XCTUnwrap(twoPane.tiles[.document(a)])
        XCTAssertEqual(nav2.minX, 0, accuracy: 0.01)
        XCTAssertEqual(nav2.minY, 0, accuracy: 0.01)
        XCTAssertEqual(nav2.maxY, viewport.height, accuracy: 0.01)
        XCTAssertEqual(doc2.minX, nav2.maxX + colGap, accuracy: 0.01)
        XCTAssertEqual(doc2.minY, 0, accuracy: 0.01)
        XCTAssertEqual(doc2.maxX, viewport.width, accuracy: 0.01)
        XCTAssertEqual(doc2.maxY, viewport.height, accuracy: 0.01)
        XCTAssertEqual(twoPane.columnDividers, [CGRect(x: nav2.maxX, y: 0, width: 1, height: viewport.height)])
        XCTAssertTrue(twoPane.rowDividers.isEmpty)

        // 3-pane horizontal (navigator + docA + docB) separates columns cleanly with 10pt tonal gaps.
        var threePaneLayout = SpatialWorkspaceLayout(documents: [a, b], selected: a, navigatorVisible: true)
        threePaneLayout.move(.document(b), to: .after(.document(a)))
        let threePane = SpatialWorkspaceGeometry(layout: threePaneLayout, viewport: viewport)
        let nav3 = try XCTUnwrap(threePane.tiles[.navigator])
        let docA3 = try XCTUnwrap(threePane.tiles[.document(a)])
        let docB3 = try XCTUnwrap(threePane.tiles[.document(b)])
        XCTAssertEqual(nav3.minX, 0, accuracy: 0.01)
        XCTAssertEqual(docA3.minX, nav3.maxX + colGap, accuracy: 0.01)
        XCTAssertEqual(docB3.minX, docA3.maxX + colGap, accuracy: 0.01)
        XCTAssertEqual(docB3.maxX, viewport.width, accuracy: 0.01)
        XCTAssertEqual(threePane.columnDividers, [
            CGRect(x: nav3.maxX, y: 0, width: 1, height: viewport.height),
            CGRect(x: docA3.maxX, y: 0, width: 1, height: viewport.height)
        ])
        XCTAssertTrue(threePane.rowDividers.isEmpty)

        // Navigator + editor + stacked tools (.characters above .margin) maintain 10pt tonal gaps.
        var toolLayout = SpatialWorkspaceLayout(documents: [a], selected: a, navigatorVisible: true)
        toolLayout.toggle(.characters)
        toolLayout.toggle(.margin)
        let toolGeom = SpatialWorkspaceGeometry(layout: toolLayout, viewport: CGSize(width: 1440, height: 760))
        let navT = try XCTUnwrap(toolGeom.tiles[.navigator])
        let docT = try XCTUnwrap(toolGeom.tiles[.document(a)])
        let charsT = try XCTUnwrap(toolGeom.tiles[.characters])
        let marginT = try XCTUnwrap(toolGeom.tiles[.margin])
        XCTAssertEqual(navT.minX, 0, accuracy: 0.01)
        XCTAssertEqual(docT.minX, navT.maxX + colGap, accuracy: 0.01)
        XCTAssertEqual(charsT.minX, docT.maxX + colGap, accuracy: 0.01)
        XCTAssertEqual(charsT.maxX, 1440, accuracy: 0.01)
        XCTAssertEqual(charsT.minY, 0, accuracy: 0.01)
        XCTAssertEqual(marginT.minY, charsT.maxY + rowGap, accuracy: 0.01)
        XCTAssertEqual(marginT.maxY, 760, accuracy: 0.01)
        XCTAssertEqual(marginT.minX, charsT.minX, accuracy: 0.01)
        XCTAssertEqual(marginT.width, charsT.width, accuracy: 0.01)
        XCTAssertEqual(toolGeom.columnDividers, [
            CGRect(x: navT.maxX, y: 0, width: 1, height: 760),
            CGRect(x: docT.maxX, y: 0, width: 1, height: 760)
        ])
        XCTAssertEqual(toolGeom.rowDividers, [
            CGRect(x: charsT.minX, y: charsT.maxY, width: charsT.width, height: 1)
        ])
    }

    func testDockedWorkspaceRemovesWholeWindowGlassAndKeepsManuscriptOpaqueAcrossAllThemes() async throws {
        let palette = PaletteSettings.shared
        let savedEnabled = palette.enabled
        let savedPreset = palette.preset
        defer {
            palette.enabled = savedEnabled
            palette.preset = savedPreset
        }
        palette.enabled = false

        for preset in PurloryThemePreset.allCases {
            palette.preset = preset
            for scheme in [ColorScheme.light, .dark] {
                let h = try await FramedWorkspaceHarness(
                    width: 1200,
                    presentationDefaults: ["purlory.sidebarVisible": true],
                    appearance: scheme,
                    reduceMotion: true,
                    mode: .fiction
                )
                defer { h.close() }
                let model = try XCTUnwrap(h.requests.spatialWorkspace)
                let canvas = try XCTUnwrap(model.canvas)
                model.toggle(.characters)
                await h.layout()

                let expectedTheme = PurloryTheme.of(scheme, preset: preset)
                let views = allViews(in: h.host)

                // No whole-window liquid glass or NSVisualEffectView vibrancy inside the docked workspace window.
                XCTAssertFalse(
                    views
                        .contains {
                            $0 is WorkspaceLiquidGlass.Surface || $0
                                .accessibilityIdentifier() == "purlory.workspace.liquid-glass"
                        },
                    "Whole-window glass must not exist in docked workspace (\(preset.rawValue), \(scheme))"
                )
                XCTAssertFalse(
                    views.contains { $0 is NSVisualEffectView },
                    "No NSVisualEffectView vibrancy layer may sit behind docked panes (\(preset.rawValue), \(scheme))"
                )
                if #available(macOS 26.0, *) {
                    XCTAssertFalse(
                        views.contains { $0 is NSGlassEffectView },
                        "No NSGlassEffectView may sit behind docked panes (\(preset.rawValue), \(scheme))"
                    )
                }

                // Real body NSWindow is strictly opaque with zero outer wrapper box; the rail floats in a child
                // NSPanel.
                XCTAssertTrue(
                    h.window.isOpaque,
                    "Real main workspace window must remain opaque (\(preset.rawValue), \(scheme))"
                )
                let backdrop = try XCTUnwrap(
                    views.first { $0.accessibilityIdentifier() == "purlory.workspace.docked-backdrop" },
                    "Docked workspace must render an opaque frame backdrop"
                )
                XCTAssertEqual(backdrop.layer?.backgroundColor?.alpha ?? -1, 1.0, accuracy: 0.001)

                // Manuscript surface remains strictly 100% opaque with rounded 14pt sibling paper bay.
                let frame = try XCTUnwrap(h.element("purlory.workspace.frame") as? NSView)
                XCTAssertEqual(frame.layer?.backgroundColor, expectedTheme.inactiveEditorSurface.cgColor)
                XCTAssertEqual(frame.layer?.backgroundColor?.alpha ?? -1, 1.0, accuracy: 0.001)
                XCTAssertEqual(frame.layer?.cornerRadius, PurloryRadius.paper)

                let activeDoc = try XCTUnwrap(h.fixture.session.selectedDocumentID)
                model.selectTile(.document(activeDoc))
                await h.layout()
                XCTAssertEqual(frame.layer?.backgroundColor, expectedTheme.editorSurface.cgColor)
                XCTAssertEqual(frame.layer?.backgroundColor?.alpha ?? -1, 1.0, accuracy: 0.001)

                for host in canvas.hosts.values where !host.isHidden {
                    XCTAssertEqual(
                        host.layer?.cornerRadius,
                        0,
                        "Host wrapper stays unrounded so sibling paper never clips IME/transients"
                    )
                }

                // Column resize handle sits centered inside the 10pt tonal gap between navigator and document.
                let nav = try XCTUnwrap(canvas.geometry.tiles[.navigator])
                let divider = try XCTUnwrap(h.element("purlory.tile.column-resize.0") as? SpatialResizeHandle)
                XCTAssertEqual(divider.frame.midX, nav.maxX + SpatialWorkspaceGeometry.columnGap / 2, accuracy: 0.5)
            }
        }
    }

    func testDockedTabBarStaysCalmWithoutTypingJitterAndSupportsSelectionCloseAndSwitching() async throws {
        let h = try await FramedWorkspaceHarness(width: 1200, reduceMotion: true)
        defer { h.close() }
        let model = try XCTUnwrap(h.requests.spatialWorkspace)
        let a = try XCTUnwrap(h.fixture.session.selectedDocumentID)
        let b = try XCTUnwrap(h.fixture.session.createDocument(title: "Second Chapter"))
        await h.layout()

        let activeHost = try XCTUnwrap(model.canvas?.hosts[.document(b)])
        let tabBar = try XCTUnwrap(allViews(in: activeHost).compactMap { $0 as? SpatialManilaTabBarView }.first)
        let firstTab = try XCTUnwrap(find(
            "purlory.binder.tab.\(a.rawValue.uuidString)",
            in: activeHost
        ) as? SpatialManilaTabButton)
        let secondTab = try XCTUnwrap(find(
            "purlory.binder.tab.\(b.rawValue.uuidString)",
            in: activeHost
        ) as? SpatialManilaTabButton)
        let plusButton = try XCTUnwrap(find("purlory.binder.new", in: activeHost) as? NSButton)
        let typewriterButton = try XCTUnwrap(find("purlory.binder.typewriter", in: activeHost) as? NSButton)
        let focusButton = try XCTUnwrap(find("purlory.binder.focus", in: activeHost) as? NSButton)

        // Docked tabs align flush with 0pt overlap (no manila folder shoulder offset or overlap).
        XCTAssertEqual(firstTab.frame.minX, 0, accuracy: 0.01)
        XCTAssertEqual(secondTab.frame.minX, firstTab.frame.maxX, accuracy: 0.01)
        XCTAssertEqual(firstTab.frame.height, tabBar.bounds.height, accuracy: 0.01)
        XCTAssertEqual(secondTab.frame.height, tabBar.bounds.height, accuracy: 0.01)

        let baselineFrames = (
            tabBar.frame,
            firstTab.frame,
            secondTab.frame,
            plusButton.frame,
            typewriterButton.frame,
            focusButton.frame
        )
        let baselineAlphas = (
            firstTab.alphaValue,
            secondTab.alphaValue,
            plusButton.alphaValue,
            typewriterButton.alphaValue,
            focusButton.alphaValue
        )

        // Typing and pointer wake must NOT cause tab dimming, alpha flicker, or layout jitter.
        model.noteTyping(at: .zero)
        await h.layout()
        XCTAssertTrue(model.whisperTyping)
        XCTAssertEqual(
            firstTab.alphaValue,
            1.0,
            accuracy: 0.001,
            "Inactive docked tab must stay calm instead of flickering on typing"
        )
        XCTAssertEqual(secondTab.alphaValue, 1.0, accuracy: 0.001)
        XCTAssertEqual(plusButton.alphaValue, baselineAlphas.2, accuracy: 0.001)
        XCTAssertEqual(typewriterButton.alphaValue, baselineAlphas.3, accuracy: 0.001)
        XCTAssertEqual(focusButton.alphaValue, baselineAlphas.4, accuracy: 0.001)
        XCTAssertEqual(tabBar.frame, baselineFrames.0)
        XCTAssertEqual(firstTab.frame, baselineFrames.1)
        XCTAssertEqual(secondTab.frame, baselineFrames.2)

        model.notePointer(at: CGPoint(x: 200, y: 200))
        await h.layout()
        XCTAssertFalse(model.whisperTyping)
        XCTAssertEqual(firstTab.alphaValue, baselineAlphas.0, accuracy: 0.001)
        XCTAssertEqual(firstTab.frame, baselineFrames.1)
        XCTAssertEqual(secondTab.frame, baselineFrames.2)

        // Switching and closing tabs remain intact.
        firstTab.performClick(nil)
        await h.layout()
        XCTAssertEqual(h.fixture.session.selectedDocumentID, a)

        let hostA = try XCTUnwrap(model.canvas?.hosts[.document(a)])
        let closeB = try XCTUnwrap(find("purlory.binder.close.\(b.rawValue.uuidString)", in: hostA) as? NSButton)
        closeB.performClick(nil)
        await h.layout()
        XCTAssertEqual(model.layout.openDocuments, [a])
        XCTAssertNotNil(h.fixture.session.document(b), "Closing a docked tab must never trash the manuscript")
    }

    func testTogglingDockedPanesNavigatorAndPouchPreservesEditorFocusAndSelection() async throws {
        let h = try await FramedWorkspaceHarness(width: 1440, reduceMotion: true, mode: .fiction)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)
        h.fixture.session.updateSelectedDocumentBody("First paragraph for focus check.\nSecond paragraph stays intact.")
        await h.layout()

        let editor = try await h.editor()
        let selection = NSRange(location: 6, length: 9)
        XCTAssertTrue(h.window.makeFirstResponder(editor))
        editor.setSelectedRange(selection)

        func verifyFocusAndSelection(_ step: String) async throws {
            let current = try await h.editor()
            XCTAssertTrue(current === editor, "Editor identity changed during \(step)")
            XCTAssertTrue(h.window.firstResponder === editor, "Editor lost first responder during \(step)")
            XCTAssertEqual(editor.selectedRange(), selection, "Selection changed during \(step)")
        }

        // Toggle navigator off and back on.
        try h.performPouchAction("purlory.workspace.navigator-toggle")
        await h.layout()
        try await verifyFocusAndSelection("navigator close")
        try h.performPouchAction("purlory.workspace.navigator-toggle")
        await h.layout()
        try await verifyFocusAndSelection("navigator reopen")

        // Toggle docked tool panes on and off.
        for (id, label) in [
            ("purlory.workspace.characters", "characters"),
            ("purlory.workspace.narrative", "narrative"),
            ("purlory.workspace.margin", "margin")
        ] {
            try h.performPouchAction(id)
            await h.layout()
            try await verifyFocusAndSelection("\(label) open")

            try h.performPouchAction(id)
            await h.layout()
            try await verifyFocusAndSelection("\(label) close")
        }

        // Open and dismiss pouch tools.
        let pouch = try XCTUnwrap(h.requests.pouch)
        pouch.showTools(.overview)
        await h.layout()
        try await verifyFocusAndSelection("pouch open")
        pouch.dismissTools()
        await h.layout()
        try await verifyFocusAndSelection("pouch dismiss")

        // Toggle typewriter and focus dimming from the docked tab bar.
        try XCTUnwrap(h.element("purlory.binder.typewriter") as? NSButton).performClick(nil)
        await h.layout()
        try await verifyFocusAndSelection("typewriter toggle")
        try XCTUnwrap(h.element("purlory.binder.focus") as? NSButton).performClick(nil)
        await h.layout()
        try await verifyFocusAndSelection("focus dimming toggle")
    }

    func testSingleManuscriptFocusTypewriterAndFocusDimmingRemainSeamlessWithZeroModeShock() async throws {
        let h = try await FramedWorkspaceHarness(width: 1200, reduceMotion: true, mode: .fiction)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)
        h.fixture.session.updateSelectedDocumentBody("Opening paragraph.\nMiddle paragraph.\nClosing paragraph.")
        await h.layout()

        let editor = try await h.editor()
        let interaction = try XCTUnwrap(editor.workspaceInteraction as? WorkspaceEditorInteraction)
        let model = try XCTUnwrap(h.requests.spatialWorkspace)
        let canvas = try XCTUnwrap(model.canvas)
        let id = try XCTUnwrap(h.fixture.session.selectedDocumentID)

        // Switch to single-manuscript mode.
        model.toggle(.navigator)
        await h.layout()
        XCTAssertTrue(model.layout.isSingleManuscript)
        let singleHost = try XCTUnwrap(canvas.hosts[.document(id)])
        XCTAssertEqual(singleHost.frame.origin, .zero)
        XCTAssertEqual(singleHost.frame.size, canvas.viewport)
        XCTAssertEqual(singleHost.layer?.cornerRadius, 0)

        // Enable typewriter mode and focus dimming.
        XCTAssertTrue(h.window.makeFirstResponder(editor))
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        model.typewriter = true
        model.focusDimming = true
        await h.layout()

        let scroll = try XCTUnwrap(editor.enclosingScrollView)
        XCTAssertEqual(scroll.contentInsets.top, scroll.bounds.height * 0.26, accuracy: 1)
        XCTAssertEqual(scroll.contentInsets.bottom, scroll.bounds.height * 0.38, accuracy: 1)
        let secondOffset = (editor.string as NSString).range(of: "Middle").location
        XCTAssertEqual(interaction.paragraphOpacity(at: 0), 1.0, accuracy: 0.001)
        XCTAssertEqual(interaction.paragraphOpacity(at: secondOffset), 0.24, accuracy: 0.001)

        // Open navigator and characters panel: zero vertical jump, zero corner-radius shock, adjacent edges flush.
        model.toggle(.navigator)
        model.toggle(.characters)
        await h.layout()
        let dockedDoc = try XCTUnwrap(canvas.hosts[.document(id)])
        let dockedNav = try XCTUnwrap(canvas.hosts[.navigator])
        let dockedChars = try XCTUnwrap(canvas.hosts[.characters])

        XCTAssertEqual(
            dockedDoc.frame.minY,
            0,
            accuracy: 0.01,
            "Opening panes must not shift the manuscript vertically"
        )
        XCTAssertEqual(dockedDoc.frame.height, singleHost.frame.height, accuracy: 0.01)
        XCTAssertEqual(dockedDoc.layer?.cornerRadius, 0)
        XCTAssertEqual(dockedNav.frame.maxX + SpatialWorkspaceGeometry.columnGap, dockedDoc.frame.minX, accuracy: 0.01)
        XCTAssertEqual(
            dockedDoc.frame.maxX + SpatialWorkspaceGeometry.columnGap,
            dockedChars.frame.minX,
            accuracy: 0.01
        )
        XCTAssertTrue(model.typewriter)
        XCTAssertTrue(model.focusDimming)
        XCTAssertEqual(interaction.paragraphOpacity(at: 0), 1.0, accuracy: 0.001)
        XCTAssertEqual(interaction.paragraphOpacity(at: secondOffset), 0.24, accuracy: 0.001)
        XCTAssertTrue(h.window.firstResponder === editor)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: 0))
    }

    private func allViews(in root: NSView) -> [NSView] {
        [root] + root.subviews.flatMap(allViews(in:))
    }

    private func find(_ id: String, in view: NSView) -> NSView? {
        if view.accessibilityIdentifier() == id { return view }
        return view.subviews.lazy.compactMap { self.find(id, in: $0) }.first
    }
}
