import CryptoKit
import Darwin
import Foundation
import PurloryFoundation

// MARK: - Vault v2 Git v2 Types

public struct VaultV2GitSnapshotRecord: Equatable, Sendable {
    public let commit: ProjectGitCommitRecord
    public let includedPaths: [String]

    public init(commit: ProjectGitCommitRecord, includedPaths: [String]) {
        self.commit = commit
        self.includedPaths = includedPaths
    }
}

public struct VaultV2GitFileDiff: Equatable, Sendable {
    public let relativePath: String
    public let beforeHash: String
    public let afterHash: String
    public let beforeText: String?
    public let afterText: String?

    public init(
        relativePath: String,
        beforeHash: String,
        afterHash: String,
        beforeText: String?,
        afterText: String?
    ) {
        self.relativePath = relativePath
        self.beforeHash = beforeHash
        self.afterHash = afterHash
        self.beforeText = beforeText
        self.afterText = afterText
    }
}

public struct VaultV2GitDiff: Equatable, Sendable {
    public let baseCommitSHA: String
    public let targetCommitSHA: String?
    public let addedPaths: [String]
    public let deletedPaths: [String]
    public let modifiedFiles: [VaultV2GitFileDiff]

    public init(
        baseCommitSHA: String,
        targetCommitSHA: String?,
        addedPaths: [String],
        deletedPaths: [String],
        modifiedFiles: [VaultV2GitFileDiff]
    ) {
        self.baseCommitSHA = baseCommitSHA
        self.targetCommitSHA = targetCommitSHA
        self.addedPaths = addedPaths
        self.deletedPaths = deletedPaths
        self.modifiedFiles = modifiedFiles
    }

    public var isEmpty: Bool {
        addedPaths.isEmpty && deletedPaths.isEmpty && modifiedFiles.isEmpty
    }
}

public struct VaultV2GitRestoreResult: Equatable, Sendable {
    public let restoredCommitSHA: String
    public let safetySnapshot: VaultV2GitSnapshotRecord?
    public let restoredPaths: [String]
    public let removedPaths: [String]

    public init(
        restoredCommitSHA: String,
        safetySnapshot: VaultV2GitSnapshotRecord?,
        restoredPaths: [String],
        removedPaths: [String]
    ) {
        self.restoredCommitSHA = restoredCommitSHA
        self.safetySnapshot = safetySnapshot
        self.restoredPaths = restoredPaths
        self.removedPaths = removedPaths
    }
}

// MARK: - VaultV2Store Pure-Swift Git v2 & Remote Push API

public extension VaultV2Store {
    /// Commits a per-manuscript version snapshot inside Vault v2's `.git/objects/` and
    /// `.git/refs/heads/manuscripts/<doc-id>/<token>` without creating a working-tree `Manuscripts/`
    /// folder or overwriting `.git/refs/heads/main`.
    func commitManuscriptGitVersion(
        documentID: WritingDocumentID,
        branch: String = "본편",
        message: String,
        text: String,
        parentSHAs: [String] = [],
        timestamp: Date = .now
    ) throws -> ProjectGitCommitRecord {
        let currentManifest = try manifest()
        guard let doc = currentManifest.documents.first(where: { $0.id == documentID }),
              doc.kind == .manuscript else {
            throw ProjectStoreError.invalidManifest
        }
        return try VaultV2GitRepository.withVaultFileLock(at: vaultRoot, files: files) {
            try VaultV2GitRepository.ensureVaultInitialized(at: vaultRoot, files: files)
            return try ProjectGitRepository.commitManuscript(
                at: vaultRoot,
                documentID: documentID,
                branch: branch,
                message: message,
                text: text,
                parentSHAs: parentSHAs,
                timestamp: timestamp,
                writeWorkingTreeMirror: false,
                updateMainRef: false,
                initializeRepository: false,
                files: files
            )
        }
    }

    /// Reads the exact UTF-8 prose stored in a Vault v2 manuscript Git version commit.
    func readManuscriptGitBlob(
        commitSHA: String,
        documentID: WritingDocumentID
    ) throws -> String {
        try VaultV2GitRepository.withVaultFileLock(at: vaultRoot, files: files) {
            try ProjectGitRepository.readBlobText(
                at: vaultRoot,
                commitSHA: commitSHA,
                documentID: documentID,
                files: files
            )
        }
    }

    /// Captures a Git v2 commit of all durable Vault v2 `.md` documents and durable `.purlory/` metadata,
    /// strictly excluding derived intelligence (`.purlory/knowledge.sqlite3*`, `.purlory/cache/`),
    /// `.purlory/.vault.lock`, `.purlory/sync/`, and `.git/`.
    @discardableResult
    func createVaultGitSnapshot(
        branch: String = "main",
        message: String = "",
        parentSHAs: [String] = [],
        timestamp: Date = .now
    ) throws -> VaultV2GitSnapshotRecord {
        try VaultV2GitRepository.withVaultFileLock(at: vaultRoot, files: files) {
            try VaultV2GitRepository.commitVaultSnapshot(
                at: vaultRoot,
                branch: branch,
                message: message,
                parentSHAs: parentSHAs,
                timestamp: timestamp,
                files: files
            )
        }
    }

