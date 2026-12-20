import CryptoKit
import Foundation
import PurloryFoundation
import Security

public enum ProjectGitAutoBackupPolicy: String, Codable, CaseIterable, Equatable, Sendable {
    case manual
    case every10Minutes
    case every30Minutes
    case onClose

    public var intervalSeconds: TimeInterval? {
        switch self {
        case .manual, .onClose: nil
        case .every10Minutes: 600
        case .every30Minutes: 1800
        }
    }
}

public enum ProjectGitPushConflictPolicy: Equatable, Sendable {
    /// Safe default: refuse push if remote branch contains commits missing locally.
    case failIfDiverged
    /// Push to a new branch on remote without touching the diverged branch.
    case createBackupBranch(String)
    /// Explicitly replace the remote branch tip with the current local manuscript snapshot.
    case overwriteRemote
}

public struct ProjectGitRemoteConnectionStatus: Equatable, Sendable {
    public let repositoryName: String
    public let branch: String
    public let existingBranchSHA: String?
    public let isEmptyRepository: Bool
}

public enum ProjectGitAuthMethod: String, Codable, Equatable, Sendable {
    case oauth
    case personalAccessToken
}

/// Non-sensitive remote repository configuration persisted in `project.userData`.
/// Access tokens are never stored here; they live exclusively in `ProjectGitCredentialStore` (Keychain).
public struct ProjectGitRemoteConfig: Codable, Equatable, Sendable {
    public static let userDataKey = "git-remote-config"

    public var remoteURL: String
    public var branch: String
    public var username: String
    public var autoBackupPolicy: ProjectGitAutoBackupPolicy
    public var lastPushedCommitSHA: String?
    public var lastPushedAt: Date?
    public var authMethod: ProjectGitAuthMethod

    public init(
        remoteURL: String,
        branch: String = "main",
        username: String = "x-access-token",
        autoBackupPolicy: ProjectGitAutoBackupPolicy = .manual,
        lastPushedCommitSHA: String? = nil,
        lastPushedAt: Date? = nil,
        authMethod: ProjectGitAuthMethod = .personalAccessToken
    ) {
        self.remoteURL = remoteURL
        self.branch = branch
        self.username = username
        self.autoBackupPolicy = autoBackupPolicy
        self.lastPushedCommitSHA = lastPushedCommitSHA
        self.lastPushedAt = lastPushedAt
        self.authMethod = authMethod
    }

    private enum CodingKeys: String, CodingKey {
        case remoteURL, branch, username, autoBackupPolicy, lastPushedCommitSHA, lastPushedAt, authMethod
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        remoteURL = try container.decode(String.self, forKey: .remoteURL)
        branch = try container.decode(String.self, forKey: .branch)
        username = try container.decodeIfPresent(String.self, forKey: .username) ?? "x-access-token"
        autoBackupPolicy = try container
            .decodeIfPresent(ProjectGitAutoBackupPolicy.self, forKey: .autoBackupPolicy) ?? .manual
        lastPushedCommitSHA = try container.decodeIfPresent(String.self, forKey: .lastPushedCommitSHA)
        lastPushedAt = try container.decodeIfPresent(Date.self, forKey: .lastPushedAt)
        authMethod = try container
            .decodeIfPresent(ProjectGitAuthMethod.self, forKey: .authMethod) ?? .personalAccessToken
    }

    public var displayRepositoryName: String {
        let trimmed = remoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed) else { return trimmed }
        var path = components.path
        while path.hasPrefix("/") {
            path.removeFirst()
        }
        while path.hasSuffix("/") {
            path.removeLast()
        }
        if path.hasSuffix(".git") {
            path = String(path.dropLast(4))
        }
        return path.isEmpty ? (components.host ?? trimmed) : path
    }

    public var shortRepositoryName: String {
        let full = displayRepositoryName
        if let slash = full.lastIndex(of: "/") {
            let tail = String(full[full.index(after: slash)...])
            if !tail.isEmpty { return tail }
        }
        return full
    }

    public var webURL: URL? {
        guard let validated = try? validated() else { return nil }
        var str = validated.normalizedURLString
        if str.hasSuffix(".git") {
            str = String(str.dropLast(4))
        }
        return URL(string: str)
    }

    public static func suggestedBackupBranchName(date: Date = .now) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmm"
        return "purlory-\(formatter.string(from: date))"
    }

    public func validated() throws -> ValidatedProjectGitRemoteConfig {
        let trimmedURL = remoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty,
              let components = URLComponents(string: trimmedURL),
              let scheme = components.scheme?.lowercased()
        else {
            throw ProjectGitRemoteError.invalidRemoteURL
        }
        guard scheme == "https" else {
            throw ProjectGitRemoteError.insecureRemoteURL
        }
        guard components.user == nil && components.password == nil else {
            throw ProjectGitRemoteError.embeddedCredentialsNotAllowed
        }
        guard let host = components.host, !host.isEmpty,
              components.query == nil, components.fragment == nil
        else {
            throw ProjectGitRemoteError.invalidRemoteURL
        }
        let pathSegments = components.path.split(separator: "/")
        guard !pathSegments.isEmpty, !pathSegments.contains("..") else {
            throw ProjectGitRemoteError.invalidRemoteURL
        }

        var normalized = trimmedURL
        while normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        guard let baseURL = URL(string: normalized) else {
            throw ProjectGitRemoteError.invalidRemoteURL
        }

        let trimmedBranch = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        try Self.validateBranchName(trimmedBranch)

        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveUser = trimmedUser.isEmpty ? "x-access-token" : trimmedUser

        return ValidatedProjectGitRemoteConfig(
            normalizedURLString: normalized,
            baseURL: baseURL,
            branch: trimmedBranch,
            username: effectiveUser
        )
    }

    private static func validateBranchName(_ name: String) throws {
        guard !name.isEmpty, name.utf8.count <= 128 else {
            throw ProjectGitRemoteError.invalidBranchName
        }
        if name.hasPrefix("/") || name.hasSuffix("/") || name.hasPrefix(".") || name.hasSuffix(".")
            || name.hasPrefix("-") || name.hasSuffix(".lock") || name.contains("..")
            || name.contains("//") || name.contains("@{") || name == "@" {
            throw ProjectGitRemoteError.invalidBranchName
        }
        let forbidden: Set<UnicodeScalar> = [" ", "\t", "\n", "\r", "~", "^", ":", "?", "*", "[", "\\"]
        for scalar in name.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F || forbidden.contains(scalar) {
                throw ProjectGitRemoteError.invalidBranchName
            }
        }
    }
}

