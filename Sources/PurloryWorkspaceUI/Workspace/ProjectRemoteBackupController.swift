import Foundation
import Observation
import os
import PurloryFoundation
import PurloryStorage

/// Coordinates project-scoped remote Git backup status, one-click backup,
/// actionable divergence conflicts, and optional background auto-backup.
@Observable
@MainActor
final class ProjectRemoteBackupController {
    struct DivergedConflict: Equatable, Sendable {
        let branch: String
        let remoteSHA: String
        let webURL: URL?
        let suggestedBackupBranch: String
    }

    let githubOAuth: GitHubOAuthController

    private(set) var config: ProjectGitRemoteConfig?
    private(set) var hasStoredToken = false
    private(set) var isSyncing = false
    private(set) var lastStatusMessage: String?
    private(set) var lastErrorMessage: String?
    private(set) var divergedConflict: DivergedConflict?

    @ObservationIgnored private var observedProjectID: WritingProjectID?
    @ObservationIgnored private var configProjectID: WritingProjectID?
    @ObservationIgnored private var configActivationEpoch: UInt64?
    @ObservationIgnored private var autoBackupTask: Task<Void, Never>?
    @ObservationIgnored private var tokenCheckTask: Task<Void, Never>?
    @ObservationIgnored private weak var boundSession: ProjectSession?
    @ObservationIgnored private weak var boundRequests: ProjectEditorRequests?

    init(githubOAuth: GitHubOAuthController = GitHubOAuthController()) {
        self.githubOAuth = githubOAuth
    }

    var isConfigured: Bool {
        config != nil && hasStoredToken
    }

    var shortRepositoryName: String {
        config?.shortRepositoryName ?? "원격 저장소"
    }

    var displayRepositoryName: String {
        config?.displayRepositoryName ?? ""
    }

    func bind(session: ProjectSession, requests: ProjectEditorRequests) {
        boundSession = session
        boundRequests = requests
        refresh(session: session)
    }

    func refresh(session: ProjectSession) {
        guard let project = session.projectPresentation else {
            observedProjectID = nil
            configProjectID = nil
            configActivationEpoch = nil
            config = nil
            hasStoredToken = false
            divergedConflict = nil
            stopAutoBackup()
            return
        }
        let projectChanged = observedProjectID != project.id
        observedProjectID = project.id
        let loaded = ManuscriptVersionActions.loadRemoteConfig(in: project.userData)
        config = loaded
        configProjectID = loaded == nil ? nil : project.id
        configActivationEpoch = loaded == nil ? nil : session.activationEpoch
        if projectChanged {
            divergedConflict = nil
            lastStatusMessage = nil
            lastErrorMessage = nil
        }

        let projectID = project.id
        let expectedEpoch = session.activationEpoch
        tokenCheckTask?.cancel()
        if projectChanged {
            hasStoredToken = false
        }
        guard loaded != nil else {
            hasStoredToken = false
            stopAutoBackup()
            return
        }
        tokenCheckTask = Task { @MainActor [weak self, weak session] in
            let stored = await ManuscriptVersionActions.hasRemoteToken(for: projectID)
            guard !Task.isCancelled,
                  let self,
                  self.observedProjectID == projectID,
                  self.configProjectID == projectID,
                  self.configActivationEpoch == expectedEpoch,
                  session?.activeProject?.id == projectID,
                  session?.activationEpoch == expectedEpoch
            else { return }
            self.hasStoredToken = stored
            self.rescheduleAutoBackup()
        }
    }

    func stopAutoBackup() {
        autoBackupTask?.cancel()
        autoBackupTask = nil
    }

    func clearTransientFeedback() {
        lastErrorMessage = nil
    }

    func clearConflict() {
        divergedConflict = nil
    }

