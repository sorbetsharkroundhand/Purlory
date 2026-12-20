import Foundation
import PurloryKoreanBackend

/// Shared lazy Kiwi lemmatizer for project search indexing and query normalization.
/// Never runs on the foreground typing or Ghost prediction hot paths.
package actor KoreanSearchTokenizer {
    package static let shared = KoreanSearchTokenizer()

    private let resourcesURL: URL?
    private var worker: KoreanNativeWorker?
    private var morphology: KoreanMorphology?
    private var thermalOrLowPowerPaused = false

    package init(resourcesURL: URL? = KoreanNativeWorker.bundledResourcesURL) {
        self.resourcesURL = resourcesURL
    }

    package func setThermalOrLowPowerPaused(_ paused: Bool) {
        thermalOrLowPowerPaused = paused
    }

    package func releaseMemory() async {
        morphology = nil
        if let worker {
            self.worker = nil
            await worker.release()
        }
    }

    /// Tokenizes arbitrary-length text into normalized Korean/multilingual search lemmas
    /// with exact original UTF-16 surface ranges. Non-Hangul text uses fast Unicode tokenization
    /// directly so English/symbol-only documents never incur Kiwi model initialization.
    package func tokenize(_ text: String, respectEnergyPolicy: Bool = false) async throws -> [KoreanLemmaToken] {
        try Task.checkCancellation()
        guard !text.isEmpty else { return [] }
        guard Self.containsHangul(text) else {
            return Self.fallbackTokens(in: text)
        }
        if respectEnergyPolicy, isEnergyConstrained() {
            return Self.fallbackTokens(in: text)
        }
        guard let engine = ensureMorphology() else {
            return Self.fallbackTokens(in: text)
        }
        do {
            let tokens = try await engine.lemmatizeForSearch(text)
            try Task.checkCancellation()
            return tokens
        } catch is CancellationError {
            throw CancellationError()
        } catch KoreanNativeError.cancelled {
            throw CancellationError()
        } catch {
            return Self.fallbackTokens(in: text)
        }
    }

    /// Space-delimited lemma stream preserving term frequencies for SQLite FTS5 `unicode61` + `bm25()`.
    package static func indexText(from tokens: [KoreanLemmaToken]) -> String {
        guard !tokens.isEmpty else { return "" }
        return tokens.map(\.lemma).joined(separator: " ")
    }

    /// Extracts canonical query lemmas for a single unquoted search term.
    package func queryLemmas(for term: String) async throws -> [String] {
        try Task.checkCancellation()
        let cleaned = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return [] }
        let tokens = try await tokenize(cleaned, respectEnergyPolicy: false)
        if tokens.isEmpty {
            return [cleaned.precomposedStringWithCanonicalMapping.lowercased()]
        }
        // If a single term contains a fused compound predicate (e.g. 공부했다 -> 공부 + 공부하다),
        // prefer the fused predicate lemma so searching "공부했다" recalls "공부하다/공부하고" cleanly.
        let compounds = tokens.filter(\.isCompoundPredicate)
        let selected: [KoreanLemmaToken]
        if !compounds.isEmpty {
            let compoundRanges = compounds.map(\.range.nsRange)
            selected = tokens.filter { token in
                token.isCompoundPredicate || !compoundRanges
                    .contains { NSIntersectionRange($0, token.range.nsRange).length > 0 }
            }
        } else {
            selected = tokens
        }
        var seen: Set<String> = []
        var lemmas: [String] = []
        for token in selected where seen.insert(token.lemma).inserted {
            lemmas.append(token.lemma)
        }
        return lemmas
    }

    private func isEnergyConstrained() -> Bool {
        if thermalOrLowPowerPaused { return true }
        let process = ProcessInfo.processInfo
        return process.isLowPowerModeEnabled
            || process.thermalState == .serious
            || process.thermalState == .critical
    }

    private func ensureMorphology() -> KoreanMorphology? {
        if let morphology { return morphology }
        guard let resourcesURL else { return nil }
        let createdWorker = KoreanNativeWorker(resources: resourcesURL)
        let createdMorphology = KoreanMorphology(worker: createdWorker)
        worker = createdWorker
        morphology = createdMorphology
        return createdMorphology
    }

    package static func containsHangul(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            let v = scalar.value
            return (0xAC00 ... 0xD7A3).contains(v)
                || (0x1100 ... 0x11FF).contains(v)
                || (0x3130 ... 0x318F).contains(v)
                || (0xA960 ... 0xA97F).contains(v)
                || (0xD7B0 ... 0xD7FF).contains(v)
        }
    }

    /// Deterministic whitespace/punctuation fallback when Kiwi is unavailable or energy-paused.
    package static func fallbackTokens(in text: String) -> [KoreanLemmaToken] {
        guard !text.isEmpty else { return [] }
        let ns = text as NSString
        var output: [KoreanLemmaToken] = []
        var tokenStart: Int?
        var index = 0
        while index < ns.length {
            let range = ns.rangeOfComposedCharacterSequence(at: index)
            let piece = ns.substring(with: range)
            let isWordChar = piece.unicodeScalars.contains {
                CharacterSet.alphanumerics.contains($0)
            }
            if isWordChar {
                if tokenStart == nil { tokenStart = range.location }
            } else if let start = tokenStart {
                let wordRange = NSRange(location: start, length: range.location - start)
                let surface = ns.substring(with: wordRange)
                output.append(KoreanLemmaToken(
                    lemma: surface.precomposedStringWithCanonicalMapping.lowercased(),
                    surface: surface,
                    baseTag: "FALLBACK",
                    range: WritingDiagnosticRange(wordRange)
                ))
                tokenStart = nil
            }
            index = NSMaxRange(range)
        }
        if let start = tokenStart {
            let wordRange = NSRange(location: start, length: ns.length - start)
            let surface = ns.substring(with: wordRange)
            output.append(KoreanLemmaToken(
                lemma: surface.precomposedStringWithCanonicalMapping.lowercased(),
                surface: surface,
                baseTag: "FALLBACK",
                range: WritingDiagnosticRange(wordRange)
            ))
        }
        return output
    }
}
