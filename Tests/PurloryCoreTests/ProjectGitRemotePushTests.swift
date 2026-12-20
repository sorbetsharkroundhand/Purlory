import AppKit
import Foundation
@testable import PurloryCore
@testable import PurloryFoundation
@testable import PurloryStorage
@testable import PurloryWorkspaceUI
import XCTest

final class ProjectGitRemotePushTests: XCTestCase {
    private actor InMemoryGitCredentialStore: ProjectGitCredentialStore {
        private var storage: [WritingProjectID: ProjectGitRemoteCredentials] = [:]

        func loadCredentials(for projectID: WritingProjectID) throws -> ProjectGitRemoteCredentials? {
            storage[projectID]
        }

        func saveCredentials(_ credentials: ProjectGitRemoteCredentials, for projectID: WritingProjectID) throws {
            storage[projectID] = credentials
        }

        func deleteCredentials(for projectID: WritingProjectID) throws {
            storage.removeValue(forKey: projectID)
        }
    }

    private final class MockGitHTTPTransport: ProjectGitHTTPTransport, @unchecked Sendable {
        struct RecordedRequest {
            let method: String
            let url: URL
            let headers: [String: String]
            let body: Data?
        }

        private let lock = NSLock()
        private var handler: @Sendable (URLRequest) throws -> (Data, HTTPURLResponse)
        private(set) var requests: [RecordedRequest] = []

        init(handler: @escaping @Sendable (URLRequest) throws -> (Data, HTTPURLResponse)) {
            self.handler = handler
        }

