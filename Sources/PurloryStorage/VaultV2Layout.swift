import Foundation
import PurloryFoundation

/// Folder layout constants and deterministic human-readable `.md` path planning for Vault v2.
/// Strictly domain-agnostic (zero Fiction or UI dependencies).
public enum VaultV2Layout {
    public static let sidecarDirectory = ".purlory"
    public static let manifestRelativePath = ".purlory/project.json"
    public static let previousManifestRelativePath = ".purlory/previous-project.json"
    public static let lockRelativePath = ".purlory/.vault.lock"
    public static let userDataDirectory = ".purlory/user-data"
    public static let assetsDirectory = ".purlory/assets"
    public static let trashDirectory = ".purlory/trash"
    public static let cacheDirectory = ".purlory/cache"
    public static let syncDirectory = ".purlory/sync"
    public static let externalConflictsRelativePath = ".purlory/sync/external-conflicts.json"
    public static let externalResolutionIntentsRelativePath = ".purlory/sync/external-resolution-intents.json"
    public static let purgeRecoveryDirectory = ".purlory/sync/purge-recovery"
    public static let knowledgeDatabaseRelativePath = ".purlory/knowledge.sqlite3"
    public static let knowledgeDatabaseCompanions = [
        ".purlory/knowledge.sqlite3-wal",
        ".purlory/knowledge.sqlite3-shm",
        ".purlory/knowledge.sqlite3-journal",
    ]

    public static let defaultNotesFolder = "Notes"
    public static let defaultReferencesFolder = "References"

    private static let navigationUserDataKey = "document-navigation.json"
    private static let reservedRootComponents: Set<String> = [".purlory", ".git"]

    /// Generic structural view of `document-navigation.json` so Vault v2 preserves user folder trees
    /// without depending on UI or domain types.
    private struct GenericNavigationEnvelope: Decodable {
        struct Folder: Decodable {
            let id: UUID
            let name: String
            let parentID: UUID?
        }
        let version: Int?
        let folders: [Folder]?
        let documentFolders: [WritingDocumentID: UUID]?
        let trashedFolders: Set<UUID>?
    }

    public static func userDataRelativePath(key: String, contentHash: String) throws -> String {
        try ProjectUserDataKey.validate(key)
        guard ProjectDigest.isValid(contentHash) else { throw ProjectStoreError.invalidManifest }
        let keyDigest = ProjectDigest.hash(Data(key.utf8))
        return "\(userDataDirectory)/\(keyDigest)/\(contentHash).data"
    }

    public static func assetRelativePath(contentHash: String) throws -> String {
        guard ProjectDigest.isValid(contentHash) else { throw ProjectStoreError.invalidManifest }
        return "\(assetsDirectory)/\(contentHash)"
    }

    public static func legacySourceRelativePath(contentHash: String) throws -> String {
        guard ProjectDigest.isValid(contentHash) else { throw ProjectStoreError.invalidManifest }
        return "\(sidecarDirectory)/legacy-source-\(contentHash).json"
    }

    public static func intelligenceCacheRelativePath(documentID: WritingDocumentID) -> String {
        "\(cacheDirectory)/\(documentID.rawValue.uuidString).knowledge.json"
    }

    /// Sanitizes an arbitrary slash-separated folder path into safe vault-relative folder segments.
    public static func sanitizeFolderPath(_ rawPath: String) -> String {
        let components = rawPath
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { VaultV2PathSafety.sanitizeFilename(String($0), fallback: "Folder") }
            .filter { !$0.isEmpty }
        guard !components.isEmpty else { return "" }
        var normalized = components
        if reservedRootComponents.contains(normalized[0].lowercased()) {
            normalized[0] = "Folder-\(normalized[0])"
        }
        return normalized.joined(separator: "/")
    }