public struct ValidatedProjectGitRemoteConfig: Equatable, Sendable {
    public let normalizedURLString: String
    public let baseURL: URL
    public let branch: String
    public let username: String

    public var fullRefName: String {
        "refs/heads/\(branch)"
    }
}

public struct ProjectGitRemoteCredentials: Equatable, Sendable {
    public let username: String
    public let token: String

    public init(username: String = "x-access-token", token: String) {
        self.username = username
        self.token = token
    }

    public func authorizationHeaderValue() -> String {
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveUser = user.isEmpty ? "x-access-token" : user
        let encoded = Data("\(effectiveUser):\(token)".utf8).base64EncodedString()
        return "Basic \(encoded)"
    }
}

public protocol ProjectGitCredentialStore: Sendable {
    func loadCredentials(for projectID: WritingProjectID) async throws -> ProjectGitRemoteCredentials?
    func saveCredentials(_ credentials: ProjectGitRemoteCredentials, for projectID: WritingProjectID) async throws
    func deleteCredentials(for projectID: WritingProjectID) async throws
}

/// macOS Keychain-backed credential store for App Sandbox compatibility.
public struct KeychainGitCredentialStore: ProjectGitCredentialStore {
    private static let service = "app.purlory.git-remote"

    private struct Payload: Codable {
        let username: String
        let token: String
    }

    public init() {}

    private func accountKey(for projectID: WritingProjectID) -> String {
        "project-\(projectID.rawValue.uuidString.lowercased())"
    }

    public func loadCredentials(for projectID: WritingProjectID) async throws -> ProjectGitRemoteCredentials? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: Self.service,
            kSecAttrAccount: accountKey(for: projectID),
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess, let data = result as? Data else {
            throw ProjectGitRemoteError.keychainError(status)
        }
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        return ProjectGitRemoteCredentials(username: payload.username, token: payload.token)
    }

    public func saveCredentials(
        _ credentials: ProjectGitRemoteCredentials,
        for projectID: WritingProjectID
    ) async throws {
        let trimmedToken = credentials.token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else {
            throw ProjectGitRemoteError.missingCredentials
        }
        let encoded = try JSONEncoder().encode(Payload(username: credentials.username, token: trimmedToken))
        let account = accountKey(for: projectID)
        let baseQuery: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: Self.service,
            kSecAttrAccount: account
        ]
        let attributes: [CFString: Any] = [
            kSecValueData: encoded,
            kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var addQuery = baseQuery
        for (k, v) in attributes {
            addQuery[k] = v
        }

        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus == errSecDuplicateItem {
            let updateStatus = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
            guard updateStatus == errSecSuccess else {
                throw ProjectGitRemoteError.keychainError(updateStatus)
            }
        } else if addStatus != errSecSuccess {
            throw ProjectGitRemoteError.keychainError(addStatus)
        }
    }

    public func deleteCredentials(for projectID: WritingProjectID) async throws {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: Self.service,
            kSecAttrAccount: accountKey(for: projectID)
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw ProjectGitRemoteError.keychainError(status)
        }
    }
}

/// Authenticated GitHub OAuth account session persisted exclusively in Keychain.
public struct GitHubAccountSession: Codable, Equatable, Sendable {
    public let login: String
    public let displayName: String?
    public let accessToken: String
    public let refreshToken: String?
    public let expiresAt: Date?
    public let clientID: String
    public let authenticatedAt: Date

    public init(
        login: String,
        displayName: String? = nil,
        accessToken: String,
        refreshToken: String? = nil,
        expiresAt: Date? = nil,
        clientID: String,
        authenticatedAt: Date = .now
    ) {
        self.login = login
        self.displayName = displayName
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.clientID = clientID
        self.authenticatedAt = authenticatedAt
    }
}

public protocol GitHubAccountStore: Sendable {
    func loadAccount() async throws -> GitHubAccountSession?
    func saveAccount(_ session: GitHubAccountSession) async throws
    func deleteAccount() async throws
}

/// macOS Keychain-backed store for the signed-in GitHub OAuth account.
/// Never stores tokens in plaintext files or UserDefaults.
public struct KeychainGitHubAccountStore: GitHubAccountStore {
    private static let service = "app.purlory.github-oauth"
    private static let account = "github-account"

    public init() {}

