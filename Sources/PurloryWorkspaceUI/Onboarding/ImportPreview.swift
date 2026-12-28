import Foundation
import PurloryFoundation
import PurloryStorage

/// Immutable review ticket. Re-read the source under a fresh scope before committing a copy.
struct ImportPreview: Equatable {
    enum Kind: Equatable {
        case manuscript, project, vault, legacy
    }

    let url: URL
    let kind: Kind
    let title: String
    let excerpt: String
    let fingerprint: String
    let legacyFileName: String?
    var reviewedID: WritingProjectID?

    enum Failure: LocalizedError {
        case unsupported, unreadable, changed, tooLarge
        var errorDescription: String? {
            switch self {
            case .unsupported: "지원하는 원고 파일이나 보관함을 선택해 주세요."
            case .unreadable: "본문을 확인할 수 없습니다. UTF-8 텍스트 원고를 선택해 주세요."
            case .changed: "미리보기 이후 원본이 바뀌었습니다. 다시 선택해 주세요."
            case .tooLarge: "한 번에 처리할 수 있는 파일 크기를 초과했습니다."
            }
        }
    }

    static func inspect(_ url: URL, legacyFileName: String? = nil) async throws -> Self {
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            guard url.isFileURL else { throw Failure.unsupported }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            try ProjectPaths.rejectSymlink(url)
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
            if values.isRegularFile == true, legacyFileName == nil {
                let (body, digest) = try text(url)
                return Self(url: url, kind: .manuscript, title: url.deletingPathExtension().lastPathComponent,
                            excerpt: String(body.prefix(160)), fingerprint: digest, legacyFileName: nil)
            }
            guard values.isDirectory == true else { throw Failure.unsupported }
            let projectURL = try ProjectPaths.checked("project.json", under: url)
            let vaultURL = try ProjectPaths.checked(VaultV2Layout.manifestRelativePath, under: url)
            if legacyFileName == nil, FileManager.default.fileExists(atPath: projectURL.path) {
                let data = try read(projectURL)
                let manifest = try JSONDecoder().decode(ProjectManifest.self, from: data)
                guard ProjectManifest.supportsSchema(manifest.schemaVersion),
                      manifest.id.rawValue == UUID(uuidString: url.lastPathComponent)
                else { throw ProjectStoreError.invalidManifest }
                return Self(url: url, kind: .project, title: manifest.title,
                            excerpt: "Purlory · 문서 \(manifest.documents.count)개",
                            fingerprint: ProjectDigest.hash(data), legacyFileName: nil, reviewedID: manifest.id)
            }
            if legacyFileName == nil, FileManager.default.fileExists(atPath: vaultURL.path) {
                let data = try read(vaultURL)
                let vault = VaultV2Store(vaultRoot: url)
                let project = try await vault.loadStrict()
                guard try read(vaultURL) == data else { throw Failure.changed }
                return Self(url: url, kind: .vault, title: project.title,
                            excerpt: "Vault v2 · 문서 \(project.documents.count)개",
                            fingerprint: ProjectDigest.hash(data), legacyFileName: nil, reviewedID: project.id)
            }
            let selected = try legacyFileName.map { try ProjectPaths.checked($0, under: url) }
            guard let source = try selected ?? LegacyProjectMigrator.source(in: url)
            else { throw LegacyStartupError.noLegacyLibrary }
            return Self(url: url, kind: .legacy, title: source.lastPathComponent,
                        excerpt: "이전 원고 · 원본 보존", fingerprint: try ProjectDigest.hash(read(source)),
                        legacyFileName: source.lastPathComponent)
        }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }

    func validate() async throws {
        let current = try await Self.inspect(url, legacyFileName: legacyFileName)
        try Task.checkCancellation()
        guard self == current else { throw Failure.changed }
    }

    private static func read(_ url: URL) throws -> Data {
        try ProjectPaths.rejectSymlink(url)
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else { throw Failure.unreadable }
        let limit = 64 * 1024 * 1024
        guard let count = values.fileSize, count <= limit else { throw Failure.tooLarge }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var buffer = Data()
        while let bytes = try handle.read(upToCount: 256 * 1024), !bytes.isEmpty {
            try Task.checkCancellation()
            guard buffer.count + bytes.count <= limit else { throw Failure.tooLarge }
            buffer.append(bytes)
        }
        guard buffer.count == count else { throw Failure.changed }
        return buffer
    }

    private static func text(_ url: URL) throws -> (String, String) {
        guard ["txt", "md", "markdown"].contains(url.pathExtension.lowercased()) else { throw Failure.unsupported }
        let bytes = try read(url)
        guard !bytes.contains(0), let body = String(data: bytes, encoding: .utf8),
              !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.unreadable }
        return (body, ProjectDigest.hash(bytes))
    }

    /// Keep preparation outside the active store. Its verified folder importer publishes the
    /// finished project, attachments, legacy source and writer data under an exclusive directory.
    func stageCopy(into store: ProjectStore, mode: WritingMode) async throws -> WritingProjectID {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        try Task.checkCancellation()
        var project: WritingProject
        var assets: [String: Data] = [:]
        var legacy: Data?
        switch kind {
        case .manuscript:
            let (body, digest) = try Self.text(url)
            guard fingerprint == digest else { throw Failure.changed }
            project = WritingProject(id: WritingProjectID(), title: title, mode: mode, documents: [
                WritingDocument(id: WritingDocumentID(), title: title, body: body, kind: .manuscript)
            ])
        case .vault:
            let vault = VaultV2Store(vaultRoot: url)
            project = try await vault.loadStrict()
            project.id = WritingProjectID()
            let manifest = try await vault.manifest()
            for asset in manifest.assets {
                try Task.checkCancellation()
                guard let data = try await vault.assetData(reference: asset.reference),
                      ProjectDigest.hash(data) == asset.file.contentHash,
                      assets.updateValue(data, forKey: asset.reference) == nil else {
                    throw ProjectStoreError.damagedFile(asset.reference)
                }
            }
            legacy = try await vault.legacySource()
        case .legacy, .project: throw Failure.unsupported
        }
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: base) }
        let staging = ProjectStore(root: base)
        try await staging.stageReviewedCopy(project, assets: assets, legacy: legacy)
        let verified = try await staging.load(id: project.id)
        guard verified == project else { throw ProjectStoreError.invalidManifest }
        let catalog = try await staging.assetCatalog(id: project.id)
        for document in verified.documents where !verified.trashedDocumentIDs.contains(document.id) {
            try ManuscriptExportSnapshot.validateMedia(in: document.body, assets: catalog)
        }
        try await validate()
        return try await store.prepareProjectImport(from: base.appendingPathComponent(project.id.rawValue.uuidString))
    }
}

private extension ProjectStore {
    func stageReviewedCopy(_ project: WritingProject, assets: [String: Data], legacy: Data?) throws {
        try withStoreLock {
            try saveUnlocked(project, importedAssets: assets, source: legacy)
        }
    }
}
