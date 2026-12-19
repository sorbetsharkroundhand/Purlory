import Foundation
import PurloryFoundation

/// Durable active persistence target recorded alongside `active-project.json` in `ProjectStore.root`.
public enum VaultV2ActiveTarget: Codable, Equatable, Sendable {
    case legacyProjectStore
    case vaultV2(projectID: WritingProjectID, vaultPath: String)
}

/// Registered Vault v2 folder mapping for a specific `WritingProjectID`.
/// Preserves continuity across app restarts and recent-project switches without modifying legacy v1 bundles.
public struct VaultV2RegisteredVault: Codable, Equatable, Sendable {
    public let projectID: WritingProjectID
    public let vaultPath: String
    public let bookmarkData: Data?
    public let ownership: VaultStorageOwnership
    public let updatedAt: Date

    public init(
        projectID: WritingProjectID,
        vaultPath: String,
        bookmarkData: Data? = nil,
        ownership: VaultStorageOwnership,
        updatedAt: Date = .now
    ) {
        self.projectID = projectID
        self.vaultPath = vaultPath
        self.bookmarkData = bookmarkData
        self.ownership = ownership
        self.updatedAt = updatedAt
    }
}

/// Persisted registry of active and previously opened/migrated Vault v2 locations.
public struct VaultV2ActiveRegistry: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var activeTarget: VaultV2ActiveTarget
    public var vaults: [String: VaultV2RegisteredVault]

    public init(
        version: Int = currentVersion,
        activeTarget: VaultV2ActiveTarget = .legacyProjectStore,
        vaults: [String: VaultV2RegisteredVault] = [:]
    ) {
        self.version = version
        self.activeTarget = activeTarget
        self.vaults = vaults
    }

    public func registeredVault(for projectID: WritingProjectID) -> VaultV2RegisteredVault? {
        vaults[Self.key(for: projectID)]
    }

    public static func key(for projectID: WritingProjectID) -> String {
        projectID.rawValue.uuidString.lowercased()
    }
}

/// Resolved Vault v2 filesystem URL plus optional active security-scoped resource handle.
public struct VaultV2ResolvedLocation: @unchecked Sendable {
    public let url: URL
    public let securityScopedURL: URL?
    public let refreshedBookmarkData: Data?
    public let ownership: VaultStorageOwnership

    public init(
        url: URL,
        securityScopedURL: URL?,
        refreshedBookmarkData: Data?,
        ownership: VaultStorageOwnership
    ) {
        self.url = url
        self.securityScopedURL = securityScopedURL
        self.refreshedBookmarkData = refreshedBookmarkData
        self.ownership = ownership
    }
}

/// Atomic file-backed store for `vault-registry.json` rooted inside `ProjectStore.root`.
/// Completely isolated per `ProjectStore(root:)` so tests and sandboxed user containers never cross-contaminate.
public struct VaultV2RegistryStore: Sendable {
    public static let filename = "vault-registry.json"

    public let root: URL
    private let files: any ProjectFileSystem

    public init(root: URL, fileSystem: any ProjectFileSystem = LocalProjectFileSystem()) {
        self.root = root.standardizedFileURL.resolvingSymlinksInPath()
        self.files = fileSystem
    }

    public var registryURL: URL {
        root.appendingPathComponent(Self.filename, isDirectory: false)
    }

    public func load() throws -> VaultV2ActiveRegistry {
        let url = registryURL
        try VaultV2PathSafety.rejectSymlink(url)
        guard files.fileExists(at: url) else {
            return VaultV2ActiveRegistry()
        }
        let data = try files.read(url)
        let decoded = try JSONDecoder().decode(VaultV2ActiveRegistry.self, from: data)
        guard decoded.version == VaultV2ActiveRegistry.currentVersion else {
            throw ProjectStoreError.invalidManifest
        }
        return decoded
    }

    public func save(_ registry: VaultV2ActiveRegistry) throws {
        try files.createDirectory(at: root)
        let url = registryURL
        try VaultV2PathSafety.rejectSymlink(url)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(registry)
        try files.writeAtomically(data, to: url)
    }

