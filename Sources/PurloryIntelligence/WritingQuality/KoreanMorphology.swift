import Foundation
import PurloryKoreanBackend

package struct KoreanToken: Hashable {
    package let form: String
    package let tag: String
    package let range: WritingDiagnosticRange
}

package struct KoreanCorrectionCandidate {
    package let originalRange: WritingDiagnosticRange
    package let replacement: String
    package let origin: String
}

package struct KoreanAnalysisSlice {
    package let range: WritingDiagnosticRange
    package let ownership: WritingDiagnosticRange
    package let tokens: [KoreanToken]
    package let candidates: [KoreanCorrectionCandidate]
}

package struct KoreanAnalysis {
    package let text: String
    package let tokens: [KoreanToken]
    package let sentences: [WritingDiagnosticRange]
    package let candidates: [KoreanCorrectionCandidate]
    package let slices: [KoreanAnalysisSlice]
    package let unsupportedRanges: [WritingDiagnosticRange]
    /// Exact nonoverlapping source ownership inside a contextual report window.
    package var ownedRange: WritingDiagnosticRange?
}

package enum KoreanMorphologyError: Error { case invalidInput, invalidNativeOutput, unsupportedInput }

/// Native calls remain on the worker's utility thread, with bounded contextual admission.
package actor KoreanMorphology {
    private let worker: KoreanNativeWorker
    package init(worker: KoreanNativeWorker) {
        self.worker = worker
    }

    package func analyze(_ text: String) async throws -> KoreanAnalysis {
        try Task.checkCancellation()
        let ns = text as NSString
        guard ns.length <= 4096, !text.utf16.contains(0) else { throw KoreanMorphologyError.invalidInput }
        var tokens: [KoreanToken] = [], seen = Set<KoreanToken>(), sentences: [NSRange] = []
        var candidates: [KoreanCorrectionCandidate] = [], slices: [KoreanAnalysisSlice] = []
        var unsupported: [WritingDiagnosticRange] = []
        for core in WritingWindowSplitter.pieces(in: text, maximum: 768) {
            try Task.checkCancellation()
            guard core.length <= KoreanNativeWorker.maximumInputUTF16 else { unsupported.append(core)
                continue
            }
            var start = core.location, end = core.location + core.length
            if core.length <= 768 {
                start = max(0, start - 128)
                end = min(ns.length, end + 128)
                if start > 0 {
                    let cluster = ns.rangeOfComposedCharacterSequence(at: start)
                    if cluster.location < start { start = cluster.upperBound }
                }
                if end < ns.length {
                    let cluster = ns.rangeOfComposedCharacterSequence(at: end)
                    if cluster.location < end { end = cluster.location }
                }
            }
            let context = NSRange(location: start, length: end - start)
            guard context.length <= KoreanNativeWorker.maximumInputUTF16
            else { throw KoreanMorphologyError.invalidInput }
            let input = KoreanNormalizedInput(ns.substring(with: context))
            guard input.lookup.utf16.count <= KoreanNativeWorker.maximumInputUTF16 else { unsupported.append(core)
                continue
            }
            let native = try await worker.analyze(input.lookup)
            try Task.checkCancellation()
            let converted = try Self.convert(native, text: input.lookup, offset: start, normalization: input)
            for token in converted.tokens {
                let middle = token.range.location + token.range.length / 2
                if (middle >= core.location && middle < core.location + core.length
                    || middle == ns.length && core.location + core.length == ns.length), seen.insert(token).inserted {
                    tokens.append(token)
                }
            }
            sentences += converted.sentences.map(\.nsRange)
            candidates += converted.candidates
            slices.append(.init(
                range: .init(context),
                ownership: core,
                tokens: converted.tokens,
                candidates: converted.candidates
            ))
            await Task.yield()
        }
        var merged: [NSRange] = []
        for sentence in sentences.sorted(by: { $0.location < $1.location }) {
            if let previous = merged.last, NSIntersectionRange(previous, sentence).length > 0 {
                merged[merged.count - 1] = NSUnionRange(previous, sentence)
            } else { merged.append(sentence) }
        }
        return KoreanAnalysis(text: text, tokens: tokens, sentences: merged.map(WritingDiagnosticRange.init),
                              candidates: candidates, slices: slices, unsupportedRanges: unsupported)
    }

    /// Validate before the public range initializer can clamp a malformed native offset.
    package static func convert(
        _ native: KoreanNativeAnalysis,
        text: String,
        offset: Int = 0,
        normalization: KoreanNormalizedInput? = nil
    ) throws
        -> (tokens: [KoreanToken], sentences: [WritingDiagnosticRange], candidates: [KoreanCorrectionCandidate]) {
        let length = text.utf16.count
        let units = text as NSString
        guard offset >= 0, offset <= 4096, (normalization?.sourceLength ?? length) <= 4096 - offset else {
            throw KoreanMorphologyError.invalidNativeOutput
        }
        func mapped(_ range: NSRange) throws -> WritingDiagnosticRange {
            func scalarBoundary(_ position: Int) -> Bool {
                guard position > 0 && position < length else { return true }
                return !(0xDC00 ... 0xDFFF).contains(units.character(at: position))
                    || !(0xD800 ... 0xDBFF).contains(units.character(at: position - 1))
            }
            guard range.location >= 0, range.location <= length, range.length >= 0,
                  range.length <= length - range.location, Range(range, in: text) != nil,
                  scalarBoundary(range.location), scalarBoundary(range.upperBound),
                  offset >= 0,
                  offset <= Int.max - range.location else { throw KoreanMorphologyError.invalidNativeOutput }
            let original: NSRange
            if let normalization {
                guard let proved = normalization.originalRange(for: range)
                else { throw KoreanMorphologyError.invalidNativeOutput }
                original = proved
            } else { original = range }
            return .init(location: offset + original.location, length: original.length)
        }
        let tokens = try native.tokens.map { KoreanToken(form: $0.form, tag: $0.tag, range: try mapped($0.range)) }
        let sentences = try native.sentences.map(mapped).filter { $0.length > 0 }
        let candidates = try native.candidates.map {
            guard $0.replacement.utf16.count <= 4096,
                  !$0.replacement.utf16.contains(0) else { throw KoreanMorphologyError.invalidNativeOutput }
            return KoreanCorrectionCandidate(
                originalRange: try mapped($0.originalRange),
                replacement: $0.replacement,
                origin: $0.origin
            )
        }
        return (tokens, sentences, candidates)
    }

    /// Streams arbitrary-length text through Kiwi in word-aligned chunks (<= 768 UTF-16),
    /// returning normalized search lemmas paired with exact original UTF-16 surface ranges.
    package func lemmatizeForSearch(_ text: String) async throws -> [KoreanLemmaToken] {
        try Task.checkCancellation()
        guard !text.isEmpty else { return [] }
        let ns = text as NSString
        var output: [KoreanLemmaToken] = []
        var seen: Set<KoreanLemmaToken> = []

        for chunk in Self.searchChunkRanges(in: text, maximumUTF16: 768) {
            try Task.checkCancellation()
            guard chunk.length > 0, chunk.length <= KoreanNativeWorker.maximumInputUTF16 else { continue }
            let rawChunk = ns.substring(with: chunk)
            guard !rawChunk.utf16.contains(0) else { continue }
            let input = KoreanNormalizedInput(rawChunk)
            guard input.lookup.utf16.count <= KoreanNativeWorker.maximumInputUTF16 else { continue }
            let native = try await worker.analyze(input.lookup)
            try Task.checkCancellation()
            let mapped = Self.mapSearchTokens(
                native.tokens,
                in: rawChunk,
                chunkOffset: chunk.location,
                normalization: input
            )
            let lemmas = Self.extractSearchLemmas(from: mapped, in: ns)
            for item in lemmas where seen.insert(item).inserted {
                output.append(item)
            }
            await Task.yield()
        }
        return output
    }

    private static func searchChunkRanges(in text: String, maximumUTF16: Int) -> [NSRange] {
        var ranges: [NSRange] = []
        var start = text.startIndex
        var startOffset = 0

        while start < text.endIndex {
            var cursor = start
            var length = 0
            var lastBreakIndex: String.Index?
            var lastBreakLength = 0

            while cursor < text.endIndex {
                let next = text.index(after: cursor)
                let size = text[cursor ..< next].utf16.count
                if length + size > maximumUTF16 { break }
                length += size
                if text[cursor].isWhitespace {
                    lastBreakIndex = next
                    lastBreakLength = length
                }
                cursor = next
            }

            if cursor == start {
                let next = text.index(after: start)
                let size = text[start ..< next].utf16.count
                ranges.append(NSRange(location: startOffset, length: size))
                start = next
                startOffset += size
                continue
            }

            if cursor < text.endIndex, let breakIndex = lastBreakIndex, lastBreakLength > 0 {
                ranges.append(NSRange(location: startOffset, length: lastBreakLength))
                start = breakIndex
                startOffset += lastBreakLength
            } else {
                ranges.append(NSRange(location: startOffset, length: length))
                start = cursor
                startOffset += length
            }
        }
        return ranges
    }

    private static func mapSearchTokens(
        _ nativeTokens: [KoreanNativeToken],
        in rawChunk: String,
        chunkOffset: Int,
        normalization: KoreanNormalizedInput
    ) -> [KoreanToken] {
        let lookupLength = normalization.lookup.utf16.count
        var result: [KoreanToken] = []
        result.reserveCapacity(nativeTokens.count)
        for token in nativeTokens {
            let r = token.range
            guard r.location >= 0, r.length >= 0, r.location <= lookupLength, r.length <= lookupLength - r.location,
                  let original = normalization.originalRange(for: r) else { continue }
            result.append(KoreanToken(
                form: token.form,
                tag: token.tag,
                range: WritingDiagnosticRange(location: chunkOffset + original.location, length: original.length)
            ))
        }
        return result
    }

    package static func extractSearchLemmas(from tokens: [KoreanToken], in source: NSString) -> [KoreanLemmaToken] {
        guard !tokens.isEmpty else { return [] }
        let endingTags: Set<String> = ["EP", "EF", "EC", "ETN", "ETM"]
        let predicateDerivers: Set<String> = ["XSV", "XSA"]
        let nounTags: Set<String> = ["NNG", "NNP", "NNB", "NP", "NR"]
        let predicateTags: Set<String> = ["VV", "VA"]
        let modifierTags: Set<String> = ["MAG", "MAJ", "MM", "IC"]
        let foreignOrNumberTags: Set<String> = ["SL", "SH", "SN"]

        func baseTag(_ tag: String) -> String {
            String(tag.prefix { $0 != "-" })
        }

        func contiguousPredicateSpan(startingAt index: Int, initialRange: NSRange) -> NSRange {
            var span = initialRange
            var cursor = index + 1
            while cursor < tokens.count {
                let next = tokens[cursor]
                let nextTag = baseTag(next.tag)
                guard endingTags.contains(nextTag) || predicateDerivers.contains(nextTag) else { break }
                let nextRange = next.range.nsRange
                guard nextRange.location <= span.upperBound + 1 else { break }
                if nextRange.location > span.upperBound {
                    let gap = NSRange(location: span.upperBound, length: nextRange.location - span.upperBound)
                    let gapText = source.substring(with: gap)
                    if gapText.contains(where: \.isWhitespace) { break }
                }
                if nextRange.length > 0 {
                    span = NSUnionRange(span, nextRange)
                }
                cursor += 1
            }
            return span
        }

        func safeSurface(_ range: NSRange) -> (NSRange, String)? {
            guard range.location >= 0, range.length > 0, range.location <= source.length,
                  range.length <= source.length - range.location else { return nil }
            let aligned = source.rangeOfComposedCharacterSequences(for: range)
            guard aligned.length > 0, NSMaxRange(aligned) <= source.length else { return nil }
            return (aligned, source.substring(with: aligned))
        }

        var output: [KoreanLemmaToken] = []
        output.reserveCapacity(tokens.count)

        for index in tokens.indices {
            let token = tokens[index]
            let tag = baseTag(token.tag)
            let form = token.form.precomposedStringWithCanonicalMapping
            guard !form.isEmpty else { continue }
            let range = token.range.nsRange

            if nounTags.contains(tag) || tag == "XR" {
                if let (aligned, surface) = safeSurface(range) {
                    output.append(KoreanLemmaToken(
                        lemma: form.lowercased(),
                        surface: surface,
                        baseTag: tag,
                        range: WritingDiagnosticRange(aligned)
                    ))
                }
                // Fuse adjacent NNG/XR + XSV/XSA into predicate citation form (e.g. 공부 + 하 -> 공부하다)
                if index + 1 < tokens.count {
                    let next = tokens[index + 1]
                    let nextTag = baseTag(next.tag)
                    if predicateDerivers.contains(nextTag) {
                        let nextRange = next.range.nsRange
                        if nextRange.location <= range.upperBound + 1 {
                            let baseSpan = nextRange.length > 0 ? NSUnionRange(range, nextRange) : range
                            let fullSpan = contiguousPredicateSpan(startingAt: index + 1, initialRange: baseSpan)
                            let deriver = next.form.precomposedStringWithCanonicalMapping
                            if let (aligned, surface) = safeSurface(fullSpan), !deriver.isEmpty {
                                output.append(KoreanLemmaToken(
                                    lemma: (form + deriver + "다").lowercased(),
                                    surface: surface,
                                    baseTag: nextTag == "XSA" ? "VA" : "VV",
                                    range: WritingDiagnosticRange(aligned),
                                    isCompoundPredicate: true
                                ))
                            }
                        }
                    }
                }
            } else if predicateTags.contains(tag) {
                let fullSpan = contiguousPredicateSpan(startingAt: index, initialRange: range)
                if let (aligned, surface) = safeSurface(fullSpan) {
                    output.append(KoreanLemmaToken(
                        lemma: (form + "다").lowercased(),
                        surface: surface,
                        baseTag: tag,
                        range: WritingDiagnosticRange(aligned)
                    ))
                }
            } else if modifierTags.contains(tag) {
                if let (aligned, surface) = safeSurface(range) {
                    output.append(KoreanLemmaToken(
                        lemma: form.lowercased(),
                        surface: surface,
                        baseTag: tag,
                        range: WritingDiagnosticRange(aligned)
                    ))
                }
            } else if foreignOrNumberTags.contains(tag) {
                if let (aligned, surface) = safeSurface(range) {
                    output.append(KoreanLemmaToken(
                        lemma: form.lowercased(),
                        surface: surface,
                        baseTag: tag,
                        range: WritingDiagnosticRange(aligned)
                    ))
                }
            }
        }
        return output
    }
}