    public func loadAccount() async throws -> GitHubAccountSession? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: Self.service,
            kSecAttrAccount: Self.account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess, let data = result as? Data else {
            throw ProjectGitRemoteError.keychainError(status)
        }
        return try JSONDecoder().decode(GitHubAccountSession.self, from: data)
    }

    public func saveAccount(_ session: GitHubAccountSession) async throws {
        let trimmedToken = session.accessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedLogin = session.login.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty, !trimmedLogin.isEmpty else {
            throw ProjectGitRemoteError.missingCredentials
        }
        let sanitized = GitHubAccountSession(
            login: trimmedLogin,
            displayName: session.displayName,
            accessToken: trimmedToken,
            refreshToken: session.refreshToken,
            expiresAt: session.expiresAt,
            clientID: session.clientID.trimmingCharacters(in: .whitespacesAndNewlines),
            authenticatedAt: session.authenticatedAt
        )
        let encoded = try JSONEncoder().encode(sanitized)
        let baseQuery: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: Self.service,
            kSecAttrAccount: Self.account
        ]
        let attributes: [CFString: Any] = [
            kSecValueData: encoded,
            kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var addQuery = baseQuery
        for (k, v) in attributes {
            addQuery[k] = v
        }

        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus == errSecDuplicateItem {
            let updateStatus = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
            guard updateStatus == errSecSuccess else {
                throw ProjectGitRemoteError.keychainError(updateStatus)
            }
        } else if addStatus != errSecSuccess {
            throw ProjectGitRemoteError.keychainError(addStatus)
        }
    }

    public func deleteAccount() async throws {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: Self.service,
            kSecAttrAccount: Self.account
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw ProjectGitRemoteError.keychainError(status)
        }
    }
}

public protocol ProjectGitHTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionGitHTTPTransport: ProjectGitHTTPTransport {
    public init() {}

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 120
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw ProjectGitRemoteError.invalidServerResponse
            }
            return (data, http)
        } catch let error as ProjectGitRemoteError {
            throw error
        } catch {
            throw ProjectGitRemoteError.networkError(error.localizedDescription)
        }
    }
}

public struct ProjectGitSnapshotRecord: Equatable, Sendable {
    public let commit: ProjectGitCommitRecord
    public let files: [String: String]
}

public enum ProjectGitPushResult: Equatable, Sendable {
    case pushed(commitSHA: String, fileCount: Int, branch: String)
    case alreadyUpToDate(commitSHA: String, branch: String)
}

public enum ProjectGitRemoteError: Error, LocalizedError, Equatable, Sendable {
    case invalidRemoteURL
    case insecureRemoteURL
    case embeddedCredentialsNotAllowed
    case invalidBranchName
    case missingCredentials
    case noManuscriptsToPush
    case publicRepositoryConfirmationRequired(String)
    case authenticationFailed
    case permissionDenied
    case repositoryNotFound
    case remoteDiverged(branch: String, remoteSHA: String)
    case remoteRejected(String)
    case httpError(statusCode: Int)
    case invalidServerResponse
    case networkError(String)
    case keychainError(Int32)

    public var errorDescription: String? {
        switch self {
        case .invalidRemoteURL:
            "올바른 원격 저장소 URL이 아닙니다."
        case .insecureRemoteURL:
            "보안을 위해 https:// 형식의 원격 저장소 URL만 지원합니다."
        case .embeddedCredentialsNotAllowed:
            "URL에 토큰이나 비밀번호를 직접 넣을 수 없습니다. 토큰 입력란에 입력해 주세요."
        case .invalidBranchName:
            "사용할 수 없는 브랜치 이름입니다."
        case .missingCredentials:
            "원격 저장소 인증 토큰(GitHub PAT)이 설정되지 않았습니다."
        case .noManuscriptsToPush:
            "원격 저장소로 보낼 원고 문서가 없습니다."
        case .publicRepositoryConfirmationRequired(let name):
            "‘\(name)’ 저장소는 공개(Public) 저장소입니다. 원고 공개 위험을 확인한 뒤 연결해 주세요."
        case .authenticationFailed:
            "원격 저장소 인증에 실패했습니다. 토큰이 유효한지 확인해 주세요."
        case .permissionDenied:
            "원격 저장소에 쓸 권한이 없습니다. 토큰에 저장소 쓰기(Contents: Read and write) 권한이 있는지 확인해 주세요."
        case .repositoryNotFound:
            "원격 저장소를 찾을 수 없습니다. URL과 Private 저장소 접근 권한을 확인해 주세요."
        case .remoteDiverged(let branch, let remoteSHA):
            "원격 ‘\(branch)’ 브랜치(\(remoteSHA.prefix(7)))에 로컬에 없는 변경이 있어 안전을 위해 Push를 중단했습니다."
        case .remoteRejected(let reason):
            "원격 저장소가 Push를 거부했습니다: \(reason)"
        case .httpError(let statusCode):
            "원격 저장소 요청이 실패했습니다 (HTTP \(statusCode))."
        case .invalidServerResponse:
            "원격 Git 서버의 응답을 해석할 수 없습니다."
        case .networkError(let message):
            "네트워크 연결 오류: \(message)"
        case .keychainError(let status):
            "Keychain 접근에 실패했습니다 (오류 코드 \(status))."
        }
    }
}

public extension ProjectStore {
    /// Creates a Git commit containing all active (non-trashed) manuscript documents under `Manuscripts/<title>.md`.
    func createProjectManuscriptGitSnapshot(
        projectID: WritingProjectID,
        branch: String = "main",
        message: String = "원고 원격 백업",
        parentSHAs: [String] = [],
        timestamp: Date = .now
    ) throws -> ProjectGitSnapshotRecord {
        try withStoreLock {
            let project = try loadUnlocked(id: projectID)
            let projectRoot = try rootURL(projectID.rawValue.uuidString)
            return try ProjectGitRepository.commitProjectManuscripts(
                at: projectRoot,
                project: project,
                branch: branch,
                message: message,
                parentSHAs: parentSHAs,
                timestamp: timestamp,
                files: files
            )
        }
    }