    /// Walks Git v2 commit history newest-first along `branch`.
    func listVaultGitSnapshots(
        branch: String = "main",
        limit: Int = 50
    ) throws -> [ProjectGitCommitRecord] {
        try VaultV2GitRepository.withVaultFileLock(at: vaultRoot, files: files) {
            try VaultV2GitRepository.listCommits(
                at: vaultRoot,
                branch: branch,
                limit: limit,
                files: files
            )
        }
    }

    /// Reads all durable files stored in a Git v2 snapshot commit (`relativePath -> Data`).
    func readVaultGitSnapshotFiles(commitSHA: String) throws -> [String: Data] {
        try VaultV2GitRepository.withVaultFileLock(at: vaultRoot, files: files) {
            try VaultV2GitRepository.readCommitFiles(
                at: vaultRoot,
                commitSHA: commitSHA,
                files: files
            )
        }
    }

    /// Computes a deterministic file-level diff between two Git v2 snapshot commits.
    func diffVaultGitSnapshots(
        from baseCommitSHA: String,
        to targetCommitSHA: String
    ) throws -> VaultV2GitDiff {
        try VaultV2GitRepository.withVaultFileLock(at: vaultRoot, files: files) {
            let baseFiles = try VaultV2GitRepository.readCommitFiles(
                at: vaultRoot,
                commitSHA: baseCommitSHA,
                files: files
            )
            let targetFiles = try VaultV2GitRepository.readCommitFiles(
                at: vaultRoot,
                commitSHA: targetCommitSHA,
                files: files
            )
            return VaultV2GitRepository.computeDiff(
                baseCommitSHA: baseCommitSHA,
                targetCommitSHA: targetCommitSHA,
                baseFiles: baseFiles,
                targetFiles: targetFiles
            )
        }
    }

    /// Computes a diff between a saved Git v2 snapshot commit and the current durable Vault v2 working tree.
    func diffWorkingTreeAgainstGitSnapshot(commitSHA: String) throws -> VaultV2GitDiff {
        try VaultV2GitRepository.withVaultFileLock(at: vaultRoot, files: files) {
            let baseFiles = try VaultV2GitRepository.readCommitFiles(
                at: vaultRoot,
                commitSHA: commitSHA,
                files: files
            )
            let currentFiles = try VaultV2GitRepository.scanDurableVaultFiles(at: vaultRoot, files: files)
            return VaultV2GitRepository.computeDiff(
                baseCommitSHA: commitSHA,
                targetCommitSHA: nil,
                baseFiles: baseFiles,
                targetFiles: currentFiles
            )
        }
    }

    /// Restores durable `.md` and `.purlory/` files from `commitSHA` without touching derived caches,
    /// SQLite databases, lock files, sync state, or `.git/` history.
    @discardableResult
    func restoreVaultGitSnapshot(
        commitSHA: String,
        createSafetySnapshotFirst: Bool = true,
        branch: String = "main",
        timestamp: Date = .now
    ) throws -> VaultV2GitRestoreResult {
        let result = try VaultV2GitRepository.withVaultFileLock(at: vaultRoot, files: files) {
            try VaultV2GitRepository.restoreSnapshot(
                at: vaultRoot,
                commitSHA: commitSHA,
                createSafetySnapshotFirst: createSafetySnapshotFirst,
                branch: branch,
                timestamp: timestamp,
                files: files
            )
        }
        // Verify restored vault integrity strictly after releasing the POSIX flock.
        _ = try loadStrict()
        return result
    }

    /// Verifies remote HTTPS URL and credentials via read-only Git ref discovery.
    func testGitRemoteConnection(
        config: ProjectGitRemoteConfig,
        credentials: ProjectGitRemoteCredentials,
        transport: any ProjectGitHTTPTransport = URLSessionGitHTTPTransport()
    ) async throws -> ProjectGitRemoteConnectionStatus {
        try Task.checkCancellation()
        let validated = try config.validated()
        let trimmedToken = credentials.token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else {
            throw ProjectGitRemoteError.missingCredentials
        }
        let effectiveCredentials = ProjectGitRemoteCredentials(
            username: credentials.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? validated.username
                : credentials.username,
            token: trimmedToken
        )
        let discovery = try await ProjectGitSmartHTTPClient.discoverReceivePack(
            config: validated,
            credentials: effectiveCredentials,
            transport: transport
        )
        return ProjectGitRemoteConnectionStatus(
            repositoryName: config.displayRepositoryName,
            branch: validated.branch,
            existingBranchSHA: discovery.refs[validated.fullRefName],
            isEmptyRepository: discovery.refs.isEmpty
        )
    }

