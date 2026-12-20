import Foundation
@testable import PurloryCore
@testable import PurloryFoundation
@testable import PurloryStorage
@testable import PurloryWorkspaceUI
import XCTest

@MainActor
final class ReviewPR4AuthTests: XCTestCase {
    private var tempDirs: [URL] = []

    override func tearDown() async throws {
        for dir in tempDirs {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirs.removeAll()
        try await super.tearDown()
    }

    private struct Fixture {
        let location: PurloryStorageLocation
        let store: ProjectStore
        let vault: VaultV2Store
        let session: ProjectSession
        let project: WritingProject
        let defaults: UserDefaults
        let suite: String
    }

    private func makeFixture(fileSystem: (any ProjectFileSystem)? = nil) async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("purlory-pr4-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        tempDirs.append(root)
        let loc = PurloryStorageLocation(rootDirectory: root)
        let store = ProjectStore(root: loc.projectsDirectory)
        let suite = "purlory-pr4-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let session = ProjectSession(store: store, defaults: defaults, autosaveDelay: .seconds(3600))
        let doc = WritingDocument(id: WritingDocumentID(), title: "S0", body: "v0", kind: .manuscript)
        let project = WritingProject(id: WritingProjectID(), title: "Auth", mode: .fiction, documents: [doc])
        try await session.saveAndActivate(project)
        let vault = VaultV2Store(
            vaultRoot: loc.vaultsDirectory.appendingPathComponent("Vault", isDirectory: true),
            fileSystem: fileSystem ?? LocalProjectFileSystem()
        )
        let manifest = try await vault.save(project)
        let persistence = VaultV2ProjectPersistence(store: vault)
        await persistence.seedBaseline(project: project, manifest: manifest)
        try await session.adoptPersistence(persistence, project: project, catalog: vault.assetCatalog())
        return Fixture(
            location: loc,
            store: store,
            vault: vault,
            session: session,
            project: project,
            defaults: defaults,
            suite: suite
        )
    }

    private func connectOAuth(
        session: ProjectSession,
        controller: ProjectRemoteBackupController,
        credStore: any ProjectGitCredentialStore
    ) async throws {
        let repo = GitHubRepositorySummary(
            id: 12,
            name: "b",
            fullName: "author/b",
            cloneURL: "https://github.com/author/b.git",
            defaultBranch: "main",
            isPrivate: true,
            canPush: true
        )
        _ = try await controller.connectWithGitHubOAuth(
            repository: repo,
            accessToken: "new",
            username: "author",
            autoBackupPolicy: .onClose,
            session: session,
            verifyConnection: false,
            credentialStore: credStore,
            transport: PR4FakeHTTP()
        )
    }

    func testP1_13_WriteLateThrowRestoresPreviousCredential() async throws {
        let f = try await makeFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suite) }
        let creds = PR4FaultCreds("old")
        let controller = ProjectRemoteBackupController()
        await creds.arm(failAfterSave: true)

        do {
            try await connectOAuth(session: f.session, controller: controller, credStore: creds)
            XCTFail("Expected write failure")
        } catch {}

