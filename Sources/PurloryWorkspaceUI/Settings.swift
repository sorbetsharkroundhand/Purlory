import Foundation
import PurloryFoundation
import PurloryInference
import PurloryIntelligence
import SwiftUI

/// 값은 `UserDefaults`에 보존된다. UI(SettingsView)는 이 객체에 바인딩하고,
/// 추론 쪽에는 `parameters` 스냅샷만 넘긴다.
@MainActor
public final class CompletionSettings: ObservableObject { // 입력이 멈춘 뒤 제안을 트리거하기까지 대기(ms) — PLAN §5 "수백 ms".
    public static let defaultDebounceMilliseconds = 350
    /// 커서 앞에서 프롬프트로 쓰는 최대 문자 수 (저널 = Fast 모드, PLAN §10).
    public static let defaultContextCharacters = 1200
    /// 소설의 컨텍스트 창 상한 (Smart/Story, PLAN §10) — KV 재사용(PLAN §12)이
    /// 있어야 부담 없는 크기라 M5에서 함께 도입한다.
    public nonisolated static let defaultNovelContextCharacters = 4000
    /// 본문 줄 간격 배율 기본값 — 글자 크기에 비례한 줄 간격(17pt 기준 10.5pt).
    public static let defaultLineHeightMultiple: Double = 1.62
    public static let minLineHeightMultiple: Double = 1.25
    public static let maxLineHeightMultiple: Double = 2.10
    public static let lineHeightMultipleStep: Double = 0.05
    /// 본문 기본 글자 크기 및 기본 배율 기준 줄 간격(pt).
    public static var defaultLineSpacing: Double {
        resolvedLineSpacing(fontSize: defaultFontSize, multiple: defaultLineHeightMultiple)
    }

    /// 글자 크기와 줄 간격 배율로 TextKit `lineSpacing`(pt)을 계산한다 (0.5pt 단위).
    public static func resolvedLineSpacing(fontSize: Double, multiple: Double) -> Double {
        let clampedFont = min(maxFontSize, max(minFontSize, fontSize.isFinite ? fontSize : defaultFontSize))
        let clampedMultiple = normalizeLineHeightMultiple(multiple)
        let raw = max(0, clampedFont * (clampedMultiple - 1.0))
        return (raw * 2.0).rounded() / 2.0
    }

    /// 본문 기본 글자 크기(pt) 기본값 — 디자인 기준. 모든 블록이 이 값에 비례한다.
    public static let defaultFontSize = 17.0
    /// 글자 크기 허용 범위 — ⌘+/⌘−·Settings 공용.
    public static let minFontSize = 14.0
    public static let maxFontSize = 30.0

    public static let shared = CompletionSettings()

    private enum Keys {
        static let enabled = "completion.enabled"
        static let migratedProjects = "purlory.projectSuggestions.v1.migrated"
        static func suggestions(_ id: UUID) -> String {
            "purlory.projectSuggestions.v1.\(id.uuidString)"
        }

        static let authorization = "completion.authorization"
        static let modelID = "completion.modelID"
        static let promptStyle = "completion.promptStyle"
        static let ghostContextMode = "completion.ghostContextMode"
        static let debounceMilliseconds = "completion.debounceMilliseconds"
        static let maxTokens = "completion.maxTokens"
        static let temperature = "completion.temperature"
        static let topP = "completion.topP"
        static let contextCharacters = "completion.contextCharacters"
        static let novelContextCharacters = "completion.novelContextCharacters"
        static let kvCache = "completion.kvCache"
        static let lineSpacing = "editor.lineSpacing"
        static let lineHeightMultiple = "editor.lineHeightMultiple"
        static let fontSize = "editor.fontSize"
        static let showsWritingDiagnosticsInEditor = PurloryUserDefaultsKeys.showsWritingDiagnosticsInEditor
        /// 저자 이름은 예측 동작이 아니라 **작품 메타데이터**라 `completion.*`이
        /// 아닌 앱 전역 이름공간(`purlory.*`)에 둔다 — 예측 파라미터 스냅샷
        /// (`CompletionParameters`)에도 들어가지 않는다.
        static let authorName = "purlory.authorName"
        /// Legacy first-model confirmation marker, read once when migrating authorization.
        static let initialModelConfirmed = "purlory.initialModelConfirmed"
    }