    /// Verifies remote HTTPS URL and credentials via read-only Git ref discovery.
    func testGitRemoteConnection(
        config: ProjectGitRemoteConfig,
        credentials: ProjectGitRemoteCredentials,
        transport: any ProjectGitHTTPTransport = URLSessionGitHTTPTransport()
    ) async throws -> ProjectGitRemoteConnectionStatus {
        try Task.checkCancellation()
        let validated = try config.validated()
        let trimmedToken = credentials.token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else {
            throw ProjectGitRemoteError.missingCredentials
        }
        let effectiveCredentials = ProjectGitRemoteCredentials(
            username: credentials.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? validated.username
                : credentials.username,
            token: trimmedToken
        )
        let discovery = try await ProjectGitSmartHTTPClient.discoverReceivePack(
            config: validated,
            credentials: effectiveCredentials,
            transport: transport
        )
        return ProjectGitRemoteConnectionStatus(
            repositoryName: config.displayRepositoryName,
            branch: validated.branch,
            existingBranchSHA: discovery.refs[validated.fullRefName],
            isEmptyRepository: discovery.refs.isEmpty
        )
    }

    /// Pushes all active manuscripts in the project to the configured HTTPS Git remote via Smart HTTP
    /// (`git-receive-pack`).
    /// Never holds the local store file lock across network I/O.
    func pushProjectManuscriptsToGitRemote(
        projectID: WritingProjectID,
        config: ProjectGitRemoteConfig,
        credentials: ProjectGitRemoteCredentials,
        message: String = "",
        conflictPolicy: ProjectGitPushConflictPolicy = .failIfDiverged,
        timestamp: Date = .now,
        transport: any ProjectGitHTTPTransport = URLSessionGitHTTPTransport()
    ) async throws -> ProjectGitPushResult {
        try Task.checkCancellation()
        let effectiveConfig: ProjectGitRemoteConfig
        switch conflictPolicy {
        case .createBackupBranch(let backupBranch):
            var copy = config
            copy.branch = backupBranch
            effectiveConfig = copy
        case .failIfDiverged, .overwriteRemote:
            effectiveConfig = config
        }
        let validated = try effectiveConfig.validated()
        let trimmedToken = credentials.token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else {
            throw ProjectGitRemoteError.missingCredentials
        }
        let effectiveCredentials = ProjectGitRemoteCredentials(
            username: credentials.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? validated.username
                : credentials.username,
            token: trimmedToken
        )

        // 1. Discover remote refs over HTTPS (outside store lock).
        let discovery = try await ProjectGitSmartHTTPClient.discoverReceivePack(
            config: validated,
            credentials: effectiveCredentials,
            transport: transport
        )
        try Task.checkCancellation()

        let zeroSHA = String(repeating: "0", count: 40)
        let remoteOldSHA = discovery.refs[validated.fullRefName]

        // 2. Under short store lock: check fast-forward safety, create snapshot commit if changed, build Pack v2.
        enum PreparedPush: Sendable {
            case upToDate(String)
            case push(oldSHA: String, newSHA: String, fileCount: Int, packData: Data)
        }

        let prepared: PreparedPush = try withStoreLock {
            let project = try loadUnlocked(id: projectID)
            let projectRoot = try rootURL(projectID.rawValue.uuidString)
            try ProjectGitRepository.ensureInitialized(at: projectRoot, files: files)
            try ProjectGitRepository.recordRemoteOriginConfig(
                remoteURL: validated.normalizedURLString,
                at: projectRoot,
                files: files
            )

            let parentSHAs: [String]
            let oldSHA: String
            let haveSHAs: [String]

            if let remoteOldSHA {
                let hasLocalBase = ProjectGitRepository.commitObjectExists(
                    sha: remoteOldSHA,
                    at: projectRoot,
                    files: files
                )
                if hasLocalBase {
                    let builtTree = try ProjectGitRepository.buildProjectManuscriptsTree(
                        at: projectRoot,
                        project: project,
                        files: files
                    )
                    if let remoteTreeSHA = ProjectGitRepository.readCommitTreeSHA(
                        sha: remoteOldSHA,
                        at: projectRoot,
                        files: files
                    ), remoteTreeSHA == builtTree.rootTreeSHA {
                        return .upToDate(remoteOldSHA)
                    }
                    parentSHAs = [remoteOldSHA]
                    oldSHA = remoteOldSHA
                    haveSHAs = [remoteOldSHA]
                } else {
                    switch conflictPolicy {
                    case .overwriteRemote:
                        parentSHAs = []
                        oldSHA = remoteOldSHA
                        haveSHAs = []
                    case .failIfDiverged, .createBackupBranch:
                        throw ProjectGitRemoteError.remoteDiverged(branch: validated.branch, remoteSHA: remoteOldSHA)
                    }
                }
            } else {
                parentSHAs = []
                oldSHA = zeroSHA
                haveSHAs = []
            }

            let resolvedMessage = ProjectGitRepository.defaultCommitMessage(explicit: message, project: project)
            let snapshot = try ProjectGitRepository.commitProjectManuscripts(
                at: projectRoot,
                project: project,
                branch: validated.branch,
                message: resolvedMessage,
                parentSHAs: parentSHAs,
                timestamp: timestamp,
                files: files
            )
            let packData = try ProjectGitRepository.buildPackfile(
                at: projectRoot,
                wantCommitSHAs: [snapshot.commit.sha],
                haveCommitSHAs: haveSHAs,
                files: files
            )
            return .push(
                oldSHA: oldSHA,
                newSHA: snapshot.commit.sha,
                fileCount: snapshot.files.count,
                packData: packData
            )
        }

        switch prepared {
        case .upToDate(let existingSHA):
            try withStoreLock {
                let projectRoot = try rootURL(projectID.rawValue.uuidString)
                try ProjectGitRepository.writeRemoteTrackingRef(
                    branch: validated.branch,
                    commitSHA: existingSHA,
                    at: projectRoot,
                    files: files
                )
            }
            return .alreadyUpToDate(commitSHA: existingSHA, branch: validated.branch)

        case .push(let oldSHA, let newSHA, let fileCount, let packData):
            // 3. Push Pack v2 over HTTPS (outside store lock).
            try await ProjectGitSmartHTTPClient.receivePack(
                config: validated,
                credentials: effectiveCredentials,
                oldSHA: oldSHA,
                newSHA: newSHA,
                serverCapabilities: discovery.capabilities,
                packData: packData,
                transport: transport
            )

            // 4. Record remote tracking ref after confirmed push.
            try withStoreLock {
                let projectRoot = try rootURL(projectID.rawValue.uuidString)
                try ProjectGitRepository.writeRemoteTrackingRef(
                    branch: validated.branch,
                    commitSHA: newSHA,
                    at: projectRoot,
                    files: files
                )
            }
            return .pushed(commitSHA: newSHA, fileCount: fileCount, branch: validated.branch)
        }
    }
}

