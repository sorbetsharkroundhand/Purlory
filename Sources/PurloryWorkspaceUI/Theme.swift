import AppKit
import CoreText
import SwiftUI
import PurloryDocumentEngine
import PurloryIntelligence

/// Built-in curated warm literary theme presets selectable in Settings and the workspace pouch.
public enum PurloryThemePreset: String, CaseIterable, Identifiable, Sendable {
    case purlory
    case claude
    case sepia
    case sage

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .purlory: return "기본 (종이·호박)"
        case .claude: return "Claude (양피지·클레이)"
        case .sepia: return "세피아 (고서·월넛)"
        case .sage: return "서재 (린넨·세이지)"
        }
    }

    public var shortLabel: String {
        switch self {
        case .purlory: return "기본"
        case .claude: return "Claude"
        case .sepia: return "세피아"
        case .sage: return "서재"
        }
    }

    public var subtitle: String {
        switch self {
        case .purlory: return "따뜻한 미색 종이와 은은한 호박색 포인트"
        case .claude: return "부드러운 양피지와 따뜻한 테라코타 클레이"
        case .sepia: return "오래된 책 같은 고서 세피아와 월넛 잉크"
        case .sage: return "차분한 린넨 종이와 깊은 서재 세이지"
        }
    }

    /// Safely decodes persisted preset identifiers, including legacy aliases and unknown values.
    public static func resolve(persistedRawValue: String?) -> PurloryThemePreset {
        guard let raw = persistedRawValue?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
            !raw.isEmpty
        else { return .purlory }
        if let direct = PurloryThemePreset(rawValue: raw) {
            return direct
        }
        switch raw {
        case "default", "botanical", "paper", "amber":
            return .purlory
        case "parchment", "clay", "terracotta":
            return .claude
        case "book", "walnut", "antique":
            return .sepia
        case "study", "moss", "linen":
            return .sage
        default:
            return .purlory
        }
    }
}

/// Editorial paper and botanical purlory, shared by AppKit and SwiftUI.
/// Small meaningful text retains AA contrast rather than the mockup's decorative opacity.
public struct PurloryTheme: Equatable, @unchecked Sendable {  // NSColor 불변 보관만 하므로 안전
    /// Manuscript surfaces remain opaque, including with a custom palette.
    public var editorSurface: NSColor { glassWin.withAlphaComponent(1) }
    public var editorSurfaceC: Color { Color(nsColor: editorSurface) }
    public var workspaceSurface: NSColor { toolbar.withAlphaComponent(1) }
    public var workspaceSurfaceC: Color { Color(nsColor: workspaceSurface) }
    public var cardSurface: NSColor { sidebarTint.withAlphaComponent(1) }
    public var cardSurfaceC: Color { Color(nsColor: cardSurface) }
    var workspaceTerracotta: NSColor {
        NSColor(hex: isDark ? 0xE18464 : 0xA64726)
    }

    /// Whether this theme represents a dark appearance, including custom dark palettes.
    public let isDark: Bool
    public let ink: NSColor
    public let ink2: NSColor
    public let ink3: NSColor
    public let caret: NSColor
    public let mutedInk: NSColor
    public let ghost: NSColor
    /// Meaningful suggestion and placeholder text, separate from decorative tint.
    public let ghostSuggestion: NSColor
    public let blue: NSColor
    public let sep: NSColor
    public let sepStrong: NSColor
    public let borderHairline: NSColor
    public let hover: NSColor
    public let activeBg: NSColor
    public let chip: NSColor
    public let chipBorder: NSColor
    public let pill: NSColor
    public let pillBorder: NSColor
    public let kbd: NSColor
    public let codeBg: NSColor
    public let glassWin: NSColor
    public let toolbar: NSColor
    public let sidebarTint: NSColor
    public let statusbar: NSColor
    public let inactiveEditorSurface: NSColor
    public let activeToolSurface: NSColor
    public let inactiveToolSurface: NSColor
    /// 커서가 놓인 줄의 은은한 하이라이트 (글로우 대체 — 에디터 v3.1).
    public let activeLine: NSColor
    /// Outline fallback when a custom fill would obscure meaningful text.
    public let activeLineOutline: NSColor?
    /// Rounded selection fill uses a restrained tint of the command accent.
    public let selection: NSColor
    /// 드래그 선택 영역의 헤어라인 테두리 — 채움과 같은 민트 계열, 더 또렷하게.
    public let selectionBorder: NSColor
    /// Fiction commands share the same accent family as the writing workspace.
    public let novel: NSColor
    /// 소설 액센트의 은은한 배경 틴트 (활성 행·배지).
    public let novelBg: NSColor
    /// 위험(삭제·오류·파괴적 동작) 상태색 (#56) — 라이트는 흰 바탕 대비를 위해
    /// 진하게, 다크는 시스템 레드 계열.
    public let danger: NSColor
    /// 위험 배경 틴트 — 삭제 확인 배지·호버 면.
    public let dangerBg: NSColor
    /// 주의(다운로드 중·로딩 등 진행 경고) 상태색 (#56) — 상태 점·배지.
    public let warning: NSColor
    /// 토글 스위치 노브(GlassSwitch) — 유리 위에서도 읽히는 불투명 밝은 원.
    /// 그림자는 정의상 항상 검정 알파라 토큰으로 만들지 않는다 (예외, #56).
    public let knob: NSColor

    /// Curated warm literary amber/ochre accent paired with warm paper and charcoal surfaces.
    public static let accentSeed: UInt32 = 0xD4A15A
    static let accentLight = NSColor(hex: 0x7D5318)
    private static let claudeAccentLight = NSColor(hex: 0xA64726)
    private static let claudeAccentDark = NSColor(hex: 0xE18464)
    private static let sepiaAccentLight = NSColor(hex: 0x8B421F)
    private static let sepiaAccentDark = NSColor(hex: 0xDFA06A)
    private static let sageAccentLight = NSColor(hex: 0x2B5E42)
    private static let sageAccentDark = NSColor(hex: 0x8FBD9A)

    public static let light = PurloryTheme(
        isDark: false,
        ink: NSColor(hex: 0x191816),
        ink2: NSColor(hex: 0x4E4B45),
        ink3: NSColor(hex: 0x6A665E),
        caret: NSColor(hex: 0x191816),
        mutedInk: NSColor(hex: 0x8C877E),
        // Decorative only; suggestions use a separate readable foreground.
        ghost: NSColor(hex: 0xA8A298),
        ghostSuggestion: NSColor(hex: 0x57544E),
        blue: accentLight,
        sep: NSColor(hex: 0x191816, alpha: 0.07),
        sepStrong: NSColor(hex: 0x191816, alpha: 0.13),
        borderHairline: NSColor(hex: 0x191816, alpha: 0.13),
        hover: NSColor(hex: 0x191816, alpha: 0.04),
        activeBg: accentLight.withAlphaComponent(0.10),
        chip: NSColor(hex: 0x191816, alpha: 0.028),
        chipBorder: .clear,
        pill: NSColor(hex: 0xFBF9F4, alpha: 0.92),
        pillBorder: NSColor(hex: 0xE4DFD4),
        kbd: NSColor(hex: 0xF4F1EA),
        codeBg: NSColor(hex: 0x191816, alpha: 0.04),
        glassWin: NSColor(hex: 0xFAF8F3),
        toolbar: NSColor(hex: 0xF5F2EA, alpha: 0.78),
        sidebarTint: NSColor(hex: 0xF4F1EA),
        statusbar: NSColor(hex: 0xF4F1E9, alpha: 0.80),
        inactiveEditorSurface: NSColor(hex: 0xF6F4EE),
        activeToolSurface: NSColor(hex: 0xF7F5EE),
        inactiveToolSurface: NSColor(hex: 0xEFECE4),
        activeLine: NSColor(hex: 0x191816, alpha: 0.038),
        activeLineOutline: nil,
        selection: accentLight.withAlphaComponent(0.16),
        selectionBorder: accentLight.withAlphaComponent(0.45),
        novel: accentLight,
        novelBg: accentLight.withAlphaComponent(0.08),
        danger: NSColor(hex: 0xC2281E),
        dangerBg: NSColor(hex: 0xC2281E, alpha: 0.14),
        warning: NSColor(hex: 0x995900),
        knob: NSColor.white
    )