        let token = await creds.saved
        XCTAssertEqual(token, "old")
        XCTAssertNil(controller.config)
        XCTAssertNil(f.session.activeProject?.userData[ProjectGitRemoteConfig.userDataKey])
    }

    func testP1_13_ReadDeniedAbortsWithoutWritingOrDeletingExistingCredential() async throws {
        let f = try await makeFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suite) }
        let creds = PR4FaultCreds("old")
        let controller = ProjectRemoteBackupController()
        await creds.arm(failRead: true)

        do {
            try await connectOAuth(session: f.session, controller: controller, credStore: creds)
            XCTFail("Expected read failure")
        } catch {}

        let token = await creds.saved
        let writes = await creds.writeCount
        XCTAssertEqual(token, "old")
        XCTAssertEqual(writes, 0)
        XCTAssertNil(controller.config)
    }

    func testP1_13_OlderRequestRollbackNeverClobbersSupersedingToken() async throws {
        let f = try await makeFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suite) }
        let creds = PR4FaultCreds("old")
        let controller = ProjectRemoteBackupController()
        let projectID = f.project.id
        let session = f.session
        await creds.arm(onAfterSave: {
            try await session.activateProject(id: projectID)
            try await creds.saveCredentials(
                ProjectGitRemoteCredentials(username: "author", token: "superseding"),
                for: projectID
            )
        })

        do {
            try await connectOAuth(session: f.session, controller: controller, credStore: creds)
            XCTFail("Expected staleRuntime")
        } catch {}

        let token = await creds.saved
        XCTAssertEqual(token, "superseding")
    }

    func testP1_14_ProjectWriteFailureRevertsUserDataSoLaterFlushNeverResurrectsConfig() async throws {
        let fs = PR4FaultFS()
        let f = try await makeFixture(fileSystem: fs)
        defer { f.defaults.removePersistentDomain(forName: f.suite) }
        let creds = PR4FaultCreds("old")
        let controller = ProjectRemoteBackupController()

        fs.beforeWrite = { url in
            if url.lastPathComponent == "project.json" {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        do {
            try await connectOAuth(session: f.session, controller: controller, credStore: creds)
            XCTFail("Expected project.json write failure")
        } catch {}
        fs.beforeWrite = nil

        let token = await creds.saved
        XCTAssertEqual(token, "old")
        XCTAssertNil(controller.config)
        XCTAssertNil(f.session.activeProject?.userData[ProjectGitRemoteConfig.userDataKey])

        let docID = f.project.documents[0].id
        try f.session.applyDocumentEdits([
            ProjectDocumentEdit(
                key: ProjectDocumentKey(projectID: f.project.id, documentID: docID),
                expectedBody: "v0",
                body: "later"
            )
        ])
        try await f.session.flush()
        let reloaded = try await f.vault.load()
        XCTAssertNil(reloaded.userData[ProjectGitRemoteConfig.userDataKey])
    }

    func testP2_15_SwitchingToProjectBWithoutReconcileClearsTokenBadgeOnPolicyUpdate() async throws {
        let f = try await makeFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suite) }
        let creds = PR4FaultCreds()
        let controller = ProjectRemoteBackupController()
        try await connectOAuth(session: f.session, controller: controller, credStore: creds)
        XCTAssertTrue(controller.hasStoredToken)

        let projectB = WritingProject(
            id: WritingProjectID(),
            title: "B",
            mode: .general,
            documents: [WritingDocument(id: WritingDocumentID(), title: "B1", body: "b", kind: .note)]
        )
        try await f.session.saveAndActivate(projectB)
        let second = ProjectGitRemoteConfig(
            remoteURL: "https://github.com/other/b.git",
            branch: "main",
            username: "other",
            autoBackupPolicy: .manual
        )
        try f.session.updateProjectUserData(
            [ProjectGitRemoteConfig.userDataKey: try JSONEncoder().encode(second)],
            projectID: projectB.id
        )
        try await f.session.saveNow()

        let emptyCreds = PR4FaultCreds(nil)
        await controller.updateAutoBackupPolicy(.onClose, session: f.session, credentialStore: emptyCreds)

        let savedB = try XCTUnwrap(ManuscriptVersionActions
            .loadRemoteConfig(in: f.session.activeProject?.userData ?? [:]))
        XCTAssertEqual(savedB.remoteURL, second.remoteURL)
        XCTAssertEqual(savedB.autoBackupPolicy, .onClose)
        XCTAssertFalse(controller.hasStoredToken)
    }
}

private actor PR4FaultCreds: ProjectGitCredentialStore {
    var saved: String?
    var writeCount = 0
    private var failRead = false
    private var failAfterSave = false
    private var onAfterSave: (@Sendable () async throws -> Void)?

    init(_ initial: String? = "old") {
        saved = initial
    }

    func arm(
        failRead: Bool = false,
        failAfterSave: Bool = false,
        onAfterSave: (@Sendable () async throws -> Void)? = nil
    ) {
        self.failRead = failRead
        self.failAfterSave = failAfterSave
        self.onAfterSave = onAfterSave
    }

    func loadCredentials(for projectID: WritingProjectID) async throws -> ProjectGitRemoteCredentials? {
        if failRead { throw CocoaError(.fileReadNoPermission) }
        return saved.map { ProjectGitRemoteCredentials(username: "author", token: $0) }
    }

    func saveCredentials(_ credentials: ProjectGitRemoteCredentials, for projectID: WritingProjectID) async throws {
        writeCount += 1
        saved = credentials.token
        if let hook = onAfterSave {
            onAfterSave = nil
            try await hook()
        }
        if failAfterSave {
            failAfterSave = false
            throw CocoaError(.fileWriteUnknown)
        }
    }

    func deleteCredentials(for projectID: WritingProjectID) async throws {
        saved = nil
    }
}

private final class PR4FaultFS: ProjectFileSystem, @unchecked Sendable {
    private let local = LocalProjectFileSystem()
    private let lock = NSLock()
    private var _beforeWrite: ((URL) throws -> Void)?
    var beforeWrite: ((URL) throws -> Void)? {
        get { lock.withLock { _beforeWrite } }
        set { lock.withLock { _beforeWrite = newValue } }
    }

    func createDirectory(at url: URL) throws {
        try local.createDirectory(at: url)
    }

    func read(_ url: URL) throws -> Data {
        try local.read(url)
    }

    func fileExists(at url: URL) -> Bool {
        local.fileExists(at: url)
    }

    func version(of url: URL) throws -> ProjectFileVersion? {
        try local.version(of: url)
    }

    func writeAtomically(_ data: Data, to url: URL) throws {
        if let hook = beforeWrite { try hook(url) }
        try local.writeAtomically(data, to: url)
    }
}

private actor PR4FakeHTTP: ProjectGitHTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        (Data(), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}
