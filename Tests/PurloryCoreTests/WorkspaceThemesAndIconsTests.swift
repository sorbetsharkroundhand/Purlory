import AppKit
@testable import PurloryCore
@testable import PurloryDocumentEngine
@testable import PurloryFoundation
@testable import PurloryIntelligence
@testable import PurloryWorkspaceUI
import SwiftUI
import XCTest

@MainActor
final class WorkspaceThemesAndIconsTests: XCTestCase {
    // MARK: - Curated Warm Literary Themes & Default Dark Accent

    func testCuratedPresetsProvideDistinctThemesWithReadableAccents() {
        let presets = PurloryThemePreset.allCases
        XCTAssertFalse(presets.isEmpty)
        XCTAssertTrue(presets.contains(.purlory))

        // Every curated preset exposes non-empty metadata and distinct light/dark surfaces.
        for preset in presets {
            XCTAssertFalse(preset.label.isEmpty)
            XCTAssertFalse(preset.shortLabel.isEmpty)
            XCTAssertFalse(preset.subtitle.isEmpty)
            let light = PurloryTheme.of(.light, preset: preset)
            let dark = PurloryTheme.of(.dark, preset: preset)
            XCTAssertFalse(light.isDark)
            XCTAssertTrue(dark.isDark)
            XCTAssertNotEqual(light.editorSurface.hexValue, dark.editorSurface.hexValue)
            XCTAssertEqual(light.blue, light.novel)
            XCTAssertEqual(dark.blue, dark.novel)
            XCTAssertGreaterThanOrEqual(light.blue.contrastRatio(against: light.editorSurface), 4.5)
            XCTAssertGreaterThanOrEqual(dark.blue.contrastRatio(against: dark.editorSurface), 4.5)
        }
    }

