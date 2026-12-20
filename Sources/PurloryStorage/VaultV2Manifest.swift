import Darwin
import Foundation
import PurloryFoundation

/// POSIX filesystem identity used to preserve persistent `WritingDocumentID` across external renames/moves.
public struct VaultV2FileIdentity: Codable, Equatable, Sendable {
    public var device: Int32
    public var inode: UInt64
    public var size: Int64
    public var modifiedSeconds: Int
    public var modifiedNanoseconds: Int

    public init(
        device: Int32,
        inode: UInt64,
        size: Int64,
        modifiedSeconds: Int,
        modifiedNanoseconds: Int
    ) {
        self.device = device
        self.inode = inode
        self.size = size
        self.modifiedSeconds = modifiedSeconds
        self.modifiedNanoseconds = modifiedNanoseconds
    }

    public func matchesFileNode(_ other: VaultV2FileIdentity) -> Bool {
        device == other.device && inode == other.inode
    }

    /// Captures lstat metadata without following symbolic links.
    public static func capture(at url: URL) throws -> VaultV2FileIdentity {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else {
            throw ProjectStoreError.unsafePath(url.path)
        }
        return VaultV2FileIdentity(
            device: info.st_dev,
            inode: info.st_ino,
            size: info.st_size,
            modifiedSeconds: info.st_mtimespec.tv_sec,
            modifiedNanoseconds: info.st_mtimespec.tv_nsec
        )
    }
}

/// Maps a persistent `WritingDocumentID` to its human-readable `.md` path and content digest.
/// Persistent identity (`id`) is strictly distinct from content digest (`contentHash` / `SceneContentVersion`).
public struct VaultV2DocumentEntry: Codable, Equatable, Sendable {
    public var id: WritingDocumentID
    public var title: String
    public var kind: WritingDocument.Kind
    public var relativePath: String
    public var folderPath: String
    public var contentHash: String
    public var fileIdentity: VaultV2FileIdentity?

    public init(
        id: WritingDocumentID,
        title: String,
        kind: WritingDocument.Kind,
        relativePath: String,
        folderPath: String,
        contentHash: String,
        fileIdentity: VaultV2FileIdentity? = nil
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.relativePath = relativePath
        self.folderPath = folderPath
        self.contentHash = contentHash
        self.fileIdentity = fileIdentity
    }

    public var contentVersion: SceneContentVersion {
        SceneContentVersion(rawValue: contentHash)
    }
}

/// Durable project metadata stored at `.purlory/project.json`.
/// Manuscript `.md` files remain pure CommonMark; rebuildable intelligence lives separately under `.purlory/cache/` and
/// `.purlory/knowledge.sqlite3`.
public struct VaultV2Manifest: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 2
    public static let formatIdentifier = "purlory-vault-v2"

    public var schemaVersion: Int = currentSchemaVersion
    public var vaultFormat: String = formatIdentifier
    public var id: WritingProjectID
    public var title: String
    public var mode: WritingMode
    public var documents: [VaultV2DocumentEntry]
    public var trashedDocumentIDs: Set<WritingDocumentID> = []
    public var assets: [ProjectAssetRecord] = []
    public var legacySource: ProjectFileRecord?
    public var userData: [String: ProjectFileRecord] = [:]

    public init(
        schemaVersion: Int = currentSchemaVersion,
        vaultFormat: String = formatIdentifier,
        id: WritingProjectID,
        title: String,
        mode: WritingMode,
        documents: [VaultV2DocumentEntry],
        trashedDocumentIDs: Set<WritingDocumentID> = [],
        assets: [ProjectAssetRecord] = [],
        legacySource: ProjectFileRecord? = nil,
        userData: [String: ProjectFileRecord] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.vaultFormat = vaultFormat
        self.id = id
        self.title = title
        self.mode = mode
        self.documents = documents
        self.trashedDocumentIDs = trashedDocumentIDs
        self.assets = assets
        self.legacySource = legacySource
        self.userData = userData
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case vaultFormat
        case id
        case title
        case mode
        case documents
        case trashedDocumentIDs
        case assets
        case legacySource
        case userData
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        vaultFormat = try container.decode(String.self, forKey: .vaultFormat)
        id = try container.decode(WritingProjectID.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        mode = try container.decode(WritingMode.self, forKey: .mode)
        documents = try container.decode([VaultV2DocumentEntry].self, forKey: .documents)
        trashedDocumentIDs = try container.decodeIfPresent(
            Set<WritingDocumentID>.self, forKey: .trashedDocumentIDs
        ) ?? []
        assets = try container.decodeIfPresent([ProjectAssetRecord].self, forKey: .assets) ?? []
        legacySource = try container.decodeIfPresent(ProjectFileRecord.self, forKey: .legacySource)
        userData = try container.decodeIfPresent([String: ProjectFileRecord].self, forKey: .userData) ?? [:]
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(vaultFormat, forKey: .vaultFormat)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(mode, forKey: .mode)
        try container.encode(documents, forKey: .documents)
        try container.encode(
            trashedDocumentIDs.sorted { $0.rawValue.uuidString < $1.rawValue.uuidString },
            forKey: .trashedDocumentIDs
        )
        try container.encode(assets, forKey: .assets)
        try container.encodeIfPresent(legacySource, forKey: .legacySource)
        try container.encode(userData, forKey: .userData)
    }

    public func canonicalFingerprint() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return ProjectDigest.hash(try encoder.encode(self))
    }
}

