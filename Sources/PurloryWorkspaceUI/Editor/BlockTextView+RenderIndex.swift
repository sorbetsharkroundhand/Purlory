import AppKit
import PurloryDocumentEngine

extension BlockTextView {
    func invalidateMediaIndex() {
        mediaState.paragraphIndex = nil
        mediaState.pendingMathBodyInsertion = nil
        mediaState.lastSelectionRange = nil
        mediaState.lastRefreshKey = nil
        mediaState.dirtyRanges = [NSRange(location: 0, length: textStorage?.length ?? 0)]
    }

    func ensureMediaIndex() {
        guard let storage = textStorage else { return }
        if storage.delegate == nil { storage.delegate = self }
        if mediaState.paragraphIndex?.utf16Length != storage.length {
            mediaState.paragraphIndex = ParagraphRenderIndex(records: mediaRecords(in: NSRange(
                location: 0,
                length: storage.length
            )))
            mediaState.indexBuildCount += 1
            mediaState.dirtyRanges = [NSRange(location: 0, length: storage.length)]
        }
    }

    func indexedMediaParagraphs(in range: NSRange) -> [ParagraphRenderIndex.Paragraph] {
        ensureMediaIndex()
        guard let index = mediaState.paragraphIndex else { return [] }
        let paragraphs = index.paragraphs(in: range)
        if let recorder = inputTraceRecorder {
            recorder.mathWork.rangeVisits += index.lastLookupVisits
            for paragraph in paragraphs where paragraph.record.block == .math {
                recorder.mathWork.examinedRecords += 1
            }
        }
        return paragraphs
    }

    func takeMediaDirtyRanges() -> [NSRange] {
        defer { mediaState.dirtyRanges = [] }
        return mediaState.dirtyRanges
    }

    /// Observe both text and block attributes on the authoritative storage delegate.
    /// Character edits splice the touched paragraphs plus immediate neighbors; style
    /// writes with unchanged block metadata do not dirty the next render again.
    func updateMediaRenderIndex(mask: NSTextStorageEditActions, range edited: NSRange, delta: Int) {
        guard let storage = textStorage, let index = mediaState.paragraphIndex else { return }
        guard index.utf16Length + delta == storage.length,
              edited.location <= index.utf16Length, edited.length >= delta else { invalidateMediaIndex()
            return
        }
        let oldEdit = NSRange(location: edited.location, length: edited.length - delta)
        guard oldEdit.upperBound <= index.utf16Length else { invalidateMediaIndex()
            return
        }
        let touched = index.paragraphs(in: oldEdit)
        var start = touched.first?.range.location ?? 0
        var end = touched.last?.range.upperBound ?? 0
        if start >
            0 { start = index.paragraphs(in: NSRange(location: start - 1, length: 0)).first?.range.location ?? start }
        if end < index
            .utf16Length { end = index.paragraphs(in: NSRange(location: end, length: 0)).first?.range.upperBound ?? end
        }
        let ns = storage.string as NSString
        let postStart = min(start, ns.length), postLength = max(0, min(end - start + delta, ns.length - postStart))
        let newRange = ns.length == 0 ? NSRange(location: 0, length: 0)
            : ns.paragraphRange(for: NSRange(location: postStart, length: postLength))
        guard newRange.length >= delta else { invalidateMediaIndex()
            return
        }
        let oldRange = NSRange(location: newRange.location, length: newRange.length - delta)
        let records = mediaRecords(in: newRange)
        mediaState.lastIndexUpdateParagraphs = records.count
        let charactersChanged = mask.contains(.editedCharacters)
        if !charactersChanged, index.paragraphs(in: oldRange).map(\.record) == records { return }
        guard index.replace(oldRange, with: records), index.utf16Length == ns.length else { invalidateMediaIndex()
            return
        }
        if charactersChanged {
            mediaState.pendingMathBodyInsertion = nil
            if oldEdit.length == 0, delta > 0, let prior = touched.first,
               prior.record.block == .math, prior.record.mid {
                mediaState.pendingMathBodyInsertion = NSRange(
                    location: prior.range.location, length: prior.range.length + delta
                )
            }
            rebaseRenderedMedia(replacing: oldEdit, withLength: edited.length)
            mediaState.dirtyRanges = mediaState.dirtyRanges.map { rebaseMediaRange(
                $0,
                replacing: oldEdit,
                withLength: edited.length
            ) }
        }
        mediaState.dirtyRanges = mergedMediaRanges(mediaState.dirtyRanges + [newRange])
        mediaState.lastRefreshKey = nil
    }

    func writingStatistics(goal: Int = 500) -> WorkspaceWritingStatistics {
        guard let storage = textStorage else {
            return WorkspaceWritingStatistics(characters: 0, paragraphs: 1, goal: goal)
        }
        if mediaState.paragraphIndex?.utf16Length != storage.length {
            ensureMediaIndex()
        }
        if let index = mediaState.paragraphIndex, index.utf16Length == storage.length {
            let newlines = index.newlineCount
            return WorkspaceWritingStatistics(
                characters: max(0, index.utf16Length - newlines),
                paragraphs: max(1, newlines + 1),
                goal: goal
            )
        }
        return WorkspaceWritingStatistics(text: storage.string, goal: goal)
    }

    private func mediaRecords(in range: NSRange) -> [ParagraphRenderIndex.Record] {
        guard let storage = textStorage else { return [] }
        let ns = storage.string as NSString
        var records: [ParagraphRenderIndex.Record] = [], location = range.location
        while location < min(range.upperBound, ns.length) {
            let paragraph = ns.paragraphRange(for: NSRange(location: location, length: 0))
            guard paragraph.upperBound > location else { break }
            let delimiter = storage.attribute(.purloryMathDelim, at: paragraph.location, effectiveRange: nil) as? String
            let hasNewline = paragraph.length > 0 && ns.character(at: paragraph.upperBound - 1) == 0x0A
            records.append(.init(length: paragraph.length, block: blockInfo(in: paragraph).block,
                                 open: delimiter == "open", mid: delimiter == "mid", close: delimiter == "close",
                                 newlines: hasNewline ? 1 : 0))
            location = paragraph.upperBound
        }
        return records
    }

    /// Map an outstanding dirty scope through the next character edit before merging.
    func rebaseMediaRange(_ range: NSRange, replacing edit: NSRange, withLength length: Int) -> NSRange {
        let delta = length - edit.length, total = textStorage?.length ?? 0
        let start: Int = if range.location < edit.location { range.location }
        else if range.location >= edit.upperBound { range.location + delta }
        else { edit.location }
        let end: Int = if range.upperBound <= edit.location { range.upperBound }
        else if range.upperBound >= edit.upperBound { range.upperBound + delta }
        else { edit.location + length }
        let clampedStart = min(max(0, start), total), clampedEnd = min(max(clampedStart, end), total)
        return NSRange(location: clampedStart, length: clampedEnd - clampedStart)
    }

    func mergedMediaRanges(_ ranges: [NSRange]) -> [NSRange] {
        var merged: [NSRange] = []
        for range in ranges.sorted(by: { $0.location < $1.location }) {
            if let last = merged.last, last.upperBound >= range.location {
                merged[merged.count - 1] = NSUnionRange(last, range)
            } else { merged.append(range) }
        }
        return merged
    }
}