    /// Extracts generic document -> folder paths from `userData["document-navigation.json"]` if present.
    public static func navigationFolderPaths(from userData: [String: Data]) -> [WritingDocumentID: String] {
        guard let data = userData[navigationUserDataKey],
              let envelope = try? JSONDecoder().decode(GenericNavigationEnvelope.self, from: data),
              let folders = envelope.folders,
              let documentFolders = envelope.documentFolders
        else {
            return [:]
        }

        let trashed = envelope.trashedFolders ?? []
        let folderByID = Dictionary(folders.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        var resolved: [WritingDocumentID: String] = [:]

        for (docID, folderID) in documentFolders {
            if trashed.contains(folderID) { continue }
            var chain: [String] = []
            var visited = Set<UUID>()
            var current: UUID? = folderID
            var cycleDetected = false
            while let id = current {
                guard visited.insert(id).inserted else {
                    cycleDetected = true
                    break
                }
                guard let folder = folderByID[id] else { break }
                if trashed.contains(folder.id) {
                    cycleDetected = true
                    break
                }
                chain.append(folder.name)
                current = folder.parentID
            }
            guard !cycleDetected, !chain.isEmpty else { continue }
            resolved[docID] = sanitizeFolderPath(chain.reversed().joined(separator: "/"))
        }

        return resolved
    }

    /// Plans deterministic, collision-free human-readable `.md` paths for every document in the project.
    public static func planDocumentPaths(
        for documents: [WritingDocument],
        trashedDocumentIDs: Set<WritingDocumentID>,
        explicitFolderPaths: [WritingDocumentID: String]? = nil,
        navigationFolderPaths: [WritingDocumentID: String] = [:],
        previousEntries: [WritingDocumentID: VaultV2DocumentEntry] = [:],
        reservedPathsLowercased: Set<String> = []
    ) throws -> [WritingDocumentID: (relativePath: String, folderPath: String)] {
        var claimedLowercased = reservedPathsLowercased
        var planned: [WritingDocumentID: (relativePath: String, folderPath: String)] = [:]

        for document in documents {
            if trashedDocumentIDs.contains(document.id) {
                let stem = VaultV2PathSafety.sanitizeFilename(document.title, fallback: "Untitled")
                let shortID = String(document.id.rawValue.uuidString.prefix(8)).lowercased()
                let trashPath = "\(trashDirectory)/\(stem)-\(shortID).md"
                try VaultV2PathSafety.validateRelative(trashPath)
                claimedLowercased.insert(trashPath.lowercased())
                planned[document.id] = (trashPath, "")
                continue
            }

            let folderPath: String
            if let explicit = explicitFolderPaths?[document.id] {
                folderPath = sanitizeFolderPath(explicit)
            } else if let navFolder = navigationFolderPaths[document.id] {
                folderPath = sanitizeFolderPath(navFolder)
            } else if let prev = previousEntries[document.id], !prev.relativePath.hasPrefix("\(trashDirectory)/") {
                folderPath = sanitizeFolderPath(prev.folderPath)
            } else {
                folderPath = defaultFolderPath(for: document.kind)
            }

            let stem = VaultV2PathSafety.sanitizeFilename(document.title, fallback: "Untitled")
            let relativePath = try allocateUniqueMarkdownPath(
                stem: stem,
                folderPath: folderPath,
                claimedLowercased: &claimedLowercased
            )
            planned[document.id] = (relativePath, folderPath)
        }

        return planned
    }

    public static func defaultFolderPath(for kind: WritingDocument.Kind) -> String {
        switch kind {
        case .manuscript: ""
        case .note: defaultNotesFolder
        case .reference: defaultReferencesFolder
        }
    }

    public static func inferDocumentKind(forRelativePath relativePath: String) -> WritingDocument.Kind {
        let lower = relativePath.lowercased()
        if lower.hasPrefix("notes/") {
            return .note
        }
        if lower.hasPrefix("references/") {
            return .reference
        }
        return .manuscript
    }

    public static func folderPath(forRelativePath relativePath: String) -> String {
        let parts = relativePath.split(separator: "/")
        guard parts.count > 1 else { return "" }
        return parts.dropLast().joined(separator: "/")
    }

    public static func titleFromRelativePath(_ relativePath: String) -> String {
        let leaf = relativePath.split(separator: "/").last.map(String.init) ?? relativePath
        if leaf.lowercased().hasSuffix(".md") {
            return String(leaf.dropLast(3))
        }
        return leaf
    }

    public static func isMarkdownDocumentPath(_ relativePath: String) -> Bool {
        guard !isIgnoredPath(relativePath) else { return false }
        return relativePath.lowercased().hasSuffix(".md")
    }

    /// Identifies internal sidecar paths, VCS folders, hidden dotfiles, and atomic-write temp files.
    public static func isIgnoredPath(_ relativePath: String) -> Bool {
        let parts = relativePath.split(separator: "/").map(String.init)
        guard !parts.isEmpty else { return true }
        for part in parts {
            let lower = part.lowercased()
            if reservedRootComponents.contains(lower) { return true }
            if part.hasPrefix(".") { return true }
            if lower.hasSuffix(".tmp") || lower.hasSuffix(".swp") || lower.hasSuffix("~") { return true }
            if lower.contains(".dat.nosync") || lower.contains(".sb-") { return true }
        }
        return false
    }

    private static func allocateUniqueMarkdownPath(
        stem: String,
        folderPath: String,
        claimedLowercased: inout Set<String>
    ) throws -> String {
        var suffix = 1
        while true {
            let fileName = suffix == 1 ? "\(stem).md" : "\(stem) (\(suffix)).md"
            try VaultV2PathSafety.validateFilenameComponent(fileName)
            let candidate = folderPath.isEmpty ? fileName : "\(folderPath)/\(fileName)"
            try VaultV2PathSafety.validateRelative(candidate)
            let key = candidate.lowercased()
            if claimedLowercased.insert(key).inserted {
                return candidate
            }
            suffix += 1
        }
    }
}