    private let defaults: UserDefaults
    private(set) var suggestionProject: WritingProjectID?
    private var projectScoped = false

    /// 자동완성 마스터 스위치 — 끄면 제안 트리거·모델 로드를 모두 멈춘다.
    @Published public var autocompleteEnabled: Bool {
        didSet {
            if !projectScoped { defaults.set(autocompleteEnabled, forKey: Keys.enabled) }
        }
    }

    @Published public private(set) var authorization: CompletionAuthorization {
        didSet { defaults.set(authorization.rawValue, forKey: Keys.authorization) }
    }

    @Published public var modelID: String {
        didSet { defaults.set(modelID, forKey: Keys.modelID) }
    }

    @Published public var promptStyle: PromptStyle {
        didSet { defaults.set(promptStyle.rawValue, forKey: Keys.promptStyle) }
    }

    @Published public var debounceMilliseconds: Int {
        didSet { defaults.set(debounceMilliseconds, forKey: Keys.debounceMilliseconds) }
    }

    @Published public var maxTokens: Int {
        didSet { defaults.set(maxTokens, forKey: Keys.maxTokens) }
    }

    @Published public var temperature: Double {
        didSet { defaults.set(temperature, forKey: Keys.temperature) }
    }

    @Published public var topP: Double {
        didSet { defaults.set(topP, forKey: Keys.topP) }
    }

    @Published public var contextCharacters: Int {
        didSet { defaults.set(contextCharacters, forKey: Keys.contextCharacters) }
    }

    /// 소설 종류 문서의 컨텍스트 창 상한 (PLAN §10).
    @Published public var novelContextCharacters: Int {
        didSet { defaults.set(novelContextCharacters, forKey: Keys.novelContextCharacters) }
    }

    @Published public var ghostContextMode: GhostContextMode {
        didSet { defaults.set(ghostContextMode.rawValue, forKey: Keys.ghostContextMode) }
    }

    /// KV 프리필 재사용 (PLAN §12) — 이상 동작 시 사용자가 끌 수 있는 킬 스위치.
    @Published public var kvCacheEnabled: Bool {
        didSet { defaults.set(kvCacheEnabled, forKey: Keys.kvCache) }
    }

    /// 본문 줄 간격 배율(예: 1.62×) — 글자 크기에 비례해 실제 줄 간격(pt)을 계산한다.
    @Published public var lineHeightMultiple: Double {
        didSet {
            let normalized = Self.normalizeLineHeightMultiple(lineHeightMultiple)
            if normalized != lineHeightMultiple { lineHeightMultiple = normalized
                return
            }
            defaults.set(lineHeightMultiple, forKey: Keys.lineHeightMultiple)
        }
    }

    /// 현재 글자 크기와 줄 간격 배율에서 파생된 실제 TextKit `lineSpacing`(pt).
    public var effectiveLineSpacing: Double {
        Self.resolvedLineSpacing(fontSize: editorFontSize, multiple: lineHeightMultiple)
    }

    public static func stepLineHeightMultiple(_ current: Double, delta: Double) -> Double {
        normalizeLineHeightMultiple(current + delta)
    }

    public func adjustLineHeightMultiple(by delta: Double) {
        let next = Self.stepLineHeightMultiple(lineHeightMultiple, delta: delta)
        guard next != lineHeightMultiple else { return }
        lineHeightMultiple = next
    }

    public func resetLineHeightMultiple() {
        guard !isDefaultLineHeightMultiple else { return }
        lineHeightMultiple = Self.defaultLineHeightMultiple
    }

    public var isDefaultLineHeightMultiple: Bool {
        abs(lineHeightMultiple - Self.defaultLineHeightMultiple) < 0.0001
    }

