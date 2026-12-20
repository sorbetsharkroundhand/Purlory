import CloudKit
import CryptoKit
import Foundation
import os
import PurloryFoundation
import Security

/// Runtime entitlement probe ensuring `AppleCKSyncEngineTransport` fails closed gracefully in
/// unentitled builds (e.g. SwiftPM CLI runners or ad-hoc unsigned bundles) without calling `CKContainer`.
public enum VaultCloudKitEntitlementProbe {
    public static func hasCloudKitContainerEntitlement(
        containerIdentifier: String = "iCloud.app.purlory"
    ) -> Bool {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        guard let containers = SecTaskCopyValueForEntitlement(
            task,
            "com.apple.developer.icloud-container-identifiers" as CFString,
            nil
        ) as? [String],
            containers.contains(containerIdentifier)
        else { return false }

        guard let services = SecTaskCopyValueForEntitlement(
            task,
            "com.apple.developer.icloud-services" as CFString,
            nil
        ) as? [String],
            services.contains("CloudKit")
        else { return false }

        return true
    }
}

// MARK: - CloudKit Sync Domain Types

public enum VaultCloudKitRecordType: String, Codable, Equatable, Sendable {
    case projectMetadata = "PurloryProjectMetadata"
    case document = "PurloryDocument"
    case userData = "PurloryUserData"
    case asset = "PurloryAsset"
}

public struct VaultCloudKitRecordID: Codable, Hashable, Sendable {
    public let zoneName: String
    public let recordName: String
    public let recordType: VaultCloudKitRecordType

    public init(zoneName: String, recordName: String, recordType: VaultCloudKitRecordType) {
        self.zoneName = zoneName
        self.recordName = recordName
        self.recordType = recordType
    }
}

/// Durable CloudKit sync record representing a single plain-text `.md` document,
/// project metadata envelope, user-data decision, or imported asset.
/// Derived intelligence, lock files, sync state, and `.git/` internals are NEVER represented here.
public struct VaultCloudKitRecord: Codable, Equatable, Sendable {
    public let id: VaultCloudKitRecordID
    public let relativePath: String
    public let documentID: WritingDocumentID?
    public let title: String?
    public let documentKind: WritingDocument.Kind?
    public let folderPath: String?
    public let userDataKey: String?
    public let assetReference: String?
    public let payload: Data
    public let contentHash: String
    public var serverChangeTag: String?
    public let modifiedAt: Date
    public let originDeviceID: String
    public let isDeleted: Bool

    public init(
        id: VaultCloudKitRecordID,
        relativePath: String,
        documentID: WritingDocumentID? = nil,
        title: String? = nil,
        documentKind: WritingDocument.Kind? = nil,
        folderPath: String? = nil,
        userDataKey: String? = nil,
        assetReference: String? = nil,
        payload: Data,
        contentHash: String,
        serverChangeTag: String? = nil,
        modifiedAt: Date = .now,
        originDeviceID: String,
        isDeleted: Bool = false
    ) {
        self.id = id
        self.relativePath = relativePath
        self.documentID = documentID
        self.title = title
        self.documentKind = documentKind
        self.folderPath = folderPath
        self.userDataKey = userDataKey
        self.assetReference = assetReference
        self.payload = payload
        self.contentHash = contentHash
        self.serverChangeTag = serverChangeTag
        self.modifiedAt = modifiedAt
        self.originDeviceID = originDeviceID
        self.isDeleted = isDeleted
    }
}

public struct VaultCloudKitPendingChange: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: Codable, Equatable, Sendable {
        case save(VaultCloudKitRecord)
        case delete(VaultCloudKitRecordID)
    }

    public let id: UUID
    public let kind: Kind
    public let baseContentHash: String?
    public let enqueuedAt: Date

    public init(
        id: UUID = UUID(),
        kind: Kind,
        baseContentHash: String? = nil,
        enqueuedAt: Date = .now
    ) {
        self.id = id
        self.kind = kind
        self.baseContentHash = baseContentHash
        self.enqueuedAt = enqueuedAt
    }

    public var recordID: VaultCloudKitRecordID {
        switch kind {
        case .save(let record): record.id
        case .delete(let id): id
        }
    }
}

public struct VaultCloudKitServerConflict: Codable, Equatable, Sendable {
    public let localRecord: VaultCloudKitRecord
    public let serverRecord: VaultCloudKitRecord
    public let ancestorContentHash: String?

    public init(
        localRecord: VaultCloudKitRecord,
        serverRecord: VaultCloudKitRecord,
        ancestorContentHash: String? = nil
    ) {
        self.localRecord = localRecord
        self.serverRecord = serverRecord
        self.ancestorContentHash = ancestorContentHash
    }
}

/// Non-destructive multi-device CloudKit conflict record, strictly distinct from FSEvents `VaultV2Conflict`.
public struct VaultCloudKitConflict: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let recordID: VaultCloudKitRecordID
    public let documentID: WritingDocumentID?
    public let relativePath: String
    public let title: String
    public let folderPath: String
    public let documentKind: WritingDocument.Kind?
    public let userDataKey: String?
    public let assetReference: String?
    public let localData: Data
    public let remoteData: Data
    public let localContentHash: String
    public let remoteContentHash: String
    public let baseContentHash: String?
    public let remoteChangeTag: String?
    public let remoteDeviceID: String
    public let detectedAt: Date
    public let isRemoteDeletion: Bool
    /// Raw on-disk byte SHA-256 captured when the conflict was first recorded, kept distinct from
    /// `localContentHash` (which tracks later editor drafts and document revision digests).
    public let diskBaselineHash: String?

    public init(
        id: UUID = UUID(),
        recordID: VaultCloudKitRecordID,
        documentID: WritingDocumentID? = nil,
        relativePath: String,
        title: String,
        folderPath: String = "",
        documentKind: WritingDocument.Kind? = nil,
        userDataKey: String? = nil,
        assetReference: String? = nil,
        localData: Data,
        remoteData: Data,
        localContentHash: String,
        remoteContentHash: String,
        baseContentHash: String? = nil,
        remoteChangeTag: String? = nil,
        remoteDeviceID: String,
        detectedAt: Date = .now,
        isRemoteDeletion: Bool = false,
        diskBaselineHash: String? = nil
    ) {
        self.id = id
        self.recordID = recordID
        self.documentID = documentID
        self.relativePath = relativePath
        self.title = title
        self.folderPath = folderPath
        self.documentKind = documentKind
        self.userDataKey = userDataKey
        self.assetReference = assetReference
        self.localData = localData
        self.remoteData = remoteData
        self.localContentHash = localContentHash
        self.remoteContentHash = remoteContentHash
        self.baseContentHash = baseContentHash
        self.remoteChangeTag = remoteChangeTag
        self.remoteDeviceID = remoteDeviceID
        self.detectedAt = detectedAt
        self.isRemoteDeletion = isRemoteDeletion
        self.diskBaselineHash = diskBaselineHash
    }

    private enum CodingKeys: String, CodingKey {
        case id, recordID, documentID, relativePath, title, folderPath, documentKind
        case userDataKey, assetReference, localData, remoteData
        case localContentHash, remoteContentHash, baseContentHash
        case remoteChangeTag, remoteDeviceID, detectedAt, isRemoteDeletion, diskBaselineHash
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        recordID = try container.decode(VaultCloudKitRecordID.self, forKey: .recordID)
        documentID = try container.decodeIfPresent(WritingDocumentID.self, forKey: .documentID)
        relativePath = try container.decode(String.self, forKey: .relativePath)
        title = try container.decode(String.self, forKey: .title)
        folderPath = try container.decodeIfPresent(String.self, forKey: .folderPath) ?? ""
        documentKind = try container.decodeIfPresent(WritingDocument.Kind.self, forKey: .documentKind)
        userDataKey = try container.decodeIfPresent(String.self, forKey: .userDataKey)
        assetReference = try container.decodeIfPresent(String.self, forKey: .assetReference)
        localData = try container.decode(Data.self, forKey: .localData)
        remoteData = try container.decode(Data.self, forKey: .remoteData)
        localContentHash = try container.decode(String.self, forKey: .localContentHash)
        remoteContentHash = try container.decode(String.self, forKey: .remoteContentHash)
        baseContentHash = try container.decodeIfPresent(String.self, forKey: .baseContentHash)
        remoteChangeTag = try container.decodeIfPresent(String.self, forKey: .remoteChangeTag)
        remoteDeviceID = try container.decode(String.self, forKey: .remoteDeviceID)
        detectedAt = try container.decode(Date.self, forKey: .detectedAt)
        isRemoteDeletion = try container.decodeIfPresent(Bool.self, forKey: .isRemoteDeletion) ?? false
        diskBaselineHash = try container.decodeIfPresent(String.self, forKey: .diskBaselineHash)
    }

    public var localText: String? {
        String(data: localData, encoding: .utf8)
    }

    public var remoteText: String? {
        String(data: remoteData, encoding: .utf8)
    }
}

public enum VaultCloudKitConflictResolution: Equatable, Sendable {
    case keepLocal
    case acceptRemote
    case saveBothAsCopy(copyTitle: String?)
}

/// Three-way snapshot presented to the writer before re-baselining a legacy or double-fault conflict
/// whose `diskBaselineHash` is missing or stale.
public struct VaultCloudKitRebaselinePreview: Equatable, Sendable {
    public let conflictID: UUID
    public let localDraftText: String
    public let currentDiskText: String
    public let currentDiskHash: String?
    public let remoteText: String
    public let isRemoteDeletion: Bool
    public let diskExists: Bool

    public init(
        conflictID: UUID,
        localDraftText: String,
        currentDiskText: String,
        currentDiskHash: String?,
        remoteText: String,
        isRemoteDeletion: Bool,
        diskExists: Bool
    ) {
        self.conflictID = conflictID
        self.localDraftText = localDraftText
        self.currentDiskText = currentDiskText
        self.currentDiskHash = currentDiskHash
        self.remoteText = remoteText
        self.isRemoteDeletion = isRemoteDeletion
        self.diskExists = diskExists
    }
}

public struct VaultCloudKitSendBatchResult: Equatable, Sendable {
    public let savedRecords: [VaultCloudKitRecord]
    public let deletedRecordIDs: [VaultCloudKitRecordID]
    public let conflicts: [VaultCloudKitServerConflict]
    public let failedRetryable: [VaultCloudKitPendingChange]
    public let updatedStateData: Data

    public init(
        savedRecords: [VaultCloudKitRecord],
        deletedRecordIDs: [VaultCloudKitRecordID],
        conflicts: [VaultCloudKitServerConflict],
        failedRetryable: [VaultCloudKitPendingChange],
        updatedStateData: Data
    ) {
        self.savedRecords = savedRecords
        self.deletedRecordIDs = deletedRecordIDs
        self.conflicts = conflicts
        self.failedRetryable = failedRetryable
        self.updatedStateData = updatedStateData
    }
}

public struct VaultCloudKitFetchChangesResult: Equatable, Sendable {
    public let fetchedRecords: [VaultCloudKitRecord]
    public let deletedRecordIDs: [VaultCloudKitRecordID]
    public let updatedStateData: Data

    public init(
        fetchedRecords: [VaultCloudKitRecord],
        deletedRecordIDs: [VaultCloudKitRecordID],
        updatedStateData: Data
    ) {
        self.fetchedRecords = fetchedRecords
        self.deletedRecordIDs = deletedRecordIDs
        self.updatedStateData = updatedStateData
    }
}

/// Durable intent recorded before multi-file CloudKit conflict resolution so interrupted retries
/// reuse the same copy ID/key without duplicating user data.
public struct VaultCloudKitResolutionIntent: Codable, Equatable, Sendable {
    public let conflictID: UUID
    public let plannedCopyDocumentID: WritingDocumentID
    public let plannedUserDataCopyKey: String?
    public let plannedAssetCopyRef: String?
    public let preResolutionDiskHash: String?
    public let createdAt: Date

    public init(
        conflictID: UUID,
        plannedCopyDocumentID: WritingDocumentID,
        plannedUserDataCopyKey: String? = nil,
        plannedAssetCopyRef: String? = nil,
        preResolutionDiskHash: String? = nil,
        createdAt: Date = .now
    ) {
        self.conflictID = conflictID
        self.plannedCopyDocumentID = plannedCopyDocumentID
        self.plannedUserDataCopyKey = plannedUserDataCopyKey
        self.plannedAssetCopyRef = plannedAssetCopyRef
        self.preResolutionDiskHash = preResolutionDiskHash
        self.createdAt = createdAt
    }
}

