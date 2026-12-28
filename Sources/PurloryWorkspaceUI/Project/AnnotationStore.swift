import Foundation
import PurloryFoundation

struct WriterAnnotation: Codable, Equatable, Identifiable {
    let id: UUID
    let quote: String
    var body: String
    var location: Int
    let length: Int
    var line: Int
    var detached: Bool
    var prefix: String?
    var suffix: String?
    var createdAt: Date?
    var updatedAt: Date?
    var range: NSRange {
        NSRange(location: location, length: length)
    }

    mutating func locate(_ range: NSRange, in source: String) {
        location = range.location
        let text = source as NSString
        line = 1 + text.substring(to: location).utf8.lazy.filter { $0 == 10 }.count
        prefix = String(text.substring(to: location).suffix(32))
        suffix = String(text.substring(from: range.upperBound).prefix(32))
        detached = false
    }

    func matches(_ text: NSString) -> Bool {
        location >= 0 && location <= text.length && length > 0 && length <= 2048 && length == quote.utf16
            .count && length <= text.length - location &&
            text.substring(with: range).utf16.elementsEqual(quote.utf16)
    }
}

struct AnnotationStore: Codable, Equatable {
    let version: Int
    let document: UUID
    var notes: [WriterAnnotation]

    static func key(_ id: WritingDocumentID) -> String {
        "annotations-\(id.rawValue.uuidString).json"
    }

