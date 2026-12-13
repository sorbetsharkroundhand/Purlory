import Foundation
import Observation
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
        if projectChanged {
            divergedConflict = nil
            lastStatusMessage = nil
            lastErrorMessage = nil
        }

        let projectID = project.id
        tokenCheckTask?.cancel()
        guard loaded != nil else {
            hasStoredToken = false
            stopAutoBackup()
            return
        }
        tokenCheckTask = Task { @MainActor [weak self] in
            let stored = await ManuscriptVersionActions.hasRemoteToken(for: projectID)
            guard !Task.isCancelled, let self, self.observedProjectID == projectID else { return }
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
        session: ProjectSession,
        credentialStore: any ProjectGitCredentialStore = KeychainGitCredentialStore(),
        transport: any ProjectGitHTTPTransport = URLSessionGitHTTPTransport()
    ) async throws -> ProjectGitRemoteConnectionStatus {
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
        isSyncing = true
        lastErrorMessage = nil
        lastStatusMessage = nil
        defer { isSyncing = false }

        let status = try await ManuscriptVersionActions.testRemoteConnection(
            config: draft,
            token: token,
            session: session,
            credentialStore: credentialStore,
            transport: transport
        )
        let saved = try await ManuscriptVersionActions.saveRemoteConfig(
            draft,
            token: token,
            session: session,
            credentialStore: credentialStore
        )
        config = saved
        divergedConflict = nil
        if let projectID = session.activeProject?.id {
            observedProjectID = projectID
            hasStoredToken = await ManuscriptVersionActions.hasRemoteToken(
                for: projectID,
                credentialStore: credentialStore
            )
        }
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
                session: session,
                credentialStore: credentialStore,
                transport: transport
            )
        }

        let saved = try await ManuscriptVersionActions.saveRemoteConfig(
            draft,
            token: trimmedToken,
            session: session,
            credentialStore: credentialStore
        )
        config = saved
        divergedConflict = nil
        if let projectID = session.activeProject?.id {
            observedProjectID = projectID
            hasStoredToken = await ManuscriptVersionActions.hasRemoteToken(
                for: projectID,
                credentialStore: credentialStore
            )
        }
        lastStatusMessage = "GitHub 저장소(\(repository.fullName))에 연결되었습니다 (\(saved.branch))."
        rescheduleAutoBackup()
        return saved
    }

    func updateAutoBackupPolicy(
        _ policy: ProjectGitAutoBackupPolicy,
        session: ProjectSession
    ) async {
        guard var current = config else { return }
        current.autoBackupPolicy = policy
        do {
            let saved = try await ManuscriptVersionActions.saveRemoteConfig(current, token: nil, session: session)
            config = saved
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

        await withTaskGroup(of: Void.self) { group in
            group.addTask {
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
            group.addTask {
                try? await Task.sleep(for: timeout)
            }
            _ = await group.next()
            group.cancelAll()
        }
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