// MARK: - ProjectGitRepository Multi-Manuscript Snapshot & Pack v2 Extensions

package extension ProjectGitRepository {
    private static let remoteAuthorName = "Purlory Writer"
    private static let remoteAuthorEmail = "writer@purlory.local"

    struct BuiltManuscriptTree {
        package let rootTreeSHA: String
        package let files: [String: String]
    }

    static func defaultCommitMessage(explicit: String, project: WritingProject) -> String {
        let trimmed = explicit.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let titles = project.documents
            .filter { $0.kind == .manuscript && !project.trashedDocumentIDs.contains($0.id) }
            .map { $0.title.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let first = titles.first else { return "원고 원격 백업" }
        if titles.count == 1 {
            return "원고 백업 · \(first)"
        }
        return "원고 백업 · \(first) 외 \(titles.count - 1)편"
    }

    static func buildProjectManuscriptsTree(
        at projectRoot: URL,
        project: WritingProject,
        files: any ProjectFileSystem
    ) throws -> BuiltManuscriptTree {
        try ensureInitialized(at: projectRoot, files: files)
        let manuscripts = project.documents.filter {
            $0.kind == .manuscript && !project.trashedDocumentIDs.contains($0.id)
        }
        guard !manuscripts.isEmpty else {
            throw ProjectGitRemoteError.noManuscriptsToPush
        }

        let sanitizedBases = manuscripts.map { sanitizeManuscriptFilename($0.title) }
        var lowerCounts: [String: Int] = [:]
        for base in sanitizedBases {
            lowerCounts[base.lowercased(), default: 0] += 1
        }

        var entries: [(name: String, shaBytes: [UInt8])] = []
        var fileMap: [String: String] = [:]
        var usedLowerNames = Set<String>()

        for (index, doc) in manuscripts.enumerated() {
            try Task.checkCancellation()
            let base = sanitizedBases[index]
            var candidateBase = base
            if (lowerCounts[base.lowercased()] ?? 0) > 1 {
                candidateBase = "\(base)-\(doc.id.rawValue.uuidString.prefix(8).lowercased())"
            }
            var filename = "\(candidateBase).md"
            var disambiguator = 2
            while !usedLowerNames.insert(filename.lowercased()).inserted {
                filename = "\(candidateBase)-\(disambiguator).md"
                disambiguator += 1
            }

            let bodyData = Data(doc.body.utf8)
            let (_, blobBytes) = try writeObject(type: "blob", body: bodyData, at: projectRoot, files: files)
            entries.append((name: filename, shaBytes: blobBytes))
            fileMap["Manuscripts/\(filename)"] = doc.body
        }

        // Git canonical tree entry ordering: raw UTF-8 byte order.
        entries.sort { lhs, rhs in
            Array(lhs.name.utf8).lexicographicallyPrecedes(Array(rhs.name.utf8))
        }

        var subTreeBody = Data()
        for entry in entries {
            subTreeBody.append(contentsOf: "100644 \(entry.name)\0".utf8)
            subTreeBody.append(contentsOf: entry.shaBytes)
        }
        let (_, subTreeBytes) = try writeObject(type: "tree", body: subTreeBody, at: projectRoot, files: files)

        var rootTreeBody = Data("40000 Manuscripts\0".utf8)
        rootTreeBody.append(contentsOf: subTreeBytes)
        let (rootTreeSHA, _) = try writeObject(type: "tree", body: rootTreeBody, at: projectRoot, files: files)

        return BuiltManuscriptTree(rootTreeSHA: rootTreeSHA, files: fileMap)
    }

    static func commitProjectManuscripts(
        at projectRoot: URL,
        project: WritingProject,
        branch: String,
        message: String,
        parentSHAs: [String] = [],
        timestamp: Date = .now,
        files: any ProjectFileSystem
    ) throws -> ProjectGitSnapshotRecord {
        try Task.checkCancellation()
        let built = try buildProjectManuscriptsTree(at: projectRoot, project: project, files: files)

        var resolvedParents: [String] = []
        for parent in parentSHAs where isValidSHA(parent) && !resolvedParents.contains(parent) {
            if commitObjectExists(sha: parent, at: projectRoot, files: files) {
                resolvedParents.append(parent)
            }
        }

        let unixTime = Int64(timestamp.timeIntervalSince1970)
        let tzOffset = formatGitTimezoneOffset(for: timestamp)
        let cleanMessage = message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "원고 원격 백업"
            : message.trimmingCharacters(in: .whitespacesAndNewlines)

        var lines: [String] = ["tree \(built.rootTreeSHA)"]
        for parent in resolvedParents {
            lines.append("parent \(parent)")
        }
        lines.append("author \(remoteAuthorName) <\(remoteAuthorEmail)> \(unixTime) \(tzOffset)")
        lines.append("committer \(remoteAuthorName) <\(remoteAuthorEmail)> \(unixTime) \(tzOffset)")
        lines.append("")
        lines.append(cleanMessage)

        let commitBody = Data((lines.joined(separator: "\n") + "\n").utf8)
        let (commitSHA, _) = try writeObject(type: "commit", body: commitBody, at: projectRoot, files: files)

        let localSyncRefPath = ".git/refs/heads/remote-sync/\(branch)"
        let localSyncRefURL = try ProjectPaths.checked(localSyncRefPath, under: projectRoot)
        try files.createDirectory(at: localSyncRefURL.deletingLastPathComponent())
        try files.writeAtomically(Data((commitSHA + "\n").utf8), to: localSyncRefURL)

        let record = ProjectGitCommitRecord(
            sha: commitSHA,
            treeSHA: built.rootTreeSHA,
            parentSHAs: resolvedParents,
            branch: branch,
            message: cleanMessage,
            timestamp: unixTime
        )
        return ProjectGitSnapshotRecord(commit: record, files: built.files)
    }

    static func readCommitTreeSHA(
        sha: String,
        at projectRoot: URL,
        files: any ProjectFileSystem
    ) -> String? {
        guard isValidSHA(sha),
              let (type, body) = try? readObject(sha: sha, at: projectRoot, files: files),
              type == "commit",
              let text = String(bytes: body, encoding: .utf8)
        else { return nil }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.isEmpty { break }
            if line.hasPrefix("tree ") {
                let treeSHA = String(line.dropFirst("tree ".count))
                return isValidSHA(treeSHA) ? treeSHA : nil
            }
        }
        return nil
    }

    static func writeRemoteTrackingRef(
        branch: String,
        commitSHA: String,
        at projectRoot: URL,
        files: any ProjectFileSystem
    ) throws {
        guard isValidSHA(commitSHA) else { throw ProjectStoreError.invalidManifest }
        let trackingURL = try ProjectPaths.checked(".git/refs/remotes/origin/\(branch)", under: projectRoot)
        try files.createDirectory(at: trackingURL.deletingLastPathComponent())
        try files.writeAtomically(Data((commitSHA + "\n").utf8), to: trackingURL)
    }

    static func recordRemoteOriginConfig(
        remoteURL: String,
        at projectRoot: URL,
        files: any ProjectFileSystem
    ) throws {
        let configURL = try ProjectPaths.checked(".git/config", under: projectRoot)
        let existing = files.fileExists(at: configURL)
            ? (String(bytes: try files.read(configURL), encoding: .utf8) ?? "")
            : ""
        let updated = upsertOriginSection(in: existing, remoteURL: remoteURL)
        try files.writeAtomically(Data(updated.utf8), to: configURL)
    }

    /// Builds a Git Pack v2 binary containing all objects reachable from `wantCommitSHAs`
    /// that are not already reachable from `haveCommitSHAs`.
    static func buildPackfile(
        at projectRoot: URL,
        wantCommitSHAs: [String],
        haveCommitSHAs: [String],
        files: any ProjectFileSystem
    ) throws -> Data {
        let excluded = collectReachableSHAs(from: haveCommitSHAs, at: projectRoot, files: files)
        var visited = excluded
        var queue = wantCommitSHAs.filter { isValidSHA($0) }
        var objects: [(type: String, body: Data)] = []

        while !queue.isEmpty {
            try Task.checkCancellation()
            let sha = queue.removeFirst()
            guard visited.insert(sha).inserted else { continue }
            let (type, body) = try readObject(sha: sha, at: projectRoot, files: files)
            objects.append((type, body))
            switch type {
            case "commit":
                for childSHA in parseCommitReferences(in: body) where !visited.contains(childSHA) {
                    queue.append(childSHA)
                }
            case "tree":
                guard let childSHAs = parseAllTreeEntrySHAs(in: body) else {
                    throw ProjectStoreError.damagedFile(sha)
                }
                for childSHA in childSHAs where !visited.contains(childSHA) {
                    queue.append(childSHA)
                }
            case "blob", "tag":
                break
            default:
                throw ProjectStoreError.damagedFile(sha)
            }
        }

        var pack = Data("PACK".utf8)
        var version = UInt32(2).bigEndian
        var count = UInt32(objects.count).bigEndian
        pack.append(Data(bytes: &version, count: 4))
        pack.append(Data(bytes: &count, count: 4))

        for object in objects {
            try Task.checkCancellation()
            let typeCode: UInt8
            switch object.type {
            case "commit": typeCode = 1
            case "tree": typeCode = 2
            case "blob": typeCode = 3
            case "tag": typeCode = 4
            default: throw ProjectStoreError.damagedFile(object.type)
            }

            var size = object.body.count
            var headerByte = UInt8(((typeCode & 0x07) << 4) | UInt8(size & 0x0F))
            size >>= 4
            while size > 0 {
                headerByte |= 0x80
                pack.append(headerByte)
                headerByte = UInt8(size & 0x7F)
                size >>= 7
            }
            pack.append(headerByte)

            let compressed = try zlibCompress(object.body)
            pack.append(compressed)
        }

        let trailer = Insecure.SHA1.hash(data: pack)
        pack.append(contentsOf: trailer)
        return pack
    }

    private static func collectReachableSHAs(
        from roots: [String],
        at projectRoot: URL,
        files: any ProjectFileSystem
    ) -> Set<String> {
        var visited = Set<String>()
        var queue = roots.filter { isValidSHA($0) }
        while !queue.isEmpty {
            let sha = queue.removeFirst()
            guard visited.insert(sha).inserted else { continue }
            guard let (type, body) = try? readObject(sha: sha, at: projectRoot, files: files) else {
                continue
            }
            switch type {
            case "commit":
                for child in parseCommitReferences(in: body) where !visited.contains(child) {
                    queue.append(child)
                }
            case "tree":
                if let children = parseAllTreeEntrySHAs(in: body) {
                    for child in children where !visited.contains(child) {
                        queue.append(child)
                    }
                }
            default:
                break
            }
        }
        return visited
    }

    private static func parseCommitReferences(in commitBody: Data) -> [String] {
        guard let text = String(bytes: commitBody, encoding: .utf8) else { return [] }
        var refs: [String] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.isEmpty { break }
            if line.hasPrefix("tree ") {
                let sha = String(line.dropFirst("tree ".count))
                if isValidSHA(sha) { refs.append(sha) }
            } else if line.hasPrefix("parent ") {
                let sha = String(line.dropFirst("parent ".count))
                if isValidSHA(sha) { refs.append(sha) }
            }
        }
        return refs
    }

    private static func sanitizeManuscriptFilename(_ title: String) -> String {
        let forbidden: Set<UnicodeScalar> = ["/", "\\", ":", "*", "?", "\"", "<", ">", "|", "\0"]
        var scalars: [UnicodeScalar] = []
        var lastWasSpaceOrDash = false
        for scalar in title.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F || forbidden.contains(scalar) {
                if !lastWasSpaceOrDash {
                    scalars.append("-")
                    lastWasSpaceOrDash = true
                }
            } else if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                if !lastWasSpaceOrDash {
                    scalars.append(" ")
                    lastWasSpaceOrDash = true
                }
            } else {
                scalars.append(scalar)
                lastWasSpaceOrDash = false
            }
        }
        let cleaned = String(String.UnicodeScalarView(scalars))
            .trimmingCharacters(in: CharacterSet(charactersIn: " .-_"))
        if cleaned.isEmpty { return "무제" }
        return String(cleaned.prefix(80)).trimmingCharacters(in: CharacterSet(charactersIn: " .-_"))
    }

    static func formatGitTimezoneOffset(for date: Date) -> String {
        let seconds = TimeZone.current.secondsFromGMT(for: date)
        let sign = seconds >= 0 ? "+" : "-"
        let absMinutes = abs(seconds) / 60
        let hours = absMinutes / 60
        let minutes = absMinutes % 60
        return String(format: "%@%02d%02d", sign, hours, minutes)
    }

    private static func upsertOriginSection(in existing: String, remoteURL: String) -> String {
        let lines = existing.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var output: [String] = []
        var skippingOrigin = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("["), trimmed.hasSuffix("]") {
                skippingOrigin = (trimmed == "[remote \"origin\"]")
            }
            if !skippingOrigin {
                output.append(line)
            }
        }
        while let last = output.last, last.isEmpty {
            output.removeLast()
        }
        output.append("[remote \"origin\"]")
        output.append("\turl = \(remoteURL)")
        output.append("\tfetch = +refs/heads/*:refs/remotes/origin/*")
        return output.joined(separator: "\n") + "\n"
    }
}