// MARK: - Cache Cleanup & External Reconciliation Types

public struct VaultV2CacheCleanupResult: Equatable, Sendable {
    public let removedItemCount: Int
    public let removedPaths: [String]

    public init(removedItemCount: Int, removedPaths: [String]) {
        self.removedItemCount = removedItemCount
        self.removedPaths = removedPaths
    }
}

public enum VaultV2EditorBufferState: Equatable, Sendable {
    case clean(knownContentHash: String)
    case dirty(unsavedBody: String, baseContentHash: String)
}

public struct VaultV2ReloadPayload: Equatable, Sendable {
    public let projectID: WritingProjectID
    public let generation: UInt64
    public let documentID: WritingDocumentID
    public let relativePath: String
    public let title: String
    public let body: String
    public let contentHash: String
    public let fileIdentity: VaultV2FileIdentity?

    public init(
        projectID: WritingProjectID,
        generation: UInt64,
        documentID: WritingDocumentID,
        relativePath: String,
        title: String,
        body: String,
        contentHash: String,
        fileIdentity: VaultV2FileIdentity?
    ) {
        self.projectID = projectID
        self.generation = generation
        self.documentID = documentID
        self.relativePath = relativePath
        self.title = title
        self.body = body
        self.contentHash = contentHash
        self.fileIdentity = fileIdentity
    }
}

public struct VaultV2Conflict: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let projectID: WritingProjectID
    public let generation: UInt64
    public let documentID: WritingDocumentID
    public let relativePath: String
    public let localUnsavedBody: String
    public let externalDiskBody: String
    public let baseContentHash: String
    public let externalContentHash: String
    public let isExternalDeletion: Bool

    public init(
        id: UUID = UUID(),
        projectID: WritingProjectID,
        generation: UInt64,
        documentID: WritingDocumentID,
        relativePath: String,
        localUnsavedBody: String,
        externalDiskBody: String,
        baseContentHash: String,
        externalContentHash: String,
        isExternalDeletion: Bool = false
    ) {
        self.id = id
        self.projectID = projectID
        self.generation = generation
        self.documentID = documentID
        self.relativePath = relativePath
        self.localUnsavedBody = localUnsavedBody
        self.externalDiskBody = externalDiskBody
        self.baseContentHash = baseContentHash
        self.externalContentHash = externalContentHash
        self.isExternalDeletion = isExternalDeletion
    }

    private enum CodingKeys: String, CodingKey {
        case id, projectID, generation, documentID, relativePath, localUnsavedBody, externalDiskBody, baseContentHash,
             externalContentHash, isExternalDeletion
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        projectID = try container.decode(WritingProjectID.self, forKey: .projectID)
        generation = try container.decode(UInt64.self, forKey: .generation)
        documentID = try container.decode(WritingDocumentID.self, forKey: .documentID)
        relativePath = try container.decode(String.self, forKey: .relativePath)
        localUnsavedBody = try container.decode(String.self, forKey: .localUnsavedBody)
        externalDiskBody = try container.decode(String.self, forKey: .externalDiskBody)
        baseContentHash = try container.decode(String.self, forKey: .baseContentHash)
        externalContentHash = try container.decode(String.self, forKey: .externalContentHash)
        isExternalDeletion = try container.decodeIfPresent(Bool.self, forKey: .isExternalDeletion) ?? false
    }
}

public enum VaultV2ConflictResolution: Equatable, Sendable {
    case keepLocal
    case acceptExternal
    case saveBothAsCopy(copyTitle: String)
}

