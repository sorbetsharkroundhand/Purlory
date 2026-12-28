import AppKit
@testable import PurloryCore
@testable import PurloryDocumentEngine
@testable import PurloryFoundation
@testable import PurloryIntelligence
@testable import PurloryWorkspaceUI
import SwiftUI
import XCTest

@MainActor
final class WorkspaceDockedLayoutTests: XCTestCase {
    func testDockedGeometryMaintainsConsistentPaneGapsAndDividersAcrossMultiPaneLayouts() throws {
        let colGap = SpatialWorkspaceGeometry.columnGap
        let rowGap = SpatialWorkspaceGeometry.rowGap
        let inset = SpatialWorkspaceGeometry.inset
        let topInset = SpatialWorkspaceGeometry.topInset
        let bottomInset = SpatialWorkspaceGeometry.bottomInset
        XCTAssertGreaterThanOrEqual(colGap, 0)
        XCTAssertGreaterThanOrEqual(rowGap, 0)
        XCTAssertGreaterThan(SpatialWorkspaceGeometry.dividerThickness, 0)

        let a = WritingDocumentID(), b = WritingDocumentID()
        let viewport = CGSize(width: 1200, height: 700)
        let expectedOrigin = CGPoint(x: inset, y: topInset)
        let expectedSize = CGSize(width: viewport.width - inset * 2, height: viewport.height - topInset - bottomInset)

        // 1-pane single manuscript fills the available viewport without dividers.
        let singleLayout = SpatialWorkspaceLayout(documents: [a], selected: a, navigatorVisible: false)
        let single = SpatialWorkspaceGeometry(layout: singleLayout, viewport: viewport)
        XCTAssertEqual(single.tiles[.document(a)], CGRect(origin: expectedOrigin, size: expectedSize))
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

        // A replacement tool occupies the full height of the previous host.
        var toolLayout = SpatialWorkspaceLayout(documents: [a], selected: a, navigatorVisible: true)
        toolLayout.toggle(.characters)
        let size = CGSize(width: 1440, height: 760)
        let old = SpatialWorkspaceGeometry(layout: toolLayout, viewport: size)
        toolLayout.toggle(.margin)
        let replacement = SpatialWorkspaceGeometry(layout: toolLayout, viewport: size)
        XCTAssertNil(replacement.tiles[.characters])
        XCTAssertEqual(try XCTUnwrap(replacement.tiles[.margin]), old.tiles[.characters])
        XCTAssertTrue(replacement.rowDividers.isEmpty)

        // Stacked manuscripts retain row and column gaps independently of the tool policy.
        let c = WritingDocumentID()
        var stack = SpatialWorkspaceLayout(documents: [a, b, c], selected: a, navigatorVisible: true)
        stack.move(.document(b), to: .after(.document(a)))
        stack.move(.document(c), to: .below(.document(b)))
        let stackGeometry = SpatialWorkspaceGeometry(layout: stack, viewport: size)
        let navT = try XCTUnwrap(stackGeometry.tiles[.navigator])
        let docT = try XCTUnwrap(stackGeometry.tiles[.document(a)])
        let top = try XCTUnwrap(stackGeometry.tiles[.document(b)])
        let bottom = try XCTUnwrap(stackGeometry.tiles[.document(c)])
        XCTAssertEqual(navT.minX, 0, accuracy: 0.01)
        XCTAssertEqual(docT.minX, navT.maxX + colGap, accuracy: 0.01)
        XCTAssertEqual(top.minX, docT.maxX + colGap, accuracy: 0.01)
        XCTAssertEqual(top.maxX, 1440, accuracy: 0.01)
        XCTAssertEqual(top.minY, 0, accuracy: 0.01)
        XCTAssertEqual(bottom.minY, top.maxY + rowGap, accuracy: 0.01)
        XCTAssertEqual(bottom.maxY, 760, accuracy: 0.01)
        XCTAssertEqual(bottom.minX, top.minX, accuracy: 0.01)
        XCTAssertEqual(bottom.width, top.width, accuracy: 0.01)
        XCTAssertEqual(stackGeometry.columnDividers, [
            CGRect(x: navT.maxX, y: 0, width: 1, height: 760),
            CGRect(x: docT.maxX, y: 0, width: 1, height: 760)
        ])
        XCTAssertEqual(stackGeometry.rowDividers, [
            CGRect(x: top.minX, y: top.maxY, width: top.width, height: 1)
        ])
    }

    func testDockedWorkspaceRemovesWholeWindowGlassAndKeepsManuscriptOpaqueAcrossAllThemes() async throws {
        for preset in PurloryThemePreset.allCases {
            for scheme in [ColorScheme.light, .dark] {
                let h = try await FramedWorkspaceHarness(
                    width: 1200,
                    presentationDefaults: ["purlory.sidebarVisible": true],
                    appearance: scheme,
                    preset: preset,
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
                    views.contains { $0.accessibilityIdentifier() == "purlory.workspace.liquid-glass" },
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

        // Docked pill tabs align flush with 0pt overlap inside the 28pt pill strip.
        XCTAssertEqual(firstTab.frame.minX, 0, accuracy: 0.01)
        XCTAssertEqual(secondTab.frame.minX, firstTab.frame.maxX, accuracy: 0.01)
        XCTAssertEqual(firstTab.frame.height, SpatialManilaTabBarView.pillHeight, accuracy: 0.01)
        XCTAssertEqual(secondTab.frame.height, SpatialManilaTabBarView.pillHeight, accuracy: 0.01)

        let baselineFrames = (
            tabBar.frame,
            firstTab.frame,
            secondTab.frame,
            plusButton.frame
        )
        let baselineAlphas = (
            firstTab.alphaValue,
            secondTab.alphaValue,
            plusButton.alphaValue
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

        // Toggle typewriter and focus dimming via model while keeping focus and selection intact.
        h.requests.spatialWorkspace?.typewriter.toggle()
        await h.layout()
        try await verifyFocusAndSelection("typewriter toggle")
        h.requests.spatialWorkspace?.focusDimming.toggle()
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

        // Switch to Stage 2 collapsed mini-rail mode (56pt reserve for 46pt rail + 10pt gap).
        model.toggle(.navigator)
        await h.layout()
        XCTAssertTrue(model.layout.isSingleManuscript)
        let singleHost = try XCTUnwrap(canvas.hosts[.document(id)])
        XCTAssertEqual(singleHost.frame.minX, WorkspaceMiniRailView.totalReserve, accuracy: 0.5)
        XCTAssertEqual(singleHost.frame.minY, 0, accuracy: 0.5)
        XCTAssertEqual(
            singleHost.frame.width,
            canvas.viewport.width - WorkspaceMiniRailView.totalReserve,
            accuracy: 0.5
        )
        XCTAssertEqual(singleHost.frame.height, canvas.viewport.height, accuracy: 0.5)
        XCTAssertEqual(singleHost.layer?.cornerRadius, 0)

        // Enable typewriter mode and focus dimming (Stage 3: mini rail hides, full-bleed viewport).
        XCTAssertTrue(h.window.makeFirstResponder(editor))
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        model.typewriter = true
        model.focusDimming = true
        await h.layout()
        XCTAssertEqual(singleHost.frame.origin, .zero)
        XCTAssertEqual(singleHost.frame.size, canvas.viewport)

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