    @discardableResult
    public func recordActiveVault(
        projectID: WritingProjectID,
        vaultURL: URL,
        ownership: VaultStorageOwnership,
        createSecurityBookmark: Bool = false
    ) throws -> VaultV2RegisteredVault {
        let canonical = try Self.canonicalVaultURLPreservingLeaf(vaultURL)
        var registry = (try? load()) ?? VaultV2ActiveRegistry()
        let key = VaultV2ActiveRegistry.key(for: projectID)
        let existingBookmark = registry.vaults[key]?.bookmarkData
        let bookmarkData: Data?
        if createSecurityBookmark {
            bookmarkData = Self.makeSecurityScopedBookmark(for: canonical) ?? existingBookmark
        } else {
            bookmarkData = existingBookmark
        }
        let entry = VaultV2RegisteredVault(
            projectID: projectID,
            vaultPath: canonical.path,
            bookmarkData: bookmarkData,
            ownership: ownership,
            updatedAt: .now
        )
        registry.vaults[key] = entry
        registry.activeTarget = .vaultV2(projectID: projectID, vaultPath: canonical.path)
        try save(registry)
        return entry
    }

    public func updateBookmark(_ bookmarkData: Data, for projectID: WritingProjectID) throws {
        var registry = try load()
        let key = VaultV2ActiveRegistry.key(for: projectID)
        guard let existing = registry.vaults[key] else { return }
        registry.vaults[key] = VaultV2RegisteredVault(
            projectID: existing.projectID,
            vaultPath: existing.vaultPath,
            bookmarkData: bookmarkData,
            ownership: existing.ownership,
            updatedAt: .now
        )
        try save(registry)
    }

    public func markLegacyProjectActive() throws {
        guard files.fileExists(at: registryURL) else { return }
        var registry = (try? load()) ?? VaultV2ActiveRegistry()
        guard registry.activeTarget != .legacyProjectStore else { return }
        registry.activeTarget = .legacyProjectStore
        try save(registry)
    }

    public func registeredVault(for projectID: WritingProjectID) throws -> VaultV2RegisteredVault? {
        try load().registeredVault(for: projectID)
    }

    public func resolveVaultLocation(for entry: VaultV2RegisteredVault) throws -> VaultV2ResolvedLocation {
        if let bookmarkData = entry.bookmarkData {
            var isStale = false
            if let resolved = try? URL(
                resolvingBookmarkData: bookmarkData,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                let scoped = resolved.startAccessingSecurityScopedResource()
                do {
                    let canonical = try Self.canonicalVaultURLPreservingLeaf(resolved)
                    if FileManager.default.fileExists(atPath: canonical.path) {
                        let refreshed = isStale ? Self.makeSecurityScopedBookmark(for: resolved) : nil
                        return VaultV2ResolvedLocation(
                            url: canonical,
                            securityScopedURL: scoped ? resolved : nil,
                            refreshedBookmarkData: refreshed,
                            ownership: entry.ownership
                        )
                    }
                    if scoped { resolved.stopAccessingSecurityScopedResource() }
                } catch {
                    if scoped { resolved.stopAccessingSecurityScopedResource() }
                    throw error
                }
            }
        }

        let fallbackURL = URL(fileURLWithPath: entry.vaultPath, isDirectory: true).standardizedFileURL
        let canonical = try Self.canonicalVaultURLPreservingLeaf(fallbackURL)
        return VaultV2ResolvedLocation(
            url: canonical,
            securityScopedURL: nil,
            refreshedBookmarkData: nil,
            ownership: entry.ownership
        )
    }

    /// Resolves symlinks in ancestor path components while strictly rejecting a symlinked leaf vault directory.
    public static func canonicalVaultURLPreservingLeaf(_ url: URL) throws -> URL {
        let standardized = url.standardizedFileURL
        try VaultV2PathSafety.rejectSymlink(standardized)
        let parent = standardized.deletingLastPathComponent().resolvingSymlinksInPath()
        let canonical = parent.appendingPathComponent(standardized.lastPathComponent, isDirectory: true)
        try VaultV2PathSafety.rejectSymlink(canonical)
        return canonical
    }

    public static func makeSecurityScopedBookmark(for url: URL) -> Data? {
        try? url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    }
}