    /// Pushes Vault v2 durable `.md` documents and durable `.purlory/` metadata to an HTTPS Git remote
    /// via pure-Swift Smart HTTP (`git-receive-pack`) with zero derived cache noise and zero lock held across I/O.
    func pushVaultToGitRemote(
        config: ProjectGitRemoteConfig,
        credentials: ProjectGitRemoteCredentials,
        message: String = "",
        conflictPolicy: ProjectGitPushConflictPolicy = .failIfDiverged,
        timestamp: Date = .now,
        transport: any ProjectGitHTTPTransport = URLSessionGitHTTPTransport()
    ) async throws -> ProjectGitPushResult {
        try Task.checkCancellation()
        let effectiveConfig: ProjectGitRemoteConfig
        switch conflictPolicy {
        case .createBackupBranch(let backupBranch):
            var copy = config
            copy.branch = backupBranch
            effectiveConfig = copy
        case .failIfDiverged, .overwriteRemote:
            effectiveConfig = config
        }
        let validated = try effectiveConfig.validated()
        let trimmedToken = credentials.token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else {
            throw ProjectGitRemoteError.missingCredentials
        }
        let effectiveCredentials = ProjectGitRemoteCredentials(
            username: credentials.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? validated.username
                : credentials.username,
            token: trimmedToken
        )

        // 1. Discover remote refs over HTTPS (outside vault file lock).
        let discovery = try await ProjectGitSmartHTTPClient.discoverReceivePack(
            config: validated,
            credentials: effectiveCredentials,
            transport: transport
        )
        try Task.checkCancellation()

        let zeroSHA = String(repeating: "0", count: 40)
        let remoteOldSHA = discovery.refs[validated.fullRefName]

        enum PreparedPush: Sendable {
            case upToDate(String)
            case push(oldSHA: String, newSHA: String, fileCount: Int, packData: Data)
        }

        // 2. Under short vault lock: check fast-forward safety, build Vault v2 tree/commit, pack Pack v2.
        let prepared: PreparedPush = try VaultV2GitRepository.withVaultFileLock(at: vaultRoot, files: files) {
            try VaultV2GitRepository.ensureVaultInitialized(at: vaultRoot, files: files)
            try ProjectGitRepository.recordRemoteOriginConfig(
                remoteURL: validated.normalizedURLString,
                at: vaultRoot,
                files: files
            )

            let durableFiles = try VaultV2GitRepository.scanDurableVaultFiles(at: vaultRoot, files: files)
            let hasMarkdown = durableFiles.keys.contains { VaultV2Layout.isMarkdownDocumentPath($0) }
            guard hasMarkdown else {
                throw ProjectGitRemoteError.noManuscriptsToPush
            }

            let builtTree = try VaultV2GitRepository.buildVaultTree(
                at: vaultRoot,
                durableFiles: durableFiles,
                files: files
            )

            let parentSHAs: [String]
            let oldSHA: String
            let haveSHAs: [String]

            if let remoteOldSHA {
                let hasLocalBase = ProjectGitRepository.commitObjectExists(
                    sha: remoteOldSHA,
                    at: vaultRoot,
                    files: files
                )
                if hasLocalBase {
                    if let remoteTreeSHA = ProjectGitRepository.readCommitTreeSHA(
                        sha: remoteOldSHA,
                        at: vaultRoot,
                        files: files
                    ), remoteTreeSHA == builtTree.rootTreeSHA {
                        return .upToDate(remoteOldSHA)
                    }
                    parentSHAs = [remoteOldSHA]
                    oldSHA = remoteOldSHA
                    haveSHAs = [remoteOldSHA]
                } else {
                    switch conflictPolicy {
                    case .overwriteRemote:
                        parentSHAs = []
                        oldSHA = remoteOldSHA
                        haveSHAs = []
                    case .failIfDiverged, .createBackupBranch:
                        throw ProjectGitRemoteError.remoteDiverged(branch: validated.branch, remoteSHA: remoteOldSHA)
                    }
                }
            } else {
                parentSHAs = []
                oldSHA = zeroSHA
                haveSHAs = []
            }

            let resolvedMessage = message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "Vault v2 원격 백업"
                : message.trimmingCharacters(in: .whitespacesAndNewlines)

            let snapshot = try VaultV2GitRepository.commitVaultTree(
                at: vaultRoot,
                builtTree: builtTree,
                branch: validated.branch,
                message: resolvedMessage,
                parentSHAs: parentSHAs,
                updateBranchHead: false,
                timestamp: timestamp,
                files: files
            )

            let packData = try ProjectGitRepository.buildPackfile(
                at: vaultRoot,
                wantCommitSHAs: [snapshot.commit.sha],
                haveCommitSHAs: haveSHAs,
                files: files
            )

            return .push(
                oldSHA: oldSHA,
                newSHA: snapshot.commit.sha,
                fileCount: snapshot.includedPaths.count,
                packData: packData
            )
        }

        switch prepared {
        case .upToDate(let existingSHA):
            try VaultV2GitRepository.withVaultFileLock(at: vaultRoot, files: files) {
                try ProjectGitRepository.writeRemoteTrackingRef(
                    branch: validated.branch,
                    commitSHA: existingSHA,
                    at: vaultRoot,
                    files: files
                )
            }
            return .alreadyUpToDate(commitSHA: existingSHA, branch: validated.branch)

        case .push(let oldSHA, let newSHA, let fileCount, let packData):
            // 3. Push Pack v2 over HTTPS (outside vault lock).
            try await ProjectGitSmartHTTPClient.receivePack(
                config: validated,
                credentials: effectiveCredentials,
                oldSHA: oldSHA,
                newSHA: newSHA,
                serverCapabilities: discovery.capabilities,
                packData: packData,
                transport: transport
            )

            // 4. Record remote tracking ref after confirmed remote acceptance.
            try VaultV2GitRepository.withVaultFileLock(at: vaultRoot, files: files) {
                try ProjectGitRepository.writeRemoteTrackingRef(
                    branch: validated.branch,
                    commitSHA: newSHA,
                    at: vaultRoot,
                    files: files
                )
            }
            return .pushed(commitSHA: newSHA, fileCount: fileCount, branch: validated.branch)
        }
    }
}

