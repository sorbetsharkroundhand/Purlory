import Foundation
import PurloryFoundation

/// Paragraph metadata over UTF-16 lengths. An implicit treap keeps later offsets
/// derived from subtree totals, so an early edit never shifts every later record.
/// Text storage remains authoritative; callers rebuild only for load/recovery.
package final class ParagraphRenderIndex {
    package struct Record: Equatable {
        package init(
            length: Int,
            block: PurloryBlock,
            open: Bool = false,
            mid: Bool = false,
            close: Bool = false,
            newlines: Int = 0
        ) {
            self.length = length
            self.block = block
            self.open = open
            self.mid = mid
            self.close = close
            self.newlines = newlines
        }

        package var length: Int
        package var block: PurloryBlock
        package var open = false
        package var mid = false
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

    /// The broader contiguous region remains available for delimiter repair.
    package func mathRun(containing offset: Int) -> NSRange? {
        mathRange(containing: offset, wholeRun: true)
    }

    /// Unmarked math is standalone, even after an unfinished multiline block.
    /// Each directional walk follows one search path, then visits neighbors in order.
    package func owningMathGroup(containing offset: Int) -> NSRange? {
        mathRange(containing: offset, wholeRun: false)
    }

    private func mathRange(containing offset: Int, wholeRun: Bool) -> NSRange? {
        lastLookupVisits = 0
        guard offset >= 0, offset < utf16Length,
              let current = paragraphs(in: NSRange(location: offset, length: 0)).first,
              current.record.block == .math else { return nil }
        var start = current.range.location, end = current.range.upperBound
        if !wholeRun, !current.record.open, !current.record.mid, !current.record.close {
            return current.range
        }
        if wholeRun || !current.record.open {
            var foundOpen = false
            walk(root, base: 0, boundary: start, backwards: true) { record in
                guard record.block == .math, wholeRun || record.mid || record.open else { return false }
                start -= record.length
                foundOpen = record.open
                return wholeRun || !foundOpen
            }
            if !wholeRun, !foundOpen { return current.range }
        }
        if wholeRun || !current.record.close {
            walk(root, base: 0, boundary: end, backwards: false) { record in
                guard record.block == .math, wholeRun || record.mid || record.close else { return false }
                end += record.length
                return wholeRun || !record.close
            }
        }
        return NSRange(location: start, length: end - start)
    }

    /// Visit predecessors or successors from a paragraph boundary. Returning false
    /// stops the entire traversal, including all pending ancestors.
    @discardableResult
    private func walk(_ node: Node?, base: Int, boundary: Int, backwards: Bool,
                      visit: (Record) -> Bool) -> Bool {
        guard let node else { return true }
        lastLookupVisits += 1
        let start = base + (node.left?.length ?? 0)
        let end = start + node.record.length
        if backwards {
            if end > boundary {
                return walk(node.left, base: base, boundary: boundary, backwards: true, visit: visit)
            }
            return walk(node.right, base: end, boundary: boundary, backwards: true, visit: visit)
                && visit(node.record)
                && walk(node.left, base: base, boundary: boundary, backwards: true, visit: visit)
        }
        if start < boundary {
            return walk(node.right, base: end, boundary: boundary, backwards: false, visit: visit)
        }
        return walk(node.left, base: base, boundary: boundary, backwards: false, visit: visit)
            && visit(node.record)
            && walk(node.right, base: end, boundary: boundary, backwards: false, visit: visit)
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
