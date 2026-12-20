import Darwin
import Foundation
import PurloryFoundation

/// Observable checkpoints during non-destructive v1 -> v2 migration.
public enum VaultV2MigrationStage: Equatable, Sendable {
    case afterMaterialize
    case beforeActivation
}

/// Durable activation marker recording a verified Vault v2 location.
public struct VaultV2ActivationRecord: Codable, Equatable, Sendable {
    public let projectID: WritingProjectID
    public let vaultPath: String
    public let manifestFingerprint: String
    public let activatedAt: Date

    public init(
        projectID: WritingProjectID,
        vaultPath: String,
        manifestFingerprint: String,
        activatedAt: Date = .now
    ) {
        self.projectID = projectID
        self.vaultPath = vaultPath
        self.manifestFingerprint = manifestFingerprint
        self.activatedAt = activatedAt
    }
}

/// Summary returned after a fully verified, non-destructive v1 -> v2 migration completes.
public struct VaultV2MigrationReport: Equatable, Sendable {
    public let projectID: WritingProjectID
    public let destinationURL: URL
    public let documentCount: Int
    public let assetCount: Int
    public let userDataCount: Int
    public let manifestFingerprint: String
    public let sourceInventoryFingerprint: String

    public init(
        projectID: WritingProjectID,
        destinationURL: URL,
        documentCount: Int,
        assetCount: Int,
        userDataCount: Int,
        manifestFingerprint: String,
        sourceInventoryFingerprint: String
    ) {
        self.projectID = projectID
        self.destinationURL = destinationURL
        self.documentCount = documentCount
        self.assetCount = assetCount
        self.userDataCount = userDataCount
        self.manifestFingerprint = manifestFingerprint
        self.sourceInventoryFingerprint = sourceInventoryFingerprint
    }
}