    func testAllCuratedThemesMeetWCAGAAContrastInStandardAndIncreaseContrastModes() {
        for preset in PurloryThemePreset.allCases {
            for scheme in [ColorScheme.light, .dark] {
                let theme = PurloryTheme.of(scheme, preset: preset)
                let label = "\(preset.rawValue).\(scheme == .dark ? "dark" : "light")"
                let pillOpaque = theme.pill.withAlphaComponent(1)
                let statusOpaque = theme.statusbar.withAlphaComponent(1)

                // 1. Manuscript prose & chrome surfaces (standard AA >= 4.5:1).
                let allSurfaces: [(String, NSColor)] = [
                    ("editorSurface", theme.editorSurface),
                    ("inactiveEditorSurface", theme.inactiveEditorSurface),
                    ("cardSurface", theme.cardSurface),
                    ("workspaceSurface", theme.workspaceSurface),
                    ("activeToolSurface", theme.activeToolSurface),
                    ("inactiveToolSurface", theme.inactiveToolSurface),
                    ("pill", pillOpaque),
                    ("statusbar", statusOpaque)
                ]
                for (surfaceName, surface) in allSurfaces {
                    for (inkName, ink) in [("ink", theme.ink), ("ink2", theme.ink2), ("ink3", theme.ink3)] {
                        XCTAssertGreaterThanOrEqual(
                            ink.contrastRatio(against: surface), 4.5,
                            "\(label): \(inkName) on \(surfaceName) failed AA"
                        )
                    }
                    // Pearl's workspaceSurface (#C6C6CB) is the outer desk token, not a surface for accent text.
                    if !(preset == .purlory && scheme == .light && surfaceName == "workspaceSurface") {
                        XCTAssertGreaterThanOrEqual(
                            theme.blue.contrastRatio(against: surface), 4.5,
                            "\(label): accent on \(surfaceName) failed AA"
                        )
                    }
                }

                // 2. Prose links (standard >= 4.5:1, Increase Contrast >= 7.0:1).
                for surface in [theme.editorSurface, theme.inactiveEditorSurface] {
                    let stdLink = PurloryTheme.composited(theme.linkLabelColor(increaseContrast: false), over: surface)
                    let icLink = PurloryTheme.composited(theme.linkLabelColor(increaseContrast: true), over: surface)
                    let stdSyntax = PurloryTheme.composited(
                        theme.linkSyntaxColor(increaseContrast: false),
                        over: surface
                    )
                    let icSyntax = PurloryTheme.composited(theme.linkSyntaxColor(increaseContrast: true), over: surface)
                    XCTAssertGreaterThanOrEqual(stdLink.contrastRatio(against: surface), 4.5, "\(label): standard link")
                    XCTAssertGreaterThanOrEqual(icLink.contrastRatio(against: surface), 7.0, "\(label): IC link")
                    XCTAssertGreaterThanOrEqual(
                        stdSyntax.contrastRatio(against: surface),
                        4.5,
                        "\(label): standard syntax"
                    )
                    XCTAssertGreaterThanOrEqual(icSyntax.contrastRatio(against: surface), 7.0, "\(label): IC syntax")
                }

                // 3. Selection readability over editorSurface (standard & Increase Contrast).
                for increaseContrast in [false, true] {
                    let selectionFill = theme.selectionColor(increaseContrast: increaseContrast)
                    let selectedSurface = PurloryTheme.composited(selectionFill, over: theme.editorSurface)
                    let minTarget: CGFloat = increaseContrast ? 7.0 : 4.5
                    XCTAssertGreaterThanOrEqual(
                        theme.ink.contrastRatio(against: selectedSurface), minTarget,
                        "\(label): ink on selection (IC=\(increaseContrast))"
                    )
                }

                // 4. Chrome controls: footerInk, danger/warning.
                for increaseContrast in [false, true] {
                    let footer = theme.footerInk(increaseContrast: increaseContrast)
                    for (surfaceName, surface) in allSurfaces.prefix(6) {
                        XCTAssertGreaterThanOrEqual(
                            footer.contrastRatio(against: surface), 4.5,
                            "\(label): footerInk (IC=\(increaseContrast)) on \(surfaceName)"
                        )
                    }
                }
                XCTAssertGreaterThanOrEqual(
                    theme.danger.contrastRatio(against: theme.editorSurface),
                    4.5,
                    "\(label): danger"
                )
                XCTAssertGreaterThanOrEqual(
                    theme.warning.contrastRatio(against: theme.editorSurface),
                    4.5,
                    "\(label): warning"
                )

                // 5. Quick Command Palette surface & selected row (standard & Increase Contrast).
                let activeRowBg = PurloryTheme.composited(theme.activeBg, over: pillOpaque)
                for increaseContrast in [false, true] {
                    let secondary = theme.panelSecondaryInk(increaseContrast: increaseContrast)
                    let target: CGFloat = increaseContrast ? 5.5 : 4.5
                    XCTAssertGreaterThanOrEqual(theme.ink.contrastRatio(against: pillOpaque), 7.0, "\(label): QCP ink")
                    XCTAssertGreaterThanOrEqual(
                        theme.ink.contrastRatio(against: activeRowBg),
                        7.0,
                        "\(label): QCP ink active"
                    )
                    XCTAssertGreaterThanOrEqual(
                        secondary.contrastRatio(against: pillOpaque),
                        target,
                        "\(label): QCP secondary (IC=\(increaseContrast))"
                    )
                    XCTAssertGreaterThanOrEqual(
                        secondary.contrastRatio(against: activeRowBg),
                        target,
                        "\(label): QCP secondary active (IC=\(increaseContrast))"
                    )
                }

                // 6. Selection Polish panel (proposal card, apply button, primary CTA button).
                let proposalSurface = PurloryTheme.composited(theme.novelBg, over: theme.editorSurface)
                let applyButtonSurface = PurloryTheme.composited(theme.chip, over: statusOpaque)
                for increaseContrast in [false, true] {
                    let target: CGFloat = increaseContrast ? 7.0 : 4.5
                    let proposalAccent = theme.readableAccent(over: proposalSurface, increaseContrast: increaseContrast)
                    let applyAccent = theme.readableAccent(over: applyButtonSurface, increaseContrast: increaseContrast)
                    XCTAssertGreaterThanOrEqual(
                        proposalAccent.contrastRatio(against: proposalSurface),
                        target,
                        "\(label): polish header accent (IC=\(increaseContrast))"
                    )
                    XCTAssertGreaterThanOrEqual(
                        applyAccent.contrastRatio(against: applyButtonSurface),
                        target,
                        "\(label): polish apply accent (IC=\(increaseContrast))"
                    )
                    XCTAssertGreaterThanOrEqual(
                        theme.ink.contrastRatio(against: proposalSurface),
                        7.0,
                        "\(label): polish proposal prose"
                    )
                }
                XCTAssertGreaterThanOrEqual(
                    theme.novel.accessibleForeground().contrastRatio(against: theme.novel), 4.5,
                    "\(label): CTA foreground on accent"
                )
            }
        }
    }