// MARK: - Pure-Swift Vault v2 Embedded Git Implementation

package enum VaultV2GitRepository {
    private static let authorName = "Purlory Writer"
    private static let authorEmail = "writer@purlory.local"

    private static let vaultGitignoreContent = """
    .purlory/knowledge.sqlite3
    .purlory/knowledge.sqlite3-wal
    .purlory/knowledge.sqlite3-shm
    .purlory/knowledge.sqlite3-journal
    .purlory/cache/
    .purlory/.vault.lock
    .purlory/previous-project.json
    .purlory/sync/
    .DS_Store
    *.tmp
    *.swp
    *~
    """

    package struct BuiltVaultTree: Sendable {
        package let rootTreeSHA: String
        package let includedPaths: [String]
    }

    package static func withVaultFileLock<T>(
        at vaultRoot: URL,
        files: any ProjectFileSystem,
        _ operation: () throws -> T
    ) throws -> T {
        try Task.checkCancellation()
        try VaultV2PathSafety.rejectSymlink(vaultRoot)
        try files.createDirectory(at: vaultRoot)
        let sidecarDir = try VaultV2PathSafety.checked(VaultV2Layout.sidecarDirectory, under: vaultRoot)
        try files.createDirectory(at: sidecarDir)
        let lockURL = try VaultV2PathSafety.checked(VaultV2Layout.lockRelativePath, under: vaultRoot)
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { flock(descriptor, LOCK_UN) }
        try Task.checkCancellation()
        return try operation()
    }

    package static func ensureVaultInitialized(
        at vaultRoot: URL,
        files: any ProjectFileSystem
    ) throws {
        try VaultV2PathSafety.rejectSymlink(vaultRoot)
        let gitDir = try ProjectPaths.checked(".git", under: vaultRoot)
        let objectsDir = try ProjectPaths.checked(".git/objects", under: vaultRoot)
        let refsHeadsDir = try ProjectPaths.checked(".git/refs/heads", under: vaultRoot)
        let refsTagsDir = try ProjectPaths.checked(".git/refs/tags", under: vaultRoot)
        try files.createDirectory(at: gitDir)
        try files.createDirectory(at: objectsDir)
        try files.createDirectory(at: refsHeadsDir)
        try files.createDirectory(at: refsTagsDir)

        let headURL = try ProjectPaths.checked(".git/HEAD", under: vaultRoot)
        if !files.fileExists(at: headURL) {
            try files.writeAtomically(Data("ref: refs/heads/main\n".utf8), to: headURL)
        }
        let configURL = try ProjectPaths.checked(".git/config", under: vaultRoot)
        if !files.fileExists(at: configURL) {
            let config = """
            [core]
            \trepositoryformatversion = 0
            \tfilemode = true
            \tbare = false
            \tlogallrefupdates = true
            """ + "\n"
            try files.writeAtomically(Data(config.utf8), to: configURL)
        }
        let ignoreURL = try ProjectPaths.checked(".gitignore", under: vaultRoot)
        if !files.fileExists(at: ignoreURL) {
            try files.writeAtomically(Data((vaultGitignoreContent + "\n").utf8), to: ignoreURL)
        }
    }

    /// Scans all durable `.md` documents and durable `.purlory/` records in `vaultRoot`,
    /// rejecting symlinks/path-traversal and strictly excluding derived caches, SQLite, lock, sync state, and `.git/`.
    package static func scanDurableVaultFiles(
        at vaultRoot: URL,
        files: any ProjectFileSystem
    ) throws -> [String: Data] {
        try VaultV2PathSafety.rejectSymlink(vaultRoot)
        var collected: [String: Data] = [:]
        var pendingDirs: [String] = [""]

        while let parent = pendingDirs.popLast() {
            try Task.checkCancellation()
            let folderURL = parent.isEmpty
                ? vaultRoot
                : try VaultV2PathSafety.checked(parent, under: vaultRoot)

            let children: [URL]
            do {
                children = try FileManager.default.contentsOfDirectory(
                    at: folderURL,
                    includingPropertiesForKeys: nil,
                    options: []
                )
            } catch {
                continue
            }

            for child in children {
                try Task.checkCancellation()
                let name = child.lastPathComponent
                let relative = parent.isEmpty ? name : "\(parent)/\(name)"

                if VaultSyncExclusionRules.isExcludedFromGit(relative) {
                    continue
                }

                // Always inspect with lstat first — never follow symbolic links.
                var info = stat()
                guard lstat(child.path, &info) == 0 else { continue }
                let modeType = info.st_mode & S_IFMT
                if modeType == S_IFLNK {
                    throw ProjectStoreError.unsafePath(relative)
                }

                try VaultV2PathSafety.validateRelative(relative)
                _ = try VaultV2PathSafety.checked(relative, under: vaultRoot)

                if modeType == S_IFDIR {
                    // Only descend into non-hidden folders OR `.purlory` durable subdirectories.
                    let lower = relative.lowercased()
                    if lower == ".purlory"
                        || lower == ".purlory/user-data"
                        || lower.hasPrefix(".purlory/user-data/")
                        || lower == ".purlory/assets"
                        || lower.hasPrefix(".purlory/assets/")
                        || lower == ".purlory/trash"
                        || lower.hasPrefix(".purlory/trash/")
                        || !lower.hasPrefix(".purlory/") {
                        pendingDirs.append(relative)
                    }
                } else if modeType == S_IFREG {
                    guard VaultSyncExclusionRules.isDurableVaultPath(relative) else { continue }
                    collected[relative] = try files.read(child)
                }
            }
        }

        return collected
    }

    private final class TreeNode {
        var directories: [String: TreeNode] = [:]
        var files: [String: [UInt8]] = [:]
    }

    /// Writes Git blob and nested canonical tree objects for `durableFiles`.
    package static func buildVaultTree(
        at vaultRoot: URL,
        durableFiles: [String: Data],
        files: any ProjectFileSystem
    ) throws -> BuiltVaultTree {
        try ensureVaultInitialized(at: vaultRoot, files: files)

        let root = TreeNode()
        var included: [String] = []

        for (relativePath, data) in durableFiles.sorted(by: { $0.key < $1.key }) {
            try Task.checkCancellation()
            guard !VaultSyncExclusionRules.isExcludedFromGit(relativePath),
                  VaultSyncExclusionRules.isDurableVaultPath(relativePath) else {
                continue
            }
            let components = relativePath.split(separator: "/").map(String.init)
            guard let leaf = components.last, !leaf.isEmpty else { continue }

            let (_, blobBytes) = try ProjectGitRepository.writeObject(
                type: "blob",
                body: data,
                at: vaultRoot,
                files: files
            )

            var cursor = root
            for dirName in components.dropLast() {
                if let existing = cursor.directories[dirName] {
                    cursor = existing
                } else {
                    let next = TreeNode()
                    cursor.directories[dirName] = next
                    cursor = next
                }
            }
            cursor.files[leaf] = blobBytes
            included.append(relativePath)
        }

        guard !included.isEmpty else {
            throw ProjectGitRemoteError.noManuscriptsToPush
        }

        let (rootSHA, _) = try writeTreeNode(root, at: vaultRoot, files: files)
        return BuiltVaultTree(rootTreeSHA: rootSHA, includedPaths: included.sorted())
    }

    private static func writeTreeNode(
        _ node: TreeNode,
        at vaultRoot: URL,
        files: any ProjectFileSystem
    ) throws -> (String, [UInt8]) {
        struct Entry {
            let mode: String
            let name: String
            let sortKey: String
            let shaBytes: [UInt8]
        }

        var entries: [Entry] = []

        for (dirName, childNode) in node.directories {
            let (_, dirSHA) = try writeTreeNode(childNode, at: vaultRoot, files: files)
            entries.append(Entry(
                mode: "40000",
                name: dirName,
                sortKey: dirName + "/",
                shaBytes: dirSHA
            ))
        }

        for (fileName, blobBytes) in node.files {
            entries.append(Entry(
                mode: "100644",
                name: fileName,
                sortKey: fileName,
                shaBytes: blobBytes
            ))
        }

        // Canonical Git tree ordering: compare directories with trailing `/` in raw UTF-8 byte order.
        entries.sort { lhs, rhs in
            Array(lhs.sortKey.utf8).lexicographicallyPrecedes(Array(rhs.sortKey.utf8))
        }

        var treeBody = Data()
        for entry in entries {
            treeBody.append(contentsOf: "\(entry.mode) \(entry.name)\0".utf8)
            treeBody.append(contentsOf: entry.shaBytes)
        }

        return try ProjectGitRepository.writeObject(
            type: "tree",
            body: treeBody,
            at: vaultRoot,
            files: files
        )
    }

    package static func commitVaultSnapshot(
        at vaultRoot: URL,
        branch: String,
        message: String,
        parentSHAs: [String] = [],
        timestamp: Date = .now,
        files: any ProjectFileSystem
    ) throws -> VaultV2GitSnapshotRecord {
        try ensureVaultInitialized(at: vaultRoot, files: files)
        let durableFiles = try scanDurableVaultFiles(at: vaultRoot, files: files)
        let built = try buildVaultTree(at: vaultRoot, durableFiles: durableFiles, files: files)
        return try commitVaultTree(
            at: vaultRoot,
            builtTree: built,
            branch: branch,
            message: message,
            parentSHAs: parentSHAs,
            updateBranchHead: true,
            timestamp: timestamp,
            files: files
        )
    }

    package static func commitVaultTree(
        at vaultRoot: URL,
        builtTree: BuiltVaultTree,
        branch: String,
        message: String,
        parentSHAs: [String] = [],
        updateBranchHead: Bool = true,
        timestamp: Date = .now,
        files: any ProjectFileSystem
    ) throws -> VaultV2GitSnapshotRecord {
        let validatedBranch = try validateBranchRefName(branch)
        let refRelative = ".git/refs/heads/\(validatedBranch)"
        let refURL = try ProjectPaths.checked(refRelative, under: vaultRoot)

        var resolvedParents: [String] = []
        for parent in parentSHAs where ProjectGitRepository.isValidSHA(parent) && !resolvedParents.contains(parent) {
            if ProjectGitRepository.commitObjectExists(sha: parent, at: vaultRoot, files: files) {
                resolvedParents.append(parent)
            }
        }
        if resolvedParents.isEmpty, updateBranchHead,
           files.fileExists(at: refURL),
           let existing = String(data: try files.read(refURL), encoding: .utf8)?
               .trimmingCharacters(in: .whitespacesAndNewlines),
           ProjectGitRepository.commitObjectExists(sha: existing, at: vaultRoot, files: files) {
            resolvedParents = [existing]
        }

        let unixTime = Int64(timestamp.timeIntervalSince1970)
        let tzOffset = ProjectGitRepository.formatGitTimezoneOffset(for: timestamp)
        let cleanMessage = message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Vault v2 스냅샷"
            : message.trimmingCharacters(in: .whitespacesAndNewlines)

        var lines: [String] = ["tree \(builtTree.rootTreeSHA)"]
        for parent in resolvedParents {
            lines.append("parent \(parent)")
        }
        lines.append("author \(authorName) <\(authorEmail)> \(unixTime) \(tzOffset)")
        lines.append("committer \(authorName) <\(authorEmail)> \(unixTime) \(tzOffset)")
        lines.append("")
        lines.append(cleanMessage)

        let commitBody = Data((lines.joined(separator: "\n") + "\n").utf8)
        let (commitSHA, _) = try ProjectGitRepository.writeObject(
            type: "commit",
            body: commitBody,
            at: vaultRoot,
            files: files
        )

        if updateBranchHead {
            try files.createDirectory(at: refURL.deletingLastPathComponent())
            try files.writeAtomically(Data((commitSHA + "\n").utf8), to: refURL)
            let headURL = try ProjectPaths.checked(".git/HEAD", under: vaultRoot)
            try files.writeAtomically(Data("ref: refs/heads/\(validatedBranch)\n".utf8), to: headURL)
        } else {
            let syncRefURL = try ProjectPaths.checked(".git/refs/heads/remote-sync/\(validatedBranch)", under: vaultRoot)
            try files.createDirectory(at: syncRefURL.deletingLastPathComponent())
            try files.writeAtomically(Data((commitSHA + "\n").utf8), to: syncRefURL)
        }

        let record = ProjectGitCommitRecord(
            sha: commitSHA,
            treeSHA: builtTree.rootTreeSHA,
            parentSHAs: resolvedParents,
            branch: validatedBranch,
            message: cleanMessage,
            timestamp: unixTime
        )
        return VaultV2GitSnapshotRecord(commit: record, includedPaths: builtTree.includedPaths)
    }

    package static func listCommits(
        at vaultRoot: URL,
        branch: String,
        limit: Int,
        files: any ProjectFileSystem
    ) throws -> [ProjectGitCommitRecord] {
        guard limit > 0 else { return [] }
        let validatedBranch = try validateBranchRefName(branch)
        let refURL = try ProjectPaths.checked(".git/refs/heads/\(validatedBranch)", under: vaultRoot)
        guard files.fileExists(at: refURL),
              let headSHA = String(data: try files.read(refURL), encoding: .utf8)?
                  .trimmingCharacters(in: .whitespacesAndNewlines),
              ProjectGitRepository.isValidSHA(headSHA) else {
            return []
        }

        var records: [ProjectGitCommitRecord] = []
        var visited = Set<String>()
        var current: String? = headSHA

        while let sha = current, records.count < limit, visited.insert(sha).inserted {
            try Task.checkCancellation()
            let (type, body) = try ProjectGitRepository.readObject(sha: sha, at: vaultRoot, files: files)
            guard type == "commit", let parsed = parseCommit(sha: sha, branch: validatedBranch, body: body) else {
                break
            }
            records.append(parsed)
            current = parsed.parentSHAs.first
        }

        return records
    }

    package static func readCommitFiles(
        at vaultRoot: URL,
        commitSHA: String,
        files: any ProjectFileSystem
    ) throws -> [String: Data] {
        guard ProjectGitRepository.isValidSHA(commitSHA) else {
            throw ProjectStoreError.invalidManifest
        }
        guard let rootTreeSHA = ProjectGitRepository.readCommitTreeSHA(
            sha: commitSHA,
            at: vaultRoot,
            files: files
        ) else {
            throw ProjectStoreError.damagedFile(commitSHA)
        }
        var output: [String: Data] = [:]
        try readTreeRecursive(
            treeSHA: rootTreeSHA,
            prefix: "",
            at: vaultRoot,
            files: files,
            output: &output
        )
        return output
    }

    private static func readTreeRecursive(
        treeSHA: String,
        prefix: String,
        at vaultRoot: URL,
        files: any ProjectFileSystem,
        output: inout [String: Data]
    ) throws {
        try Task.checkCancellation()
        let (type, body) = try ProjectGitRepository.readObject(sha: treeSHA, at: vaultRoot, files: files)
        guard type == "tree" else {
            throw ProjectStoreError.damagedFile(treeSHA)
        }

        var index = body.startIndex
        while index < body.endIndex {
            guard let nul = body[index...].firstIndex(of: 0) else {
                throw ProjectStoreError.damagedFile(treeSHA)
            }
            let header = String(data: body[index..<nul], encoding: .utf8) ?? ""
            let shaStart = body.index(after: nul)
            guard body.distance(from: shaStart, to: body.endIndex) >= 20 else {
                throw ProjectStoreError.damagedFile(treeSHA)
            }
            let shaEnd = body.index(shaStart, offsetBy: 20)
            let entrySHA = body[shaStart..<shaEnd].map { String(format: "%02x", $0) }.joined()
            index = shaEnd

            guard let space = header.firstIndex(of: " ") else {
                throw ProjectStoreError.damagedFile(treeSHA)
            }
            let mode = String(header[..<space])
            let name = String(header[header.index(after: space)...])
            let relative = prefix.isEmpty ? name : "\(prefix)/\(name)"

            if mode == "40000" || mode == "040000" {
                try readTreeRecursive(
                    treeSHA: entrySHA,
                    prefix: relative,
                    at: vaultRoot,
                    files: files,
                    output: &output
                )
            } else {
                let (blobType, blobBody) = try ProjectGitRepository.readObject(
                    sha: entrySHA,
                    at: vaultRoot,
                    files: files
                )
                guard blobType == "blob" else {
                    throw ProjectStoreError.damagedFile(entrySHA)
                }
                output[relative] = blobBody
            }
        }
    }

    package static func computeDiff(
        baseCommitSHA: String,
        targetCommitSHA: String?,
        baseFiles: [String: Data],
        targetFiles: [String: Data]
    ) -> VaultV2GitDiff {
        let baseKeys = Set(baseFiles.keys)
        let targetKeys = Set(targetFiles.keys)

        let added = Array(targetKeys.subtracting(baseKeys)).sorted()
        let deleted = Array(baseKeys.subtracting(targetKeys)).sorted()

        var modified: [VaultV2GitFileDiff] = []
        for path in baseKeys.intersection(targetKeys).sorted() {
            guard let before = baseFiles[path], let after = targetFiles[path], before != after else {
                continue
            }
            let isMarkdown = path.lowercased().hasSuffix(".md")
            modified.append(VaultV2GitFileDiff(
                relativePath: path,
                beforeHash: ProjectDigest.hash(before),
                afterHash: ProjectDigest.hash(after),
                beforeText: isMarkdown ? String(data: before, encoding: .utf8) : nil,
                afterText: isMarkdown ? String(data: after, encoding: .utf8) : nil
            ))
        }

        return VaultV2GitDiff(
            baseCommitSHA: baseCommitSHA,
            targetCommitSHA: targetCommitSHA,
            addedPaths: added,
            deletedPaths: deleted,
            modifiedFiles: modified
        )
    }

    package static func restoreSnapshot(
        at vaultRoot: URL,
        commitSHA: String,
        createSafetySnapshotFirst: Bool,
        branch: String,
        timestamp: Date,
        files: any ProjectFileSystem
    ) throws -> VaultV2GitRestoreResult {
        let targetFiles = try readCommitFiles(at: vaultRoot, commitSHA: commitSHA, files: files)
        guard targetFiles[VaultV2Layout.manifestRelativePath] != nil else {
            throw VaultSyncPolicyError.missingVaultManifest
        }

        // Validate every path in the snapshot before mutating anything on disk.
        for path in targetFiles.keys {
            try VaultV2PathSafety.validateRelative(path)
            guard !VaultSyncExclusionRules.isExcludedFromGit(path),
                  VaultSyncExclusionRules.isDurableVaultPath(path) else {
                throw VaultSyncPolicyError.excludedSyncPath(path)
            }
            _ = try VaultV2PathSafety.checked(path, under: vaultRoot)
        }

        let currentDurable = try scanDurableVaultFiles(at: vaultRoot, files: files)

        var safety: VaultV2GitSnapshotRecord?
        if createSafetySnapshotFirst && !currentDurable.isEmpty {
            safety = try commitVaultSnapshot(
                at: vaultRoot,
                branch: branch,
                message: "복원 전 자동 안전 스냅샷",
                timestamp: timestamp,
                files: files
            )
        }

        // Write restored durable files atomically (manifest last for consistency).
        var restoredPaths: [String] = []
        for (path, data) in targetFiles.sorted(by: { $0.key < $1.key })
        where path != VaultV2Layout.manifestRelativePath {
            let destURL = try VaultV2PathSafety.checked(path, under: vaultRoot)
            try files.createDirectory(at: destURL.deletingLastPathComponent())
            try files.writeAtomically(data, to: destURL)
            restoredPaths.append(path)
        }
        if let manifestData = targetFiles[VaultV2Layout.manifestRelativePath] {
            let manifestURL = try VaultV2PathSafety.checked(VaultV2Layout.manifestRelativePath, under: vaultRoot)
            try files.createDirectory(at: manifestURL.deletingLastPathComponent())
            try files.writeAtomically(manifestData, to: manifestURL)
            restoredPaths.append(VaultV2Layout.manifestRelativePath)
        }

        // Remove durable files not present in target snapshot (never touching derived caches, lock, sync, or .git).
        let targetSet = Set(targetFiles.keys)
        var removedPaths: [String] = []
        for existingPath in currentDurable.keys.sorted() where !targetSet.contains(existingPath) {
            guard !VaultSyncExclusionRules.isExcludedFromGit(existingPath),
                  VaultSyncExclusionRules.isDurableVaultPath(existingPath) else {
                continue
            }
            let obsoleteURL = try VaultV2PathSafety.checked(existingPath, under: vaultRoot)
            if FileManager.default.fileExists(atPath: obsoleteURL.path) {
                try FileManager.default.removeItem(at: obsoleteURL)
                removedPaths.append(existingPath)
            }
        }

        return VaultV2GitRestoreResult(
            restoredCommitSHA: commitSHA,
            safetySnapshot: safety,
            restoredPaths: restoredPaths.sorted(),
            removedPaths: removedPaths
        )
    }

    private static func validateBranchRefName(_ branch: String) throws -> String {
        let trimmed = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 128,
              !trimmed.hasPrefix("/"), !trimmed.hasSuffix("/"),
              !trimmed.hasPrefix("."), !trimmed.hasSuffix("."),
              !trimmed.hasPrefix("-"), !trimmed.hasSuffix(".lock"),
              !trimmed.contains(".."), !trimmed.contains("//"),
              !trimmed.contains("@{"), trimmed != "@" else {
            throw ProjectGitRemoteError.invalidBranchName
        }
        return trimmed
    }

    private static func parseCommit(
        sha: String,
        branch: String,
        body: Data
    ) -> ProjectGitCommitRecord? {
        guard let text = String(data: body, encoding: .utf8) else { return nil }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var treeSHA: String?
        var parents: [String] = []
        var timestamp: Int64 = 0
        var messageStartIndex: Int?

        for (index, line) in lines.enumerated() {
            if line.isEmpty {
                messageStartIndex = index + 1
                break
            }
            if line.hasPrefix("tree ") {
                treeSHA = String(line.dropFirst("tree ".count))
            } else if line.hasPrefix("parent ") {
                parents.append(String(line.dropFirst("parent ".count)))
            } else if line.hasPrefix("committer ") || (timestamp == 0 && line.hasPrefix("author ")) {
                let tokens = line.split(separator: " ")
                if tokens.count >= 2, let parsed = Int64(tokens[tokens.count - 2]) {
                    timestamp = parsed
                }
            }
        }
        guard let resolvedTreeSHA = treeSHA else { return nil }
        let message: String
        if let start = messageStartIndex, start < lines.count {
            message = lines[start...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            message = ""
        }
        return ProjectGitCommitRecord(
            sha: sha,
            treeSHA: resolvedTreeSHA,
            parentSHAs: parents,
            branch: branch,
            message: message,
            timestamp: timestamp
        )
    }
}