        func setHandler(_ handler: @escaping @Sendable (URLRequest) throws -> (Data, HTTPURLResponse)) {
            lock.lock()
            self.handler = handler
            lock.unlock()
        }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let currentHandler = lock.withLock { () -> (@Sendable (URLRequest) throws -> (Data, HTTPURLResponse)) in
                let recorded = RecordedRequest(
                    method: request.httpMethod ?? "GET",
                    url: request.url!,
                    headers: request.allHTTPHeaderFields ?? [:],
                    body: request.httpBody
                )
                requests.append(recorded)
                return handler
            }
            return try currentHandler(request)
        }
    }

    func testRemoteConfigValidationRejectsInsecureURLsEmbeddedCredentialsAndUnsafeBranches() {
        XCTAssertThrowsError(try ProjectGitRemoteConfig(remoteURL: "http://github.com/a/b.git", branch: "main")
            .validated())
        XCTAssertThrowsError(try ProjectGitRemoteConfig(remoteURL: "file:///tmp/repo.git", branch: "main").validated())
        XCTAssertThrowsError(try ProjectGitRemoteConfig(
            remoteURL: "https://user:secret@github.com/a/b.git",
            branch: "main"
        ).validated())
        XCTAssertThrowsError(try ProjectGitRemoteConfig(remoteURL: "https://github.com/a/b.git", branch: "../escape")
            .validated())
        XCTAssertThrowsError(try ProjectGitRemoteConfig(remoteURL: "https://github.com/a/b.git", branch: "main.lock")
            .validated())
        XCTAssertThrowsError(try ProjectGitRemoteConfig(remoteURL: "https://github.com/a/b.git", branch: "a..b")
            .validated())

        XCTAssertNoThrow(try ProjectGitRemoteConfig(
            remoteURL: "https://github.com/sorbetsharkroundhand/purlory-git-remote.git",
            branch: "main"
        ).validated())

        let parsed = ProjectGitRemoteConfig(
            remoteURL: "https://github.com/sorbetsharkroundhand/purlory-git-remote.git",
            branch: "main"
        )
        XCTAssertEqual(parsed.displayRepositoryName, "sorbetsharkroundhand/purlory-git-remote")
        XCTAssertEqual(parsed.webURL?.absoluteString, "https://github.com/sorbetsharkroundhand/purlory-git-remote")

        // Backwards compatibility: older JSON without autoBackupPolicy decodes cleanly to .manual.
        let legacyJSON = #"{"remoteURL":"https://github.com/a/b.git","branch":"main","username":"x-access-token"}"#
        let decoded = try? JSONDecoder().decode(ProjectGitRemoteConfig.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded?.autoBackupPolicy, .manual)
    }

    func testConflictPoliciesSupportSafeBackupBranchAndExplicitOverwrite() async throws {
        let root = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)
        let doc = WritingDocument(id: WritingDocumentID(), title: "서막", body: "새로운 시작\n", kind: .manuscript)
        let project = WritingProject(id: WritingProjectID(), title: "충돌 해소 테스트", mode: .fiction, documents: [doc])
        try await store.save(project)

        let foreignSHA = String(repeating: "b", count: 40)
        final class ConflictRemoteState: @unchecked Sendable {
            let lock = NSLock()
            var refs: [String: String] = ["refs/heads/main": String(repeating: "b", count: 40)]
            var lastCommand = ""
        }
        let state = ConflictRemoteState()

        let transport = MockGitHTTPTransport { request in
            let url = request.url!
            if request.httpMethod == "GET" {
                let currentRefs = state.lock.withLock { state.refs }
                var payload = Data()
                payload.append(Self.pktLine("# service=git-receive-pack\n"))
                payload.append(Data("0000".utf8))
                var first = true
                for (ref, sha) in currentRefs.sorted(by: { $0.key < $1.key }) {
                    if first {
                        payload.append(Self.pktLine("\(sha) \(ref)\0report-status side-band-64k\n"))
                        first = false
                    } else {
                        payload.append(Self.pktLine("\(sha) \(ref)\n"))
                    }
                }
                payload.append(Data("0000".utf8))
                return (payload, HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                                 headerFields: [
                                                     "Content-Type": "application/x-git-receive-pack-advertisement"
                                                 ])!)
            } else {
                let body = request.httpBody ?? Data()
                let lenHex = String(data: body[0 ..< 4], encoding: .ascii)!
                let pktLen = Int(lenHex, radix: 16)!
                let cmd = String(bytes: body[4 ..< pktLen], encoding: .utf8)!
                let parts = cmd.split(separator: " ")
                let newSHA = String(parts[1])
                let targetRef = String(parts[2].split(separator: "\0")[0])
                state.lock.withLock {
                    state.refs[targetRef] = newSHA
                    state.lastCommand = cmd
                }
                var inner = Data()
                inner.append(Self.pktLine("unpack ok\n"))
                inner.append(Self.pktLine("ok \(targetRef)\n"))
                inner.append(Data("0000".utf8))
                var band = Data([1])
                band.append(inner)
                var outer = Data()
                outer.append(Self.pktLine(band))
                outer.append(Data("0000".utf8))
                return (outer, HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                               headerFields: [
                                                   "Content-Type": "application/x-git-receive-pack-result"
                                               ])!)
            }
        }

        let config = ProjectGitRemoteConfig(
            remoteURL: "https://github.com/sorbetsharkroundhand/purlory-git-remote.git",
            branch: "main"
        )
        let credentials = ProjectGitRemoteCredentials(token: "ghp_test_conflict_token")

        let probe = try await store.testGitRemoteConnection(
            config: config,
            credentials: credentials,
            transport: transport
        )
        XCTAssertEqual(probe.existingBranchSHA, foreignSHA)

        // 1. Safe backup branch leaves main intact and pushes to refs/heads/purlory-backup
        let backupResult = try await store.pushProjectManuscriptsToGitRemote(
            projectID: project.id,
            config: config,
            credentials: credentials,
            conflictPolicy: .createBackupBranch("purlory-backup"),
            transport: transport
        )
        guard case .pushed(let backupSHA, let backupCount, let pushedBranch) = backupResult else {
            return XCTFail("Expected backup branch push, got \(backupResult)")
        }
        XCTAssertEqual(backupCount, 1)
        XCTAssertEqual(pushedBranch, "purlory-backup")
        XCTAssertEqual(state.lock.withLock { state.refs["refs/heads/main"] }, foreignSHA)
        XCTAssertEqual(state.lock.withLock { state.refs["refs/heads/purlory-backup"] }, backupSHA)

        // 2. Explicit overwrite replaces main cleanly with oldSHA == foreignSHA
        let overwriteResult = try await store.pushProjectManuscriptsToGitRemote(
            projectID: project.id,
            config: config,
            credentials: credentials,
            conflictPolicy: .overwriteRemote,
            transport: transport
        )
        guard case .pushed(let overwriteSHA, _, let overwriteBranch) = overwriteResult else {
            return XCTFail("Expected overwrite push, got \(overwriteResult)")
        }
        XCTAssertEqual(overwriteBranch, "main")
        XCTAssertTrue(state.lock.withLock { state.lastCommand }
            .contains("\(foreignSHA) \(overwriteSHA) refs/heads/main"))
    }

    func testSnapshotCommitExcludesNotesAndTrashResolvesTitleCollisionsAndPassesRealGitFsck() async throws {
        let root = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)

        let doc1 = WritingDocument(
            id: WritingDocumentID(),
            title: "1장: 여명/시작",
            body: "첫 번째 원고 본문입니다.\n",
            kind: .manuscript
        )
        let doc2 = WritingDocument(
            id: WritingDocumentID(),
            title: "1장: 여명/시작",
            body: "동일 제목 두 번째 원고입니다.\n",
            kind: .manuscript
        )
        let doc3 = WritingDocument(id: WritingDocumentID(), title: "에필로그", body: "결말 원고입니다.\n", kind: .manuscript)
        let trashed = WritingDocument(id: WritingDocumentID(), title: "삭제된 원고", body: "휴지통 원고\n", kind: .manuscript)
        let note = WritingDocument(id: WritingDocumentID(), title: "작가 메모", body: "비공개 메모\n", kind: .note)
        var project = WritingProject(
            id: WritingProjectID(),
            title: "장편 소설",
            mode: .fiction,
            documents: [doc1, doc2, doc3, trashed, note]
        )
        project.trashedDocumentIDs = [trashed.id]
        try await store.save(project)

        let snapshot = try await store.createProjectManuscriptGitSnapshot(
            projectID: project.id,
            branch: "main",
            message: "초고 스냅샷"
        )

        XCTAssertEqual(snapshot.files.count, 3)
        XCTAssertTrue(snapshot.files.keys.allSatisfy { $0.hasPrefix("Manuscripts/") && $0.hasSuffix(".md") })
        XCTAssertFalse(snapshot.files.values.contains("휴지통 원고\n"))
        XCTAssertFalse(snapshot.files.values.contains("비공개 메모\n"))

        let projectRoot = root.appendingPathComponent(project.id.rawValue.uuidString, isDirectory: true)
        _ = try Self.runGit(["--git-dir", projectRoot.appendingPathComponent(".git").path, "fsck", "--full"])

        let treeOutput = try Self.runGitOutput([
            "--git-dir", projectRoot.appendingPathComponent(".git").path,
            "ls-tree", "-r", "--name-only", snapshot.commit.sha
        ])
        let treePaths = treeOutput.split(separator: "\n").map(String.init)
        XCTAssertEqual(treePaths.count, 3)
    }

    func testSmartHTTPPushToEmptyRemoteThenIncrementalUpdateThenAlreadyUpToDate() async throws {
        let root = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)

        let doc = WritingDocument(id: WritingDocumentID(), title: "1장", body: "비 오는 밤, 기차가 멈췄다.\n", kind: .manuscript)
        var project = WritingProject(id: WritingProjectID(), title: "스마트 HTTP 테스트", mode: .fiction, documents: [doc])
        try await store.save(project)

        final class MockRemoteState: @unchecked Sendable {
            let lock = NSLock()
            var mainSHA: String?
            var receivedCommands: [String] = []
            var receivedPacks: [Data] = []
        }
        let remoteState = MockRemoteState()

        let bareRepo = root.appendingPathComponent("bare-remote.git", isDirectory: true)
        try FileManager.default.createDirectory(at: bareRepo, withIntermediateDirectories: true)
        _ = try Self.runGit(["init", "--bare", bareRepo.path])

        let transport = MockGitHTTPTransport { request in
            let url = request.url!
            if request.httpMethod == "GET" {
                let currentSHA = remoteState.lock.withLock { remoteState.mainSHA }
                var payload = Data()
                payload.append(Self.pktLine("# service=git-receive-pack\n"))
                payload.append(Data("0000".utf8))
                if let sha = currentSHA {
                    payload.append(Self.pktLine("\(sha) refs/heads/main\0report-status side-band-64k\n"))
                } else {
                    payload
                        .append(Self
                            .pktLine(
                                "0000000000000000000000000000000000000000 capabilities^{}\0report-status side-band-64k\n"
                            ))
                }
                payload.append(Data("0000".utf8))
                return (payload, HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                                 headerFields: [
                                                     "Content-Type": "application/x-git-receive-pack-advertisement"
                                                 ])!)
            } else {
                let body = request.httpBody ?? Data()
                let lenHex = String(data: body[0 ..< 4], encoding: .ascii)!
                let pktLen = Int(lenHex, radix: 16)!
                let cmd = String(bytes: body[4 ..< pktLen], encoding: .utf8)!
                let packStart = pktLen + 4
                let packData = Data(body[packStart...])
                _ = try Self.runGit(["--git-dir", bareRepo.path, "unpack-objects"], stdin: packData)
                let newSHA = String(cmd.split(separator: " ")[1])
                remoteState.lock.withLock {
                    remoteState.mainSHA = newSHA
                    remoteState.receivedCommands.append(cmd)
                    remoteState.receivedPacks.append(packData)
                }
                var inner = Data()
                inner.append(Self.pktLine("unpack ok\n"))
                inner.append(Self.pktLine("ok refs/heads/main\n"))
                inner.append(Data("0000".utf8))
                var band = Data([1])
                band.append(inner)
                var outer = Data()
                outer.append(Self.pktLine(band))
                outer.append(Data("0000".utf8))
                return (outer, HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                               headerFields: [
                                                   "Content-Type": "application/x-git-receive-pack-result"
                                               ])!)
            }
        }

        let config = ProjectGitRemoteConfig(
            remoteURL: "https://github.com/sorbetsharkroundhand/purlory-git-remote.git",
            branch: "main"
        )
        let credentials = ProjectGitRemoteCredentials(token: "ghp_mock_push_token")

        // 1. Initial push to empty remote
        let firstResult = try await store.pushProjectManuscriptsToGitRemote(
            projectID: project.id,
            config: config,
            credentials: credentials,
            message: "초기 업로드",
            transport: transport
        )
        guard case .pushed(let firstSHA, let count, let branch) = firstResult else {
            return XCTFail("Expected pushed, got \(firstResult)")
        }
        XCTAssertEqual(count, 1)
        XCTAssertEqual(branch, "main")
        _ = try Self.runGit(["--git-dir", bareRepo.path, "fsck", "--full"])

        // 2. Second push with identical content -> alreadyUpToDate
        let secondResult = try await store.pushProjectManuscriptsToGitRemote(
            projectID: project.id,
            config: config,
            credentials: credentials,
            message: "중복 확인",
            transport: transport
        )
        XCTAssertEqual(secondResult, .alreadyUpToDate(commitSHA: firstSHA, branch: "main"))

        // 3. Modify manuscript -> incremental fast-forward update
        project.documents[0].body = "비 오는 밤, 기차가 다시 출발했다.\n"
        try await store.save(project)

        let thirdResult = try await store.pushProjectManuscriptsToGitRemote(
            projectID: project.id,
            config: config,
            credentials: credentials,
            message: "도입부 수정",
            transport: transport
        )
        guard case .pushed(let thirdSHA, _, _) = thirdResult else {
            return XCTFail("Expected second push to succeed, got \(thirdResult)")
        }
        XCTAssertNotEqual(thirdSHA, firstSHA)
        XCTAssertEqual(remoteState.receivedPacks.count, 2)
        XCTAssertTrue(remoteState.receivedCommands[1].contains("\(firstSHA) \(thirdSHA) refs/heads/main"))

        // 4. External remote divergence -> refuses push safely
        remoteState.lock.withLock {
            remoteState.mainSHA = String(repeating: "a", count: 40)
        }

        do {
            _ = try await store.pushProjectManuscriptsToGitRemote(
                projectID: project.id,
                config: config,
                credentials: credentials,
                message: "충돌 테스트",
                transport: transport
            )
            XCTFail("Expected remoteDiverged error")
        } catch let error as ProjectGitRemoteError {
            guard case .remoteDiverged(let divergedBranch, _) = error else {
                return XCTFail("Expected remoteDiverged, got \(error)")
            }
            XCTAssertEqual(divergedBranch, "main")
        }
    }

    func testAuthAndRejectionErrorsNeverLeakCredentials() async throws {
        let root = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)
        let doc = WritingDocument(id: WritingDocumentID(), title: "테스트", body: "본문\n", kind: .manuscript)
        let project = WritingProject(id: WritingProjectID(), title: "권한 테스트", mode: .fiction, documents: [doc])
        try await store.save(project)

        let secretToken = "ghp_must_never_appear_in_errors_777"
        let config = ProjectGitRemoteConfig(
            remoteURL: "https://github.com/sorbetsharkroundhand/purlory-git-remote.git",
            branch: "main"
        )
        let credentials = ProjectGitRemoteCredentials(token: secretToken)

        for (code, expected) in [
            (401, ProjectGitRemoteError.authenticationFailed),
            (403, ProjectGitRemoteError.permissionDenied),
            (404, ProjectGitRemoteError.repositoryNotFound)
        ] {
            let transport = MockGitHTTPTransport { request in
                (
                    Data(),
                    HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: "HTTP/1.1", headerFields: nil)!
                )
            }
            do {
                _ = try await store.pushProjectManuscriptsToGitRemote(
                    projectID: project.id,
                    config: config,
                    credentials: credentials,
                    transport: transport
                )
                XCTFail("Expected HTTP \(code) error")
            } catch let error as ProjectGitRemoteError {
                XCTAssertEqual(error, expected)
                XCTAssertFalse(error.localizedDescription.contains(secretToken))
            }
        }

        let ngTransport = MockGitHTTPTransport { request in
            let url = request.url!
            if request.httpMethod == "GET" {
                var payload = Data()
                payload.append(Self.pktLine("# service=git-receive-pack\n"))
                payload.append(Data("0000".utf8))
                payload
                    .append(Self
                        .pktLine(
                            "0000000000000000000000000000000000000000 capabilities^{}\0report-status side-band-64k\n"
                        ))
                payload.append(Data("0000".utf8))
                return (payload, HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                                 headerFields: [
                                                     "Content-Type": "application/x-git-receive-pack-advertisement"
                                                 ])!)
            } else {
                var inner = Data()
                inner.append(Self.pktLine("unpack ok\n"))
                inner.append(Self.pktLine("ng refs/heads/main protected branch hook declined\n"))
                inner.append(Data("0000".utf8))
                var band = Data([1])
                band.append(inner)
                var outer = Data()
                outer.append(Self.pktLine(band))
                outer.append(Data("0000".utf8))
                return (outer, HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                               headerFields: [
                                                   "Content-Type": "application/x-git-receive-pack-result"
                                               ])!)
            }
        }
        do {
            _ = try await store.pushProjectManuscriptsToGitRemote(
                projectID: project.id,
                config: config,
                credentials: credentials,
                transport: ngTransport
            )
            XCTFail("Expected remoteRejected")
        } catch let error as ProjectGitRemoteError {
            guard case .remoteRejected(let reason) = error else {
                return XCTFail("Expected remoteRejected, got \(error)")
            }
            XCTAssertTrue(reason.contains("protected branch"))
            XCTAssertFalse(error.localizedDescription.contains(secretToken))
        }
    }

    @MainActor
    func testWorkspacePushActionFlushesEditsPersistsMetadataWithoutLeakingTokenAndDisconnects() async throws {
        let root = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        let session = ProjectSession(store: store, defaults: defaults, autosaveDelay: .seconds(3600))
        let doc = WritingDocument(id: WritingDocumentID(), title: "프롤로그", body: "초기 문장\n", kind: .manuscript)
        let project = WritingProject(id: WritingProjectID(), title: "연동 테스트", mode: .fiction, documents: [doc])
        try await session.saveAndActivate(project)

        let credentialsStore = InMemoryGitCredentialStore()
        let token = "github_pat_never_leak_98765"
        try await ManuscriptVersionActions.saveRemoteConfig(
            ProjectGitRemoteConfig(
                remoteURL: "https://github.com/sorbetsharkroundhand/purlory-git-remote.git",
                branch: "main",
                username: "x-access-token"
            ),
            token: token,
            session: session,
            credentialStore: credentialsStore
        )

        let userDataBytes = session.activeProject?.userData.values.reduce(into: Data()) { $0.append($1) } ?? Data()
        XCTAssertFalse(try XCTUnwrap(String(bytes: userDataBytes, encoding: .utf8)).contains(token))

        session.updateSelectedDocumentBody("수정된 최신 원고입니다.\n")
        let requests = ProjectEditorRequests()

        let transport = MockGitHTTPTransport { request in
            let url = request.url!
            if request.httpMethod == "GET" {
                var payload = Data()
                payload.append(Self.pktLine("# service=git-receive-pack\n"))
                payload.append(Data("0000".utf8))
                payload
                    .append(Self
                        .pktLine(
                            "0000000000000000000000000000000000000000 capabilities^{}\0report-status side-band-64k\n"
                        ))
                payload.append(Data("0000".utf8))
                return (payload, HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                                 headerFields: [
                                                     "Content-Type": "application/x-git-receive-pack-advertisement"
                                                 ])!)
            } else {
                var inner = Data()
                inner.append(Self.pktLine("unpack ok\n"))
                inner.append(Self.pktLine("ok refs/heads/main\n"))
                inner.append(Data("0000".utf8))
                var band = Data([1])
                band.append(inner)
                var outer = Data()
                outer.append(Self.pktLine(band))
                outer.append(Data("0000".utf8))
                return (outer, HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                               headerFields: [
                                                   "Content-Type": "application/x-git-receive-pack-result"
                                               ])!)
            }
        }

        let result = try await ManuscriptVersionActions.pushToRemote(
            message: "프롤로그 반영",
            session: session,
            requests: requests,
            credentialStore: credentialsStore,
            transport: transport
        )
        guard case .pushed(let sha, let count, _) = result else {
            return XCTFail("Expected pushed result, got \(result)")
        }
        XCTAssertEqual(count, 1)

        let savedConfig = ManuscriptVersionActions.loadRemoteConfig(in: session.activeProject?.userData ?? [:])
        XCTAssertEqual(savedConfig?.lastPushedCommitSHA, sha)
        XCTAssertNotNil(savedConfig?.lastPushedAt)

        try await ManuscriptVersionActions.disconnectRemote(session: session, credentialStore: credentialsStore)
        XCTAssertNil(ManuscriptVersionActions.loadRemoteConfig(in: session.activeProject?.userData ?? [:]))
        let hasTokenAfterDisconnect = await ManuscriptVersionActions.hasRemoteToken(
            for: project.id,
            credentialStore: credentialsStore
        )
        XCTAssertFalse(hasTokenAfterDisconnect)
    }

    func testVaultV2SmartHTTPPushExcludesDerivedCachesAndSupportsConflictRecovery() async throws {
        let root = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let vaultRoot = root.appendingPathComponent("NovelVault", isDirectory: true)
        let store = VaultV2Store(vaultRoot: vaultRoot)

        let ch1 = WritingDocument(
            id: WritingDocumentID(),
            title: "Chapter 1",
            body: "# Chapter 1\n\nRain fell softly.\n",
            kind: .manuscript
        )
        let note = WritingDocument(id: WritingDocumentID(), title: "Plot Notes", body: "- Clue A\n", kind: .note)
        let project = WritingProject(
            id: WritingProjectID(),
            title: "Vault Remote Push",
            mode: .fiction,
            documents: [ch1, note],
            userData: ["writer-canon.json": Data("{\"hero\":\"Jiwon\"}".utf8)]
        )
        try await store.save(
            project,
            folderPaths: [ch1.id: "Part 1"],
            importedAssets: ["images/map.png": Data([0x89, 0x50, 0x4E, 0x47])]
        )

        // Seed derived intelligence caches & SQLite companions that MUST NEVER enter Git packs.
        let dbURL = try await store.knowledgeDatabaseURL()
        try Data("SQLITE-MOCK".utf8).write(to: dbURL)
        try Data("WAL-MOCK".utf8).write(to: vaultRoot.appendingPathComponent(".purlory/knowledge.sqlite3-wal"))
        try await store.writeIntelligence(Data("{\"derived\":true}".utf8), documentID: ch1.id)

        let bareRepo = root.appendingPathComponent("vault-bare.git", isDirectory: true)
        try FileManager.default.createDirectory(at: bareRepo, withIntermediateDirectories: true)
        _ = try Self.runGit(["init", "--bare", bareRepo.path])

        final class VaultRemoteState: @unchecked Sendable {
            let lock = NSLock()
            var refs: [String: String] = [:]
        }
        let remoteState = VaultRemoteState()

        let transport = MockGitHTTPTransport { request in
            let url = request.url!
            if request.httpMethod == "GET" {
                let currentRefs = remoteState.lock.withLock { remoteState.refs }
                var payload = Data()
                payload.append(Self.pktLine("# service=git-receive-pack\n"))
                payload.append(Data("0000".utf8))
                if currentRefs.isEmpty {
                    payload
                        .append(Self
                            .pktLine(
                                "0000000000000000000000000000000000000000 capabilities^{}\0report-status side-band-64k\n"
                            ))
                } else {
                    var first = true
                    for (ref, sha) in currentRefs.sorted(by: { $0.key < $1.key }) {
                        if first {
                            payload.append(Self.pktLine("\(sha) \(ref)\0report-status side-band-64k\n"))
                            first = false
                        } else {
                            payload.append(Self.pktLine("\(sha) \(ref)\n"))
                        }
                    }
                }
                payload.append(Data("0000".utf8))
                return (payload, HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                                 headerFields: [
                                                     "Content-Type": "application/x-git-receive-pack-advertisement"
                                                 ])!)
            } else {
                let body = request.httpBody ?? Data()
                let lenHex = String(data: body[0 ..< 4], encoding: .ascii)!
                let pktLen = Int(lenHex, radix: 16)!
                let cmd = String(bytes: body[4 ..< pktLen], encoding: .utf8)!
                let parts = cmd.split(separator: " ")
                let newSHA = String(parts[1])
                let targetRef = String(parts[2].split(separator: "\0")[0])
                let packData = Data(body[(pktLen + 4)...])
                _ = try Self.runGit(["--git-dir", bareRepo.path, "unpack-objects"], stdin: packData)
                remoteState.lock.withLock { remoteState.refs[targetRef] = newSHA }
                var inner = Data()
                inner.append(Self.pktLine("unpack ok\n"))
                inner.append(Self.pktLine("ok \(targetRef)\n"))
                inner.append(Data("0000".utf8))
                var band = Data([1])
                band.append(inner)
                var outer = Data()
                outer.append(Self.pktLine(band))
                outer.append(Data("0000".utf8))
                return (outer, HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                               headerFields: [
                                                   "Content-Type": "application/x-git-receive-pack-result"
                                               ])!)
            }
        }

        let config = ProjectGitRemoteConfig(
            remoteURL: "https://github.com/sorbetsharkroundhand/vault-v2-backup.git",
            branch: "main"
        )
        let creds = ProjectGitRemoteCredentials(token: "ghp_vault_v2_test_token")

        let pushed = try await store.pushVaultToGitRemote(
            config: config,
            credentials: creds,
            message: "Vault v2 initial backup",
            transport: transport
        )
        guard case .pushed(let firstSHA, let fileCount, let branch) = pushed else {
            return XCTFail("Expected pushed result, got \(pushed)")
        }
        XCTAssertEqual(branch, "main")
        XCTAssertGreaterThanOrEqual(fileCount, 4)

        // Real git fsck & tree verification on unpacked bare repository
        _ = try Self.runGit(["--git-dir", bareRepo.path, "fsck", "--full"])
        let committedPaths = try Self.runGitOutput([
            "--git-dir", bareRepo.path, "ls-tree", "-r", "--name-only", firstSHA
        ]).split(separator: "\n").map(String.init)

        XCTAssertTrue(committedPaths.contains("Part 1/Chapter 1.md"))
        XCTAssertTrue(committedPaths.contains("Notes/Plot Notes.md"))
        XCTAssertTrue(committedPaths.contains(".purlory/project.json"))
        XCTAssertTrue(committedPaths.contains(where: { $0.hasPrefix(".purlory/user-data/") }))
        XCTAssertTrue(committedPaths.contains(where: { $0.hasPrefix(".purlory/assets/") }))
        XCTAssertFalse(committedPaths.contains(where: { $0.contains("knowledge.sqlite3") }))
        XCTAssertFalse(committedPaths.contains(where: { $0.hasPrefix(".purlory/cache/") }))
        XCTAssertFalse(committedPaths.contains(".purlory/.vault.lock"))
        XCTAssertFalse(committedPaths.contains(where: { $0.hasPrefix(".git/") }))

        // Unchanged push -> alreadyUpToDate even after derived cache mutates!
        try await store.writeIntelligence(Data("{\"derived\":\"changed-noise\"}".utf8), documentID: ch1.id)
        let second = try await store.pushVaultToGitRemote(config: config, credentials: creds, transport: transport)
        XCTAssertEqual(second, .alreadyUpToDate(commitSHA: firstSHA, branch: "main"))

        // Diverged remote -> failIfDiverged refuses; createBackupBranch recovers safely.
        let foreignSHA = String(repeating: "c", count: 40)
        remoteState.lock.withLock { remoteState.refs["refs/heads/main"] = foreignSHA }
        do {
            _ = try await store.pushVaultToGitRemote(
                config: config,
                credentials: creds,
                conflictPolicy: .failIfDiverged,
                transport: transport
            )
            XCTFail("Expected remoteDiverged")
        } catch let error as ProjectGitRemoteError {
            XCTAssertEqual(error, .remoteDiverged(branch: "main", remoteSHA: foreignSHA))
        }

        let recovered = try await store.pushVaultToGitRemote(
            config: config,
            credentials: creds,
            conflictPolicy: .createBackupBranch("purlory-recovery"),
            transport: transport
        )
        guard case .pushed(_, _, let recoveryBranch) = recovered else {
            return XCTFail("Expected recovery branch push, got \(recovered)")
        }
        XCTAssertEqual(recoveryBranch, "purlory-recovery")
    }

    // MARK: - Helpers

    private static func pktLine(_ text: String) -> Data {
        pktLine(Data(text.utf8))
    }

    private static func pktLine(_ data: Data) -> Data {
        let length = data.count + 4
        var out = Data(String(format: "%04x", length).utf8)
        out.append(data)
        return out
    }

    private func makeTemporaryRoot() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purlory-git-remote-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @discardableResult
    private static func runGit(_ arguments: [String], stdin: Data? = nil) throws -> String {
        try runGitOutput(arguments, stdin: stdin)
    }

    private static func runGitOutput(_ arguments: [String], stdin: Data? = nil) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        if let stdin {
            let inPipe = Pipe()
            process.standardInput = inPipe
            try process.run()
            inPipe.fileHandleForWriting.write(stdin)
            inPipe.fileHandleForWriting.closeFile()
        } else {
            try process.run()
        }
        process.waitUntilExit()
        let stdout = String(bytes: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let stderr = String(bytes: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "GitCLI", code: Int(process.terminationStatus),
                          userInfo: [
                              NSLocalizedDescriptionKey: "git \(arguments.joined(separator: " ")) failed: \(stderr)"
                          ])
        }
        return stdout
    }
}
