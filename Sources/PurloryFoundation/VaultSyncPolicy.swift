import Foundation

/// Ownership boundary of a Vault v2 folder on disk.
/// Used to enforce strict mutual exclusion between Purlory-managed CloudKit sync and external folder sync.
public enum VaultStorageOwnership: String, Codable, Equatable, Sendable {
    /// Vault resides inside Purlory's managed container (`Documents/Purlory/Vaults/`).
    /// Eligible for `.localOnly` or `.managedCloudKit` multi-device sync.
    case purloryManaged
    /// Vault resides in a user-selected external folder (e.g. iCloud Drive, Dropbox, Git working folder).
    /// Eligible ONLY for `.localOnly` or `.externalFolder` (`VaultV2ExternalWatcher`); CloudKit sync is forbidden.
    case externalFolder
}

/// Active multi-device / disk synchronization strategy for a Vault v2 project.
/// Orthogonal to local Git v2 version history and explicit Git remote backup pushes.
public enum VaultSyncMode: String, Codable, Equatable, Sendable {
    /// Default: 100% offline local-only storage. Zero CloudKit initialization, zero network calls, zero telemetry.
    case localOnly
    /// CloudKit (`CKSyncEngine`) multi-device sync for Purlory-managed vaults only.
    case managedCloudKit
    /// External folder sync coordinated via `VaultV2ExternalWatcher` (FSEvents); CloudKit is strictly disabled.
    case externalFolder
}

public enum VaultSyncPolicyError: Error, LocalizedError, Equatable, Sendable {
    case cloudKitForbiddenForExternalFolder
    case externalFolderModeRequiresExternalVault
    case cloudKitDisabledInLocalOnlyMode
    case excludedSyncPath(String)
    case unsafeSyncPath(String)
    case missingVaultManifest
    case invalidSyncState(String)
    case transportError(String)
    case unresolvedConflict(WritingDocumentID)
    case cloudKitEntitlementMissing(String)

    public var errorDescription: String? {
        switch self {
        case .cloudKitForbiddenForExternalFolder:
            return "외부 폴더(iCloud Drive·Dropbox 등) 보관함에서는 이중 동기화 충돌을 막기 위해 CloudKit 동기화를 사용할 수 없습니다."
        case .externalFolderModeRequiresExternalVault:
            return "외부 폴더 동기화 모드는 외부 폴더로 연 보관함에서만 사용할 수 있습니다."
        case .cloudKitDisabledInLocalOnlyMode:
            return "로컬 전용 모드에서는 CloudKit 동기화가 비활성화되어 있습니다."
        case .excludedSyncPath(let path):
            return "동기화 및 Git 기록에서 제외된 내부/파생 경로입니다: \(path)"
        case .unsafeSyncPath(let path):
            return "보관함 밖 경로나 심볼릭 링크는 동기화할 수 없습니다: \(path)"
        case .missingVaultManifest:
            return "보관함 메타데이터(.purlory/project.json)를 찾을 수 없습니다."
        case .invalidSyncState(let reason):
            return "동기화 상태를 해석할 수 없습니다: \(reason)"
        case .transportError(let message):
            return "동기화 네트워크 오류: \(message)"
        case .unresolvedConflict:
            return "해결되지 않은 다기기 동기화 충돌이 남아 있습니다."
        case .cloudKitEntitlementMissing(let containerIdentifier):
            return "이 빌드에는 iCloud(CloudKit) 권한(\(containerIdentifier))이 서명되어 있지 않아 iCloud 동기화를 시작할 수 없습니다. 로컬 저장과 일반 폴더 감시는 계속 정상 동작합니다."
        }
    }
}

/// Explicit, validated policy separating local-only operation, managed CloudKit sync,
/// external folder sync, and optional Git remote push.
public struct VaultSyncPolicy: Codable, Equatable, Sendable {
    public var ownership: VaultStorageOwnership
    public var mode: VaultSyncMode
    public var gitRemotePushEnabled: Bool

    public init(
        ownership: VaultStorageOwnership = .purloryManaged,
        mode: VaultSyncMode = .localOnly,
        gitRemotePushEnabled: Bool = false
    ) {
        self.ownership = ownership
        self.mode = mode
        self.gitRemotePushEnabled = gitRemotePushEnabled
    }

    public static func localOnly(
        ownership: VaultStorageOwnership = .purloryManaged,
        gitRemotePushEnabled: Bool = false
    ) -> VaultSyncPolicy {
        VaultSyncPolicy(
            ownership: ownership,
            mode: .localOnly,
            gitRemotePushEnabled: gitRemotePushEnabled
        )
    }

    public static func managedCloudKit(gitRemotePushEnabled: Bool = false) -> VaultSyncPolicy {
        VaultSyncPolicy(
            ownership: .purloryManaged,
            mode: .managedCloudKit,
            gitRemotePushEnabled: gitRemotePushEnabled
        )
    }

    public static func externalFolder(gitRemotePushEnabled: Bool = false) -> VaultSyncPolicy {
        VaultSyncPolicy(
            ownership: .externalFolder,
            mode: .externalFolder,
            gitRemotePushEnabled: gitRemotePushEnabled
        )
    }

