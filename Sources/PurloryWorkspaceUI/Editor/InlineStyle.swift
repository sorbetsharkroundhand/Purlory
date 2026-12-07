import AppKit
import PurloryDocumentEngine
import PurloryIntelligence

/// 인라인 서식 속성 키 (서식 툴바 · `**…**` 타이핑 변환).
///
/// 폰트·색 같은 실제 표시 속성은 이 키에서 파생돼 `decorateInline`이 조립한다.
/// 저장은 항상 마크다운 마커(`**` `*` `~~` `==` `` ` `` `<font>` `<p align>`)로 되돌린다 —
/// 파일 포맷은 순수 텍스트를 유지하고, 속성은 로드 때 다시 파싱된다.

/// 인라인 마크다운 ↔ purlory 인라인 속성 변환기 (파싱·직렬화 왕복 대칭).
enum InlineMarkdown {

    /// 인라인 서식 키 전체 — 블록 재스타일 시 보존 대상.
    static let inlineKeys: [NSAttributedString.Key] = [
        .purloryBold, .purloryItalic, .purloryCode, .purloryStrikethrough, .purloryHighlight,
        .purloryColor, .purloryFontSize, .purloryAlign,
    ]

    typealias Segment = (text: String, attrs: [NSAttributedString.Key: Any])

    /// Marker priority and nested-font semantics are shared with prose projection.
    @MainActor
    static let typingRules: [(pattern: NSRegularExpression, attrs: [NSAttributedString.Key: Any])] = [
        (MarkdownInlineScanner.boldItalic, [.purloryBold: true, .purloryItalic: true]),
        (MarkdownInlineScanner.bold, [.purloryBold: true]),
        (MarkdownInlineScanner.italic, [.purloryItalic: true]),
        (MarkdownInlineScanner.strikethrough, [.purloryStrikethrough: true]),
        (MarkdownInlineScanner.highlight, [.purloryHighlight: true]),
        (MarkdownInlineScanner.code, [.purloryCode: true]),
    ]

    static func parse(_ text: String) -> [Segment] {
        MarkdownInlineScanner.scan(text).map { span in
            var attrs: [NSAttributedString.Key: Any] = [:]
            if span.style.bold { attrs[.purloryBold] = true }
            if span.style.italic { attrs[.purloryItalic] = true }
            if span.style.code { attrs[.purloryCode] = true }
            if span.style.strikethrough { attrs[.purloryStrikethrough] = true }
            if span.style.highlight { attrs[.purloryHighlight] = true }
            if let color = span.style.color { attrs[.purloryColor] = color }
            if let size = span.style.fontSize { attrs[.purloryFontSize] = size }
            return (span.text, attrs)
        }
    }

    // MARK: 직렬화 (속성 → 마크다운)

    /// 범위의 인라인 속성 런을 마커로 감싸 마크다운 한 줄로 되돌린다.
    /// 동일한 인라인 스타일을 공유하는 인접 런(인라인 수식 원자 포함)은 하나의 마커 쌍으로 묶어
    /// `**$x$**` 및 `**앞 $x$ 뒤**`가 손실·분할 없이 왕복하도록 보존한다.
    typealias SerializedSpan = MarkdownSerializedSpan

    static func inlineStyle(of attrs: [NSAttributedString.Key: Any]) -> MarkdownInlineScanner.Style {
        var value = MarkdownInlineScanner.Style()
        value.code = attrs[.purloryCode] as? Bool == true
        if !value.code {
            value.bold = attrs[.purloryBold] as? Bool == true
            value.italic = attrs[.purloryItalic] as? Bool == true
            value.strikethrough = attrs[.purloryStrikethrough] as? Bool == true
            value.highlight = attrs[.purloryHighlight] as? Bool == true
        }
        value.color = attrs[.purloryColor] as? String
        value.fontSize = attrs[.purloryFontSize] as? Double
        return value
    }