    func connectAndSave(
        remoteURL: String,
        branch: String,
        token: String?,
        autoBackupPolicy: ProjectGitAutoBackupPolicy,
        allowPublicRepository: Bool = false,
        session: ProjectSession,
        credentialStore: any ProjectGitCredentialStore = KeychainGitCredentialStore(),
        transport: any ProjectGitHTTPTransport = URLSessionGitHTTPTransport()
    ) async throws -> ProjectGitRemoteConnectionStatus {
        guard let targetProjectID = session.activeProject?.id else {
            throw ProjectSessionError.staleRuntime
        }
        let targetEpoch = session.activationEpoch
        let hasNewToken = token?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        let resolvedAuthMethod: ProjectGitAuthMethod = hasNewToken
            ? .personalAccessToken
            : (config?.authMethod ?? .personalAccessToken)
        let resolvedUsername: String = hasNewToken
            ? "x-access-token"
            : (config?.username ?? "x-access-token")
        let draft = ProjectGitRemoteConfig(
            remoteURL: remoteURL,
            branch: branch,
            username: resolvedUsername,
            autoBackupPolicy: autoBackupPolicy,
            authMethod: resolvedAuthMethod
        )
        let validated = try draft.validated()
        isSyncing = true
        lastErrorMessage = nil
        lastStatusMessage = nil
        defer { isSyncing = false }

        if !allowPublicRepository {
            let resolvedToken: String?
            if let token, !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                resolvedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                resolvedToken = try? await credentialStore.loadCredentials(for: targetProjectID)?.token
                guard session.activeProject?.id == targetProjectID,
                      session.activationEpoch == targetEpoch else {
                    throw ProjectSessionError.staleRuntime
                }
            }
            try await Self.guardAgainstUnconfirmedPublicGitHubRepository(
                validated: validated,
                token: resolvedToken,
                transport: transport
            )
            guard session.activeProject?.id == targetProjectID,
                  session.activationEpoch == targetEpoch else {
                throw ProjectSessionError.staleRuntime
            }
        }

