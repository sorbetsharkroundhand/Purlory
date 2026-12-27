import AppKit
@testable import PurloryCore
@testable import PurloryIntelligence
@testable import PurloryWorkspaceUI
import SwiftUI
import XCTest

/// 의미 텍스트 토큰의 WCAG 대비 검증 (이슈 #29 / #65 Phase 5).
///
/// 계약:
/// - ink·ink2·ink3는 **의미 정보용** — 실제 합성 배경 위에서 4.5:1 이상.
/// - ghost·sep 등은 장식 전용 — 대비 하한을 적용하지 않는 대신 의미 텍스트에
///   쓰지 않는다는 것이 토큰 계약(Theme.swift 주석).
@MainActor
final class ContrastTests: XCTestCase {
    /// sRGB 상대 휘도 (WCAG 정의).
    private func luminance(_ hex: UInt32) -> Double {
        func channel(_ v: UInt32) -> Double {
            let c = Double(v) / 255
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let r = channel((hex >> 16) & 0xFF)
        let g = channel((hex >> 8) & 0xFF)
        let b = channel(hex & 0xFF)
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    private func ratio(_ a: UInt32, _ b: UInt32) -> Double {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    func test라이트테마_의미텍스트는45대1이상이다() {
        assertMeaningfulTextContrast(.light)
    }

    func test다크테마_의미텍스트는45대1이상이다() {
        assertMeaningfulTextContrast(.dark)
    }

    func test클로드라이트테마_의미텍스트는45대1이상이다() {
        let theme = PurloryTheme.claudeLight
        assertMeaningfulTextContrast(theme)
        assertMeaningfulTextContrast(
            theme,
            surfaces: [
                theme.inactiveEditorSurface,
                theme.activeToolSurface,
                theme.inactiveToolSurface
            ]
        )
    }

    func test클로드다크테마_의미텍스트는45대1이상이다() {
        let theme = PurloryTheme.claudeDark
        assertMeaningfulTextContrast(theme)
        assertMeaningfulTextContrast(
            theme,
            surfaces: [
                theme.inactiveEditorSurface,
                theme.activeToolSurface,
                theme.inactiveToolSurface
            ]
        )
    }

    func test모든큐레이션테마_의미텍스트는45대1이상이다() {
        for preset in PurloryThemePreset.allCases {
            for scheme in [ColorScheme.light, .dark] {
                let theme = PurloryTheme.of(scheme, preset: preset)
                assertMeaningfulTextContrast(theme)
                assertMeaningfulTextContrast(
                    theme,
                    surfaces: [
                        theme.inactiveEditorSurface,
                        theme.activeToolSurface,
                        theme.inactiveToolSurface
                    ]
                )
            }
        }
    }

    private func assertMeaningfulTextContrast(
        _ theme: PurloryTheme,
        surfaces: [NSColor]? = nil
    ) {
        let targets = surfaces ?? [theme.editorSurface, theme.cardSurface, theme.workspaceSurface]
        for surface in targets {
            for (name, color) in [("ink", theme.ink), ("ink2", theme.ink2), ("ink3", theme.ink3)] {
                XCTAssertGreaterThanOrEqual(ratio(color.hexValue, surface.hexValue), 4.5, name)
            }
        }
    }

    func test위험상태색은비텍스트최소31을넘는다() {
        // danger·warning은 모든 프리셋의 실제 배경 위에서 비텍스트 최소 3:1 기준을 충족한다.
        for preset in PurloryThemePreset.allCases {
            for scheme in [ColorScheme.light, .dark] {
                let theme = PurloryTheme.of(scheme, preset: preset)
                XCTAssertGreaterThanOrEqual(
                    ratio(theme.danger.hexValue, theme.editorSurface.hexValue),
                    3.0,
                    "\(preset.rawValue).\(scheme) danger"
                )
                XCTAssertGreaterThanOrEqual(
                    ratio(theme.warning.hexValue, theme.editorSurface.hexValue),
                    3.0,
                    "\(preset.rawValue).\(scheme) warning"
                )
            }
        }
    }

    func test링크레이블과구문색은모든프리셋에서합성대비를충족한다() {
        let themes = PurloryThemePreset.allCases.flatMap { [
            PurloryTheme.of(.light, preset: $0),
            PurloryTheme.of(.dark, preset: $0)
        ] }
        for theme in themes {
            let normalLabel = PurloryTheme.composited(
                theme.linkLabelColor(increaseContrast: false),
                over: theme.editorSurface
            )
            let normalSyntax = PurloryTheme.composited(
                theme.linkSyntaxColor(increaseContrast: false),
                over: theme.editorSurface
            )
            let highLabel = PurloryTheme.composited(
                theme.linkLabelColor(increaseContrast: true),
                over: theme.editorSurface
            )
            let highSyntax = PurloryTheme.composited(
                theme.linkSyntaxColor(increaseContrast: true),
                over: theme.editorSurface
            )

            XCTAssertGreaterThanOrEqual(normalLabel.contrastRatio(against: theme.editorSurface), 4.5)
            XCTAssertGreaterThanOrEqual(normalSyntax.contrastRatio(against: theme.editorSurface), 4.5)
            XCTAssertGreaterThanOrEqual(highLabel.contrastRatio(against: theme.editorSurface), 7.0)
            XCTAssertGreaterThanOrEqual(highSyntax.contrastRatio(against: theme.editorSurface), 4.5)
            XCTAssertGreaterThanOrEqual(
                highSyntax.contrastRatio(against: theme.editorSurface),
                normalSyntax.contrastRatio(against: theme.editorSurface)
            )
        }
    }
}
