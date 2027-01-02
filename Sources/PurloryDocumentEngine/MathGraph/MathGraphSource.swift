import Foundation

/// The caller owns the block boundary. Only multiline editor storage includes
/// the delimiters. All offsets refer to that exact source, even for attached lines.
package struct MathGraphSource: Equatable {
    package enum DelimiterForm {
        case consumed, multiline
    }

    package enum DirectiveStatus: Equatable {
        case absent
        case supported(MathPlotSettings)
        case unsupportedVersion(Int)
        case invalid(String)

        package var diagnostic: String? {
            switch self {
            case .absent, .supported: nil
            case .unsupportedVersion(let version): "지원하지 않는 그래프 설정 버전입니다 (v=\(version))"
            case .invalid(let reason): reason
            }
        }
    }

    package let rawSource: String
    package let delimiterForm: DelimiterForm
    package let isCompleteDisplay: Bool
    package let interiorSource: String
    package let equationSource: String
    package let directiveRange: NSRange?
    package let status: DirectiveStatus

    package static func extract(
        rawSource: String, isCompleteDisplay: Bool, delimiterForm: DelimiterForm = .consumed
    ) -> Self {
        let interior = delimiterForm == .consumed ? rawSource[...] : body(rawSource, closed: isCompleteDisplay)
        let source = String(interior)
        func projection(_ equation: String, _ range: NSRange?, _ status: DirectiveStatus) -> Self {
            Self(rawSource: rawSource, delimiterForm: delimiterForm, isCompleteDisplay: isCompleteDisplay,
                 interiorSource: source, equationSource: equation, directiveRange: range, status: status)
        }
        guard isCompleteDisplay else { return projection(source, nil, .absent) }
        let prefix = "% plot:"
        var remaining = interior
        var header: Substring?
        var duplicate = false
        var equation = ""
        var keepFrom = interior.startIndex
        while !remaining.isEmpty {
            let end = remaining.firstIndex(where: \.isNewline) ?? remaining.endIndex
            let line = remaining[..<end]
            remaining = remaining[end...].dropFirst()
            let trimmed = line.drop(while: \.isWhitespace)
            if trimmed.isEmpty { continue }
            guard trimmed.hasPrefix(prefix) else {
                if header == nil { break }
                continue
            }
            if header == nil { header = line } else { duplicate = true }
            equation += interior[keepFrom ..< line.startIndex]
            keepFrom = remaining.startIndex
        }
        guard let header else { return projection(source, nil, .absent) }
        equation += interior[keepFrom...]
        let range = NSRange(header.startIndex ..< header.endIndex, in: rawSource)
        let status: DirectiveStatus = if duplicate {
            .invalid("중복된 % plot 헤더가 있습니다")
        } else if header.utf8.count > 1024 {
            .invalid("그래프 설정은 1024바이트 이내로 입력하세요")
        } else {
            MathPlotSettings.parse(header.drop(while: \.isWhitespace).dropFirst(prefix.count))
        }
        return projection(equation, range, status)
    }

    /// Native editor storage retains the fences and the plot directive. Only
    /// the editable interior needs glyphs. Never search for the equation text
    /// itself, which can also occur in a header or repeat on adjacent lines.
    package var equationRange: NSRange? {
        guard isCompleteDisplay, delimiterForm == .multiline else { return nil }
        let interior = Self.body(rawSource, closed: true)
        let bounds = NSRange(interior.startIndex ..< interior.endIndex, in: rawSource)
        guard bounds.location > 0, bounds.upperBound < rawSource.utf16.count else { return nil }
        guard let directiveRange else { return bounds }
        guard let header = Range(directiveRange, in: rawSource), header.upperBound < interior.endIndex,
              rawSource[header.upperBound].isNewline else { return bounds }
        let start = rawSource.index(after: header.upperBound)
        return NSRange(start ..< interior.endIndex, in: rawSource)
    }

    /// Match the Markdown codec's handling of delimiter-only lines. Do not
    /// trim any authored interior line or derive offsets from a preview.
    private static func body(_ raw: String, closed: Bool) -> Substring {
        var body = raw.drop(while: { $0.isWhitespace && !$0.isNewline })
        guard body.hasPrefix("$$") else { return raw[...] }
        body = body.dropFirst(2)
        if let newline = body.firstIndex(where: \.isNewline), body[..<newline].allSatisfy(\.isWhitespace) {
            body = body[newline...].dropFirst()
        }
        guard closed, let last = body.lastIndex(where: { !$0.isWhitespace }), body[...last].hasSuffix("$$")
        else { return body }
        body = body[...last].dropLast(2)
        if let newline = body.lastIndex(where: \.isNewline), body[newline...].allSatisfy(\.isWhitespace) {
            body = body[..<newline]
        }
        return body
    }
}
