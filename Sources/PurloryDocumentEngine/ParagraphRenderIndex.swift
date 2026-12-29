import Foundation
import PurloryFoundation

/// Paragraph metadata over UTF-16 lengths. An implicit treap keeps later offsets
/// derived from subtree totals, so an early edit never shifts every later record.
/// Text storage remains authoritative; callers rebuild only for load/recovery.
package final class ParagraphRenderIndex {
    package struct Record: Equatable {
        package init(length: Int, block: PurloryBlock, open: Bool = false, close: Bool = false, newlines: Int = 0) {
            self.length = length
            self.block = block
            self.open = open
            self.close = close
            self.newlines = newlines
        }

        package var length: Int
        package var block: PurloryBlock
        package var open = false
        package var close = false
        package var newlines = 0
    }

    package struct Paragraph: Equatable {
        package let range: NSRange
        package let record: Record
    }

    private final class Node: DocumentRopeNode {
        let record: Record
        let priority: UInt64
        let left: Node?, right: Node?
        let count: Int, length: Int, newlines: Int
        init(_ record: Record, priority: UInt64, left: Node? = nil, right: Node? = nil) {
            self.record = record
            self.priority = priority
            self.left = left
            self.right = right
            count = 1 + (left?.count ?? 0) + (right?.count ?? 0)
            length = record.length + (left?.length ?? 0) + (right?.length ?? 0)
            newlines = record.newlines + (left?.newlines ?? 0) + (right?.newlines ?? 0)
        }

        func copy(left: Node?, right: Node?) -> Node {
            Node(record, priority: priority, left: left, right: right)
        }
    }

    private var root: Node?
    private var randomState: UInt64 = 0x6D69_6E74_2D72_656E
    package private(set) var lastLookupVisits = 0
    package private(set) var lastMutationVisits = 0
    package var utf16Length: Int {
        root?.length ?? 0
    }

    package var paragraphCount: Int {
        root?.count ?? 0
    }

    package var newlineCount: Int {
        root?.newlines ?? 0
    }

    package init(records: [Record]) {
        for record in records where record.length > 0 {
            root = merge(root, makeNode(record))
        }
        lastMutationVisits = 0
    }

    /// Zero-length queries select the containing paragraph, or the last at EOF.
    package func paragraphs(in range: NSRange) -> [Paragraph] {
        lastLookupVisits = 0
        guard valid(range), utf16Length > 0 else { return [] }
        let start = range.length == 0 ? min(range.location, utf16Length - 1) : range.location
        let end = range.length == 0 ? start + 1 : range.upperBound
        var result: [Paragraph] = []
        collect(root, base: 0, start: start, end: end, into: &result)
        return result
    }

    /// Exact 0-based paragraph rank for a paragraph boundary offset (including `utf16Length`).
    package func paragraphRank(forParagraphAt offset: Int) -> Int? {
        guard offset >= 0, offset <= utf16Length else { return nil }
        return boundaryRank(offset)
    }

    /// Replacement must cover complete indexed paragraphs. Reject stale/non-aligned
    /// assumptions instead of silently corrupting all later media locations.
    @discardableResult
    package func replace(_ range: NSRange, with records: [Record]) -> Bool {
        lastMutationVisits = 0
        guard valid(range), records.allSatisfy({ $0.length > 0 }),
              let first = boundaryRank(range.location), let end = boundaryRank(range.upperBound) else { return false }
        let (before, remaining) = split(root, count: first)
        let (_, after) = split(remaining, count: end - first)
        var replacement: Node?
        for record in records {
            replacement = merge(replacement, makeNode(record))
        }
        root = merge(merge(before, replacement), after)
        return true
    }

    /// A viewport/dirty edge inside math expands through that contiguous run. The
    /// existing delimiter grouping then preserves complete multiline math boundaries.
    package func mathRun(containing offset: Int) -> NSRange? {
        guard offset >= 0, offset < utf16Length,
              let paragraph = paragraphs(in: NSRange(location: offset, length: 0)).first,
              paragraph.record.block == .math else { return nil }
        var start = paragraph.range.location, end = paragraph.range.upperBound
        while start > 0,
              let previous = paragraphs(in: NSRange(location: start - 1, length: 0)).first,
              previous.record.block == .math {
            start = previous.range.location
        }
        while end < utf16Length,
              let next = paragraphs(in: NSRange(location: end, length: 0)).first,
              next.record.block == .math {
            end = next.range.upperBound
        }
        return NSRange(location: start, length: end - start)
    }

    /// Returns the delimiter-bounded display-math span owning `offset` in O(tree depth + group size).
    /// Standalone single-line math paragraphs (`!open && !close` without an enclosing open delimiter)
    /// return their own paragraph range; multiline `open ... close` groups return only that group.
    package func owningMathGroup(containing offset: Int) -> NSRange? {
        lastLookupVisits = 0
        guard offset >= 0, offset < utf16Length else { return nil }
        var totalVisits = 0
        guard let current = paragraph(containing: offset, visits: &totalVisits),
              current.record.block == .math else {
            lastLookupVisits = totalVisits
            return nil
        }

        // Walk backward at most to the nearest opener or non-member boundary.
        var groupStart = current.range.location
        var foundOpen = current.record.open
        if !foundOpen, !current.record.close {
            var probe = current.range.location
            var steps = 0
            while probe > 0, steps < 512,
                  let prev = paragraph(containing: probe - 1, visits: &totalVisits),
                  prev.record.block == .math, !prev.record.close {
                steps += 1
                if prev.record.open {
                    groupStart = prev.range.location
                    foundOpen = true
                    break
                }
                // Stop if prev is a standalone single-line math block unless an opener precedes it.
                groupStart = prev.range.location
                probe = prev.range.location
            }
            if !foundOpen {
                lastLookupVisits = totalVisits
                return current.range
            }
        } else if !foundOpen, current.record.close {
            var probe = current.range.location
            var steps = 0
            while probe > 0, steps < 512,
                  let prev = paragraph(containing: probe - 1, visits: &totalVisits),
                  prev.record.block == .math, !prev.record.close {
                steps += 1
                groupStart = prev.range.location
                if prev.record.open {
                    foundOpen = true
                    break
                }
                probe = prev.range.location
            }
            if !foundOpen {
                lastLookupVisits = totalVisits
                return current.range
            }
        }

        // From confirmed `foundOpen` at `groupStart`, walk forward to matching `close` (or run end if unclosed).
        var groupEnd = current.range.upperBound
        if foundOpen, !current.record.close {
            var probe = current.range.upperBound
            var steps = 0
            while probe < utf16Length, steps < 512,
                  let next = paragraph(containing: probe, visits: &totalVisits),
                  next.record.block == .math {
                if next.record.open { break }
                steps += 1
                groupEnd = next.range.upperBound
                if next.record.close { break }
                probe = next.range.upperBound
            }
        }
        lastLookupVisits = totalVisits
        return NSRange(location: groupStart, length: groupEnd - groupStart)
    }

    private func paragraph(containing offset: Int, visits: inout Int) -> Paragraph? {
        var node = root
        var base = 0
        while let current = node {
            visits += 1
            let leftLen = current.left?.length ?? 0
            if offset < base + leftLen {
                node = current.left
            } else if offset < base + leftLen + current.record.length {
                return Paragraph(
                    range: NSRange(location: base + leftLen, length: current.record.length),
                    record: current.record
                )
            } else {
                base += leftLen + current.record.length
                node = current.right
            }
        }
        return nil
    }

    private func valid(_ range: NSRange) -> Bool {
        range.location >= 0 && range.location <= utf16Length && range.length >= 0
            && range.length <= utf16Length - range.location
    }

    private func makeNode(_ record: Record) -> Node {
        Node(record, priority: DocumentRopeIndex<Node>.nextPriority(&randomState))
    }

    private func boundaryRank(_ offset: Int) -> Int? {
        if offset == utf16Length { return paragraphCount }
        var node = root, remaining = offset, rank = 0
        while let current = node {
            lastMutationVisits += 1
            let leftLength = current.left?.length ?? 0, leftCount = current.left?.count ?? 0
            if remaining < leftLength { node = current.left }
            else if remaining == leftLength { return rank + leftCount }
            else if remaining < leftLength + current.record.length { return nil }
            else {
                remaining -= leftLength + current.record.length
                rank += leftCount + 1
                node = current.right
            }
        }
        return nil
    }

    private func collect(_ node: Node?, base: Int, start: Int, end: Int, into result: inout [Paragraph]) {
        guard let node else { return }
        lastLookupVisits += 1
        guard base < end, base + node.length > start else { return }
        let location = base + (node.left?.length ?? 0)
        collect(node.left, base: base, start: start, end: end, into: &result)
        if location < end, location + node.record.length > start {
            result.append(.init(range: NSRange(location: location, length: node.record.length), record: node.record))
        }
        collect(node.right, base: location + node.record.length, start: start, end: end, into: &result)
    }

    private func split(_ node: Node?, count: Int) -> (Node?, Node?) {
        DocumentRopeIndex<Node>.split(node, count: count, visits: &lastMutationVisits)
    }

    private func merge(_ left: Node?, _ right: Node?) -> Node? {
        DocumentRopeIndex<Node>.merge(left, right, visits: &lastMutationVisits)
    }
}