/// Non-destructive migrator from a v1 `ProjectStore` bundle to a Vault v2 plain-text `.md` folder.
///
/// Guarantees:
/// - Never mutates legacy `entries.json` or v1 project bundles in place.
/// - Materializes Vault v2 into an exclusively created staging directory (`mkdir` `0o700`).
/// - Verifies full byte-level integrity of every document, order, hierarchy, `trashedDocumentIDs`,
///   `userData`, `assets`, and `legacySource` BEFORE activation.
/// - On any failure, cleans up ONLY incomplete staging artifacts and preserves the previous valid v1
///   and activation state untouched.
public enum VaultV2Migrator {
    public static func migrate(
        projectID: WritingProjectID,
        from v1Store: ProjectStore,
        to destinationURL: URL,
        activationRegistryURL: URL? = nil,
        fileSystem: any ProjectFileSystem = LocalProjectFileSystem(),
        verificationHook: (@Sendable (VaultV2MigrationStage, URL) throws -> Void)? = nil
    ) async throws -> VaultV2MigrationReport {
        try Task.checkCancellation()

        // 1. Validate destination safety without following symlinks.
        let standardizedDest = destinationURL.standardizedFileURL
        try VaultV2PathSafety.rejectSymlink(standardizedDest)
        let destParent = standardizedDest.deletingLastPathComponent()
        try VaultV2PathSafety.rejectSymlink(destParent)
        try VaultV2PathSafety.validateFilenameComponent(standardizedDest.lastPathComponent)

        try fileSystem.createDirectory(at: destParent)
        let canonicalParent = destParent.standardizedFileURL.resolvingSymlinksInPath()
        let canonicalDest = canonicalParent.appendingPathComponent(
            standardizedDest.lastPathComponent,
            isDirectory: true
        )
        try VaultV2PathSafety.rejectSymlink(canonicalDest)
        guard !FileManager.default.fileExists(atPath: canonicalDest.path) else {
            throw ProjectStoreError.projectAlreadyExists
        }

        if let activationRegistryURL {
            try VaultV2PathSafety.rejectSymlink(activationRegistryURL)
            try VaultV2PathSafety.rejectSymlink(activationRegistryURL.deletingLastPathComponent())
        }

        // 2. Capture immutable pre-migration snapshot & byte inventory of the v1 source project.
        let sourceSnapshot = try await v1Store.verifiedMigrationSnapshot(id: projectID)
        let v1ProjectDir = v1Store.root.appendingPathComponent(projectID.rawValue.uuidString, isDirectory: true)
        let sourceBeforeInventory = try captureDirectoryInventory(at: v1ProjectDir)
        let sourceInventoryFingerprint = try inventoryFingerprint(sourceBeforeInventory)

        // 3. Create an exclusive staging directory alongside destination (never adopting an existing folder).
        let stagingName = ".purlory-vault-staging-\(UUID().uuidString)"
        let stagingURL = canonicalParent.appendingPathComponent(stagingName, isDirectory: true)
        guard mkdir(stagingURL.path, mode_t(0o700)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        var movedToDestination = false
        do {
            // 4. Materialize Vault v2 into the staging directory.
            let stagingStore = VaultV2Store(vaultRoot: stagingURL, fileSystem: fileSystem)
            _ = try await stagingStore.save(
                sourceSnapshot.project,
                importedAssets: sourceSnapshot.assets,
                legacySource: sourceSnapshot.legacySource
            )

            try verificationHook?(.afterMaterialize, stagingURL)
            try Task.checkCancellation()

            // 5. Independently verify the staged Vault v2 byte-for-byte before activation.
            let verifier = VaultV2Store(vaultRoot: stagingURL, fileSystem: LocalProjectFileSystem())
            let verifiedManifest: VaultV2Manifest
            let verifiedProject: WritingProject
            do {
                verifiedManifest = try await verifier.manifest()
                verifiedProject = try await verifier.loadStrict()
            } catch {
                throw ProjectStoreError.migrationVerificationFailed(error.localizedDescription)
            }

            try await verifyStagedEquivalence(
                expected: sourceSnapshot,
                actualProject: verifiedProject,
                actualManifest: verifiedManifest,
                verifier: verifier,
                stagingRoot: stagingURL
            )

            // Confirm the v1 source bundle was untouched and did not change concurrently.
            let sourceAfterInventory = try captureDirectoryInventory(at: v1ProjectDir)
            guard sourceAfterInventory == sourceBeforeInventory else {
                throw ProjectStoreError.migrationVerificationFailed("v1 source changed during migration")
            }

            try verificationHook?(.beforeActivation, stagingURL)
            try Task.checkCancellation()

            // 6. Atomically move verified staging directory into the final target location.
            guard !FileManager.default.fileExists(atPath: canonicalDest.path) else {
                throw ProjectStoreError.projectAlreadyExists
            }
            try FileManager.default.moveItem(at: stagingURL, to: canonicalDest)
            movedToDestination = true

            // 7. Optionally commit verified activation marker atomically.
            let manifestFingerprint = try verifiedManifest.canonicalFingerprint()
            if let activationRegistryURL {
                try VaultV2PathSafety.rejectSymlink(activationRegistryURL)
                try fileSystem.createDirectory(at: activationRegistryURL.deletingLastPathComponent())
                let record = VaultV2ActivationRecord(
                    projectID: projectID,
                    vaultPath: canonicalDest.path,
                    manifestFingerprint: manifestFingerprint
                )
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                let recordBytes = try encoder.encode(record)
                try fileSystem.writeAtomically(recordBytes, to: activationRegistryURL)
            }

            return VaultV2MigrationReport(
                projectID: projectID,
                destinationURL: canonicalDest,
                documentCount: verifiedProject.documents.count,
                assetCount: sourceSnapshot.assets.count,
                userDataCount: verifiedProject.userData.count,
                manifestFingerprint: manifestFingerprint,
                sourceInventoryFingerprint: sourceInventoryFingerprint
            )
        } catch {
            // Roll back ONLY incomplete staging or unactivated destination we exclusively created.
            if FileManager.default.fileExists(atPath: stagingURL.path) {
                try? FileManager.default.removeItem(at: stagingURL)
            }
            if movedToDestination, FileManager.default.fileExists(atPath: canonicalDest.path) {
                try? FileManager.default.removeItem(at: canonicalDest)
            }
            throw error
        }
    }

    // MARK: - Verification Helpers

    private static func verifyStagedEquivalence(
        expected: ProjectMigrationSnapshot,
        actualProject: WritingProject,
        actualManifest: VaultV2Manifest,
        verifier: VaultV2Store,
        stagingRoot: URL
    ) async throws {
        guard actualProject.id == expected.project.id,
              actualProject.title == expected.project.title,
              actualProject.mode == expected.project.mode,
              actualProject.trashedDocumentIDs == expected.project.trashedDocumentIDs,
              actualProject.documents.count == expected.project.documents.count,
              actualManifest.documents.count == expected.project.documents.count
        else {
            throw ProjectStoreError.migrationVerificationFailed("Project metadata or document count mismatch")
        }

        // Verify exact document order, identity, metadata, and UTF-8 bytes on disk.
        for (index, (expectedDoc, actualDoc)) in zip(expected.project.documents, actualProject.documents).enumerated() {
            let entry = actualManifest.documents[index]
            guard actualDoc.id == expectedDoc.id,
                  entry.id == expectedDoc.id,
                  actualDoc.title == expectedDoc.title,
                  actualDoc.kind == expectedDoc.kind,
                  Data(actualDoc.body.utf8) == Data(expectedDoc.body.utf8)
            else {
                throw ProjectStoreError.migrationVerificationFailed("Document mismatch for \(expectedDoc.id.rawValue)")
            }
            let diskURL = try VaultV2PathSafety.checked(entry.relativePath, under: stagingRoot)
            let diskBytes = try Data(contentsOf: diskURL)
            let expectedBytes = Data(expectedDoc.body.utf8)
            guard diskBytes == expectedBytes, ProjectDigest.hash(diskBytes) == entry.contentHash else {
                throw ProjectStoreError.migrationVerificationFailed("Disk hash mismatch at \(entry.relativePath)")
            }
        }

        // Verify durable userData byte-for-byte.
        guard actualProject.userData == expected.project.userData else {
            throw ProjectStoreError.migrationVerificationFailed("userData mismatch")
        }

        // Verify every asset byte-for-byte.
        guard actualManifest.assets.count == expected.assets.count else {
            throw ProjectStoreError.migrationVerificationFailed("Asset count mismatch")
        }
        for (reference, expectedBytes) in expected.assets {
            guard let actualBytes = try await verifier.assetData(reference: reference),
                  actualBytes == expectedBytes
            else {
                throw ProjectStoreError.migrationVerificationFailed("Asset mismatch for \(reference)")
            }
        }

        // Verify legacy source archive byte-for-byte.
        let actualLegacy = try await verifier.legacySource()
        guard actualLegacy == expected.legacySource else {
            throw ProjectStoreError.migrationVerificationFailed("Legacy source archive mismatch")
        }
    }

    private static func captureDirectoryInventory(at directory: URL) throws -> [String: String] {
        try VaultV2PathSafety.rejectSymlink(directory)
        var inventory: [String: String] = [:]
        var pending = [""]
        while let parent = pending.popLast() {
            try Task.checkCancellation()
            let folder = parent.isEmpty ? directory : try VaultV2PathSafety.checked(parent, under: directory)
            let children = try FileManager.default.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey]
            )
            for child in children {
                let relative = parent.isEmpty ? child.lastPathComponent : "\(parent)/\(child.lastPathComponent)"
                let checked = try VaultV2PathSafety.checked(relative, under: directory)
                let values = try checked.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
                if values.isDirectory == true {
                    inventory[relative] = "dir"
                    pending.append(relative)
                } else if values.isRegularFile == true {
                    inventory[relative] = ProjectDigest.hash(try Data(contentsOf: checked))
                } else {
                    throw ProjectStoreError.unsafePath(relative)
                }
            }
        }
        return inventory
    }

    private static func inventoryFingerprint(_ inventory: [String: String]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return ProjectDigest.hash(try encoder.encode(inventory))
    }
}

package struct ProjectMigrationSnapshot {
    let project: WritingProject
    let assets: [String: Data]
    let legacySource: Data?
}

package extension ProjectStore {
    /// Read-only atomic snapshot of a v1 project bundle for non-destructive migration.
    func verifiedMigrationSnapshot(id: WritingProjectID) throws -> ProjectMigrationSnapshot {
        try withStoreLock {
            let manifest = try readManifest(id: id)
            let project = try materialize(manifest)
            var assets: [String: Data] = [:]
            for asset in manifest.assets {
                try Task.checkCancellation()
                assets[asset.reference] = try verified(asset.file, in: id)
            }
            let legacy = try manifest.legacySource.map { try verified($0, in: id) }
            return ProjectMigrationSnapshot(project: project, assets: assets, legacySource: legacy)
        }
    }
}
