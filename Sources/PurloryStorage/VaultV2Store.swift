import Darwin
import Foundation
import PurloryFoundation

/// Durable storage actor for a plain-text `.md` Vault v2 folder with a `.purlory/` sidecar.
///
/// Design invariants:
/// - Human-readable `.md` files are pure UTF-8 CommonMark (zero injected proprietary metadata).
/// - `.purlory/` holds durable project metadata, identity maps, `userData`, assets, and trash separately
///   from rebuildable derived intelligence (`.purlory/knowledge.sqlite3`, `.purlory/cache/`).
/// - Strict path-traversal and symlink-escape rejection (`ProjectPaths.rejectSymlink`) at every boundary.
/// - Zero Fiction or UI dependencies.
public actor VaultV2Store {
    public nonisolated let vaultRoot: URL
    package let files: any ProjectFileSystem

    private struct SelfWriteRecord {
        let contentHash: String
        let recordedAt: ContinuousClock.Instant
    }

    private var recentSelfWrites: [String: [SelfWriteRecord]] = [:]
    private let selfWriteTTL: Duration = .seconds(10)

    public init(vaultRoot: URL, fileSystem: any ProjectFileSystem = LocalProjectFileSystem()) {
        let standardized = vaultRoot.standardizedFileURL
        if standardized.path == "/" {
            self.vaultRoot = standardized
        } else {
            let canonicalParent = standardized.deletingLastPathComponent().resolvingSymlinksInPath()
            self.vaultRoot = canonicalParent.appendingPathComponent(standardized.lastPathComponent, isDirectory: true)
        }
        files = fileSystem
    }

    // MARK: - Core Save / Load

    @discardableResult
    public func save(
        _ project: WritingProject,
        folderPaths: [WritingDocumentID: String]? = nil,
        importedAssets: [String: Data] = [:],
        legacySource: Data? = nil,
        expectedContentHashes: [WritingDocumentID: String]? = nil,
        allowDocumentRemovalIDs: Set<WritingDocumentID> = [],
        skipOverwriteDocumentIDs: Set<WritingDocumentID> = [],
        syncConflictDrafts: Bool = false
    ) throws -> VaultV2Manifest {
        try withVaultLock(createIfMissing: true) {
            try saveUnlocked(
                project,
                folderPaths: folderPaths,
                importedAssets: importedAssets,
                legacySource: legacySource,
                expectedContentHashes: expectedContentHashes,
                allowDocumentRemovalIDs: allowDocumentRemovalIDs,
                skipOverwriteDocumentIDs: skipOverwriteDocumentIDs,
                syncConflictDrafts: syncConflictDrafts
            )
        }
    }

    public struct PurgeRecoveryRecord: Codable, Sendable, Equatable {
        public let id: UUID
        public let documentID: WritingDocumentID
        public let relativePath: String
        public let expectedContentHash: String
        public let actualContentHash: String
        public let recoveryFileName: String
        public let createdAt: Date
    }

    public struct PurgeRecoveryState: Sendable, Equatable {
        public let documentIDs: Set<WritingDocumentID>
        public let hasOpaqueRecoverySlot: Bool

        public init(documentIDs: Set<WritingDocumentID>, hasOpaqueRecoverySlot: Bool) {
            self.documentIDs = documentIDs
            self.hasOpaqueRecoverySlot = hasOpaqueRecoverySlot
        }
    }

    /// Inspects `.purlory/sync/purge-recovery/` conservatively: checks `record.json` and write-ahead
    /// `intent.json`, and flags any non-empty or corrupt/unreadable slot as an opaque recovery blocker
    /// so sync never propagates a remote document deletion until recovery finishes.
    public func purgeRecoveryState() throws -> PurgeRecoveryState {
        try withVaultLock(readOnly: true) {
            let recoveryRoot = try vaultURL(VaultV2Layout.purgeRecoveryDirectory)
            guard files.fileExists(at: recoveryRoot) else {
                return PurgeRecoveryState(documentIDs: [], hasOpaqueRecoverySlot: false)
            }
            let slots = try FileManager.default.contentsOfDirectory(
                at: recoveryRoot,
                includingPropertiesForKeys: nil,
                options: []
            )
            var ids = Set<WritingDocumentID>()
            var hasOpaque = false
            let decoder = JSONDecoder()
            for slot in slots {
                if slot.lastPathComponent == ".DS_Store" { continue }
                var info = stat()
                guard lstat(slot.path, &info) == 0 else {
                    hasOpaque = true
                    continue
                }
                let isDir = (info.st_mode & S_IFMT) == S_IFDIR
                if !isDir {
                    hasOpaque = true
                    continue
                }
                let recordURL = slot.appendingPathComponent("record.json")
                if files.fileExists(at: recordURL),
                   let data = try? files.read(recordURL),
                   let record = try? decoder.decode(PurgeRecoveryRecord.self, from: data) {
                    ids.insert(record.documentID)
                    continue
                }
                let intentURL = slot.appendingPathComponent("intent.json")
                if files.fileExists(at: intentURL),
                   let data = try? files.read(intentURL),
                   let intent = try? decoder.decode(PurgeRecoveryRecord.self, from: data) {
                    ids.insert(intent.documentID)
                    continue
                }
                guard let rawChildren = try? FileManager.default.contentsOfDirectory(
                    at: slot,
                    includingPropertiesForKeys: nil,
                    options: []
                ) else {
                    hasOpaque = true
                    continue
                }
                if rawChildren.contains(where: { $0.lastPathComponent != ".DS_Store" }) {
                    hasOpaque = true
                }
            }
            return PurgeRecoveryState(documentIDs: ids, hasOpaqueRecoverySlot: hasOpaque)
        }
    }

    /// Returns document IDs referenced by unfinished purge-recovery slots under `.purlory/sync/purge-recovery/`
    /// so sync never sends a remote deletion before recovery is resolved.
    public func pendingPurgeRecoveryDocumentIDs() throws -> Set<WritingDocumentID> {
        try purgeRecoveryState().documentIDs
    }

    private static func lossyUTF8String(_ data: Data) -> String {
        if let valid = String(bytes: data, encoding: .utf8) {
            return valid
        }
        var result = ""
        result.reserveCapacity(data.count)
        var iterator = data.makeIterator()
        var decoder = UTF8()
        while true {
            switch decoder.decode(&iterator) {
            case .scalarValue(let scalar):
                result.unicodeScalars.append(scalar)
            case .emptyInput:
                return result
            case .error:
                result.append("\u{FFFD}")
            }
        }
    }

    private func appendExternalConflictUnlocked(_ conflict: VaultV2Conflict) throws {
        let url = try vaultURL(VaultV2Layout.externalConflictsRelativePath)
        var existing: [VaultV2Conflict] = []
        if files.fileExists(at: url) {
            let data = try files.read(url)
            existing = try JSONDecoder().decode([VaultV2Conflict].self, from: data)
        }
        existing.removeAll { $0.documentID == conflict.documentID }
        existing.append(conflict)
        try files.createDirectory(at: try vaultURL(VaultV2Layout.syncDirectory))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try files.writeAtomically(try encoder.encode(existing), to: url)
    }

    private enum ObsoleteRetirementResult {
        case missing
        case retired
        case externalEditDetected(
            documentID: WritingDocumentID,
            relativePath: String,
            expectedHash: String,
            actualHash: String,
            diskBody: String
        )
        case unsafeEntry(documentID: WritingDocumentID, relativePath: String, expectedHash: String)
    }

    /// Atomically moves an obsolete `.md` file into a unique `.purlory/sync/purge-recovery/` slot,
    /// verifies its exact moved bytes against `entry.contentHash`, and never overwrites or deletes
    /// unexpected external edits.
    private func safelyRetireObsoleteFileUnlocked(
        entry: VaultV2DocumentEntry,
        projectID: WritingProjectID
    ) throws -> ObsoleteRetirementResult {
        let obsoleteURL = try vaultURL(entry.relativePath)
        var info = stat()
        if lstat(obsoleteURL.path, &info) != 0 {
            if errno == ENOENT { return .missing }
            return .unsafeEntry(documentID: entry.id, relativePath: entry.relativePath, expectedHash: entry.contentHash)
        }
        let modeType = info.st_mode & S_IFMT
        guard modeType == S_IFREG else {
            return .unsafeEntry(documentID: entry.id, relativePath: entry.relativePath, expectedHash: entry.contentHash)
        }
        try VaultV2PathSafety.rejectSymlink(obsoleteURL.deletingLastPathComponent())

        let opID = UUID()
        let recoveryRoot = try vaultURL(VaultV2Layout.purgeRecoveryDirectory)
        let slotURL = recoveryRoot.appendingPathComponent(opID.uuidString, isDirectory: true)
        try files.createDirectory(at: slotURL)
        chmod(slotURL.path, 0o700)

        let fileName = obsoleteURL.lastPathComponent
        let intentURL = slotURL.appendingPathComponent("intent.json")
        let recordURL = slotURL.appendingPathComponent("record.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        // Write durable purge-recovery intent BEFORE moving the file so a crash or failure
        // between rename and post-move verification still blocks remote deletion on cold restart.
        let intent = PurgeRecoveryRecord(
            id: opID,
            documentID: entry.id,
            relativePath: entry.relativePath,
            expectedContentHash: entry.contentHash,
            actualContentHash: "",
            recoveryFileName: fileName,
            createdAt: .now
        )
        do {
            try files.writeAtomically(try encoder.encode(intent), to: intentURL)
        } catch {
            try? FileManager.default.removeItem(at: slotURL)
            throw error
        }

        let stagedURL = slotURL.appendingPathComponent(fileName)
        if Darwin.rename(obsoleteURL.path, stagedURL.path) != 0 {
            let err = errno
            try? FileManager.default.removeItem(at: intentURL)
            try? FileManager.default.removeItem(at: slotURL)
            if err == ENOENT { return .missing }
            throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
        }

        var stagedInfo = stat()
        guard lstat(stagedURL.path, &stagedInfo) == 0,
              (stagedInfo.st_mode & S_IFMT) == S_IFREG else {
            return .unsafeEntry(documentID: entry.id, relativePath: entry.relativePath, expectedHash: entry.contentHash)
        }
        let movedBytes = try files.read(stagedURL)
        let actualHash = ProjectDigest.hash(movedBytes)

        var replacementInfo = stat()
        let replacementAppeared = lstat(obsoleteURL.path, &replacementInfo) == 0
        if actualHash == entry.contentHash, !replacementAppeared {
            try? FileManager.default.removeItem(at: stagedURL)
            try? FileManager.default.removeItem(at: intentURL)
            try? FileManager.default.removeItem(at: slotURL)
            return .retired
        }

        if actualHash == entry.contentHash, replacementAppeared {
            // A fresh file appeared at the original path after rename; keep intent/record and emit a
            // conflict so remote deletion stays blocked until the new file is reconciled.
            let isRegular = (replacementInfo.st_mode & S_IFMT) == S_IFREG
            let replacementBytes = isRegular ? (try? files.read(obsoleteURL)) : nil
            let replacementHash = replacementBytes.map { ProjectDigest.hash($0) } ?? ""
            let replacementBody = replacementBytes.map(Self.lossyUTF8String) ?? ""
            let record = PurgeRecoveryRecord(
                id: opID,
                documentID: entry.id,
                relativePath: entry.relativePath,
                expectedContentHash: entry.contentHash,
                actualContentHash: replacementHash,
                recoveryFileName: fileName,
                createdAt: .now
            )
            try files.writeAtomically(try encoder.encode(record), to: recordURL)
            if isRegular {
                let conflict = VaultV2Conflict(
                    projectID: projectID,
                    generation: 0,
                    documentID: entry.id,
                    relativePath: entry.relativePath,
                    localUnsavedBody: "",
                    externalDiskBody: replacementBody,
                    baseContentHash: entry.contentHash,
                    externalContentHash: replacementHash,
                    isExternalDeletion: false
                )
                try appendExternalConflictUnlocked(conflict)
                return .externalEditDetected(
                    documentID: entry.id,
                    relativePath: entry.relativePath,
                    expectedHash: entry.contentHash,
                    actualHash: replacementHash,
                    diskBody: replacementBody
                )
            }
            return .unsafeEntry(documentID: entry.id, relativePath: entry.relativePath, expectedHash: entry.contentHash)
        }

        // External edit happened before or during commit: persist recovery metadata BEFORE restoring.
        let record = PurgeRecoveryRecord(
            id: opID,
            documentID: entry.id,
            relativePath: entry.relativePath,
            expectedContentHash: entry.contentHash,
            actualContentHash: actualHash,
            recoveryFileName: fileName,
            createdAt: .now
        )
        try files.writeAtomically(try encoder.encode(record), to: recordURL)

        // Restore without overwriting only when the original path is still empty (`RENAME_EXCL`).
        // If a second external file appeared at `obsoleteURL`, leave both versions intact.
        let restored = Darwin.renamex_np(stagedURL.path, obsoleteURL.path, UInt32(RENAME_EXCL)) == 0
        let externalBody = Self.lossyUTF8String(movedBytes)
        let conflict = VaultV2Conflict(
            projectID: projectID,
            generation: 0,
            documentID: entry.id,
            relativePath: entry.relativePath,
            localUnsavedBody: "",
            externalDiskBody: externalBody,
            baseContentHash: entry.contentHash,
            externalContentHash: actualHash,
            isExternalDeletion: false
        )
        try appendExternalConflictUnlocked(conflict)
        if restored {
            try? FileManager.default.removeItem(at: recordURL)
            try? FileManager.default.removeItem(at: intentURL)
            try? FileManager.default.removeItem(at: slotURL)
        }
        return .externalEditDetected(
            documentID: entry.id,
            relativePath: entry.relativePath,
            expectedHash: entry.contentHash,
            actualHash: actualHash,
            diskBody: externalBody
        )
    }

    /// Loads durably persisted unresolved external/sync conflicts from `.purlory/sync/external-conflicts.json`.
    public func loadExternalConflicts() throws -> [VaultV2Conflict] {
        try withVaultLock(readOnly: true) {
            let url = try vaultURL(VaultV2Layout.externalConflictsRelativePath)
            guard files.fileExists(at: url) else { return [] }
            let data = try files.read(url)
            return try JSONDecoder().decode([VaultV2Conflict].self, from: data)
        }
    }

    /// Loads the required per-journal `(journal, conflictID, documentID)` entries from both
    /// persisted conflict journals under a read-only Vault lock (usable before runtime attach).
    public func loadRequiredConflictJournalEntries() throws -> Set<ConflictJournalRequirement> {
        try withVaultLock(readOnly: true) {
            var entries = Set<ConflictJournalRequirement>()
            let extURL = try vaultURL(VaultV2Layout.externalConflictsRelativePath)
            if files.fileExists(at: extURL) {
                let conflicts = try JSONDecoder().decode([VaultV2Conflict].self, from: files.read(extURL))
                for conflict in conflicts {
                    entries.insert(ConflictJournalRequirement(
                        journal: .external,
                        conflictID: conflict.id,
                        documentID: conflict.documentID
                    ))
                }
            }
            let ckURL = try vaultURL(VaultSyncExclusionRules.cloudKitStateRelativePath)
            if files.fileExists(at: ckURL) {
                let state = try JSONDecoder().decode(VaultCloudKitStateSerialization.self, from: files.read(ckURL))
                for conflict in state.unresolvedConflicts {
                    if let docID = conflict.documentID {
                        entries.insert(ConflictJournalRequirement(
                            journal: .cloudKit,
                            conflictID: conflict.id,
                            documentID: docID
                        ))
                    }
                }
            }
            return entries
        }
    }

    package func readCloudKitStateAtomically() throws -> VaultCloudKitStateSerialization {
        try withVaultLock(readOnly: true) {
            let ckURL = try vaultURL(VaultSyncExclusionRules.cloudKitStateRelativePath)
            guard files.fileExists(at: ckURL) else {
                return VaultCloudKitStateSerialization()
            }
            let data = try files.read(ckURL)
            return try JSONDecoder().decode(VaultCloudKitStateSerialization.self, from: data)
        }
    }

    @discardableResult
    package func updateCloudKitStateAtomically<T: Sendable>(
        _ transform: @Sendable (inout VaultCloudKitStateSerialization) throws -> T
    ) throws -> T {
        try withVaultLock {
            let syncDir = try VaultV2PathSafety.checked(
                VaultSyncExclusionRules.syncStateDirectory,
                under: vaultRoot
            )
            let ckURL = try VaultV2PathSafety.checked(
                VaultSyncExclusionRules.cloudKitStateRelativePath,
                under: vaultRoot
            )
            var state: VaultCloudKitStateSerialization
            if files.fileExists(at: ckURL) {
                let data = try files.read(ckURL)
                state = try JSONDecoder().decode(VaultCloudKitStateSerialization.self, from: data)
            } else {
                state = VaultCloudKitStateSerialization()
            }
            let previousState = state
            let result = try transform(&state)
            if state != previousState {
                try files.createDirectory(at: syncDir)
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                let encoded = try encoder.encode(state)
                try files.writeAtomically(encoded, to: ckURL)
            }
            return result
        }
    }

    /// Loads durably persisted unresolved CloudKit conflicts from `.purlory/sync/cloudkit-state.json`
    /// without constructing a sync engine or network transport (read-only lock).
    public func loadCloudKitConflicts() throws -> [VaultCloudKitConflict] {
        try withVaultLock(readOnly: true) {
            let ckURL = try vaultURL(VaultSyncExclusionRules.cloudKitStateRelativePath)
            guard files.fileExists(at: ckURL) else { return [] }
            let data = try files.read(ckURL)
            let state = try JSONDecoder().decode(VaultCloudKitStateSerialization.self, from: data)
            return state.unresolvedConflicts
        }
    }

    public struct ExternalResolutionIntent: Codable, Sendable, Equatable {
        public let conflictID: UUID
        public let documentID: WritingDocumentID
        public let plannedCopyDocumentID: WritingDocumentID
        public let plannedCopyTitle: String
        public let plannedCopyFolderPath: String
        public let expectedExternalContentHash: String
        public let createdAt: Date
        public let completedStage: String?

        public init(
            conflictID: UUID,
            documentID: WritingDocumentID,
            plannedCopyDocumentID: WritingDocumentID,
            plannedCopyTitle: String,
            plannedCopyFolderPath: String,
            expectedExternalContentHash: String,
            createdAt: Date = .now,
            completedStage: String? = nil
        ) {
            self.conflictID = conflictID
            self.documentID = documentID
            self.plannedCopyDocumentID = plannedCopyDocumentID
            self.plannedCopyTitle = plannedCopyTitle
            self.plannedCopyFolderPath = plannedCopyFolderPath
            self.expectedExternalContentHash = expectedExternalContentHash
            self.createdAt = createdAt
            self.completedStage = completedStage
        }
    }

    public func loadExternalResolutionIntents() throws -> [UUID: ExternalResolutionIntent] {
        try withVaultLock(readOnly: true) {
            let url = try vaultURL(VaultV2Layout.externalResolutionIntentsRelativePath)
            guard files.fileExists(at: url) else { return [:] }
            let data = try files.read(url)
            let decoded = try JSONDecoder().decode([String: ExternalResolutionIntent].self, from: data)
            var result: [UUID: ExternalResolutionIntent] = [:]
            for (k, v) in decoded {
                if let uuid = UUID(uuidString: k) { result[uuid] = v }
            }
            return result
        }
    }

    public func saveExternalResolutionIntent(_ intent: ExternalResolutionIntent) throws {
        try withVaultLock {
            let url = try vaultURL(VaultV2Layout.externalResolutionIntentsRelativePath)
            var map: [String: ExternalResolutionIntent] = [:]
            if files.fileExists(at: url) {
                map = try JSONDecoder().decode([String: ExternalResolutionIntent].self, from: files.read(url))
            }
            map[intent.conflictID.uuidString] = intent
            try files.createDirectory(at: try vaultURL(VaultV2Layout.syncDirectory))
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try files.writeAtomically(try encoder.encode(map), to: url)
        }
    }

    public func removeExternalResolutionIntent(conflictID: UUID) throws {
        try withVaultLock {
            let url = try vaultURL(VaultV2Layout.externalResolutionIntentsRelativePath)
            guard files.fileExists(at: url) else { return }
            var map = try JSONDecoder().decode([String: ExternalResolutionIntent].self, from: files.read(url))
            map.removeValue(forKey: conflictID.uuidString)
            if map.isEmpty {
                try VaultV2PathSafety.rejectSymlink(url)
                try FileManager.default.removeItem(at: url)
            } else {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try files.writeAtomically(try encoder.encode(map), to: url)
            }
        }
    }

    /// Removes a previously created conflict copy ONLY when manifest entry, relative path, POSIX file node,
    /// and on-disk SHA-256 bytes still match the recorded creation snapshot. Preserves edited copies untouched.
    public func deleteUnmodifiedDocumentCopyIfMatches(
        id: WritingDocumentID,
        expectedRelativePath: String,
        expectedFileIdentity: VaultV2FileIdentity?,
        expectedContentHash: String
    ) throws -> Bool {
        try withVaultLock {
            let currentManifest = try readManifestUnlocked()
            guard let entry = currentManifest.documents.first(where: { $0.id == id }) else {
                return true
            }
            guard entry.relativePath == expectedRelativePath,
                  entry.contentHash == expectedContentHash else {
                return false
            }
            let url = try vaultURL(entry.relativePath)
            var info = stat()
            guard lstat(url.path, &info) == 0,
                  (info.st_mode & S_IFMT) == S_IFREG else {
                return false
            }
            if let expectedFileIdentity {
                guard let currentIdentity = try? VaultV2FileIdentity.capture(at: url),
                      currentIdentity.matchesFileNode(expectedFileIdentity) else {
                    return false
                }
            }
            let diskBytes = try files.read(url)
            guard ProjectDigest.hash(diskBytes) == expectedContentHash else {
                return false
            }

            var updatedManifest = currentManifest
            updatedManifest.documents.removeAll { $0.id == id }
            updatedManifest.trashedDocumentIDs.remove(id)
            try commitManifestUnlocked(updatedManifest)

            // Re-verify the exact file node inside the lock before unlinking so rollback of an
            // unmodified temporary conflict copy works even when `.purlory/sync/` is read-only.
            var postInfo = stat()
            guard lstat(url.path, &postInfo) == 0,
                  (postInfo.st_mode & S_IFMT) == S_IFREG else {
                return true
            }
            if let expectedFileIdentity {
                guard let currentIdentity = try? VaultV2FileIdentity.capture(at: url),
                      currentIdentity.matchesFileNode(expectedFileIdentity) else {
                    return false
                }
            }
            let postBytes = try files.read(url)
            guard ProjectDigest.hash(postBytes) == expectedContentHash else {
                return false
            }
            if Darwin.unlink(url.path) != 0, errno != ENOENT {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            return true
        }
    }

    /// Restores a document at its prior order index (falling back to neighbor anchors if reordered)
    /// and preserves its prior trash membership.
    @discardableResult
    public func insertDocumentWithOrderAndTrash(
        _ document: WritingDocument,
        inFolder folderPath: String,
        preferredIndex: Int?,
        previousNeighborID: WritingDocumentID?,
        nextNeighborID: WritingDocumentID?,
        isTrashed: Bool
    ) throws -> VaultV2DocumentEntry {
        try withVaultLock {
            let currentManifest = try readManifestUnlocked()
            var project = try materializeUnlocked(currentManifest, verifyDocumentHashes: false)
            var folderMap = Dictionary(
                uniqueKeysWithValues: currentManifest.documents.map { ($0.id, $0.folderPath) }
            )
            folderMap[document.id] = folderPath
            project.documents.removeAll { $0.id == document.id }

            let insertionIndex: Int = if let prevID = previousNeighborID,
                                         let prevIdx = project.documents.firstIndex(where: { $0.id == prevID }) {
                prevIdx + 1
            } else if let nextID = nextNeighborID,
                      let nextIdx = project.documents.firstIndex(where: { $0.id == nextID }) {
                nextIdx
            } else if let preferredIndex {
                max(0, min(preferredIndex, project.documents.count))
            } else {
                project.documents.count
            }
            project.documents.insert(document, at: insertionIndex)
            if isTrashed {
                project.trashedDocumentIDs.insert(document.id)
            } else {
                project.trashedDocumentIDs.remove(document.id)
            }
            let updated = try saveUnlocked(project, folderPaths: folderMap)
            guard let entry = updated.documents.first(where: { $0.id == document.id }) else {
                throw ProjectStoreError.invalidManifest
            }
            return entry
        }
    }

    /// Removes an asset reference from the manifest only when it still matches `expectedContentHash`.
    public func removeAssetIfMatches(reference: String, expectedContentHash: String) throws -> Bool {
        try withVaultLock {
            var manifest = try readManifestUnlocked()
            guard let idx = manifest.assets.firstIndex(where: { $0.reference == reference }) else {
                return true
            }
            guard manifest.assets[idx].file.contentHash == expectedContentHash else {
                return false
            }
            manifest.assets.remove(at: idx)
            try commitManifestUnlocked(manifest)
            return true
        }
    }

    /// Atomically persists unresolved external/sync conflicts inside `.purlory/sync/external-conflicts.json`
    /// (excluded from Git/CloudKit sync) so both local unsaved text and remote disk state survive crashes/restarts.
    public func saveExternalConflicts(_ conflicts: [VaultV2Conflict]) throws {
        try withVaultLock {
            let url = try vaultURL(VaultV2Layout.externalConflictsRelativePath)
            if conflicts.isEmpty {
                if FileManager.default.fileExists(atPath: url.path) {
                    try VaultV2PathSafety.rejectSymlink(url)
                    try FileManager.default.removeItem(at: url)
                }
                return
            }
            try files.createDirectory(at: try vaultURL(VaultV2Layout.syncDirectory))
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let encoded = try encoder.encode(conflicts)
            try files.writeAtomically(encoded, to: url)
        }
    }

    public enum ConflictJournalKind: String, Sendable, Hashable {
        case external
        case cloudKit
    }

    public struct ConflictJournalRequirement: Sendable, Hashable {
        public let journal: ConflictJournalKind
        public let conflictID: UUID
        public let documentID: WritingDocumentID

        public init(journal: ConflictJournalKind, conflictID: UUID, documentID: WritingDocumentID) {
            self.journal = journal
            self.conflictID = conflictID
            self.documentID = documentID
        }
    }

    /// Durably updates `localUnsavedBody` / `localData` inside persisted external and CloudKit
    /// conflict journals so edits to conflicted documents survive restarts and `suspend`/`resume`
    /// regardless of whether a UI runtime is attached. Propagates all I/O, decode, and missing-journal errors.
    /// When `requiredEntries` is non-empty, verifies each `(journal, conflictID, documentID)` tuple
    /// individually so one intact journal can never mask a missing peer journal for the same document.
    public func updatePersistedConflictLocalBodies(
        _ bodiesByDocumentID: [WritingDocumentID: String],
        requiredDocumentIDs: Set<WritingDocumentID> = [],
        requiredEntries: Set<ConflictJournalRequirement> = []
    ) throws {
        guard !bodiesByDocumentID.isEmpty || !requiredDocumentIDs.isEmpty || !requiredEntries.isEmpty else { return }
        try withVaultLock {
            var persistedDocumentIDs = Set<WritingDocumentID>()
            var persistedEntries = Set<ConflictJournalRequirement>()

            // 1. Update persisted external conflicts (.purlory/sync/external-conflicts.json)
            let extURL = try vaultURL(VaultV2Layout.externalConflictsRelativePath)
            var extConflictsToWrite: [VaultV2Conflict]?
            if files.fileExists(at: extURL) {
                let data = try files.read(extURL)
                var conflicts = try JSONDecoder().decode([VaultV2Conflict].self, from: data)
                var changed = false
                for idx in conflicts.indices {
                    let existing = conflicts[idx]
                    persistedDocumentIDs.insert(existing.documentID)
                    persistedEntries.insert(ConflictJournalRequirement(
                        journal: .external,
                        conflictID: existing.id,
                        documentID: existing.documentID
                    ))
                    if let body = bodiesByDocumentID[existing.documentID],
                       existing.localUnsavedBody != body {
                        conflicts[idx] = VaultV2Conflict(
                            id: existing.id,
                            projectID: existing.projectID,
                            generation: existing.generation,
                            documentID: existing.documentID,
                            relativePath: existing.relativePath,
                            localUnsavedBody: body,
                            externalDiskBody: existing.externalDiskBody,
                            baseContentHash: existing.baseContentHash,
                            externalContentHash: existing.externalContentHash,
                            isExternalDeletion: existing.isExternalDeletion
                        )
                        changed = true
                    }
                }
                if changed {
                    extConflictsToWrite = conflicts
                }
            }

            // 2. Update persisted CloudKit conflicts (.purlory/sync/cloudkit-state.json)
            let ckURL = try vaultURL(VaultSyncExclusionRules.cloudKitStateRelativePath)
            var ckStateToWrite: VaultCloudKitStateSerialization?
            if files.fileExists(at: ckURL) {
                let data = try files.read(ckURL)
                var state = try JSONDecoder().decode(VaultCloudKitStateSerialization.self, from: data)
                var changed = false
                for idx in state.unresolvedConflicts.indices {
                    let existing = state.unresolvedConflicts[idx]
                    if let docID = existing.documentID {
                        persistedDocumentIDs.insert(docID)
                        persistedEntries.insert(ConflictJournalRequirement(
                            journal: .cloudKit,
                            conflictID: existing.id,
                            documentID: docID
                        ))
                        if let body = bodiesByDocumentID[docID] {
                            let newData = Data(body.utf8)
                            let newHash = ProjectDigest.hash(newData)
                            if existing.localData != newData || existing.localContentHash != newHash {
                                state.unresolvedConflicts[idx] = VaultCloudKitConflict(
                                    id: existing.id,
                                    recordID: existing.recordID,
                                    documentID: existing.documentID,
                                    relativePath: existing.relativePath,
                                    title: existing.title,
                                    folderPath: existing.folderPath,
                                    documentKind: existing.documentKind,
                                    userDataKey: existing.userDataKey,
                                    assetReference: existing.assetReference,
                                    localData: newData,
                                    remoteData: existing.remoteData,
                                    localContentHash: newHash,
                                    remoteContentHash: existing.remoteContentHash,
                                    baseContentHash: existing.baseContentHash,
                                    remoteChangeTag: existing.remoteChangeTag,
                                    remoteDeviceID: existing.remoteDeviceID,
                                    detectedAt: existing.detectedAt,
                                    isRemoteDeletion: existing.isRemoteDeletion,
                                    diskBaselineHash: existing.diskBaselineHash
                                )
                                changed = true
                            }
                        }
                    }
                }
                if changed {
                    ckStateToWrite = state
                }
            }

            // Validate BOTH journals BEFORE writing either file so a missing peer journal fails cleanly.
            let missingEntries = requiredEntries.subtracting(persistedEntries)
            if !missingEntries.isEmpty {
                let names = missingEntries
                    .map {
                        "\($0.journal.rawValue):\($0.conflictID.uuidString.lowercased()):\($0.documentID.rawValue.uuidString.lowercased())"
                    }
                    .sorted()
                    .joined(separator: ", ")
                throw VaultSyncPolicyError.invalidSyncState("Missing persisted conflict journal entries: \(names)")
            }

            let missing = requiredDocumentIDs.subtracting(persistedDocumentIDs)
            if !missing.isEmpty {
                let names = missing.map { $0.rawValue.uuidString.lowercased() }.sorted().joined(separator: ", ")
                throw VaultSyncPolicyError
                    .invalidSyncState("Missing persisted conflict journal entries for documents: \(names)")
            }

            var writtenExtBytes: Data?
            var previousExtBytes: Data?
            if let extConflictsToWrite {
                previousExtBytes = files.fileExists(at: extURL) ? (try? files.read(extURL)) : nil
                try files.createDirectory(at: try vaultURL(VaultV2Layout.syncDirectory))
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                let encoded = try encoder.encode(extConflictsToWrite)
                try files.writeAtomically(encoded, to: extURL)
                writtenExtBytes = encoded
            }
            if let ckStateToWrite {
                do {
                    try files.createDirectory(at: try vaultURL(VaultSyncExclusionRules.syncStateDirectory))
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                    try files.writeAtomically(try encoder.encode(ckStateToWrite), to: ckURL)
                } catch {
                    // Roll back the first journal write when the second write fails so both journals stay consistent.
                    if let writtenExtBytes {
                        let currentBytes = files.fileExists(at: extURL) ? (try? files.read(extURL)) : nil
                        if currentBytes == writtenExtBytes {
                            do {
                                if let previousExtBytes {
                                    try files.writeAtomically(previousExtBytes, to: extURL)
                                } else {
                                    try VaultV2PathSafety.rejectSymlink(extURL)
                                    try FileManager.default.removeItem(at: extURL)
                                }
                            } catch let rollbackError {
                                throw VaultSyncPolicyError.invalidSyncState(
                                    "\(error.localizedDescription) | External journal rollback failed: \(rollbackError.localizedDescription)"
                                )
                            }
                        }
                    }
                    throw error
                }
            }
        }
    }

    /// Verifies that the on-disk `.md` state still matches `conflict.externalContentHash`
    /// (or remains deleted if `conflict.isExternalDeletion`) before resolving a conflict.
    /// Throws `VaultV2OptimisticConflictError` carrying the newer on-disk body/hash if disk changed again.
    public func verifyDiskMatchesConflict(_ conflict: VaultV2Conflict) throws {
        try withVaultLock(readOnly: true) {
            let manifest = try readManifestUnlocked()
            let entry = manifest.documents.first { $0.id == conflict.documentID }
            let relativePath = entry?.relativePath ?? conflict.relativePath
            let url = try vaultURL(relativePath)
            if conflict.isExternalDeletion {
                if files.fileExists(at: url) {
                    let bytes = try files.read(url)
                    guard let diskBody = String(data: bytes, encoding: .utf8) else {
                        throw ProjectStoreError.damagedFile(relativePath)
                    }
                    throw VaultV2OptimisticConflictError(
                        documentID: conflict.documentID,
                        relativePath: relativePath,
                        expectedBaseHash: conflict.externalContentHash,
                        actualDiskHash: ProjectDigest.hash(bytes),
                        diskBody: diskBody,
                        isExternalDeletion: false
                    )
                }
                return
            }

            guard files.fileExists(at: url) else {
                throw VaultV2OptimisticConflictError(
                    documentID: conflict.documentID,
                    relativePath: relativePath,
                    expectedBaseHash: conflict.externalContentHash,
                    actualDiskHash: ProjectDigest.hash(Data()),
                    diskBody: "",
                    isExternalDeletion: true
                )
            }
            let bytes = try files.read(url)
            guard let diskBody = String(data: bytes, encoding: .utf8) else {
                throw ProjectStoreError.damagedFile(relativePath)
            }
            let actualHash = ProjectDigest.hash(bytes)
            guard actualHash == conflict.externalContentHash else {
                throw VaultV2OptimisticConflictError(
                    documentID: conflict.documentID,
                    relativePath: relativePath,
                    expectedBaseHash: conflict.externalContentHash,
                    actualDiskHash: actualHash,
                    diskBody: diskBody,
                    isExternalDeletion: false
                )
            }
        }
    }

    /// Strict load verifying exact SHA-256 content hashes on EVERY `.md` document and `.purlory/` record.
    /// Used for migration verification, integrity checks, and strict round-trip validation.
    public func loadStrict() throws -> WritingProject {
        try withVaultLock(readOnly: true) {
            let manifest = try readManifestUnlocked()
            return try materializeUnlocked(manifest, verifyDocumentHashes: true)
        }
    }

    /// Opens the vault with strict verification of `.purlory/` durable records while accepting valid
    /// external UTF-8 edits to human-readable `.md` files (still rejecting symlinks/path escapes).
    public func load() throws -> WritingProject {
        try withVaultLock(readOnly: true) {
            let manifest = try readManifestUnlocked()
            return try materializeUnlocked(manifest, verifyDocumentHashes: false)
        }
    }

    public func manifest() throws -> VaultV2Manifest {
        try withVaultLock(readOnly: true) { try readManifestUnlocked() }
    }

    public func previousManifest() throws -> VaultV2Manifest {
        try withVaultLock(readOnly: true) {
            try readManifestUnlocked(relativePath: VaultV2Layout.previousManifestRelativePath)
        }
    }

    public func documentEntry(for id: WritingDocumentID) throws -> VaultV2DocumentEntry? {
        try withVaultLock(readOnly: true) {
            try readManifestUnlocked().documents.first { $0.id == id }
        }
    }

    // MARK: - Document-Level CRUD

    @discardableResult
    public func createDocument(
        _ document: WritingDocument,
        inFolder folderPath: String = ""
    ) throws -> VaultV2DocumentEntry {
        try withVaultLock {
            let currentManifest = try readManifestUnlocked()
            var project = try materializeUnlocked(currentManifest, verifyDocumentHashes: false)
            guard !project.documents.contains(where: { $0.id == document.id }) else {
                throw ProjectStoreError.invalidManifest
            }
            var folderMap = Dictionary(
                uniqueKeysWithValues: currentManifest.documents.map { ($0.id, $0.folderPath) }
            )
            folderMap[document.id] = folderPath
            project.documents.append(document)
            let updated = try saveUnlocked(project, folderPaths: folderMap)
            guard let entry = updated.documents.first(where: { $0.id == document.id }) else {
                throw ProjectStoreError.invalidManifest
            }
            return entry
        }
    }

    @discardableResult
    public func updateDocument(
        id: WritingDocumentID,
        title: String? = nil,
        body: String? = nil,
        kind: WritingDocument.Kind? = nil,
        folderPath: String? = nil,
        expectedBaseContentHash: String? = nil,
        syncConflictDrafts: Bool = false
    ) throws -> VaultV2DocumentEntry {
        try withVaultLock {
            var currentManifest = try readManifestUnlocked()
            // Fast O(1) body-only update path: avoid reading/hashing all sibling `.md` files, assets, and userData.
            if title == nil, kind == nil, folderPath == nil, let body {
                guard let index = currentManifest.documents.firstIndex(where: { $0.id == id }) else {
                    throw ProjectStoreError.invalidManifest
                }
                var entry = currentManifest.documents[index]
                let targetURL = try vaultURL(entry.relativePath)
                let data = Data(body.utf8)
                let contentHash = ProjectDigest.hash(data)

                if let expectedBaseContentHash {
                    try verifyOptimisticBaselineUnlocked(
                        documentID: id,
                        relativePath: entry.relativePath,
                        expectedBaseHash: expectedBaseContentHash,
                        newContentHash: contentHash
                    )
                }

                if entry.contentHash == contentHash,
                   let previousIdentity = entry.fileIdentity,
                   files.fileExists(at: targetURL),
                   let diskIdentity = try? VaultV2FileIdentity.capture(at: targetURL),
                   diskIdentity == previousIdentity,
                   diskIdentity.size == Int64(data.count) {
                    return entry
                }

                let previousDiskBytes: Data? = files.fileExists(at: targetURL) ? try files.read(targetURL) : nil
                let existingMatchesDisk = previousDiskBytes == data

                if !existingMatchesDisk {
                    try files.createDirectory(at: targetURL.deletingLastPathComponent())
                    recordSelfWrite(relativePath: entry.relativePath, contentHash: contentHash)
                    try files.writeAtomically(data, to: targetURL)
                }

                do {
                    let verifiedBytes = try files.read(targetURL)
                    guard verifiedBytes == data else {
                        throw ProjectStoreError.damagedFile(entry.relativePath)
                    }

                    entry.contentHash = contentHash
                    entry.fileIdentity = try? VaultV2FileIdentity.capture(at: targetURL)
                    currentManifest.documents[index] = entry
                    try commitManifestUnlocked(currentManifest)
                    if syncConflictDrafts, !existingMatchesDisk {
                        try syncCloudKitConflictDraftsUnlocked(updatedBodies: [id: (data, contentHash)])
                    }
                } catch {
                    if !existingMatchesDisk {
                        rollbackFileUnlocked(at: targetURL, writtenBytes: data, previousBytes: previousDiskBytes)
                    }
                    throw error
                }
                return entry
            }

            let fallbacks: [WritingDocumentID: String] = body.map { [id: $0] } ?? [:]
            var project = try materializeUnlocked(
                currentManifest,
                verifyDocumentHashes: false,
                missingBodyFallbacks: fallbacks
            )
            guard let index = project.documents.firstIndex(where: { $0.id == id }) else {
                throw ProjectStoreError.invalidManifest
            }
            if let title { project.documents[index].title = title }
            if let body { project.documents[index].body = body }
            if let kind { project.documents[index].kind = kind }
            var folderMap = Dictionary(
                uniqueKeysWithValues: currentManifest.documents.map { ($0.id, $0.folderPath) }
            )
            if let folderPath { folderMap[id] = folderPath }
            let expectedHashes = expectedBaseContentHash.map { [id: $0] }
            let updated = try saveUnlocked(
                project,
                folderPaths: folderMap,
                expectedContentHashes: expectedHashes,
                syncConflictDrafts: syncConflictDrafts
            )
            guard let entry = updated.documents.first(where: { $0.id == id }) else {
                throw ProjectStoreError.invalidManifest
            }
            return entry
        }
    }

    /// Restores a tracked document whose `.md` file was deleted externally on disk.
    /// Rejects with `VaultV2OptimisticConflictError` if an external file reappeared at that path.
    @discardableResult
    public func restoreDeletedDocument(
        id: WritingDocumentID,
        title: String,
        body: String,
        kind: WritingDocument.Kind,
        folderPath: String
    ) throws -> VaultV2DocumentEntry {
        try withVaultLock {
            var currentManifest = try readManifestUnlocked()
            guard let index = currentManifest.documents.firstIndex(where: { $0.id == id }) else {
                var project = try materializeUnlocked(currentManifest, verifyDocumentHashes: false)
                var folderMap = Dictionary(
                    uniqueKeysWithValues: currentManifest.documents.map { ($0.id, $0.folderPath) }
                )
                folderMap[id] = folderPath
                project.documents.append(WritingDocument(id: id, title: title, body: body, kind: kind))
                let updated = try saveUnlocked(project, folderPaths: folderMap)
                guard let entry = updated.documents.first(where: { $0.id == id }) else {
                    throw ProjectStoreError.invalidManifest
                }
                return entry
            }

            var entry = currentManifest.documents[index]
            let targetURL = try vaultURL(entry.relativePath)
            if files.fileExists(at: targetURL) {
                let diskBytes = try files.read(targetURL)
                let diskBody = Self.lossyUTF8String(diskBytes)
                throw VaultV2OptimisticConflictError(
                    documentID: id,
                    relativePath: entry.relativePath,
                    expectedBaseHash: ProjectDigest.hash(Data()),
                    actualDiskHash: ProjectDigest.hash(diskBytes),
                    diskBody: diskBody,
                    isExternalDeletion: false
                )
            }

            let data = Data(body.utf8)
            let contentHash = ProjectDigest.hash(data)
            try files.createDirectory(at: targetURL.deletingLastPathComponent())
            recordSelfWrite(relativePath: entry.relativePath, contentHash: contentHash)
            try files.writeAtomically(data, to: targetURL)
            do {
                let verifiedBytes = try files.read(targetURL)
                guard verifiedBytes == data else {
                    throw ProjectStoreError.damagedFile(entry.relativePath)
                }
                entry.contentHash = contentHash
                entry.fileIdentity = try? VaultV2FileIdentity.capture(at: targetURL)
                currentManifest.documents[index] = entry
                try commitManifestUnlocked(currentManifest)
            } catch {
                rollbackFileUnlocked(at: targetURL, writtenBytes: data, previousBytes: nil)
                throw error
            }
            return entry
        }
    }

    /// Accepts an external on-disk revision (or confirmed external deletion) without rewriting `.md` bytes.
    /// Strictly distinguishes an empty on-disk file (`sha256("")`) from a deleted file (`expectDeletion`).
    /// Throws `ProjectStoreError.externalEditConflict(id)` if disk changed again since `expectedContentHash`.
    @discardableResult
    public func acceptExternalVersion(
        id: WritingDocumentID,
        expectedContentHash: String,
        expectDeletion: Bool = false
    ) throws -> VaultV2DocumentEntry? {
        try withVaultLock {
            var manifest = try readManifestUnlocked()
            guard let index = manifest.documents.firstIndex(where: { $0.id == id }) else {
                throw ProjectStoreError.invalidManifest
            }
            let entry = manifest.documents[index]
            let url = try vaultURL(entry.relativePath)

            if files.fileExists(at: url) {
                guard !expectDeletion else {
                    throw ProjectStoreError.externalEditConflict(id)
                }
                let bytes = try files.read(url)
                guard String(data: bytes, encoding: .utf8) != nil else {
                    throw ProjectStoreError.damagedFile(entry.relativePath)
                }
                let actualHash = ProjectDigest.hash(bytes)
                guard actualHash == expectedContentHash else {
                    throw ProjectStoreError.externalEditConflict(id)
                }
                manifest.documents[index].contentHash = actualHash
                manifest.documents[index].fileIdentity = try? VaultV2FileIdentity.capture(at: url)
                try commitManifestUnlocked(manifest)
                return manifest.documents[index]
            } else {
                guard expectDeletion else {
                    throw ProjectStoreError.externalEditConflict(id)
                }
                let emptyHash = ProjectDigest.hash(Data())
                guard expectedContentHash == emptyHash else {
                    throw ProjectStoreError.externalEditConflict(id)
                }
                manifest.documents.remove(at: index)
                manifest.trashedDocumentIDs.remove(id)
                try commitManifestUnlocked(manifest)
                return nil
            }
        }
    }

    @discardableResult
    public func moveDocument(
        id: WritingDocumentID,
        toFolder folderPath: String,
        newTitle: String? = nil
    ) throws -> VaultV2DocumentEntry {
        try updateDocument(id: id, title: newTitle, body: nil, kind: nil, folderPath: folderPath)
    }

    package struct DocumentCASExpectation: Equatable {
        package let relativePath: String?
        package let fileIdentity: VaultV2FileIdentity?
        package let contentHash: String

        package init(relativePath: String?, fileIdentity: VaultV2FileIdentity?, contentHash: String) {
            self.relativePath = relativePath
            self.fileIdentity = fileIdentity
            self.contentHash = contentHash
        }
    }

    /// Atomically verifies path, file identity, and SHA-256 content hash inside the vault lock
    /// before creating or updating a document. Eliminates any await gap between CAS check and write.
    @discardableResult
    package func upsertDocumentIfMatches(
        id: WritingDocumentID,
        title: String,
        body: String,
        kind: WritingDocument.Kind,
        folderPath: String,
        expectation: DocumentCASExpectation
    ) throws -> VaultV2DocumentEntry {
        try withVaultLock {
            var currentManifest = try readManifestUnlocked()
            if let index = currentManifest.documents.firstIndex(where: { $0.id == id }) {
                var entry = currentManifest.documents[index]
                guard !expectation.contentHash.isEmpty else {
                    let targetURL = try vaultURL(entry.relativePath)
                    let diskBytes = files.fileExists(at: targetURL) ? try files.read(targetURL) : Data()
                    throw VaultV2OptimisticConflictError(
                        documentID: id,
                        relativePath: entry.relativePath,
                        expectedBaseHash: "",
                        actualDiskHash: ProjectDigest.hash(diskBytes),
                        diskBody: Self.lossyUTF8String(diskBytes),
                        isExternalDeletion: false
                    )
                }
                if let expectedRel = expectation.relativePath, entry.relativePath != expectedRel {
                    throw VaultSyncPolicyError.invalidSyncState(
                        "Document \(id.rawValue.uuidString) moved from \(expectedRel) to \(entry.relativePath) before resolution."
                    )
                }
                let targetURL = try vaultURL(entry.relativePath)
                guard files.fileExists(at: targetURL) else {
                    throw VaultV2OptimisticConflictError(
                        documentID: id,
                        relativePath: entry.relativePath,
                        expectedBaseHash: expectation.contentHash,
                        actualDiskHash: ProjectDigest.hash(Data()),
                        diskBody: "",
                        isExternalDeletion: true
                    )
                }
                let diskBytes = try files.read(targetURL)
                let diskHash = ProjectDigest.hash(diskBytes)
                let diskIdentity = try? VaultV2FileIdentity.capture(at: targetURL)
                if let expectedID = expectation.fileIdentity, diskIdentity != expectedID {
                    throw VaultV2OptimisticConflictError(
                        documentID: id,
                        relativePath: entry.relativePath,
                        expectedBaseHash: expectation.contentHash,
                        actualDiskHash: diskHash,
                        diskBody: Self.lossyUTF8String(diskBytes),
                        isExternalDeletion: false
                    )
                }
                guard diskHash == expectation.contentHash else {
                    throw VaultV2OptimisticConflictError(
                        documentID: id,
                        relativePath: entry.relativePath,
                        expectedBaseHash: expectation.contentHash,
                        actualDiskHash: diskHash,
                        diskBody: Self.lossyUTF8String(diskBytes),
                        isExternalDeletion: false
                    )
                }

                let data = Data(body.utf8)
                let newHash = ProjectDigest.hash(data)
                let isInPlace = entry.title == title && entry.kind == kind && entry.folderPath == folderPath
                if isInPlace {
                    if diskBytes == data, entry.contentHash == newHash, entry.fileIdentity == diskIdentity {
                        return entry
                    }
                    if diskBytes != data {
                        try files.createDirectory(at: targetURL.deletingLastPathComponent())
                        recordSelfWrite(relativePath: entry.relativePath, contentHash: newHash)
                        try files.writeAtomically(data, to: targetURL)
                    }
                    do {
                        let verifiedBytes = try files.read(targetURL)
                        guard verifiedBytes == data else {
                            throw ProjectStoreError.damagedFile(entry.relativePath)
                        }
                        entry.contentHash = newHash
                        entry.fileIdentity = try? VaultV2FileIdentity.capture(at: targetURL)
                        currentManifest.documents[index] = entry
                        try commitManifestUnlocked(currentManifest)
                    } catch {
                        if diskBytes != data {
                            rollbackFileUnlocked(at: targetURL, writtenBytes: data, previousBytes: diskBytes)
                        }
                        throw error
                    }
                    return entry
                }

                var project = try materializeUnlocked(
                    currentManifest,
                    verifyDocumentHashes: false,
                    missingBodyFallbacks: [id: body]
                )
                guard let projIndex = project.documents.firstIndex(where: { $0.id == id }) else {
                    throw ProjectStoreError.invalidManifest
                }
                project.documents[projIndex].title = title
                project.documents[projIndex].body = body
                project.documents[projIndex].kind = kind
                var folderMap = Dictionary(
                    uniqueKeysWithValues: currentManifest.documents.map { ($0.id, $0.folderPath) }
                )
                folderMap[id] = folderPath
                let updated = try saveUnlocked(
                    project,
                    folderPaths: folderMap,
                    expectedContentHashes: [id: expectation.contentHash]
                )
                guard let savedEntry = updated.documents.first(where: { $0.id == id }) else {
                    throw ProjectStoreError.invalidManifest
                }
                return savedEntry
            } else {
                guard expectation.contentHash.isEmpty else {
                    throw VaultSyncPolicyError.invalidSyncState(
                        "Document \(id.rawValue.uuidString) disappeared before resolution."
                    )
                }
                var project = try materializeUnlocked(currentManifest, verifyDocumentHashes: false)
                project.documents.append(WritingDocument(id: id, title: title, body: body, kind: kind))
                var folderMap = Dictionary(
                    uniqueKeysWithValues: currentManifest.documents.map { ($0.id, $0.folderPath) }
                )
                folderMap[id] = folderPath
                let updated = try saveUnlocked(project, folderPaths: folderMap)
                guard let savedEntry = updated.documents.first(where: { $0.id == id }) else {
                    throw ProjectStoreError.invalidManifest
                }
                return savedEntry
            }
        }
    }

    package func deleteDocumentIfMatches(
        id: WritingDocumentID,
        expectation: DocumentCASExpectation
    ) throws {
        try withVaultLock {
            let currentManifest = try readManifestUnlocked()
            guard let entry = currentManifest.documents.first(where: { $0.id == id }) else {
                return
            }
            if let expectedRel = expectation.relativePath, entry.relativePath != expectedRel {
                throw VaultSyncPolicyError.invalidSyncState(
                    "Document \(id.rawValue.uuidString) moved from \(expectedRel) to \(entry.relativePath) before deletion."
                )
            }
            let targetURL = try vaultURL(entry.relativePath)
            guard files.fileExists(at: targetURL) else {
                throw VaultV2OptimisticConflictError(
                    documentID: id,
                    relativePath: entry.relativePath,
                    expectedBaseHash: expectation.contentHash,
                    actualDiskHash: ProjectDigest.hash(Data()),
                    diskBody: "",
                    isExternalDeletion: true
                )
            }
            let diskBytes = try files.read(targetURL)
            let diskHash = ProjectDigest.hash(diskBytes)
            let diskIdentity = try? VaultV2FileIdentity.capture(at: targetURL)
            if let expectedID = expectation.fileIdentity, diskIdentity != expectedID {
                throw VaultV2OptimisticConflictError(
                    documentID: id,
                    relativePath: entry.relativePath,
                    expectedBaseHash: expectation.contentHash,
                    actualDiskHash: diskHash,
                    diskBody: Self.lossyUTF8String(diskBytes),
                    isExternalDeletion: false
                )
            }
            guard diskHash == expectation.contentHash else {
                throw VaultV2OptimisticConflictError(
                    documentID: id,
                    relativePath: entry.relativePath,
                    expectedBaseHash: expectation.contentHash,
                    actualDiskHash: diskHash,
                    diskBody: Self.lossyUTF8String(diskBytes),
                    isExternalDeletion: false
                )
            }
            var project = try materializeUnlocked(currentManifest, verifyDocumentHashes: false)
            guard let index = project.documents.firstIndex(where: { $0.id == id }) else {
                throw ProjectStoreError.invalidManifest
            }
            project.documents.remove(at: index)
            project.trashedDocumentIDs.remove(id)
            let folderMap = Dictionary(
                uniqueKeysWithValues: currentManifest.documents.map { ($0.id, $0.folderPath) }
            )
            _ = try saveUnlocked(
                project,
                folderPaths: folderMap,
                expectedContentHashes: [id: expectation.contentHash],
                allowDocumentRemovalIDs: [id]
            )
        }
    }

    package func updateUserDataIfMatches(
        key: String,
        newData: Data?,
        expectedBaseHash: String
    ) throws {
        try withVaultLock {
            let manifest = try readManifestUnlocked()
            let folderMap = Dictionary(uniqueKeysWithValues: manifest.documents.map { ($0.id, $0.folderPath) })
            var project = try materializeUnlocked(manifest, verifyDocumentHashes: false)
            let currentHash = project.userData[key].map { ProjectDigest.hash($0) } ?? ""
            guard currentHash == expectedBaseHash else {
                throw VaultSyncPolicyError.invalidSyncState(
                    "userData key '\(key)' changed after conflict detection; preserving current value."
                )
            }
            if let newData {
                project.userData[key] = newData
            } else {
                project.userData.removeValue(forKey: key)
            }
            _ = try saveUnlocked(project, folderPaths: folderMap)
        }
    }

    public func deleteDocument(id: WritingDocumentID, moveToTrash: Bool = false) throws {
        try withVaultLock {
            let currentManifest = try readManifestUnlocked()
            var project = try materializeUnlocked(currentManifest, verifyDocumentHashes: false)
            guard let index = project.documents.firstIndex(where: { $0.id == id }) else {
                throw ProjectStoreError.invalidManifest
            }
            let removalIDs: Set<WritingDocumentID>
            if moveToTrash {
                project.trashedDocumentIDs.insert(id)
                removalIDs = []
            } else {
                project.documents.remove(at: index)
                project.trashedDocumentIDs.remove(id)
                removalIDs = [id]
            }
            let folderMap = Dictionary(
                uniqueKeysWithValues: currentManifest.documents.map { ($0.id, $0.folderPath) }
            )
            _ = try saveUnlocked(project, folderPaths: folderMap, allowDocumentRemovalIDs: removalIDs)
        }
    }

    // MARK: - Assets & Legacy Source

    public func addAsset(_ data: Data, reference: String) throws {
        try withVaultLock {
            try VaultV2PathSafety.validateRelative(reference)
            var manifest = try readManifestUnlocked()
            let hash = ProjectDigest.hash(data)
            let path = try VaultV2Layout.assetRelativePath(contentHash: hash)
            try writeImmutableUnlocked(data, relativePath: path)
            let record = ProjectAssetRecord(
                reference: reference,
                file: ProjectFileRecord(relativePath: path, contentHash: hash)
            )
            if let index = manifest.assets.firstIndex(where: { $0.reference == reference }) {
                if manifest.assets[index] == record { return }
                manifest.assets[index] = record
            } else {
                manifest.assets.append(record)
            }
            try commitManifestUnlocked(manifest)
        }
    }

    public func assetData(reference: String) throws -> Data? {
        try withVaultLock(readOnly: true) {
            try VaultV2PathSafety.validateRelative(reference)
            let manifest = try readManifestUnlocked()
            guard let record = manifest.assets.first(where: { $0.reference == reference }) else {
                return nil
            }
            return try readVerifiedUnlocked(record.file)
        }
    }

    public func assetCatalog() throws -> ProjectAssetCatalog {
        try withVaultLock(readOnly: true) {
            let manifest = try readManifestUnlocked()
            var verifiedAssets: [String: Data] = [:]
            for asset in manifest.assets {
                try Task.checkCancellation()
                verifiedAssets[asset.reference] = try readVerifiedUnlocked(asset.file)
            }
            return ProjectAssetCatalog(projectID: manifest.id, verifiedAssets: verifiedAssets)
        }
    }

    public func legacySource() throws -> Data? {
        try withVaultLock(readOnly: true) {
            guard let record = try readManifestUnlocked().legacySource else { return nil }
            return try readVerifiedUnlocked(record)
        }
    }

    // MARK: - Rebuildable Derived Intelligence & Safe Cache Cleanup

    public func knowledgeDatabaseURL() throws -> URL {
        try withVaultLock {
            let sidecar = try vaultURL(VaultV2Layout.sidecarDirectory)
            try files.createDirectory(at: sidecar)
            return try vaultURL(VaultV2Layout.knowledgeDatabaseRelativePath)
        }
    }

    public func readIntelligence(documentID: WritingDocumentID) throws -> Data? {
        try withVaultLock(readOnly: true) {
            try validateDocumentExistsUnlocked(documentID)
            let url = try vaultURL(VaultV2Layout.intelligenceCacheRelativePath(documentID: documentID))
            guard files.fileExists(at: url) else { return nil }
            return try files.read(url)
        }
    }

    public func writeIntelligence(_ data: Data, documentID: WritingDocumentID) throws {
        try withVaultLock {
            try Task.checkCancellation()
            try validateDocumentExistsUnlocked(documentID)
            let cacheDir = try vaultURL(VaultV2Layout.cacheDirectory)
            try files.createDirectory(at: cacheDir)
            try files.writeAtomically(
                data,
                to: try vaultURL(VaultV2Layout.intelligenceCacheRelativePath(documentID: documentID))
            )
        }
    }

    public func removeIntelligence(documentID: WritingDocumentID) throws {
        try withVaultLock {
            try validateDocumentExistsUnlocked(documentID)
            let url = try vaultURL(VaultV2Layout.intelligenceCacheRelativePath(documentID: documentID))
            guard files.fileExists(at: url) else { return }
            try FileManager.default.removeItem(at: url)
        }
    }

    package func withIntelligenceFile<Result: Sendable>(
        documentID: WritingDocumentID? = nil,
        name: String,
        companions: [String] = [],
        operation: @Sendable (URL) throws -> Result
    ) throws -> Result {
        try withVaultLock {
            if let documentID {
                try validateDocumentExistsUnlocked(documentID)
            } else {
                _ = try readManifestUnlocked()
            }
            let cacheDir = try vaultURL(VaultV2Layout.cacheDirectory)
            try files.createDirectory(at: cacheDir)
            for leaf in [name] + companions {
                try VaultV2PathSafety.validateFilenameComponent(leaf)
                _ = try vaultURL("\(VaultV2Layout.cacheDirectory)/\(leaf)")
            }
            try Task.checkCancellation()
            return try operation(try vaultURL("\(VaultV2Layout.cacheDirectory)/\(name)"))
        }
    }

    /// Removes ONLY rebuildable derived intelligence (`.purlory/cache/` and `.purlory/knowledge.sqlite3*`).
    /// NEVER deletes manuscripts (`.md`), `.purlory/project.json`, `.purlory/user-data/`, `.purlory/assets/`,
    /// `.purlory/trash/`, or `.purlory/legacy-source-*.json`.
    @discardableResult
    public func cleanDerivedCaches() throws -> VaultV2CacheCleanupResult {
        try withVaultLock {
            var removed: [String] = []

            // 1. Remove knowledge.sqlite3 and SQLite journal/WAL/SHM companions
            let dbTargets = [VaultV2Layout.knowledgeDatabaseRelativePath] + VaultV2Layout.knowledgeDatabaseCompanions
            for relative in dbTargets {
                let url = try vaultURL(relative)
                if FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.removeItem(at: url)
                    removed.append(relative)
                }
            }

            // 2. Remove entries inside .purlory/cache/
            let cacheURL = try vaultURL(VaultV2Layout.cacheDirectory)
            if FileManager.default.fileExists(atPath: cacheURL.path) {
                let children = try FileManager.default.contentsOfDirectory(
                    at: cacheURL,
                    includingPropertiesForKeys: nil
                )
                for child in children {
                    let relative = "\(VaultV2Layout.cacheDirectory)/\(child.lastPathComponent)"
                    let checked = try vaultURL(relative)
                    try FileManager.default.removeItem(at: checked)
                    removed.append(relative)
                }
            }

            return VaultV2CacheCleanupResult(removedItemCount: removed.count, removedPaths: removed.sorted())
        }
    }

    // MARK: - External Disk Reconciliation & Rename/Move Identity Preservation

    /// Scans human-readable `.md` files in the vault, rejects symlinks, suppresses Purlory's own recent writes,
    /// reconciles external renames/moves via POSIX inode + content-hash fallback, and classifies edits into
    /// `.autoReload` (clean buffer) or `.conflict` (dirty buffer, non-destructive).
    public func reconcileExternalChanges(
        generation: UInt64,
        editorBuffers: [WritingDocumentID: VaultV2EditorBufferState] = [:]
    ) throws -> VaultV2ReconcileResult {
        try withVaultLock {
            pruneExpiredSelfWrites()
            var manifest = try readManifestUnlocked()
            let projectID = manifest.id

            let scan = try scanMarkdownFilesUnlocked(trackedRelativePaths: manifest.documents.map(\.relativePath))
            var events: [VaultV2ExternalChangeEvent] = scan.securityViolations.map {
                .securityViolation(path: $0.path, reason: $0.reason)
            }

            // Separate active entries (outside .purlory/trash/) from trashed entries
            var activeEntries: [VaultV2DocumentEntry] = []
            var trashedEntries: [VaultV2DocumentEntry] = []
            for entry in manifest.documents {
                if manifest.trashedDocumentIDs.contains(entry.id) {
                    trashedEntries.append(entry)
                } else {
                    activeEntries.append(entry)
                }
            }

            var diskByPath = Dictionary(uniqueKeysWithValues: scan.files.map { ($0.relativePath, $0) })
            var matchedEntryIDs = Set<WritingDocumentID>()
            var updatedEntriesByID: [WritingDocumentID: VaultV2DocumentEntry] = [:]
            var missingEntries: [VaultV2DocumentEntry] = []

            // Pass 1: Exact relativePath match (preserving unreadable/non-UTF-8/symlinked tracked files
            // so encoding or security violations are NEVER misclassified as external deletions).
            for entry in activeEntries {
                if let diskFile = diskByPath.removeValue(forKey: entry.relativePath) {
                    matchedEntryIDs.insert(entry.id)
                    let updatedEntry = reconcileMatchedEntry(
                        entry,
                        diskFile: diskFile,
                        projectID: projectID,
                        generation: generation,
                        editorState: editorBuffers[entry.id],
                        events: &events
                    )
                    updatedEntriesByID[entry.id] = updatedEntry
                } else if let protectedReason = Self.unreadableReason(for: entry.relativePath, in: scan) {
                    _ = protectedReason
                    matchedEntryIDs.insert(entry.id)
                    updatedEntriesByID[entry.id] = entry
                } else {
                    missingEntries.append(entry)
                }
            }

            // Remaining unmatched disk files are candidates for rename/move or new external documents
            var unmatchedDisk = Array(diskByPath.values).sorted { $0.relativePath < $1.relativePath }
            var stillMissing: [VaultV2DocumentEntry] = []

            // Pass 2A: Match missing entries to unmatched disk files by POSIX (device, inode)
            for entry in missingEntries {
                if let oldIdentity = entry.fileIdentity,
                   let matchIndex = unmatchedDisk.firstIndex(where: { $0.fileIdentity.matchesFileNode(oldIdentity) }) {
                    let diskFile = unmatchedDisk.remove(at: matchIndex)
                    matchedEntryIDs.insert(entry.id)
                    let updatedEntry = reconcileMovedEntry(
                        entry,
                        diskFile: diskFile,
                        projectID: projectID,
                        generation: generation,
                        editorState: editorBuffers[entry.id],
                        events: &events
                    )
                    updatedEntriesByID[entry.id] = updatedEntry
                } else {
                    stillMissing.append(entry)
                }
            }

            // Pass 2B: Fallback match by unique exact contentHash (handles atomic save + move creating a new inode)
            var remainingMissing: [VaultV2DocumentEntry] = []
            for entry in stillMissing {
                let candidates = unmatchedDisk.enumerated().filter { $0.element.contentHash == entry.contentHash }
                if candidates.count == 1, let match = candidates.first {
                    let diskFile = unmatchedDisk.remove(at: match.offset)
                    matchedEntryIDs.insert(entry.id)
                    let updatedEntry = reconcileMovedEntry(
                        entry,
                        diskFile: diskFile,
                        projectID: projectID,
                        generation: generation,
                        editorState: editorBuffers[entry.id],
                        events: &events
                    )
                    updatedEntriesByID[entry.id] = updatedEntry
                } else {
                    remainingMissing.append(entry)
                }
            }

            // Pass 3: Remaining missing entries were deleted externally.
            // If an editor buffer has unsaved edits for a deleted document, preserve its manifest entry
            // and emit a non-destructive conflict so unsaved work is NEVER discarded silently.
            var deletedDirtyBodies: [WritingDocumentID: String] = [:]
            for deleted in remainingMissing {
                if case .dirty(let unsavedBody, let baseHash) = editorBuffers[deleted.id] {
                    updatedEntriesByID[deleted.id] = deleted
                    deletedDirtyBodies[deleted.id] = unsavedBody
                    events.append(.conflict(VaultV2Conflict(
                        projectID: projectID,
                        generation: generation,
                        documentID: deleted.id,
                        relativePath: deleted.relativePath,
                        localUnsavedBody: unsavedBody,
                        externalDiskBody: "",
                        baseContentHash: baseHash,
                        externalContentHash: ProjectDigest.hash(Data()),
                        isExternalDeletion: true
                    )))
                } else {
                    events.append(.documentDeleted(VaultV2DeletedDocument(
                        projectID: projectID,
                        generation: generation,
                        documentID: deleted.id,
                        relativePath: deleted.relativePath,
                        title: deleted.title
                    )))
                }
            }

            // Pass 4: Remaining unmatched disk files are newly created external documents
            var newEntries: [VaultV2DocumentEntry] = []
            for created in unmatchedDisk {
                let newID = WritingDocumentID()
                let title = VaultV2Layout.titleFromRelativePath(created.relativePath)
                let folderPath = VaultV2Layout.folderPath(forRelativePath: created.relativePath)
                let kind = VaultV2Layout.inferDocumentKind(forRelativePath: created.relativePath)
                let entry = VaultV2DocumentEntry(
                    id: newID,
                    title: title,
                    kind: kind,
                    relativePath: created.relativePath,
                    folderPath: folderPath,
                    contentHash: created.contentHash,
                    fileIdentity: created.fileIdentity
                )
                newEntries.append(entry)
                events.append(.documentCreated(VaultV2ExternalDocument(
                    projectID: projectID,
                    generation: generation,
                    documentID: newID,
                    relativePath: created.relativePath,
                    folderPath: folderPath,
                    title: title,
                    kind: kind,
                    body: created.body,
                    contentHash: created.contentHash,
                    fileIdentity: created.fileIdentity
                )))
            }

            // Reassemble ordered document list preserving original order for surviving docs
            var nextDocuments: [VaultV2DocumentEntry] = []
            for entry in manifest.documents {
                if manifest.trashedDocumentIDs.contains(entry.id) {
                    nextDocuments.append(entry)
                } else if let updated = updatedEntriesByID[entry.id] {
                    nextDocuments.append(updated)
                }
            }
            nextDocuments.append(contentsOf: newEntries)

            let updatedManifest = VaultV2Manifest(
                schemaVersion: manifest.schemaVersion,
                vaultFormat: manifest.vaultFormat,
                id: manifest.id,
                title: manifest.title,
                mode: manifest.mode,
                documents: nextDocuments,
                trashedDocumentIDs: manifest.trashedDocumentIDs,
                assets: manifest.assets,
                legacySource: manifest.legacySource,
                userData: manifest.userData
            )

            if updatedManifest != manifest {
                try commitManifestUnlocked(updatedManifest)
                manifest = updatedManifest
            }

            let project = try materializeUnlocked(
                manifest,
                verifyDocumentHashes: false,
                missingBodyFallbacks: deletedDirtyBodies
            )
            return VaultV2ReconcileResult(project: project, manifest: manifest, events: events)
        }
    }

    /// Reconciles offline external `.md` edits, moves, additions, and deletions on Vault open so the
    /// manifest baseline matches current disk state before the first local edit, while preserving any
    /// durably persisted unresolved external and CloudKit conflicts untouched until explicitly resolved.
    /// When `expectedProjectID` is provided, verifies manifest identity read-only BEFORE mutating disk.
    public func reconcileDiskBaselineOnOpen(
        expectedProjectID: WritingProjectID? = nil
    ) throws -> (
        manifest: VaultV2Manifest,
        project: WritingProject,
        persistedConflicts: [VaultV2Conflict],
        allConflictedDocumentIDs: Set<WritingDocumentID>
    ) {
        let initialManifest = try manifest()
        if let expectedProjectID, initialManifest.id != expectedProjectID {
            throw ProjectStoreError.invalidManifest
        }

        // Strict decode: corrupt conflict journals MUST throw instead of silently discarding conflicts.
        let persisted = try loadExternalConflicts()
        let persistedCloudKitConflicts = try loadCloudKitConflicts()

        // Pre-flight disk scan read-only: refuse to mutate manifest or create lock if any tracked
        // document (or an ancestor folder of a tracked document) is unreadable, symlinked, or replaced
        // by a directory/special file.
        try withVaultLock(readOnly: true) {
            let preScan = try scanMarkdownFilesUnlocked(trackedRelativePaths: initialManifest.documents
                .map(\.relativePath))
            for entry in initialManifest.documents where !initialManifest.trashedDocumentIDs.contains(entry.id) {
                if let reason = Self.unreadableReason(for: entry.relativePath, in: preScan) {
                    if reason.localizedCaseInsensitiveContains("symbolic link")
                        || reason.localizedCaseInsensitiveContains("unsafe") {
                        throw ProjectStoreError.unsafePath(entry.relativePath)
                    }
                    throw ProjectStoreError.damagedFile(entry.relativePath)
                }
            }
        }

        var editorBuffers: [WritingDocumentID: VaultV2EditorBufferState] = [:]
        for ckConflict in persistedCloudKitConflicts {
            if let docID = ckConflict.documentID, let localText = ckConflict.localText {
                editorBuffers[docID] = .dirty(
                    unsavedBody: localText,
                    baseContentHash: ckConflict.baseContentHash ?? ckConflict.localContentHash
                )
            }
        }
        for conflict in persisted {
            editorBuffers[conflict.documentID] = .dirty(
                unsavedBody: conflict.localUnsavedBody,
                baseContentHash: conflict.baseContentHash
            )
        }

        let reconciled = try reconcileExternalChanges(generation: 0, editorBuffers: editorBuffers)

        var mergedConflictsByDocID: [WritingDocumentID: VaultV2Conflict] = [:]
        var orderedConflictDocIDs: [WritingDocumentID] = []
        for conflict in persisted {
            if mergedConflictsByDocID[conflict.documentID] == nil {
                orderedConflictDocIDs.append(conflict.documentID)
            }
            mergedConflictsByDocID[conflict.documentID] = conflict
        }
        let ckConflictedDocIDs = Set(persistedCloudKitConflicts.compactMap(\.documentID))
        for event in reconciled.events {
            if case .conflict(let fresh) = event {
                // Skip emitting a duplicate external conflict if this doc is purely tracked by a CloudKit conflict
                // whose on-disk copy still matches the CloudKit baseline.
                if mergedConflictsByDocID[fresh.documentID] == nil,
                   ckConflictedDocIDs.contains(fresh.documentID),
                   let ckConflict = persistedCloudKitConflicts.first(where: { $0.documentID == fresh.documentID }),
                   fresh.externalContentHash == ckConflict.localContentHash {
                    continue
                }
                if let existing = mergedConflictsByDocID[fresh.documentID] {
                    mergedConflictsByDocID[fresh.documentID] = VaultV2Conflict(
                        id: existing.id,
                        projectID: fresh.projectID,
                        generation: fresh.generation,
                        documentID: fresh.documentID,
                        relativePath: fresh.relativePath,
                        localUnsavedBody: existing.localUnsavedBody,
                        externalDiskBody: fresh.externalDiskBody,
                        baseContentHash: existing.baseContentHash,
                        externalContentHash: fresh.externalContentHash,
                        isExternalDeletion: fresh.isExternalDeletion
                    )
                } else {
                    orderedConflictDocIDs.append(fresh.documentID)
                    mergedConflictsByDocID[fresh.documentID] = fresh
                }
            }
        }
        let remainingConflicts = orderedConflictDocIDs.compactMap { mergedConflictsByDocID[$0] }

        // Keep any unsaved local prose for unresolved external AND CloudKit conflicts visible in the
        // loaded session snapshot so reopening or suspend/resume never silently discards local edits.
        var project = reconciled.project
        for ckConflict in persistedCloudKitConflicts {
            guard let docID = ckConflict.documentID, let localText = ckConflict.localText else { continue }
            if let idx = project.documents.firstIndex(where: { $0.id == docID }) {
                project.documents[idx].body = localText
            } else if ckConflict.isRemoteDeletion {
                let title = ckConflict.title.isEmpty
                    ? VaultV2Layout.titleFromRelativePath(ckConflict.relativePath)
                    : ckConflict.title
                let kind = ckConflict.documentKind
                    ?? VaultV2Layout.inferDocumentKind(forRelativePath: ckConflict.relativePath)
                project.documents.append(WritingDocument(
                    id: docID,
                    title: title,
                    body: localText,
                    kind: kind
                ))
            }
        }
        for conflict in remainingConflicts {
            if let idx = project.documents.firstIndex(where: { $0.id == conflict.documentID }) {
                project.documents[idx].body = conflict.localUnsavedBody
            } else if conflict.isExternalDeletion {
                let title = VaultV2Layout.titleFromRelativePath(conflict.relativePath)
                let kind = VaultV2Layout.inferDocumentKind(forRelativePath: conflict.relativePath)
                project.documents.append(WritingDocument(
                    id: conflict.documentID,
                    title: title,
                    body: conflict.localUnsavedBody,
                    kind: kind
                ))
            }
        }

        if remainingConflicts != persisted {
            try saveExternalConflicts(remainingConflicts)
        }
        let allConflictedIDs = Set(remainingConflicts.map(\.documentID)).union(ckConflictedDocIDs)
        return (reconciled.manifest, project, remainingConflicts, allConflictedIDs)
    }

    // MARK: - Self-Write Tracking

    package func isRecentSelfWrite(relativePath: String, contentHash: String) -> Bool {
        pruneExpiredSelfWrites()
        guard let records = recentSelfWrites[relativePath] else { return false }
        return records.contains { $0.contentHash == contentHash }
    }

    private func recordSelfWrite(relativePath: String, contentHash: String) {
        pruneExpiredSelfWrites()
        let entry = SelfWriteRecord(contentHash: contentHash, recordedAt: ContinuousClock.now)
        var list = recentSelfWrites[relativePath] ?? []
        list.append(entry)
        if list.count > 8 {
            list.removeFirst(list.count - 8)
        }
        recentSelfWrites[relativePath] = list
    }

    private func pruneExpiredSelfWrites() {
        let now = ContinuousClock.now
        for (path, records) in recentSelfWrites {
            let kept = records.filter { $0.recordedAt.duration(to: now) <= selfWriteTTL }
            if kept.isEmpty {
                recentSelfWrites.removeValue(forKey: path)
            } else {
                recentSelfWrites[path] = kept
            }
        }
    }

    // MARK: - Internal Unlocked Implementation

    private struct ScannedMarkdownFile {
        let relativePath: String
        let body: String
        let contentHash: String
        let fileIdentity: VaultV2FileIdentity
    }

    private struct ScanOutput {
        let files: [ScannedMarkdownFile]
        let securityViolations: [(path: String, reason: String)]
        let unreadablePaths: [String: String]
        let unreadablePrefixes: [String: String]
    }

    private static func unreadableReason(for relativePath: String, in scan: ScanOutput) -> String? {
        if let exact = scan.unreadablePaths[relativePath] {
            return exact
        }
        for (prefix, reason) in scan.unreadablePrefixes {
            if relativePath == prefix || relativePath.hasPrefix(prefix + "/") {
                return reason
            }
        }
        return nil
    }

    private func reconcileMatchedEntry(
        _ entry: VaultV2DocumentEntry,
        diskFile: ScannedMarkdownFile,
        projectID: WritingProjectID,
        generation: UInt64,
        editorState: VaultV2EditorBufferState?,
        events: inout [VaultV2ExternalChangeEvent]
    ) -> VaultV2DocumentEntry {
        var next = entry
        next.fileIdentity = diskFile.fileIdentity

        // If disk content matches our manifest or our own recent write, suppress external notification
        if diskFile.contentHash == entry.contentHash
            || isRecentSelfWrite(relativePath: entry.relativePath, contentHash: diskFile.contentHash) {
            next.contentHash = diskFile.contentHash
            return next
        }

        switch editorState {
        case .dirty(let unsavedBody, let baseHash):
            // Never silently overwrite unsaved editor edits or external disk edits.
            events.append(.conflict(VaultV2Conflict(
                projectID: projectID,
                generation: generation,
                documentID: entry.id,
                relativePath: entry.relativePath,
                localUnsavedBody: unsavedBody,
                externalDiskBody: diskFile.body,
                baseContentHash: baseHash,
                externalContentHash: diskFile.contentHash
            )))
            // Keep entry's base contentHash until user resolves the conflict explicitly.
            return entry

        case .clean(let knownHash):
            if knownHash == diskFile.contentHash {
                next.contentHash = diskFile.contentHash
                return next
            }
            next.contentHash = diskFile.contentHash
            events.append(.autoReload(VaultV2ReloadPayload(
                projectID: projectID,
                generation: generation,
                documentID: entry.id,
                relativePath: entry.relativePath,
                title: entry.title,
                body: diskFile.body,
                contentHash: diskFile.contentHash,
                fileIdentity: diskFile.fileIdentity
            )))
            return next

        case nil:
            next.contentHash = diskFile.contentHash
            events.append(.autoReload(VaultV2ReloadPayload(
                projectID: projectID,
                generation: generation,
                documentID: entry.id,
                relativePath: entry.relativePath,
                title: entry.title,
                body: diskFile.body,
                contentHash: diskFile.contentHash,
                fileIdentity: diskFile.fileIdentity
            )))
            return next
        }
    }

    private func reconcileMovedEntry(
        _ entry: VaultV2DocumentEntry,
        diskFile: ScannedMarkdownFile,
        projectID: WritingProjectID,
        generation: UInt64,
        editorState: VaultV2EditorBufferState?,
        events: inout [VaultV2ExternalChangeEvent]
    ) -> VaultV2DocumentEntry {
        let newTitle = VaultV2Layout.titleFromRelativePath(diskFile.relativePath)
        let newFolder = VaultV2Layout.folderPath(forRelativePath: diskFile.relativePath)

        events.append(.documentMoved(VaultV2MovedDocument(
            projectID: projectID,
            generation: generation,
            documentID: entry.id,
            oldRelativePath: entry.relativePath,
            newRelativePath: diskFile.relativePath,
            newFolderPath: newFolder,
            newTitle: newTitle,
            contentHash: diskFile.contentHash
        )))

        var movedEntry = VaultV2DocumentEntry(
            id: entry.id,
            title: newTitle,
            kind: entry.kind,
            relativePath: diskFile.relativePath,
            folderPath: newFolder,
            contentHash: entry.contentHash,
            fileIdentity: diskFile.fileIdentity
        )

        if diskFile.contentHash != entry.contentHash {
            movedEntry = reconcileMatchedEntry(
                movedEntry,
                diskFile: diskFile,
                projectID: projectID,
                generation: generation,
                editorState: editorState,
                events: &events
            )
        }
        return movedEntry
    }

    private func scanMarkdownFilesUnlocked(trackedRelativePaths: [String] = []) throws -> ScanOutput {
        try VaultV2PathSafety.rejectSymlink(vaultRoot)
        var scanned: [ScannedMarkdownFile] = []
        var violations: [(path: String, reason: String)] = []
        var unreadablePaths: [String: String] = [:]
        var unreadablePrefixes: [String: String] = [:]
        var pendingDirs: [String] = [""]

        // Inspect every ancestor directory derived from tracked manifest paths via lstat so
        // replacing a parent folder with a regular file, symlink, or unreadable entry blocks
        // deletion propagation identically across direct sync and reopen.
        var checkedAncestors = Set<String>()
        var ancestors: [String] = []
        for relative in trackedRelativePaths {
            var components = relative.split(separator: "/").map(String.init)
            if components.count > 1 {
                components.removeLast()
                var current = ""
                for component in components {
                    current = current.isEmpty ? component : "\(current)/\(component)"
                    if checkedAncestors.insert(current).inserted {
                        ancestors.append(current)
                    }
                }
            }
        }
        ancestors.sort()
        for ancestor in ancestors {
            try Task.checkCancellation()
            let probe = ScanOutput(
                files: [],
                securityViolations: [],
                unreadablePaths: unreadablePaths,
                unreadablePrefixes: unreadablePrefixes
            )
            if Self.unreadableReason(for: ancestor, in: probe) != nil {
                continue
            }
            if (try? VaultV2PathSafety.validateRelative(ancestor)) == nil {
                let reason = "Unsafe ancestor path rejected"
                violations.append((ancestor, reason))
                unreadablePrefixes[ancestor] = reason
                continue
            }
            let ancestorURL = vaultRoot.appendingPathComponent(ancestor)
            var info = stat()
            if lstat(ancestorURL.path, &info) != 0 {
                if errno == ENOENT {
                    continue
                }
                let reason = "Unable to inspect parent directory (errno \(errno))"
                violations.append((ancestor, reason))
                unreadablePrefixes[ancestor] = reason
                continue
            }
            let modeType = info.st_mode & S_IFMT
            if modeType == S_IFLNK {
                let reason = "Symbolic link rejected inside vault"
                violations.append((ancestor, reason))
                unreadablePrefixes[ancestor] = reason
            } else if modeType != S_IFDIR {
                let reason = "Tracked parent directory replaced by non-directory"
                violations.append((ancestor, reason))
                unreadablePrefixes[ancestor] = reason
            }
        }

        while let parent = pendingDirs.popLast() {
            try Task.checkCancellation()
            let folderURL = parent.isEmpty ? vaultRoot : try vaultURL(parent)
            let children: [URL]
            do {
                children = try FileManager.default.contentsOfDirectory(
                    at: folderURL,
                    includingPropertiesForKeys: nil,
                    options: []
                )
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                continue
            } catch let error as POSIXError where error.code == .ENOENT {
                continue
            } catch {
                if parent.isEmpty {
                    throw error
                }
                let reason = "Unreadable directory: \(error.localizedDescription)"
                violations.append((parent, reason))
                unreadablePrefixes[parent] = reason
                continue
            }

            for child in children {
                try Task.checkCancellation()
                let name = child.lastPathComponent
                let relative = parent.isEmpty ? name : "\(parent)/\(name)"

                if VaultV2Layout.isIgnoredPath(relative) {
                    continue
                }

                // Always inspect with lstat first — never follow symbolic links!
                var info = stat()
                if lstat(child.path, &info) != 0 {
                    if errno == ENOENT {
                        continue
                    }
                    let reason = "Unable to inspect file (errno \(errno))"
                    violations.append((relative, reason))
                    unreadablePrefixes[relative] = reason
                    continue
                }
                let modeType = info.st_mode & S_IFMT
                if modeType == S_IFLNK {
                    let reason = "Symbolic link rejected inside vault"
                    violations.append((relative, reason))
                    unreadablePrefixes[relative] = reason
                    continue
                }

                do {
                    try VaultV2PathSafety.validateRelative(relative)
                    _ = try VaultV2PathSafety.checked(relative, under: vaultRoot)
                } catch {
                    let reason = "Unsafe relative path rejected"
                    violations.append((relative, reason))
                    unreadablePrefixes[relative] = reason
                    continue
                }

                if modeType == S_IFDIR {
                    if VaultV2Layout.isMarkdownDocumentPath(relative) {
                        let reason = "Markdown file replaced by directory"
                        violations.append((relative, reason))
                        unreadablePaths[relative] = reason
                        unreadablePrefixes[relative] = reason
                        continue
                    }
                    pendingDirs.append(relative)
                } else if modeType == S_IFREG, VaultV2Layout.isMarkdownDocumentPath(relative) {
                    let bytes: Data
                    do {
                        bytes = try files.read(child)
                    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                        continue
                    } catch let error as POSIXError where error.code == .ENOENT {
                        continue
                    } catch {
                        let reason = "Unreadable Markdown file: \(error.localizedDescription)"
                        violations.append((relative, reason))
                        unreadablePaths[relative] = reason
                        continue
                    }
                    guard let body = String(data: bytes, encoding: .utf8) else {
                        let reason = "Non-UTF-8 Markdown file"
                        violations.append((relative, reason))
                        unreadablePaths[relative] = reason
                        continue
                    }
                    let identity = VaultV2FileIdentity(
                        device: info.st_dev,
                        inode: info.st_ino,
                        size: info.st_size,
                        modifiedSeconds: info.st_mtimespec.tv_sec,
                        modifiedNanoseconds: info.st_mtimespec.tv_nsec
                    )
                    scanned.append(ScannedMarkdownFile(
                        relativePath: relative,
                        body: body,
                        contentHash: ProjectDigest.hash(bytes),
                        fileIdentity: identity
                    ))
                } else if VaultV2Layout.isMarkdownDocumentPath(relative) {
                    let reason = "Markdown file replaced by non-regular file"
                    violations.append((relative, reason))
                    unreadablePaths[relative] = reason
                }
            }
        }

        return ScanOutput(
            files: scanned,
            securityViolations: violations,
            unreadablePaths: unreadablePaths,
            unreadablePrefixes: unreadablePrefixes
        )
    }

    /// Lists relative paths of non-symlink `.md` files inside the vault WITHOUT reading file contents.
    private func scanMarkdownRelativePathsUnlocked() throws -> [String] {
        try VaultV2PathSafety.rejectSymlink(vaultRoot)
        var discovered: [String] = []
        var pendingDirs: [String] = [""]

        while let parent = pendingDirs.popLast() {
            try Task.checkCancellation()
            let folderURL = parent.isEmpty ? vaultRoot : try vaultURL(parent)
            let children: [URL]
            do {
                children = try FileManager.default.contentsOfDirectory(
                    at: folderURL,
                    includingPropertiesForKeys: nil,
                    options: []
                )
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                continue
            } catch let error as POSIXError where error.code == .ENOENT {
                continue
            }

            for child in children {
                try Task.checkCancellation()
                let name = child.lastPathComponent
                let relative = parent.isEmpty ? name : "\(parent)/\(name)"
                if VaultV2Layout.isIgnoredPath(relative) { continue }

                var info = stat()
                guard lstat(child.path, &info) == 0 else { continue }
                let modeType = info.st_mode & S_IFMT
                guard modeType != S_IFLNK else { continue }
                guard (try? VaultV2PathSafety.validateRelative(relative)) != nil,
                      (try? VaultV2PathSafety.checked(relative, under: vaultRoot)) != nil
                else { continue }

                if modeType == S_IFDIR {
                    pendingDirs.append(relative)
                } else if modeType == S_IFREG, VaultV2Layout.isMarkdownDocumentPath(relative) {
                    discovered.append(relative)
                }
            }
        }

        return discovered
    }

    private func verifyOptimisticBaselineUnlocked(
        documentID: WritingDocumentID,
        relativePath: String,
        expectedBaseHash: String,
        newContentHash: String
    ) throws {
        let url = try vaultURL(relativePath)
        guard files.fileExists(at: url) else {
            throw VaultV2OptimisticConflictError(
                documentID: documentID,
                relativePath: relativePath,
                expectedBaseHash: expectedBaseHash,
                actualDiskHash: ProjectDigest.hash(Data()),
                diskBody: "",
                isExternalDeletion: true
            )
        }
        let diskBytes = try files.read(url)
        let diskHash = ProjectDigest.hash(diskBytes)
        if diskHash != expectedBaseHash, diskHash != newContentHash {
            let diskBody = Self.lossyUTF8String(diskBytes)
            throw VaultV2OptimisticConflictError(
                documentID: documentID,
                relativePath: relativePath,
                expectedBaseHash: expectedBaseHash,
                actualDiskHash: diskHash,
                diskBody: diskBody,
                isExternalDeletion: false
            )
        }
    }

    private func saveUnlocked(
        _ project: WritingProject,
        folderPaths: [WritingDocumentID: String]? = nil,
        importedAssets: [String: Data] = [:],
        legacySource: Data? = nil,
        expectedContentHashes: [WritingDocumentID: String]? = nil,
        allowDocumentRemovalIDs: Set<WritingDocumentID> = [],
        skipOverwriteDocumentIDs: Set<WritingDocumentID> = [],
        syncConflictDrafts: Bool = false
    ) throws -> VaultV2Manifest {
        let incomingIDs = Set(project.documents.map(\.id))
        guard incomingIDs.count == project.documents.count,
              project.trashedDocumentIDs.isSubset(of: incomingIDs)
        else {
            throw ProjectStoreError.invalidManifest
        }

        let manifestURL = try vaultURL(VaultV2Layout.manifestRelativePath)
        let oldManifest: VaultV2Manifest? = files.fileExists(at: manifestURL)
            ? try readManifestUnlocked()
            : nil

        for sidecarSubdir in [
            VaultV2Layout.sidecarDirectory,
            VaultV2Layout.userDataDirectory,
            VaultV2Layout.assetsDirectory,
            VaultV2Layout.trashDirectory,
            VaultV2Layout.cacheDirectory
        ] {
            try files.createDirectory(at: try vaultURL(sidecarSubdir))
        }

        let previousEntriesByID = Dictionary(
            uniqueKeysWithValues: (oldManifest?.documents ?? []).map { ($0.id, $0) }
        )

        // Never infer deletion of manifest-owned `.md` files merely from omission in an incoming snapshot.
        // Preserve surviving omitted entries unless explicitly removed via `allowDocumentRemovalIDs`.
        var preservedEntries: [VaultV2DocumentEntry] = []
        var preservedTrashedIDs = Set<WritingDocumentID>()
        for oldEntry in oldManifest?.documents ?? [] {
            guard !incomingIDs.contains(oldEntry.id),
                  !allowDocumentRemovalIDs.contains(oldEntry.id)
            else { continue }
            guard let oldURL = try? vaultURL(oldEntry.relativePath),
                  files.fileExists(at: oldURL)
            else { continue }
            preservedEntries.append(oldEntry)
            if oldManifest?.trashedDocumentIDs.contains(oldEntry.id) == true {
                preservedTrashedIDs.insert(oldEntry.id)
            }
        }

        // Protect unmanifested external `.md` files already on disk from path-collision overwrites
        // without reading or hashing any existing `.md` contents on disk. Propagate directory scan errors
        // so unreadable directories never drop external path protection.
        let manifestOwnedLowercased = Set((oldManifest?.documents ?? []).map { $0.relativePath.lowercased() })
        var reservedPathsLowercased = Set(preservedEntries.map { $0.relativePath.lowercased() })
        for skippedID in skipOverwriteDocumentIDs {
            if let existing = previousEntriesByID[skippedID] {
                reservedPathsLowercased.insert(existing.relativePath.lowercased())
            }
        }
        if files.fileExists(at: vaultRoot) {
            let diskPaths = try scanMarkdownRelativePathsUnlocked()
            for relative in diskPaths {
                let lower = relative.lowercased()
                if !manifestOwnedLowercased.contains(lower) {
                    reservedPathsLowercased.insert(lower)
                }
            }
        }

        let writableDocuments = project.documents.filter { !skipOverwriteDocumentIDs.contains($0.id) }
        let navigationFolders = VaultV2Layout.navigationFolderPaths(from: project.userData)
        let plannedPaths = try VaultV2Layout.planDocumentPaths(
            for: writableDocuments,
            trashedDocumentIDs: project.trashedDocumentIDs,
            explicitFolderPaths: folderPaths,
            navigationFolderPaths: navigationFolders,
            previousEntries: previousEntriesByID,
            reservedPathsLowercased: reservedPathsLowercased
        )

        // Pre-flight optimistic concurrency checks BEFORE writing or removing any files on disk.
        var encodedByID: [WritingDocumentID: (data: Data, contentHash: String)] = [:]
        encodedByID.reserveCapacity(writableDocuments.count)
        for document in writableDocuments {
            try Task.checkCancellation()
            let data = Data(document.body.utf8)
            let contentHash = ProjectDigest.hash(data)
            encodedByID[document.id] = (data, contentHash)

            if let previous = previousEntriesByID[document.id],
               let expectedBase = expectedContentHashes?[document.id],
               let planned = plannedPaths[document.id] {
                let previousURL = try vaultURL(previous.relativePath)
                let diskIdentity = files.fileExists(at: previousURL)
                    ? (try? VaultV2FileIdentity.capture(at: previousURL))
                    : nil
                let matchesUnchangedIdentity = previous.relativePath == planned.relativePath
                    && previous.contentHash == expectedBase
                    && previous.contentHash == contentHash
                    && previous.fileIdentity != nil
                    && diskIdentity == previous.fileIdentity
                    && diskIdentity?.size == Int64(data.count)
                if !matchesUnchangedIdentity {
                    try verifyOptimisticBaselineUnlocked(
                        documentID: document.id,
                        relativePath: previous.relativePath,
                        expectedBaseHash: expectedBase,
                        newContentHash: contentHash
                    )
                }
            }
        }

        for purgedID in allowDocumentRemovalIDs {
            if let oldEntry = previousEntriesByID[purgedID],
               let expectedBase = expectedContentHashes?[purgedID] {
                try verifyOptimisticBaselineUnlocked(
                    documentID: oldEntry.id,
                    relativePath: oldEntry.relativePath,
                    expectedBaseHash: expectedBase,
                    newContentHash: ProjectDigest.hash(Data())
                )
            }
        }

        var newEntries: [VaultV2DocumentEntry] = []
        var writtenPaths = Set<String>()
        var verifiedUnchangedDocumentIDs = Set<WritingDocumentID>()
        var rollbackRecords: [(url: URL, writtenBytes: Data, previousBytes: Data?)] = []
        var updatedBodies: [WritingDocumentID: (data: Data, contentHash: String)] = [:]

        let committedManifest: VaultV2Manifest
        do {
            for document in project.documents {
                try Task.checkCancellation()
                if skipOverwriteDocumentIDs.contains(document.id) {
                    if let previous = previousEntriesByID[document.id],
                       let previousURL = try? vaultURL(previous.relativePath),
                       files.fileExists(at: previousURL) {
                        newEntries.append(previous)
                        writtenPaths.insert(previous.relativePath.lowercased())
                        verifiedUnchangedDocumentIDs.insert(previous.id)
                    }
                    continue
                }
                guard let planned = plannedPaths[document.id],
                      let encoded = encodedByID[document.id] else {
                    throw ProjectStoreError.invalidManifest
                }
                let targetURL = try vaultURL(planned.relativePath)
                let data = encoded.data
                let contentHash = encoded.contentHash

                if let previous = previousEntriesByID[document.id],
                   previous.relativePath == planned.relativePath,
                   previous.contentHash == contentHash,
                   let previousIdentity = previous.fileIdentity,
                   files.fileExists(at: targetURL),
                   let diskIdentity = try? VaultV2FileIdentity.capture(at: targetURL),
                   diskIdentity == previousIdentity,
                   diskIdentity.size == Int64(data.count) {
                    newEntries.append(VaultV2DocumentEntry(
                        id: document.id,
                        title: document.title,
                        kind: document.kind,
                        relativePath: planned.relativePath,
                        folderPath: planned.folderPath,
                        contentHash: contentHash,
                        fileIdentity: diskIdentity
                    ))
                    writtenPaths.insert(planned.relativePath.lowercased())
                    verifiedUnchangedDocumentIDs.insert(document.id)
                    continue
                }

                let previousBytes: Data? = files.fileExists(at: targetURL) ? try? files.read(targetURL) : nil
                if let expectedBase = expectedContentHashes?[document.id],
                   let previous = previousEntriesByID[document.id],
                   previous.relativePath == planned.relativePath {
                    if let previousBytes {
                        let actualHash = ProjectDigest.hash(previousBytes)
                        if actualHash != expectedBase {
                            throw VaultV2OptimisticConflictError(
                                documentID: document.id,
                                relativePath: planned.relativePath,
                                expectedBaseHash: expectedBase,
                                actualDiskHash: actualHash,
                                diskBody: Self.lossyUTF8String(previousBytes),
                                isExternalDeletion: false
                            )
                        }
                    } else {
                        throw VaultV2OptimisticConflictError(
                            documentID: document.id,
                            relativePath: planned.relativePath,
                            expectedBaseHash: expectedBase,
                            actualDiskHash: ProjectDigest.hash(Data()),
                            diskBody: "",
                            isExternalDeletion: true
                        )
                    }
                }
                let existingMatchesDisk = previousBytes == data

                if !existingMatchesDisk {
                    try files.createDirectory(at: targetURL.deletingLastPathComponent())
                    recordSelfWrite(relativePath: planned.relativePath, contentHash: contentHash)
                    try files.writeAtomically(data, to: targetURL)
                    rollbackRecords.append((targetURL, data, previousBytes))
                    updatedBodies[document.id] = (data, contentHash)
                }

                let verifiedBytes = try files.read(targetURL)
                guard verifiedBytes == data else {
                    throw ProjectStoreError.damagedFile(planned.relativePath)
                }

                let fileIdentity = try? VaultV2FileIdentity.capture(at: targetURL)
                newEntries.append(VaultV2DocumentEntry(
                    id: document.id,
                    title: document.title,
                    kind: document.kind,
                    relativePath: planned.relativePath,
                    folderPath: planned.folderPath,
                    contentHash: contentHash,
                    fileIdentity: fileIdentity
                ))
                writtenPaths.insert(planned.relativePath.lowercased())
            }

            for preserved in preservedEntries {
                newEntries.append(preserved)
                writtenPaths.insert(preserved.relativePath.lowercased())
                // Keep preserved manifest hashes intact so any un-reconciled external edits remain detectable.
                let preservedURL = try vaultURL(preserved.relativePath)
                let bytes = try files.read(preservedURL)
                guard String(data: bytes, encoding: .utf8) != nil else {
                    throw ProjectStoreError.damagedFile(preserved.relativePath)
                }
                verifiedUnchangedDocumentIDs.insert(preserved.id)
            }

            // Durable userData records inside .purlory/user-data/
            var userDataRecords: [String: ProjectFileRecord] = [:]
            for (key, data) in project.userData.sorted(by: { $0.key < $1.key }) {
                let hash = ProjectDigest.hash(data)
                let path = try VaultV2Layout.userDataRelativePath(key: key, contentHash: hash)
                try writeImmutableUnlocked(data, relativePath: path)
                userDataRecords[key] = ProjectFileRecord(relativePath: path, contentHash: hash)
            }

            // Durable assets inside .purlory/assets/
            var assets = oldManifest?.assets ?? []
            for (reference, data) in importedAssets.sorted(by: { $0.key < $1.key }) {
                try VaultV2PathSafety.validateRelative(reference)
                let hash = ProjectDigest.hash(data)
                let path = try VaultV2Layout.assetRelativePath(contentHash: hash)
                try writeImmutableUnlocked(data, relativePath: path)
                let record = ProjectAssetRecord(
                    reference: reference,
                    file: ProjectFileRecord(relativePath: path, contentHash: hash)
                )
                if let index = assets.firstIndex(where: { $0.reference == reference }) {
                    assets[index] = record
                } else {
                    assets.append(record)
                }
            }

            // Durable legacySource archive inside .purlory/
            var legacyRecord = oldManifest?.legacySource
            if let legacySource {
                let hash = ProjectDigest.hash(legacySource)
                let path = try VaultV2Layout.legacySourceRelativePath(contentHash: hash)
                try writeImmutableUnlocked(legacySource, relativePath: path)
                legacyRecord = ProjectFileRecord(relativePath: path, contentHash: hash)
            }

            let persistedDocIDs = Set(newEntries.map(\.id))
            let manifest = VaultV2Manifest(
                schemaVersion: VaultV2Manifest.currentSchemaVersion,
                vaultFormat: VaultV2Layout.manifestFormatIdentifier,
                id: project.id,
                title: project.title,
                mode: project.mode,
                documents: newEntries,
                trashedDocumentIDs: project.trashedDocumentIDs.union(preservedTrashedIDs).intersection(persistedDocIDs),
                assets: assets,
                legacySource: legacyRecord,
                userData: userDataRecords
            )

            // Verify all durable files before committing manifest (skipping unchanged docs already verified via lstat
            // identity + contentHash)
            _ = try materializeUnlocked(
                manifest,
                verifyDocumentHashes: true,
                skippingVerifiedDocumentIDs: verifiedUnchangedDocumentIDs
            )
            try commitManifestUnlocked(manifest)
            if syncConflictDrafts, !updatedBodies.isEmpty {
                try syncCloudKitConflictDraftsUnlocked(updatedBodies: updatedBodies)
            }
            committedManifest = manifest
        } catch {
            for record in rollbackRecords.reversed() {
                rollbackFileUnlocked(
                    at: record.url,
                    writtenBytes: record.writtenBytes,
                    previousBytes: record.previousBytes
                )
            }
            throw error
        }
        // Post-commit retirements run outside the pre-commit rollback block so already-committed
        // sibling documents stay consistent with the committed manifest even if retirement conflicts.
        return try finalizeObsoleteRetirements(
            oldManifest: oldManifest,
            manifest: committedManifest,
            projectID: project.id,
            incomingIDs: incomingIDs,
            writtenPaths: writtenPaths,
            skipOverwriteDocumentIDs: skipOverwriteDocumentIDs,
            allowDocumentRemovalIDs: allowDocumentRemovalIDs
        )
    }

    private func finalizeObsoleteRetirements(
        oldManifest: VaultV2Manifest?,
        manifest: VaultV2Manifest,
        projectID: WritingProjectID,
        incomingIDs: Set<WritingDocumentID>,
        writtenPaths: Set<String>,
        skipOverwriteDocumentIDs: Set<WritingDocumentID>,
        allowDocumentRemovalIDs: Set<WritingDocumentID>
    ) throws -> VaultV2Manifest {
        guard let oldManifest else { return manifest }
        var firstConflict: VaultV2OptimisticConflictError?
        for oldEntry in oldManifest.documents {
            guard !skipOverwriteDocumentIDs.contains(oldEntry.id) else { continue }
            let explicitlyRemoved = allowDocumentRemovalIDs.contains(oldEntry.id)
            let vacatedByRenameOrMove = incomingIDs.contains(oldEntry.id)
                && !writtenPaths.contains(oldEntry.relativePath.lowercased())
            guard explicitlyRemoved || vacatedByRenameOrMove else { continue }
            let result = try safelyRetireObsoleteFileUnlocked(entry: oldEntry, projectID: projectID)
            switch result {
            case .missing, .retired:
                break
            case .externalEditDetected(let docID, let relPath, let expectedHash, let actualHash, let diskBody):
                if firstConflict == nil {
                    firstConflict = VaultV2OptimisticConflictError(
                        documentID: docID,
                        relativePath: relPath,
                        expectedBaseHash: expectedHash,
                        actualDiskHash: actualHash,
                        diskBody: diskBody,
                        isExternalDeletion: false
                    )
                }
            case .unsafeEntry(let docID, let relPath, let expectedHash):
                if firstConflict == nil {
                    firstConflict = VaultV2OptimisticConflictError(
                        documentID: docID,
                        relativePath: relPath,
                        expectedBaseHash: expectedHash,
                        actualDiskHash: "",
                        diskBody: "",
                        isExternalDeletion: false
                    )
                }
            }
        }
        if let firstConflict {
            throw firstConflict
        }
        return manifest
    }

    private func syncCloudKitConflictDraftsUnlocked(
        updatedBodies: [WritingDocumentID: (data: Data, contentHash: String)]
    ) throws {
        guard !updatedBodies.isEmpty else { return }
        let ckURL = try vaultURL(VaultSyncExclusionRules.cloudKitStateRelativePath)
        guard files.fileExists(at: ckURL) else { return }
        let data = try files.read(ckURL)
        guard var state = try? JSONDecoder().decode(VaultCloudKitStateSerialization.self, from: data),
              !state.unresolvedConflicts.isEmpty
        else { return }
        var changed = false
        for idx in state.unresolvedConflicts.indices {
            let existing = state.unresolvedConflicts[idx]
            guard let docID = existing.documentID,
                  let updated = updatedBodies[docID]
            else { continue }
            if existing.localData != updated.data
                || existing.localContentHash != updated.contentHash
                || existing.diskBaselineHash != updated.contentHash {
                state.unresolvedConflicts[idx] = VaultCloudKitConflict(
                    id: existing.id,
                    recordID: existing.recordID,
                    documentID: existing.documentID,
                    relativePath: existing.relativePath,
                    title: existing.title,
                    folderPath: existing.folderPath,
                    documentKind: existing.documentKind,
                    userDataKey: existing.userDataKey,
                    assetReference: existing.assetReference,
                    localData: updated.data,
                    remoteData: existing.remoteData,
                    localContentHash: updated.contentHash,
                    remoteContentHash: existing.remoteContentHash,
                    baseContentHash: existing.baseContentHash,
                    remoteChangeTag: existing.remoteChangeTag,
                    remoteDeviceID: existing.remoteDeviceID,
                    detectedAt: existing.detectedAt,
                    isRemoteDeletion: existing.isRemoteDeletion,
                    diskBaselineHash: updated.contentHash
                )
                changed = true
            }
        }
        guard changed else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try files.writeAtomically(try encoder.encode(state), to: ckURL)
    }

    private func commitManifestUnlocked(_ manifest: VaultV2Manifest) throws {
        let manifestURL = try vaultURL(VaultV2Layout.manifestRelativePath)
        let oldData = files.fileExists(at: manifestURL) ? try files.read(manifestURL) : nil

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let encoded = try encoder.encode(manifest)

        if encoded != oldData {
            if let oldData {
                try files.writeAtomically(
                    oldData,
                    to: try vaultURL(VaultV2Layout.previousManifestRelativePath)
                )
            }
            try Task.checkCancellation()
            try files.writeAtomically(encoded, to: manifestURL)
        }
    }

    private func readManifestUnlocked(
        relativePath: String = VaultV2Layout.manifestRelativePath
    ) throws -> VaultV2Manifest {
        let url = try vaultURL(relativePath)
        let manifest = try JSONDecoder().decode(VaultV2Manifest.self, from: files.read(url))
        guard manifest.schemaVersion == VaultV2Manifest.currentSchemaVersion,
              manifest.vaultFormat == VaultV2Manifest.formatIdentifier
        else {
            throw ProjectStoreError.unsupportedSchema(manifest.schemaVersion)
        }

        let documentIDs = Set(manifest.documents.map(\.id))
        guard documentIDs.count == manifest.documents.count,
              manifest.trashedDocumentIDs.isSubset(of: documentIDs),
              Set(manifest.assets.map(\.reference)).count == manifest.assets.count
        else {
            throw ProjectStoreError.invalidManifest
        }

        var seenPaths = Set<String>()
        for entry in manifest.documents {
            try VaultV2PathSafety.validateRelative(entry.relativePath)
            guard ProjectDigest.isValid(entry.contentHash),
                  seenPaths.insert(entry.relativePath.lowercased()).inserted
            else {
                throw ProjectStoreError.invalidManifest
            }
        }

        for asset in manifest.assets {
            try VaultV2PathSafety.validateRelative(asset.reference)
            guard asset.file.relativePath == (try VaultV2Layout.assetRelativePath(contentHash: asset.file.contentHash))
            else {
                throw ProjectStoreError.invalidManifest
            }
        }

        if let legacy = manifest.legacySource,
           legacy.relativePath != (try VaultV2Layout.legacySourceRelativePath(contentHash: legacy.contentHash)) {
            throw ProjectStoreError.invalidManifest
        }

        for (key, record) in manifest.userData {
            guard record.relativePath == (try VaultV2Layout.userDataRelativePath(
                key: key,
                contentHash: record.contentHash
            )) else {
                throw ProjectStoreError.invalidManifest
            }
        }

        return manifest
    }

    private func materializeUnlocked(
        _ manifest: VaultV2Manifest,
        verifyDocumentHashes: Bool,
        missingBodyFallbacks: [WritingDocumentID: String] = [:],
        skippingVerifiedDocumentIDs: Set<WritingDocumentID> = []
    ) throws -> WritingProject {
        var documents: [WritingDocument] = []
        documents.reserveCapacity(manifest.documents.count)

        for entry in manifest.documents {
            try Task.checkCancellation()
            if skippingVerifiedDocumentIDs.contains(entry.id) {
                continue
            }
            let url = try vaultURL(entry.relativePath)
            if !verifyDocumentHashes, !files.fileExists(at: url), let fallbackBody = missingBodyFallbacks[entry.id] {
                documents.append(WritingDocument(
                    id: entry.id,
                    title: entry.title,
                    body: fallbackBody,
                    kind: entry.kind
                ))
                continue
            }
            let data = try files.read(url)
            if verifyDocumentHashes {
                guard ProjectDigest.hash(data) == entry.contentHash else {
                    throw ProjectStoreError.damagedFile(entry.relativePath)
                }
            }
            guard let body = String(data: data, encoding: .utf8) else {
                throw ProjectStoreError.damagedFile(entry.relativePath)
            }
            documents.append(WritingDocument(id: entry.id, title: entry.title, body: body, kind: entry.kind))
        }

        for asset in manifest.assets {
            try Task.checkCancellation()
            _ = try readVerifiedUnlocked(asset.file)
        }

        if let legacy = manifest.legacySource {
            _ = try readVerifiedUnlocked(legacy)
        }

        var userData: [String: Data] = [:]
        for (key, record) in manifest.userData {
            try Task.checkCancellation()
            userData[key] = try readVerifiedUnlocked(record)
        }

        return WritingProject(
            id: manifest.id,
            title: manifest.title,
            mode: manifest.mode,
            documents: documents,
            trashedDocumentIDs: manifest.trashedDocumentIDs,
            userData: userData
        )
    }

    private func readVerifiedUnlocked(_ record: ProjectFileRecord) throws -> Data {
        guard ProjectDigest.isValid(record.contentHash) else {
            throw ProjectStoreError.invalidManifest
        }
        let url = try vaultURL(record.relativePath)
        let data = try files.read(url)
        guard ProjectDigest.hash(data) == record.contentHash else {
            throw ProjectStoreError.damagedFile(record.relativePath)
        }
        return data
    }

    private func writeImmutableUnlocked(_ data: Data, relativePath: String) throws {
        try Task.checkCancellation()
        let url = try vaultURL(relativePath)
        if files.fileExists(at: url) {
            guard try files.read(url) == data else {
                throw ProjectStoreError.damagedFile(relativePath)
            }
            return
        }
        try files.createDirectory(at: url.deletingLastPathComponent())
        try files.writeAtomically(data, to: url)
        guard try files.read(url) == data else {
            throw ProjectStoreError.damagedFile(relativePath)
        }
    }

    private func validateDocumentExistsUnlocked(_ documentID: WritingDocumentID) throws {
        let manifest = try readManifestUnlocked()
        guard manifest.documents.contains(where: { $0.id == documentID }) else {
            throw ProjectStoreError.invalidManifest
        }
    }

    private func vaultURL(_ relativePath: String) throws -> URL {
        try VaultV2PathSafety.checked(relativePath, under: vaultRoot)
    }

    private func rollbackFileUnlocked(
        at url: URL,
        writtenBytes: Data,
        previousBytes: Data?
    ) {
        // Only roll back if the on-disk bytes still match what we wrote so a concurrent external edit
        // is never clobbered.
        guard files.fileExists(at: url),
              let currentBytes = try? files.read(url),
              currentBytes == writtenBytes
        else { return }
        if let previousBytes {
            try? files.writeAtomically(previousBytes, to: url)
        } else {
            try? VaultV2PathSafety.rejectSymlink(url)
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func withVaultLock<T>(
        createIfMissing: Bool = false,
        readOnly: Bool = false,
        _ operation: () throws -> T
    ) throws -> T {
        try Task.checkCancellation()
        try VaultV2PathSafety.rejectSymlink(vaultRoot)
        let sidecarDir = try vaultURL(VaultV2Layout.sidecarDirectory)
        if createIfMissing, !readOnly {
            try files.createDirectory(at: vaultRoot)
            try files.createDirectory(at: sidecarDir)
        } else {
            guard files.fileExists(at: vaultRoot), files.fileExists(at: sidecarDir) else {
                throw CocoaError(.fileReadNoSuchFile)
            }
            try VaultV2PathSafety.rejectSymlink(sidecarDir)
        }
        let lockURL = try vaultURL(VaultV2Layout.lockRelativePath)
        if readOnly {
            let descriptor = open(lockURL.path, O_RDONLY | O_NOFOLLOW)
            if descriptor < 0 {
                if errno == ENOENT {
                    try Task.checkCancellation()
                    return try operation()
                }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            defer { close(descriptor) }
            guard flock(descriptor, LOCK_SH) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            defer { flock(descriptor, LOCK_UN) }
            try Task.checkCancellation()
            return try operation()
        }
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
}

private extension VaultV2Layout {
    static var manifestFormatIdentifier: String {
        VaultV2Manifest.formatIdentifier
    }
}
