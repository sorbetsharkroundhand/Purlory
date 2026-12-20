import AppKit
import PurloryDocumentEngine
import PurloryIntelligence

// 인라인 서식 속성 키 (서식 툴바 · `**…**` 타이핑 변환).
//
// 폰트·색 같은 실제 표시 속성은 이 키에서 파생돼 `decorateInline`이 조립한다.
// 저장은 항상 마크다운 마커(`**` `*` `~~` `==` `` ` `` `<font>` `<p align>`)로 되돌린다 —
// 파일 포맷은 순수 텍스트를 유지하고, 속성은 로드 때 다시 파싱된다.

/// 인라인 마크다운 ↔ purlory 인라인 속성 변환기 (파싱·직렬화 왕복 대칭).
enum InlineMarkdown {
    /// 인라인 서식 키 전체 — 블록 재스타일 시 보존 대상.
    static let inlineKeys: [NSAttributedString.Key] = [
        .purloryBold, .purloryItalic, .purloryCode, .purloryStrikethrough, .purloryHighlight,
        .purloryColor, .purloryFontSize, .purloryAlign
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
        (MarkdownInlineScanner.code, [.purloryCode: true])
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

    private static func fontTagDelimiters(
        color: String?,
        fontSize: Double?
    ) -> (prefix: String, suffix: String) {
        var tagAttrs: [String] = []
        if let hex = color {
            tagAttrs.append("color=\"#\(hex)\"")
        }
        if let size = fontSize {
            tagAttrs.append("size=\"\(String(format: "%g", size))\"")
        }
        guard !tagAttrs.isEmpty else { return ("", "") }
        return ("<font \(tagAttrs.joined(separator: " "))>", "</font>")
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

        var prefixForRun = Array(repeating: "", count: runs.count)
        var suffixForRun = Array(repeating: "", count: runs.count)

        func wrap(_ range: Range<Int>, open: String, close: String) {
            guard !range.isEmpty else { return }
            prefixForRun[range.lowerBound] += open
            suffixForRun[range.upperBound - 1] = close + suffixForRun[range.upperBound - 1]
        }

        func applyEmphasis(
            in slice: Range<Int>,
            inheritedBold: Bool,
            inheritedItalic: Bool,
            inheritedHighlight: Bool,
            inheritedStrike: Bool
        ) {
            var pos = slice.lowerBound
            while pos < slice.upperBound {
                let s = runs[pos].style
                let needBold = s.bold && !inheritedBold
                let needItalic = s.italic && !inheritedItalic
                let needHighlight = s.highlight && !inheritedHighlight
                let needStrike = s.strikethrough && !inheritedStrike
                guard needBold || needItalic || needHighlight || needStrike else {
                    pos += 1
                    continue
                }
                func spanEnd(_ predicate: (MarkdownInlineScanner.Style) -> Bool) -> Int {
                    var end = pos + 1
                    while end < slice.upperBound, predicate(runs[end].style) {
                        end += 1
                    }
                    return end
                }
                let boldEnd = needBold ? spanEnd(\.bold) : pos
                let italicEnd = needItalic ? spanEnd(\.italic) : pos
                let highlightEnd = needHighlight ? spanEnd(\.highlight) : pos
                let strikeEnd = needStrike ? spanEnd(\.strikethrough) : pos
                let maxEnd = max(max(boldEnd, italicEnd), max(highlightEnd, strikeEnd))

                if needBold, needItalic, boldEnd == maxEnd, italicEnd == maxEnd {
                    wrap(pos ..< maxEnd, open: "***", close: "***")
                    applyEmphasis(
                        in: pos ..< maxEnd,
                        inheritedBold: true,
                        inheritedItalic: true,
                        inheritedHighlight: inheritedHighlight,
                        inheritedStrike: inheritedStrike
                    )
                } else if needBold, boldEnd == maxEnd {
                    wrap(pos ..< maxEnd, open: "**", close: "**")
                    applyEmphasis(
                        in: pos ..< maxEnd,
                        inheritedBold: true,
                        inheritedItalic: inheritedItalic,
                        inheritedHighlight: inheritedHighlight,
                        inheritedStrike: inheritedStrike
                    )
                } else if needItalic, italicEnd == maxEnd {
                    wrap(pos ..< maxEnd, open: "*", close: "*")
                    applyEmphasis(
                        in: pos ..< maxEnd,
                        inheritedBold: inheritedBold,
                        inheritedItalic: true,
                        inheritedHighlight: inheritedHighlight,
                        inheritedStrike: inheritedStrike
                    )
                } else if needHighlight, highlightEnd == maxEnd {
                    wrap(pos ..< maxEnd, open: "==", close: "==")
                    applyEmphasis(
                        in: pos ..< maxEnd,
                        inheritedBold: inheritedBold,
                        inheritedItalic: inheritedItalic,
                        inheritedHighlight: true,
                        inheritedStrike: inheritedStrike
                    )
                } else {
                    wrap(pos ..< maxEnd, open: "~~", close: "~~")
                    applyEmphasis(
                        in: pos ..< maxEnd,
                        inheritedBold: inheritedBold,
                        inheritedItalic: inheritedItalic,
                        inheritedHighlight: inheritedHighlight,
                        inheritedStrike: true
                    )
                }
                pos = maxEnd
            }
        }

        // Partition by `<font color/size>` and `code` first so `<font>` stays outermost and code stays atomic.
        var groupStart = 0
        while groupStart < runs.count {
            let first = runs[groupStart].style
            var groupEnd = groupStart + 1
            while groupEnd < runs.count,
                  runs[groupEnd].style.code == first.code,
                  runs[groupEnd].style.color == first.color,
                  runs[groupEnd].style.fontSize == first.fontSize {
                groupEnd += 1
            }
            let (fontOpen, fontClose) = fontTagDelimiters(color: first.color, fontSize: first.fontSize)
            if !fontOpen.isEmpty {
                wrap(groupStart ..< groupEnd, open: fontOpen, close: fontClose)
            }
            if first.code {
                wrap(groupStart ..< groupEnd, open: "`", close: "`")
            } else {
                applyEmphasis(
                    in: groupStart ..< groupEnd,
                    inheritedBold: false,
                    inheritedItalic: false,
                    inheritedHighlight: false,
                    inheritedStrike: false
                )
            }
            groupStart = groupEnd
        }

        let ns = storage.string as NSString
        var out = ""
        var sourceOffset = 0
        for idx in runs.indices {
            let item = runs[idx]
            let spanPrefixBase = prefixForRun[idx]
            let spanSuffix = suffixForRun[idx]
            if let atom = item.atom {
                let fragment = "$\(atom.latex)$"
                out += spanPrefixBase + fragment + spanSuffix
                if let capture {
                    let fullPrefix = spanPrefixBase + fragment
                    let length = fullPrefix.utf16.count + spanSuffix.utf16.count
                    capture(SerializedSpan(
                        source: NSRange(location: sourceOffset, length: length),
                        body: nil,
                        native: item.range,
                        style: item.style,
                        prefix: fullPrefix,
                        suffix: spanSuffix,
                        opaqueID: ObjectIdentifier(atom)
                    ))
                    sourceOffset += length
                }
            } else {
                let text = ns.substring(with: item.range)
                out += spanPrefixBase + text + spanSuffix
                if let capture {
                    // Native run lengths already give body UTF-16 size, including emoji/NFD.
                    let prefixLength = spanPrefixBase.utf16.count
                    let suffixLength = spanSuffix.utf16.count
                    let length = prefixLength + item.range.length + suffixLength
                    capture(SerializedSpan(
                        source: NSRange(location: sourceOffset, length: length),
                        body: NSRange(location: sourceOffset + prefixLength, length: item.range.length),
                        native: item.range,
                        style: item.style,
                        prefix: spanPrefixBase,
                        suffix: spanSuffix
                    ))
                    sourceOffset += length
                }
            }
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
