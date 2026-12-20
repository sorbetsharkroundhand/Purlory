import Foundation

/// Deterministic structured query representation for project search.
public struct ParsedSearchQuery: Equatable, Sendable {
    public struct Term: Equatable, Sendable {
        public let text: String
        public let isPhrase: Bool
        public let isNegated: Bool

        public init(text: String, isPhrase: Bool, isNegated: Bool) {
            self.text = text
            self.isPhrase = isPhrase
            self.isNegated = isNegated
        }
    }

    public struct Filter: Equatable, Sendable {
        public enum Field: String, Equatable, Sendable, CaseIterable {
            case tag
            case scene
            case title
            case kind
        }

        public let field: Field
        public let value: String
        public let isNegated: Bool

        public init(field: Field, value: String, isNegated: Bool) {
            self.field = field
            self.value = value
            self.isNegated = isNegated
        }
    }

    public let raw: String
    public let positiveTerms: [Term]
    public let negatedTerms: [Term]
    public let filters: [Filter]
    public let warnings: [String]
    public let hasStructuredSyntax: Bool

    public var isEmpty: Bool {
        positiveTerms.isEmpty && filters.isEmpty
    }

    public init(
        raw: String,
        positiveTerms: [Term],
        negatedTerms: [Term],
        filters: [Filter],
        warnings: [String],
        hasStructuredSyntax: Bool
    ) {
        self.raw = raw
        self.positiveTerms = positiveTerms
        self.negatedTerms = negatedTerms
        self.filters = filters
        self.warnings = warnings
        self.hasStructuredSyntax = hasStructuredSyntax
    }
}

/// Deterministic parser supporting `"exact phrase"`, `-negation`, and `tag:` / `scene:` / `title:` / `kind:`
/// scoped filters, with safe fallback on malformed/unclosed quotes or invalid operators.
public enum SearchQueryParser {
    private static let fieldAliases: [String: ParsedSearchQuery.Filter.Field] = [
        "tag": .tag,
        "태그": .tag,
        "scene": .scene,
        "장면": .scene,
        "씬": .scene,
        "title": .title,
        "제목": .title,
        "kind": .kind,
        "doc": .kind,
        "종류": .kind
    ]

    public static func parse(_ raw: String) -> ParsedSearchQuery {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ParsedSearchQuery(
                raw: raw,
                positiveTerms: [],
                negatedTerms: [],
                filters: [],
                warnings: [],
                hasStructuredSyntax: false
            )
        }

        var positiveTerms: [ParsedSearchQuery.Term] = []
        var negatedTerms: [ParsedSearchQuery.Term] = []
        var filters: [ParsedSearchQuery.Filter] = []
        var warnings: [String] = []
        var hasStructuredSyntax = false

