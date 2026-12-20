import AppKit
import Foundation
@testable import PurloryCore
@testable import PurloryFoundation
@testable import PurloryStorage
@testable import PurloryWorkspaceUI
import SwiftUI
import XCTest

final class GitHubOAuthDeviceFlowTests: XCTestCase {
    // MARK: - Test Doubles (Zero Network / Zero Keychain)

    private actor InMemoryGitHubAccountStore: GitHubAccountStore {
        private(set) var stored: GitHubAccountSession?
        private(set) var loadCallCount = 0
        private(set) var saveCallCount = 0
        private(set) var deleteCallCount = 0

        init(initial: GitHubAccountSession? = nil) {
            stored = initial
        }

        func loadAccount() async throws -> GitHubAccountSession? {
            loadCallCount += 1
            return stored
        }

        func saveAccount(_ session: GitHubAccountSession) async throws {
            saveCallCount += 1
            stored = session
        }

        func deleteAccount() async throws {
            deleteCallCount += 1
            stored = nil
        }
    }

    private actor InMemoryProjectCredentialStore: ProjectGitCredentialStore {
        private var storage: [WritingProjectID: ProjectGitRemoteCredentials] = [:]

        func loadCredentials(for projectID: WritingProjectID) async throws -> ProjectGitRemoteCredentials? {
            storage[projectID]
        }

        func saveCredentials(_ credentials: ProjectGitRemoteCredentials, for projectID: WritingProjectID) async throws {
            storage[projectID] = credentials
        }

        func deleteCredentials(for projectID: WritingProjectID) async throws {
            storage.removeValue(forKey: projectID)
        }
    }

    private final class MockHTTPTransport: ProjectGitHTTPTransport, @unchecked Sendable {
        struct RecordedRequest {
            let method: String
            let url: URL
            let headers: [String: String]
            let body: Data?

            var bodyString: String {
                body.flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
            }
        }

        private let lock = NSLock()
        private var handler: @Sendable (URLRequest, Int) async throws -> (Data, HTTPURLResponse)
        private var recorded: [RecordedRequest] = []

        init(handler: @escaping @Sendable (URLRequest, Int) async throws -> (Data, HTTPURLResponse)) {
            self.handler = handler
        }

