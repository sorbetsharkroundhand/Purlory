import Darwin
import Foundation
import PurloryFoundation

/// Export paths are checked before any output and again at the atomic commit boundary.
enum ExportDestination {
    /// Bind approval to the selected path, parent directory and the exact file seen by the panel.
    struct Identity: Equatable {
        let path: String
        let parent: UInt64
        let inode: UInt64?
        let size: UInt64?
        let modified: Date?

        init(_ url: URL) throws {
            let file = try validatedFile(url)
            path = file.path
            let fm = FileManager.default
            let directory = try fm.attributesOfItem(atPath: file.deletingLastPathComponent().path)
            guard let number = directory[.systemFileNumber] as? NSNumber else {
                throw ProjectStoreError.unsafePath(path)
            }
            parent = number.uint64Value
            let attrs = fm.fileExists(atPath: path) ? try fm.attributesOfItem(atPath: path) : [:]
            inode = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value
            size = (attrs[.size] as? NSNumber)?.uint64Value
            modified = attrs[.modificationDate] as? Date
        }

        func validate(_ url: URL) throws {
            guard try Self(url) == self else { throw CocoaError(.fileWriteFileExists) }
        }
    }

    static func validatedFile(_ url: URL) throws -> URL {
        guard url.isFileURL, url.path.hasPrefix("/") else { throw ProjectStoreError.unsafePath(url.path) }
        try ProjectPaths.validateRelative(String(url.path.dropFirst()))
        var components = url.path.split(separator: "/").map(String.init)

        // macOS exposes its temporary directories through these root-owned system aliases.
        // Canonicalize only these exact links, never arbitrary user-selected symlinks.
        if let first = components.first, first == "var" || first == "tmp" {
            let alias = "/" + first
            let attributes = try FileManager.default.attributesOfItem(atPath: alias)
            if attributes[.type] as? FileAttributeType == .typeSymbolicLink,
               (attributes[.ownerAccountID] as? NSNumber)?.intValue == 0,
               try FileManager.default.destinationOfSymbolicLink(atPath: alias) == "private/\(first)" {
                components.insert("private", at: 0)
            }
        }

        var checked = URL(fileURLWithPath: "/", isDirectory: true)
        for (index, component) in components.enumerated() {
            checked.appendPathComponent(component)
            try ProjectPaths.rejectSymlink(checked)
            let isLeaf = index == components.count - 1
            if !isLeaf || FileManager.default.fileExists(atPath: checked.path) {
                let attributes = try FileManager.default.attributesOfItem(atPath: checked.path)
                let expected: FileAttributeType = isLeaf ? .typeRegular : .typeDirectory
                guard attributes[.type] as? FileAttributeType == expected else {
                    throw ProjectStoreError.unsafePath(checked.path)
                }
            }
        }
        return checked
    }

    static func write(_ data: Data, to url: URL, expected: Identity? = nil) throws {
        let destination = try validatedFile(url)
        let staged = sibling(of: destination)
        defer { _ = unlink(staged.path) }
        try data.write(to: staged, options: .withoutOverwriting)
        try commit(stagedFile: staged, to: destination, expected: expected)
    }

    /// Copy a complete archive onto the destination volume before attempting replacement.
    static func replaceCompletedFile(_ source: URL, to url: URL, expected: Identity? = nil) throws {
        let destination = try validatedFile(url)
        let source = try validatedFile(source)
        let staged = sibling(of: destination)
        defer { _ = unlink(staged.path) }
        try FileManager.default.copyItem(at: source, to: staged)
        try commit(stagedFile: staged, to: destination, expected: expected)
    }

    /// POSIX rename is atomic on one volume and never unlinks the old file on failure.
    static func commit(stagedFile: URL, to url: URL, expected: Identity? = nil) throws {
        let destination = try validatedFile(url)
        let staged = try validatedFile(stagedFile)
        guard staged.deletingLastPathComponent() == destination.deletingLastPathComponent(),
              staged != destination else {
            throw ProjectStoreError.unsafePath(staged.path)
        }
        try Task.checkCancellation()
        try expected?.validate(destination)
        guard rename(staged.path, destination.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private static func sibling(of destination: URL) -> URL {
        destination.deletingLastPathComponent().appendingPathComponent(".purlory-export-\(UUID().uuidString).tmp")
    }
}
