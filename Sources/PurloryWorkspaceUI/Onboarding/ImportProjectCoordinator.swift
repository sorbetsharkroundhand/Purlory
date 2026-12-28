import Foundation
import PurloryFoundation
import PurloryStorage

/// Prepare copies before handing the verified project to the sole mutable session.
///
/// SwiftUI must not duplicate migration logic. The source file is read-only; ProjectStore
/// creates and verifies a separate WritingProject and activates it only after preservation
/// checks succeed.
@MainActor
public final class ImportProjectCoordinator {
    private let store: ProjectStore
    private let session: ProjectSession
    private let cancellationCheckpoint: () async throws -> Void

    public init(
        store: ProjectStore,
        session: ProjectSession,
        cancellationCheckpoint: @escaping () async throws -> Void = {
            try Task.checkCancellation()
        }
    ) {
        self.store = store
        self.session = session
        self.cancellationCheckpoint = cancellationCheckpoint
    }

    @discardableResult
    public func importProject(from sourceDirectory: URL) async throws -> WritingProjectID {
        try await importReviewedProject(ImportPreview.inspect(sourceDirectory))
    }

    private func importReviewedProject(_ ticket: ImportPreview) async throws -> WritingProjectID {
        guard ticket.kind == .project,
              let reviewedID = ticket.reviewedID else { throw ProjectStoreError.invalidManifest }
        var imported: WritingProjectID?
        try await session.activateProject(preparing: {
            try await ticket.validate()
            guard try self.session.vaultRegistry.registeredVault(for: reviewedID) == nil else {
                throw ProjectStoreError.projectAlreadyExists
            }
            let id = try await self.store.prepareProjectImport(from: ticket.url)
            try await self.cancellationCheckpoint()
            try await ticket.validate()
            guard id == reviewedID, try self.session.vaultRegistry.registeredVault(for: id) == nil else {
                throw ImportPreview.Failure.changed
            }
            imported = id
            return id
        })
        guard let imported else { throw ProjectStoreError.invalidManifest }
        return imported
    }

    @discardableResult
    public func importFolder(from directory: URL, legacyMode: WritingMode,
                             legacyFileName: String? = nil) async throws -> WritingProjectID {
        let ticket = try await ImportPreview.inspect(directory, legacyFileName: legacyFileName)
        return try await commit(ticket, mode: legacyMode)
    }

    @discardableResult
    func commit(_ ticket: ImportPreview, mode: WritingMode, direct: VaultWorkspaceRuntime? = nil) async throws
        -> WritingProjectID {
        try await ticket.validate()
        let directory = ticket.url
        let scoped = directory.startAccessingSecurityScopedResource()
        defer { if scoped { directory.stopAccessingSecurityScopedResource() } }
        if let direct {
            guard ticket.kind == .vault else { throw ImportPreview.Failure.unsupported }
            try await direct.openVaultV2(at: directory, session: session, keepSecurityScope: true, review: ticket)
            guard let id = session.activeProject?.id else { throw ProjectStoreError.invalidManifest }
            return id
        }
        switch ticket.kind {
        case .project: return try await importReviewedProject(ticket)
        case .legacy:
            guard let name = ticket.legacyFileName else { throw LegacyStartupError.noLegacyLibrary }
            let source = try ProjectPaths.checked(name, under: directory)
            return try await importLegacy(from: source, mode: mode, title: "Imported Project", ticket: ticket).projectID
        case .manuscript, .vault:
            var copied: WritingProjectID?
            try await session.activateProject(preparing: {
                try await self.cancellationCheckpoint()
                let id = try await ticket.stageCopy(into: self.store, mode: mode)
                copied = id
                return id
            })
            guard let copied else { throw ProjectStoreError.invalidManifest }
            return copied
        }
    }

    @discardableResult
    public func importLegacy(
        from sourceURL: URL,
        mode: WritingMode,
        title: String
    ) async throws -> LegacyMigrationResult {
        try await importLegacy(from: sourceURL, mode: mode, title: title, ticket: nil)
    }

    private func importLegacy(from sourceURL: URL, mode: WritingMode, title: String,
                              ticket: ImportPreview?) async throws -> LegacyMigrationResult {
        var prepared: LegacyMigrationResult?
        try await session.activateProject(preparing: {
            try await ticket?.validate()
            let result = try await self.store.prepareLegacyMigration(from: sourceURL, mode: mode, title: title)
            try await self.cancellationCheckpoint()
            try await ticket?.validate()
            guard try self.session.vaultRegistry.registeredVault(for: result.projectID) == nil else {
                throw ProjectStoreError.projectAlreadyExists
            }
            prepared = result
            return result.projectID
        })
        guard let result = prepared else { throw ProjectStoreError.invalidLegacy }
        if !result.reusedExistingProject, let selection = result.selectedDocumentID {
            session.selectDocument(selection)
        }
        return result
    }
}