/// Durable device-local CloudKit sync state persisted at `.purlory/sync/cloudkit-state.json`
/// (explicitly excluded from both Git v2 commits and CloudKit record payloads).
public struct VaultCloudKitStateSerialization: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var version: Int = currentVersion
    public var engineStateData: Data
    public var lastSyncDate: Date?
    public var pendingChanges: [VaultCloudKitPendingChange]
    public var lastSyncedHashes: [String: String]
    public var lastSyncedChangeTags: [String: String]
    public var unresolvedConflicts: [VaultCloudKitConflict]
    public var userDataKeyByRecordName: [String: String]
    public var resolutionIntents: [String: VaultCloudKitResolutionIntent]

    public init(
        version: Int = currentVersion,
        engineStateData: Data = Data(),
        lastSyncDate: Date? = nil,
        pendingChanges: [VaultCloudKitPendingChange] = [],
        lastSyncedHashes: [String: String] = [:],
        lastSyncedChangeTags: [String: String] = [:],
        unresolvedConflicts: [VaultCloudKitConflict] = [],
        userDataKeyByRecordName: [String: String] = [:],
        resolutionIntents: [String: VaultCloudKitResolutionIntent] = [:]
    ) {
        self.version = version
        self.engineStateData = engineStateData
        self.lastSyncDate = lastSyncDate
        self.pendingChanges = pendingChanges
        self.lastSyncedHashes = lastSyncedHashes
        self.lastSyncedChangeTags = lastSyncedChangeTags
        self.unresolvedConflicts = unresolvedConflicts
        self.userDataKeyByRecordName = userDataKeyByRecordName
        self.resolutionIntents = resolutionIntents
    }

    private enum CodingKeys: String, CodingKey {
        case version, engineStateData, lastSyncDate, pendingChanges
        case lastSyncedHashes, lastSyncedChangeTags, unresolvedConflicts
        case userDataKeyByRecordName, resolutionIntents
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedVersion = try container.decode(Int.self, forKey: .version)
        guard decodedVersion == Self.currentVersion else {
            throw DecodingError.dataCorruptedError(
                forKey: .version,
                in: container,
                debugDescription: "Unsupported VaultCloudKitStateSerialization version \(decodedVersion)"
            )
        }
        version = decodedVersion
        engineStateData = try container.decodeIfPresent(Data.self, forKey: .engineStateData) ?? Data()
        lastSyncDate = try container.decodeIfPresent(Date.self, forKey: .lastSyncDate)
        pendingChanges = try container.decodeIfPresent([VaultCloudKitPendingChange].self, forKey: .pendingChanges) ?? []
        lastSyncedHashes = try container.decodeIfPresent([String: String].self, forKey: .lastSyncedHashes) ?? [:]
        lastSyncedChangeTags = try container
            .decodeIfPresent([String: String].self, forKey: .lastSyncedChangeTags) ?? [:]
        unresolvedConflicts = try container
            .decodeIfPresent([VaultCloudKitConflict].self, forKey: .unresolvedConflicts) ?? []
        userDataKeyByRecordName = try container.decodeIfPresent(
            [String: String].self,
            forKey: .userDataKeyByRecordName
        ) ?? [:]
        resolutionIntents = try container.decodeIfPresent(
            [String: VaultCloudKitResolutionIntent].self,
            forKey: .resolutionIntents
        ) ?? [:]
    }
}

public struct VaultCloudKitSyncSummary: Equatable, Sendable {
    public let pushedRecordCount: Int
    public let deletedRecordCount: Int
    public let fetchedRecordCount: Int
    public let conflictCount: Int
    public let syncedAt: Date

    public init(
        pushedRecordCount: Int,
        deletedRecordCount: Int,
        fetchedRecordCount: Int,
        conflictCount: Int,
        syncedAt: Date = .now
    ) {
        self.pushedRecordCount = pushedRecordCount
        self.deletedRecordCount = deletedRecordCount
        self.fetchedRecordCount = fetchedRecordCount
        self.conflictCount = conflictCount
        self.syncedAt = syncedAt
    }
}

public enum VaultCloudKitSyncOutcome: Equatable, Sendable {
    case disabledLocalOnly
    case synced(VaultCloudKitSyncSummary)
    case syncedWithConflicts(VaultCloudKitSyncSummary)
}

// MARK: - Protocol-Abstracted Transport (Wraps CKSyncEngine in Production, Deterministic Mock in Tests)

public protocol VaultCloudKitSyncTransport: Sendable {
    func sendChanges(
        _ changes: [VaultCloudKitPendingChange],
        stateData: Data?
    ) async throws -> VaultCloudKitSendBatchResult

    func fetchChanges(
        stateData: Data?
    ) async throws -> VaultCloudKitFetchChangesResult
}

// MARK: - Production macOS 14+ CKSyncEngine Transport Adapter

/// Lazily initialized Apple CloudKit `CKSyncEngine` transport for Purlory-managed vaults.
/// Never constructed when `VaultSyncPolicy.mode` is `.localOnly` or `.externalFolder`.
public final class AppleCKSyncEngineTransport: VaultCloudKitSyncTransport, @unchecked Sendable {
    package struct PersistedTransportState: Codable, Equatable {
        package static let currentVersion = 1
        package var version: Int
        package var engineStateData: Data
        package var recordSystemFieldsByName: [String: Data]

        package init(
            version: Int = currentVersion,
            engineStateData: Data = Data(),
            recordSystemFieldsByName: [String: Data] = [:]
        ) {
            self.version = version
            self.engineStateData = engineStateData
            self.recordSystemFieldsByName = recordSystemFieldsByName
        }
    }

    private let containerIdentifier: String
    private let zoneName: String
    private let entitlementChecker: @Sendable (String) -> Bool
    private let lock = OSAllocatedUnfairLock(initialState: State())

    private struct State: @unchecked Sendable {
        var engine: CKSyncEngine?
        var delegate: DelegateBridge?
        var hasHydratedInitialState = false
        var latestEngineStateData: Data = Data()
        var recordSystemFieldsByName: [String: Data] = [:]
        var deletedRecordNames: Set<String> = []
        var pendingOutbound: [String: VaultCloudKitPendingChange] = [:]
        var savedRecords: [VaultCloudKitRecord] = []
        var deletedRecordIDs: [VaultCloudKitRecordID] = []
        var conflicts: [VaultCloudKitServerConflict] = []
        var failedRetryable: [VaultCloudKitPendingChange] = []
        var fetchedRecords: [VaultCloudKitRecord] = []
        var fetchedDeletes: [VaultCloudKitRecordID] = []

        var persistedStateData: Data {
            AppleCKSyncEngineTransport.encodeTransportState(
                engineStateData: latestEngineStateData,
                systemFields: recordSystemFieldsByName
            )
        }
    }

    public init(
        containerIdentifier: String = "iCloud.app.purlory",
        zoneName: String,
        entitlementChecker: @escaping @Sendable (String) -> Bool = VaultCloudKitEntitlementProbe
            .hasCloudKitContainerEntitlement
    ) {
        self.containerIdentifier = containerIdentifier
        self.zoneName = zoneName
        self.entitlementChecker = entitlementChecker
    }

    package static func encodeTransportState(
        engineStateData: Data,
        systemFields: [String: Data]
    ) -> Data {
        if engineStateData.isEmpty, systemFields.isEmpty {
            return Data()
        }
        let envelope = PersistedTransportState(
            engineStateData: engineStateData,
            recordSystemFieldsByName: systemFields
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(envelope)) ?? engineStateData
    }

    package static func decodeTransportState(
        _ data: Data?
    ) -> (engineStateData: Data, systemFields: [String: Data]) {
        guard let data, !data.isEmpty else {
            return (Data(), [:])
        }
        if let envelope = try? JSONDecoder().decode(PersistedTransportState.self, from: data),
           envelope.version == PersistedTransportState.currentVersion {
            return (envelope.engineStateData, envelope.recordSystemFieldsByName)
        }
        // Backward compatibility: earlier persisted state stored raw CKSyncEngine.State.Serialization JSON.
        return (data, [:])
    }

    package static func stripDeletedSystemFields(
        from data: Data,
        deletedRecordNames: Set<String>
    ) -> Data {
        guard !data.isEmpty, !deletedRecordNames.isEmpty else { return data }
        guard var envelope = try? JSONDecoder().decode(PersistedTransportState.self, from: data),
              envelope.version == PersistedTransportState.currentVersion else {
            return data
        }
        var changed = false
        for name in deletedRecordNames
            where envelope.recordSystemFieldsByName.removeValue(forKey: name) != nil {
            changed = true
        }
        guard changed else { return data }
        return encodeTransportState(
            engineStateData: envelope.engineStateData,
            systemFields: envelope.recordSystemFieldsByName
        )
    }

