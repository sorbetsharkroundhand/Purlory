import AppKit
@testable import PurloryDocumentEngine
@testable import PurloryFoundation
@testable import PurloryWorkspaceUI
import SwiftUI
import XCTest

@MainActor
final class WorkspaceThemeAndChromeTests: XCTestCase {
    func testAllThemePresetsResolveDistinctLightAndDarkThemesAndCoherentTokens() {
        for preset in PurloryThemePreset.allCases {
            XCTAssertFalse(preset.label.isEmpty)
            XCTAssertFalse(preset.shortLabel.isEmpty)
            XCTAssertFalse(preset.subtitle.isEmpty)

            let light = PurloryTheme.of(.light, preset: preset)
            let dark = PurloryTheme.of(.dark, preset: preset)

            XCTAssertFalse(light.isDark)
            XCTAssertTrue(dark.isDark)
            XCTAssertEqual(light.editorSurface.alphaComponent, 1.0, accuracy: 0.001)
            XCTAssertEqual(dark.editorSurface.alphaComponent, 1.0, accuracy: 0.001)
            XCTAssertGreaterThan(light.editorSurface.relativeLuminance, 0.5)
            XCTAssertLessThan(light.ink.relativeLuminance, 0.2)
            XCTAssertLessThan(dark.editorSurface.relativeLuminance, 0.2)
            XCTAssertGreaterThan(dark.ink.relativeLuminance, 0.5)
            XCTAssertEqual(light.novel, light.blue)
            XCTAssertEqual(dark.novel, dark.blue)
            XCTAssertNotEqual(light.workspaceSurface, light.editorSurface)
            XCTAssertNotEqual(dark.workspaceSurface, dark.editorSurface)
            XCTAssertNotEqual(light.editorSurface, dark.editorSurface)
        }

        XCTAssertEqual(PurloryTheme.of(.light, preset: .purlory), .light)
        XCTAssertEqual(PurloryTheme.of(.dark, preset: .purlory), .dark)
        XCTAssertEqual(PurloryTheme.of(.light, preset: .claude), .claudeLight)
        XCTAssertEqual(PurloryTheme.of(.dark, preset: .claude), .claudeDark)
        XCTAssertEqual(PurloryTheme.of(.light, preset: .sepia), .sepiaLight)
        XCTAssertEqual(PurloryTheme.of(.dark, preset: .sepia), .sepiaDark)
        XCTAssertEqual(PurloryTheme.of(.light, preset: .sage), .sageLight)
        XCTAssertEqual(PurloryTheme.of(.dark, preset: .sage), .sageDark)
    }

    func testPaletteSettingsPresetPersistenceRoundTripAndThemeSwitching() throws {
        let suite = "Purlory.WorkspaceThemeAndChromeTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = PaletteSettings(defaults: defaults)
        XCTAssertEqual(settings.preset, .purlory)
        XCTAssertFalse(settings.enabled)
        XCTAssertEqual(settings.theme(for: .light), .light)
        XCTAssertEqual(settings.theme(for: .dark), .dark)

        settings.preset = .claude
        XCTAssertEqual(defaults.string(forKey: "purlory.theme.preset"), "claude")
        XCTAssertEqual(settings.theme(for: .light), .claudeLight)
        XCTAssertEqual(settings.theme(for: .dark), .claudeDark)

        let reloaded = PaletteSettings(defaults: defaults)
        XCTAssertEqual(reloaded.preset, .claude)
        XCTAssertEqual(reloaded.theme(for: .light), .claudeLight)
        XCTAssertEqual(reloaded.theme(for: .dark), .claudeDark)

        reloaded.preset = .purlory
        XCTAssertEqual(defaults.string(forKey: "purlory.theme.preset"), "purlory")
        XCTAssertEqual(reloaded.theme(for: .light), .light)
        XCTAssertEqual(reloaded.theme(for: .dark), .dark)

        reloaded.preset = .claude
        reloaded.enabled = true
        XCTAssertNotEqual(reloaded.theme(for: .light), .claudeLight)
        reloaded.enabled = false
        XCTAssertEqual(reloaded.theme(for: .light), .claudeLight)
        XCTAssertEqual(reloaded.theme(for: .dark), .claudeDark)
    }