    private static func styleDelimiters(for style: MarkdownInlineScanner.Style) -> (prefix: String, suffix: String) {
        var prefix = ""
        var suffix = ""
        if style.code {
            prefix = "`"
            suffix = "`"
        } else {
            if style.strikethrough {
                prefix = "~~" + prefix
                suffix += "~~"
            }
            if style.highlight {
                prefix = "==" + prefix
                suffix += "=="
            }
            if style.bold && style.italic {
                prefix = "***" + prefix
                suffix += "***"
            } else if style.bold {
                prefix = "**" + prefix
                suffix += "**"
            } else if style.italic {
                prefix = "*" + prefix
                suffix += "*"
            }
        }
        var tagAttrs: [String] = []
        if let hex = style.color {
            tagAttrs.append("color=\"#\(hex)\"")
        }
        if let size = style.fontSize {
            tagAttrs.append("size=\"\(String(format: "%g", size))\"")
        }
        if !tagAttrs.isEmpty {
            let opening = "<font \(tagAttrs.joined(separator: " "))>"
            prefix = opening + prefix
            suffix += "</font>"
        }
        return (prefix, suffix)
    }

    static func serialize(_ storage: NSAttributedString, in range: NSRange,
                          capture: ((SerializedSpan) -> Void)? = nil) -> String {
        guard range.length > 0 else { return "" }
        // TextKit splits presentation runs for fallback fonts (notably emoji).
        // Source formatting follows writer attributes, not those display boundaries.
        struct Run {
            let attrs: [NSAttributedString.Key: Any]
            let style: MarkdownInlineScanner.Style
            let atom: MathAtomAttachment?
            var range: NSRange
        }
        var runs: [Run] = []
        storage.enumerateAttributes(in: range, options: []) { attrs, runRange, _ in
            let atom = attrs[.attachment] as? MathAtomAttachment
            let runStyle = inlineStyle(of: attrs)
            if atom == nil, attrs[.attachment] == nil,
               let last = runs.last, last.atom == nil, last.attrs[.attachment] == nil,
               last.range.upperBound == runRange.location, last.style == runStyle {
                runs[runs.count - 1].range.length += runRange.length
            } else {
                runs.append(Run(attrs: attrs, style: runStyle, atom: atom, range: runRange))
            }
        }
        let ns = storage.string as NSString
        var out = ""
        var sourceOffset = 0
        var groupStart = 0
        while groupStart < runs.count {
            let groupStyle = runs[groupStart].style
            var groupEnd = groupStart + 1
            while groupEnd < runs.count && runs[groupEnd].style == groupStyle {
                groupEnd += 1
            }
            let (groupPrefix, groupSuffix) = styleDelimiters(for: groupStyle)
            out += groupPrefix
            for idx in groupStart..<groupEnd {
                let item = runs[idx]
                let spanPrefixBase = idx == groupStart ? groupPrefix : ""
                let spanSuffix = idx == groupEnd - 1 ? groupSuffix : ""
                if let atom = item.atom {
                    let fragment = "$\(atom.latex)$"
                    out += fragment
                    if let capture {
                        let fullPrefix = spanPrefixBase + fragment
                        let length = fullPrefix.utf16.count + spanSuffix.utf16.count
                        capture(SerializedSpan(
                            source: NSRange(location: sourceOffset, length: length),
                            body: nil,
                            native: item.range,
                            style: groupStyle,
                            prefix: fullPrefix,
                            suffix: spanSuffix,
                            opaqueID: ObjectIdentifier(atom)
                        ))
                        sourceOffset += length
                    }
                } else {
                    let text = ns.substring(with: item.range)
                    out += text
                    if let capture {
                        // Native run lengths already give body UTF-16 size, including emoji/NFD.
                        let prefixLength = spanPrefixBase.utf16.count
                        let suffixLength = spanSuffix.utf16.count
                        let length = prefixLength + item.range.length + suffixLength
                        capture(SerializedSpan(
                            source: NSRange(location: sourceOffset, length: length),
                            body: NSRange(location: sourceOffset + prefixLength, length: item.range.length),
                            native: item.range,
                            style: groupStyle,
                            prefix: spanPrefixBase,
                            suffix: spanSuffix
                        ))
                        sourceOffset += length
                    }
                }
            }
            out += groupSuffix
            groupStart = groupEnd
        }
        return out
    }
}

extension NSColor {
    /// "FF453A" 형태의 인라인 색상 hex → NSColor.
    convenience init?(inlineHex: String) {
        var value: UInt64 = 0
        guard inlineHex.count == 6, Scanner(string: inlineHex).scanHexInt64(&value) else {
            return nil
        }
        self.init(hex: UInt32(value))
    }
}