    public static let dark = PurloryTheme(
        isDark: true,
        ink: NSColor(hex: 0xF2EFE9),
        ink2: NSColor(hex: 0xB2ADA4),
        ink3: NSColor(hex: 0x9E9990),
        caret: NSColor(hex: 0xF2EFE9),
        mutedInk: NSColor(hex: 0x6E6B64),
        ghost: NSColor(hex: 0x5C5953),
        ghostSuggestion: NSColor(hex: 0xA8A39A),
        blue: NSColor(hex: accentSeed),
        sep: NSColor(hex: 0xF2EFE9, alpha: 0.062),
        sepStrong: NSColor(hex: 0xF2EFE9, alpha: 0.115),
        borderHairline: NSColor(hex: 0xF2EFE9, alpha: 0.115),
        hover: NSColor(hex: 0xF2EFE9, alpha: 0.045),
        activeBg: NSColor(hex: accentSeed, alpha: 0.13),
        chip: NSColor(hex: 0xF2EFE9, alpha: 0.028),
        chipBorder: .clear,
        pill: NSColor(hex: 0x1C1C1A, alpha: 0.94),
        pillBorder: NSColor(white: 1, alpha: 0.10),
        kbd: NSColor(hex: 0xF2EFE9, alpha: 0.06),
        codeBg: NSColor(hex: 0xF2EFE9, alpha: 0.045),
        glassWin: NSColor(hex: 0x1B1B19),
        toolbar: NSColor(hex: 0x0E0E0D, alpha: 0.72),
        sidebarTint: NSColor(hex: 0x141413),
        statusbar: NSColor(hex: 0x141413, alpha: 0.82),
        inactiveEditorSurface: NSColor(hex: 0x171715),
        activeToolSurface: NSColor(hex: 0x181816),
        inactiveToolSurface: NSColor(hex: 0x131312),
        activeLine: NSColor(hex: 0xF2EFE9, alpha: 0.038),
        activeLineOutline: nil,
        selection: NSColor(hex: accentSeed, alpha: 0.24),
        selectionBorder: NSColor(hex: accentSeed, alpha: 0.52),
        novel: NSColor(hex: accentSeed),
        novelBg: NSColor(hex: accentSeed, alpha: 0.11),
        danger: NSColor(hex: 0xFF6961),
        dangerBg: NSColor(hex: 0xFF6961, alpha: 0.18),
        warning: NSColor(hex: 0xFFB340),
        knob: NSColor.white
    )

    public static let claudeLight = PurloryTheme(
        isDark: false,
        ink: NSColor(hex: 0x292724),
        ink2: NSColor(hex: 0x514E48),
        ink3: NSColor(hex: 0x66635C),
        caret: claudeAccentLight,
        mutedInk: NSColor(hex: 0x85827A),
        ghost: NSColor(hex: 0xA8A49B),
        ghostSuggestion: NSColor(hex: 0x5A5751),
        blue: claudeAccentLight,
        sep: NSColor(hex: 0xE2DFD5),
        sepStrong: NSColor(hex: 0xD6D2C6),
        borderHairline: NSColor(hex: 0xE2DFD5),
        hover: NSColor(hex: 0x292724, alpha: 0.04),
        activeBg: claudeAccentLight.withAlphaComponent(0.11),
        chip: NSColor(hex: 0x292724, alpha: 0.028),
        chipBorder: .clear,
        pill: NSColor(hex: 0xFAF8F2, alpha: 0.94),
        pillBorder: NSColor(hex: 0xE2DFD5),
        kbd: NSColor(hex: 0xF0EEE7),
        codeBg: NSColor(hex: 0x292724, alpha: 0.04),
        glassWin: NSColor(hex: 0xF7F5EE),
        toolbar: NSColor(hex: 0xECEAE2, alpha: 0.80),
        sidebarTint: NSColor(hex: 0xF0EEE7),
        statusbar: NSColor(hex: 0xECEAE2, alpha: 0.80),
        inactiveEditorSurface: NSColor(hex: 0xF2F0E8),
        activeToolSurface: NSColor(hex: 0xF4F2EB),
        inactiveToolSurface: NSColor(hex: 0xECEAE2),
        activeLine: NSColor(hex: 0x292724, alpha: 0.038),
        activeLineOutline: nil,
        selection: claudeAccentLight.withAlphaComponent(0.17),
        selectionBorder: claudeAccentLight.withAlphaComponent(0.45),
        novel: claudeAccentLight,
        novelBg: claudeAccentLight.withAlphaComponent(0.09),
        danger: NSColor(hex: 0xC2281E),
        dangerBg: NSColor(hex: 0xC2281E, alpha: 0.14),
        warning: NSColor(hex: 0x995900),
        knob: NSColor.white
    )

    public static let claudeDark = PurloryTheme(
        isDark: true,
        ink: NSColor(hex: 0xE8E6DF),
        ink2: NSColor(hex: 0xBBB8AE),
        ink3: NSColor(hex: 0xA6A39A),
        caret: claudeAccentDark,
        mutedInk: NSColor(hex: 0x8C8980),
        ghost: NSColor(hex: 0x5E5B55),
        ghostSuggestion: NSColor(hex: 0xB5B2A8),
        blue: claudeAccentDark,
        sep: NSColor(hex: 0x33312D),
        sepStrong: NSColor(hex: 0x3E3B36),
        borderHairline: NSColor(hex: 0x33312D),
        hover: NSColor(hex: 0xE8E6DF, alpha: 0.045),
        activeBg: claudeAccentDark.withAlphaComponent(0.14),
        chip: NSColor(hex: 0xE8E6DF, alpha: 0.028),
        chipBorder: .clear,
        pill: NSColor(hex: 0x282623, alpha: 0.94),
        pillBorder: NSColor(hex: 0x3E3B36),
        kbd: NSColor(hex: 0xE8E6DF, alpha: 0.06),
        codeBg: NSColor(hex: 0xE8E6DF, alpha: 0.045),
        glassWin: NSColor(hex: 0x242320),
        toolbar: NSColor(hex: 0x1C1B19, alpha: 0.72),
        sidebarTint: NSColor(hex: 0x1F1E1B),
        statusbar: NSColor(hex: 0x1C1B19, alpha: 0.82),
        inactiveEditorSurface: NSColor(hex: 0x201F1C),
        activeToolSurface: NSColor(hex: 0x22211E),
        inactiveToolSurface: NSColor(hex: 0x1D1C19),
        activeLine: NSColor(hex: 0xE8E6DF, alpha: 0.038),
        activeLineOutline: nil,
        selection: claudeAccentDark.withAlphaComponent(0.24),
        selectionBorder: claudeAccentDark.withAlphaComponent(0.55),
        novel: claudeAccentDark,
        novelBg: claudeAccentDark.withAlphaComponent(0.12),
        danger: NSColor(hex: 0xFF6961),
        dangerBg: NSColor(hex: 0xFF6961, alpha: 0.18),
        warning: NSColor(hex: 0xFFB340),
        knob: NSColor.white
    )