public struct VaultV2ExternalDocument: Equatable, Sendable {
    public let projectID: WritingProjectID
    public let generation: UInt64
    public let documentID: WritingDocumentID
    public let relativePath: String
    public let folderPath: String
    public let title: String
    public let kind: WritingDocument.Kind
    public let body: String
    public let contentHash: String
    public let fileIdentity: VaultV2FileIdentity?

    public init(
        projectID: WritingProjectID,
        generation: UInt64,
        documentID: WritingDocumentID,
        relativePath: String,
        folderPath: String,
        title: String,
        kind: WritingDocument.Kind,
        body: String,
        contentHash: String,
        fileIdentity: VaultV2FileIdentity?
    ) {
        self.projectID = projectID
        self.generation = generation
        self.documentID = documentID
        self.relativePath = relativePath
        self.folderPath = folderPath
        self.title = title
        self.kind = kind
        self.body = body
        self.contentHash = contentHash
        self.fileIdentity = fileIdentity
    }
}

public struct VaultV2DeletedDocument: Equatable, Sendable {
    public let projectID: WritingProjectID
    public let generation: UInt64
    public let documentID: WritingDocumentID
    public let relativePath: String
    public let title: String

    public init(
        projectID: WritingProjectID,
        generation: UInt64,
        documentID: WritingDocumentID,
        relativePath: String,
        title: String
    ) {
        self.projectID = projectID
        self.generation = generation
        self.documentID = documentID
        self.relativePath = relativePath
        self.title = title
    }
}

public struct VaultV2MovedDocument: Equatable, Sendable {
    public let projectID: WritingProjectID
    public let generation: UInt64
    public let documentID: WritingDocumentID
    public let oldRelativePath: String
    public let newRelativePath: String
    public let newFolderPath: String
    public let newTitle: String
    public let contentHash: String

    public init(
        projectID: WritingProjectID,
        generation: UInt64,
        documentID: WritingDocumentID,
        oldRelativePath: String,
        newRelativePath: String,
        newFolderPath: String,
        newTitle: String,
        contentHash: String
    ) {
        self.projectID = projectID
        self.generation = generation
        self.documentID = documentID
        self.oldRelativePath = oldRelativePath
        self.newRelativePath = newRelativePath
        self.newFolderPath = newFolderPath
        self.newTitle = newTitle
        self.contentHash = contentHash
    }
}

public enum VaultV2ExternalChangeEvent: Equatable, Sendable {
    case autoReload(VaultV2ReloadPayload)
    case conflict(VaultV2Conflict)
    case documentCreated(VaultV2ExternalDocument)
    case documentDeleted(VaultV2DeletedDocument)
    case documentMoved(VaultV2MovedDocument)
    case securityViolation(path: String, reason: String)
}

public struct VaultV2ReconcileResult: Equatable, Sendable {
    public let project: WritingProject
    public let manifest: VaultV2Manifest
    public let events: [VaultV2ExternalChangeEvent]

    public init(
        project: WritingProject,
        manifest: VaultV2Manifest,
        events: [VaultV2ExternalChangeEvent]
    ) {
        self.project = project
        self.manifest = manifest
        self.events = events
    }
}

/// Thrown when an on-disk Vault v2 `.md` file changed outside Purlory since the caller's last synced baseline hash.
public struct VaultV2OptimisticConflictError: Error, LocalizedError, Equatable, Sendable {
    public let documentID: WritingDocumentID
    public let relativePath: String
    public let expectedBaseHash: String
    public let actualDiskHash: String
    public let diskBody: String
    public let isExternalDeletion: Bool

    public init(
        documentID: WritingDocumentID,
        relativePath: String,
        expectedBaseHash: String,
        actualDiskHash: String,
        diskBody: String,
        isExternalDeletion: Bool
    ) {
        self.documentID = documentID
        self.relativePath = relativePath
        self.expectedBaseHash = expectedBaseHash
        self.actualDiskHash = actualDiskHash
        self.diskBody = diskBody
        self.isExternalDeletion = isExternalDeletion
    }

    public var errorDescription: String? {
        if isExternalDeletion {
            return "외부에서 ‘\(relativePath)’ 파일이 삭제되거나 이동되어 자동 덮어쓰기를 중단했습니다."
        }
        return "외부에서 ‘\(relativePath)’ 파일이 수정되어 저장되지 않은 편집 내용과 충돌했습니다."
    }
}