    package static func archiveSystemFields(of record: CKRecord) -> Data {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: archiver)
        archiver.finishEncoding()
        return archiver.encodedData
    }

    package static func restoreRecord(fromSystemFields data: Data) -> CKRecord? {
        guard !data.isEmpty,
              let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) else {
            return nil
        }
        unarchiver.requiresSecureCoding = true
        defer { unarchiver.finishDecoding() }
        return CKRecord(coder: unarchiver)
    }

    package static func encodeCKRecord(
        _ record: VaultCloudKitRecord,
        ckID: CKRecord.ID,
        cachedSystemFields: Data? = nil
    ) -> CKRecord {
        let ckRecord: CKRecord = if let cachedSystemFields,
                                    let restored = restoreRecord(fromSystemFields: cachedSystemFields),
                                    restored.recordType == record.id.recordType.rawValue,
                                    restored.recordID == ckID {
            restored
        } else {
            CKRecord(recordType: record.id.recordType.rawValue, recordID: ckID)
        }
        ckRecord["relativePath"] = record.relativePath as CKRecordValue
        ckRecord["contentHash"] = record.contentHash as CKRecordValue
        ckRecord["payload"] = record.payload as CKRecordValue
        ckRecord["modifiedAt"] = record.modifiedAt as CKRecordValue
        ckRecord["originDeviceID"] = record.originDeviceID as CKRecordValue
        ckRecord["documentID"] = record.documentID.map { $0.rawValue.uuidString as CKRecordValue }
        ckRecord["title"] = record.title.map { $0 as CKRecordValue }
        ckRecord["documentKind"] = record.documentKind.map { $0.rawValue as CKRecordValue }
        ckRecord["folderPath"] = record.folderPath.map { $0 as CKRecordValue }
        ckRecord["userDataKey"] = record.userDataKey.map { $0 as CKRecordValue }
        ckRecord["assetReference"] = record.assetReference.map { $0 as CKRecordValue }
        return ckRecord
    }

    private static func hydrateStateOnce(
        _ state: inout State,
        initialStateData: Data?
    ) {
        guard !state.hasHydratedInitialState else { return }
        state.hasHydratedInitialState = true
        let decoded = decodeTransportState(initialStateData)
        if !decoded.systemFields.isEmpty {
            for (name, fields) in decoded.systemFields
                where !state.deletedRecordNames.contains(name) && state.recordSystemFieldsByName[name] == nil {
                state.recordSystemFieldsByName[name] = fields
            }
        }
        if state.latestEngineStateData.isEmpty, !decoded.engineStateData.isEmpty {
            state.latestEngineStateData = decoded.engineStateData
        }
    }

    package func simulateSeedRecord(_ record: CKRecord) {
        lock.withLock { state in
            state.deletedRecordNames.remove(record.recordID.recordName)
            state.recordSystemFieldsByName[record.recordID.recordName] = Self.archiveSystemFields(of: record)
        }
    }

    package func simulateSentDeletion(recordName: String) {
        lock.withLock { state in
            state.recordSystemFieldsByName.removeValue(forKey: recordName)
            state.deletedRecordNames.insert(recordName)
        }
    }

    package func simulateHydrate(initialStateData: Data?) {
        lock.withLock { state in
            Self.hydrateStateOnce(&state, initialStateData: initialStateData)
        }
    }

    package func cachedSystemFieldRecordNames() -> Set<String> {
        lock.withLock { Set($0.recordSystemFieldsByName.keys) }
    }

    package func currentPersistedStateData() -> Data {
        lock.withLock { $0.persistedStateData }
    }

    private func ensureEngine(initialStateData: Data?) -> CKSyncEngine {
        lock.withLock { state in
            if let existing = state.engine {
                return existing
            }
            Self.hydrateStateOnce(&state, initialStateData: initialStateData)
            let container = CKContainer(identifier: containerIdentifier)
            let deserializedState: CKSyncEngine.State.Serialization? = if !state.latestEngineStateData.isEmpty {
                try? JSONDecoder().decode(
                    CKSyncEngine.State.Serialization.self,
                    from: state.latestEngineStateData
                )
            } else {
                nil
            }
            let delegate = DelegateBridge(owner: self)
            let config = CKSyncEngine.Configuration(
                database: container.privateCloudDatabase,
                stateSerialization: deserializedState,
                delegate: delegate
            )
            let engine = CKSyncEngine(config)
            state.delegate = delegate
            state.engine = engine
            return engine
        }
    }

    public func sendChanges(
        _ changes: [VaultCloudKitPendingChange],
        stateData: Data?
    ) async throws -> VaultCloudKitSendBatchResult {
        try Task.checkCancellation()
        guard entitlementChecker(containerIdentifier) else {
            throw VaultSyncPolicyError.cloudKitEntitlementMissing(containerIdentifier)
        }
        let engine = ensureEngine(initialStateData: stateData)

        let ckChanges: [CKSyncEngine.PendingRecordZoneChange] = changes.map { change in
            let zoneID = CKRecordZone.ID(zoneName: change.recordID.zoneName, ownerName: CKCurrentUserDefaultName)
            let ckID = CKRecord.ID(recordName: change.recordID.recordName, zoneID: zoneID)
            switch change.kind {
            case .save:
                return .saveRecord(ckID)
            case .delete:
                return .deleteRecord(ckID)
            }
        }

        lock.withLock { state in
            state.savedRecords.removeAll()
            state.deletedRecordIDs.removeAll()
            state.conflicts.removeAll()
            state.failedRetryable.removeAll()
            state.pendingOutbound.removeAll()
            for change in changes {
                state.pendingOutbound[change.recordID.recordName] = change
            }
        }

        let zoneID = CKRecordZone.ID(zoneName: zoneName, ownerName: CKCurrentUserDefaultName)
        engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
        engine.state.add(pendingRecordZoneChanges: ckChanges)

        do {
            try await engine.sendChanges(CKSyncEngine.SendChangesOptions(scope: .zoneIDs([zoneID])))
        } catch {
            throw VaultSyncPolicyError.transportError(error.localizedDescription)
        }

        return lock.withLock { state in
            VaultCloudKitSendBatchResult(
                savedRecords: state.savedRecords,
                deletedRecordIDs: state.deletedRecordIDs,
                conflicts: state.conflicts,
                failedRetryable: state.failedRetryable,
                updatedStateData: state.persistedStateData
            )
        }
    }

    public func fetchChanges(
        stateData: Data?
    ) async throws -> VaultCloudKitFetchChangesResult {
        try Task.checkCancellation()
        guard entitlementChecker(containerIdentifier) else {
            throw VaultSyncPolicyError.cloudKitEntitlementMissing(containerIdentifier)
        }
        let engine = ensureEngine(initialStateData: stateData)
        let zoneID = CKRecordZone.ID(zoneName: zoneName, ownerName: CKCurrentUserDefaultName)

        lock.withLock { state in
            state.fetchedRecords.removeAll()
            state.fetchedDeletes.removeAll()
        }

        do {
            try await engine.fetchChanges(CKSyncEngine.FetchChangesOptions(scope: .zoneIDs([zoneID])))
        } catch {
            throw VaultSyncPolicyError.transportError(error.localizedDescription)
        }

        return lock.withLock { state in
            VaultCloudKitFetchChangesResult(
                fetchedRecords: state.fetchedRecords,
                deletedRecordIDs: state.fetchedDeletes,
                updatedStateData: state.persistedStateData
            )
        }
    }

    private final class DelegateBridge: NSObject, CKSyncEngineDelegate, @unchecked Sendable {
        weak var owner: AppleCKSyncEngineTransport?

        init(owner: AppleCKSyncEngineTransport) {
            self.owner = owner
        }

        func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) {
            guard let owner else { return }
            switch event {
            case .stateUpdate(let update):
                if let encoded = try? JSONEncoder().encode(update.stateSerialization) {
                    owner.lock.withLock { $0.latestEngineStateData = encoded }
                }

            case .fetchedRecordZoneChanges(let fetched):
                owner.lock.withLock { state in
                    for modification in fetched.modifications {
                        let ckRecord = modification.record
                        state.deletedRecordNames.remove(ckRecord.recordID.recordName)
                        state.recordSystemFieldsByName[ckRecord.recordID.recordName] =
                            AppleCKSyncEngineTransport.archiveSystemFields(of: ckRecord)
                        if let mapped = Self.decodeCKRecord(ckRecord) {
                            state.fetchedRecords.append(mapped)
                        }
                    }
                    for deletion in fetched.deletions {
                        state.recordSystemFieldsByName.removeValue(forKey: deletion.recordID.recordName)
                        state.deletedRecordNames.insert(deletion.recordID.recordName)
                        let type = VaultCloudKitRecordType(rawValue: deletion.recordType) ?? .document
                        let id = VaultCloudKitRecordID(
                            zoneName: deletion.recordID.zoneID.zoneName,
                            recordName: deletion.recordID.recordName,
                            recordType: type
                        )
                        state.fetchedDeletes.append(id)
                    }
                }

            case .sentRecordZoneChanges(let sent):
                owner.lock.withLock { state in
                    for saved in sent.savedRecords {
                        state.deletedRecordNames.remove(saved.recordID.recordName)
                        state.recordSystemFieldsByName[saved.recordID.recordName] =
                            AppleCKSyncEngineTransport.archiveSystemFields(of: saved)
                        if let mapped = Self.decodeCKRecord(saved) {
                            state.savedRecords.append(mapped)
                        }
                    }
                    for deletedID in sent.deletedRecordIDs {
                        state.recordSystemFieldsByName.removeValue(forKey: deletedID.recordName)
                        state.deletedRecordNames.insert(deletedID.recordName)
                        let type = state.pendingOutbound[deletedID.recordName]?.recordID.recordType ?? .document
                        state.deletedRecordIDs.append(VaultCloudKitRecordID(
                            zoneName: deletedID.zoneID.zoneName,
                            recordName: deletedID.recordName,
                            recordType: type
                        ))
                    }
                    for failed in sent.failedRecordSaves {
                        let name = failed.record.recordID.recordName
                        guard let original = state.pendingOutbound[name] else { continue }
                        if failed.error.code == .serverRecordChanged,
                           let serverCK = failed.error.serverRecord,
                           let serverRecord = Self.decodeCKRecord(serverCK),
                           case .save(let localRecord) = original.kind {
                            state.deletedRecordNames.remove(serverCK.recordID.recordName)
                            state.recordSystemFieldsByName[serverCK.recordID.recordName] =
                                AppleCKSyncEngineTransport.archiveSystemFields(of: serverCK)
                            state.conflicts.append(VaultCloudKitServerConflict(
                                localRecord: localRecord,
                                serverRecord: serverRecord,
                                ancestorContentHash: original.baseContentHash
                            ))
                        } else {
                            state.failedRetryable.append(original)
                        }
                    }
                }

            default:
                break
            }
        }

        func nextRecordZoneChangeBatch(
            _ context: CKSyncEngine.SendChangesContext,
            syncEngine: CKSyncEngine
        ) async -> CKSyncEngine.RecordZoneChangeBatch? {
            guard let owner else { return nil }
            let pending = syncEngine.state.pendingRecordZoneChanges.filter { context.options.scope.contains($0) }
            guard !pending.isEmpty else { return nil }
            let (outbound, cachedSystemFields) = owner.lock.withLock {
                ($0.pendingOutbound, $0.recordSystemFieldsByName)
            }
            return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: pending) { ckID in
                guard let change = outbound[ckID.recordName],
                      case .save(let record) = change.kind else {
                    return nil
                }
                return AppleCKSyncEngineTransport.encodeCKRecord(
                    record,
                    ckID: ckID,
                    cachedSystemFields: cachedSystemFields[ckID.recordName]
                )
            }
        }

        private static func decodeCKRecord(_ ckRecord: CKRecord) -> VaultCloudKitRecord? {
            guard let type = VaultCloudKitRecordType(rawValue: ckRecord.recordType),
                  let relativePath = ckRecord["relativePath"] as? String,
                  let contentHash = ckRecord["contentHash"] as? String,
                  let payload = ckRecord["payload"] as? Data,
                  let originDeviceID = ckRecord["originDeviceID"] as? String else {
                return nil
            }
            let modifiedAt = (ckRecord["modifiedAt"] as? Date) ?? ckRecord.modificationDate ?? .now
            let docID = (ckRecord["documentID"] as? String).flatMap(UUID.init(uuidString:)).map(WritingDocumentID.init)
            let docKind = (ckRecord["documentKind"] as? String).flatMap(WritingDocument.Kind.init(rawValue:))
            return VaultCloudKitRecord(
                id: VaultCloudKitRecordID(
                    zoneName: ckRecord.recordID.zoneID.zoneName,
                    recordName: ckRecord.recordID.recordName,
                    recordType: type
                ),
                relativePath: relativePath,
                documentID: docID,
                title: ckRecord["title"] as? String,
                documentKind: docKind,
                folderPath: ckRecord["folderPath"] as? String,
                userDataKey: ckRecord["userDataKey"] as? String,
                assetReference: ckRecord["assetReference"] as? String,
                payload: payload,
                contentHash: contentHash,
                serverChangeTag: ckRecord.recordChangeTag,
                modifiedAt: modifiedAt,
                originDeviceID: originDeviceID,
                isDeleted: false
            )
        }
    }
}

// MARK: - VaultCloudKitSyncEngine Actor