    public static let sepiaLight = PurloryTheme(
        isDark: false,
        ink: NSColor(hex: 0x2B2118),
        ink2: NSColor(hex: 0x4C3D2F),
        ink3: NSColor(hex: 0x614F3F),
        caret: sepiaAccentLight,
        mutedInk: NSColor(hex: 0x7F6E5D),
        ghost: NSColor(hex: 0xA49380),
        ghostSuggestion: NSColor(hex: 0x534334),
        blue: sepiaAccentLight,
        sep: NSColor(hex: 0xDDD1B8),
        sepStrong: NSColor(hex: 0xCEC0A4),
        borderHairline: NSColor(hex: 0xDDD1B8),
        hover: NSColor(hex: 0x2B2118, alpha: 0.045),
        activeBg: sepiaAccentLight.withAlphaComponent(0.11),
        chip: NSColor(hex: 0x2B2118, alpha: 0.03),
        chipBorder: .clear,
        pill: NSColor(hex: 0xF8F2E3, alpha: 0.94),
        pillBorder: NSColor(hex: 0xDDD1B8),
        kbd: NSColor(hex: 0xEAE0C7),
        codeBg: NSColor(hex: 0x2B2118, alpha: 0.045),
        glassWin: NSColor(hex: 0xF5EEDB),
        toolbar: NSColor(hex: 0xE3D8BC, alpha: 0.80),
        sidebarTint: NSColor(hex: 0xEAE0C7),
        statusbar: NSColor(hex: 0xE6DBC1, alpha: 0.82),
        inactiveEditorSurface: NSColor(hex: 0xEFE6CE),
        activeToolSurface: NSColor(hex: 0xF1E8D2),
        inactiveToolSurface: NSColor(hex: 0xE7DCC2),
        activeLine: NSColor(hex: 0x2B2118, alpha: 0.04),
        activeLineOutline: nil,
        selection: sepiaAccentLight.withAlphaComponent(0.17),
        selectionBorder: sepiaAccentLight.withAlphaComponent(0.45),
        novel: sepiaAccentLight,
        novelBg: sepiaAccentLight.withAlphaComponent(0.09),
        danger: NSColor(hex: 0xC2281E),
        dangerBg: NSColor(hex: 0xC2281E, alpha: 0.14),
        warning: NSColor(hex: 0x995900),
        knob: NSColor.white
    )

    public static let sepiaDark = PurloryTheme(
        isDark: true,
        ink: NSColor(hex: 0xEFE6D8),
        ink2: NSColor(hex: 0xBFB2A0),
        ink3: NSColor(hex: 0xAA9D8B),
        caret: sepiaAccentDark,
        mutedInk: NSColor(hex: 0x8A7D6C),
        ghost: NSColor(hex: 0x62574A),
        ghostSuggestion: NSColor(hex: 0xBAAD9B),
        blue: sepiaAccentDark,
        sep: NSColor(hex: 0x332B24),
        sepStrong: NSColor(hex: 0x41372E),
        borderHairline: NSColor(hex: 0x332B24),
        hover: NSColor(hex: 0xEFE6D8, alpha: 0.045),
        activeBg: sepiaAccentDark.withAlphaComponent(0.14),
        chip: NSColor(hex: 0xEFE6D8, alpha: 0.03),
        chipBorder: .clear,
        pill: NSColor(hex: 0x25201B, alpha: 0.94),
        pillBorder: NSColor(hex: 0x41372E),
        kbd: NSColor(hex: 0xEFE6D8, alpha: 0.06),
        codeBg: NSColor(hex: 0xEFE6D8, alpha: 0.045),
        glassWin: NSColor(hex: 0x201B17),
        toolbar: NSColor(hex: 0x13100D, alpha: 0.72),
        sidebarTint: NSColor(hex: 0x181410),
        statusbar: NSColor(hex: 0x171310, alpha: 0.82),
        inactiveEditorSurface: NSColor(hex: 0x1C1713),
        activeToolSurface: NSColor(hex: 0x1D1814),
        inactiveToolSurface: NSColor(hex: 0x16120F),
        activeLine: NSColor(hex: 0xEFE6D8, alpha: 0.04),
        activeLineOutline: nil,
        selection: sepiaAccentDark.withAlphaComponent(0.24),
        selectionBorder: sepiaAccentDark.withAlphaComponent(0.55),
        novel: sepiaAccentDark,
        novelBg: sepiaAccentDark.withAlphaComponent(0.12),
        danger: NSColor(hex: 0xFF6961),
        dangerBg: NSColor(hex: 0xFF6961, alpha: 0.18),
        warning: NSColor(hex: 0xFFB340),
        knob: NSColor.white
    )

    public static let sageLight = PurloryTheme(
        isDark: false,
        ink: NSColor(hex: 0x1E221B),
        ink2: NSColor(hex: 0x474D41),
        ink3: NSColor(hex: 0x5D6356),
        caret: sageAccentLight,
        mutedInk: NSColor(hex: 0x7C8275),
        ghost: NSColor(hex: 0x9FA598),
        ghostSuggestion: NSColor(hex: 0x4E5448),
        blue: sageAccentLight,
        sep: NSColor(hex: 0xD9DCD0),
        sepStrong: NSColor(hex: 0xC9CEC0),
        borderHairline: NSColor(hex: 0xD9DCD0),
        hover: NSColor(hex: 0x1E221B, alpha: 0.04),
        activeBg: sageAccentLight.withAlphaComponent(0.10),
        chip: NSColor(hex: 0x1E221B, alpha: 0.028),
        chipBorder: .clear,
        pill: NSColor(hex: 0xF9F9F3, alpha: 0.94),
        pillBorder: NSColor(hex: 0xD9DCD0),
        kbd: NSColor(hex: 0xEBEBE1),
        codeBg: NSColor(hex: 0x1E221B, alpha: 0.04),
        glassWin: NSColor(hex: 0xF6F6EF),
        toolbar: NSColor(hex: 0xE4E4D9, alpha: 0.80),
        sidebarTint: NSColor(hex: 0xEBEBE1),
        statusbar: NSColor(hex: 0xE8E8DD, alpha: 0.82),
        inactiveEditorSurface: NSColor(hex: 0xF0F0E7),
        activeToolSurface: NSColor(hex: 0xF2F2E9),
        inactiveToolSurface: NSColor(hex: 0xE8E8DD),
        activeLine: NSColor(hex: 0x1E221B, alpha: 0.038),
        activeLineOutline: nil,
        selection: sageAccentLight.withAlphaComponent(0.16),
        selectionBorder: sageAccentLight.withAlphaComponent(0.45),
        novel: sageAccentLight,
        novelBg: sageAccentLight.withAlphaComponent(0.08),
        danger: NSColor(hex: 0xC2281E),
        dangerBg: NSColor(hex: 0xC2281E, alpha: 0.14),
        warning: NSColor(hex: 0x995900),
        knob: NSColor.white
    )