// MARK: - Git Smart HTTP Wire Protocol Client

package enum ProjectGitSmartHTTPClient {
    package struct DiscoveryResult: Equatable {
        package let refs: [String: String]
        package let capabilities: Set<String>
    }

    private enum PktLine: Equatable {
        case flush
        case delim
        case responseEnd
        case data(Data)
    }

    private static let userAgent = "git/2.45.0 Purlory/1.0"

    package static func discoverReceivePack(
        config: ValidatedProjectGitRemoteConfig,
        credentials: ProjectGitRemoteCredentials,
        transport: any ProjectGitHTTPTransport
    ) async throws -> DiscoveryResult {
        guard let url = URL(string: "\(config.normalizedURLString)/info/refs?service=git-receive-pack") else {
            throw ProjectGitRemoteError.invalidRemoteURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/x-git-receive-pack-advertisement", forHTTPHeaderField: "Accept")
        request.setValue(credentials.authorizationHeaderValue(), forHTTPHeaderField: "Authorization")

        let (data, response) = try await transport.send(request)
        try validateHTTPStatus(response.statusCode)
        return try parseReceivePackAdvertisement(data)
    }

    package static func receivePack(
        config: ValidatedProjectGitRemoteConfig,
        credentials: ProjectGitRemoteCredentials,
        oldSHA: String,
        newSHA: String,
        serverCapabilities: Set<String>,
        packData: Data,
        transport: any ProjectGitHTTPTransport
    ) async throws {
        guard let url = URL(string: "\(config.normalizedURLString)/git-receive-pack") else {
            throw ProjectGitRemoteError.invalidRemoteURL
        }

        var clientCaps: [String] = ["report-status"]
        let useSideBand = serverCapabilities.contains("side-band-64k")
        if useSideBand {
            clientCaps.append("side-band-64k")
        }
        clientCaps.append("agent=purlory/1.0")

        let commandLine = "\(oldSHA) \(newSHA) \(config.fullRefName)\0\(clientCaps.joined(separator: " "))\n"
        var body = encodePktLine(Data(commandLine.utf8))
        body.append(Data("0000".utf8))
        body.append(packData)

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/x-git-receive-pack-request", forHTTPHeaderField: "Content-Type")
        request.setValue("application/x-git-receive-pack-result", forHTTPHeaderField: "Accept")
        request.setValue(credentials.authorizationHeaderValue(), forHTTPHeaderField: "Authorization")
        request.httpBody = body

        let (data, response) = try await transport.send(request)
        try validateHTTPStatus(response.statusCode)
        try parseReceivePackResponse(data, expectedRef: config.fullRefName, usesSideBand: useSideBand)
    }

    private static func validateHTTPStatus(_ statusCode: Int) throws {
        switch statusCode {
        case 200 ... 299:
            return
        case 401:
            throw ProjectGitRemoteError.authenticationFailed
        case 403:
            throw ProjectGitRemoteError.permissionDenied
        case 404:
            throw ProjectGitRemoteError.repositoryNotFound
        default:
            throw ProjectGitRemoteError.httpError(statusCode: statusCode)
        }
    }

    private static func encodePktLine(_ payload: Data) -> Data {
        let totalLength = payload.count + 4
        var out = Data(String(format: "%04x", totalLength).utf8)
        out.append(payload)
        return out
    }

    private static func decodePktLines(_ data: Data) throws -> [PktLine] {
        var result: [PktLine] = []
        var offset = data.startIndex
        while offset < data.endIndex {
            guard data.distance(from: offset, to: data.endIndex) >= 4 else {
                throw ProjectGitRemoteError.invalidServerResponse
            }
            let lenEnd = data.index(offset, offsetBy: 4)
            guard let lenHex = String(data: data[offset ..< lenEnd], encoding: .ascii),
                  let length = Int(lenHex, radix: 16)
            else {
                throw ProjectGitRemoteError.invalidServerResponse
            }
            offset = lenEnd
            switch length {
            case 0:
                result.append(.flush)
            case 1:
                result.append(.delim)
            case 2:
                result.append(.responseEnd)
            case 3:
                throw ProjectGitRemoteError.invalidServerResponse
            default:
                let payloadLength = length - 4
                guard data.distance(from: offset, to: data.endIndex) >= payloadLength else {
                    throw ProjectGitRemoteError.invalidServerResponse
                }
                let payloadEnd = data.index(offset, offsetBy: payloadLength)
                result.append(.data(Data(data[offset ..< payloadEnd])))
                offset = payloadEnd
            }
        }
        return result
    }

    private static func parseReceivePackAdvertisement(_ data: Data) throws -> DiscoveryResult {
        let packets = try decodePktLines(data)
        guard !packets.isEmpty else {
            throw ProjectGitRemoteError.invalidServerResponse
        }
        var index = 0
        if case .data(let first) = packets[0],
           let header = String(bytes: first, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           header == "# service=git-receive-pack" {
            index = 1
            if index < packets.count, packets[index] == .flush {
                index += 1
            }
        } else {
            throw ProjectGitRemoteError.invalidServerResponse
        }

        var refs: [String: String] = [:]
        var capabilities = Set<String>()
        var parsedFirstRef = false

        while index < packets.count {
            let packet = packets[index]
            index += 1
            if packet == .flush { break }
            guard case .data(let payload) = packet else { continue }

            let refBytes: Data
            if !parsedFirstRef, let nulIndex = payload.firstIndex(of: 0) {
                parsedFirstRef = true
                refBytes = Data(payload[..<nulIndex])
                let capBytes = payload[payload.index(after: nulIndex)...]
                if let capString = String(bytes: capBytes, encoding: .utf8) {
                    for token in capString.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ") {
                        capabilities.insert(String(token))
                    }
                }
            } else {
                parsedFirstRef = true
                refBytes = payload
            }

            guard let line = String(bytes: refBytes, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let spaceIndex = line.firstIndex(of: " ")
            else { continue }
            let sha = String(line[..<spaceIndex])
            let refName = String(line[line.index(after: spaceIndex)...])
            if refName == "capabilities^{}" { continue }
            if ProjectGitRepository.isValidSHA(sha) {
                refs[refName] = sha
            }
        }

        return DiscoveryResult(refs: refs, capabilities: capabilities)
    }

    private static func parseReceivePackResponse(
        _ data: Data,
        expectedRef: String,
        usesSideBand: Bool
    ) throws {
        let outerPackets = try decodePktLines(data)
        let statusPackets: [PktLine]

        if usesSideBand {
            var band1Stream = Data()
            var fatalErrors: [String] = []
            for packet in outerPackets {
                guard case .data(let payload) = packet, let channel = payload.first else { continue }
                let body = payload.dropFirst()
                switch channel {
                case 1:
                    band1Stream.append(body)
                case 2:
                    continue
                case 3:
                    if let message = String(bytes: body, encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines),
                        !message.isEmpty {
                        fatalErrors.append(message)
                    }
                default:
                    continue
                }
            }
            if !fatalErrors.isEmpty {
                throw ProjectGitRemoteError.remoteRejected(fatalErrors.joined(separator: " "))
            }
            statusPackets = try decodePktLines(band1Stream)
        } else {
            statusPackets = outerPackets
        }

        var unpackOK = false
        var refAccepted = false

        for packet in statusPackets {
            guard case .data(let payload) = packet,
                  let line = String(bytes: payload, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            else { continue }
            if line == "unpack ok" {
                unpackOK = true
            } else if line.hasPrefix("unpack ") {
                throw ProjectGitRemoteError.remoteRejected(line)
            } else if line == "ok \(expectedRef)" {
                refAccepted = true
            } else if line.hasPrefix("ng \(expectedRef) ") {
                let reason = String(line.dropFirst("ng \(expectedRef) ".count))
                throw ProjectGitRemoteError.remoteRejected(reason)
            } else if line.hasPrefix("ng ") {
                throw ProjectGitRemoteError.remoteRejected(String(line.dropFirst(3)))
            }
        }

        guard unpackOK, refAccepted else {
            throw ProjectGitRemoteError.invalidServerResponse
        }
    }
}