/// Decoupled CloudKit (`CKSyncEngine`) multi-device synchronization engine for Purlory-managed Vault v2 folders.
///
/// Architectural guarantees:
/// - **Strictly scoped**: ONLY active for `VaultSyncPolicy(ownership: .purloryManaged, mode: .managedCloudKit)`.
///   Refuses `.externalFolder` vaults with `.cloudKitForbiddenForExternalFolder` and stays 100% inert
///   (zero transport instantiation, zero network calls) in `.localOnly` mode.
/// - **Strictly excludes**: `.git/`, `.purlory/knowledge.sqlite3*`, `.purlory/cache/`, `.purlory/.vault.lock`,
/// `.purlory/sync/`.
/// - **Durable offline queue**: Pending edits persist in `.purlory/sync/cloudkit-state.json` and flush cleanly on
/// reconnect.
/// - **Non-destructive conflicts**: Concurrent multi-device conflicts never silently overwrite local or remote prose.
public actor VaultCloudKitSyncEngine {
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

    private struct ProjectMetadataPayload: Codable, Equatable {
        let projectID: WritingProjectID
        let title: String
        let mode: WritingMode
        let trashedDocumentIDs: [WritingDocumentID]
        let documentOrder: [WritingDocumentID]?

        init(
            projectID: WritingProjectID,
            title: String,
            mode: WritingMode,
            trashedDocumentIDs: [WritingDocumentID],
            documentOrder: [WritingDocumentID]? = nil
        ) {
            self.projectID = projectID
            self.title = title
            self.mode = mode
            self.trashedDocumentIDs = trashedDocumentIDs
            self.documentOrder = documentOrder
        }
    }

    public let store: VaultV2Store
    public private(set) var policy: VaultSyncPolicy
    public let deviceID: String

    private let explicitZoneName: String?
    private let transportFactory: @Sendable (String) -> any VaultCloudKitSyncTransport
    private var activeTransport: (any VaultCloudKitSyncTransport)?

    public init(
        store: VaultV2Store,
        policy: VaultSyncPolicy = .localOnly(ownership: .purloryManaged),
        deviceID: String = UUID().uuidString.lowercased(),
        transportFactory: @escaping @Sendable () -> any VaultCloudKitSyncTransport
    ) {
        self.store = store
        self.policy = policy
        self.deviceID = deviceID
        explicitZoneName = nil
        self.transportFactory = { _ in transportFactory() }
    }

    public init(
        store: VaultV2Store,
        policy: VaultSyncPolicy = .localOnly(ownership: .purloryManaged),
        deviceID: String = UUID().uuidString.lowercased(),
        containerIdentifier: String = "iCloud.app.purlory",
        zoneName: String? = nil,
        entitlementChecker: @escaping @Sendable (String) -> Bool = VaultCloudKitEntitlementProbe
            .hasCloudKitContainerEntitlement
    ) {
        self.store = store
        self.policy = policy
        self.deviceID = deviceID
        explicitZoneName = zoneName
        transportFactory = { resolvedZone in
            AppleCKSyncEngineTransport(
                containerIdentifier: containerIdentifier,
                zoneName: resolvedZone,
                entitlementChecker: entitlementChecker
            )
        }
    }

    /// Returns the deterministic project-UUID CloudKit zone identifier shared across devices
    /// regardless of each Mac's local folder basename.
    public func resolvedZoneName() async throws -> String {
        let manifest = try await store.manifest()
        return Self.defaultZoneName(for: manifest.id, explicitZoneName: explicitZoneName)
    }

    private static func defaultZoneName(for projectID: WritingProjectID, explicitZoneName: String?) -> String {
        explicitZoneName ?? "PurloryVault-\(projectID.rawValue.uuidString.lowercased())"
    }

    public func updatePolicy(_ newPolicy: VaultSyncPolicy) throws {
        try newPolicy.validate()
        policy = newPolicy
        if !newPolicy.allowsCloudKitSync {
            activeTransport = nil
        }
    }

    public func persistedState() async throws -> VaultCloudKitStateSerialization {
        try await readPersistedState()
    }

    public func pendingChangeCount() async -> Int {
        (try? await readPersistedState().pendingChanges.count) ?? 0
    }

    public func unresolvedConflicts() async -> [VaultCloudKitConflict] {
        (try? await readPersistedState().unresolvedConflicts) ?? []
    }

    /// Executes a full sync pass: stage durable local edits -> persist queue -> push pending -> fetch remote ->
    /// reconcile.
    @discardableResult
    public func syncNow() async throws -> VaultCloudKitSyncOutcome {
        try Task.checkCancellation()

        // 1. Enforce strict ownership & local-only boundaries BEFORE touching any transport.
        if policy.ownership == .externalFolder {
            throw VaultSyncPolicyError.cloudKitForbiddenForExternalFolder
        }
        try policy.validate()
        guard policy.allowsCloudKitSync else {
            return .disabledLocalOnly
        }

        // 2. Load persisted sync state and stage durable local vault changes to disk first
        //    so offline failures preserve every queued edit across restarts.
        var state = try await readPersistedState()
        let manifest = try await store.manifest()
        let project = try await store.load()
        let assets = try await store.assetCatalog()
        let zoneName = Self.defaultZoneName(for: manifest.id, explicitZoneName: explicitZoneName)

        let localRecords = try buildDurableRecords(
            manifest: manifest,
            project: project,
            assets: assets,
            zoneName: zoneName,
            changeTags: state.lastSyncedChangeTags
        )

        let isBootstrapEmptyProject = project.documents.isEmpty
            && project.trashedDocumentIDs.isEmpty
            && project.userData.isEmpty
            && state.lastSyncedHashes.isEmpty
            && state.engineStateData.isEmpty

        var conflictedNames = Set(state.unresolvedConflicts.map(\.recordID.recordName))
        // Never stage remote saves or deletions for documents with unresolved external conflicts
        // or unfinished purge-recovery records on disk.
        for extConflict in try await store.loadExternalConflicts() {
            conflictedNames.insert("doc-\(extConflict.documentID.rawValue.uuidString.lowercased())")
        }
        let initialRecoveryState = try await store.purgeRecoveryState()
        for recoveryDocID in initialRecoveryState.documentIDs {
            conflictedNames.insert("doc-\(recoveryDocID.rawValue.uuidString.lowercased())")
        }
        let existingPendingByName = Dictionary(
            uniqueKeysWithValues: state.pendingChanges.map { ($0.recordID.recordName, $0) }
        )
        var nextPendingByName = existingPendingByName

        // Stage newly added or locally modified durable records
        for (recordName, record) in localRecords.sorted(by: { $0.key < $1.key }) {
            if let userDataKey = record.userDataKey {
                state.userDataKeyByRecordName[recordName] = userDataKey
            }
            if isBootstrapEmptyProject, record.id.recordType == .projectMetadata { continue }
            if conflictedNames.contains(recordName) { continue }
            let syncedHash = state.lastSyncedHashes[recordName]
            if syncedHash != record.contentHash {
                nextPendingByName[recordName] = VaultCloudKitPendingChange(
                    kind: .save(record),
                    baseContentHash: syncedHash
                )
            }
        }

        // Stage local deletions for previously synced records removed locally
        for syncedName in state.lastSyncedHashes.keys.sorted() {
            if conflictedNames.contains(syncedName) { continue }
            if localRecords[syncedName] == nil, nextPendingByName[syncedName] == nil {
                if let inferredID = inferRecordID(recordName: syncedName, zoneName: zoneName) {
                    if initialRecoveryState.hasOpaqueRecoverySlot, inferredID.recordType == .document {
                        continue
                    }
                    nextPendingByName[syncedName] = VaultCloudKitPendingChange(
                        kind: .delete(inferredID),
                        baseContentHash: state.lastSyncedHashes[syncedName]
                    )
                }
            }
        }

        let stagedPending = nextPendingByName.values.sorted {
            $0.recordID.recordName < $1.recordID.recordName
        }
        let stagedUserDataKeys = state.userDataKeyByRecordName
        state = try await store.updateCloudKitStateAtomically { diskState in
            for (k, v) in stagedUserDataKeys {
                diskState.userDataKeyByRecordName[k] = v
            }
            diskState.pendingChanges = stagedPending
            return diskState
        }

        // 3. Lazily construct transport ONLY after policy validation & durable staging succeed.
        // Preserve the pre-send fetch token so pushing local edits never skips unseen remote records.
        let fetchTokenBeforeSend = state.engineStateData.isEmpty ? nil : state.engineStateData
        let transport = resolveTransport(zoneName: zoneName)
        var pushedCount = 0
        var deletedCount = 0

        // 4. Revalidate the ENTIRE queued batch (including pre-queued deletions from earlier runs)
        //    against fresh conflict and purge-recovery state immediately before sending.
        //    Blocked entries stay queued (deferred), never discarded or sent.
        if !state.pendingChanges.isEmpty {
            var sendProtectedNames = Set(state.unresolvedConflicts.map(\.recordID.recordName))
            for extConflict in try await store.loadExternalConflicts() {
                sendProtectedNames.insert("doc-\(extConflict.documentID.rawValue.uuidString.lowercased())")
            }
            let freshRecoveryState = try await store.purgeRecoveryState()
            for recoveryDocID in freshRecoveryState.documentIDs {
                sendProtectedNames.insert("doc-\(recoveryDocID.rawValue.uuidString.lowercased())")
            }
            let batchToSend = state.pendingChanges.filter { change in
                let name = change.recordID.recordName
                if sendProtectedNames.contains(name) { return false }
                if case .delete(let recID) = change.kind,
                   freshRecoveryState.hasOpaqueRecoverySlot,
                   recID.recordType == .document {
                    return false
                }
                return true
            }
            if !batchToSend.isEmpty {
                let sendResult = try await transport.sendChanges(
                    batchToSend,
                    stateData: fetchTokenBeforeSend
                )
                let manifestDocsByID = Dictionary(uniqueKeysWithValues: manifest.documents
                    .map { ($0.id, $0.contentHash) })
                let updatedSent = try await store.updateCloudKitStateAtomically { diskState -> (
                    VaultCloudKitStateSerialization,
                    Int,
                    Int
                ) in
                    var remainingByName = Dictionary(
                        uniqueKeysWithValues: diskState.pendingChanges.map { ($0.recordID.recordName, $0) }
                    )
                    var sentSaved = 0
                    var sentDeleted = 0
                    for saved in sendResult.savedRecords {
                        sentSaved += 1
                        remainingByName.removeValue(forKey: saved.id.recordName)
                        if !diskState.unresolvedConflicts
                            .contains(where: { $0.recordID.recordName == saved.id.recordName }) {
                            diskState.lastSyncedHashes[saved.id.recordName] = saved.contentHash
                        }
                        if let tag = saved.serverChangeTag {
                            diskState.lastSyncedChangeTags[saved.id.recordName] = tag
                        }
                    }
                    var deletedRecordNamesInBatch = Set<String>()
                    for deletedID in sendResult.deletedRecordIDs {
                        sentDeleted += 1
                        remainingByName.removeValue(forKey: deletedID.recordName)
                        diskState.lastSyncedHashes.removeValue(forKey: deletedID.recordName)
                        diskState.lastSyncedChangeTags.removeValue(forKey: deletedID.recordName)
                        diskState.userDataKeyByRecordName.removeValue(forKey: deletedID.recordName)
                        deletedRecordNamesInBatch.insert(deletedID.recordName)
                    }
                    if !deletedRecordNamesInBatch.isEmpty, !diskState.engineStateData.isEmpty {
                        diskState.engineStateData = AppleCKSyncEngineTransport.stripDeletedSystemFields(
                            from: diskState.engineStateData,
                            deletedRecordNames: deletedRecordNamesInBatch
                        )
                    }
                    for serverConflict in sendResult.conflicts {
                        let recName = serverConflict.localRecord.id.recordName
                        remainingByName.removeValue(forKey: recName)
                        // Preserve newer local draft fields already persisted to diskState while sending.
                        if let existingIdx = diskState.unresolvedConflicts
                            .firstIndex(where: { $0.recordID.recordName == recName }) {
                            let existing = diskState.unresolvedConflicts[existingIdx]
                            diskState.unresolvedConflicts[existingIdx] = VaultCloudKitConflict(
                                id: existing.id,
                                recordID: existing.recordID,
                                documentID: existing.documentID ?? serverConflict.serverRecord.documentID,
                                relativePath: existing.relativePath,
                                title: existing.title,
                                folderPath: existing.folderPath,
                                documentKind: existing.documentKind,
                                userDataKey: existing.userDataKey,
                                assetReference: existing.assetReference,
                                localData: existing.localData,
                                remoteData: serverConflict.serverRecord.payload,
                                localContentHash: existing.localContentHash,
                                remoteContentHash: serverConflict.serverRecord.contentHash,
                                baseContentHash: existing.baseContentHash ?? serverConflict.ancestorContentHash,
                                remoteChangeTag: serverConflict.serverRecord.serverChangeTag,
                                remoteDeviceID: serverConflict.serverRecord.originDeviceID,
                                detectedAt: existing.detectedAt,
                                isRemoteDeletion: serverConflict.serverRecord.isDeleted,
                                diskBaselineHash: existing.diskBaselineHash
                            )
                        } else {
                            let diskHash = serverConflict.localRecord.documentID.flatMap { manifestDocsByID[$0] }
                                ?? ProjectDigest.hash(serverConflict.localRecord.payload)
                            diskState.unresolvedConflicts.append(VaultCloudKitConflict(
                                recordID: serverConflict.localRecord.id,
                                documentID: serverConflict.localRecord.documentID ?? serverConflict.serverRecord
                                    .documentID,
                                relativePath: serverConflict.localRecord.relativePath,
                                title: serverConflict.localRecord.title ?? serverConflict.serverRecord
                                    .title ?? VaultV2Layout
                                    .titleFromRelativePath(serverConflict
                                        .localRecord.relativePath),
                                folderPath: serverConflict.localRecord.folderPath ?? serverConflict.serverRecord
                                    .folderPath ?? "",
                                documentKind: serverConflict.localRecord.documentKind ?? serverConflict.serverRecord
                                    .documentKind,
                                userDataKey: serverConflict.localRecord.userDataKey ?? serverConflict.serverRecord
                                    .userDataKey,
                                assetReference: serverConflict.localRecord.assetReference ?? serverConflict.serverRecord
                                    .assetReference,
                                localData: serverConflict.localRecord.payload,
                                remoteData: serverConflict.serverRecord.payload,
                                localContentHash: serverConflict.localRecord.contentHash,
                                remoteContentHash: serverConflict.serverRecord.contentHash,
                                baseContentHash: serverConflict.ancestorContentHash,
                                remoteChangeTag: serverConflict.serverRecord.serverChangeTag,
                                remoteDeviceID: serverConflict.serverRecord.originDeviceID,
                                isRemoteDeletion: serverConflict.serverRecord.isDeleted,
                                diskBaselineHash: diskHash
                            ))
                        }
                    }
                    for retryable in sendResult.failedRetryable {
                        remainingByName[retryable.recordID.recordName] = retryable
                    }
                    diskState.pendingChanges = remainingByName.values.sorted {
                        $0.recordID.recordName < $1.recordID.recordName
                    }
                    return (diskState, sentSaved, sentDeleted)
                }
                state = updatedSent.0
                pushedCount = updatedSent.1
                deletedCount = updatedSent.2
            }
        }

        // 5. Fetch remote changes using the pre-send token so unseen remote records are never skipped
        let fetchResult = try await transport.fetchChanges(
            stateData: fetchTokenBeforeSend
        )
        // Re-read the latest persisted state right after the network await so concurrent local draft
        // updates written to cloudkit-state.json are NEVER overwritten by a stale in-memory snapshot.
        state = try await store.readCloudKitStateAtomically()
        if !fetchResult.updatedStateData.isEmpty {
            state.engineStateData = fetchResult.updatedStateData
        }

        var fetchedCount = 0
        let refreshedManifest = try await store.manifest()
        let refreshedProject = try await store.load()
        let refreshedAssets = try await store.assetCatalog()
        let currentLocalRecords = try buildDurableRecords(
            manifest: refreshedManifest,
            project: refreshedProject,
            assets: refreshedAssets,
            zoneName: zoneName,
            changeTags: state.lastSyncedChangeTags
        )

        // Apply documents, assets, and userData before projectMetadata so fetched additions exist before documentOrder
        // is applied.
        let orderedFetchedRecords = fetchResult.fetchedRecords.sorted { lhs, rhs in
            let lIsMeta = lhs.id.recordType == .projectMetadata
            let rIsMeta = rhs.id.recordType == .projectMetadata
            if lIsMeta != rIsMeta { return !lIsMeta }
            return lhs.id.recordName < rhs.id.recordName
        }

        var refreshedRemoteConflicts: [VaultCloudKitConflict] = []
        var newRemoteConflicts: [VaultCloudKitConflict] = []
        var updatedSyncedHashes: [String: String] = [:]
        var updatedChangeTags: [String: String] = [:]
        var updatedUserDataKeys: [String: String] = [:]
        var removedRecordNames = Set<String>()

        for remoteRecord in orderedFetchedRecords {
            try Task.checkCancellation()
            try VaultSyncExclusionRules.validateCloudKitSyncPath(remoteRecord.relativePath)

            let recordName = remoteRecord.id.recordName
            if let existingTag = remoteRecord.serverChangeTag {
                updatedChangeTags[recordName] = existingTag
            }

            // 1. Never overwrite a record that already has an unresolved conflict; refresh remote side ONLY,
            //    preserving existing local draft fields and diskBaselineHash verbatim.
            if let existingConflict = state.unresolvedConflicts.first(where: { $0.recordID.recordName == recordName }) {
                refreshedRemoteConflicts.append(VaultCloudKitConflict(
                    id: existingConflict.id,
                    recordID: existingConflict.recordID,
                    documentID: existingConflict.documentID ?? remoteRecord.documentID,
                    relativePath: existingConflict.relativePath,
                    title: existingConflict.title,
                    folderPath: existingConflict.folderPath,
                    documentKind: existingConflict.documentKind,
                    userDataKey: existingConflict.userDataKey,
                    assetReference: existingConflict.assetReference,
                    localData: existingConflict.localData,
                    remoteData: remoteRecord.payload,
                    localContentHash: existingConflict.localContentHash,
                    remoteContentHash: remoteRecord.contentHash,
                    baseContentHash: existingConflict.baseContentHash ?? state.lastSyncedHashes[recordName],
                    remoteChangeTag: remoteRecord.serverChangeTag,
                    remoteDeviceID: remoteRecord.originDeviceID,
                    detectedAt: existingConflict.detectedAt,
                    isRemoteDeletion: remoteRecord.isDeleted,
                    diskBaselineHash: existingConflict.diskBaselineHash
                ))
                continue
            }

            // 2. Skip echoed records already identical locally.
            if let local = currentLocalRecords[recordName] {
                if local.contentHash == remoteRecord.contentHash {
                    updatedSyncedHashes[recordName] = remoteRecord.contentHash
                    continue
                }

                // 3. Protect both initial dual-device collisions (baseHash == nil) and concurrent local edits,
                //    except when bootstrapping an empty shell project metadata record on first sync.
                let baseHash = state.lastSyncedHashes[recordName]
                let isBootstrapEmptyProjectMeta = (
                    remoteRecord.id.recordType == .projectMetadata
                        && baseHash == nil
                        && refreshedProject.documents.isEmpty
                        && refreshedProject.trashedDocumentIDs.isEmpty
                        && refreshedProject.userData.isEmpty
                )
                if !isBootstrapEmptyProjectMeta, (baseHash == nil || local.contentHash != baseHash) {
                    let diskHash = local.documentID.flatMap { id in
                        refreshedManifest.documents.first(where: { $0.id == id })?.contentHash
                    } ?? ProjectDigest.hash(local.payload)
                    newRemoteConflicts.append(makeConflict(
                        localRecord: local,
                        remoteRecord: remoteRecord,
                        baseHash: baseHash,
                        diskBaselineHash: diskHash
                    ))
                    continue
                }
            }

            try await applyRemoteRecord(remoteRecord)
            updatedSyncedHashes[recordName] = remoteRecord.contentHash
            if let userDataKey = remoteRecord.userDataKey {
                updatedUserDataKeys[recordName] = userDataKey
            }
            fetchedCount += 1
        }

        for deletedID in fetchResult.deletedRecordIDs {
            try Task.checkCancellation()
            let recordName = deletedID.recordName
            let existingConflict = state.unresolvedConflicts.first { $0.recordID.recordName == recordName }

            if let existingConflict {
                refreshedRemoteConflicts.append(VaultCloudKitConflict(
                    id: existingConflict.id,
                    recordID: existingConflict.recordID,
                    documentID: existingConflict.documentID,
                    relativePath: existingConflict.relativePath,
                    title: existingConflict.title,
                    folderPath: existingConflict.folderPath,
                    documentKind: existingConflict.documentKind,
                    userDataKey: existingConflict.userDataKey,
                    assetReference: existingConflict.assetReference,
                    localData: existingConflict.localData,
                    remoteData: Data(),
                    localContentHash: existingConflict.localContentHash,
                    remoteContentHash: ProjectDigest.hash(Data()),
                    baseContentHash: existingConflict.baseContentHash ?? state.lastSyncedHashes[recordName],
                    remoteChangeTag: nil,
                    remoteDeviceID: "remote",
                    detectedAt: existingConflict.detectedAt,
                    isRemoteDeletion: true,
                    diskBaselineHash: existingConflict.diskBaselineHash
                ))
                continue
            }

            if let local = currentLocalRecords[recordName] {
                let baseHash = state.lastSyncedHashes[recordName]
                if baseHash == nil || local.contentHash != baseHash {
                    let emptyRemote = VaultCloudKitRecord(
                        id: deletedID,
                        relativePath: local.relativePath,
                        documentID: local.documentID,
                        title: local.title,
                        documentKind: local.documentKind,
                        folderPath: local.folderPath,
                        userDataKey: local.userDataKey,
                        assetReference: local.assetReference,
                        payload: Data(),
                        contentHash: ProjectDigest.hash(Data()),
                        serverChangeTag: nil,
                        modifiedAt: .now,
                        originDeviceID: "remote",
                        isDeleted: true
                    )
                    let diskHash = local.documentID.flatMap { id in
                        refreshedManifest.documents.first(where: { $0.id == id })?.contentHash
                    } ?? ProjectDigest.hash(local.payload)
                    newRemoteConflicts.append(makeConflict(
                        localRecord: local,
                        remoteRecord: emptyRemote,
                        baseHash: baseHash,
                        diskBaselineHash: diskHash
                    ))
                    continue
                }
            }

            try await applyRemoteDeletion(
                deletedID,
                knownUserDataKey: state.userDataKeyByRecordName[recordName]
            )
            removedRecordNames.insert(recordName)
            fetchedCount += 1
        }

        let now = Date()
        let deltaEngineState = fetchResult.updatedStateData
        let finalRefreshed = refreshedRemoteConflicts
        let finalNew = newRemoteConflicts
        let finalSynced = updatedSyncedHashes
        let finalTags = updatedChangeTags
        let finalUserDataKeys = updatedUserDataKeys
        let finalRemoved = removedRecordNames
        let finalConflictCount = try await store.updateCloudKitStateAtomically { diskState -> Int in
            if !deltaEngineState.isEmpty {
                diskState.engineStateData = deltaEngineState
            }
            for (k, v) in finalTags {
                diskState.lastSyncedChangeTags[k] = v
            }
            for (k, v) in finalSynced
                where !diskState.unresolvedConflicts.contains(where: { $0.recordID.recordName == k }) {
                diskState.lastSyncedHashes[k] = v
            }
            for (k, v) in finalUserDataKeys {
                diskState.userDataKeyByRecordName[k] = v
            }
            for name in finalRemoved {
                diskState.lastSyncedHashes.removeValue(forKey: name)
                diskState.lastSyncedChangeTags.removeValue(forKey: name)
                diskState.userDataKeyByRecordName.removeValue(forKey: name)
            }
            for refreshed in finalRefreshed {
                if let idx = diskState.unresolvedConflicts
                    .firstIndex(where: { $0.recordID.recordName == refreshed.recordID.recordName }) {
                    let current = diskState.unresolvedConflicts[idx]
                    // Always keep latest local draft written to diskState while updating remote fields only.
                    diskState.unresolvedConflicts[idx] = VaultCloudKitConflict(
                        id: current.id,
                        recordID: current.recordID,
                        documentID: current.documentID ?? refreshed.documentID,
                        relativePath: current.relativePath,
                        title: current.title,
                        folderPath: current.folderPath,
                        documentKind: current.documentKind,
                        userDataKey: current.userDataKey,
                        assetReference: current.assetReference,
                        localData: current.localData,
                        remoteData: refreshed.remoteData,
                        localContentHash: current.localContentHash,
                        remoteContentHash: refreshed.remoteContentHash,
                        baseContentHash: current.baseContentHash ?? refreshed.baseContentHash,
                        remoteChangeTag: refreshed.remoteChangeTag,
                        remoteDeviceID: refreshed.remoteDeviceID,
                        detectedAt: current.detectedAt,
                        isRemoteDeletion: refreshed.isRemoteDeletion,
                        diskBaselineHash: current.diskBaselineHash
                    )
                }
            }
            for created in finalNew {
                if let idx = diskState.unresolvedConflicts
                    .firstIndex(where: { $0.recordID.recordName == created.recordID.recordName }) {
                    let current = diskState.unresolvedConflicts[idx]
                    diskState.unresolvedConflicts[idx] = VaultCloudKitConflict(
                        id: current.id,
                        recordID: current.recordID,
                        documentID: current.documentID ?? created.documentID,
                        relativePath: current.relativePath,
                        title: current.title,
                        folderPath: current.folderPath,
                        documentKind: current.documentKind,
                        userDataKey: current.userDataKey,
                        assetReference: current.assetReference,
                        localData: current.localData,
                        remoteData: created.remoteData,
                        localContentHash: current.localContentHash,
                        remoteContentHash: created.remoteContentHash,
                        baseContentHash: current.baseContentHash ?? created.baseContentHash,
                        remoteChangeTag: created.remoteChangeTag,
                        remoteDeviceID: created.remoteDeviceID,
                        detectedAt: current.detectedAt,
                        isRemoteDeletion: created.isRemoteDeletion,
                        diskBaselineHash: current.diskBaselineHash
                    )
                } else {
                    diskState.unresolvedConflicts.append(created)
                }
            }
            diskState.lastSyncDate = now
            return diskState.unresolvedConflicts.count
        }

        let summary = VaultCloudKitSyncSummary(
            pushedRecordCount: pushedCount,
            deletedRecordCount: deletedCount,
            fetchedRecordCount: fetchedCount,
            conflictCount: finalConflictCount,
            syncedAt: now
        )
        return finalConflictCount == 0
            ? .synced(summary)
            : .syncedWithConflicts(summary)
    }

    /// Reads the current on-disk file alongside the preserved local and remote conflict payloads
    /// without mutating disk or state, so the writer can explicitly confirm a new baseline hash.
    public func inspectConflictForRebaseline(id conflictID: UUID) async throws -> VaultCloudKitRebaselinePreview {
        let state = try await readPersistedState()
        guard let conflict = state.unresolvedConflicts.first(where: { $0.id == conflictID }) else {
            throw VaultSyncPolicyError.invalidSyncState("Unknown conflict id \(conflictID.uuidString)")
        }
        let knownUserDataKey = conflict.userDataKey ?? state.userDataKeyByRecordName[conflict.recordID.recordName]
        var diskExists = false
        var diskText = ""
        var diskHash: String?
        switch conflict.recordID.recordType {
        case .document:
            if let docID = conflict.documentID, let entry = try await store.documentEntry(for: docID) {
                let url = try VaultV2PathSafety.checked(entry.relativePath, under: store.vaultRoot)
                if store.files.fileExists(at: url) {
                    let bytes = try store.files.read(url)
                    diskExists = true
                    diskText = Self.lossyUTF8String(bytes)
                    diskHash = ProjectDigest.hash(bytes)
                } else {
                    diskHash = ProjectDigest.hash(Data())
                }
            } else {
                diskHash = ""
            }
        case .userData:
            if let key = knownUserDataKey {
                let project = try await store.load()
                if let data = project.userData[key] {
                    diskExists = true
                    diskText = Self.lossyUTF8String(data)
                    diskHash = ProjectDigest.hash(data)
                } else {
                    diskHash = ""
                }
            }
        case .asset, .projectMetadata:
            diskHash = conflict.diskBaselineHash
        }
        return VaultCloudKitRebaselinePreview(
            conflictID: conflictID,
            localDraftText: conflict.localText ?? "(바이너리 데이터)",
            currentDiskText: diskExists ? diskText : "(파일 없음)",
            currentDiskHash: diskHash,
            remoteText: conflict.isRemoteDeletion ? "(다른 기기에서 삭제됨)" : (conflict.remoteText ?? "(바이너리 데이터)"),
            isRemoteDeletion: conflict.isRemoteDeletion,
            diskExists: diskExists
        )
    }

    /// Explicitly sets a conflict's `diskBaselineHash` after verifying disk still matches the
    /// user-reviewed `confirmedDiskHash`, then resolves the conflict immediately.
    public func confirmRebaselineAndResolve(
        id conflictID: UUID,
        confirmedDiskHash: String?,
        resolution: VaultCloudKitConflictResolution
    ) async throws {
        let currentPreview = try await inspectConflictForRebaseline(id: conflictID)
        guard currentPreview.currentDiskHash == confirmedDiskHash else {
            throw VaultSyncPolicyError.invalidSyncState(
                "Disk content changed while reviewing conflict \(conflictID.uuidString); re-inspect before resolving."
            )
        }
        try await store.updateCloudKitStateAtomically { diskState in
            guard let idx = diskState.unresolvedConflicts.firstIndex(where: { $0.id == conflictID }) else {
                throw VaultSyncPolicyError.invalidSyncState("Unknown conflict id \(conflictID.uuidString)")
            }
            let existing = diskState.unresolvedConflicts[idx]
            diskState.unresolvedConflicts[idx] = VaultCloudKitConflict(
                id: existing.id,
                recordID: existing.recordID,
                documentID: existing.documentID,
                relativePath: existing.relativePath,
                title: existing.title,
                folderPath: existing.folderPath,
                documentKind: existing.documentKind,
                userDataKey: existing.userDataKey,
                assetReference: existing.assetReference,
                localData: existing.localData,
                remoteData: existing.remoteData,
                localContentHash: existing.localContentHash,
                remoteContentHash: existing.remoteContentHash,
                baseContentHash: existing.baseContentHash,
                remoteChangeTag: existing.remoteChangeTag,
                remoteDeviceID: existing.remoteDeviceID,
                detectedAt: existing.detectedAt,
                isRemoteDeletion: existing.isRemoteDeletion,
                diskBaselineHash: confirmedDiskHash
            )
        }
        try await resolveConflict(id: conflictID, resolution: resolution)
    }

    /// Resolves a recorded multi-device conflict explicitly without data loss.
    public func resolveConflict(
        id conflictID: UUID,
        resolution: VaultCloudKitConflictResolution
    ) async throws {
        let state = try await readPersistedState()
        guard let index = state.unresolvedConflicts.firstIndex(where: { $0.id == conflictID }) else {
            throw VaultSyncPolicyError.invalidSyncState("Unknown conflict id \(conflictID.uuidString)")
        }
        let conflict = state.unresolvedConflicts[index]
        let recordName = conflict.recordID.recordName
        let knownUserDataKey = conflict.userDataKey ?? state.userDataKeyByRecordName[recordName]
        let intentKey = conflictID.uuidString

        // Reject unsupported projectMetadata duplicate-copy resolution explicitly before any mutation.
        if case .saveBothAsCopy = resolution, conflict.recordID.recordType == .projectMetadata,
           !conflict.isRemoteDeletion {
            throw VaultSyncPolicyError.invalidSyncState(
                "Duplicate copy resolution is unsupported for project metadata; choose Keep Local or Accept Remote."
            )
        }

        // CAS pre-check against the disk baseline captured when the conflict was recorded.
        let verifiedBaseline = try await verifyPreResolutionDiskBaseline(
            for: conflict,
            knownUserDataKey: knownUserDataKey
        )

        switch resolution {
        case .keepLocal:
            var rollbackSnapshot = try await captureLocalRollbackSnapshot(
                for: conflict.recordID,
                knownUserDataKey: knownUserDataKey
            )
            let appliedLocalRecord = try await applyConfirmedLocalDraft(
                for: conflict,
                zoneName: conflict.recordID.zoneName,
                baseline: verifiedBaseline
            )
            rollbackSnapshot = rollbackSnapshot.withPostWriteHash(
                conflict.recordID.recordType == .document || conflict.recordID.recordType == .userData
                    ? ProjectDigest.hash(appliedLocalRecord.payload)
                    : nil
            )
            let appliedTag = conflict.remoteChangeTag
            let appliedBaseHash = conflict.isRemoteDeletion ? nil : conflict.remoteContentHash
            do {
                try await store.updateCloudKitStateAtomically { diskState in
                    try Self.verifyUnchangedConflict(conflict, in: diskState)
                    if let tag = appliedTag {
                        diskState.lastSyncedChangeTags[recordName] = tag
                    }
                    diskState.pendingChanges.removeAll { $0.recordID.recordName == recordName }
                    diskState.pendingChanges.append(VaultCloudKitPendingChange(
                        kind: .save(appliedLocalRecord),
                        baseContentHash: appliedBaseHash
                    ))
                    diskState.unresolvedConflicts.removeAll { $0.id == conflictID }
                    diskState.resolutionIntents.removeValue(forKey: intentKey)
                }
            } catch {
                try await throwWithRollback(primary: error, snapshot: rollbackSnapshot)
            }
            return

        case .acceptRemote:
            if conflict.isRemoteDeletion {
                let rollbackSnapshot = try await captureLocalRollbackSnapshot(
                    for: conflict.recordID,
                    knownUserDataKey: knownUserDataKey
                )
                try await applyRemoteDeletion(
                    conflict.recordID,
                    knownUserDataKey: knownUserDataKey,
                    baseline: verifiedBaseline
                )
                do {
                    try await store.updateCloudKitStateAtomically { diskState in
                        try Self.verifyUnchangedConflict(conflict, in: diskState)
                        diskState.lastSyncedHashes.removeValue(forKey: recordName)
                        diskState.lastSyncedChangeTags.removeValue(forKey: recordName)
                        diskState.userDataKeyByRecordName.removeValue(forKey: recordName)
                        diskState.pendingChanges.removeAll { $0.recordID.recordName == recordName }
                        diskState.unresolvedConflicts.removeAll { $0.id == conflictID }
                        diskState.resolutionIntents.removeValue(forKey: intentKey)
                    }
                } catch {
                    try await throwWithRollback(primary: error, snapshot: rollbackSnapshot)
                }
                return
            } else {
                var rollbackSnapshot = try await captureLocalRollbackSnapshot(
                    for: conflict.recordID,
                    knownUserDataKey: knownUserDataKey
                )
                let remoteRecord = VaultCloudKitRecord(
                    id: conflict.recordID,
                    relativePath: conflict.relativePath,
                    documentID: conflict.documentID,
                    title: conflict.title,
                    documentKind: conflict.documentKind,
                    folderPath: conflict.folderPath,
                    userDataKey: conflict.userDataKey,
                    assetReference: conflict.assetReference,
                    payload: conflict.remoteData,
                    contentHash: conflict.remoteContentHash,
                    serverChangeTag: conflict.remoteChangeTag,
                    modifiedAt: conflict.detectedAt,
                    originDeviceID: conflict.remoteDeviceID,
                    isDeleted: false
                )
                try await applyRemoteRecord(remoteRecord, baseline: verifiedBaseline)
                rollbackSnapshot = rollbackSnapshot.withPostWriteHash(
                    conflict.recordID.recordType == .document || conflict.recordID.recordType == .userData
                        ? ProjectDigest.hash(conflict.remoteData)
                        : nil
                )
                let appliedRemoteHash = conflict.remoteContentHash
                let appliedRemoteTag = conflict.remoteChangeTag
                do {
                    try await store.updateCloudKitStateAtomically { diskState in
                        try Self.verifyUnchangedConflict(conflict, in: diskState)
                        diskState.lastSyncedHashes[recordName] = appliedRemoteHash
                        if let tag = appliedRemoteTag {
                            diskState.lastSyncedChangeTags[recordName] = tag
                        }
                        diskState.pendingChanges.removeAll { $0.recordID.recordName == recordName }
                        diskState.unresolvedConflicts.removeAll { $0.id == conflictID }
                        diskState.resolutionIntents.removeValue(forKey: intentKey)
                    }
                } catch {
                    try await throwWithRollback(primary: error, snapshot: rollbackSnapshot)
                }
                return
            }

        case .saveBothAsCopy(let explicitCopyTitle):
            let existingIntent = state.resolutionIntents[intentKey]
            let deterministicDocID = existingIntent?.plannedCopyDocumentID
                ?? Self.deterministicCopyDocumentID(for: conflictID)
            var plannedUserDataKey = existingIntent?.plannedUserDataCopyKey
            var plannedAssetRef = existingIntent?.plannedAssetCopyRef

            var rollbackSnapshot = try await captureLocalRollbackSnapshot(
                for: conflict.recordID,
                knownUserDataKey: knownUserDataKey
            )
            let localRecord = try await applyConfirmedLocalDraft(
                for: conflict,
                zoneName: conflict.recordID.zoneName,
                baseline: verifiedBaseline
            )
            rollbackSnapshot = rollbackSnapshot.withPostWriteHash(
                conflict.recordID.recordType == .document || conflict.recordID.recordType == .userData
                    ? ProjectDigest.hash(localRecord.payload)
                    : nil
            )
            let appliedBothTag = conflict.remoteChangeTag
            let appliedBothBaseHash = conflict.isRemoteDeletion ? nil : conflict.remoteContentHash

            var createdCopyEntry: VaultV2DocumentEntry?
            var createdUserDataCopyKey: (key: String, written: Data)?
            var createdAssetCopy: (ref: String, hash: String)?
            do {
                if !conflict.isRemoteDeletion {
                    switch conflict.recordID.recordType {
                    case .document:
                        let remoteBody = conflict.remoteText ?? Self.lossyUTF8String(conflict.remoteData)
                        let expectedRemoteHash = ProjectDigest.hash(Data(remoteBody.utf8))
                        if let existingEntry = try await store.documentEntry(for: deterministicDocID) {
                            let existingURL = try VaultV2PathSafety.checked(
                                existingEntry.relativePath,
                                under: store.vaultRoot
                            )
                            let existingBytes = try store.files.read(existingURL)
                            guard ProjectDigest.hash(existingBytes) == expectedRemoteHash else {
                                throw VaultSyncPolicyError.invalidSyncState(
                                    "Existing conflict copy \(deterministicDocID.rawValue.uuidString) was modified externally."
                                )
                            }
                            // Reuse unmodified copy from an earlier interrupted attempt without creating a duplicate.
                        } else {
                            let trimmedExplicitTitle = explicitCopyTitle?
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                            let copyTitle: String = if let trimmedExplicitTitle, !trimmedExplicitTitle.isEmpty {
                                trimmedExplicitTitle
                            } else {
                                "\(conflict.title) (충돌 사본)"
                            }
                            let copyDoc = WritingDocument(
                                id: deterministicDocID,
                                title: copyTitle,
                                body: remoteBody,
                                kind: conflict.documentKind ?? .manuscript
                            )
                            createdCopyEntry = try await store.createDocument(copyDoc, inFolder: conflict.folderPath)
                        }

                    case .userData:
                        if let key = conflict.userDataKey {
                            var project = try await store.load()
                            let baseCandidate = "\(key).conflict-\(String(conflict.id.uuidString.prefix(8)).lowercased())"
                            let copyKey: String
                            if let reused = plannedUserDataKey {
                                copyKey = reused
                            } else {
                                copyKey = Self.allocateUniqueUserDataKey(
                                    baseCandidate: baseCandidate,
                                    in: project.userData
                                )
                                plannedUserDataKey = copyKey
                            }
                            let intentSnapshot = VaultCloudKitResolutionIntent(
                                conflictID: conflictID,
                                plannedCopyDocumentID: deterministicDocID,
                                plannedUserDataCopyKey: copyKey,
                                plannedAssetCopyRef: plannedAssetRef,
                                preResolutionDiskHash: conflict.diskBaselineHash
                            )
                            // Persist the allocated key BEFORE creating the copy so retries reuse it
                            // without generating duplicate userData keys if a later write fails.
                            try await store.updateCloudKitStateAtomically { diskState in
                                diskState.resolutionIntents[intentKey] = intentSnapshot
                            }
                            if let existingVal = project.userData[copyKey] {
                                guard existingVal == conflict.remoteData else {
                                    throw VaultSyncPolicyError.invalidSyncState(
                                        "Conflict copy userData key '\(copyKey)' already holds different data."
                                    )
                                }
                            } else {
                                project.userData[copyKey] = conflict.remoteData
                                _ = try await store.save(project)
                                createdUserDataCopyKey = (copyKey, conflict.remoteData)
                            }
                        }

                    case .asset:
                        if let ref = conflict.assetReference {
                            let baseRef = "\(ref).conflict-\(String(conflict.id.uuidString.prefix(8)).lowercased())"
                            let manifest = try await store.manifest()
                            let existingRefs = Set(manifest.assets.map(\.reference))
                            let copyRef: String
                            if let reused = plannedAssetRef {
                                copyRef = reused
                            } else {
                                var candidate = baseRef
                                var suffix = 2
                                while existingRefs.contains(candidate) {
                                    candidate = "\(baseRef)-\(suffix)"
                                    suffix += 1
                                }
                                copyRef = candidate
                                plannedAssetRef = copyRef
                            }
                            let intentSnapshot = VaultCloudKitResolutionIntent(
                                conflictID: conflictID,
                                plannedCopyDocumentID: deterministicDocID,
                                plannedUserDataCopyKey: plannedUserDataKey,
                                plannedAssetCopyRef: copyRef,
                                preResolutionDiskHash: conflict.diskBaselineHash
                            )
                            // Persist the allocated asset reference BEFORE creating the copy so retries reuse it.
                            try await store.updateCloudKitStateAtomically { diskState in
                                diskState.resolutionIntents[intentKey] = intentSnapshot
                            }
                            let remoteHash = ProjectDigest.hash(conflict.remoteData)
                            if let existing = manifest.assets.first(where: { $0.reference == copyRef }) {
                                guard existing.file.contentHash == remoteHash else {
                                    throw VaultSyncPolicyError.invalidSyncState(
                                        "Asset copy reference '\(copyRef)' already holds different bytes."
                                    )
                                }
                            } else {
                                try await store.addAsset(conflict.remoteData, reference: copyRef)
                                createdAssetCopy = (copyRef, remoteHash)
                            }
                        }

                    case .projectMetadata:
                        throw VaultSyncPolicyError.invalidSyncState(
                            "Duplicate copy resolution is unsupported for project metadata."
                        )
                    }
                }
                try await store.updateCloudKitStateAtomically { diskState in
                    try Self.verifyUnchangedConflict(conflict, in: diskState)
                    if let tag = appliedBothTag {
                        diskState.lastSyncedChangeTags[recordName] = tag
                    }
                    diskState.pendingChanges.removeAll { $0.recordID.recordName == recordName }
                    diskState.pendingChanges.append(VaultCloudKitPendingChange(
                        kind: .save(localRecord),
                        baseContentHash: appliedBothBaseHash
                    ))
                    diskState.unresolvedConflicts.removeAll { $0.id == conflictID }
                    diskState.resolutionIntents.removeValue(forKey: intentKey)
                }
            } catch {
                var rollbackErrors: [String] = []
                if let copyEntry = createdCopyEntry {
                    do {
                        let deleted = try await store.deleteUnmodifiedDocumentCopyIfMatches(
                            id: copyEntry.id,
                            expectedRelativePath: copyEntry.relativePath,
                            expectedFileIdentity: copyEntry.fileIdentity,
                            expectedContentHash: copyEntry.contentHash
                        )
                        if !deleted {
                            rollbackErrors.append("Preserved externally edited conflict copy \(copyEntry.relativePath)")
                        }
                    } catch let copyErr {
                        rollbackErrors.append("Copy rollback failed: \(copyErr.localizedDescription)")
                    }
                }
                if let (copyKey, written) = createdUserDataCopyKey {
                    do {
                        var project = try await store.load()
                        if project.userData[copyKey] == written {
                            project.userData.removeValue(forKey: copyKey)
                            _ = try await store.save(project)
                        } else if project.userData[copyKey] != nil {
                            rollbackErrors.append("Preserved modified userData copy '\(copyKey)'")
                        }
                    } catch let userErr {
                        rollbackErrors.append("userData copy rollback failed: \(userErr.localizedDescription)")
                    }
                }
                if let (copyRef, copyHash) = createdAssetCopy {
                    do {
                        let removed = try await store.removeAssetIfMatches(
                            reference: copyRef,
                            expectedContentHash: copyHash
                        )
                        if !removed {
                            rollbackErrors.append("Preserved modified asset copy '\(copyRef)'")
                        }
                    } catch let assetErr {
                        rollbackErrors.append("Asset copy rollback failed: \(assetErr.localizedDescription)")
                    }
                }
                do {
                    try await restoreLocalRollbackSnapshot(rollbackSnapshot)
                } catch let snapErr {
                    rollbackErrors.append("Original rollback failed: \(snapErr.localizedDescription)")
                }
                if rollbackErrors.isEmpty {
                    throw error
                }
                throw VaultSyncPolicyError.invalidSyncState(
                    "\(error.localizedDescription) | Rollback issues: \(rollbackErrors.joined(separator: "; "))"
                )
            }
            return
        }
    }

    private static func deterministicCopyDocumentID(for conflictID: UUID) -> WritingDocumentID {
        let digest = ProjectDigest.hash(Data("purlory-ck-copy:\(conflictID.uuidString.lowercased())".utf8))
        let hex = Array(digest.prefix(32))
        let formatted = "\(String(hex[0 ..< 8]))-\(String(hex[8 ..< 12]))-\(String(hex[12 ..< 16]))-\(String(hex[16 ..< 20]))-\(String(hex[20 ..< 32]))"
        return WritingDocumentID(rawValue: UUID(uuidString: formatted) ?? UUID())
    }

    private static func allocateUniqueUserDataKey(baseCandidate: String, in userData: [String: Data]) -> String {
        if userData[baseCandidate] == nil { return baseCandidate }
        var suffix = 2
        while userData["\(baseCandidate)-\(suffix)"] != nil {
            suffix += 1
        }
        return "\(baseCandidate)-\(suffix)"
    }

    private struct VerifiedDiskBaseline {
        let documentExpectation: VaultV2Store.DocumentCASExpectation?
        let userDataExpectedHash: String?
    }

    private func verifyPreResolutionDiskBaseline(
        for conflict: VaultCloudKitConflict,
        knownUserDataKey: String?
    ) async throws -> VerifiedDiskBaseline {
        switch conflict.recordID.recordType {
        case .document:
            guard let expectedHash = conflict.diskBaselineHash else {
                throw VaultSyncPolicyError.invalidSyncState(
                    "Legacy conflict \(conflict.id.uuidString) lacks a recorded disk baseline hash; re-inspect the file before resolving."
                )
            }
            guard let docID = conflict.documentID else {
                throw VaultSyncPolicyError.invalidSyncState("Missing documentID for conflict \(conflict.id.uuidString)")
            }
            guard let entry = try await store.documentEntry(for: docID) else {
                // Only valid if diskBaselineHash was empty (missing file originally).
                if expectedHash.isEmpty {
                    return VerifiedDiskBaseline(
                        documentExpectation: .init(relativePath: nil, fileIdentity: nil, contentHash: ""),
                        userDataExpectedHash: nil
                    )
                }
                throw VaultSyncPolicyError.invalidSyncState(
                    "Document \(conflict.relativePath) changed or was removed after conflict detection."
                )
            }
            let url = try VaultV2PathSafety.checked(entry.relativePath, under: store.vaultRoot)
            guard store.files.fileExists(at: url) else {
                throw VaultV2OptimisticConflictError(
                    documentID: docID,
                    relativePath: entry.relativePath,
                    expectedBaseHash: expectedHash,
                    actualDiskHash: ProjectDigest.hash(Data()),
                    diskBody: "",
                    isExternalDeletion: true
                )
            }
            let bytes = try store.files.read(url)
            let actualHash = ProjectDigest.hash(bytes)
            guard actualHash == expectedHash else {
                throw VaultV2OptimisticConflictError(
                    documentID: docID,
                    relativePath: entry.relativePath,
                    expectedBaseHash: expectedHash,
                    actualDiskHash: actualHash,
                    diskBody: Self.lossyUTF8String(bytes),
                    isExternalDeletion: false
                )
            }
            let capturedIdentity = try? VaultV2FileIdentity.capture(at: url)
            return VerifiedDiskBaseline(
                documentExpectation: .init(
                    relativePath: entry.relativePath,
                    fileIdentity: capturedIdentity,
                    contentHash: expectedHash
                ),
                userDataExpectedHash: nil
            )
        case .userData:
            guard let expectedHash = conflict.diskBaselineHash else {
                throw VaultSyncPolicyError.invalidSyncState(
                    "Legacy userData conflict \(conflict.id.uuidString) lacks a recorded baseline hash."
                )
            }
            guard let key = knownUserDataKey else {
                return VerifiedDiskBaseline(documentExpectation: nil, userDataExpectedHash: expectedHash)
            }
            let project = try await store.load()
            let currentHash = project.userData[key].map { ProjectDigest.hash($0) } ?? ""
            guard currentHash == expectedHash else {
                throw VaultSyncPolicyError.invalidSyncState(
                    "userData key '\(key)' changed after conflict detection; preserving current value."
                )
            }
            return VerifiedDiskBaseline(documentExpectation: nil, userDataExpectedHash: expectedHash)
        case .asset, .projectMetadata:
            return VerifiedDiskBaseline(documentExpectation: nil, userDataExpectedHash: nil)
        }
    }

    private func throwWithRollback(primary: any Error, snapshot: LocalRollbackSnapshot) async throws -> Never {
        do {
            try await restoreLocalRollbackSnapshot(snapshot)
        } catch let rollbackError {
            throw VaultSyncPolicyError.invalidSyncState(
                "\(primary.localizedDescription) | Rollback issues: \(rollbackError.localizedDescription)"
            )
        }
        throw primary
    }

    private func applyConfirmedLocalDraft(
        for conflict: VaultCloudKitConflict,
        zoneName: String,
        baseline: VerifiedDiskBaseline? = nil
    ) async throws -> VaultCloudKitRecord {
        switch conflict.recordID.recordType {
        case .document:
            guard let docID = conflict.documentID else {
                throw VaultSyncPolicyError.invalidSyncState("Missing documentID for conflict \(conflict.id.uuidString)")
            }
            let localBody = conflict.localText ?? Self.lossyUTF8String(conflict.localData)
            let resolvedTitle = conflict.title.isEmpty
                ? VaultV2Layout.titleFromRelativePath(conflict.relativePath)
                : conflict.title
            let resolvedKind = conflict.documentKind ?? .manuscript
            let entry: VaultV2DocumentEntry
            if let expectation = baseline?.documentExpectation {
                entry = try await store.upsertDocumentIfMatches(
                    id: docID,
                    title: resolvedTitle,
                    body: localBody,
                    kind: resolvedKind,
                    folderPath: conflict.folderPath,
                    expectation: expectation
                )
            } else if try await store.documentEntry(for: docID) != nil {
                entry = try await store.updateDocument(
                    id: docID,
                    title: conflict.title.isEmpty ? nil : conflict.title,
                    body: localBody,
                    kind: conflict.documentKind,
                    folderPath: conflict.folderPath
                )
            } else {
                let doc = WritingDocument(
                    id: docID,
                    title: resolvedTitle,
                    body: localBody,
                    kind: resolvedKind
                )
                entry = try await store.createDocument(doc, inFolder: conflict.folderPath)
            }
            let payload = Data(localBody.utf8)
            let revisionHash = Self.documentRevisionDigest(
                payload: payload,
                title: entry.title,
                kind: entry.kind,
                folderPath: entry.folderPath,
                relativePath: entry.relativePath
            )
            return VaultCloudKitRecord(
                id: conflict.recordID,
                relativePath: entry.relativePath,
                documentID: entry.id,
                title: entry.title,
                documentKind: entry.kind,
                folderPath: entry.folderPath,
                payload: payload,
                contentHash: revisionHash,
                serverChangeTag: conflict.remoteChangeTag,
                modifiedAt: .now,
                originDeviceID: deviceID,
                isDeleted: false
            )

        case .userData:
            if let key = conflict.userDataKey {
                if let expectedHash = baseline?.userDataExpectedHash {
                    try await store.updateUserDataIfMatches(
                        key: key,
                        newData: conflict.localData,
                        expectedBaseHash: expectedHash
                    )
                } else {
                    let manifest = try await store.manifest()
                    let folderMap = Dictionary(uniqueKeysWithValues: manifest.documents.map { ($0.id, $0.folderPath) })
                    var project = try await store.load()
                    project.userData[key] = conflict.localData
                    _ = try await store.save(project, folderPaths: folderMap)
                }
            }
            return VaultCloudKitRecord(
                id: conflict.recordID,
                relativePath: conflict.relativePath,
                documentID: conflict.documentID,
                title: conflict.title,
                documentKind: conflict.documentKind,
                folderPath: conflict.folderPath,
                userDataKey: conflict.userDataKey,
                assetReference: conflict.assetReference,
                payload: conflict.localData,
                contentHash: conflict.localContentHash,
                serverChangeTag: conflict.remoteChangeTag,
                modifiedAt: .now,
                originDeviceID: deviceID,
                isDeleted: false
            )

        case .asset, .projectMetadata:
            return VaultCloudKitRecord(
                id: conflict.recordID,
                relativePath: conflict.relativePath,
                documentID: conflict.documentID,
                title: conflict.title,
                documentKind: conflict.documentKind,
                folderPath: conflict.folderPath,
                userDataKey: conflict.userDataKey,
                assetReference: conflict.assetReference,
                payload: conflict.localData,
                contentHash: conflict.localContentHash,
                serverChangeTag: conflict.remoteChangeTag,
                modifiedAt: .now,
                originDeviceID: deviceID,
                isDeleted: false
            )
        }
    }

    private enum LocalRollbackSnapshot {
        case none
        case document(
            id: WritingDocumentID,
            previous: WritingDocument?,
            folderPath: String,
            previousOrderIndex: Int?,
            previousNeighborID: WritingDocumentID?,
            nextNeighborID: WritingDocumentID?,
            wasTrashed: Bool,
            postWriteHash: String?
        )
        case userData(key: String, previous: Data?, postWriteHash: String?)
        case metadata(title: String, mode: WritingMode, order: [WritingDocumentID], trashed: Set<WritingDocumentID>)

        func withPostWriteHash(_ hash: String?) -> LocalRollbackSnapshot {
            switch self {
            case .none, .metadata:
                self
            case .document(let id, let previous, let folderPath, let idx, let prevID, let nextID, let wasTrashed, _):
                .document(
                    id: id,
                    previous: previous,
                    folderPath: folderPath,
                    previousOrderIndex: idx,
                    previousNeighborID: prevID,
                    nextNeighborID: nextID,
                    wasTrashed: wasTrashed,
                    postWriteHash: hash
                )
            case .userData(let key, let previous, _):
                .userData(key: key, previous: previous, postWriteHash: hash)
            }
        }
    }

    private func captureLocalRollbackSnapshot(
        for recordID: VaultCloudKitRecordID,
        knownUserDataKey: String?
    ) async throws -> LocalRollbackSnapshot {
        switch recordID.recordType {
        case .document:
            let prefix = "doc-"
            guard recordID.recordName.hasPrefix(prefix),
                  let uuid = UUID(uuidString: String(recordID.recordName.dropFirst(prefix.count))) else {
                return .none
            }
            let docID = WritingDocumentID(rawValue: uuid)
            let manifest = try await store.manifest()
            let orderIndex = manifest.documents.firstIndex { $0.id == docID }
            let entry = orderIndex.map { manifest.documents[$0] }
            let prevNeighbor = orderIndex.flatMap { $0 > 0 ? manifest.documents[$0 - 1].id : nil }
            let nextNeighbor = orderIndex
                .flatMap { $0 + 1 < manifest.documents.count ? manifest.documents[$0 + 1].id : nil }
            let wasTrashed = manifest.trashedDocumentIDs.contains(docID)
            let project = try await store.load()
            let doc = project.documents.first { $0.id == docID }
            return .document(
                id: docID,
                previous: doc,
                folderPath: entry?.folderPath ?? "",
                previousOrderIndex: orderIndex,
                previousNeighborID: prevNeighbor,
                nextNeighborID: nextNeighbor,
                wasTrashed: wasTrashed,
                postWriteHash: nil
            )
        case .userData:
            let project = try await store.load()
            let targetKey = knownUserDataKey ?? project.userData.keys.first {
                Self.userDataRecordName(for: $0) == recordID.recordName
            }
            guard let targetKey else { return .none }
            return .userData(key: targetKey, previous: project.userData[targetKey], postWriteHash: nil)
        case .projectMetadata:
            let manifest = try await store.manifest()
            return .metadata(
                title: manifest.title,
                mode: manifest.mode,
                order: manifest.documents.map(\.id),
                trashed: manifest.trashedDocumentIDs
            )
        case .asset:
            return .none
        }
    }

    private func restoreLocalRollbackSnapshot(_ snapshot: LocalRollbackSnapshot) async throws {
        switch snapshot {
        case .none:
            return
        case .document(
            let id,
            let previous,
            let folderPath,
            let orderIndex,
            let prevNeighbor,
            let nextNeighbor,
            let wasTrashed,
            let postWriteHash
        ):
            if let previous {
                if let currentEntry = try await store.documentEntry(for: id) {
                    if let postWriteHash {
                        let url = try VaultV2PathSafety.checked(currentEntry.relativePath, under: store.vaultRoot)
                        let diskBytes = try store.files.read(url)
                        let actualHash = ProjectDigest.hash(diskBytes)
                        guard actualHash == postWriteHash else {
                            throw VaultSyncPolicyError.invalidSyncState(
                                "Preserved external edit at \(currentEntry.relativePath) during rollback."
                            )
                        }
                    }
                    _ = try await store.updateDocument(
                        id: id,
                        title: previous.title,
                        body: previous.body,
                        kind: previous.kind,
                        folderPath: folderPath,
                        expectedBaseContentHash: postWriteHash
                    )
                } else {
                    _ = try await store.insertDocumentWithOrderAndTrash(
                        previous,
                        inFolder: folderPath,
                        preferredIndex: orderIndex,
                        previousNeighborID: prevNeighbor,
                        nextNeighborID: nextNeighbor,
                        isTrashed: wasTrashed
                    )
                }
            } else if let currentEntry = try await store.documentEntry(for: id) {
                if let postWriteHash {
                    let deleted = try await store.deleteUnmodifiedDocumentCopyIfMatches(
                        id: id,
                        expectedRelativePath: currentEntry.relativePath,
                        expectedFileIdentity: currentEntry.fileIdentity,
                        expectedContentHash: postWriteHash
                    )
                    if !deleted {
                        throw VaultSyncPolicyError.invalidSyncState(
                            "Preserved externally edited file at \(currentEntry.relativePath) during rollback."
                        )
                    }
                } else {
                    try await store.deleteDocument(id: id, moveToTrash: false)
                }
            }
        case .userData(let key, let previous, let postWriteHash):
            let manifest = try await store.manifest()
            let folderMap = Dictionary(uniqueKeysWithValues: manifest.documents.map { ($0.id, $0.folderPath) })
            var project = try await store.load()
            if let postWriteHash {
                let currentHash = project.userData[key].map { ProjectDigest.hash($0) } ?? ""
                guard currentHash == postWriteHash else {
                    throw VaultSyncPolicyError.invalidSyncState(
                        "Preserved concurrently modified userData key '\(key)' during rollback."
                    )
                }
            }
            project.userData[key] = previous
            _ = try await store.save(project, folderPaths: folderMap)
        case .metadata(let title, let mode, let order, let trashed):
            let manifest = try await store.manifest()
            let folderMap = Dictionary(uniqueKeysWithValues: manifest.documents.map { ($0.id, $0.folderPath) })
            var project = try await store.load()
            project.title = title
            project.mode = mode
            let byID = Dictionary(uniqueKeysWithValues: project.documents.map { ($0.id, $0) })
            var reordered = order.compactMap { byID[$0] }
            let seen = Set(reordered.map(\.id))
            reordered.append(contentsOf: project.documents.filter { !seen.contains($0.id) })
            project.documents = reordered
            project.trashedDocumentIDs = trashed.intersection(Set(project.documents.map(\.id)))
            _ = try await store.save(project, folderPaths: folderMap)
        }
    }

    // MARK: - Durable Record Mapping & Filtering

    private func buildDurableRecords(
        manifest: VaultV2Manifest,
        project: WritingProject,
        assets: ProjectAssetCatalog,
        zoneName: String,
        changeTags: [String: String]
    ) throws -> [String: VaultCloudKitRecord] {
        var result: [String: VaultCloudKitRecord] = [:]

        // 1. Project metadata record (.purlory/project.json metadata projection)
        try VaultSyncExclusionRules.validateCloudKitSyncPath(VaultV2Layout.manifestRelativePath)
        let metaPayload = ProjectMetadataPayload(
            projectID: manifest.id,
            title: manifest.title,
            mode: manifest.mode,
            trashedDocumentIDs: manifest.trashedDocumentIDs.sorted {
                $0.rawValue.uuidString < $1.rawValue.uuidString
            },
            documentOrder: manifest.documents.map(\.id)
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let metaData = try encoder.encode(metaPayload)
        let metaName = "meta-\(manifest.id.rawValue.uuidString.lowercased())"
        result[metaName] = VaultCloudKitRecord(
            id: VaultCloudKitRecordID(zoneName: zoneName, recordName: metaName, recordType: .projectMetadata),
            relativePath: VaultV2Layout.manifestRelativePath,
            title: manifest.title,
            payload: metaData,
            contentHash: ProjectDigest.hash(metaData),
            serverChangeTag: changeTags[metaName],
            originDeviceID: deviceID
        )

        // 2. Durable plain-text `.md` documents (digest includes body + title/kind/folderPath/relativePath)
        let docBodyByID = Dictionary(uniqueKeysWithValues: project.documents.map { ($0.id, $0.body) })
        for entry in manifest.documents {
            try VaultSyncExclusionRules.validateCloudKitSyncPath(entry.relativePath)
            let body = docBodyByID[entry.id] ?? ""
            let payload = Data(body.utf8)
            let revisionHash = Self.documentRevisionDigest(
                payload: payload,
                title: entry.title,
                kind: entry.kind,
                folderPath: entry.folderPath,
                relativePath: entry.relativePath
            )
            let recordName = "doc-\(entry.id.rawValue.uuidString.lowercased())"
            result[recordName] = VaultCloudKitRecord(
                id: VaultCloudKitRecordID(zoneName: zoneName, recordName: recordName, recordType: .document),
                relativePath: entry.relativePath,
                documentID: entry.id,
                title: entry.title,
                documentKind: entry.kind,
                folderPath: entry.folderPath,
                payload: payload,
                contentHash: revisionHash,
                serverChangeTag: changeTags[recordName],
                originDeviceID: deviceID
            )
        }

        // 3. Durable `.purlory/user-data/` entries
        for (key, record) in manifest.userData.sorted(by: { $0.key < $1.key }) {
            try VaultSyncExclusionRules.validateCloudKitSyncPath(record.relativePath)
            guard let bytes = project.userData[key] else { continue }
            let recordName = Self.userDataRecordName(for: key)
            result[recordName] = VaultCloudKitRecord(
                id: VaultCloudKitRecordID(zoneName: zoneName, recordName: recordName, recordType: .userData),
                relativePath: record.relativePath,
                title: key,
                userDataKey: key,
                payload: bytes,
                contentHash: ProjectDigest.hash(bytes),
                serverChangeTag: changeTags[recordName],
                originDeviceID: deviceID
            )
        }

        // 4. Durable `.purlory/assets/` entries
        for asset in manifest.assets {
            try VaultSyncExclusionRules.validateCloudKitSyncPath(asset.file.relativePath)
            guard let bytes = assets.data(for: asset.reference) else { continue }
            let refHash = ProjectDigest.hash(Data(asset.reference.utf8))
            let recordName = "asset-\(refHash)"
            result[recordName] = VaultCloudKitRecord(
                id: VaultCloudKitRecordID(zoneName: zoneName, recordName: recordName, recordType: .asset),
                relativePath: asset.file.relativePath,
                title: asset.reference,
                assetReference: asset.reference,
                payload: bytes,
                contentHash: ProjectDigest.hash(bytes),
                serverChangeTag: changeTags[recordName],
                originDeviceID: deviceID
            )
        }

        return result
    }

    private func applyRemoteRecord(
        _ record: VaultCloudKitRecord,
        baseline: VerifiedDiskBaseline? = nil
    ) async throws {
        try VaultSyncExclusionRules.validateCloudKitSyncPath(record.relativePath)

        switch record.id.recordType {
        case .document:
            guard let docID = record.documentID,
                  let body = String(data: record.payload, encoding: .utf8) else {
                throw VaultSyncPolicyError
                    .invalidSyncState("Invalid remote document payload for \(record.id.recordName)")
            }
            let title = record.title ?? VaultV2Layout.titleFromRelativePath(record.relativePath)
            let folderPath = record.folderPath ?? VaultV2Layout.folderPath(forRelativePath: record.relativePath)
            let kind = record.documentKind ?? VaultV2Layout.inferDocumentKind(forRelativePath: record.relativePath)

            if let expectation = baseline?.documentExpectation {
                _ = try await store.upsertDocumentIfMatches(
                    id: docID,
                    title: title,
                    body: body,
                    kind: kind,
                    folderPath: folderPath,
                    expectation: expectation
                )
            } else if try await store.documentEntry(for: docID) != nil {
                _ = try await store.updateDocument(
                    id: docID,
                    title: title,
                    body: body,
                    kind: kind,
                    folderPath: folderPath
                )
            } else {
                _ = try await store.createDocument(
                    WritingDocument(id: docID, title: title, body: body, kind: kind),
                    inFolder: folderPath
                )
            }

        case .projectMetadata:
            guard let meta = try? JSONDecoder().decode(ProjectMetadataPayload.self, from: record.payload) else {
                return
            }
            let manifest = try await store.manifest()
            let folderMap = Dictionary(uniqueKeysWithValues: manifest.documents.map { ($0.id, $0.folderPath) })
            var project = try await store.load()
            project.title = meta.title
            project.mode = meta.mode
            if let remoteOrder = meta.documentOrder {
                let byID = Dictionary(uniqueKeysWithValues: project.documents.map { ($0.id, $0) })
                var reordered: [WritingDocument] = []
                reordered.reserveCapacity(project.documents.count)
                var seen = Set<WritingDocumentID>()
                for id in remoteOrder {
                    if let doc = byID[id], seen.insert(id).inserted {
                        reordered.append(doc)
                    }
                }
                for doc in project.documents where !seen.contains(doc.id) {
                    reordered.append(doc)
                }
                project.documents = reordered
            }
            let existingIDs = Set(project.documents.map(\.id))
            project.trashedDocumentIDs = Set(meta.trashedDocumentIDs).intersection(existingIDs)
            _ = try await store.save(project, folderPaths: folderMap)

        case .userData:
            guard let key = record.userDataKey else { return }
            if let expectedHash = baseline?.userDataExpectedHash {
                try await store.updateUserDataIfMatches(
                    key: key,
                    newData: record.payload,
                    expectedBaseHash: expectedHash
                )
            } else {
                let manifest = try await store.manifest()
                let folderMap = Dictionary(uniqueKeysWithValues: manifest.documents.map { ($0.id, $0.folderPath) })
                var project = try await store.load()
                project.userData[key] = record.payload
                _ = try await store.save(project, folderPaths: folderMap)
            }

        case .asset:
            guard let reference = record.assetReference else { return }
            try await store.addAsset(record.payload, reference: reference)
        }
    }

    private static func documentRevisionDigest(
        payload: Data,
        title: String,
        kind: WritingDocument.Kind,
        folderPath: String,
        relativePath: String
    ) -> String {
        var hasher = SHA256()
        hasher.update(data: payload)
        for field in [title, kind.rawValue, folderPath, relativePath] {
            hasher.update(data: Data([0x1F]))
            hasher.update(data: Data(field.utf8))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func userDataRecordName(for key: String) -> String {
        "userdata-\(ProjectDigest.hash(Data(key.utf8)))"
    }

    private func applyRemoteDeletion(
        _ recordID: VaultCloudKitRecordID,
        knownUserDataKey: String? = nil,
        baseline: VerifiedDiskBaseline? = nil
    ) async throws {
        switch recordID.recordType {
        case .document:
            let prefix = "doc-"
            guard recordID.recordName.hasPrefix(prefix),
                  let uuid = UUID(uuidString: String(recordID.recordName.dropFirst(prefix.count))) else {
                return
            }
            let docID = WritingDocumentID(rawValue: uuid)
            if let expectation = baseline?.documentExpectation {
                try await store.deleteDocumentIfMatches(id: docID, expectation: expectation)
            } else if try await store.documentEntry(for: docID) != nil {
                try await store.deleteDocument(id: docID, moveToTrash: false)
            }
        case .userData:
            let manifest = try await store.manifest()
            let targetKey = knownUserDataKey ?? manifest.userData.keys
                .first { Self.userDataRecordName(for: $0) == recordID.recordName }
            if let targetKey {
                if let expectedHash = baseline?.userDataExpectedHash {
                    try await store.updateUserDataIfMatches(
                        key: targetKey,
                        newData: nil,
                        expectedBaseHash: expectedHash
                    )
                } else {
                    let folderMap = Dictionary(uniqueKeysWithValues: manifest.documents.map { ($0.id, $0.folderPath) })
                    var project = try await store.load()
                    if project.userData.removeValue(forKey: targetKey) != nil {
                        _ = try await store.save(project, folderPaths: folderMap)
                    }
                }
            }
        case .projectMetadata, .asset:
            break
        }
    }

    private func makeConflict(
        id: UUID = UUID(),
        localRecord: VaultCloudKitRecord,
        remoteRecord: VaultCloudKitRecord,
        baseHash: String?,
        diskBaselineHash: String? = nil
    ) -> VaultCloudKitConflict {
        VaultCloudKitConflict(
            id: id,
            recordID: localRecord.id,
            documentID: localRecord.documentID ?? remoteRecord.documentID,
            relativePath: localRecord.relativePath,
            title: localRecord.title ?? remoteRecord.title ?? VaultV2Layout
                .titleFromRelativePath(localRecord.relativePath),
            folderPath: localRecord.folderPath ?? remoteRecord.folderPath ?? "",
            documentKind: localRecord.documentKind ?? remoteRecord.documentKind,
            userDataKey: localRecord.userDataKey ?? remoteRecord.userDataKey,
            assetReference: localRecord.assetReference ?? remoteRecord.assetReference,
            localData: localRecord.payload,
            remoteData: remoteRecord.payload,
            localContentHash: localRecord.contentHash,
            remoteContentHash: remoteRecord.contentHash,
            baseContentHash: baseHash,
            remoteChangeTag: remoteRecord.serverChangeTag,
            remoteDeviceID: remoteRecord.originDeviceID,
            isRemoteDeletion: remoteRecord.isDeleted,
            diskBaselineHash: diskBaselineHash
        )
    }

    private func upsertConflict(
        _ conflict: VaultCloudKitConflict,
        in state: inout VaultCloudKitStateSerialization
    ) {
        if let existingIndex = state.unresolvedConflicts.firstIndex(where: {
            $0.recordID.recordName == conflict.recordID.recordName
        }) {
            state.unresolvedConflicts[existingIndex] = conflict
        } else {
            state.unresolvedConflicts.append(conflict)
        }
    }

    private func inferRecordID(recordName: String, zoneName: String) -> VaultCloudKitRecordID? {
        if recordName.hasPrefix("doc-") {
            return VaultCloudKitRecordID(zoneName: zoneName, recordName: recordName, recordType: .document)
        }
        if recordName.hasPrefix("userdata-") {
            return VaultCloudKitRecordID(zoneName: zoneName, recordName: recordName, recordType: .userData)
        }
        if recordName.hasPrefix("asset-") {
            return VaultCloudKitRecordID(zoneName: zoneName, recordName: recordName, recordType: .asset)
        }
        if recordName.hasPrefix("meta-") {
            return VaultCloudKitRecordID(zoneName: zoneName, recordName: recordName, recordType: .projectMetadata)
        }
        return nil
    }

    private func resolveTransport(zoneName: String) -> any VaultCloudKitSyncTransport {
        if let activeTransport {
            return activeTransport
        }
        let created = transportFactory(zoneName)
        activeTransport = created
        return created
    }

    // MARK: - Durable Local State File (.purlory/sync/cloudkit-state.json)

    private static func verifyUnchangedConflict(
        _ expected: VaultCloudKitConflict,
        in diskState: VaultCloudKitStateSerialization
    ) throws {
        guard let current = diskState.unresolvedConflicts.first(where: { $0.id == expected.id }),
              current.localContentHash == expected.localContentHash,
              current.diskBaselineHash == expected.diskBaselineHash,
              current.remoteContentHash == expected.remoteContentHash,
              current.isRemoteDeletion == expected.isRemoteDeletion else {
            throw VaultSyncPolicyError.invalidSyncState(
                "Conflict \(expected.id.uuidString) changed concurrently during resolution."
            )
        }
    }

    private func readPersistedState() async throws -> VaultCloudKitStateSerialization {
        try await store.readCloudKitStateAtomically()
    }
}