        let status = try await ManuscriptVersionActions.testRemoteConnection(
            config: draft,
            token: token,
            expectedProjectID: targetProjectID,
            expectedActivationEpoch: targetEpoch,
            session: session,
            credentialStore: credentialStore,
            transport: transport
        )
        guard session.activeProject?.id == targetProjectID,
              session.activationEpoch == targetEpoch else {
            throw ProjectSessionError.staleRuntime
        }
        let saved = try await ManuscriptVersionActions.saveRemoteConfig(
            draft,
            token: token,
            expectedProjectID: targetProjectID,
            expectedActivationEpoch: targetEpoch,
            session: session,
            credentialStore: credentialStore
        )
        let storedToken = await ManuscriptVersionActions.hasRemoteToken(
            for: targetProjectID,
            credentialStore: credentialStore
        )
        guard session.activeProject?.id == targetProjectID,
              session.activationEpoch == targetEpoch else {
            throw ProjectSessionError.staleRuntime
        }
        config = saved
        configProjectID = targetProjectID
        configActivationEpoch = targetEpoch
        divergedConflict = nil
        observedProjectID = targetProjectID
        hasStoredToken = storedToken
        lastStatusMessage = status.isEmptyRepository
            ? "원격 저장소에 연결되었습니다."
            : "원격 저장소에 연결되었습니다 (\(status.branch))."
        rescheduleAutoBackup()
        return status
    }

    @discardableResult
    func connectWithGitHubOAuth(
        repository: GitHubRepositorySummary,
        branch: String? = nil,
        accessToken: String,
        username: String,
        autoBackupPolicy: ProjectGitAutoBackupPolicy = .manual,
        allowPublicRepository: Bool = false,
        session: ProjectSession,
        verifyConnection: Bool = true,
        credentialStore: any ProjectGitCredentialStore = KeychainGitCredentialStore(),
        transport: any ProjectGitHTTPTransport = URLSessionGitHTTPTransport()
    ) async throws -> ProjectGitRemoteConfig {
        guard let targetProjectID = session.activeProject?.id else {
            throw ProjectSessionError.staleRuntime
        }
        let targetEpoch = session.activationEpoch
        guard repository.isPrivate || allowPublicRepository else {
            throw ProjectGitRemoteError.publicRepositoryConfirmationRequired(repository.fullName)
        }
        let trimmedToken = accessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else {
            throw ProjectGitRemoteError.missingCredentials
        }
        let resolvedBranch: String = {
            if let branch {
                let trimmed = branch.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
            let repoBranch = repository.defaultBranch.trimmingCharacters(in: .whitespacesAndNewlines)
            return repoBranch.isEmpty ? "main" : repoBranch
        }()
        let trimmedUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let draft = ProjectGitRemoteConfig(
            remoteURL: repository.cloneURL,
            branch: resolvedBranch,
            username: trimmedUsername.isEmpty ? "x-access-token" : trimmedUsername,
            autoBackupPolicy: autoBackupPolicy,
            authMethod: .oauth
        )
        _ = try draft.validated()

        isSyncing = true
        lastErrorMessage = nil
        lastStatusMessage = nil
        defer { isSyncing = false }

        if verifyConnection {
            _ = try await ManuscriptVersionActions.testRemoteConnection(
                config: draft,
                token: trimmedToken,
                expectedProjectID: targetProjectID,
                expectedActivationEpoch: targetEpoch,
                session: session,
                credentialStore: credentialStore,
                transport: transport
            )
            guard session.activeProject?.id == targetProjectID,
                  session.activationEpoch == targetEpoch else {
                throw ProjectSessionError.staleRuntime
            }
        }

        let saved = try await ManuscriptVersionActions.saveRemoteConfig(
            draft,
            token: trimmedToken,
            expectedProjectID: targetProjectID,
            expectedActivationEpoch: targetEpoch,
            session: session,
            credentialStore: credentialStore
        )
        let storedToken = await ManuscriptVersionActions.hasRemoteToken(
            for: targetProjectID,
            credentialStore: credentialStore
        )
        guard session.activeProject?.id == targetProjectID,
              session.activationEpoch == targetEpoch else {
            throw ProjectSessionError.staleRuntime
        }
        config = saved
        configProjectID = targetProjectID
        configActivationEpoch = targetEpoch
        divergedConflict = nil
        observedProjectID = targetProjectID
        hasStoredToken = storedToken
        lastStatusMessage = "GitHub 저장소(\(repository.fullName))에 연결되었습니다 (\(saved.branch))."
        rescheduleAutoBackup()
        return saved
    }

    func updateAutoBackupPolicy(
        _ policy: ProjectGitAutoBackupPolicy,
        session: ProjectSession,
        credentialStore: any ProjectGitCredentialStore = KeychainGitCredentialStore()
    ) async {
        guard let activeProject = session.activeProject else { return }
        let targetProjectID = activeProject.id
        let targetEpoch = session.activationEpoch
        let ownerChanged = configProjectID != targetProjectID || configActivationEpoch != targetEpoch
        var current: ProjectGitRemoteConfig?
        if !ownerChanged, let cached = config {
            current = cached
        } else {
            // Reset stale owner state immediately so badges/scheduling from a prior project never linger.
            tokenCheckTask?.cancel()
            stopAutoBackup()
            observedProjectID = targetProjectID
            configProjectID = targetProjectID
            configActivationEpoch = targetEpoch
            config = nil
            hasStoredToken = false
            divergedConflict = nil
            current = ManuscriptVersionActions.loadRemoteConfig(in: activeProject.userData)
        }
        guard var resolvedConfig = current else {
            lastErrorMessage = ProjectSessionError.staleRuntime.localizedDescription
            return
        }
        resolvedConfig.autoBackupPolicy = policy
        do {
            let saved = try await ManuscriptVersionActions.saveRemoteConfig(
                resolvedConfig,
                token: nil,
                expectedProjectID: targetProjectID,
                expectedActivationEpoch: targetEpoch,
                session: session,
                credentialStore: credentialStore
            )
            let storedToken = await ManuscriptVersionActions.hasRemoteToken(
                for: targetProjectID,
                credentialStore: credentialStore
            )
            guard session.activeProject?.id == targetProjectID,
                  session.activationEpoch == targetEpoch else { return }
            config = saved
            configProjectID = targetProjectID
            configActivationEpoch = targetEpoch
            observedProjectID = targetProjectID
            hasStoredToken = storedToken
            rescheduleAutoBackup()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func disconnect(session: ProjectSession) async {
        stopAutoBackup()
        isSyncing = true
        defer { isSyncing = false }
        do {
            try await ManuscriptVersionActions.disconnectRemote(session: session)
            config = nil
            configProjectID = nil
            configActivationEpoch = nil
            hasStoredToken = false
            divergedConflict = nil
            lastStatusMessage = "원격 저장소 연결을 해제했습니다."
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    @discardableResult
    func backupNow(
        message: String = "",
        conflictPolicy: ProjectGitPushConflictPolicy = .failIfDiverged,
        session: ProjectSession,
        requests: ProjectEditorRequests,
        credentialStore: any ProjectGitCredentialStore = KeychainGitCredentialStore(),
        transport: any ProjectGitHTTPTransport = URLSessionGitHTTPTransport(),
        onToast: ((String) -> Void)? = nil
    ) async -> ProjectGitPushResult? {
        guard !isSyncing else { return nil }
        isSyncing = true
        lastErrorMessage = nil
        defer { isSyncing = false }

        do {
            let result = try await ManuscriptVersionActions.pushToRemote(
                message: message,
                conflictPolicy: conflictPolicy,
                session: session,
                requests: requests,
                credentialStore: credentialStore,
                transport: transport
            )
            divergedConflict = nil
            refresh(session: session)
            switch result {
            case .pushed(let sha, let count, let branch):
                let summary = "원고 \(count)편을 ‘\(branch)’에 백업했습니다 (\(sha.prefix(7)))"
                lastStatusMessage = summary
                onToast?(summary)
            case .alreadyUpToDate(let sha, _):
                let summary = "이미 최신 상태로 백업되어 있습니다 (\(sha.prefix(7)))"
                lastStatusMessage = summary
                onToast?(summary)
            }
            return result
        } catch let error as ProjectGitRemoteError {
            if case .remoteDiverged(let branch, let remoteSHA) = error {
                divergedConflict = DivergedConflict(
                    branch: branch,
                    remoteSHA: remoteSHA,
                    webURL: config?.webURL,
                    suggestedBackupBranch: ProjectGitRemoteConfig.suggestedBackupBranchName()
                )
                lastErrorMessage = nil
                onToast?("원격 ‘\(branch)’ 브랜치에 다른 기록이 있어 확인이 필요합니다")
            } else {
                lastErrorMessage = error.localizedDescription
                onToast?(error.localizedDescription)
            }
            return nil
        } catch {
            lastErrorMessage = error.localizedDescription
            onToast?(error.localizedDescription)
            return nil
        }
    }

    package func shouldBackupOnClose(session: ProjectSession) -> Bool {
        guard let project = session.activeProject,
              let config = ManuscriptVersionActions.loadRemoteConfig(in: project.userData)
        else { return false }
        return config.autoBackupPolicy == .onClose
    }

    package func performBoundedCloseBackup(
        session: ProjectSession,
        requests: ProjectEditorRequests,
        timeout: Duration = .seconds(3),
        credentialStore: any ProjectGitCredentialStore = KeychainGitCredentialStore(),
        transport: any ProjectGitHTTPTransport = URLSessionGitHTTPTransport()
    ) async {
        guard shouldBackupOnClose(session: session),
              let project = session.activeProject,
              let config = ManuscriptVersionActions.loadRemoteConfig(in: project.userData),
              (try? config.validated()) != nil
        else { return }

        stopAutoBackup()
        if session.savePhase != .saved && !session.isTransitioning {
            try? await session.saveNow()
        }

        let projectID = project.id
        let persistence = session.activePersistence

        // Enforce a strict wall-clock bound even when the underlying transport ignores Task
        // cancellation: `withTaskGroup` awaits all children after `cancelAll()`, whereas a
        // resume-once continuation returns immediately when the timeout fires.
        let settled = OSAllocatedUnfairLock(initialState: false)
        let pushTaskHolder = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
        let timeoutTaskHolder = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
        defer {
            pushTaskHolder.withLock { $0 }?.cancel()
            timeoutTaskHolder.withLock { $0 }?.cancel()
        }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumeOnce: @Sendable () -> Void = {
                let shouldResume = settled.withLock { done -> Bool in
                    if done { return false }
                    done = true
                    return true
                }
                if shouldResume {
                    continuation.resume()
                }
            }

            let pushTask = Task.detached(priority: .userInitiated) {
                defer { resumeOnce() }
                guard let credentials = try? await credentialStore.loadCredentials(for: projectID),
                      !credentials.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                else { return }
                _ = try? await persistence.pushToGitRemote(
                    projectID: projectID,
                    config: config,
                    credentials: credentials,
                    message: "종료 시 자동 백업",
                    conflictPolicy: .failIfDiverged,
                    transport: transport
                )
            }
            pushTaskHolder.withLock { $0 = pushTask }

            let timeoutTask = Task.detached(priority: .userInitiated) {
                try? await Task.sleep(for: timeout)
                pushTask.cancel()
                resumeOnce()
            }
            timeoutTaskHolder.withLock { $0 = timeoutTask }
        }
    }

    private struct GitHubRepositoryVisibilityResponse: Decodable {
        let isPrivate: Bool
        let fullName: String?

        private enum CodingKeys: String, CodingKey {
            case isPrivate = "private"
            case fullName = "full_name"
        }
    }

    private static func guardAgainstUnconfirmedPublicGitHubRepository(
        validated: ValidatedProjectGitRemoteConfig,
        token: String?,
        transport: any ProjectGitHTTPTransport
    ) async throws {
        guard validated.baseURL.host?.lowercased() == "github.com" else { return }
        let segments = validated.baseURL.path.split(separator: "/").map(String.init)
        guard segments.count >= 2 else { return }
        let owner = segments[0]
        var repo = segments[1]
        if repo.hasSuffix(".git") {
            repo = String(repo.dropLast(4))
        }
        guard !owner.isEmpty, !repo.isEmpty,
              let apiURL = URL(string: "https://api.github.com/repos/\(owner)/\(repo)") else {
            return
        }
        var request = URLRequest(url: apiURL)
        request.httpMethod = "GET"
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("Purlory", forHTTPHeaderField: "User-Agent")
        if let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        // Only block when GitHub API explicitly confirms the repository is public (`private == false`).
        // Non-200 responses (e.g. fine-grained git-only PATs or non-GitHub mirrors) proceed to Smart HTTP check.
        guard let (data, response) = try? await transport.send(request),
              response.statusCode == 200,
              let visibility = try? JSONDecoder().decode(GitHubRepositoryVisibilityResponse.self, from: data),
              !visibility.isPrivate else {
            return
        }
        throw ProjectGitRemoteError.publicRepositoryConfirmationRequired(visibility.fullName ?? "\(owner)/\(repo)")
    }

    private func rescheduleAutoBackup() {
        stopAutoBackup()
        guard isConfigured,
              let interval = config?.autoBackupPolicy.intervalSeconds,
              let projectID = observedProjectID
        else { return }

        autoBackupTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled, let self else { break }
                guard self.observedProjectID == projectID,
                      self.isConfigured,
                      !self.isSyncing,
                      self.divergedConflict == nil,
                      let session = self.boundSession,
                      let requests = self.boundRequests,
                      session.isEditorEditable,
                      requests.nativeEditor?.hasMarkedText() != true
                else { continue }
                _ = await self.backupNow(session: session, requests: requests)
            }
        }
    }
}