package struct KoreanLemmaToken: Hashable {
    package let lemma: String
    package let surface: String
    package let baseTag: String
    package let range: WritingDiagnosticRange
    package let isCompoundPredicate: Bool

    package init(
        lemma: String,
        surface: String,
        baseTag: String,
        range: WritingDiagnosticRange,
        isCompoundPredicate: Bool = false
    ) {
        self.lemma = lemma
        self.surface = surface
        self.baseTag = baseTag
        self.range = range
        self.isCompoundPredicate = isCompoundPredicate
    }
}

/// NFC is a lookup view only; exact original offsets remain the manuscript authority.
package struct KoreanNormalizedInput {
    private struct Part { let source: NSRange
        let lookup: NSRange
        let linear: Bool
    }

    package let lookup: String
    package let sourceLength: Int
    private let parts: [Part]

    package init(_ source: String) {
        var lookup = "", sourceOffset = 0, lookupOffset = 0, parts: [Part] = []
        for character in source {
            let original = String(character), normalized = original.precomposedStringWithCanonicalMapping
            let a = original.utf16.count, b = normalized.utf16.count
            parts.append(.init(
                source: NSRange(location: sourceOffset, length: a),
                lookup: NSRange(location: lookupOffset, length: b),
                linear: original.utf16.elementsEqual(normalized.utf16)
            ))
            lookup += normalized
            sourceOffset += a
            lookupOffset += b
        }
        self.lookup = lookup
        sourceLength = sourceOffset
        self.parts = parts
    }

    package func originalRange(for range: NSRange) -> NSRange? {
        let length = lookup.utf16.count
        guard range.location >= 0, range.location <= length, range.length >= 0,
              range.length <= length - range.location else { return nil }
        if range.length == 0, range.location == length { return NSRange(location: sourceLength, length: 0) }
        guard let first = parts.first(where: { NSLocationInRange(range.location, $0.lookup) }) else { return nil }
        let start: Int
        if first.linear { start = first.source.location + range.location - first.lookup.location }
        else if range.location == first.lookup.location { start = first.source.location }
        else { return nil }
        if range.length == 0 { return NSRange(location: start, length: 0) }
        guard let last = parts.first(where: { NSLocationInRange(range.upperBound - 1, $0.lookup) }) else { return nil }
        let end: Int
        if last.linear { end = last.source.location + range.upperBound - last.lookup.location }
        else if range.upperBound == last.lookup.upperBound { end = last.source.upperBound }
        else { return nil }
        return NSRange(location: start, length: end - start)
    }
}