    private static func finiteNumericDouble(from raw: Any) -> Double? {
        if CFGetTypeID(raw as CFTypeRef) == CFBooleanGetTypeID() { return nil }
        guard let number = raw as? NSNumber else { return nil }
        let value = number.doubleValue
        return value.isFinite ? value : nil
    }

    private static func normalizeLineHeightMultiple(_ value: Double) -> Double {
        guard value.isFinite else { return defaultLineHeightMultiple }
        let clamped = min(maxLineHeightMultiple, max(minLineHeightMultiple, value))
        return (clamped * 100.0).rounded() / 100.0
    }

    /// 저자 이름(필명) — EPUB 내보내기의 `<dc:creator>`에 실린다. 비워 두면
    /// 저자 정보를 아예 넣지 않는다(빈 저자명보다 없는 편이 낫다).
    @Published public var authorName: String {
        didSet { defaults.set(authorName, forKey: Keys.authorName) }
    }

    /// 본문 기본 글자 크기(pt) — 모든 블록이 이 값에 비례한다(⌘+/⌘−).
    @Published public var editorFontSize: Double {
        didSet {
            let clamped = min(Self.maxFontSize, max(Self.minFontSize, editorFontSize))
            if clamped != editorFontSize { editorFontSize = clamped
                return
            }
            defaults.set(editorFontSize, forKey: Keys.fontSize)
        }
    }

    /// Controls whether writing diagnostic underlines are drawn inside the editor during drafting.
    @Published public var showsWritingDiagnosticsInEditor: Bool {
        didSet { defaults.set(showsWritingDiagnosticsInEditor, forKey: Keys.showsWritingDiagnosticsInEditor) }
    }