    public static let sageDark = PurloryTheme(
        isDark: true,
        ink: NSColor(hex: 0xECEEE7),
        ink2: NSColor(hex: 0xB6BDB0),
        ink3: NSColor(hex: 0x9EA698),
        caret: sageAccentDark,
        mutedInk: NSColor(hex: 0x7C8376),
        ghost: NSColor(hex: 0x5B6156),
        ghostSuggestion: NSColor(hex: 0xAEB5A8),
        blue: sageAccentDark,
        sep: NSColor(hex: 0x2B3029),
        sepStrong: NSColor(hex: 0x373E34),
        borderHairline: NSColor(hex: 0x2B3029),
        hover: NSColor(hex: 0xECEEE7, alpha: 0.045),
        activeBg: sageAccentDark.withAlphaComponent(0.13),
        chip: NSColor(hex: 0xECEEE7, alpha: 0.028),
        chipBorder: .clear,
        pill: NSColor(hex: 0x1F231E, alpha: 0.94),
        pillBorder: NSColor(hex: 0x373E34),
        kbd: NSColor(hex: 0xECEEE7, alpha: 0.06),
        codeBg: NSColor(hex: 0xECEEE7, alpha: 0.045),
        glassWin: NSColor(hex: 0x1A1D19),
        toolbar: NSColor(hex: 0x0F110E, alpha: 0.72),
        sidebarTint: NSColor(hex: 0x131612),
        statusbar: NSColor(hex: 0x131612, alpha: 0.82),
        inactiveEditorSurface: NSColor(hex: 0x161915),
        activeToolSurface: NSColor(hex: 0x181B17),
        inactiveToolSurface: NSColor(hex: 0x121511),
        activeLine: NSColor(hex: 0xECEEE7, alpha: 0.038),
        activeLineOutline: nil,
        selection: sageAccentDark.withAlphaComponent(0.24),
        selectionBorder: sageAccentDark.withAlphaComponent(0.52),
        novel: sageAccentDark,
        novelBg: sageAccentDark.withAlphaComponent(0.11),
        danger: NSColor(hex: 0xFF6961),
        dangerBg: NSColor(hex: 0xFF6961, alpha: 0.18),
        warning: NSColor(hex: 0xFFB340),
        knob: NSColor.white
    )

    public static func of(_ scheme: ColorScheme) -> PurloryTheme {
        scheme == .dark ? .dark : .light
    }

    public static func of(_ scheme: ColorScheme, preset: PurloryThemePreset) -> PurloryTheme {
        switch preset {
        case .purlory:
            return scheme == .dark ? .dark : .light
        case .claude:
            return scheme == .dark ? .claudeDark : .claudeLight
        case .sepia:
            return scheme == .dark ? .sepiaDark : .sepiaLight
        case .sage:
            return scheme == .dark ? .sageDark : .sageLight
        }
    }

    /// 사용자 팔레트를 입힌 테마 — 앱 화면은 전부 이 경로로 만든다.
    public static func of(_ scheme: ColorScheme, palette: PurloryPalette) -> PurloryTheme {
        of(scheme).tinted(with: palette, dark: scheme == .dark)
    }

    // SwiftUI 크롬용 브리지.
    public var inkC: Color { Color(nsColor: ink) }
    public var ink2C: Color { Color(nsColor: ink2) }
    public var caretC: Color { Color(nsColor: caret) }
    public var mutedInkC: Color { Color(nsColor: mutedInk) }
    public var inactiveEditorSurfaceC: Color { Color(nsColor: inactiveEditorSurface) }
    public var activeToolSurfaceC: Color { Color(nsColor: activeToolSurface) }
    public var inactiveToolSurfaceC: Color { Color(nsColor: inactiveToolSurface) }
    public var borderHairlineC: Color { Color(nsColor: borderHairline) }
    /// Reference chrome ink; Increase Contrast retains the accessible application token.
    func workspaceMuted(increaseContrast: Bool) -> NSColor {
        increaseContrast ? ink3 : mutedInk
    }