    // MARK: - Backward-Compatible Persistence & Live Panel Propagation

    func testLegacyPersistedThemeAndPalettePreferencesDecodeSafely() throws {
        let suite = "Purlory.Phase1B.LegacyMigration.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // Legacy / mixed-case / alias / unknown preset strings decode safely without crash.
        let cases: [(Any, PurloryThemePreset)] = [
            ("purlory", .purlory),
            ("CLAUDE", .claude),
            ("  Sepia  ", .sepia),
            ("sage", .sage),
            ("botanical", .purlory),
            ("default", .purlory),
            ("parchment", .claude),
            ("unknown-removed-theme", .purlory),
            (12345, .purlory)
        ]
        for (raw, expected) in cases {
            defaults.set(raw, forKey: "purlory.theme.preset")
            let settings = PaletteSettings(defaults: defaults)
            XCTAssertEqual(settings.preset, expected, "Failed to decode persisted preset \(raw)")
        }

        // Legacy custom palette with '#' prefixes and truncated slot count decodes safely.
        defaults.set(true, forKey: "purlory.palette.enabled")
        defaults.set(["#FAF8F3", "0xE8E164", "112233"], forKey: "purlory.palette.light")
        defaults.set(["not-a-hex", "bad"], forKey: "purlory.palette.dark")
        let custom = PaletteSettings(defaults: defaults)
        XCTAssertTrue(custom.enabled)
        XCTAssertEqual(custom.light.hexes.count, PurloryPalette.slotCount)
        XCTAssertEqual(custom.light.hexes[0], 0xFAF8F3)
        XCTAssertEqual(custom.light.hexes[1], 0xE8E164)
        XCTAssertEqual(custom.light.hexes[2], 0x112233)
        XCTAssertEqual(custom.dark, .darkDefault)

        // Selecting a curated preset cleanly exits legacy custom palette mode.
        custom.selectPreset(.sepia)
        XCTAssertEqual(custom.preset, .sepia)
        XCTAssertFalse(custom.enabled)
        XCTAssertEqual(custom.theme(for: .light), .sepiaLight)
        XCTAssertEqual(custom.theme(for: .dark), .sepiaDark)
    }

    func testOpenQuickCommandAndAssistancePanelsUpdateLiveWhenPresetChanges() async throws {
        defer {
            WorkspaceQuickCommandPanel.active?.close()
            WorkspaceAssistancePanel.active?.close()
        }

        let h = try await FramedWorkspaceHarness(appearance: .dark, preset: .purlory, reduceMotion: true)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)
        h.fixture.session.updateSelectedDocumentBody("실시간 테마 전환 테스트 문장입니다.")
        let editor = try await h.editor()
        editor.setSelectedRange(NSRange(location: 0, length: 4))

        // 1. Open Quick Command Palette and switch preset live.
        let qcp = try XCTUnwrap(WorkspaceQuickCommandPanel.present(
            session: h.fixture.session,
            requests: h.requests,
            theme: h.palette.theme(for: .dark),
            palette: h.palette,
            toggleTheme: {}
        ))
        XCTAssertEqual(WorkspaceQuickCommandPanel.activeTheme, .dark)
        h.palette.selectPreset(.sepia)
        await Task.yield()
        XCTAssertEqual(WorkspaceQuickCommandPanel.activeTheme, .sepiaDark)
        qcp.close()