        var requests: [RecordedRequest] {
            lock.withLock { recorded }
        }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let (currentHandler, callIndex) = lock.withLock { () -> (
                @Sendable (URLRequest, Int) async throws -> (Data, HTTPURLResponse),
                Int
            ) in
                let idx = recorded.count
                recorded.append(RecordedRequest(
                    method: request.httpMethod ?? "GET",
                    url: request.url!,
                    headers: request.allHTTPHeaderFields ?? [:],
                    body: request.httpBody
                ))
                return (handler, idx)
            }
            return try await currentHandler(request, callIndex)
        }
    }

    private static func jsonResponse(
        url: URL,
        statusCode: Int = 200,
        body: String
    ) -> (Data, HTTPURLResponse) {
        (
            Data(body.utf8),
            HTTPURLResponse(
                url: url,
                statusCode: statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
        )
    }

    private func makeIsolatedDefaults() -> (UserDefaults, String) {
        let suite = "purlory-github-oauth-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        return (defaults, suite)
    }

    private func makeTemporaryRoot() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purlory-github-oauth-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 1. Configuration Resolution & Validation

    func testConfigurationResolvesClientIDInPriorityOrderAndValidatesInput() throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        // Nothing configured -> nil / missingClientID
        XCTAssertNil(GitHubOAuthConfiguration.resolveClientID(
            explicit: nil,
            environment: [:],
            bundle: Bundle(for: Self.self),
            defaults: defaults
        ))
        XCTAssertThrowsError(try GitHubOAuthConfiguration.resolve(
            explicit: nil,
            environment: [:],
            bundle: Bundle(for: Self.self),
            defaults: defaults
        )) { error in
            XCTAssertEqual(error as? GitHubOAuthError, .missingClientID)
        }

        // UserDefaults fallback
        try GitHubOAuthConfiguration.saveCustomClientID("  Ov23liDefaults12345  ", to: defaults)
        XCTAssertEqual(
            GitHubOAuthConfiguration.resolveClientID(
                explicit: nil,
                environment: [:],
                bundle: Bundle(for: Self.self),
                defaults: defaults
            ),
            "Ov23liDefaults12345"
        )

        // Environment overrides UserDefaults
        XCTAssertEqual(
            GitHubOAuthConfiguration.resolveClientID(
                explicit: nil,
                environment: [GitHubOAuthConfiguration.environmentClientIDKey: "Ov23liEnvOverride"],
                bundle: Bundle(for: Self.self),
                defaults: defaults
            ),
            "Ov23liEnvOverride"
        )

        // Explicit overrides Environment
        let resolved = try GitHubOAuthConfiguration.resolve(
            explicit: "Ov23liExplicit999",
            environment: [GitHubOAuthConfiguration.environmentClientIDKey: "Ov23liEnvOverride"],
            bundle: Bundle(for: Self.self),
            defaults: defaults
        )
        XCTAssertEqual(resolved.clientID, "Ov23liExplicit999")
        XCTAssertEqual(resolved.scope, "repo")

        // Reject whitespace / control chars inside clientID
        for bad in ["   ", "\n\t"] {
            XCTAssertThrowsError(try GitHubOAuthConfiguration(clientID: bad)) { error in
                XCTAssertEqual(error as? GitHubOAuthError, .missingClientID)
            }
        }
        for invalid in ["Ov23 bad", "Ov23\ninject", "Ov23&client_secret=leak", "Ov23\u{0007}"] {
            XCTAssertThrowsError(try GitHubOAuthConfiguration(clientID: invalid)) { error in
                XCTAssertEqual(error as? GitHubOAuthError, .invalidClientID)
            }
        }

        // Empty scope is allowed (e.g. GitHub App Device Flow)
        let appConfig = try GitHubOAuthConfiguration(clientID: "Iv1.1234567890abcdef", scope: "")
        XCTAssertEqual(appConfig.scope, "")

        // Clearing saved client ID removes it from UserDefaults
        try GitHubOAuthConfiguration.saveCustomClientID("   ", to: defaults)
        XCTAssertNil(defaults.string(forKey: GitHubOAuthConfiguration.userDefaultsClientIDKey))
    }

    // MARK: - 2. Device Code Request

    func testRequestDeviceCodeSendsFormURLEncodedWithoutClientSecretAndDecodesResponse() async throws {
        let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)
        let transport = MockHTTPTransport { request, _ in
            let body = """
            {
              "device_code": "3584d83530557fdd1f46af8289938c8ef79f9dc5",
              "user_code": "WDJB-MJHT",
              "verification_uri": "https://github.com/login/device",
              "expires_in": 900,
              "interval": 5
            }
            """
            return Self.jsonResponse(url: request.url!, statusCode: 200, body: body)
        }
        let client = GitHubOAuthClient(transport: transport, now: { fixedNow })

        let response = try await client.requestDeviceCode(clientID: "Ov23liTestClientID", scope: "repo")
        XCTAssertEqual(response.deviceCode, "3584d83530557fdd1f46af8289938c8ef79f9dc5")
        XCTAssertEqual(response.userCode, "WDJB-MJHT")
        XCTAssertEqual(response.verificationURI.absoluteString, "https://github.com/login/device")
        XCTAssertEqual(response.expiresIn, 900)
        XCTAssertEqual(response.interval, 5)
        XCTAssertEqual(response.expiresAt, fixedNow.addingTimeInterval(900))

        XCTAssertEqual(transport.requests.count, 1)
        let req = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(req.method, "POST")
        XCTAssertEqual(req.url.absoluteString, "https://github.com/login/device/code")
        XCTAssertEqual(req.headers["Accept"], "application/json")
        XCTAssertEqual(req.headers["Content-Type"], "application/x-www-form-urlencoded")
        XCTAssertTrue(req.bodyString.contains("client_id=Ov23liTestClientID"))
        XCTAssertTrue(req.bodyString.contains("scope=repo"))
        XCTAssertFalse(req.bodyString.contains("client_secret"))
    }

    func testRequestDeviceCodeMapsDeviceFlowDisabledAndInvalidClientErrors() async {
        let disabledTransport = MockHTTPTransport { request, _ in
            Self.jsonResponse(
                url: request.url!,
                statusCode: 200,
                body: #"{"error":"unauthorized_client","error_description":"Device flow is not enabled for this application."}"#
            )
        }
        let disabledClient = GitHubOAuthClient(transport: disabledTransport)
        do {
            _ = try await disabledClient.requestDeviceCode(clientID: "Ov23liDisabled")
            XCTFail("Expected deviceFlowDisabled error")
        } catch let error as GitHubOAuthError {
            XCTAssertEqual(error, .deviceFlowDisabled)
            XCTAssertTrue(error.localizedDescription.contains("Device Flow"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let notFoundTransport = MockHTTPTransport { request, _ in
            Self.jsonResponse(url: request.url!, statusCode: 404, body: #"{"error":"Not Found"}"#)
        }
        let notFoundClient = GitHubOAuthClient(transport: notFoundTransport)
        do {
            _ = try await notFoundClient.requestDeviceCode(clientID: "Ov23liUnknown")
            XCTFail("Expected invalidClientID error")
        } catch let error as GitHubOAuthError {
            XCTAssertEqual(error, .invalidClientID)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    // MARK: - 3. Access Token Polling (RFC 8628)

    func testPollAccessTokenHandlesPendingSlowDownAndSuccessWithInjectedSleep() async throws {
        let transport = MockHTTPTransport { request, callIndex in
            switch callIndex {
            case 0:
                Self.jsonResponse(url: request.url!, body: #"{"error":"authorization_pending"}"#)
            case 1:
                // RFC 8628 slow_down without interval -> +5s (5 -> 10)
                Self.jsonResponse(url: request.url!, body: #"{"error":"slow_down"}"#)
            case 2:
                // slow_down with larger server interval -> use 18s
                Self.jsonResponse(url: request.url!, body: #"{"error":"slow_down","interval":18}"#)
            default:
                Self.jsonResponse(url: request.url!, body: """
                {
                  "access_token": "gho_test_access_token_12345",
                  "token_type": "bearer",
                  "scope": "repo"
                }
                """)
            }
        }

        final class SleepRecorder: @unchecked Sendable {
            private let lock = NSLock()
            private var values: [Duration] = []
            func append(_ d: Duration) {
                lock.withLock { values.append(d) }
            }

            var recorded: [Duration] {
                lock.withLock { values }
            }
        }
        let recorder = SleepRecorder()
        let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)
        let client = GitHubOAuthClient(transport: transport, now: { fixedNow })

        let token = try await client.pollAccessToken(
            clientID: "Ov23liPollClient",
            deviceCode: "dev_code_abc",
            interval: 5,
            expiresAt: fixedNow.addingTimeInterval(900),
            sleep: { duration in recorder.append(duration) }
        )

        XCTAssertEqual(token.accessToken, "gho_test_access_token_12345")
        XCTAssertEqual(token.tokenType, "bearer")
        XCTAssertEqual(token.scope, "repo")
        XCTAssertEqual(recorder.recorded, [.seconds(5), .seconds(10), .seconds(18)])
        XCTAssertEqual(transport.requests.count, 4)

        let firstReq = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(firstReq.url.absoluteString, "https://github.com/login/oauth/access_token")
        XCTAssertTrue(firstReq.bodyString.contains("client_id=Ov23liPollClient"))
        XCTAssertTrue(firstReq.bodyString.contains("device_code=dev_code_abc"))
        XCTAssertTrue(firstReq.bodyString.contains("grant_type=urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Adevice_code"))
        XCTAssertFalse(firstReq.bodyString.contains("client_secret"))
    }

    func testPollAccessTokenMapsTerminalErrorsExpiryAndCancellation() async {
        let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)
        let cases: [(String, GitHubOAuthError)] = [
            ("expired_token", .deviceCodeExpired),
            ("access_denied", .authorizationDenied),
            ("incorrect_device_code", .badVerificationCode)
        ]

        for (oauthError, expected) in cases {
            let transport = MockHTTPTransport { request, _ in
                Self.jsonResponse(url: request.url!, body: #"{"error":"\#(oauthError)"}"#)
            }
            let client = GitHubOAuthClient(transport: transport, now: { fixedNow })
            do {
                _ = try await client.pollAccessToken(
                    clientID: "Ov23liClient",
                    deviceCode: "code_1",
                    interval: 5,
                    expiresAt: fixedNow.addingTimeInterval(600),
                    sleep: { _ in }
                )
                XCTFail("Expected \(expected) for \(oauthError)")
            } catch let error as GitHubOAuthError {
                XCTAssertEqual(error, expected)
            } catch {
                XCTFail("Unexpected error: \(error)")
            }
        }

        // Already expired before first request -> zero network calls
        let unusedTransport = MockHTTPTransport { request, _ in
            Self.jsonResponse(url: request.url!, body: "{}")
        }
        let expiredClient = GitHubOAuthClient(transport: unusedTransport, now: { fixedNow })
        do {
            _ = try await expiredClient.pollAccessToken(
                clientID: "Ov23liClient",
                deviceCode: "code_1",
                interval: 5,
                expiresAt: fixedNow.addingTimeInterval(-1),
                sleep: { _ in }
            )
            XCTFail("Expected deviceCodeExpired")
        } catch let error as GitHubOAuthError {
            XCTAssertEqual(error, .deviceCodeExpired)
            XCTAssertEqual(unusedTransport.requests.count, 0)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        // Cancellation stops polling cleanly
        let pendingTransport = MockHTTPTransport { request, _ in
            Self.jsonResponse(url: request.url!, body: #"{"error":"authorization_pending"}"#)
        }
        let cancelClient = GitHubOAuthClient(transport: pendingTransport, now: { fixedNow })
        let task = Task {
            try await cancelClient.pollAccessToken(
                clientID: "Ov23liClient",
                deviceCode: "code_cancel",
                interval: 5,
                expiresAt: fixedNow.addingTimeInterval(600),
                sleep: { _ in
                    try await Task.sleep(for: .seconds(30))
                }
            )
        }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            // Expected
        } catch {
            XCTFail("Expected CancellationError, got \(error)")
        }
    }

    // MARK: - 4. User Profile & Repository Listing / Creation

    func testFetchUserAndListWritableRepositoriesFiltersReadOnlyAndProtectsToken() async throws {
        let secretToken = "gho_secret_never_leak_999"
        let transport = MockHTTPTransport { request, _ in
            let path = request.url!.path
            if path == "/user" {
                return Self.jsonResponse(url: request.url!, body: """
                {
                  "id": 42,
                  "login": "novelist",
                  "name": "Han Writer",
                  "avatar_url": "https://avatars.githubusercontent.com/u/42"
                }
                """)
            }
            return Self.jsonResponse(url: request.url!, body: """
            [
              {
                "id": 1,
                "name": "my-novel",
                "full_name": "novelist/my-novel",
                "clone_url": "https://github.com/novelist/my-novel.git",
                "html_url": "https://github.com/novelist/my-novel",
                "default_branch": "main",
                "private": true,
                "permissions": { "admin": true, "push": true, "pull": true },
                "updated_at": "2026-10-01T08:00:00Z"
              },
              {
                "id": 2,
                "name": "readonly-collab",
                "full_name": "other/readonly-collab",
                "clone_url": "https://github.com/other/readonly-collab.git",
                "html_url": "https://github.com/other/readonly-collab",
                "default_branch": "main",
                "private": false,
                "permissions": { "admin": false, "push": false, "pull": true },
                "updated_at": "2026-10-02T08:00:00Z"
              },
              {
                "id": 3,
                "name": "no-perms-repo",
                "full_name": "other/no-perms-repo",
                "clone_url": "https://github.com/other/no-perms-repo.git",
                "html_url": "https://github.com/other/no-perms-repo",
                "default_branch": "main",
                "private": false
              }
            ]
            """)
        }

        let client = GitHubOAuthClient(transport: transport)
        let user = try await client.fetchAuthenticatedUser(accessToken: secretToken)
        XCTAssertEqual(user.id, 42)
        XCTAssertEqual(user.login, "novelist")
        XCTAssertEqual(user.name, "Han Writer")

        let repos = try await client.listWritableRepositories(accessToken: secretToken)
        XCTAssertEqual(repos.count, 1)
        XCTAssertEqual(repos[0].fullName, "novelist/my-novel")
        XCTAssertTrue(repos[0].isPrivate)
        XCTAssertTrue(repos[0].canPush)
        XCTAssertNotNil(repos[0].updatedAt)

        XCTAssertEqual(transport.requests.count, 2)
        for req in transport.requests {
            XCTAssertEqual(req.headers["Authorization"], "Bearer \(secretToken)")
            XCTAssertEqual(req.headers["Accept"], "application/vnd.github+json")
            XCTAssertEqual(req.headers["X-GitHub-Api-Version"], "2022-11-28")
            XCTAssertEqual(req.headers["User-Agent"], "Purlory")
        }
        let repoReqURL = try XCTUnwrap(transport.requests.last?.url.absoluteString)
        XCTAssertTrue(repoReqURL.contains("affiliation=owner,collaborator"))
        XCTAssertTrue(repoReqURL.contains("sort=updated"))
        XCTAssertTrue(repoReqURL.contains("per_page=100"))

        // 401 maps to .unauthorized and never leaks access token
        let unauthTransport = MockHTTPTransport { request, _ in
            Self.jsonResponse(url: request.url!, statusCode: 401, body: #"{"message":"Bad credentials"}"#)
        }
        let unauthClient = GitHubOAuthClient(transport: unauthTransport)
        do {
            _ = try await unauthClient.fetchAuthenticatedUser(accessToken: secretToken)
            XCTFail("Expected unauthorized")
        } catch let error as GitHubOAuthError {
            XCTAssertEqual(error, .unauthorized)
            XCTAssertFalse(error.localizedDescription.contains(secretToken))
        }
    }

    func testCreatePrivateRepositoryValidatesNameBeforeNetworkMaps422AndForcesPrivate() async throws {
        let transport = MockHTTPTransport { request, _ in
            Self.jsonResponse(url: request.url!, statusCode: 201, body: """
            {
              "id": 901,
              "name": "winter-harbor-backup",
              "full_name": "novelist/winter-harbor-backup",
              "clone_url": "https://github.com/novelist/winter-harbor-backup.git",
              "html_url": "https://github.com/novelist/winter-harbor-backup",
              "default_branch": "main",
              "private": true
            }
            """)
        }
        let client = GitHubOAuthClient(transport: transport)

        // Invalid names rejected BEFORE any network call
        for badName in ["", "   ", "bad name", "../escape", "dir/repo", "..", "repo?query"] {
            do {
                _ = try await client.createPrivateRepository(accessToken: "gho_tok", name: badName)
                XCTFail("Expected validationFailed for \(badName)")
            } catch let error as GitHubOAuthError {
                guard case .validationFailed = error else {
                    return XCTFail("Expected validationFailed, got \(error)")
                }
            }
        }
        XCTAssertEqual(transport.requests.count, 0)

        // Valid creation sends private: true, auto_init: false and succeeds even when permissions omitted
        let created = try await client.createPrivateRepository(
            accessToken: "gho_tok",
            name: "winter-harbor-backup",
            description: "Purlory manuscript backup",
            autoInit: false
        )
        XCTAssertEqual(created.fullName, "novelist/winter-harbor-backup")
        XCTAssertTrue(created.isPrivate)
        XCTAssertTrue(created.canPush)

        let req = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(req.method, "POST")
        XCTAssertEqual(req.url.absoluteString, "https://api.github.com/user/repos")
        let payload = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: try XCTUnwrap(req.body)) as? [String: Any]
        )
        XCTAssertEqual(payload["name"] as? String, "winter-harbor-backup")
        XCTAssertEqual(payload["private"] as? Bool, true)
        XCTAssertEqual(payload["auto_init"] as? Bool, false)

        // 422 "name already exists" maps to .repositoryAlreadyExists
        let existsTransport = MockHTTPTransport { request, _ in
            Self.jsonResponse(url: request.url!, statusCode: 422, body: """
            {
              "message": "Repository creation failed.",
              "errors": [{"resource":"Repository","code":"custom","field":"name","message":"name already exists on this account"}]
            }
            """)
        }
        let existsClient = GitHubOAuthClient(transport: existsTransport)
        do {
            _ = try await existsClient.createPrivateRepository(accessToken: "gho_tok", name: "existing-repo")
            XCTFail("Expected repositoryAlreadyExists")
        } catch let error as GitHubOAuthError {
            XCTAssertEqual(error, .repositoryAlreadyExists)
        }

        // Suggested repo name helper produces valid GitHub repo names
        XCTAssertEqual(GitHubOAuthClient.suggestedRepositoryName(from: "Winter Harbor!"), "winter-harbor-backup")
        XCTAssertEqual(GitHubOAuthClient.suggestedRepositoryName(from: "항구의 겨울"), "purlory-manuscript-backup")
    }

    // MARK: - 5. Backward-Compatible AuthMethod on ProjectGitRemoteConfig

    func testProjectGitRemoteConfigDecodesLegacyJSONAndRoundTripsOAuthMethod() throws {
        let legacyJSON = #"{"remoteURL":"https://github.com/a/b.git","branch":"main","username":"x-access-token"}"#
        let decodedLegacy = try JSONDecoder().decode(ProjectGitRemoteConfig.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decodedLegacy.authMethod, .personalAccessToken)

        let oauthConfig = ProjectGitRemoteConfig(
            remoteURL: "https://github.com/novelist/my-novel.git",
            branch: "main",
            username: "novelist",
            autoBackupPolicy: .every30Minutes,
            authMethod: .oauth
        )
        let encoded = try JSONEncoder().encode(oauthConfig)
        let roundTripped = try JSONDecoder().decode(ProjectGitRemoteConfig.self, from: encoded)
        XCTAssertEqual(roundTripped, oauthConfig)
        XCTAssertEqual(roundTripped.authMethod, .oauth)
    }

    // MARK: - 6. MainActor OAuth Controller & Remote Backup Integration

    @MainActor
    func testOAuthControllerZeroKeychainOnInitAndLazyRestoreGuard() async {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let accountStore = InMemoryGitHubAccountStore()
        let transport = MockHTTPTransport { request, _ in
            Self.jsonResponse(url: request.url!, body: "{}")
        }
        let controller = GitHubOAuthController(
            client: GitHubOAuthClient(transport: transport),
            accountStore: accountStore,
            defaults: defaults,
            bundle: Bundle(for: Self.self),
            environment: [:]
        )

        // Zero Keychain or network calls in init()
        let initLoads = await accountStore.loadCallCount
        XCTAssertEqual(initLoads, 0)
        XCTAssertEqual(transport.requests.count, 0)
        XCTAssertEqual(controller.state, .signedOut)
        XCTAssertFalse(controller.hasConfiguredClientID)

        // Without signed-in marker, restoreSavedAccountIfNeeded() MUST NOT touch Keychain
        await controller.restoreSavedAccountIfNeeded()
        let postRestoreLoads = await accountStore.loadCallCount
        XCTAssertEqual(postRestoreLoads, 0)
        XCTAssertEqual(transport.requests.count, 0)
    }

    @MainActor
    func testOAuthControllerRestoresSavedAccountRefreshAndClearsStaleTokenOn401() async {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(true, forKey: GitHubOAuthController.signedInMarkerDefaultsKey)
        let savedSession = GitHubAccountSession(
            login: "restoredUser",
            displayName: "Restored Writer",
            accessToken: "gho_restored_token",
            clientID: "Ov23liRestore"
        )
        let accountStore = InMemoryGitHubAccountStore(initial: savedSession)

        final class RepoState: @unchecked Sendable {
            private let lock = NSLock()
            var count = 1
            func bump() {
                lock.withLock { count = 2 }
            }

            var current: Int {
                lock.withLock { count }
            }
        }
        let repoState = RepoState()
        let transport = MockHTTPTransport { request, _ in
            let url = request.url!
            if url.path == "/user" {
                return Self.jsonResponse(
                    url: url,
                    body: #"{"id": 99, "login": "restoredUser", "name": "Restored Writer"}"#
                )
            }
            if repoState.current == 1 {
                return Self.jsonResponse(url: url, body: """
                [{"id": 10, "name": "novel-a", "full_name": "restoredUser/novel-a", "clone_url": "https://github.com/restoredUser/novel-a.git", "default_branch": "main", "private": true, "permissions": {"push": true}}]
                """)
            }
            return Self.jsonResponse(url: url, body: """
            [
              {"id": 10, "name": "novel-a", "full_name": "restoredUser/novel-a", "clone_url": "https://github.com/restoredUser/novel-a.git", "default_branch": "main", "private": true, "permissions": {"push": true}},
              {"id": 11, "name": "novel-b", "full_name": "restoredUser/novel-b", "clone_url": "https://github.com/restoredUser/novel-b.git", "default_branch": "main", "private": true, "permissions": {"push": true}}
            ]
            """)
        }

        let controller = GitHubOAuthController(
            client: GitHubOAuthClient(transport: transport),
            accountStore: accountStore,
            defaults: defaults,
            bundle: Bundle(for: Self.self),
            environment: [GitHubOAuthConfiguration.environmentClientIDKey: "Ov23liRestore"]
        )
        await controller.restoreSavedAccountIfNeeded()
        guard case .signedIn(let user, let repos) = controller.state else {
            return XCTFail("Expected signedIn after restore, got \(controller.state)")
        }
        XCTAssertEqual(user.login, "restoredUser")
        XCTAssertEqual(repos.map(\.name), ["novel-a"])

        // Refresh picks up newly added repository
        repoState.bump()
        await controller.refreshRepositories()
        if case .signedIn(_, let refreshed) = controller.state {
            XCTAssertEqual(refreshed.map(\.name), ["novel-a", "novel-b"])
        } else {
            XCTFail("Expected signedIn after refresh")
        }

        // Expired/revoked token (401) during restore clears account store & marker cleanly
        let (staleDefaults, staleSuite) = makeIsolatedDefaults()
        defer { staleDefaults.removePersistentDomain(forName: staleSuite) }
        staleDefaults.set(true, forKey: GitHubOAuthController.signedInMarkerDefaultsKey)
        let staleStore = InMemoryGitHubAccountStore(initial: savedSession)
        let unauthTransport = MockHTTPTransport { request, _ in
            Self.jsonResponse(url: request.url!, statusCode: 401, body: #"{"message":"Bad credentials"}"#)
        }
        let staleController = GitHubOAuthController(
            client: GitHubOAuthClient(transport: unauthTransport),
            accountStore: staleStore,
            defaults: staleDefaults,
            bundle: Bundle(for: Self.self),
            environment: [:]
        )
        await staleController.restoreSavedAccountIfNeeded()
        XCTAssertEqual(staleController.state, .signedOut)
        XCTAssertFalse(staleDefaults.bool(forKey: GitHubOAuthController.signedInMarkerDefaultsKey))
        let remaining = await staleStore.stored
        XCTAssertNil(remaining)
    }

    @MainActor
    func testConnectWithGitHubOAuthVerifiesSmartHTTPConnectionWhenEnabled() async throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ProjectStore(root: root)
        let session = ProjectSession(store: store, defaults: defaults, autosaveDelay: .seconds(3600))
        let doc = WritingDocument(id: WritingDocumentID(), title: "서막", body: "본문\n", kind: .manuscript)
        let project = WritingProject(
            id: WritingProjectID(),
            title: "Smart HTTP Verify",
            mode: .fiction,
            documents: [doc]
        )
        try await session.saveAndActivate(project)

        let smartHTTPTransport = MockHTTPTransport { request, _ in
            var payload = Data()
            let header = "# service=git-receive-pack\n"
            payload.append(Data(String(format: "%04x", header.utf8.count + 4).utf8))
            payload.append(Data(header.utf8))
            payload.append(Data("0000".utf8))
            let caps = "0000000000000000000000000000000000000000 capabilities^{}\0report-status side-band-64k\n"
            payload.append(Data(String(format: "%04x", caps.utf8.count + 4).utf8))
            payload.append(Data(caps.utf8))
            payload.append(Data("0000".utf8))
            return (
                payload,
                HTTPURLResponse(
                    url: request.url!,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/x-git-receive-pack-advertisement"]
                )!
            )
        }

        let repo = GitHubRepositorySummary(
            id: 501,
            name: "existing-novel",
            fullName: "author7/existing-novel",
            cloneURL: "https://github.com/author7/existing-novel.git",
            defaultBranch: "main",
            isPrivate: true,
            canPush: true
        )
        let credStore = InMemoryProjectCredentialStore()
        let oauthController = GitHubOAuthController(
            client: GitHubOAuthClient(transport: smartHTTPTransport),
            accountStore: InMemoryGitHubAccountStore(),
            defaults: defaults,
            bundle: Bundle(for: Self.self),
            environment: [:]
        )
        let backupController = ProjectRemoteBackupController(githubOAuth: oauthController)

        let saved = try await backupController.connectWithGitHubOAuth(
            repository: repo,
            branch: "main",
            accessToken: "gho_smart_http_tok",
            username: "author7",
            autoBackupPolicy: .every30Minutes,
            session: session,
            verifyConnection: true,
            credentialStore: credStore,
            transport: smartHTTPTransport
        )

        XCTAssertEqual(smartHTTPTransport.requests.count, 1)
        XCTAssertEqual(
            smartHTTPTransport.requests.first?.url.absoluteString,
            "https://github.com/author7/existing-novel.git/info/refs?service=git-receive-pack"
        )
        XCTAssertEqual(saved.authMethod, .oauth)
        XCTAssertEqual(saved.autoBackupPolicy, .every30Minutes)
        XCTAssertTrue(backupController.isConfigured)
    }

    @MainActor
    func testOAuthControllerBrowserAuthCreateRepoConnectPreservesOAuthAndSignOut() async throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let root = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ProjectStore(root: root)
        let session = ProjectSession(store: store, defaults: defaults, autosaveDelay: .seconds(3600))
        let doc = WritingDocument(id: WritingDocumentID(), title: "1장", body: "항구의 새벽.\n", kind: .manuscript)
        let project = WritingProject(id: WritingProjectID(), title: "Harbor Dawn", mode: .fiction, documents: [doc])
        try await session.saveAndActivate(project)

        let oauthSecretToken = "gho_live_oauth_token_654321"
        final class PollCounter: @unchecked Sendable {
            private let lock = NSLock()
            private var polls = 0
            func next() -> Int {
                lock.withLock { defer { polls += 1 }
                    return polls
                }
            }
        }
        let pollCounter = PollCounter()

        let oauthTransport = MockHTTPTransport { request, _ in
            let url = request.url!
            switch url.path {
            case "/login/device/code":
                return Self.jsonResponse(url: url, body: """
                {
                  "device_code": "dev_flow_code_1",
                  "user_code": "ABCD-1234",
                  "verification_uri": "https://github.com/login/device",
                  "expires_in": 900,
                  "interval": 5
                }
                """)
            case "/login/oauth/access_token":
                if pollCounter.next() == 0 {
                    return Self.jsonResponse(url: url, body: #"{"error":"authorization_pending"}"#)
                }
                return Self.jsonResponse(url: url, body: """
                {
                  "access_token": "\(oauthSecretToken)",
                  "token_type": "bearer",
                  "scope": "repo"
                }
                """)
            case "/user":
                return Self.jsonResponse(url: url, body: """
                {"id": 7, "login": "author7", "name": "Author Seven"}
                """)
            case "/user/repos" where request.httpMethod == "GET":
                return Self.jsonResponse(url: url, body: """
                [
                  {
                    "id": 100,
                    "name": "existing-stories",
                    "full_name": "author7/existing-stories",
                    "clone_url": "https://github.com/author7/existing-stories.git",
                    "html_url": "https://github.com/author7/existing-stories",
                    "default_branch": "main",
                    "private": true,
                    "permissions": { "push": true }
                  }
                ]
                """)
            case "/user/repos" where request.httpMethod == "POST":
                return Self.jsonResponse(url: url, statusCode: 201, body: """
                {
                  "id": 200,
                  "name": "harbor-dawn-backup",
                  "full_name": "author7/harbor-dawn-backup",
                  "clone_url": "https://github.com/author7/harbor-dawn-backup.git",
                  "html_url": "https://github.com/author7/harbor-dawn-backup",
                  "default_branch": "main",
                  "private": true
                }
                """)
            default:
                return Self.jsonResponse(url: url, statusCode: 404, body: "{}")
            }
        }

        let accountStore = InMemoryGitHubAccountStore()
        let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)
        let oauthController = GitHubOAuthController(
            client: GitHubOAuthClient(transport: oauthTransport, now: { fixedNow }),
            accountStore: accountStore,
            defaults: defaults,
            bundle: Bundle(for: Self.self),
            environment: [GitHubOAuthConfiguration.environmentClientIDKey: "Ov23liTestApp"],
            sleep: { _ in },
            now: { fixedNow }
        )

        XCTAssertTrue(oauthController.hasConfiguredClientID)

        var openedURLs: [URL] = []
        var copiedCodes: [String] = []
        let authTask = oauthController.startBrowserAuthorization(
            openURL: { openedURLs.append($0) },
            copyToClipboard: { copiedCodes.append($0) }
        )
        await authTask.value

        XCTAssertEqual(openedURLs.map(\.absoluteString), ["https://github.com/login/device"])
        XCTAssertEqual(copiedCodes, ["ABCD-1234"])
        guard case .signedIn(let user, let initialRepos) = oauthController.state else {
            return XCTFail("Expected signedIn state, got \(oauthController.state)")
        }
        XCTAssertEqual(user.login, "author7")
        XCTAssertEqual(initialRepos.map(\.name), ["existing-stories"])
        XCTAssertTrue(defaults.bool(forKey: GitHubOAuthController.signedInMarkerDefaultsKey))
        let storedAccount = await accountStore.stored
        XCTAssertEqual(storedAccount?.accessToken, oauthSecretToken)
        XCTAssertEqual(storedAccount?.login, "author7")

        // Create a brand new private repository
        let createdRepo = try await oauthController.createPrivateRepository(
            name: "harbor-dawn-backup",
            description: "Harbor Dawn manuscript backup"
        )
        XCTAssertEqual(createdRepo.fullName, "author7/harbor-dawn-backup")
        if case .signedIn(_, let updatedRepos) = oauthController.state {
            XCTAssertEqual(updatedRepos.first?.id, createdRepo.id)
        } else {
            XCTFail("Expected signedIn after createPrivateRepository")
        }

        // Connect project using OAuth token (never stored in project.userData!)
        let projectCredStore = InMemoryProjectCredentialStore()
        let backupController = ProjectRemoteBackupController(githubOAuth: oauthController)
        let savedConfig = try await backupController.connectWithGitHubOAuth(
            repository: createdRepo,
            branch: nil,
            accessToken: oauthSecretToken,
            username: user.login,
            autoBackupPolicy: .manual,
            session: session,
            verifyConnection: false,
            credentialStore: projectCredStore
        )

        XCTAssertEqual(savedConfig.remoteURL, "https://github.com/author7/harbor-dawn-backup.git")
        XCTAssertEqual(savedConfig.branch, "main")
        XCTAssertEqual(savedConfig.username, "author7")
        XCTAssertEqual(savedConfig.authMethod, .oauth)
        XCTAssertTrue(backupController.isConfigured)

        // Verify token is in credential store and NEVER in project.userData
        let storedProjectCreds = try await projectCredStore.loadCredentials(for: project.id)
        XCTAssertEqual(storedProjectCreds?.token, oauthSecretToken)
        XCTAssertEqual(storedProjectCreds?.username, "author7")
        let allUserData = session.activeProject?.userData.values.reduce(into: Data()) { $0.append($1) } ?? Data()
        XCTAssertFalse(try XCTUnwrap(String(bytes: allUserData, encoding: .utf8)).contains(oauthSecretToken))

        // Updating auto-backup policy MUST preserve authMethod == .oauth
        await backupController.updateAutoBackupPolicy(.every10Minutes, session: session)
        XCTAssertEqual(backupController.config?.autoBackupPolicy, .every10Minutes)
        XCTAssertEqual(backupController.config?.authMethod, .oauth)
        let reloadedFromProject = ManuscriptVersionActions.loadRemoteConfig(in: session.activeProject?.userData ?? [:])
        XCTAssertEqual(reloadedFromProject?.authMethod, .oauth)

        // Sign out clears Keychain account and marker
        await oauthController.signOut()
        XCTAssertEqual(oauthController.state, .signedOut)
        XCTAssertFalse(defaults.bool(forKey: GitHubOAuthController.signedInMarkerDefaultsKey))
        let accountAfterSignOut = await accountStore.stored
        XCTAssertNil(accountAfterSignOut)
    }

    @MainActor
    func testOAuthControllerCancelAuthorizationReturnsToSignedOutCleanly() async {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let enteredPoll = XCTestExpectation(description: "entered sleep during polling")
        let transport = MockHTTPTransport { request, _ in
            if request.url!.path == "/login/device/code" {
                return Self.jsonResponse(url: request.url!, body: """
                {
                  "device_code": "dev_cancel_1",
                  "user_code": "CANC-9999",
                  "verification_uri": "https://github.com/login/device",
                  "expires_in": 900,
                  "interval": 5
                }
                """)
            }
            return Self.jsonResponse(url: request.url!, body: #"{"error":"authorization_pending"}"#)
        }

        let oauthController = GitHubOAuthController(
            client: GitHubOAuthClient(transport: transport),
            accountStore: InMemoryGitHubAccountStore(),
            defaults: defaults,
            bundle: Bundle(for: Self.self),
            environment: [GitHubOAuthConfiguration.environmentClientIDKey: "Ov23liCancel"],
            sleep: { _ in
                enteredPoll.fulfill()
                try await Task.sleep(for: .seconds(30))
            }
        )

        let task = oauthController.startBrowserAuthorization(openURL: { _ in }, copyToClipboard: { _ in })
        await fulfillment(of: [enteredPoll], timeout: 2.0)

        if case .awaitingAuthorization(let response) = oauthController.state {
            XCTAssertEqual(response.userCode, "CANC-9999")
        } else {
            XCTFail("Expected awaitingAuthorization before cancel")
        }

        oauthController.cancelAuthorization()
        await task.value
        XCTAssertEqual(oauthController.state, .signedOut)
        XCTAssertNil(oauthController.lastErrorMessage)
    }

    @MainActor
    func testRemoteBackupViewBuildsCleanlyWithOAuthControllerAndManualFallback() async throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let root = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)
        let session = ProjectSession(store: store, defaults: defaults)
        let doc = WritingDocument(id: WritingDocumentID(), title: "서막", body: "본문\n", kind: .manuscript)
        let project = WritingProject(id: WritingProjectID(), title: "UI 테스트", mode: .fiction, documents: [doc])
        try await session.saveAndActivate(project)

        let accountStore = InMemoryGitHubAccountStore()
        let oauthController = GitHubOAuthController(
            client: GitHubOAuthClient(transport: MockHTTPTransport { req, _ in
                Self.jsonResponse(url: req.url!, body: "{}")
            }),
            accountStore: accountStore,
            defaults: defaults,
            bundle: Bundle(for: Self.self),
            environment: [:]
        )
        let remoteController = ProjectRemoteBackupController(githubOAuth: oauthController)

        let view = RemoteBackupContentView(
            session: session,
            requests: nil,
            controller: remoteController,
            theme: .light
        )
        XCTAssertNotNil(view.body)
        let loads = await accountStore.loadCallCount
        XCTAssertEqual(loads, 0)
    }

    @MainActor
    func testSaveRemoteConfigDirectlyPreservesAuthMethod() async throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ProjectStore(root: root)
        let session = ProjectSession(store: store, defaults: defaults, autosaveDelay: .seconds(3600))
        let doc = WritingDocument(id: WritingDocumentID(), title: "1장", body: "본문\n", kind: .manuscript)
        let project = WritingProject(
            id: WritingProjectID(),
            title: "AuthMethod Save Test",
            mode: .fiction,
            documents: [doc]
        )
        try await session.saveAndActivate(project)

        let credStore = InMemoryProjectCredentialStore()
        let draft = ProjectGitRemoteConfig(
            remoteURL: "https://github.com/author7/direct-save.git",
            branch: "main",
            username: "author7",
            autoBackupPolicy: .every10Minutes,
            authMethod: .oauth
        )
        let saved = try await ManuscriptVersionActions.saveRemoteConfig(
            draft,
            token: "gho_direct_token",
            session: session,
            credentialStore: credStore
        )
        XCTAssertEqual(saved.authMethod, .oauth)
        let reloaded = ManuscriptVersionActions.loadRemoteConfig(in: session.activeProject?.userData ?? [:])
        XCTAssertEqual(reloaded?.authMethod, .oauth)

        // connectAndSave without a new token preserves existing `.oauth` authMethod and username
        let smartHTTPTransport = MockHTTPTransport { request, _ in
            var payload = Data()
            let header = "# service=git-receive-pack\n"
            payload.append(Data(String(format: "%04x", header.utf8.count + 4).utf8))
            payload.append(Data(header.utf8))
            payload.append(Data("0000".utf8))
            let caps = "0000000000000000000000000000000000000000 capabilities^{}\0report-status side-band-64k\n"
            payload.append(Data(String(format: "%04x", caps.utf8.count + 4).utf8))
            payload.append(Data(caps.utf8))
            payload.append(Data("0000".utf8))
            return (
                payload,
                HTTPURLResponse(
                    url: request.url!,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/x-git-receive-pack-advertisement"]
                )!
            )
        }
        let oauthController = GitHubOAuthController(
            client: GitHubOAuthClient(transport: smartHTTPTransport),
            accountStore: InMemoryGitHubAccountStore(),
            defaults: defaults,
            bundle: Bundle(for: Self.self),
            environment: [:]
        )
        let backupController = ProjectRemoteBackupController(githubOAuth: oauthController)
        let repo = GitHubRepositorySummary(
            id: 77,
            name: "direct-save",
            fullName: "author7/direct-save",
            cloneURL: "https://github.com/author7/direct-save.git",
            defaultBranch: "main",
            isPrivate: true,
            canPush: true
        )
        _ = try await backupController.connectWithGitHubOAuth(
            repository: repo,
            branch: "main",
            accessToken: "gho_direct_token",
            username: "author7",
            autoBackupPolicy: .every10Minutes,
            session: session,
            verifyConnection: false,
            credentialStore: credStore
        )

        _ = try await backupController.connectAndSave(
            remoteURL: "https://github.com/author7/direct-save.git",
            branch: "drafts",
            token: nil,
            autoBackupPolicy: .every10Minutes,
            session: session,
            credentialStore: credStore,
            transport: smartHTTPTransport
        )
        XCTAssertEqual(backupController.config?.branch, "drafts")
        XCTAssertEqual(backupController.config?.authMethod, .oauth)
        XCTAssertEqual(backupController.config?.username, "author7")

        // Replacing with an explicit PAT switches authMethod to `.personalAccessToken`
        _ = try await backupController.connectAndSave(
            remoteURL: "https://github.com/author7/direct-save.git",
            branch: "drafts",
            token: "ghp_manual_replacement_token",
            autoBackupPolicy: .every10Minutes,
            session: session,
            credentialStore: credStore,
            transport: smartHTTPTransport
        )
        XCTAssertEqual(backupController.config?.authMethod, .personalAccessToken)
        XCTAssertEqual(backupController.config?.username, "x-access-token")
    }

    @MainActor
    func testRestartingAuthorizationWhilePendingDoesNotClobberNewFlow() async {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        final class FlowState: @unchecked Sendable {
            private let lock = NSLock()
            var deviceRequests = 0
            var sleepCalls = 0
            var firstRelease: CheckedContinuation<Void, Never>?
            var secondRelease: CheckedContinuation<Void, Never>?

            func nextDeviceRequest() -> Int {
                lock.withLock {
                    deviceRequests += 1
                    return deviceRequests
                }
            }

            func nextSleepCall() -> Int {
                lock.withLock {
                    sleepCalls += 1
                    return sleepCalls
                }
            }
        }

        let state = FlowState()
        let firstSuspended = XCTestExpectation(description: "first authorization suspended in poll sleep")
        let secondSuspended = XCTestExpectation(description: "second authorization suspended in poll sleep")

        let transport = MockHTTPTransport { request, _ in
            let url = request.url!
            switch url.path {
            case "/login/device/code":
                let n = state.nextDeviceRequest()
                let code = n == 1 ? "FIRST-1111" : "SECOND-2222"
                let deviceCode = n == 1 ? "dev_first" : "dev_second"
                return Self.jsonResponse(url: url, body: """
                {
                  "device_code": "\(deviceCode)",
                  "user_code": "\(code)",
                  "verification_uri": "https://github.com/login/device",
                  "expires_in": 900,
                  "interval": 5
                }
                """)
            case "/login/oauth/access_token":
                let body = request.httpBody.flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
                if body.contains("dev_second"), state.nextSleepCall() >= 2 {
                    return Self.jsonResponse(url: url, body: """
                    {"access_token":"gho_second_wins","token_type":"bearer","scope":"repo"}
                    """)
                }
                return Self.jsonResponse(url: url, body: #"{"error":"authorization_pending"}"#)
            case "/user":
                return Self.jsonResponse(url: url, body: #"{"id": 88, "login": "secondAuthor"}"#)
            case "/user/repos":
                return Self.jsonResponse(url: url, body: "[]")
            default:
                return Self.jsonResponse(url: url, statusCode: 404, body: "{}")
            }
        }

        final class SleepCounter: @unchecked Sendable {
            private let lock = NSLock()
            private var n = 0
            func next() -> Int {
                lock.withLock { n += 1
                    return n
                }
            }
        }
        let sleepCounter = SleepCounter()

        let oauthController = GitHubOAuthController(
            client: GitHubOAuthClient(transport: transport),
            accountStore: InMemoryGitHubAccountStore(),
            defaults: defaults,
            bundle: Bundle(for: Self.self),
            environment: [GitHubOAuthConfiguration.environmentClientIDKey: "Ov23liRaceTest"],
            sleep: { _ in
                let idx = sleepCounter.next()
                if idx == 1 {
                    firstSuspended.fulfill()
                    // Stay suspended until cancelled by second startBrowserAuthorization()
                    try await Task.sleep(for: .seconds(30))
                } else {
                    secondSuspended.fulfill()
                    // Keep second flow alive while first task's cancellation catch runs
                    try await Task.sleep(for: .milliseconds(120))
                }
            }
        )

        let firstTask = oauthController.startBrowserAuthorization(openURL: { _ in }, copyToClipboard: { _ in })
        await fulfillment(of: [firstSuspended], timeout: 2.0)

        // Restart authorization while first flow is pending.
        let secondTask = oauthController.startBrowserAuthorization(openURL: { _ in }, copyToClipboard: { _ in })
        await fulfillment(of: [secondSuspended], timeout: 2.0)

        // Wait for cancelled first task to finish its cleanup/catch path while second flow is active!
        await firstTask.value

        // Cancelled first task MUST NOT clobber second flow's state to `.signedOut`.
        if case .awaitingAuthorization(let activeCode) = oauthController.state {
            XCTAssertEqual(activeCode.userCode, "SECOND-2222")
        } else {
            XCTFail("Cancelled stale flow clobbered active flow state: \(oauthController.state)")
        }

        await secondTask.value
        guard case .signedIn(let user, _) = oauthController.state else {
            return XCTFail("Expected second flow to reach signedIn, got \(oauthController.state)")
        }
        XCTAssertEqual(user.login, "secondAuthor")
        XCTAssertNil(oauthController.lastErrorMessage)
    }

    @MainActor
    func testBrowserAuthorizationPrefersVerificationURICompleteWhenProvided() async {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let completeURL = "https://github.com/login/device?user_code=COMP-5678"
        let transport = MockHTTPTransport { request, _ in
            let url = request.url!
            switch url.path {
            case "/login/device/code":
                return Self.jsonResponse(url: url, body: """
                {
                  "device_code": "dev_complete_1",
                  "user_code": "COMP-5678",
                  "verification_uri": "https://github.com/login/device",
                  "verification_uri_complete": "\(completeURL)",
                  "expires_in": 900,
                  "interval": 5
                }
                """)
            case "/login/oauth/access_token":
                return Self.jsonResponse(url: url, body: """
                {"access_token":"gho_complete_tok","token_type":"bearer","scope":"repo"}
                """)
            case "/user":
                return Self.jsonResponse(url: url, body: #"{"id": 12, "login": "completeUser"}"#)
            case "/user/repos":
                return Self.jsonResponse(url: url, body: "[]")
            default:
                return Self.jsonResponse(url: url, statusCode: 404, body: "{}")
            }
        }

        let oauthController = GitHubOAuthController(
            client: GitHubOAuthClient(transport: transport),
            accountStore: InMemoryGitHubAccountStore(),
            defaults: defaults,
            bundle: Bundle(for: Self.self),
            environment: [GitHubOAuthConfiguration.environmentClientIDKey: "Ov23liComplete"],
            sleep: { _ in }
        )

        var openedURLs: [URL] = []
        let task = oauthController.startBrowserAuthorization(
            openURL: { openedURLs.append($0) },
            copyToClipboard: { _ in }
        )
        await task.value

        XCTAssertEqual(openedURLs.map(\.absoluteString), [completeURL])
    }
}
