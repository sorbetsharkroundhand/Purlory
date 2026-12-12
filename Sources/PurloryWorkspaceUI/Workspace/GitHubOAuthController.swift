import AppKit
import Foundation
import Observation
import PurloryStorage

/// MainActor state machine for zero-secret GitHub OAuth Device Flow sign-in
/// and repository discovery/creation. Performs ZERO network or Keychain work in `init()`.
@Observable
@MainActor
final class GitHubOAuthController {
    enum State: Equatable, Sendable {
        case signedOut
        case requestingCode
        case awaitingAuthorization(GitHubDeviceCodeResponse)
        case signedIn(user: GitHubAuthenticatedUser, repositories: [GitHubRepositorySummary])
    }

    static let signedInMarkerDefaultsKey = "purlory.github.hasSignedInAccount"

    private(set) var state: State = .signedOut
    private(set) var isLoadingRepositories = false
    private(set) var isCreatingRepository = false
    private(set) var lastErrorMessage: String?
    private(set) var customClientID: String

    @ObservationIgnored private let client: GitHubOAuthClient
    @ObservationIgnored private let accountStore: any GitHubAccountStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let bundle: Bundle
    @ObservationIgnored private let environment: [String: String]
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var authorizationTask: Task<Void, Never>?
    @ObservationIgnored private var authGeneration: UInt64 = 0
    @ObservationIgnored private var didAttemptRestore = false

    init(
        client: GitHubOAuthClient = GitHubOAuthClient(),
        accountStore: any GitHubAccountStore = KeychainGitHubAccountStore(),
        defaults: UserDefaults = .standard,
        bundle: Bundle = .main,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.client = client
        self.accountStore = accountStore
        self.defaults = defaults
        self.bundle = bundle
        self.environment = environment
        self.sleep = sleep
        self.now = now
        self.customClientID = defaults.string(forKey: GitHubOAuthConfiguration.userDefaultsClientIDKey) ?? ""
    }

    var resolvedClientID: String? {
        // Touch `customClientID` so `@Observable` views refresh when user saves/clears it.
        let _ = customClientID
        return GitHubOAuthConfiguration.resolveClientID(
            explicit: nil,
            environment: environment,
            bundle: bundle,
            defaults: defaults
        )
    }

    var hasConfiguredClientID: Bool {
        resolvedClientID != nil
    }