    func testSurfaceElevationAndReadableChromeInvariantsAcrossAllPresets() {
        let allThemes = PurloryThemePreset.allCases.flatMap { [
            PurloryTheme.of(.light, preset: $0),
            PurloryTheme.of(.dark, preset: $0)
        ] }
        for theme in allThemes {
            XCTAssertNotEqual(theme.workspaceSurface, theme.cardSurface)
            XCTAssertNotEqual(theme.inactiveEditorSurface, theme.editorSurface)
            XCTAssertGreaterThanOrEqual(theme.footerInk.contrastRatio(against: theme.editorSurface), 4.5)
            XCTAssertGreaterThanOrEqual(theme.footerInk.contrastRatio(against: theme.inactiveEditorSurface), 4.5)
            XCTAssertGreaterThanOrEqual(theme.footerInk.contrastRatio(against: theme.cardSurface), 4.5)
            XCTAssertGreaterThanOrEqual(theme.footerInk.contrastRatio(against: theme.workspaceSurface), 4.5)
            XCTAssertGreaterThanOrEqual(theme.footerInk.contrastRatio(against: theme.activeToolSurface), 4.5)
            XCTAssertGreaterThanOrEqual(theme.footerInk.contrastRatio(against: theme.inactiveToolSurface), 4.5)
            XCTAssertGreaterThanOrEqual(theme.selectedRowInk.contrastRatio(against: theme.editorSurface), 4.5)
        }
    }

    func testChromeGeometrySingleVsMultiTabBarAndActiveTileState() throws {
        XCTAssertEqual(SpatialWorkspaceGeometry.topInset, 0)
        XCTAssertEqual(SpatialManilaTabBarView.height, 46)
        XCTAssertEqual(SpatialTileHeaderView.height, 32)

        let docA = WritingDocument(id: WritingDocumentID(), title: "First Sheet", body: "", kind: .manuscript)
        let docB = WritingDocument(id: WritingDocumentID(), title: "Second Sheet", body: "", kind: .manuscript)
        let bar = SpatialManilaTabBarView(frame: CGRect(x: 0, y: 0, width: 640, height: SpatialManilaTabBarView.height))

        bar.configure(
            documents: [docA],
            active: docA.id,
            theme: .claudeLight,
            quiet: false,
            typewriter: false,
            focus: false,
            canCreate: true,
            editorFocused: true,
            isActiveTile: true,
            activate: { _ in },
            close: { _ in },
            create: {},
            toggleTypewriter: {},
            toggleFocus: {}
        )
        bar.layoutSubtreeIfNeeded()
        XCTAssertEqual(bar.tabs.count, 1)
        XCTAssertTrue(bar.isActiveTile)
        let soleTab = try XCTUnwrap(bar.tabs.first)
        XCTAssertTrue(soleTab.isSingleTab)
        XCTAssertTrue(soleTab.isActiveTile)
        XCTAssertEqual(soleTab.frame.height, SpatialManilaTabBarView.pillHeight, accuracy: 0.5)

        // Stitch HybridMultiDoc sheet header stays transparent over the 24pt paper sheet (no recessed gray strip).
        let singleBitmap = try XCTUnwrap(bar.bitmapImageRepForCachingDisplay(in: bar.bounds))
        bar.cacheDisplay(in: bar.bounds, to: singleBitmap)
        let edgeColor = try XCTUnwrap(singleBitmap
            .colorAt(x: Int(bar.bounds.width - 10), y: Int(bar.bounds.height - 2))?.usingColorSpace(.sRGB))
        XCTAssertEqual(edgeColor.alphaComponent, 0, accuracy: 0.01)

        // Switching to multi-tab + inactive tile updates configuration while remaining transparent over the sheet.
        bar.configure(
            documents: [docA, docB],
            active: docA.id,
            theme: .claudeLight,
            quiet: false,
            typewriter: false,
            focus: false,
            canCreate: true,
            editorFocused: false,
            isActiveTile: false,
            activate: { _ in },
            close: { _ in },
            create: {},
            toggleTypewriter: {},
            toggleFocus: {}
        )
        bar.layoutSubtreeIfNeeded()
        XCTAssertEqual(bar.tabs.count, 2)
        XCTAssertFalse(bar.isActiveTile)
        XCTAssertFalse(bar.tabs[0].isSingleTab)
        XCTAssertFalse(bar.tabs[0].isActiveTile)
        XCTAssertTrue(bar.tabs[0].active)
        XCTAssertFalse(bar.tabs[1].active)

        let multiBitmap = try XCTUnwrap(bar.bitmapImageRepForCachingDisplay(in: bar.bounds))
        bar.cacheDisplay(in: bar.bounds, to: multiBitmap)
        let multiStripColor = try XCTUnwrap(multiBitmap.colorAt(x: Int(bar.bounds.width - 10), y: 4)?
            .usingColorSpace(.sRGB))
        XCTAssertEqual(multiStripColor.alphaComponent, 0, accuracy: 0.01)

        // Updating only isActiveTile from false -> true must propagate through RenderedConfiguration.
        bar.configure(
            documents: [docA, docB],
            active: docA.id,
            theme: .claudeLight,
            quiet: false,
            typewriter: false,
            focus: false,
            canCreate: true,
            editorFocused: false,
            isActiveTile: true,
            activate: { _ in },
            close: { _ in },
            create: {},
            toggleTypewriter: {},
            toggleFocus: {}
        )
        XCTAssertTrue(bar.isActiveTile)
        XCTAssertTrue(bar.tabs[0].isActiveTile)
        XCTAssertTrue(bar.tabs[1].isActiveTile)
    }