    public init(defaults: UserDefaults = .standard, memoryPolicy: ModelMemoryPolicy = .current) {
        self.defaults = defaults
        let base = CompletionParameters()
        let storedAutocomplete = defaults.object(forKey: Keys.enabled) as? Bool
        let storedAuthorization = defaults.string(forKey: Keys.authorization)
            .flatMap(CompletionAuthorization.init(rawValue:))
        let legacyConfirmed = defaults.object(forKey: Keys.initialModelConfirmed) as? Bool
        if let storedAuthorization {
            authorization = storedAuthorization
            autocompleteEnabled = storedAuthorization == .enabled
        } else if legacyConfirmed == true {
            let enabled = storedAutocomplete ?? true
            let authorization: CompletionAuthorization = enabled ? .enabled : .disabled
            self.authorization = authorization
            autocompleteEnabled = enabled
            defaults.set(authorization.rawValue, forKey: Keys.authorization)
        } else {
            authorization = .unconfigured
            autocompleteEnabled = false
            defaults.set(CompletionAuthorization.unconfigured.rawValue, forKey: Keys.authorization)
        }
        // Preserve saved selections even if policy now refuses their use.
        modelID = defaults.string(forKey: Keys.modelID) ?? memoryPolicy.defaultModelID ?? ""
        promptStyle =
            defaults.string(forKey: Keys.promptStyle)
                .flatMap(PromptStyle.init(rawValue:)) ?? base.promptStyle
        ghostContextMode = defaults.string(forKey: Keys.ghostContextMode)
            .flatMap(GhostContextMode.init(rawValue:)) ?? .current
        debounceMilliseconds =
            defaults.object(forKey: Keys.debounceMilliseconds) as? Int
                ?? Self.defaultDebounceMilliseconds
        maxTokens = defaults.object(forKey: Keys.maxTokens) as? Int ?? base.maxTokens
        temperature =
            defaults.object(forKey: Keys.temperature) as? Double ?? base.temperature
        topP = defaults.object(forKey: Keys.topP) as? Double ?? base.topP
        contextCharacters =
            defaults.object(forKey: Keys.contextCharacters) as? Int
                ?? Self.defaultContextCharacters
        novelContextCharacters =
            defaults.object(forKey: Keys.novelContextCharacters) as? Int
                ?? Self.defaultNovelContextCharacters
        kvCacheEnabled =
            defaults.object(forKey: Keys.kvCache) as? Bool ?? base.kvCacheEnabled
        let rawFontSize = defaults.object(forKey: Keys.fontSize) as? Double ?? Self.defaultFontSize
        let loadedFontSize = min(
            Self.maxFontSize,
            max(Self.minFontSize, rawFontSize.isFinite ? rawFontSize : Self.defaultFontSize)
        )
        editorFontSize = loadedFontSize
        // Users who only customized editor.fontSize without editor.lineSpacing deliberately adopt
        // the proportional defaultLineHeightMultiple (1.62x) so large/small fonts keep optical rhythm.
        if let storedRaw = defaults.object(forKey: Keys.lineHeightMultiple) {
            if let storedMultiple = Self.finiteNumericDouble(from: storedRaw) {
                let normalized = Self.normalizeLineHeightMultiple(storedMultiple)
                lineHeightMultiple = normalized
                if normalized != storedMultiple {
                    defaults.set(normalized, forKey: Keys.lineHeightMultiple)
                }
            } else {
                lineHeightMultiple = Self.defaultLineHeightMultiple
                defaults.set(Self.defaultLineHeightMultiple, forKey: Keys.lineHeightMultiple)
            }
        } else if let legacyRaw = defaults.object(forKey: Keys.lineSpacing) {
            if let legacyPt = Self.finiteNumericDouble(from: legacyRaw) {
                let safePt = max(0, legacyPt)
                let migrated = Self.normalizeLineHeightMultiple((loadedFontSize + safePt) / max(1, loadedFontSize))
                lineHeightMultiple = migrated
                defaults.set(migrated, forKey: Keys.lineHeightMultiple)
            } else {
                lineHeightMultiple = Self.defaultLineHeightMultiple
                defaults.set(Self.defaultLineHeightMultiple, forKey: Keys.lineHeightMultiple)
            }
        } else {
            lineHeightMultiple = Self.defaultLineHeightMultiple
        }
        showsWritingDiagnosticsInEditor =
            defaults.object(forKey: Keys.showsWritingDiagnosticsInEditor) as? Bool
                ?? true
        authorName = defaults.string(forKey: Keys.authorName) ?? ""

        // Freeze the pre-upgrade local inventory before bootstrap can add new or imported work.
        // No project payload or installed model grants permission on this device.
        if !defaults.bool(forKey: Keys.migratedProjects) {
            if authorization == .enabled {
                for value in defaults.stringArray(forKey: "purlory.recentProjects") ?? [] {
                    guard let id = UUID(uuidString: value),
                          defaults.object(forKey: Keys.suggestions(id)) == nil else { continue }
                    defaults.set(true, forKey: Keys.suggestions(id))
                }
            }
            defaults.set(true, forKey: Keys.migratedProjects)
        }
    }

    /// Project activation only reads local consent. Transitions never overwrite the writer's choice.
    func selectSuggestionProject(_ project: WritingProjectID?) {
        projectScoped = true
        suggestionProject = project
        let enabled = authorization == .enabled && project.map {
            defaults.bool(forKey: Keys.suggestions($0.rawValue))
        } == true
        if autocompleteEnabled != enabled { autocompleteEnabled = enabled }
    }

    public func setCompletionEnabled(_ enabled: Bool) {
        if projectScoped {
            guard let suggestionProject else { return }
            defaults.set(enabled, forKey: Keys.suggestions(suggestionProject.rawValue))
            if enabled { authorization = .enabled }
        } else {
            authorization = enabled ? .enabled : .disabled
        }
        autocompleteEnabled = enabled
    }

    /// 추론 엔진으로 넘기는 값 스냅샷.
    public var parameters: CompletionParameters {
        CompletionParameters(
            modelID: modelID,
            promptStyle: promptStyle,
            maxTokens: maxTokens,
            temperature: temperature,
            topP: topP,
            kvCacheEnabled: kvCacheEnabled,
            ghostContextMode: ghostContextMode
        )
    }
}