        var index = trimmed.startIndex
        while index < trimmed.endIndex {
            while index < trimmed.endIndex, trimmed[index].isWhitespace {
                index = trimmed.index(after: index)
            }
            guard index < trimmed.endIndex else { break }

            // Check leading negation `-`
            var isNegated = false
            if trimmed[index] == "-" {
                let afterDash = trimmed.index(after: index)
                if afterDash == trimmed.endIndex || trimmed[afterDash].isWhitespace {
                    warnings.append("단독 '-' 연산자를 건너뛰었어요.")
                    index = afterDash
                    continue
                }
                if trimmed[afterDash] == "-" {
                    // Treat repeated dashes like "--" safely as a warning/skip rather than syntax error.
                    var end = afterDash
                    while end < trimmed.endIndex, !trimmed[end].isWhitespace {
                        end = trimmed.index(after: end)
                    }
                    let literal = String(trimmed[index ..< end])
                    warnings.append("잘못된 제외 연산자 '\(literal)'를 무시했어요.")
                    index = end
                    continue
                }
                isNegated = true
                hasStructuredSyntax = true
                index = afterDash
            }

            // Quoted exact phrase: "..."
            if trimmed[index] == "\"" {
                hasStructuredSyntax = true
                let (phrase, closed, nextIndex) = readQuoted(in: trimmed, from: index)
                index = nextIndex
                if !closed {
                    warnings.append("닫히지 않은 따옴표를 일반 구문으로 처리했어요.")
                }
                let cleaned = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
                if cleaned.isEmpty {
                    warnings.append("빈 따옴표 검색어를 건너뛰었어요.")
                    continue
                }
                let term = ParsedSearchQuery.Term(text: cleaned, isPhrase: true, isNegated: isNegated)
                if isNegated {
                    negatedTerms.append(term)
                } else {
                    positiveTerms.append(term)
                }
                continue
            }

            // Read bare token up to whitespace or colon (for scoped filters)
            let tokenStart = index
            var colonIndex: String.Index?
            while index < trimmed.endIndex, !trimmed[index].isWhitespace {
                if trimmed[index] == ":", colonIndex == nil {
                    colonIndex = index
                    let prefix = String(trimmed[tokenStart ..< index]).lowercased()
                    if fieldAliases[prefix] != nil {
                        index = trimmed.index(after: index)
                        break
                    }
                }
                index = trimmed.index(after: index)
            }

            if let colon = colonIndex {
                let prefix = String(trimmed[tokenStart ..< colon]).lowercased()
                if let field = fieldAliases[prefix] {
                    hasStructuredSyntax = true
                    guard index < trimmed.endIndex, !trimmed[index].isWhitespace else {
                        warnings.append("'\(prefix):' 뒤에 검색할 값을 입력해 주세요.")
                        continue
                    }
                    let value: String
                    if trimmed[index] == "\"" {
                        let (quoted, closed, nextIndex) = readQuoted(in: trimmed, from: index)
                        index = nextIndex
                        if !closed {
                            warnings.append("닫히지 않은 따옴표를 일반 필터 값으로 처리했어요.")
                        }
                        value = quoted.trimmingCharacters(in: .whitespacesAndNewlines)
                    } else {
                        let valueStart = index
                        while index < trimmed.endIndex, !trimmed[index].isWhitespace {
                            index = trimmed.index(after: index)
                        }
                        value = String(trimmed[valueStart ..< index]).trimmingCharacters(in: .whitespacesAndNewlines)
                    }

                    let normalizedValue = field == .tag && value.hasPrefix("#")
                        ? String(value.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
                        : value
                    if normalizedValue.isEmpty {
                        warnings.append("'\(prefix):' 뒤에 검색할 값을 입력해 주세요.")
                        continue
                    }
                    filters.append(ParsedSearchQuery.Filter(field: field, value: normalizedValue, isNegated: isNegated))
                    continue
                }
            }

            let word = String(trimmed[tokenStart ..< index]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !word.isEmpty else { continue }
            let term = ParsedSearchQuery.Term(text: word, isPhrase: false, isNegated: isNegated)
            if isNegated {
                negatedTerms.append(term)
            } else {
                positiveTerms.append(term)
            }
        }

        if positiveTerms.isEmpty, filters.isEmpty, !negatedTerms.isEmpty {
            warnings.append("제외할 단어만 입력했어요. 찾을 단어나 필터를 함께 입력해 주세요.")
        }

        return ParsedSearchQuery(
            raw: raw,
            positiveTerms: positiveTerms,
            negatedTerms: negatedTerms,
            filters: filters,
            warnings: warnings,
            hasStructuredSyntax: hasStructuredSyntax
        )
    }

    private static func readQuoted(in text: String, from openQuote: String.Index) -> (String, Bool, String.Index) {
        var cursor = text.index(after: openQuote)
        var buffer = ""
        while cursor < text.endIndex {
            let ch = text[cursor]
            if ch == "\\" {
                let next = text.index(after: cursor)
                if next < text.endIndex, text[next] == "\"" || text[next] == "\\" {
                    buffer.append(text[next])
                    cursor = text.index(after: next)
                    continue
                }
            }
            if ch == "\"" {
                return (buffer, true, text.index(after: cursor))
            }
            buffer.append(ch)
            cursor = text.index(after: cursor)
        }
        return (buffer, false, text.endIndex)
    }

    /// Safely quotes any user token for SQLite FTS5 `MATCH`, preventing FTS5 syntax errors.
    public static func escapeFTS5Token(_ raw: String) -> String? {
        let stripped = raw.replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty else { return nil }
        let escaped = stripped.replacingOccurrences(of: "\"", with: "\"\"")
        return "\"\(escaped)\""
    }
}