    func testBlockEditorAppliesThemeCaretAsInsertionPointColorOnClaudeThemes() async throws {
        let key = ProjectDocumentKey(projectID: WritingProjectID(), documentID: WritingDocumentID())
        let source = DocumentSource("Hello Claude")
        let binding = Binding<DocumentSource>(get: { source }, set: { _ in })

        func makeEditorView(theme: PurloryTheme) -> PurloryBlockEditor {
            PurloryBlockEditor(
                source: binding,
                currentSource: { source },
                theme: theme,
                documentIdentity: .project(key)
            )
        }

        let host = NSHostingView(rootView: makeEditorView(theme: .claudeLight))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil
            window.close()
        }

        func layout() async {
            for _ in 0 ..< 10 {
                host.layoutSubtreeIfNeeded()
                await Task.yield()
            }
        }
        func findTextView(in view: NSView) -> BlockTextView? {
            (view as? BlockTextView) ?? view.subviews.lazy.compactMap(findTextView).first
        }

        await layout()
        let textView = try XCTUnwrap(findTextView(in: host))
        XCTAssertEqual(textView.palette, .claudeLight)
        XCTAssertEqual(textView.insertionPointColor, PurloryTheme.claudeLight.caret)
        XCTAssertEqual(textView.insertionPointColor.hexValue, 0xA64726)

        host.rootView = makeEditorView(theme: .claudeDark)
        await layout()
        XCTAssertEqual(textView.palette, .claudeDark)
        XCTAssertEqual(textView.insertionPointColor, PurloryTheme.claudeDark.caret)
        XCTAssertEqual(textView.insertionPointColor.hexValue, 0xE18464)

        host.rootView = makeEditorView(theme: .light)
        await layout()
        XCTAssertEqual(textView.palette, .light)
        XCTAssertEqual(textView.insertionPointColor, PurloryTheme.light.caret)
    }
}