        // 2. Open Selection Polish panel and switch preset live.
        let assistance = WorkspaceAssistance(
            session: h.fixture.session,
            requests: h.requests,
            margin: LivingMarginModel(),
            palette: h.palette
        ) { _, _ in
            AskAnswerGeneration { emit in try emit("다듬은 테스트 문장입니다.") }
        }
        _ = await assistance.runInline(.polish, editor: editor)
        XCTAssertEqual(WorkspaceAssistancePanel.activeTheme, .sepiaDark)
        h.palette.selectPreset(.sage)
        await Task.yield()
        XCTAssertEqual(WorkspaceAssistancePanel.activeTheme, .sageDark)
    }

    // MARK: - SF Symbols Unification & SVG Retirement

    private static let canonicalSymbols = [
        "star",
        "book",
        "square.and.arrow.down",
        "checklist",
        "folder",
        "folder.badge.plus",
        "person",
        "person.2",
        "person.2.fill",
        "arrow.triangle.branch",
        "point.topleft.down.curvedto.point.bottomright.up",
        "sparkles",
        "magnifyingglass",
        "circle.lefthalf.filled",
        "rectangle.split.3x1",
        "plus",
        "minus",
        "xmark",
        "doc.text",
        "doc.text.fill",
        "doc.on.doc",
        "doc.badge.arrow.up",
        "doc.text.magnifyingglass",
        "align.vertical.center",
        "eye",
        "text.quote",
        "wand.and.stars",
        "arrow.up.forward.square",
        "chevron.up",
        "chevron.down",
        "line.3.horizontal",
        "slider.horizontal.3",
        "ellipsis",
        "square.and.pencil",
        "clock.arrow.circlepath",
        "arrow.down.right.and.arrow.up.left",
        "text.book.closed",
        "checkmark.seal",
        "command",
        "text.magnifyingglass",
        "gearshape",
        "text.alignleft",
        "text.bubble",
        "pencil",
        "map",
        "arrow.up.arrow.down",
        "square.grid.2x2",
        "viewfinder",
        "text.line.first.and.arrowtriangle.forward",
        "bookmark",
        "bookmark.fill",
        "sun.max",
        "moon",
        "arrow.counterclockwise",
        "book.closed",
        "sidebar.right"
    ]

    func testWorkspaceIconsOnlyAcceptNativeIdentifiers() {
        for retired in ["grip-vertical", "file-symlink"] {
            XCTAssertNil(WorkspaceIcons.image(retired))
        }
    }

    func testAllWorkspaceIconIdentifiersResolveAsNativeSFSymbolsWithZeroSVGOverrides() throws {
        XCTAssertFalse(Self.canonicalSymbols.isEmpty)
        for symbol in Self.canonicalSymbols {
            XCTAssertNotNil(
                NSImage(systemSymbolName: symbol, accessibilityDescription: nil),
                "Invalid SF Symbol '\(symbol)'"
            )
            let image = try XCTUnwrap(WorkspaceIcons.image(symbol, size: 14))
            XCTAssertTrue(image.isTemplate, "Workspace icon '\(symbol)' should be a template SF Symbol")
            image.isTemplate = false
            let next = try XCTUnwrap(WorkspaceIcons.image(symbol, size: 14))
            XCTAssertTrue(next.isTemplate, "Changing one button should not change the cached template")
        }

        // Verify zero purlory-icon-*.svg files remain in the workspace UI source tree.
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let iconsDir = repoRoot.appendingPathComponent("Sources/PurloryWorkspaceUI/Resources/Icons")
        if FileManager.default.fileExists(atPath: iconsDir.path) {
            let entries = try FileManager.default.contentsOfDirectory(atPath: iconsDir.path)
            let svgs = entries.filter { $0.hasPrefix("purlory-icon-") && $0.hasSuffix(".svg") }
            XCTAssertTrue(svgs.isEmpty, "Retired SVG icon overrides still exist: \(svgs)")
        }
    }
}
