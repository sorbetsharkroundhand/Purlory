import AppKit
@testable import PurloryDocumentEngine
@testable import PurloryFoundation
@testable import PurloryWorkspaceUI
import SwiftUI
import XCTest

@MainActor
final class WorkspaceThemeAndChromeTests: XCTestCase {
    func testDefaultLightWorkspaceResolvesStitchPaperAndSteelSelection() {
        let theme = PurloryTheme.of(.light, preset: .purlory)
        XCTAssertEqual(theme.editorSurface.hexValue, 0xFAFBFC)
        XCTAssertEqual(theme.frameSurface.hexValue, 0xE9EBEE)
        XCTAssertEqual(theme.railSurface.hexValue, 0x202329)
        XCTAssertEqual(theme.railIconIdle.hexValue, 0xC8CBD1)
        XCTAssertEqual(theme.selectedRowBg.hexValue, 0x305C84)
        XCTAssertEqual(theme.selectedRowBg.alphaComponent, 0.16, accuracy: 0.001)
        XCTAssertEqual(theme.selectedRowInk.hexValue, 0x305C84)
    }

    func testClaudeLightAndDarkExactHexTokensAndPresetLookup() {
        let light = PurloryTheme.claudeLight
        XCTAssertFalse(light.isDark)
        XCTAssertEqual(light.workspaceSurface.hexValue, 0xECEAE2)
        XCTAssertEqual(light.toolbar.hexValue, 0xECEAE2)
        XCTAssertEqual(light.toolbar.alphaComponent, 0.80, accuracy: 0.01)
        XCTAssertEqual(light.editorSurface.hexValue, 0xF7F5EE)
        XCTAssertEqual(light.glassWin.hexValue, 0xF7F5EE)
        XCTAssertEqual(light.cardSurface.hexValue, 0xF0EEE7)
        XCTAssertEqual(light.sidebarTint.hexValue, 0xF0EEE7)
        XCTAssertEqual(light.inactiveEditorSurface.hexValue, 0xF2F0E8)
        XCTAssertEqual(light.activeToolSurface.hexValue, 0xF4F2EB)
        XCTAssertEqual(light.inactiveToolSurface.hexValue, 0xECEAE2)
        XCTAssertEqual(light.sep.hexValue, 0xE2DFD5)
        XCTAssertEqual(light.sepStrong.hexValue, 0xD6D2C6)
        XCTAssertEqual(light.borderHairline.hexValue, 0xE2DFD5)
        XCTAssertEqual(light.ink.hexValue, 0x292724)
        XCTAssertEqual(light.ink2.hexValue, 0x514E48)
        XCTAssertEqual(light.ink3.hexValue, 0x66635C)
        XCTAssertEqual(light.mutedInk.hexValue, 0x85827A)
        XCTAssertEqual(light.caret.hexValue, 0xA64726)
        XCTAssertEqual(light.novel.hexValue, 0xA64726)
        XCTAssertEqual(light.blue.hexValue, 0xA64726)
        XCTAssertEqual(light.pill.hexValue, 0xFAF8F2)
        XCTAssertEqual(light.pillBorder.hexValue, 0xE2DFD5)

        let dark = PurloryTheme.claudeDark
        XCTAssertTrue(dark.isDark)
        XCTAssertEqual(dark.workspaceSurface.hexValue, 0x1C1B19)
        XCTAssertEqual(dark.toolbar.hexValue, 0x1C1B19)
        XCTAssertEqual(dark.toolbar.alphaComponent, 0.72, accuracy: 0.01)
        XCTAssertEqual(dark.editorSurface.hexValue, 0x242320)
        XCTAssertEqual(dark.glassWin.hexValue, 0x242320)
        XCTAssertEqual(dark.cardSurface.hexValue, 0x1F1E1B)
        XCTAssertEqual(dark.sidebarTint.hexValue, 0x1F1E1B)
        XCTAssertEqual(dark.inactiveEditorSurface.hexValue, 0x201F1C)
        XCTAssertEqual(dark.activeToolSurface.hexValue, 0x22211E)
        XCTAssertEqual(dark.inactiveToolSurface.hexValue, 0x1D1C19)
        XCTAssertEqual(dark.sep.hexValue, 0x33312D)
        XCTAssertEqual(dark.sepStrong.hexValue, 0x3E3B36)
        XCTAssertEqual(dark.borderHairline.hexValue, 0x33312D)
        XCTAssertEqual(dark.ink.hexValue, 0xE8E6DF)
        XCTAssertEqual(dark.ink2.hexValue, 0xBBB8AE)
        XCTAssertEqual(dark.ink3.hexValue, 0xA6A39A)
        XCTAssertEqual(dark.mutedInk.hexValue, 0x8C8980)
        XCTAssertEqual(dark.caret.hexValue, 0xE18464)
        XCTAssertEqual(dark.novel.hexValue, 0xE18464)
        XCTAssertEqual(dark.blue.hexValue, 0xE18464)
        XCTAssertEqual(dark.pill.hexValue, 0x282623)
        XCTAssertEqual(dark.pillBorder.hexValue, 0x3E3B36)

        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        XCTAssertEqual(light.workspaceMuted.hexValue, increaseContrast ? 0x66635C : 0x85827A)
        XCTAssertEqual(dark.workspaceMuted.hexValue, increaseContrast ? 0xA6A39A : 0x8C8980)

        XCTAssertEqual(PurloryTheme.of(.light, preset: .purlory), .light)
        XCTAssertEqual(PurloryTheme.of(.dark, preset: .purlory), .dark)
        XCTAssertEqual(PurloryTheme.of(.light, preset: .claude), .claudeLight)
        XCTAssertEqual(PurloryTheme.of(.dark, preset: .claude), .claudeDark)
        XCTAssertEqual(PurloryTheme.of(.light, preset: .sepia), .sepiaLight)
        XCTAssertEqual(PurloryTheme.of(.dark, preset: .sepia), .sepiaDark)
        XCTAssertEqual(PurloryTheme.of(.light, preset: .sage), .sageLight)
        XCTAssertEqual(PurloryTheme.of(.dark, preset: .sage), .sageDark)
        XCTAssertEqual(PurloryThemePreset.purlory.shortLabel, "기본")
        XCTAssertEqual(PurloryThemePreset.claude.shortLabel, "Claude")
        XCTAssertEqual(PurloryThemePreset.sepia.shortLabel, "세피아")
        XCTAssertEqual(PurloryThemePreset.sage.shortLabel, "서재")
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

    func testFourTierSurfaceLuminanceHierarchyAcrossAllPresets() {
        XCTAssertEqual(PurloryTheme.dark.selectedRowBg.hexValue, 0x30353B)
        XCTAssertEqual(PurloryTheme.dark.workspaceSurface.hexValue, 0x0C0F11)
        XCTAssertEqual(PurloryTheme.dark.cardSurface.hexValue, 0x191C1E)
        XCTAssertEqual(PurloryTheme.dark.editorSurface.hexValue, 0x1E2023)
        XCTAssertEqual(PurloryTheme.dark.activeToolSurface.hexValue, 0x1D2022)
        XCTAssertEqual(PurloryTheme.dark.blue.hexValue, 0xA6CFFF)
        XCTAssertEqual(PurloryTheme.dark.activeBg.hexValue, 0x223B50)
        XCTAssertEqual(PurloryTheme.dark.selectedRowInk.hexValue, 0xA9CDEE)

        for theme in [PurloryTheme.light, .claudeLight, .claudeDark, .sepiaLight, .sepiaDark, .sageLight, .sageDark] {
            let windowLum = theme.workspaceSurface.relativeLuminance
            let sidebarLum = theme.cardSurface.relativeLuminance
            let inactiveCanvasLum = theme.inactiveEditorSurface.relativeLuminance
            let activeCanvasLum = theme.editorSurface.relativeLuminance

            XCTAssertLessThan(windowLum, sidebarLum)
            XCTAssertLessThan(sidebarLum, inactiveCanvasLum)
            XCTAssertLessThan(inactiveCanvasLum, activeCanvasLum)
        }

        let allThemes = PurloryThemePreset.allCases.flatMap { [
            PurloryTheme.of(.light, preset: $0),
            PurloryTheme.of(.dark, preset: $0)
        ] }
        for theme in allThemes {
            if theme != .dark {
                XCTAssertLessThan(
                    theme.inactiveToolSurface.relativeLuminance,
                    theme.activeToolSurface.relativeLuminance
                )
                XCTAssertLessThan(theme.activeToolSurface.relativeLuminance, theme.editorSurface.relativeLuminance)
            }
            XCTAssertGreaterThanOrEqual(theme.footerInk.contrastRatio(against: theme.editorSurface), 4.5)
            XCTAssertGreaterThanOrEqual(theme.footerInk.contrastRatio(against: theme.inactiveEditorSurface), 4.5)
            XCTAssertGreaterThanOrEqual(theme.footerInk.contrastRatio(against: theme.cardSurface), 4.5)
            XCTAssertGreaterThanOrEqual(theme.footerInk.contrastRatio(against: theme.workspaceSurface), 4.5)
            XCTAssertGreaterThanOrEqual(theme.footerInk.contrastRatio(against: theme.activeToolSurface), 4.5)
            XCTAssertGreaterThanOrEqual(theme.footerInk.contrastRatio(against: theme.inactiveToolSurface), 4.5)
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