    static func read(_ data: Data?, for id: WritingDocumentID) throws -> Self {
        guard let data else { return Self(version: 1, document: id.rawValue, notes: []) }
        // Refuse unsupported extensions so a write cannot silently strip a newer writer's fields.
        let fields: Set<String> = [
            "id",
            "quote",
            "body",
            "location",
            "length",
            "line",
            "detached",
            "prefix",
            "suffix",
            "createdAt",
            "updatedAt"
        ]
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys) == ["version", "document", "notes"],
              let records = object["notes"] as? [[String: Any]],
              records.allSatisfy({ Set($0.keys).isSubset(of: fields) }) else {
            throw ProjectSessionError.staleRuntime
        }
        let file = try JSONDecoder().decode(Self.self, from: data)
        guard file.version == 1, file.document == id.rawValue,
              Set(file.notes.map(\.id)).count == file.notes.count,
              file.notes.allSatisfy({ $0.location >= 0 && $0.length > 0 && $0.length <= 2048 &&
                      $0.length == $0.quote.utf16.count && $0.location <= Int.max - $0.length })
        else { throw ProjectSessionError.staleRuntime }
        return file
    }

    /// Transform unchanged text around the edited interval. Never pick the first of repeated quotes.
    static func rebase(_ project: inout WritingProject, index: Int, to source: DocumentSource) -> Bool {
        let doc = project.documents[index]
        let name = key(doc.id)
        guard let data = project.userData[name], var file = try? read(data, for: doc.id),
              !file.notes.isEmpty else { return false }
        let previous = file.notes
        if let replaced = source.replacementRange(since: doc.source),
           let removed = try? doc.source.substring(in: replaced),
           let inserted = try? source.substring(in: NSRange(location: replaced.location,
                                                            length: replaced.length + source.utf16Length - doc.source
                                                                .utf16Length)) {
            // Only the changed piece is scanned. The editor codec may replace a complete line.
            let old = removed as NSString, new = inserted as NSString
            var start = 0, end = 0
            let shortest = min(old.length, new.length)
            while start < shortest, old.character(at: start) == new.character(at: start) {
                start += 1
            }
            while end < shortest - start,
                  old.character(at: old.length - 1 - end) == new.character(at: new.length - 1 - end) {
                end += 1
            }
            let delta = new.length - old.length
            let lines = inserted.utf8.lazy.filter { $0 == 10 }.count - removed.utf8.lazy.filter { $0 == 10 }.count
            for i in file.notes.indices {
                var note = file.notes[i]
                if !note.detached {
                    guard note.range.upperBound <= doc.source.utf16Length,
                          note.line >= 1, note.line <= doc.source.newlineCount + 1 else {
                        file.notes[i].detached = true
                        continue
                    }
                    if note.location >= replaced.upperBound - end {
                        note.location += delta
                        note.line = max(1, note.line + lines)
                    } else if note.range.upperBound > replaced.location + start {
                        note.detached = true
                    }
                }
                if note.detached, delta <= 0 { file.notes[i] = note
                    continue
                }
                if !note.detached, note.range.upperBound < replaced.location - 64 { continue }
                guard note.range.upperBound <= source.utf16Length else {
                    file.notes[i].detached = true
                    continue
                }
                let text = try? source.substring(in: note.range)
                if text?.utf16.elementsEqual(note.quote.utf16) == true {
                    let a = max(0, note.location - 64)
                    let prefix = String(source.clampedSlice(in: NSRange(location: a, length: note.location - a))
                        .suffix(32))
                    let suffix = String(source.clampedSlice(in: NSRange(location: note.range.upperBound, length: 64))
                        .prefix(32))
                    if !note.detached || (prefix == note.prefix && suffix == note.suffix) {
                        if note.detached {
                            note.line = 1 + source.clampedSlice(in: NSRange(location: 0, length: note.location)).utf8
                                .lazy.filter { $0 == 10 }.count
                        }
                        note.detached = false
                        note.prefix = prefix
                        note.suffix = suffix
                    }
                } else { note.detached = true }
                file.notes[i] = note
            }
        } else {
            // External snapshots have no verified edit interval. Only unambiguous original evidence can move.
            let before = doc.body, after = source.string
            if before.utf16.elementsEqual(after.utf16) { return false }
            for i in file.notes.indices {
                var note = file.notes[i]
                let prior = SourceAnchor.uniqueOriginalRange(for: note.quote, in: before,
                                                             within: NSRange(
                                                                 location: 0,
                                                                 length: doc.source.utf16Length
                                                             ))
                if !note.detached, prior == note.range,
                   let moved = SourceAnchor.uniqueOriginalRange(for: note.quote, in: after,
                                                                within: NSRange(
                                                                    location: 0,
                                                                    length: source.utf16Length
                                                                )) {
                    note.locate(moved, in: after)
                } else if note.detached, note.matches(after as NSString),
                          let prefix = note.prefix, let suffix = note.suffix,
                          (after as NSString).substring(to: note.location).hasSuffix(prefix),
                          (after as NSString).substring(from: note.range.upperBound).hasPrefix(suffix) {
                    note.locate(note.range, in: after)
                } else { note.detached = true }
                file.notes[i] = note
            }
        }
        guard previous != file.notes, let updated = try? JSONEncoder().encode(file) else { return false }
        project.userData[name] = updated
        return true
    }
}

extension ProjectSession {
    func saveAnnotation(_ note: WriterAnnotation, replacing previous: WriterAnnotation?,
                        identity: ProjectRuntimeIdentity, deleting: Bool = false) throws {
        let key = identity.key
        let name = AnnotationStore.key(key.documentID)
        guard identity == runtimeIdentity, let doc = document(key.documentID),
              !note.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              deleting || note.matches(doc.body as NSString) else { throw ProjectSessionError.staleRuntime }
        var file = try AnnotationStore.read(activeProject?.userData[name], for: key.documentID)
        guard file.notes.first(where: { $0.id == note.id }) == previous else { throw ProjectSessionError.staleRuntime }
        file.notes.removeAll { $0.id == note.id }
        if !deleting {
            var entry = note
            entry.locate(note.range, in: doc.body)
            entry.updatedAt = Date()
            file.notes.append(entry)
        }
        try updateUserData(JSONEncoder().encode(file), for: name, identity: identity)
    }
}