    var workspaceMuted: NSColor {
        workspaceMuted(increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
    }
    var workspaceMutedC: Color { Color(nsColor: workspaceMuted) }

    /// Readable secondary text for floating panels (Quick Command Palette, Selection Polish).
    /// Always meets AA (>= 4.5:1) in standard mode and strengthens to `ink2` under Increase Contrast.
    func panelSecondaryInk(
        increaseContrast: Bool = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    ) -> NSColor {
        increaseContrast ? ink2 : ink3
    }

    /// Selection fill preserving prose readability in both standard and Increase Contrast modes.
    func selectionColor(
        increaseContrast: Bool = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    ) -> NSColor {
        guard increaseContrast else { return selection }
        let selectedBg = Self.composited(selection, over: editorSurface)
        if ink.contrastRatio(against: selectedBg) >= 7.0 {
            return selection
        }
        return blue.withAlphaComponent(isDark ? 0.18 : 0.14)
    }

    /// Accent text color guaranteed >= 4.5:1 (or >= 7.0:1 under Increase Contrast) over `surface`.
    func readableAccent(
        over surface: NSColor,
        increaseContrast: Bool = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    ) -> NSColor {
        let target: CGFloat = increaseContrast ? 7.0 : 4.5
        let opaqueSurface = surface.withAlphaComponent(1)
        return accessibleColor(
            startingFrom: novel,
            over: [opaqueSurface],
            target: target,
            fallbacks: increaseContrast ? [ink] : [ink2, ink]
        )
    }

    /// Prose link label color guaranteed >= 4.5:1 (or >= 7.0:1 under Increase Contrast)
    /// over both active (`editorSurface`) and inactive (`inactiveEditorSurface`) surfaces.
    func linkLabelColor(increaseContrast: Bool) -> NSColor {
        let target: CGFloat = increaseContrast ? 7.0 : 4.5
        return accessibleLinkColor(
            startingFrom: blue,
            target: target,
            fallbacks: increaseContrast ? [ink] : [ink2, ink]
        )
    }

    /// Prose link syntax/URL delimiter color — quieter than body ink while staying
    /// >= 4.5:1 (or >= 7.0:1 under Increase Contrast) over both active and inactive surfaces.
    func linkSyntaxColor(increaseContrast: Bool) -> NSColor {
        let target: CGFloat = increaseContrast ? 7.0 : 4.5
        return accessibleLinkColor(
            startingFrom: increaseContrast ? ink2 : ink3,
            target: target,
            fallbacks: increaseContrast ? [ink] : [ink2, ink]
        )
    }

    private func accessibleLinkColor(
        startingFrom base: NSColor,
        target: CGFloat,
        fallbacks: [NSColor]
    ) -> NSColor {
        accessibleColor(
            startingFrom: base,
            over: [editorSurface, inactiveEditorSurface],
            target: target,
            fallbacks: fallbacks
        )
    }

    private func accessibleColor(
        startingFrom base: NSColor,
        over surfaces: [NSColor],
        target: CGFloat,
        fallbacks: [NSColor]
    ) -> NSColor {
        func minContrast(_ color: NSColor) -> CGFloat {
            surfaces
                .map { Self.composited(color, over: $0).contrastRatio(against: $0) }
                .min() ?? 1
        }
        if minContrast(base) >= target { return base }

        // Choose adjustment direction from the actual background luminance rather than `isDark`
        // so inverted custom palettes (e.g. black surface in light mode or white in dark mode)
        // adjust away from the real background, then evaluate the opposite direction and extremes.
        let referenceSurface = surfaces.first ?? editorSurface
        let prefersDarkText = referenceSurface.relativeLuminance >= 0.5
        let directions = prefersDarkText ? [true, false] : [false, true]
        var best = base
        var bestContrast = minContrast(base)

        for darken in directions {
            var candidate = base
            for surface in surfaces {
                if Self.composited(candidate, over: surface).contrastRatio(against: surface) < target {
                    candidate = candidate.adjustedForContrast(against: surface, target: target, darken: darken)
                }
            }
            let ratio = minContrast(candidate)
            if ratio >= target { return candidate }
            if ratio > bestContrast {
                best = candidate
                bestContrast = ratio
            }
        }

        let extremes: [NSColor] = prefersDarkText ? [.black, .white] : [.white, .black]
        for fallback in fallbacks + extremes {
            let ratio = minContrast(fallback)
            if ratio >= target { return fallback }
            if ratio > bestContrast {
                best = fallback
                bestContrast = ratio
            }
        }
        return best
    }

    /// Translucent glass icon tokens keep symbols legible without stealing attention from prose.
    func glassIconIdle(increaseContrast: Bool) -> NSColor {
        if increaseContrast {
            return ink.withAlphaComponent(isDark ? 0.92 : 0.88)
        }
        return isDark ? NSColor(hex: 0xE5E1D9, alpha: 0.68) : NSColor(hex: 0x191816, alpha: 0.62)
    }

    var glassIconIdle: NSColor {
        glassIconIdle(increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
    }

    var glassIconHover: NSColor {
        isDark ? NSColor(hex: 0xF2EFE9, alpha: 0.96) : NSColor(hex: 0x191816, alpha: 0.94)
    }

    var glassSelectedFill: NSColor {
        blue.withAlphaComponent(isDark ? 0.18 : 0.14)
    }

    var glassSelectedBorder: NSColor {
        blue.withAlphaComponent(isDark ? 0.36 : 0.32)
    }

    func footerInk(increaseContrast: Bool) -> NSColor {
        if increaseContrast { return ink2 }
        let candidate = NSColor(hex: isDark ? 0x8E8980 : 0x6E6A62)
        let surfaces = [
            editorSurface, cardSurface, workspaceSurface,
            inactiveEditorSurface, activeToolSurface, inactiveToolSurface,
        ]
        if surfaces.allSatisfy({ candidate.contrastRatio(against: $0) >= 4.5 }) {
            return candidate
        }
        return ink3
    }

    var footerInk: NSColor {
        footerInk(increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
    }
    var footerInkC: Color { Color(nsColor: footerInk) }

    var footerInkHover: NSColor {
        NSColor(hex: isDark ? 0xC8C3B9 : 0x3A3834)
    }
    var footerInkHoverC: Color { Color(nsColor: footerInkHover) }

    private var usesClaudeHairlineRim: Bool {
        borderHairline != sepStrong
    }

    var tileRimTop: Color {
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        if usesClaudeHairlineRim {
            if isDark {
                return increaseContrast ? Color(nsColor: ink.withAlphaComponent(0.24)) : sepStrongC
            }
            return increaseContrast
                ? Color(nsColor: ink.withAlphaComponent(0.22))
                : Color(nsColor: NSColor(hex: 0xFAF8F2, alpha: 0.85))
        }
        if isDark {
            return .white.opacity(increaseContrast ? 0.24 : 0.09)
        }
        return increaseContrast ? Color(nsColor: NSColor(hex: 0x191816, alpha: 0.22)) : .white.opacity(0.75)
    }

    var tileRimBottom: Color {
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        if usesClaudeHairlineRim {
            if isDark {
                return increaseContrast ? Color(nsColor: ink.withAlphaComponent(0.14)) : borderHairlineC.opacity(0.78)
            }
            return increaseContrast
                ? Color(nsColor: ink.withAlphaComponent(0.18))
                : borderHairlineC.opacity(0.92)
        }
        if isDark {
            return .white.opacity(increaseContrast ? 0.14 : 0.025)
        }
        return Color(nsColor: NSColor(hex: 0x191816, alpha: increaseContrast ? 0.18 : 0.08))
    }

    public var ink3C: Color { Color(nsColor: ink3) }
    public var ghostC: Color { Color(nsColor: ghost) }
    public var ghostSuggestionC: Color { Color(nsColor: ghostSuggestion) }
    public var blueC: Color { Color(nsColor: blue) }
    public var sepC: Color { Color(nsColor: sep) }
    public var sepStrongC: Color { Color(nsColor: sepStrong) }
    public var hoverC: Color { Color(nsColor: hover) }
    public var activeBgC: Color { Color(nsColor: activeBg) }
    public var chipC: Color { Color(nsColor: chip) }
    public var chipBorderC: Color { Color(nsColor: chipBorder) }
    public var pillC: Color { Color(nsColor: pill) }
    public var pillBorderC: Color { Color(nsColor: pillBorder) }
    public var kbdC: Color { Color(nsColor: kbd) }
    public var glassWinC: Color { Color(nsColor: glassWin) }
    public var toolbarC: Color { Color(nsColor: toolbar) }
    public var sidebarTintC: Color { Color(nsColor: sidebarTint) }
    public var statusbarC: Color { Color(nsColor: statusbar) }
    public var novelC: Color { Color(nsColor: novel) }
    public var novelBgC: Color { Color(nsColor: novelBg) }
    public var dangerC: Color { Color(nsColor: danger) }
    public var dangerBgC: Color { Color(nsColor: dangerBg) }
    public var warningC: Color { Color(nsColor: warning) }
    public var knobC: Color { Color(nsColor: knob) }


    /// 토큰 전체 동등성 — `.equatable()`·조기 종료 등 diffing 최적화의 전제 (#54).
    public static func == (lhs: PurloryTheme, rhs: PurloryTheme) -> Bool {
        lhs.isDark == rhs.isDark
            && lhs.ink == rhs.ink && lhs.ink2 == rhs.ink2 && lhs.ink3 == rhs.ink3
            && lhs.caret == rhs.caret && lhs.mutedInk == rhs.mutedInk
            && lhs.ghost == rhs.ghost && lhs.ghostSuggestion == rhs.ghostSuggestion
            && lhs.blue == rhs.blue
            && lhs.sep == rhs.sep && lhs.sepStrong == rhs.sepStrong
            && lhs.borderHairline == rhs.borderHairline
            && lhs.hover == rhs.hover && lhs.activeBg == rhs.activeBg
            && lhs.chip == rhs.chip && lhs.chipBorder == rhs.chipBorder
            && lhs.pill == rhs.pill && lhs.pillBorder == rhs.pillBorder
            && lhs.kbd == rhs.kbd && lhs.codeBg == rhs.codeBg
            && lhs.glassWin == rhs.glassWin && lhs.toolbar == rhs.toolbar
            && lhs.sidebarTint == rhs.sidebarTint && lhs.statusbar == rhs.statusbar
            && lhs.inactiveEditorSurface == rhs.inactiveEditorSurface
            && lhs.activeToolSurface == rhs.activeToolSurface
            && lhs.inactiveToolSurface == rhs.inactiveToolSurface
            && lhs.activeLine == rhs.activeLine && lhs.activeLineOutline == rhs.activeLineOutline
            && lhs.selection == rhs.selection
            && lhs.selectionBorder == rhs.selectionBorder
            && lhs.novel == rhs.novel && lhs.novelBg == rhs.novelBg
            && lhs.danger == rhs.danger && lhs.dangerBg == rhs.dangerBg
            && lhs.warning == rhs.warning && lhs.knob == rhs.knob
    }
}

extension NSColor {
    /// 강조 배경(캡슐·배지) 위에서 WCAG AA(4.5:1)를 만족하는 전경색 —
    /// 검정·흰색 중 대비가 큰 쪽을 고른다. 밝은 라임 위 흰 글자(≈1.5:1) 문제의
    /// 일반해다 (이슈 #57).
    func accessibleForeground() -> NSColor {
        func luminance(_ c: NSColor) -> CGFloat {
            guard let s = c.usingColorSpace(.sRGB) else { return 0 }
            @inline(__always) func linear(_ v: CGFloat) -> CGFloat {
                v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(s.redComponent)
                + 0.7152 * linear(s.greenComponent)
                + 0.0722 * linear(s.blueComponent)
        }
        let l = luminance(self)
        // 검정 대비 (l+0.05)/0.05 ≥ 흰색 대비 1.05/(l+0.05) ⇔ l ≤ 0.179
        return l > 0.179 ? .black : .white
    }

    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }

    /// 저장용 24비트 hex — 컬러 피커에서 고른 색을 UserDefaults로 접는다.
    var hexValue: UInt32 {
        guard let srgb = usingColorSpace(.sRGB) else { return 0 }
        let r = UInt32((srgb.redComponent * 255).rounded())
        let g = UInt32((srgb.greenComponent * 255).rounded())
        let b = UInt32((srgb.blueComponent * 255).rounded())
        return (r << 16) | (g << 8) | b
    }

    /// sRGB 상대 명도 (WCAG) — 대비 계산의 재료.
    var relativeLuminance: CGFloat {
        guard let srgb = usingColorSpace(.sRGB) else { return 0 }
        func linear(_ c: CGFloat) -> CGFloat {
            c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(srgb.redComponent)
            + 0.7152 * linear(srgb.greenComponent)
            + 0.0722 * linear(srgb.blueComponent)
    }

    /// WCAG 대비비 (1~21).
    func contrastRatio(against other: NSColor) -> CGFloat {
        let a = relativeLuminance
        let b = other.relativeLuminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// **색상(hue)은 지키고 밝기만 옮겨** 배경 대비 목표를 맞춘 색.
    ///
    /// 왜 필요한가: 사용자 팔레트는 대비를 보장하지 않는다 — 기본 라이트
    /// 팔레트는 다섯 색이 전부 밝아 흰 배경 위 글자로 쓰면 안 보이고, 다크
    /// 팔레트는 전부 어두워 어두운 배경 위에서 사라진다. 팔레트의 색감은
    /// 유지하면서 읽히게 만드는 유일한 방법이 명도 조정이다.
    func adjustedForContrast(
        against background: NSColor, target: CGFloat = 4.5, darken: Bool
    ) -> NSColor {
        guard let hsb = usingColorSpace(.sRGB) else { return self }
        var brightness = hsb.brightnessComponent
        var result = self
        // 0.02씩 옮기며 목표 대비를 처음 넘는 지점에서 멈춘다 (최대 50회).
        for _ in 0..<50 {
            if result.contrastRatio(against: background) >= target { return result }
            brightness += darken ? -0.02 : 0.02
            if brightness < 0 || brightness > 1 { break }
            result = NSColor(
                hue: hsb.hueComponent,
                saturation: hsb.saturationComponent,
                brightness: brightness,
                alpha: hsb.alphaComponent)
        }
        return result
    }
}

// MARK: - 사용자 색상 팔레트

/// 사용자 색상 팔레트 — 밝기 순 5단계 (라이트/다크 각각 한 벌).
///
    /// **배경·표면에만 쓴다.** 글자색(ink 계열)은 팔레트가 바뀌어도 그대로다 —
/// 가독성을 팔레트에 맡기면 읽을 수 없는 조합이 너무 쉽게 나온다. 액센트
/// (아이콘·강조 글자)만 팔레트에서 **색상은 물려받되 명도는 대비에 맞춰**
/// 파생한다 (`NSColor.adjustedForContrast`).
///
/// 슬롯 의미: 0 = 가장 넓은 면(창 유리·툴바), 4 = 가장 좁은 면(선택·활성 행).
public struct PurloryPalette: Equatable, Sendable, Codable {
    public var hexes: [UInt32]

    public static let slotCount = 5

    /// 슬롯 이름 — 설정 UI의 라벨.
    public static let slotLabels = ["창·툴바", "사이드바", "칩·배지", "액센트", "선택·강조"]

    public init(hexes: [UInt32]) {
        // 길이가 어긋난 저장값(구 버전·손상)에서도 UI가 무너지지 않게 보정한다.
        var fixed = Array(hexes.prefix(Self.slotCount))
        while fixed.count < Self.slotCount {
            fixed.append(PurloryPalette.lightDefault.hexes[fixed.count])
        }
        self.hexes = fixed
    }

    public static let lightDefault = PurloryPalette(
        hexes: [0xFFEC87, 0xE8E164, 0xE9FF7A, 0xB2EB7F, 0x9FFF92])

    public static let darkDefault = PurloryPalette(
        hexes: [0x618C03, 0x4F7302, 0x465902, 0x252601, 0x402929])

    public static func `default`(dark: Bool) -> PurloryPalette {
        dark ? .darkDefault : .lightDefault
    }

    public func color(_ slot: Int, alpha: CGFloat = 1) -> NSColor {
        NSColor(hex: hexes[min(max(slot, 0), Self.slotCount - 1)], alpha: alpha)
    }
}

extension PurloryTheme {
    /// 팔레트를 입힌 테마 — 배경·표면 슬롯만 갈아 끼운다.
    ///
    /// 알파는 기존 값의 구조를 따른다(넓은 면은 옅게, 좁은 면은 진하게) —
    /// 유리 배경 위에 얹히는 반투명 레이어라는 성질을 잃으면 창 전체가
    /// 납작해진다. 색만 바뀌고 레이어 관계는 그대로다.
    public func tinted(with palette: PurloryPalette, dark: Bool) -> PurloryTheme {
        // 액센트는 팔레트의 색상을 물려받되 대비를 맞춰 파생한다 — 라이트는
        // 어둡게(흰 바탕), 다크는 밝게(검은 바탕). 글자·아이콘에 쓰이므로
        // 팔레트 원색을 그대로 쓰면 읽히지 않는다.
        let accentBase = palette.color(3)
        let accent = accentBase.adjustedForContrast(
            against: dark ? NSColor(hex: 0x141416) : .white,
            target: 4.5, darken: !dark)
        let surface = palette.color(dark ? 3 : 0)
        let foreground = surface.accessibleForeground()
        var lineTint = palette.color(4, alpha: 0.18)
        var lineOutline: NSColor?
        func coveredContrast(_ color: NSColor) -> CGFloat {
            Self.covered(color, by: lineTint).contrastRatio(against: Self.covered(surface, by: lineTint))
        }
        // The caret band overlays text as well as its background. Account for
        // both composites; use an outline if even black/white cannot stay readable.
        if coveredContrast(foreground) < 4.65 {
            lineTint = (foreground == .black ? NSColor.white : .black)
                .withAlphaComponent(0.055)
            if coveredContrast(foreground) < 4.65 {
                lineTint = .clear
                lineOutline = foreground.withAlphaComponent(0.25)
            }
        }
        let suggestion = readableSuggestion(on: surface, coveredBy: lineTint, toward: foreground)
        let secondarySurface = palette.color(dark ? 2 : 1)
        let isDarkSurface = (surface.usingColorSpace(.sRGB)?.redComponent ?? (dark ? 0 : 1)) < 0.5

        return PurloryTheme(
            isDark: dark,
            // 글자 계열 — 그대로.
            ink: ink, ink2: ink2, ink3: ink3,
            caret: ink,
            mutedInk: NSColor(hex: isDarkSurface ? 0x6E6B64 : 0x8C877E),
            ghost: ghost,
            ghostSuggestion: suggestion, blue: accent,
            sep: sep, sepStrong: sepStrong, borderHairline: sepStrong, hover: hover,
            activeBg: palette.color(4, alpha: dark ? 0.30 : 0.35),
            chip: palette.color(2, alpha: dark ? 0.45 : 0.28),
            chipBorder: chipBorder,
            pill: palette.color(dark ? 4 : 0, alpha: dark ? 0.60 : 0.70),
            pillBorder: pillBorder,
            kbd: kbd, codeBg: codeBg,
            glassWin: palette.color(dark ? 3 : 0, alpha: dark ? 0.70 : 0.55),
            toolbar: palette.color(dark ? 3 : 0, alpha: dark ? 0.45 : 0.35),
            sidebarTint: palette.color(dark ? 2 : 1, alpha: dark ? 0.35 : 0.22),
            statusbar: palette.color(dark ? 3 : 0, alpha: dark ? 0.40 : 0.30),
            inactiveEditorSurface: surface.blended(withFraction: 0.45, of: secondarySurface) ?? secondarySurface,
            activeToolSurface: surface.blended(withFraction: 0.25, of: secondarySurface) ?? surface,
            inactiveToolSurface: secondarySurface,
            activeLine: lineTint,
            activeLineOutline: lineOutline,
            selection: palette.color(4, alpha: dark ? 0.30 : 0.35),
            selectionBorder: accent.withAlphaComponent(0.45),
            novel: accent,
            novelBg: palette.color(3, alpha: dark ? 0.28 : 0.30),
            // 상태색(위험·주의)과 노브는 의미가 고정 — 팔레트에 물리지 않는다.
            danger: danger, dangerBg: dangerBg, warning: warning, knob: knob
        )
    }

    /// Resolve once with the theme, never in the prediction or drawing hot path.
    private func readableSuggestion(on surface: NSColor, coveredBy tint: NSColor,
        toward foreground: NSColor) -> NSColor {
        let highlighted = Self.covered(surface, by: tint)
        for step in 0...50 {
            let candidate = ghostSuggestion.blended(withFraction: CGFloat(step) / 50,
                of: foreground) ?? foreground
            if candidate.contrastRatio(against: surface) >= 4.65,
                Self.covered(candidate, by: tint).contrastRatio(against: highlighted) >= 4.65 {
                return candidate
            }
        }
        return foreground
    }

    package static func composited(_ foreground: NSColor, over background: NSColor) -> NSColor {
        covered(background, by: foreground)
    }

    private static func covered(_ color: NSColor, by tint: NSColor) -> NSColor {
        guard let base = color.usingColorSpace(.sRGB),
            let overlay = tint.usingColorSpace(.sRGB) else { return color }
        let alpha = overlay.alphaComponent
        // Match the caret layer's source-over composition, rather than NSColor's
        // color-space-dependent blending utility.
        return NSColor(srgbRed: base.redComponent * (1 - alpha) + overlay.redComponent * alpha,
            green: base.greenComponent * (1 - alpha) + overlay.greenComponent * alpha,
            blue: base.blueComponent * (1 - alpha) + overlay.blueComponent * alpha,
            alpha: 1)
    }
}

/// 팔레트 보존 — UserDefaults에 hex 문자열로. 색은 파생 캐시가 아니라 사용자
/// 선택이므로 지식 사이드카(재구축 대상)가 아니라 설정에 산다.
@MainActor
public final class PaletteSettings: ObservableObject {
    public static let shared = PaletteSettings()

    private let defaults: UserDefaults

    /// 커스터마이징 사용 여부 — **기본은 꺼짐**이다.
    ///
    /// Disabled customization uses the default release theme. Saved custom colors
    /// remain available for the writer to enable explicitly.
    @Published public var enabled: Bool {
        didSet {
            defaults.set(enabled, forKey: Keys.enabled)
            evaluateContrast()
        }
    }

    @Published public var preset: PurloryThemePreset {
        didSet {
            defaults.set(preset.rawValue, forKey: Keys.preset)
            evaluateContrast()
        }
    }

    @Published public var light: PurloryPalette {
        didSet {
            save(light, key: Keys.light)
            evaluateContrast()
        }
    }
    @Published public var dark: PurloryPalette {
        didSet {
            save(dark, key: Keys.dark)
            evaluateContrast()
        }
    }

    /// 저대비 경고 (#29) — 저장된 팔레트의 표면색 위에서 본문 잉크가 WCAG AA
    /// (4.5:1)를 못 만들면 Settings에 문장으로 알린다. 자동 보정은 하지 않는다 —
    /// 사용자가 고른 색을 몰래 바꾸는 것보다, 사실을 말고 고칠지 묻는 게
    /// "기억은 사용자의 것"(CLAUDE.md §1-5)과 같은 태도다. nil이면 문제 없음.
    @Published public private(set) var contrastWarning: String?

    /// 표면 후보(슬롯 0·2 = pill/glass 계열) 대비 최악값 검사.
    private func evaluateContrast() {
        guard enabled else {
            contrastWarning = nil
            return
        }
        func worstContrast(_ palette: PurloryPalette, ink: UInt32) -> Double {
            let surfaces = [palette.color(0), palette.color(2)]
                .compactMap { $0.usingColorSpace(.sRGB) }
            let inkLum = Self.relativeLuminance(ink)
            return surfaces.map { surface in
                // α 합성 근사 — 유리 위 흰/검 섞임을 절반 가정.
                let comps = surface.cgColor.alpha > 0.9
                    ? (surface.redComponent, surface.greenComponent, surface.blueComponent)
                    : (
                        surface.redComponent * 0.5 + 0.25,
                        surface.greenComponent * 0.5 + 0.25,
                        surface.blueComponent * 0.5 + 0.25
                    )
                func lin(_ v: CGFloat) -> Double {
                    let c = Double(v)
                    return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
                }
                let l = 0.2126 * lin(comps.0) + 0.7152 * lin(comps.1) + 0.0722 * lin(comps.2)
                return (max(l, inkLum) + 0.05) / (min(l, inkLum) + 0.05)
            }.min() ?? 10
        }
        let lightWorst = worstContrast(light, ink: 0x191816)
        let darkWorst = worstContrast(dark, ink: 0xF2EFE9)
        if lightWorst < 4.5 || darkWorst < 4.5 {
            contrastWarning = String(
                format: "이 팔레트는 본문 글자와 배경 대비가 %.1f:1이에요 — 작은 글자가 읽기 어려울 수 있어요 (권장 4.5:1 이상).",
                min(lightWorst, darkWorst))
        } else {
            contrastWarning = nil
        }
    }

    private static func relativeLuminance(_ hex: UInt32) -> Double {
        func channel(_ v: UInt32) -> Double {
            let c = Double(v) / 255
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel((hex >> 16) & 0xFF)
            + 0.7152 * channel((hex >> 8) & 0xFF)
            + 0.0722 * channel(hex & 0xFF)
    }

    private enum Keys {
        static let enabled = "purlory.palette.enabled"
        static let preset = "purlory.theme.preset"
        static let light = "purlory.palette.light"
        static let dark = "purlory.palette.dark"
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        enabled = defaults.bool(forKey: Keys.enabled)
        preset = PurloryThemePreset.resolve(persistedRawValue: defaults.string(forKey: Keys.preset))
        light = Self.load(Keys.light, from: defaults) ?? .lightDefault
        dark = Self.load(Keys.dark, from: defaults) ?? .darkDefault
        evaluateContrast()
    }

    /// Selects a curated preset and cleanly exits legacy custom palette mode.
    public func selectPreset(_ next: PurloryThemePreset) {
        if preset != next { preset = next }
        if enabled { enabled = false }
    }

    public func palette(for scheme: ColorScheme) -> PurloryPalette {
        scheme == .dark ? dark : light
    }

    /// Derived theme cache avoids rebuilding tinted colors on every SwiftUI body evaluation.
    private var themeCache: (
        lightPalette: PurloryPalette, darkPalette: PurloryPalette,
        enabled: Bool, preset: PurloryThemePreset,
        light: PurloryTheme, dark: PurloryTheme
    )?

    /// 화면이 쓸 테마 — 꺼져 있으면 기본 테마 그대로, 켜져 있으면 팔레트를 입힌다.
    public func theme(for scheme: ColorScheme) -> PurloryTheme {
        if let cache = themeCache,
            cache.lightPalette == light, cache.darkPalette == dark,
            cache.enabled == enabled, cache.preset == preset
        {
            return scheme == .dark ? cache.dark : cache.light
        }
        let lightTheme = enabled
            ? PurloryTheme.of(.light, palette: light)
            : PurloryTheme.of(.light, preset: preset)
        let darkTheme = enabled
            ? PurloryTheme.of(.dark, palette: dark)
            : PurloryTheme.of(.dark, preset: preset)
        themeCache = (light, dark, enabled, preset, lightTheme, darkTheme)
        return scheme == .dark ? darkTheme : lightTheme
    }

    /// 기본값으로 되돌리기 — 색을 잘못 골라 UI가 안 보이게 됐을 때의 탈출구.
    public func reset(dark isDark: Bool) {
        if isDark { dark = .darkDefault } else { light = .lightDefault }
    }

    private static func load(_ key: String, from defaults: UserDefaults) -> PurloryPalette? {
        guard let raw = defaults.array(forKey: key) as? [String] else {
            return nil
        }
        let hexes: [UInt32] = raw.compactMap { entry in
            var cleaned = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleaned.hasPrefix("#") {
                cleaned.removeFirst()
            } else if cleaned.lowercased().hasPrefix("0x") {
                cleaned.removeFirst(2)
            }
            guard cleaned.count == 6 else { return nil }
            return UInt32(cleaned, radix: 16)
        }
        guard !hexes.isEmpty else { return nil }
        return PurloryPalette(hexes: hexes)
    }

    private func save(_ palette: PurloryPalette, key: String) {
        defaults.set(
            palette.hexes.map { String(format: "%06X", $0) }, forKey: key)
    }
}

/// 모서리 반경 토큰 (#32) — 값은 기존 목업의 스케일을 그대로 이름에 붙인 것.
/// 새 UI는 이 토큰만 쓴다: "얼마나 둥글게"가 컴포넌트별 제멋대로 다르지 않게.
public enum PurloryRadius {
    /// 헤어라인 요소(작은 배지·삽입선 캡).
    public static let xs: CGFloat = 4
    /// 작은 칩·툴팁.
    public static let sm: CGFloat = 7
    /// 행·카드 기본 (8–10을 흡수).
    public static let md: CGFloat = 9
    /// 패널·시트 (11–12를 흡수).
    public static let lg: CGFloat = 13
}

/// 간격 단위 토큰 (#32) — 4pt 그리드 기준. 패딩 숫자의 의미를 통일한다.
public enum PurlorySpacing {
    public static let xs: CGFloat = 3
    public static let sm: CGFloat = 6
    public static let md: CGFloat = 10
    public static let lg: CGFloat = 14
    public static let xl: CGFloat = 20
}

/// 고도(그림자) 토큰 (#32) — 유리 크롬의 미세한 층감. 색이 아니라 오프셋·블러 조합.
public enum PurloryElevation {
    /// 노브 같은 떠 있는 소형 요소.
    public static let raised = ShadowSpec(radius: 1.5, y: 1, opacity: 0.30)
    /// 토글 트랙 같은 얇은 면.
    public static let flat = ShadowSpec(radius: 1, y: 1, opacity: 0.14)
    /// Floating tool / Ask Purlory 같은 독립 창 레벨의 표면.
    public static let floating = ShadowSpec(radius: 18, y: 8, opacity: 0.18)

    public struct ShadowSpec: Sendable {
        public let radius: CGFloat
        public let y: CGFloat
        public let opacity: Double
    }
}

private struct PurloryFontModifier: ViewModifier {
    @ScaledMetric private var scaledSize: CGFloat
    let weight: Font.Weight
    let enabled: Bool

    init(size: CGFloat, weight: Font.Weight, enabled: Bool) {
        _scaledSize = ScaledMetric(wrappedValue: size, relativeTo: PurloryFonts.nearestTextStyle(for: size))
        self.weight = weight
        self.enabled = enabled
    }

    func body(content: Content) -> some View {
        content.font(enabled ? PurloryFonts.serifUI(scaledSize, weight) : PurloryFonts.uiFont(scaledSize, weight))
    }
}

extension View {
    /// Scale the audited body font relative to the nearest semantic text style.
    func purlorySerifFont(_ size: CGFloat, _ weight: Font.Weight = .regular, enabled: Bool = true) -> some View {
        modifier(PurloryFontModifier(size: size, weight: weight, enabled: enabled))
    }

    /// Scale the audited UI font relative to the nearest semantic text style.
    func purloryUIFont(_ size: CGFloat, _ weight: Font.Weight = .regular) -> some View {
        modifier(PurloryFontModifier(size: size, weight: weight, enabled: false))
    }
}

extension Color {
    /// SwiftUI 래퍼 — NSColor.accessibleForeground() 참조 (#57).
    var accessibleForegroundC: Color {
        Color(nsColor: NSColor(self).accessibleForeground())
    }
}