    var isUsingCustomClientIDOnly: Bool {
        let envID = environment[GitHubOAuthConfiguration.environmentClientIDKey]?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let bundleID = (bundle.object(forInfoDictionaryKey: GitHubOAuthConfiguration.infoPlistClientIDKey) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return envID.isEmpty
            && bundleID.isEmpty
            && !customClientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @discardableResult
    func saveCustomClientID(_ raw: String) -> Bool {
        do {
            try GitHubOAuthConfiguration.saveCustomClientID(raw, to: defaults)
            customClientID = defaults.string(forKey: GitHubOAuthConfiguration.userDefaultsClientIDKey) ?? ""
            lastErrorMessage = nil
            return true
        } catch {
            lastErrorMessage = error.localizedDescription
            return false
        }
    }

    func clearError() {
        lastErrorMessage = nil
    }

    /// Lazily restores an existing signed-in GitHub account only when the user has previously
    /// completed GitHub OAuth sign-in on this Mac, avoiding unprompted Keychain access.
    func restoreSavedAccountIfNeeded() async {
        guard state == .signedOut, !didAttemptRestore else { return }
        guard defaults.bool(forKey: Self.signedInMarkerDefaultsKey) else { return }
        didAttemptRestore = true
        let generation = authGeneration

        guard let saved = try? await accountStore.loadAccount(),
              !saved.accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            guard authGeneration == generation else { return }
            defaults.set(false, forKey: Self.signedInMarkerDefaultsKey)
            return
        }
        guard authGeneration == generation else { return }

        isLoadingRepositories = true
        lastErrorMessage = nil
        defer {
            if authGeneration == generation {
                isLoadingRepositories = false
            }
        }

        do {
            let user = try await client.fetchAuthenticatedUser(accessToken: saved.accessToken)
            guard authGeneration == generation else { return }
            let repos = try await client.listWritableRepositories(accessToken: saved.accessToken)
            guard authGeneration == generation else { return }
            state = .signedIn(user: user, repositories: repos)
        } catch let error as GitHubOAuthError where error == .unauthorized || error == .authorizationDenied {
            guard authGeneration == generation else { return }
            try? await accountStore.deleteAccount()
            guard authGeneration == generation else { return }
            defaults.set(false, forKey: Self.signedInMarkerDefaultsKey)
            state = .signedOut
            lastErrorMessage = error.localizedDescription
        } catch {
            guard authGeneration == generation else { return }
            // Preserve offline signed-in state with cached login so the user can retry without re-authorizing.
            let fallbackUser = GitHubAuthenticatedUser(
                id: 0,
                login: saved.login,
                name: saved.displayName,
                avatarURL: nil
            )
            state = .signedIn(user: fallbackUser, repositories: [])
            lastErrorMessage = error.localizedDescription
        }
    }

    @discardableResult
    func startBrowserAuthorization(
        openURL: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) },
        copyToClipboard: @escaping @MainActor (String) -> Void = { code in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(code, forType: .string)
        }
    ) -> Task<Void, Never> {
        authGeneration &+= 1
        let generation = authGeneration
        authorizationTask?.cancel()
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runBrowserAuthorization(
                generation: generation,
                openURL: openURL,
                copyToClipboard: copyToClipboard
            )
        }
        authorizationTask = task
        return task
    }

    func cancelAuthorization() {
        authGeneration &+= 1
        authorizationTask?.cancel()
        authorizationTask = nil
        switch state {
        case .requestingCode, .awaitingAuthorization:
            state = .signedOut
        case .signedOut, .signedIn:
            break
        }
        lastErrorMessage = nil
    }

    func refreshRepositories() async {
        guard case .signedIn(let user, _) = state else { return }
        guard let credentials = await currentAccessToken() else {
            lastErrorMessage = GitHubOAuthError.unauthorized.localizedDescription
            state = .signedOut
            return
        }
        isLoadingRepositories = true
        lastErrorMessage = nil
        defer { isLoadingRepositories = false }

        do {
            let repos = try await client.listWritableRepositories(accessToken: credentials.token)
            state = .signedIn(user: user, repositories: repos)
        } catch let error as GitHubOAuthError where error == .unauthorized {
            await signOut()
            lastErrorMessage = error.localizedDescription
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func createPrivateRepository(
        name: String,
        description: String = ""
    ) async throws -> GitHubRepositorySummary {
        guard case .signedIn(let user, var repositories) = state,
              let credentials = await currentAccessToken()
        else {
            throw GitHubOAuthError.unauthorized
        }

        isCreatingRepository = true
        lastErrorMessage = nil
        defer { isCreatingRepository = false }

        do {
            let created = try await client.createPrivateRepository(
                accessToken: credentials.token,
                name: name,
                description: description,
                autoInit: false
            )
            repositories.removeAll { $0.id == created.id }
            repositories.insert(created, at: 0)
            state = .signedIn(user: user, repositories: repositories)
            return created
        } catch {
            lastErrorMessage = error.localizedDescription
            throw error
        }
    }

    func signOut() async {
        authGeneration &+= 1
        authorizationTask?.cancel()
        authorizationTask = nil
        try? await accountStore.deleteAccount()
        defaults.set(false, forKey: Self.signedInMarkerDefaultsKey)
        didAttemptRestore = false
        state = .signedOut
        lastErrorMessage = nil
    }

    func currentAccessToken() async -> (login: String, token: String)? {
        guard defaults.bool(forKey: Self.signedInMarkerDefaultsKey) else { return nil }
        guard let session = try? await accountStore.loadAccount() else { return nil }
        let trimmed = session.accessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return (login: session.login, token: trimmed)
    }

    // MARK: - Private Flow

    private func runBrowserAuthorization(
        generation: UInt64,
        openURL: @MainActor (URL) -> Void,
        copyToClipboard: @MainActor (String) -> Void
    ) async {
        guard authGeneration == generation else { return }

        let config: GitHubOAuthConfiguration
        do {
            config = try GitHubOAuthConfiguration.resolve(
                environment: environment,
                bundle: bundle,
                defaults: defaults
            )
        } catch {
            guard authGeneration == generation else { return }
            lastErrorMessage = error.localizedDescription
            state = .signedOut
            authorizationTask = nil
            return
        }

        state = .requestingCode
        lastErrorMessage = nil

        do {
            let deviceCode = try await client.requestDeviceCode(
                clientID: config.clientID,
                scope: config.scope
            )
            try Task.checkCancellation()
            guard authGeneration == generation else { return }

            copyToClipboard(deviceCode.userCode)
            openURL(deviceCode.verificationURIComplete ?? deviceCode.verificationURI)
            state = .awaitingAuthorization(deviceCode)

            let tokenResponse = try await client.pollAccessToken(
                clientID: config.clientID,
                deviceCode: deviceCode.deviceCode,
                interval: deviceCode.interval,
                expiresAt: deviceCode.expiresAt,
                sleep: sleep
            )
            try Task.checkCancellation()
            guard authGeneration == generation else { return }

            isLoadingRepositories = true
            defer {
                if authGeneration == generation {
                    isLoadingRepositories = false
                }
            }

            let user = try await client.fetchAuthenticatedUser(accessToken: tokenResponse.accessToken)
            guard authGeneration == generation else { return }
            let repos = try await client.listWritableRepositories(accessToken: tokenResponse.accessToken)
            try Task.checkCancellation()
            guard authGeneration == generation else { return }

            let session = GitHubAccountSession(
                login: user.login,
                displayName: user.name,
                accessToken: tokenResponse.accessToken,
                refreshToken: tokenResponse.refreshToken,
                expiresAt: tokenResponse.expiresIn.map { now().addingTimeInterval(TimeInterval($0)) },
                clientID: config.clientID,
                authenticatedAt: now()
            )
            try await accountStore.saveAccount(session)
            guard authGeneration == generation else { return }

            defaults.set(true, forKey: Self.signedInMarkerDefaultsKey)
            didAttemptRestore = true
            state = .signedIn(user: user, repositories: repos)
            authorizationTask = nil
        } catch is CancellationError {
            guard authGeneration == generation else { return }
            if case .requestingCode = state { state = .signedOut }
            if case .awaitingAuthorization = state { state = .signedOut }
            authorizationTask = nil
        } catch GitHubOAuthError.cancelled {
            guard authGeneration == generation else { return }
            state = .signedOut
            lastErrorMessage = nil
            authorizationTask = nil
        } catch {
            guard authGeneration == generation else { return }
            state = .signedOut
            lastErrorMessage = error.localizedDescription
            authorizationTask = nil
        }
    }
}