    /// Validates strict mutual exclusion between managed CloudKit sync and external-folder sync.
    public func validate() throws {
        switch (ownership, mode) {
        case (.externalFolder, .managedCloudKit):
            throw VaultSyncPolicyError.cloudKitForbiddenForExternalFolder
        case (.purloryManaged, .externalFolder):
            throw VaultSyncPolicyError.externalFolderModeRequiresExternalVault
        case (.purloryManaged, .localOnly),
             (.purloryManaged, .managedCloudKit),
             (.externalFolder, .localOnly),
             (.externalFolder, .externalFolder):
            return
        }
    }

    public var allowsCloudKitSync: Bool {
        ownership == .purloryManaged && mode == .managedCloudKit
    }

    public var allowsExternalFolderSync: Bool {
        ownership == .externalFolder && mode == .externalFolder
    }

    public var isStrictlyOffline: Bool {
        mode == .localOnly && !gitRemotePushEnabled
    }
}

/// Shared path boundary rules ensuring rebuildable derived intelligence, lock files,
/// local sync state, and `.git/` internals are NEVER leaked into Git history or CloudKit records.
public enum VaultSyncExclusionRules {
    public static let syncStateDirectory = ".purlory/sync"
    public static let cloudKitStateRelativePath = ".purlory/sync/cloudkit-state.json"

    private static let excludedSidecarExactPaths: Set<String> = [
        ".purlory/.vault.lock",
        ".purlory/previous-project.json",
        ".purlory/knowledge.sqlite3",
        ".purlory/knowledge.sqlite3-wal",
        ".purlory/knowledge.sqlite3-shm",
        ".purlory/knowledge.sqlite3-journal",
    ]

    private static let excludedSidecarPrefixes: [String] = [
        ".purlory/cache/",
        ".purlory/sync/",
        ".purlory/knowledge.sqlite3",
    ]

    /// Returns `true` when `relativePath` must NEVER be committed to Git v2 trees or pushed to remotes.
    public static func isExcludedFromGit(_ relativePath: String) -> Bool {
        isExcludedInternalOrDerivedPath(relativePath)
    }

    /// Returns `true` when `relativePath` must NEVER be uploaded or synchronized via CloudKit.
    public static func isExcludedFromCloudKit(_ relativePath: String) -> Bool {
        isExcludedInternalOrDerivedPath(relativePath)
    }

    /// Validates that `relativePath` is safe (no traversal) and eligible for CloudKit sync.
    public static func validateCloudKitSyncPath(_ relativePath: String) throws {
        let normalized = normalize(relativePath)
        guard !normalized.isEmpty else {
            throw VaultSyncPolicyError.unsafeSyncPath(relativePath)
        }
        do {
            try VaultV2PathSafety.validateRelative(normalized)
        } catch {
            throw VaultSyncPolicyError.unsafeSyncPath(relativePath)
        }
        if isExcludedFromCloudKit(normalized) {
            throw VaultSyncPolicyError.excludedSyncPath(relativePath)
        }
    }

    /// Returns `true` when `relativePath` represents durable user content or durable `.purlory/` metadata.
    public static func isDurableVaultPath(_ relativePath: String) -> Bool {
        let normalized = normalize(relativePath)
        guard !normalized.isEmpty, !isExcludedInternalOrDerivedPath(normalized) else {
            return false
        }
        let lower = normalized.lowercased()
        if lower == ".purlory/project.json"
            || lower.hasPrefix(".purlory/user-data/")
            || lower.hasPrefix(".purlory/assets/")
            || lower.hasPrefix(".purlory/trash/")
            || lower.hasPrefix(".purlory/legacy-source-") {
            return true
        }
        if lower.hasPrefix(".purlory/") || lower == ".purlory" {
            return false
        }
        return lower.hasSuffix(".md")
    }

    private static func isExcludedInternalOrDerivedPath(_ relativePath: String) -> Bool {
        let normalized = normalize(relativePath)
        guard !normalized.isEmpty else { return true }
        let lower = normalized.lowercased()

        // Never sync or nest `.git/` repository internals
        if lower == ".git" || lower.hasPrefix(".git/") {
            return true
        }

        // Exact & prefix exclusions under `.purlory/`
        if excludedSidecarExactPaths.contains(lower) {
            return true
        }
        if lower == ".purlory/cache" || lower == ".purlory/sync" {
            return true
        }
        for prefix in excludedSidecarPrefixes where lower.hasPrefix(prefix) {
            return true
        }

        // Component-level transient/OS/temp exclusions
        let components = normalized.split(separator: "/").map(String.init)
        for (index, component) in components.enumerated() {
            let compLower = component.lowercased()
            if compLower == ".git" || compLower == ".ds_store" {
                return true
            }
            if compLower.hasSuffix(".tmp") || compLower.hasSuffix(".swp") || compLower.hasSuffix("~") {
                return true
            }
            if compLower.contains(".dat.nosync") || compLower.contains(".sb-") {
                return true
            }
            // Reject hidden dotfiles/dotfolders outside `.purlory` itself
            if component.hasPrefix(".") {
                if index == 0 && compLower == ".purlory" {
                    continue
                }
                return true
            }
        }
        return false
    }

    private static func normalize(_ relativePath: String) -> String {
        var path = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        while path.hasPrefix("./") {
            path.removeFirst(2)
        }
        while path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }
}
