import Foundation
import PurloryFoundation

/// The editor's inline grammar, with original UTF-16 spans and no AppKit attributes.
package enum MarkdownInlineScanner {
    package struct Style: Equatable {
        package init() {}
        package var bold = false, italic = false, code = false
        package var strikethrough = false, highlight = false
        package var color: String?
        package var fontSize: Double?
    }

    package struct Span {
        package let text: String
        package let sourceRange: NSRange
        package let style: Style
    }

    /// U+2028 stays inside a formatted paragraph; only Enter (LF) separates it.
    package static let fontTag =
        regex(
            ##"<font ((?:color="#[0-9A-Fa-f]{6}"|size="[0-9.]+")(?: (?:color="#[0-9A-Fa-f]{6}"|size="[0-9.]+"))*)>([^\n]*?)</font>"##
        )
    private static let fontColor = regex(##"color="#([0-9A-Fa-f]{6})""##)
    private static let fontSize = regex(#"size="([0-9.]+)""#)
    package static let code = regex(#"`([^`\n]+)`"#)
    package static let boldItalic = regex(#"(?<!\*)\*\*\*([^*\n]+)\*\*\*(?!\*)"#)
    package static let bold = regex(#"(?<!\*)\*\*([^*\n]+)\*\*(?!\*)"#)
    package static let italic = regex(#"(?<!\*)\*([^*\n]+)\*(?!\*)"#)
    package static let strikethrough = regex(#"(?<!~)~~([^~\n]+)~~(?!~)"#)
    package static let highlight = regex(#"(?<!=)==([^=\n]+)==(?!=)"#)
    private static let markerCharacters = CharacterSet(charactersIn: "<`*~=")
    private enum Kind { case font, code, boldItalic, bold, italic, strikethrough, highlight }
    private struct InlineMatch {
        let range: NSRange
        let group1: NSRange
        let group2: NSRange
        let kind: Kind
    }

    private static let colorPrefix: [unichar] = [99, 111, 108, 111, 114, 61, 34, 35] // color="#
    private static let sizePrefix: [unichar] = [115, 105, 122, 101, 61, 34] // size="
    private static let ruleSpecs: [(rx: NSRegularExpression, kind: Kind, literal: String)] = [
        (fontTag, .font, "<font "),
        (code, .code, "`"),
        (boldItalic, .boldItalic, "***"),
        (bold, .bold, "**"),
        (italic, .italic, "*"),
        (strikethrough, .strikethrough, "~~"),
        (highlight, .highlight, "==")
    ]
    private static func regex(_ pattern: String) -> NSRegularExpression {
        do {
            return try NSRegularExpression(pattern: pattern)
        } catch {
            preconditionFailure("Invalid static regex '\(pattern)': \(error)")
        }
    }

    package static func scan(_ text: String) -> [Span] {
        let links: [MarkdownLinkScanner.Link] = if (text as NSString).range(of: "](", options: .literal)
            .location != NSNotFound {
            MarkdownLinkScanner.links(in: text)
        } else {
            []
        }
        let mathRanges = scanInlineMathRanges(in: text, links: links)
        return scan(text, inherited: Style(), offset: 0, links: links[...], mathRanges: mathRanges[...])
    }

    package static func scan(_ text: String, links: [MarkdownLinkScanner.Link]) -> [Span] {
        let mathRanges = scanInlineMathRanges(in: text, links: links)
        return scan(text, inherited: Style(), offset: 0, links: links[...], mathRanges: mathRanges[...])
    }

    /// Cooperative yielding variant for long deferred lines: invokes `checkpoint` every ~2048 UTF-16
    /// units and aborts early if `checkpoint()` returns `false`.
    package static func scan(
        _ text: String,
        isolation: isolated (any Actor)? = #isolation,
        checkpoint: () async -> Bool
    ) async -> [Span]? {
        let links: [MarkdownLinkScanner.Link]
        if (text as NSString).range(of: "](", options: .literal).location != NSNotFound {
            guard let result = await MarkdownLinkScanner.scan(
                in: text,
                trackUnclosed: false,
                isolation: isolation,
                checkpoint: checkpoint
            ) else { return nil }
            links = result.links
        } else {
            links = []
        }
        guard let mathRanges = await scanInlineMathRangesAsync(
            in: text, links: links, isolation: isolation, checkpoint: checkpoint
        ) else { return nil }
        return await scanAsync(
            text, inherited: Style(), offset: 0, links: links[...], mathRanges: mathRanges[...],
            isolation: isolation, checkpoint: checkpoint
        )
    }

    package static func scan(
        _ text: String,
        links: [MarkdownLinkScanner.Link],
        isolation: isolated (any Actor)? = #isolation,
        checkpoint: () async -> Bool
    ) async -> [Span]? {
        guard let mathRanges = await scanInlineMathRangesAsync(
            in: text, links: links, isolation: isolation, checkpoint: checkpoint
        ) else { return nil }
        return await scanAsync(
            text, inherited: Style(), offset: 0, links: links[...], mathRanges: mathRanges[...],
            isolation: isolation, checkpoint: checkpoint
        )
    }

    /// Finds a valid inline typing match for `pattern` ending at `caret`, respecting resolved links
    /// and protected spans (existing inline code / inline math) so delimiters inside URLs, code, or
    /// LaTeX never flip parity or corrupt intervening prose.
    package static func closingTypingMatch(
        pattern: NSRegularExpression,
        isCode: Bool,
        in text: String,
        atCaret caret: Int,
        links: [MarkdownLinkScanner.Link],
        protectedRanges: [NSRange] = []
    ) -> (range: NSRange, body: NSRange)? {
        let ns = text as NSString
        guard caret > 0, caret <= ns.length else { return nil }
        let slice = links[...]
        let normalizedProtected = normalizedRanges(protectedRanges)
        let protectedSlice = normalizedProtected[...]
        if isCode {
            var cursor = 0
            while cursor < caret {
                let search = NSRange(location: cursor, length: caret - cursor)
                guard let found = pattern.firstMatch(in: text, range: search) else { return nil }
                let candidate = InlineMatch(
                    range: found.range,
                    group1: found.range(at: 1),
                    group2: NSRange(location: NSNotFound, length: 0),
                    kind: .code
                )
                if let retry = retryOffsetIfInvalid(
                    candidate,
                    offset: 0,
                    links: slice,
                    protectedRanges: protectedSlice
                ) {
                    cursor = retry
                    continue
                }
                if candidate.range.upperBound == caret {
                    return (candidate.range, candidate.group1)
                }
                cursor = candidate.range.upperBound
            }
            return nil
        }

        let spec = ruleSpecs.first { $0.rx === pattern }
        if let spec, let delim = symmetricDelimiter(for: spec.kind) {
            var cursor = 0
            while cursor < caret {
                guard let candidate = findNextSymmetricDelimiterMatch(
                    kind: spec.kind,
                    delimChar: delim.char,
                    delimLen: delim.length,
                    literal: spec.literal,
                    in: ns,
                    length: caret,
                    from: cursor,
                    offset: 0,
                    links: slice,
                    protectedRanges: protectedSlice
                ) else { return nil }
                if candidate.range.upperBound == caret {
                    return (candidate.range, candidate.group1)
                }
                cursor = candidate.range.upperBound
            }
            return nil
        }

        var cursor = 0
        while cursor < caret {
            let search = NSRange(location: cursor, length: caret - cursor)
            guard let found = pattern.firstMatch(in: text, range: search) else { return nil }
            let candidate = InlineMatch(
                range: found.range,
                group1: found.range(at: 1),
                group2: NSRange(location: NSNotFound, length: 0),
                kind: .bold
            )
            if let retry = retryOffsetIfInvalid(candidate, offset: 0, links: slice, protectedRanges: protectedSlice) {
                cursor = retry
                continue
            }
            if candidate.range.upperBound == caret {
                return (candidate.range, candidate.group1)
            }
            cursor = candidate.range.upperBound
        }
        return nil
    }

    private static func symmetricDelimiter(for kind: Kind) -> (char: unichar, length: Int)? {
        switch kind {
        case .boldItalic: (0x2A, 3) // ***
        case .bold: (0x2A, 2) // **
        case .italic: (0x2A, 1) // *
        case .strikethrough: (0x7E, 2) // ~~
        case .highlight: (0x3D, 2) // ==
        case .font, .code: nil
        }
    }

    private static func normalizedRanges(_ ranges: [NSRange]) -> [NSRange] {
        guard !ranges.isEmpty else { return [] }
        if ranges.count == 1 {
            return ranges[0].length > 0 ? ranges : []
        }
        var alreadySorted = ranges[0].length > 0
        if alreadySorted {
            for i in 1 ..< ranges.count {
                if ranges[i].length <= 0 || ranges[i - 1].upperBound > ranges[i].location {
                    alreadySorted = false
                    break
                }
            }
        }
        if alreadySorted { return ranges }
        var merged: [NSRange] = []
        merged.reserveCapacity(ranges.count)
        for range in ranges.sorted(by: { $0.location < $1.location }) where range.length > 0 {
            if let last = merged.last, range.location <= last.upperBound {
                merged[merged.count - 1] = NSUnionRange(last, range)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    private static func firstRangeIntersecting(
        _ range: NSRange,
        in sorted: ArraySlice<NSRange>
    ) -> NSRange? {
        guard !sorted.isEmpty, range.length > 0 else { return nil }
        var low = sorted.startIndex
        var high = sorted.endIndex
        while low < high {
            let mid = low + (high - low) / 2
            if sorted[mid].upperBound <= range.location {
                low = mid + 1
            } else {
                high = mid
            }
        }
        guard low < sorted.endIndex else { return nil }
        let candidate = sorted[low]
        return candidate.location < range.upperBound ? candidate : nil
    }

    private static func sliceRanges(
        intersecting range: NSRange,
        in sorted: ArraySlice<NSRange>
    ) -> ArraySlice<NSRange> {
        guard !sorted.isEmpty, range.length > 0 else { return sorted[sorted.endIndex ..< sorted.endIndex] }
        var low = sorted.startIndex
        var high = sorted.endIndex
        while low < high {
            let mid = low + (high - low) / 2
            if sorted[mid].upperBound <= range.location {
                low = mid + 1
            } else {
                high = mid
            }
        }
        let start = low
        high = sorted.endIndex
        while low < high {
            let mid = low + (high - low) / 2
            if sorted[mid].location < range.upperBound {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return sorted[start ..< low]
    }

    private static func scanCodeRanges(in text: String, links: ArraySlice<MarkdownLinkScanner.Link>) -> [NSRange] {
        let ns = text as NSString
        guard ns.range(of: "`", options: .literal).location != NSNotFound else { return [] }
        let codeRule = ruleSpecs[1]
        var ranges: [NSRange] = []
        var cursor = 0
        while cursor < ns.length {
            guard let found = findNextValidRegexMatch(
                rule: codeRule,
                in: text,
                length: ns.length,
                from: cursor,
                offset: 0,
                links: links,
                protectedRanges: [][...]
            ) else { break }
            ranges.append(found.range)
            cursor = found.range.upperBound
        }
        return ranges
    }

    private static func scanCodeRangesAsync(
        in text: String,
        links: ArraySlice<MarkdownLinkScanner.Link>,
        isolation: isolated (any Actor)? = #isolation,
        checkpoint: () async -> Bool
    ) async -> [NSRange]? {
        let ns = text as NSString
        guard ns.range(of: "`", options: .literal).location != NSNotFound else { return [] }
        let codeRule = ruleSpecs[1]
        var ranges: [NSRange] = []
        var cursor = 0
        while cursor < ns.length {
            let step = await findNextValidRegexMatchAsync(
                rule: codeRule,
                in: text,
                length: ns.length,
                from: cursor,
                offset: 0,
                links: links,
                protectedRanges: [][...],
                isolation: isolation,
                checkpoint: checkpoint
            )
            if step.cancelled { return nil }
            guard let found = step.match else { break }
            ranges.append(found.range)
            cursor = found.range.upperBound
        }
        return ranges
    }

    /// Returns non-overlapping raw inline code ranges (`` `...` ``) in `text`, respecting
    /// opaque link destinations and any already-protected ranges (e.g. applied `.purloryCode` runs).
    package static func rawInlineCodeRanges(
        in text: String,
        links: [MarkdownLinkScanner.Link],
        protectedRanges: [NSRange] = []
    ) -> [NSRange] {
        let ns = text as NSString
        guard ns.range(of: "`", options: .literal).location != NSNotFound else { return [] }
        let codeRule = ruleSpecs[1]
        let normalizedProtected = normalizedRanges(protectedRanges)
        var ranges: [NSRange] = []
        var cursor = 0
        while cursor < ns.length {
            guard let found = findNextValidRegexMatch(
                rule: codeRule,
                in: text,
                length: ns.length,
                from: cursor,
                offset: 0,
                links: links[...],
                protectedRanges: normalizedProtected[...]
            ) else { break }
            ranges.append(found.range)
            cursor = found.range.upperBound
        }
        return ranges
    }

    private static func scanInlineMathRanges(in text: String, links: [MarkdownLinkScanner.Link]) -> [NSRange] {
        let ns = text as NSString
        guard ns.range(of: "$", options: .literal).location != NSNotFound else { return [] }
        let codeRanges = scanCodeRanges(in: text, links: links[...])
        let skips = normalizedRanges(links.isEmpty ? codeRanges : (codeRanges + links.map(\.opaqueRange)))
        if ns.range(of: "\n", options: .literal).location == NSNotFound {
            return MathScanner.regions(in: text, skipping: skips).map(\.range)
        }
        let skipSlice = skips[...]
        var result: [NSRange] = []
        var lineStart = 0
        while lineStart < ns.length {
            let lineRange = ns.lineRange(for: NSRange(location: lineStart, length: 0))
            let hasNL = lineRange.length > 0 && ns.character(at: lineRange.upperBound - 1) == 0x0A
            let contentRange = NSRange(location: lineRange.location, length: lineRange.length - (hasNL ? 1 : 0))
            if contentRange.length > 0 {
                let lineText = ns.substring(with: contentRange)
                let localSkips = sliceRanges(intersecting: contentRange, in: skipSlice).compactMap { s -> NSRange? in
                    let inter = NSIntersectionRange(s, contentRange)
                    guard inter.length > 0 else { return nil }
                    return NSRange(location: inter.location - contentRange.location, length: inter.length)
                }
                for region in MathScanner.regions(in: lineText, skipping: localSkips) {
                    result.append(NSRange(
                        location: contentRange.location + region.range.location,
                        length: region.range.length
                    ))
                }
            }
            lineStart = lineRange.upperBound
        }
        return result
    }

    private static func scanInlineMathRangesAsync(
        in text: String,
        links: [MarkdownLinkScanner.Link],
        isolation: isolated (any Actor)? = #isolation,
        checkpoint: () async -> Bool
    ) async -> [NSRange]? {
        let ns = text as NSString
        guard ns.range(of: "$", options: .literal).location != NSNotFound else { return [] }
        guard let codeRanges = await scanCodeRangesAsync(
            in: text, links: links[...], isolation: isolation, checkpoint: checkpoint
        ) else { return nil }
        let skips = normalizedRanges(links.isEmpty ? codeRanges : (codeRanges + links.map(\.opaqueRange)))
        if ns.range(of: "\n", options: .literal).location == NSNotFound {
            guard let regions = await MathScanner.regions(
                in: text, skipping: skips, isolation: isolation, checkpoint: checkpoint
            ) else { return nil }
            return regions.map(\.range)
        }
        let skipSlice = skips[...]
        var result: [NSRange] = []
        var lineStart = 0
        var nextYield = 2048
        while lineStart < ns.length {
            if lineStart >= nextYield {
                guard await checkpoint() else { return nil }
                nextYield = lineStart + 2048
            }
            let lineRange = ns.lineRange(for: NSRange(location: lineStart, length: 0))
            let hasNL = lineRange.length > 0 && ns.character(at: lineRange.upperBound - 1) == 0x0A
            let contentRange = NSRange(location: lineRange.location, length: lineRange.length - (hasNL ? 1 : 0))
            if contentRange.length > 0 {
                let lineText = ns.substring(with: contentRange)
                let localSkips = sliceRanges(intersecting: contentRange, in: skipSlice).compactMap { s -> NSRange? in
                    let inter = NSIntersectionRange(s, contentRange)
                    guard inter.length > 0 else { return nil }
                    return NSRange(location: inter.location - contentRange.location, length: inter.length)
                }
                guard let regions = await MathScanner.regions(
                    in: lineText, skipping: localSkips, isolation: isolation, checkpoint: checkpoint
                ) else { return nil }
                for region in regions {
                    result.append(NSRange(
                        location: contentRange.location + region.range.location,
                        length: region.range.length
                    ))
                }
            }
            lineStart = lineRange.upperBound
        }
        return result
    }

    private static func firstLinkIntersectingOpaque(
        _ range: NSRange,
        in links: ArraySlice<MarkdownLinkScanner.Link>
    ) -> MarkdownLinkScanner.Link? {
        guard !links.isEmpty, range.length > 0 else { return nil }
        var low = links.startIndex
        var high = links.endIndex
        while low < high {
            let mid = low + (high - low) / 2
            if links[mid].opaqueRange.upperBound <= range.location {
                low = mid + 1
            } else {
                high = mid
            }
        }
        guard low < links.endIndex else { return nil }
        let candidate = links[low]
        return candidate.opaqueRange.location < range.upperBound ? candidate : nil
    }

    private static func sliceLinks(
        intersecting range: NSRange,
        in links: ArraySlice<MarkdownLinkScanner.Link>
    ) -> ArraySlice<MarkdownLinkScanner.Link> {
        guard !links.isEmpty, range.length > 0 else { return links[links.endIndex ..< links.endIndex] }
        var low = links.startIndex
        var high = links.endIndex
        while low < high {
            let mid = low + (high - low) / 2
            if links[mid].source.upperBound <= range.location {
                low = mid + 1
            } else {
                high = mid
            }
        }
        let start = low
        high = links.endIndex
        while low < high {
            let mid = low + (high - low) / 2
            if links[mid].source.location < range.upperBound {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return links[start ..< low]
    }

    /// Returns `nil` when `match` respects all `links` and `protectedRanges`, or the local UTF-16 offset
    /// to resume searching when `match` touches an opaque link destination, protected math/code span, or
    /// unbalanced link boundary.
    private static func retryOffsetIfInvalid(
        _ match: InlineMatch,
        offset: Int,
        links: ArraySlice<MarkdownLinkScanner.Link>,
        protectedRanges: ArraySlice<NSRange>
    ) -> Int? {
        let localBody = match.kind == .font ? match.group2 : match.group1
        let gOpen = NSRange(location: offset + match.range.location, length: localBody.location - match.range.location)
        let gClose = NSRange(
            location: offset + localBody.upperBound,
            length: match.range.upperBound - localBody.upperBound
        )
        let gBody = NSRange(location: offset + localBody.location, length: localBody.length)

        if !protectedRanges.isEmpty {
            if let hit = firstRangeIntersecting(gOpen, in: protectedRanges) {
                return max(match.range.location + 1, hit.upperBound - offset)
            }
            if let hit = firstRangeIntersecting(gClose, in: protectedRanges) {
                return max(match.range.location + 1, hit.upperBound - offset)
            }
            if match.kind == .code, firstRangeIntersecting(gBody, in: protectedRanges) != nil {
                return max(match.range.location + 1, localBody.upperBound)
            }
        }
        guard !links.isEmpty else { return nil }
        if let hit = firstLinkIntersectingOpaque(gOpen, in: links) {
            return max(match.range.location + 1, hit.opaqueRange.upperBound - offset)
        }
        if let hit = firstLinkIntersectingOpaque(gClose, in: links) {
            return max(match.range.location + 1, hit.opaqueRange.upperBound - offset)
        }
        if let hit = firstLinkIntersectingOpaque(gBody, in: links) {
            if match.kind == .code {
                return max(match.range.location + 1, localBody.upperBound)
            }
            if hit.source.location < gBody.location {
                if match.kind == .font {
                    return max(match.range.location + 1, hit.opaqueRange.upperBound - offset)
                }
                return max(match.range.location + 1, localBody.upperBound)
            }
        }
        return nil
    }

    private static func initialExhausted(_ ns: NSString) -> [Bool] {
        let full = NSRange(location: 0, length: ns.length)
        return ruleSpecs.map { spec in
            if ns.range(of: spec.literal, options: .literal, range: full).location == NSNotFound {
                return true
            }
            if spec.kind == .font {
                return ns.range(of: "</font>", options: .literal, range: full).location == NSNotFound
            }
            return false
        }
    }

    private static func matchLiteral(_ ns: NSString, at pos: Int, length: Int, _ bytes: [unichar]) -> Bool {
        guard pos + bytes.count <= length else { return false }
        for offset in 0 ..< bytes.count where ns.character(at: pos + offset) != bytes[offset] {
            return false
        }
        return true
    }

    private static func isHexDigit(_ ch: unichar) -> Bool {
        (ch >= 48 && ch <= 57) || (ch >= 65 && ch <= 70) || (ch >= 97 && ch <= 102)
    }

    private static func isSizeChar(_ ch: unichar) -> Bool {
        (ch >= 48 && ch <= 57) || ch == 46
    }

    /// Parse `<font ((?:color="#[0-9A-Fa-f]{6}"|size="[0-9.]+")(?: ...)*)>` attributes linearly.
    /// Returns the index of `>` on success, or the exact failing character index (>= `start`) on failure.
    private static func parseFontAttributes(in ns: NSString, from start: Int,
                                            length: Int) -> (attrEnd: Int?, nextSearch: Int) {
        var pos = start
        while true {
            if matchLiteral(ns, at: pos, length: length, colorPrefix) {
                var k = 0
                while k < 6 {
                    let idx = pos + 8 + k
                    guard idx < length, isHexDigit(ns.character(at: idx)) else {
                        return (nil, idx)
                    }
                    k += 1
                }
                let closeQuote = pos + 14
                guard closeQuote < length, ns.character(at: closeQuote) == 34 else {
                    return (nil, closeQuote)
                }
                pos += 15
            } else if matchLiteral(ns, at: pos, length: length, sizePrefix) {
                var p = pos + 6
                while p < length, isSizeChar(ns.character(at: p)) {
                    p += 1
                }
                guard p > pos + 6, p < length, ns.character(at: p) == 34 else {
                    return (nil, p)
                }
                pos = p + 1
            } else {
                return (nil, pos)
            }
            guard pos < length else { return (nil, length) }
            let sep = ns.character(at: pos)
            if sep == 62 { // '>'
                return (pos, pos + 1)
            }
            if sep == 32 { // ' '
                pos += 1
                continue
            }
            return (nil, pos)
        }
    }

    /// Strictly O(N) linear matcher equivalent to `fontTag.firstMatch(in:range:)`, avoiding ICU backtracking
    /// on unclosed or nested `<font ...>` tags while respecting opaque link/image destinations and math spans.
    private static func findNextFontTag(
        in ns: NSString,
        length: Int,
        from location: Int,
        offset: Int,
        links: ArraySlice<MarkdownLinkScanner.Link>,
        protectedRanges: ArraySlice<NSRange>
    ) -> InlineMatch? {
        var cursor = location
        var cachedClose: Int?
        while cursor < length {
            let open = ns.range(
                of: "<font ",
                options: .literal,
                range: NSRange(location: cursor, length: length - cursor)
            )
            guard open.location != NSNotFound else { return nil }
            if let hit = firstRangeIntersecting(
                NSRange(location: offset + open.location, length: 6),
                in: protectedRanges
            ) {
                cursor = max(open.location + 6, hit.upperBound - offset)
                continue
            }
            if let hit = firstLinkIntersectingOpaque(NSRange(location: offset + open.location, length: 6), in: links) {
                cursor = max(open.location + 6, hit.opaqueRange.upperBound - offset)
                continue
            }
            let attrStart = open.location + 6
            let parsed = parseFontAttributes(in: ns, from: attrStart, length: length)
            guard let attrEnd = parsed.attrEnd else {
                cursor = max(attrStart, parsed.nextSearch)
                continue
            }
            let bodyStart = attrEnd + 1
            if let hit = firstRangeIntersecting(
                NSRange(location: offset + open.location, length: bodyStart - open.location),
                in: protectedRanges
            ) {
                cursor = max(bodyStart, hit.upperBound - offset)
                continue
            }
            if let hit = firstLinkIntersectingOpaque(
                NSRange(location: offset + open.location, length: bodyStart - open.location),
                in: links
            ) {
                cursor = max(bodyStart, hit.opaqueRange.upperBound - offset)
                continue
            }
            let closeLoc: Int
            if let cached = cachedClose, cached >= bodyStart {
                closeLoc = cached
            } else {
                var closeSearch = bodyStart
                var resolved: Int?
                while closeSearch < length {
                    let close = ns.range(
                        of: "</font>",
                        options: .literal,
                        range: NSRange(location: closeSearch, length: length - closeSearch)
                    )
                    guard close.location != NSNotFound else { return nil }
                    if let hit = firstRangeIntersecting(
                        NSRange(location: offset + close.location, length: 7),
                        in: protectedRanges
                    ) {
                        closeSearch = max(close.location + 7, hit.upperBound - offset)
                        continue
                    }
                    if let hit = firstLinkIntersectingOpaque(
                        NSRange(location: offset + close.location, length: 7),
                        in: links
                    ) {
                        closeSearch = max(close.location + 7, hit.opaqueRange.upperBound - offset)
                        continue
                    }
                    resolved = close.location
                    break
                }
                guard let resolved else { return nil }
                cachedClose = resolved
                closeLoc = resolved
            }
            let nl = ns.range(
                of: "\n",
                options: .literal,
                range: NSRange(location: bodyStart, length: closeLoc - bodyStart)
            )
            if nl.location != NSNotFound {
                cursor = nl.location + 1
                continue
            }
            let fullEnd = closeLoc + 7
            let candidate = InlineMatch(
                range: NSRange(location: open.location, length: fullEnd - open.location),
                group1: NSRange(location: attrStart, length: attrEnd - attrStart),
                group2: NSRange(location: bodyStart, length: closeLoc - bodyStart),
                kind: .font
            )
            if let retry = retryOffsetIfInvalid(
                candidate,
                offset: offset,
                links: links,
                protectedRanges: protectedRanges
            ) {
                cursor = retry
                continue
            }
            return candidate
        }
        return nil
    }

    private static func findNextFontTagAsync(
        in ns: NSString,
        length: Int,
        from location: Int,
        offset: Int,
        links: ArraySlice<MarkdownLinkScanner.Link>,
        protectedRanges: ArraySlice<NSRange>,
        isolation: isolated (any Actor)? = #isolation,
        checkpoint: () async -> Bool
    ) async -> (match: InlineMatch?, cancelled: Bool) {
        var cursor = location
        var nextYield = location + 2048
        var cachedClose: Int?
        while cursor < length {
            if cursor >= nextYield {
                guard await checkpoint() else { return (nil, true) }
                nextYield = cursor + 2048
            }
            let open = ns.range(
                of: "<font ",
                options: .literal,
                range: NSRange(location: cursor, length: length - cursor)
            )
            guard open.location != NSNotFound else { return (nil, false) }
            if let hit = firstRangeIntersecting(
                NSRange(location: offset + open.location, length: 6),
                in: protectedRanges
            ) {
                cursor = max(open.location + 6, hit.upperBound - offset)
                continue
            }
            if let hit = firstLinkIntersectingOpaque(NSRange(location: offset + open.location, length: 6), in: links) {
                cursor = max(open.location + 6, hit.opaqueRange.upperBound - offset)
                continue
            }
            let attrStart = open.location + 6
            let parsed = parseFontAttributes(in: ns, from: attrStart, length: length)
            guard let attrEnd = parsed.attrEnd else {
                cursor = max(attrStart, parsed.nextSearch)
                continue
            }
            let bodyStart = attrEnd + 1
            if let hit = firstRangeIntersecting(
                NSRange(location: offset + open.location, length: bodyStart - open.location),
                in: protectedRanges
            ) {
                cursor = max(bodyStart, hit.upperBound - offset)
                continue
            }
            if let hit = firstLinkIntersectingOpaque(
                NSRange(location: offset + open.location, length: bodyStart - open.location),
                in: links
            ) {
                cursor = max(bodyStart, hit.opaqueRange.upperBound - offset)
                continue
            }
            let closeLoc: Int
            if let cached = cachedClose, cached >= bodyStart {
                closeLoc = cached
            } else {
                var closeSearch = bodyStart
                var resolved: Int?
                while closeSearch < length {
                    if closeSearch >= nextYield {
                        guard await checkpoint() else { return (nil, true) }
                        nextYield = closeSearch + 2048
                    }
                    let close = ns.range(
                        of: "</font>",
                        options: .literal,
                        range: NSRange(location: closeSearch, length: length - closeSearch)
                    )
                    guard close.location != NSNotFound else { return (nil, false) }
                    if let hit = firstRangeIntersecting(
                        NSRange(location: offset + close.location, length: 7),
                        in: protectedRanges
                    ) {
                        closeSearch = max(close.location + 7, hit.upperBound - offset)
                        continue
                    }
                    if let hit = firstLinkIntersectingOpaque(
                        NSRange(location: offset + close.location, length: 7),
                        in: links
                    ) {
                        closeSearch = max(close.location + 7, hit.opaqueRange.upperBound - offset)
                        continue
                    }
                    resolved = close.location
                    break
                }
                guard let resolved else { return (nil, false) }
                cachedClose = resolved
                closeLoc = resolved
            }
            let nl = ns.range(
                of: "\n",
                options: .literal,
                range: NSRange(location: bodyStart, length: closeLoc - bodyStart)
            )
            if nl.location != NSNotFound {
                cursor = nl.location + 1
                continue
            }
            let fullEnd = closeLoc + 7
            let candidate = InlineMatch(
                range: NSRange(location: open.location, length: fullEnd - open.location),
                group1: NSRange(location: attrStart, length: attrEnd - attrStart),
                group2: NSRange(location: bodyStart, length: closeLoc - bodyStart),
                kind: .font
            )
            if let retry = retryOffsetIfInvalid(
                candidate,
                offset: offset,
                links: links,
                protectedRanges: protectedRanges
            ) {
                cursor = retry
                continue
            }
            return (candidate, false)
        }
        return (nil, false)
    }

    private static func isOpaquePoint(
        _ local: Int,
        offset: Int,
        links: ArraySlice<MarkdownLinkScanner.Link>,
        protectedRanges: ArraySlice<NSRange>
    ) -> Int? {
        let probe = NSRange(location: offset + local, length: 1)
        if let hit = firstRangeIntersecting(probe, in: protectedRanges) {
            return max(local + 1, hit.upperBound - offset)
        }
        if let hit = firstLinkIntersectingOpaque(probe, in: links) {
            return max(local + 1, hit.opaqueRange.upperBound - offset)
        }
        return nil
    }

    /// Linear O(N) delimiter matcher for `***`, `**`, `*`, `~~`, and `==` that jumps over opaque
    /// inline math/code spans and link destinations, and allows nested `*`/`**` emphasis.
    private static func findNextSymmetricDelimiterMatch(
        kind: Kind,
        delimChar: unichar,
        delimLen: Int,
        literal: String,
        in ns: NSString,
        length: Int,
        from startLocation: Int,
        offset: Int,
        links: ArraySlice<MarkdownLinkScanner.Link>,
        protectedRanges: ArraySlice<NSRange>
    ) -> InlineMatch? {
        let isStar = delimChar == 0x2A
        let canNest = isStar && (delimLen == 1 || delimLen == 2)
        let otherLen = 3 - delimLen
        var cursor = startLocation
        while cursor < length {
            let found = ns.range(
                of: literal,
                options: .literal,
                range: NSRange(location: cursor, length: length - cursor)
            )
            guard found.location != NSNotFound else { return nil }
            var runStart = found.location
            while runStart > 0, ns.character(at: runStart - 1) == delimChar,
                  isOpaquePoint(runStart - 1, offset: offset, links: links, protectedRanges: protectedRanges) == nil {
                runStart -= 1
            }
            if let jump = isOpaquePoint(runStart, offset: offset, links: links, protectedRanges: protectedRanges) {
                cursor = max(found.location + 1, jump)
                continue
            }
            var runEnd = runStart
            while runEnd < length, ns.character(at: runEnd) == delimChar,
                  isOpaquePoint(runEnd, offset: offset, links: links, protectedRanges: protectedRanges) == nil {
                runEnd += 1
            }
            let runLen = runEnd - runStart
            let openStart: Int
            let openEnd: Int
            var innerOther = 0
            var j: Int
            if runLen == delimLen {
                openStart = runStart
                openEnd = runEnd
                j = runEnd
            } else if canNest, runLen == 3, runEnd < length {
                openStart = runStart
                openEnd = runStart + delimLen
                innerOther = 1
                j = runEnd
            } else {
                cursor = runEnd
                continue
            }

            let bodyStart = openEnd
            var retryAt: Int?
            var hitLineEnd = false

            while j < length {
                if let jump = isOpaquePoint(j, offset: offset, links: links, protectedRanges: protectedRanges) {
                    j = jump
                    continue
                }
                let ch = ns.character(at: j)
                if ch == 0x0A {
                    hitLineEnd = true
                    j += 1
                    break
                }
                if ch == delimChar {
                    var closeEnd = j + 1
                    while closeEnd < length, ns.character(at: closeEnd) == delimChar,
                          isOpaquePoint(closeEnd, offset: offset, links: links, protectedRanges: protectedRanges) ==
                          nil {
                        closeEnd += 1
                    }
                    let closeRunLen = closeEnd - j
                    if closeRunLen == delimLen {
                        if !canNest || innerOther % 2 == 0 {
                            if j > bodyStart {
                                let candidate = InlineMatch(
                                    range: NSRange(location: openStart, length: closeEnd - openStart),
                                    group1: NSRange(location: bodyStart, length: j - bodyStart),
                                    group2: NSRange(location: NSNotFound, length: 0),
                                    kind: kind
                                )
                                if let retry = retryOffsetIfInvalid(
                                    candidate, offset: offset, links: links, protectedRanges: protectedRanges
                                ) {
                                    retryAt = retry
                                    break
                                }
                                return candidate
                            }
                            j = closeEnd
                            continue
                        } else {
                            // Encountered same delimiter while inner complementary emphasis is still open
                            // (e.g. `**` inside `*` in `***a** x **b***`). Reject this opener immediately.
                            retryAt = j
                            break
                        }
                    } else if canNest, closeRunLen == otherLen {
                        innerOther += 1
                        j = closeEnd
                        continue
                    } else if canNest, closeRunLen == 3, innerOther % 2 == 1 {
                        let closeStart = j + otherLen
                        if closeStart > bodyStart {
                            let candidate = InlineMatch(
                                range: NSRange(location: openStart, length: closeEnd - openStart),
                                group1: NSRange(location: bodyStart, length: closeStart - bodyStart),
                                group2: NSRange(location: NSNotFound, length: 0),
                                kind: kind
                            )
                            if let retry = retryOffsetIfInvalid(
                                candidate, offset: offset, links: links, protectedRanges: protectedRanges
                            ) {
                                retryAt = retry
                                break
                            }
                            return candidate
                        }
                        j = closeEnd
                        continue
                    } else {
                        // Disallowed delimiter run inside body (e.g. `~` inside `~~`, or `***` with even inner `*`).
                        retryAt = closeEnd
                        break
                    }
                }
                j += 1
            }

            if let retryAt {
                cursor = max(openStart + 1, retryAt)
            } else if hitLineEnd {
                cursor = j
            } else {
                return nil
            }
        }
        return nil
    }

    private static func findNextSymmetricDelimiterMatchAsync(
        kind: Kind,
        delimChar: unichar,
        delimLen: Int,
        literal: String,
        in ns: NSString,
        length: Int,
        from startLocation: Int,
        offset: Int,
        links: ArraySlice<MarkdownLinkScanner.Link>,
        protectedRanges: ArraySlice<NSRange>,
        isolation: isolated (any Actor)? = #isolation,
        checkpoint: () async -> Bool
    ) async -> (match: InlineMatch?, cancelled: Bool) {
        let isStar = delimChar == 0x2A
        let canNest = isStar && (delimLen == 1 || delimLen == 2)
        let otherLen = 3 - delimLen
        var cursor = startLocation
        var nextYield = startLocation + 2048
        while cursor < length {
            if cursor >= nextYield {
                guard await checkpoint() else { return (nil, true) }
                nextYield = cursor + 2048
            }
            let found = ns.range(
                of: literal,
                options: .literal,
                range: NSRange(location: cursor, length: length - cursor)
            )
            guard found.location != NSNotFound else { return (nil, false) }
            var runStart = found.location
            while runStart > 0, ns.character(at: runStart - 1) == delimChar,
                  isOpaquePoint(runStart - 1, offset: offset, links: links, protectedRanges: protectedRanges) == nil {
                runStart -= 1
            }
            if let jump = isOpaquePoint(runStart, offset: offset, links: links, protectedRanges: protectedRanges) {
                cursor = max(found.location + 1, jump)
                continue
            }
            var runEnd = runStart
            while runEnd < length, ns.character(at: runEnd) == delimChar,
                  isOpaquePoint(runEnd, offset: offset, links: links, protectedRanges: protectedRanges) == nil {
                runEnd += 1
            }
            let runLen = runEnd - runStart
            let openStart: Int
            let openEnd: Int
            var innerOther = 0
            var j: Int
            if runLen == delimLen {
                openStart = runStart
                openEnd = runEnd
                j = runEnd
            } else if canNest, runLen == 3, runEnd < length {
                openStart = runStart
                openEnd = runStart + delimLen
                innerOther = 1
                j = runEnd
            } else {
                cursor = runEnd
                continue
            }

            let bodyStart = openEnd
            var retryAt: Int?
            var hitLineEnd = false

            while j < length {
                if j >= nextYield {
                    guard await checkpoint() else { return (nil, true) }
                    nextYield = j + 2048
                }
                if let jump = isOpaquePoint(j, offset: offset, links: links, protectedRanges: protectedRanges) {
                    j = jump
                    continue
                }
                let ch = ns.character(at: j)
                if ch == 0x0A {
                    hitLineEnd = true
                    j += 1
                    break
                }
                if ch == delimChar {
                    var closeEnd = j + 1
                    while closeEnd < length, ns.character(at: closeEnd) == delimChar,
                          isOpaquePoint(closeEnd, offset: offset, links: links, protectedRanges: protectedRanges) ==
                          nil {
                        closeEnd += 1
                    }
                    let closeRunLen = closeEnd - j
                    if closeRunLen == delimLen {
                        if !canNest || innerOther % 2 == 0 {
                            if j > bodyStart {
                                let candidate = InlineMatch(
                                    range: NSRange(location: openStart, length: closeEnd - openStart),
                                    group1: NSRange(location: bodyStart, length: j - bodyStart),
                                    group2: NSRange(location: NSNotFound, length: 0),
                                    kind: kind
                                )
                                if let retry = retryOffsetIfInvalid(
                                    candidate, offset: offset, links: links, protectedRanges: protectedRanges
                                ) {
                                    retryAt = retry
                                    break
                                }
                                return (candidate, false)
                            }
                            j = closeEnd
                            continue
                        } else {
                            retryAt = j
                            break
                        }
                    } else if canNest, closeRunLen == otherLen {
                        innerOther += 1
                        j = closeEnd
                        continue
                    } else if canNest, closeRunLen == 3, innerOther % 2 == 1 {
                        let closeStart = j + otherLen
                        if closeStart > bodyStart {
                            let candidate = InlineMatch(
                                range: NSRange(location: openStart, length: closeEnd - openStart),
                                group1: NSRange(location: bodyStart, length: closeStart - bodyStart),
                                group2: NSRange(location: NSNotFound, length: 0),
                                kind: kind
                            )
                            if let retry = retryOffsetIfInvalid(
                                candidate, offset: offset, links: links, protectedRanges: protectedRanges
                            ) {
                                retryAt = retry
                                break
                            }
                            return (candidate, false)
                        }
                        j = closeEnd
                        continue
                    } else {
                        retryAt = closeEnd
                        break
                    }
                }
                j += 1
            }

            if let retryAt {
                cursor = max(openStart + 1, retryAt)
            } else if hitLineEnd {
                cursor = j
            } else {
                return (nil, false)
            }
        }
        return (nil, false)
    }

    private static func findNextValidRegexMatch(
        rule: (rx: NSRegularExpression, kind: Kind, literal: String),
        in text: String,
        length: Int,
        from location: Int,
        offset: Int,
        links: ArraySlice<MarkdownLinkScanner.Link>,
        protectedRanges: ArraySlice<NSRange>
    ) -> InlineMatch? {
        var cursor = location
        while cursor < length {
            let search = NSRange(location: cursor, length: length - cursor)
            guard let found = rule.rx.firstMatch(in: text, range: search) else { return nil }
            let converted = InlineMatch(
                range: found.range,
                group1: found.range(at: 1),
                group2: NSRange(location: NSNotFound, length: 0),
                kind: rule.kind
            )
            if let retry = retryOffsetIfInvalid(
                converted,
                offset: offset,
                links: links,
                protectedRanges: protectedRanges
            ) {
                cursor = retry
                continue
            }
            return converted
        }
        return nil
    }

    private static func findNextValidRegexMatchAsync(
        rule: (rx: NSRegularExpression, kind: Kind, literal: String),
        in text: String,
        length: Int,
        from location: Int,
        offset: Int,
        links: ArraySlice<MarkdownLinkScanner.Link>,
        protectedRanges: ArraySlice<NSRange>,
        isolation: isolated (any Actor)? = #isolation,
        checkpoint: () async -> Bool
    ) async -> (match: InlineMatch?, cancelled: Bool) {
        var cursor = location
        var nextYield = location + 2048
        while cursor < length {
            if cursor >= nextYield {
                guard await checkpoint() else { return (nil, true) }
                nextYield = cursor + 2048
            }
            let search = NSRange(location: cursor, length: length - cursor)
            guard let found = rule.rx.firstMatch(in: text, range: search) else { return (nil, false) }
            let converted = InlineMatch(
                range: found.range,
                group1: found.range(at: 1),
                group2: NSRange(location: NSNotFound, length: 0),
                kind: rule.kind
            )
            if let retry = retryOffsetIfInvalid(
                converted,
                offset: offset,
                links: links,
                protectedRanges: protectedRanges
            ) {
                cursor = retry
                continue
            }
            return (converted, false)
        }
        return (nil, false)
    }

    private static func nextBestMatch(
        in text: String,
        ns: NSString,
        length: Int,
        at location: Int,
        offset: Int,
        links: ArraySlice<MarkdownLinkScanner.Link>,
        mathRanges: ArraySlice<NSRange>,
        cached: inout [InlineMatch?],
        exhausted: inout [Bool]
    ) -> InlineMatch? {
        var best: InlineMatch?
        for i in ruleSpecs.indices {
            if exhausted[i] { continue }
            let match: InlineMatch
            if let existing = cached[i], existing.range.location >= location {
                match = existing
            } else if ruleSpecs[i].kind == .font {
                if let found = findNextFontTag(
                    in: ns, length: length, from: location, offset: offset,
                    links: links, protectedRanges: mathRanges
                ) {
                    cached[i] = found
                    match = found
                } else {
                    cached[i] = nil
                    exhausted[i] = true
                    continue
                }
            } else if let delim = symmetricDelimiter(for: ruleSpecs[i].kind) {
                if let found = findNextSymmetricDelimiterMatch(
                    kind: ruleSpecs[i].kind,
                    delimChar: delim.char,
                    delimLen: delim.length,
                    literal: ruleSpecs[i].literal,
                    in: ns,
                    length: length,
                    from: location,
                    offset: offset,
                    links: links,
                    protectedRanges: mathRanges
                ) {
                    cached[i] = found
                    match = found
                } else {
                    cached[i] = nil
                    exhausted[i] = true
                    continue
                }
            } else if let found = findNextValidRegexMatch(
                rule: ruleSpecs[i],
                in: text,
                length: length,
                from: location,
                offset: offset,
                links: links,
                protectedRanges: mathRanges
            ) {
                cached[i] = found
                match = found
            } else {
                cached[i] = nil
                exhausted[i] = true
                continue
            }
            if best.map({ match.range.location < $0.range.location }) ?? true {
                best = match
            }
        }
        return best
    }

    private static func nextBestMatchAsync(
        in text: String,
        ns: NSString,
        length: Int,
        at location: Int,
        offset: Int,
        links: ArraySlice<MarkdownLinkScanner.Link>,
        mathRanges: ArraySlice<NSRange>,
        cached: inout [InlineMatch?],
        exhausted: inout [Bool],
        isolation: isolated (any Actor)? = #isolation,
        checkpoint: () async -> Bool
    ) async -> (match: InlineMatch?, cancelled: Bool) {
        var best: InlineMatch?
        for i in ruleSpecs.indices {
            if exhausted[i] { continue }
            let match: InlineMatch
            if let existing = cached[i], existing.range.location >= location {
                match = existing
            } else if ruleSpecs[i].kind == .font {
                let found = await findNextFontTagAsync(
                    in: ns,
                    length: length,
                    from: location,
                    offset: offset,
                    links: links,
                    protectedRanges: mathRanges,
                    isolation: isolation,
                    checkpoint: checkpoint
                )
                if found.cancelled { return (nil, true) }
                if let fontMatch = found.match {
                    cached[i] = fontMatch
                    match = fontMatch
                } else {
                    cached[i] = nil
                    exhausted[i] = true
                    continue
                }
            } else if let delim = symmetricDelimiter(for: ruleSpecs[i].kind) {
                let found = await findNextSymmetricDelimiterMatchAsync(
                    kind: ruleSpecs[i].kind,
                    delimChar: delim.char,
                    delimLen: delim.length,
                    literal: ruleSpecs[i].literal,
                    in: ns,
                    length: length,
                    from: location,
                    offset: offset,
                    links: links,
                    protectedRanges: mathRanges,
                    isolation: isolation,
                    checkpoint: checkpoint
                )
                if found.cancelled { return (nil, true) }
                if let delimMatch = found.match {
                    cached[i] = delimMatch
                    match = delimMatch
                } else {
                    cached[i] = nil
                    exhausted[i] = true
                    continue
                }
            } else {
                let found = await findNextValidRegexMatchAsync(
                    rule: ruleSpecs[i],
                    in: text,
                    length: length,
                    from: location,
                    offset: offset,
                    links: links,
                    protectedRanges: mathRanges,
                    isolation: isolation,
                    checkpoint: checkpoint
                )
                if found.cancelled { return (nil, true) }
                if let regexMatch = found.match {
                    cached[i] = regexMatch
                    match = regexMatch
                } else {
                    cached[i] = nil
                    exhausted[i] = true
                    continue
                }
            }
            if best.map({ match.range.location < $0.range.location }) ?? true {
                best = match
            }
        }
        return (best, false)
    }

    private static func parsedFontStyle(_ ns: NSString, attributesRange: NSRange, base: Style) -> Style {
        var style = base
        let attributes = ns.substring(with: attributesRange) as NSString
        let all = NSRange(location: 0, length: attributes.length)
        if let color = fontColor.firstMatch(in: attributes as String, range: all) {
            style.color = attributes.substring(with: color.range(at: 1)).uppercased()
        }
        if let size = fontSize.firstMatch(in: attributes as String, range: all),
           let value = Double(attributes.substring(with: size.range(at: 1))) {
            style.fontSize = value
        }
        return style
    }

    private static func scan(
        _ text: String,
        inherited: Style,
        offset: Int,
        links: ArraySlice<MarkdownLinkScanner.Link>,
        mathRanges: ArraySlice<NSRange>
    ) -> [Span] {
        let ns = text as NSString
        guard ns.length > 0 else { return [] }
        if ns.rangeOfCharacter(from: markerCharacters).location == NSNotFound {
            return [Span(text: text, sourceRange: NSRange(location: offset, length: ns.length), style: inherited)]
        }
        var location = 0, spans: [Span] = []
        var cached: [InlineMatch?] = Array(repeating: nil, count: ruleSpecs.count)
        var exhausted = initialExhausted(ns)
        func append(_ range: NSRange, _ style: Style) {
            spans.append(Span(text: ns.substring(with: range),
                              sourceRange: NSRange(location: offset + range.location, length: range.length),
                              style: style))
        }
        while location < ns.length {
            let search = NSRange(location: location, length: ns.length - location)
            if ns.rangeOfCharacter(from: markerCharacters, options: [], range: search).location == NSNotFound {
                append(search, inherited)
                break
            }
            guard let match = nextBestMatch(
                in: text,
                ns: ns,
                length: ns.length,
                at: location,
                offset: offset,
                links: links,
                mathRanges: mathRanges,
                cached: &cached,
                exhausted: &exhausted
            ) else {
                append(search, inherited)
                break
            }
            if match.range.location > location {
                append(NSRange(location: location, length: match.range.location - location), inherited)
            }
            var style = inherited
            switch match.kind {
            case .font:
                style = parsedFontStyle(ns, attributesRange: match.group1, base: inherited)
                let body = match.group2
                let globalBody = NSRange(location: offset + body.location, length: body.length)
                let subLinks = sliceLinks(intersecting: globalBody, in: links)
                let subMath = sliceRanges(intersecting: globalBody, in: mathRanges)
                spans += scan(
                    ns.substring(with: body),
                    inherited: style,
                    offset: globalBody.location,
                    links: subLinks,
                    mathRanges: subMath
                )
            case .code:
                var codeStyle = Style()
                codeStyle.code = true
                codeStyle.color = inherited.color
                codeStyle.fontSize = inherited.fontSize
                append(match.group1, codeStyle)
            case .boldItalic:
                style.bold = true
                style.italic = true
                let body = match.group1
                let globalBody = NSRange(location: offset + body.location, length: body.length)
                let subLinks = sliceLinks(intersecting: globalBody, in: links)
                let subMath = sliceRanges(intersecting: globalBody, in: mathRanges)
                spans += scan(
                    ns.substring(with: body),
                    inherited: style,
                    offset: globalBody.location,
                    links: subLinks,
                    mathRanges: subMath
                )
            case .bold:
                style.bold = true
                let body = match.group1
                let globalBody = NSRange(location: offset + body.location, length: body.length)
                let subLinks = sliceLinks(intersecting: globalBody, in: links)
                let subMath = sliceRanges(intersecting: globalBody, in: mathRanges)
                spans += scan(
                    ns.substring(with: body),
                    inherited: style,
                    offset: globalBody.location,
                    links: subLinks,
                    mathRanges: subMath
                )
            case .italic:
                style.italic = true
                let body = match.group1
                let globalBody = NSRange(location: offset + body.location, length: body.length)
                let subLinks = sliceLinks(intersecting: globalBody, in: links)
                let subMath = sliceRanges(intersecting: globalBody, in: mathRanges)
                spans += scan(
                    ns.substring(with: body),
                    inherited: style,
                    offset: globalBody.location,
                    links: subLinks,
                    mathRanges: subMath
                )
            case .strikethrough:
                style.strikethrough = true
                let body = match.group1
                let globalBody = NSRange(location: offset + body.location, length: body.length)
                let subLinks = sliceLinks(intersecting: globalBody, in: links)
                let subMath = sliceRanges(intersecting: globalBody, in: mathRanges)
                spans += scan(
                    ns.substring(with: body),
                    inherited: style,
                    offset: globalBody.location,
                    links: subLinks,
                    mathRanges: subMath
                )
            case .highlight:
                style.highlight = true
                let body = match.group1
                let globalBody = NSRange(location: offset + body.location, length: body.length)
                let subLinks = sliceLinks(intersecting: globalBody, in: links)
                let subMath = sliceRanges(intersecting: globalBody, in: mathRanges)
                spans += scan(
                    ns.substring(with: body),
                    inherited: style,
                    offset: globalBody.location,
                    links: subLinks,
                    mathRanges: subMath
                )
            }
            location = match.range.upperBound
        }
        return spans
    }

    private static func scanAsync(
        _ text: String,
        inherited: Style,
        offset: Int,
        links: ArraySlice<MarkdownLinkScanner.Link>,
        mathRanges: ArraySlice<NSRange>,
        isolation: isolated (any Actor)? = #isolation,
        checkpoint: () async -> Bool
    ) async -> [Span]? {
        let ns = text as NSString
        guard ns.length > 0 else { return [] }
        if ns.rangeOfCharacter(from: markerCharacters).location == NSNotFound {
            return [Span(text: text, sourceRange: NSRange(location: offset, length: ns.length), style: inherited)]
        }
        var location = 0, spans: [Span] = []
        var nextYieldLocation = 2048
        var cached: [InlineMatch?] = Array(repeating: nil, count: ruleSpecs.count)
        var exhausted = initialExhausted(ns)
        func append(_ range: NSRange, _ style: Style) {
            spans.append(Span(text: ns.substring(with: range),
                              sourceRange: NSRange(location: offset + range.location, length: range.length),
                              style: style))
        }
        while location < ns.length {
            if location >= nextYieldLocation {
                guard await checkpoint() else { return nil }
                nextYieldLocation = location + 2048
            }
            let search = NSRange(location: location, length: ns.length - location)
            if ns.rangeOfCharacter(from: markerCharacters, options: [], range: search).location == NSNotFound {
                append(search, inherited)
                break
            }
            let step = await nextBestMatchAsync(
                in: text,
                ns: ns,
                length: ns.length,
                at: location,
                offset: offset,
                links: links,
                mathRanges: mathRanges,
                cached: &cached,
                exhausted: &exhausted,
                isolation: isolation,
                checkpoint: checkpoint
            )
            if step.cancelled { return nil }
            guard let match = step.match else {
                append(search, inherited)
                break
            }
            if match.range.location > location {
                append(NSRange(location: location, length: match.range.location - location), inherited)
            }
            var style = inherited
            switch match.kind {
            case .font:
                style = parsedFontStyle(ns, attributesRange: match.group1, base: inherited)
                let body = match.group2
                let globalBody = NSRange(location: offset + body.location, length: body.length)
                let subLinks = sliceLinks(intersecting: globalBody, in: links)
                let subMath = sliceRanges(intersecting: globalBody, in: mathRanges)
                guard let nested = await scanAsync(
                    ns.substring(with: body),
                    inherited: style,
                    offset: globalBody.location,
                    links: subLinks,
                    mathRanges: subMath,
                    isolation: isolation,
                    checkpoint: checkpoint
                ) else {
                    return nil
                }
                spans += nested
            case .code:
                var codeStyle = Style()
                codeStyle.code = true
                codeStyle.color = inherited.color
                codeStyle.fontSize = inherited.fontSize
                append(match.group1, codeStyle)
            case .boldItalic:
                style.bold = true
                style.italic = true
                let body = match.group1
                let globalBody = NSRange(location: offset + body.location, length: body.length)
                let subLinks = sliceLinks(intersecting: globalBody, in: links)
                let subMath = sliceRanges(intersecting: globalBody, in: mathRanges)
                guard let nested = await scanAsync(
                    ns.substring(with: body),
                    inherited: style,
                    offset: globalBody.location,
                    links: subLinks,
                    mathRanges: subMath,
                    isolation: isolation,
                    checkpoint: checkpoint
                ) else {
                    return nil
                }
                spans += nested
            case .bold:
                style.bold = true
                let body = match.group1
                let globalBody = NSRange(location: offset + body.location, length: body.length)
                let subLinks = sliceLinks(intersecting: globalBody, in: links)
                let subMath = sliceRanges(intersecting: globalBody, in: mathRanges)
                guard let nested = await scanAsync(
                    ns.substring(with: body),
                    inherited: style,
                    offset: globalBody.location,
                    links: subLinks,
                    mathRanges: subMath,
                    isolation: isolation,
                    checkpoint: checkpoint
                ) else {
                    return nil
                }
                spans += nested
            case .italic:
                style.italic = true
                let body = match.group1
                let globalBody = NSRange(location: offset + body.location, length: body.length)
                let subLinks = sliceLinks(intersecting: globalBody, in: links)
                let subMath = sliceRanges(intersecting: globalBody, in: mathRanges)
                guard let nested = await scanAsync(
                    ns.substring(with: body),
                    inherited: style,
                    offset: globalBody.location,
                    links: subLinks,
                    mathRanges: subMath,
                    isolation: isolation,
                    checkpoint: checkpoint
                ) else {
                    return nil
                }
                spans += nested
            case .strikethrough:
                style.strikethrough = true
                let body = match.group1
                let globalBody = NSRange(location: offset + body.location, length: body.length)
                let subLinks = sliceLinks(intersecting: globalBody, in: links)
                let subMath = sliceRanges(intersecting: globalBody, in: mathRanges)
                guard let nested = await scanAsync(
                    ns.substring(with: body),
                    inherited: style,
                    offset: globalBody.location,
                    links: subLinks,
                    mathRanges: subMath,
                    isolation: isolation,
                    checkpoint: checkpoint
                ) else {
                    return nil
                }
                spans += nested
            case .highlight:
                style.highlight = true
                let body = match.group1
                let globalBody = NSRange(location: offset + body.location, length: body.length)
                let subLinks = sliceLinks(intersecting: globalBody, in: links)
                let subMath = sliceRanges(intersecting: globalBody, in: mathRanges)
                guard let nested = await scanAsync(
                    ns.substring(with: body),
                    inherited: style,
                    offset: globalBody.location,
                    links: subLinks,
                    mathRanges: subMath,
                    isolation: isolation,
                    checkpoint: checkpoint
                ) else {
                    return nil
                }
                spans += nested
            }
            location = match.range.upperBound
        }
        return spans
    }
}
