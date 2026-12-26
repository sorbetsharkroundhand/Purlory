import Foundation
import PurloryFoundation
import PurloryStorage

public func temporaryProjectRoot() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("purlory-project-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

public func projectFixture() -> WritingProject {
    WritingProject(id: WritingProjectID(), title: "글 모음", mode: .general, documents: [
        WritingDocument(
            id: WritingDocumentID(),
            title: "초안",
            body: "원고 고유 문장\r\n\u{1100}\u{1161} 👩🏽‍💻\n![그림](images/a.png)\n$E=mc^2$\n",
            kind: .manuscript
        ),
        WritingDocument(id: WritingDocumentID(), title: "메모", body: " \t\r\n", kind: .note)
    ])
}

public struct FailingProjectFiles: ProjectFileSystem {
    public let fragment: String
    public let real = LocalProjectFileSystem()

    public init(fragment: String) {
        self.fragment = fragment
    }

    public func createDirectory(at url: URL) throws {
        try real.createDirectory(at: url)
    }

    public func read(_ url: URL) throws -> Data {
        try real.read(url)
    }

    public func fileExists(at url: URL) -> Bool {
        real.fileExists(at: url)
    }

    public func writeAtomically(_ data: Data, to url: URL) throws {
        if fragment.hasSuffix("/") ? url.path.contains(fragment) : url.lastPathComponent == fragment {
            throw CocoaError(.fileWriteOutOfSpace)
        }
        try real.writeAtomically(data, to: url)
    }
}

public func directorySnapshot(_ root: URL) throws -> [String: Data] {
    let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])!
    var result: [String: Data] = [:]
    for case let file as URL in enumerator {
        if try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
           file.lastPathComponent != ".store.lock" {
            result[String(file.path.dropFirst(root.path.count + 1))] = try Data(contentsOf: file)
        }
    }
    return result
}

public final class ObservationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    public init() {}

    public var changed: Bool {
        lock.withLock { value }
    }

    public func mark() {
        lock.withLock { value = true }
    }
}

/// Models atomic-write interruption before commit through the production filesystem seam.
/// Staged replacement bytes belong only to the fresh fixture root, never the destination.
public final class ProjectFaultFiles: ProjectFileSystem, @unchecked Sendable {
    public enum Phase: CaseIterable { case beforeWrite, stagedReplacement }
    public enum Failure: Swift.Error, Equatable { case interrupted }
    public struct Hit {
        public let path: String
        public let phase: Phase
        public let stagedBytes: Int

        public init(path: String, phase: Phase, stagedBytes: Int) {
            self.path = path
            self.phase = phase
            self.stagedBytes = stagedBytes
        }
    }

    private let phase: Phase
    private let target: String
    private let real = LocalProjectFileSystem()
    private let lock = NSLock()
    private var recorded: [Hit] = []

    public init(phase: Phase, target: String) {
        self.phase = phase
        self.target = target
    }

    public var hits: [Hit] {
        lock.withLock { recorded }
    }

    public func createDirectory(at url: URL) throws {
        try real.createDirectory(at: url)
    }

    public func read(_ url: URL) throws -> Data {
        try real.read(url)
    }

    public func fileExists(at url: URL) -> Bool {
        real.fileExists(at: url)
    }

    public func writeAtomically(_ data: Data, to url: URL) throws {
        let matches = target.contains("/") ? url.path.contains(target) : url.lastPathComponent == target
        guard matches else { return try real.writeAtomically(data, to: url) }
        var stagedBytes = 0
        if phase == .stagedReplacement {
            let staging = url.deletingLastPathComponent().appendingPathComponent("fault-staged-\(UUID())")
            defer { try? FileManager.default.removeItem(at: staging) }
            let partial = Data(data.prefix(max(1, data.count / 2)))
            try partial.write(to: staging, options: .withoutOverwriting)
            stagedBytes = try Data(contentsOf: staging).count
        }
        lock.withLock { recorded.append(Hit(path: url.path, phase: phase, stagedBytes: stagedBytes)) }
        throw Failure.interrupted
    }
}
