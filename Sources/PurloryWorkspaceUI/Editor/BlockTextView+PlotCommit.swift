import AppKit
import PurloryDocumentEngine

extension BlockTextView {
    /// The session checks occurrence, revision and focus synchronously before calling.
    /// Resolve against live storage again, never an equation string or a cached preview offset.
    @discardableResult
    func commitMathPlot(_ directive: String?) -> Bool {
        guard isEditable, !isSourceMode, !isTransforming, !hasMarkedText(), !peerIsComposing,
              selectedRanges.count == 1, window?.attachedSheet == nil,
              peerRegistry?.registeredSession?.isTransitioning != true,
              (delegate as? PurloryBlockEditor.Coordinator)?.canCommitMathPlot(in: self) != false,
              let storage = textStorage else { return false }
        let selection = selectedRange()
        let text = storage.string as NSString
        guard selection.upperBound <= text.length else { return false }
        let paragraph = text.paragraphRange(for: NSRange(location: selection.location, length: 0))
        guard paragraph.length > 0, storageBlockInfo(in: paragraph).block == .math else { return false }
        guard directive?.contains(where: \.isNewline) != true else { return false }
        let block: NSRange
        let multiline = storageMathDelim(in: paragraph) != nil
        if multiline {
            guard let group = mathGroup(containing: paragraph.location) else { return false }
            let last = text.paragraphRange(for: NSRange(location: group.upperBound - 1, length: 0))
            guard storageMathDelim(in: last) == "close", Self.isMultilineMathCloserLine(paragraphContent(last))
            else { return false }
            block = group
        } else {
            block = paragraph
        }
        let raw = paragraphContent(block)
        guard selection.upperBound <= block.location + raw.utf16.count else { return false }
        let source = MathGraphSource.extract(rawSource: raw, isCompleteDisplay: true,
                                             delimiterForm: multiline ? .multiline : .consumed)
        let replacement = NSMutableAttributedString()
        func append(_ line: String, _ role: String) {
            replacement.append(NSAttributedString(string: line, attributes: mathLineAttributes(delim: role)))
        }

        let range: NSRange
        let caret: NSRange
        switch source.status {
        case .invalid, .unsupportedVersion: return false
        case .absent:
            // A later comment may become a duplicate only after adding the first header.
            guard let directive, !source.equationSource.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  case .supported = MathGraphSource.extract(rawSource: directive + "\n" + source.equationSource,
                                                            isCompleteDisplay: true).status else { return false }
            if multiline {
                let first = text.paragraphRange(for: NSRange(location: block.location, length: 0))
                let opener = paragraphContent(first)
                guard Self.isMultilineMathOpenerLine(opener) else { return false }
                let equationStart: Int
                if opener.trimmingCharacters(in: .whitespaces) == "$$" {
                    equationStart = first.upperBound
                    range = NSRange(location: first.upperBound, length: 0)
                    append(directive + "\n", "mid")
                } else {
                    // Split only the attached opener. All later lines stay in the original storage.
                    equationStart = first.location + 2
                    range = first
                    append("$$\n", "open")
                    append(directive + "\n", "mid")
                    append(String(opener.dropFirst(2)) + "\n", "mid")
                }
                let start = max(selection.location, equationStart)
                let offset = replacement.length - range.length
                caret = NSRange(location: start + offset, length: max(0, selection.upperBound - start))
            } else {
                // Single-line delimiters were consumed on load. Recreate them as explicit storage roles.
                range = block
                append("$$\n", "open")
                append(directive + "\n", "mid")
                caret = NSRange(location: selection.location + replacement.length, length: selection.length)
                append(raw + "\n", "mid")
                append(block.length > raw.utf16.count ? "$$\n" : "$$", "close")
            }
        case .supported(let current):
            guard multiline, let header = source.directiveRange else { return false }
            let start = block.location + header.location
            let line = text.paragraphRange(for: NSRange(location: start, length: 0))
            let attached = line.location < start
            guard header.upperBound < raw.utf16.count,
                  text.character(at: start + header.length) == 10 else { return false }
            if let directive {
                guard case .supported(let updated) = MathGraphSource.extract(
                    rawSource: directive, isCompleteDisplay: true
                ).status, updated != current else { return false }
                append(directive, attached ? "open" : "mid")
            }
            // An attached header shares its newline with the opening delimiter.
            range = NSRange(location: start, length: header.length + (directive == nil && !attached ? 1 : 0))
            let equationStart = line.upperBound + replacement.length - range.length
            func remap(_ position: Int) -> Int {
                if position < start { return position }
                return equationStart + max(0, position - line.upperBound)
            }
            let location = remap(selection.location)
            caret = NSRange(location: location, length: remap(selection.upperBound) - location)
        }

        breakUndoCoalescing()
        guard replaceMathRangeAtomically(range, with: replacement, caretAfter: caret,
                                         forceProseAtEmptyTail: false, markHasMarkers: true) else { return false }
        breakUndoCoalescing()
        return true
    }
}
