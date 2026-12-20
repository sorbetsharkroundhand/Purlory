import Foundation
import PurloryFoundation

/// Public, zero-secret configuration for GitHub OAuth 2.0 Device Flow (RFC 8628).
/// Never requires or accepts a `client_secret`.
public struct GitHubOAuthConfiguration: Equatable, Sendable {
    public static let environmentClientIDKey = "PURLORY_GITHUB_OAUTH_CLIENT_ID"
    public static let infoPlistClientIDKey = "PurloryGitHubOAuthClientID"
    public static let userDefaultsClientIDKey = "purlory.github.oauthClientID"
    public static let defaultScope = "repo"

    public let clientID: String
    public let scope: String

    public init(clientID: String, scope: String = defaultScope) throws {
        self.clientID = try Self.validateClientID(clientID)
        self.scope = scope.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func validateClientID(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw GitHubOAuthError.missingClientID
        }
        guard trimmed.utf8.count <= 128 else {
            throw GitHubOAuthError.invalidClientID
        }
        for scalar in trimmed.unicodeScalars {
            let isASCIIAlphaNum = (scalar.value >= 0x30 && scalar.value <= 0x39)
                || (scalar.value >= 0x41 && scalar.value <= 0x5A)
                || (scalar.value >= 0x61 && scalar.value <= 0x7A)
            let isAllowedPunctuation = scalar == "." || scalar == "_" || scalar == "-"
            guard isASCIIAlphaNum || isAllowedPunctuation else {
                throw GitHubOAuthError.invalidClientID
            }
        }
        return trimmed
    }

    /// Resolves a configured public `clientID` in priority order:
    /// explicit override -> environment `PURLORY_GITHUB_OAUTH_CLIENT_ID` -> Bundle Info.plist -> UserDefaults.
    public static func resolveClientID(
        explicit: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundle: Bundle = .main,
        defaults: UserDefaults = .standard
    ) -> String? {
        let candidates: [String?] = [
            explicit,
            environment[environmentClientIDKey],
            bundle.object(forInfoDictionaryKey: infoPlistClientIDKey) as? String,
            defaults.string(forKey: userDefaultsClientIDKey)
        ]
        for candidate in candidates {
            if let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                return trimmed
            }
        }
        return nil
    }

    public static func resolve(
        explicit: String? = nil,
        scope: String = defaultScope,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundle: Bundle = .main,
        defaults: UserDefaults = .standard
    ) throws -> GitHubOAuthConfiguration {
        guard let candidate = resolveClientID(
            explicit: explicit,
            environment: environment,
            bundle: bundle,
            defaults: defaults
        ) else {
            throw GitHubOAuthError.missingClientID
        }
        return try GitHubOAuthConfiguration(clientID: candidate, scope: scope)
    }

    public static func saveCustomClientID(_ raw: String?, to defaults: UserDefaults = .standard) throws {
        guard let raw else {
            defaults.removeObject(forKey: userDefaultsClientIDKey)
            return
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            defaults.removeObject(forKey: userDefaultsClientIDKey)
            return
        }
        let validated = try validateClientID(trimmed)
        defaults.set(validated, forKey: userDefaultsClientIDKey)
    }
}

public struct GitHubDeviceCodeResponse: Codable, Equatable, Sendable {
    public let deviceCode: String
    public let userCode: String
    public let verificationURI: URL
    public let verificationURIComplete: URL?
    public let expiresIn: Int
    public let interval: Int
    public let receivedAt: Date

    public var expiresAt: Date {
        receivedAt.addingTimeInterval(TimeInterval(expiresIn))
    }

    public init(
        deviceCode: String,
        userCode: String,
        verificationURI: URL,
        verificationURIComplete: URL? = nil,
        expiresIn: Int,
        interval: Int,
        receivedAt: Date = .now
    ) {
        self.deviceCode = deviceCode
        self.userCode = userCode
        self.verificationURI = verificationURI
        self.verificationURIComplete = verificationURIComplete
        self.expiresIn = expiresIn
        self.interval = max(1, interval)
        self.receivedAt = receivedAt
    }

    private enum CodingKeys: String, CodingKey {
        case deviceCode = "device_code"
        case userCode = "user_code"
        case verificationURI = "verification_uri"
        case verificationURIComplete = "verification_uri_complete"
        case expiresIn = "expires_in"
        case interval
        case receivedAt = "received_at"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        deviceCode = try container.decode(String.self, forKey: .deviceCode)
        userCode = try container.decode(String.self, forKey: .userCode)
        verificationURI = try container.decode(URL.self, forKey: .verificationURI)
        verificationURIComplete = try container.decodeIfPresent(URL.self, forKey: .verificationURIComplete)
        expiresIn = try container.decode(Int.self, forKey: .expiresIn)
        let decodedInterval = try container.decodeIfPresent(Int.self, forKey: .interval) ?? 5
        interval = max(1, decodedInterval)
        receivedAt = try container.decodeIfPresent(Date.self, forKey: .receivedAt) ?? .now
    }
}

public struct GitHubOAuthTokenResponse: Codable, Equatable, Sendable {
    public let accessToken: String
    public let tokenType: String
    public let scope: String
    public let refreshToken: String?
    public let expiresIn: Int?
    public let refreshTokenExpiresIn: Int?

    public init(
        accessToken: String,
        tokenType: String = "bearer",
        scope: String = "",
        refreshToken: String? = nil,
        expiresIn: Int? = nil,
        refreshTokenExpiresIn: Int? = nil
    ) {
        self.accessToken = accessToken
        self.tokenType = tokenType
        self.scope = scope
        self.refreshToken = refreshToken
        self.expiresIn = expiresIn
        self.refreshTokenExpiresIn = refreshTokenExpiresIn
    }

    private enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case tokenType = "token_type"
        case scope
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
        case refreshTokenExpiresIn = "refresh_token_expires_in"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        accessToken = try container.decode(String.self, forKey: .accessToken)
        tokenType = try container.decodeIfPresent(String.self, forKey: .tokenType) ?? "bearer"
        scope = try container.decodeIfPresent(String.self, forKey: .scope) ?? ""
        refreshToken = try container.decodeIfPresent(String.self, forKey: .refreshToken)
        expiresIn = try container.decodeIfPresent(Int.self, forKey: .expiresIn)
        refreshTokenExpiresIn = try container.decodeIfPresent(Int.self, forKey: .refreshTokenExpiresIn)
    }
}

public struct GitHubAuthenticatedUser: Codable, Equatable, Sendable {
    public let id: Int
    public let login: String
    public let name: String?
    public let avatarURL: URL?

    public init(id: Int, login: String, name: String? = nil, avatarURL: URL? = nil) {
        self.id = id
        self.login = login
        self.name = name
        self.avatarURL = avatarURL
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case login
        case name
        case avatarURL = "avatar_url"
    }
}

public struct GitHubRepositorySummary: Codable, Equatable, Sendable, Identifiable {
    public let id: Int
    public let name: String
    public let fullName: String
    public let cloneURL: String
    public let htmlURL: URL?
    public let defaultBranch: String
    public let isPrivate: Bool
    public let canPush: Bool
    public let updatedAt: Date?

    public init(
        id: Int,
        name: String,
        fullName: String,
        cloneURL: String,
        htmlURL: URL? = nil,
        defaultBranch: String = "main",
        isPrivate: Bool = true,
        canPush: Bool = true,
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.fullName = fullName
        self.cloneURL = cloneURL
        self.htmlURL = htmlURL
        self.defaultBranch = defaultBranch
        self.isPrivate = isPrivate
        self.canPush = canPush
        self.updatedAt = updatedAt
    }

    private struct Permissions: Codable {
        let push: Bool?
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case fullName = "full_name"
        case cloneURL = "clone_url"
        case htmlURL = "html_url"
        case defaultBranch = "default_branch"
        case isPrivate = "private"
        case permissions
        case updatedAt = "updated_at"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        fullName = try container.decode(String.self, forKey: .fullName)
        cloneURL = try container.decode(String.self, forKey: .cloneURL)
        htmlURL = try container.decodeIfPresent(URL.self, forKey: .htmlURL)
        let decodedBranch = try container.decodeIfPresent(String.self, forKey: .defaultBranch)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        defaultBranch = decodedBranch.flatMap { $0.isEmpty ? nil : $0 } ?? "main"
        isPrivate = try container.decodeIfPresent(Bool.self, forKey: .isPrivate) ?? false
        let permissions = try container.decodeIfPresent(Permissions.self, forKey: .permissions)
        canPush = permissions?.push == true
        if let updatedString = try? container.decodeIfPresent(String.self, forKey: .updatedAt) {
            updatedAt = Self.parseISO8601(updatedString)
        } else {
            updatedAt = try? container.decodeIfPresent(Date.self, forKey: .updatedAt)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(fullName, forKey: .fullName)
        try container.encode(cloneURL, forKey: .cloneURL)
        try container.encodeIfPresent(htmlURL, forKey: .htmlURL)
        try container.encode(defaultBranch, forKey: .defaultBranch)
        try container.encode(isPrivate, forKey: .isPrivate)
        try container.encode(Permissions(push: canPush), forKey: .permissions)
        if let updatedAt {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime]
            try container.encode(formatter.string(from: updatedAt), forKey: .updatedAt)
        }
    }

    fileprivate func withCanPush(_ value: Bool) -> GitHubRepositorySummary {
        GitHubRepositorySummary(
            id: id,
            name: name,
            fullName: fullName,
            cloneURL: cloneURL,
            htmlURL: htmlURL,
            defaultBranch: defaultBranch,
            isPrivate: isPrivate,
            canPush: value,
            updatedAt: updatedAt
        )
    }

    private static func parseISO8601(_ value: String) -> Date? {
        let withFractional = ISO8601DateFormatter()
        withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFractional.date(from: value) {
            return date
        }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: value)
    }
}

public enum GitHubOAuthError: Error, LocalizedError, Equatable, Sendable {
    case missingClientID
    case invalidClientID
    case authorizationDenied
    case deviceCodeExpired
    case deviceFlowDisabled
    case badVerificationCode
    case unauthorized
    case repositoryAlreadyExists
    case validationFailed(String)
    case networkError(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .missingClientID:
            "GitHub OAuth Client ID가 설정되지 않았습니다. 앱 설정에서 Client ID를 입력하거나 고급 PAT 방식을 사용해 주세요."
        case .invalidClientID:
            "올바른 GitHub OAuth Client ID가 아닙니다. 공백이나 특수문자 없이 정확한 Client ID를 입력해 주세요."
        case .authorizationDenied:
            "GitHub 권한 허용이 거부되었거나 필요한 저장소 권한이 없습니다."
        case .deviceCodeExpired:
            "인증 코드가 만료되었습니다. 다시 연결을 눌러 새 코드를 발급받아 주세요."
        case .deviceFlowDisabled:
            "이 GitHub OAuth 앱에서 Device Flow가 활성화되어 있지 않습니다. GitHub OAuth 앱 설정에서 ‘Enable Device Flow’를 켜 주세요."
        case .badVerificationCode:
            "유효하지 않은 인증 코드입니다. 다시 연결을 시도해 주세요."
        case .unauthorized:
            "GitHub 로그인 세션이 만료되었거나 유효하지 않습니다. 다시 로그인해 주세요."
        case .repositoryAlreadyExists:
            "같은 이름의 GitHub 저장소가 이미 존재합니다. 다른 이름을 입력하거나 기존 저장소를 선택해 주세요."
        case .validationFailed(let message):
            message
        case .networkError(let message):
            "GitHub 연결 오류: \(message)"
        case .cancelled:
            "GitHub 인증이 취소되었습니다."
        }
    }
}

/// Zero-server, zero-`client_secret` GitHub OAuth 2.0 Device Flow & REST API client.
/// All HTTP requests go through `ProjectGitHTTPTransport` so tests stay deterministic and offline.
public struct GitHubOAuthClient: Sendable {
    private static let deviceCodeURL = URL(string: "https://github.com/login/device/code")!
    private static let accessTokenURL = URL(string: "https://github.com/login/oauth/access_token")!
    private static let authenticatedUserURL = URL(string: "https://api.github.com/user")!
    private static let userRepositoriesURL = URL(string: "https://api.github.com/user/repos")!
    private static let deviceGrantType = "urn:ietf:params:oauth:grant-type:device_code"
    private static let apiVersion = "2022-11-28"
    private static let userAgent = "Purlory"

    private let transport: any ProjectGitHTTPTransport
    private let now: @Sendable () -> Date

    public init(
        transport: any ProjectGitHTTPTransport = URLSessionGitHTTPTransport(),
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.transport = transport
        self.now = now
    }

    public func requestDeviceCode(
        clientID: String,
        scope: String = GitHubOAuthConfiguration.defaultScope
    ) async throws -> GitHubDeviceCodeResponse {
        try Task.checkCancellation()
        let validatedClientID = try GitHubOAuthConfiguration.validateClientID(clientID)
        let trimmedScope = scope.trimmingCharacters(in: .whitespacesAndNewlines)

        var fields: [(String, String)] = [("client_id", validatedClientID)]
        if !trimmedScope.isEmpty {
            fields.append(("scope", trimmedScope))
        }

        var request = URLRequest(url: Self.deviceCodeURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = Data(Self.formURLEncoded(fields).utf8)

        let (data, response) = try await sendRequest(request)
        if let oauthError = try? JSONDecoder().decode(OAuthErrorPayload.self, from: data),
           let code = oauthError.error, !code.isEmpty {
            let mapped = mapOAuthError(code: code, description: oauthError.errorDescription)
            if response.statusCode == 404, case .networkError = mapped {
                throw GitHubOAuthError.invalidClientID
            }
            throw mapped
        }
        switch response.statusCode {
        case 200 ... 299:
            break
        case 401:
            throw GitHubOAuthError.unauthorized
        case 404:
            throw GitHubOAuthError.invalidClientID
        default:
            throw GitHubOAuthError.networkError("HTTP \(response.statusCode)")
        }

        let decoded: GitHubDeviceCodeResponse
        do {
            decoded = try JSONDecoder().decode(GitHubDeviceCodeResponse.self, from: data)
        } catch {
            throw GitHubOAuthError.networkError("GitHub 인증 코드 응답을 해석할 수 없습니다.")
        }
        guard !decoded.deviceCode.isEmpty, !decoded.userCode.isEmpty else {
            throw GitHubOAuthError.networkError("GitHub 인증 코드 응답이 비어 있습니다.")
        }
        return GitHubDeviceCodeResponse(
            deviceCode: decoded.deviceCode,
            userCode: decoded.userCode,
            verificationURI: decoded.verificationURI,
            verificationURIComplete: decoded.verificationURIComplete,
            expiresIn: decoded.expiresIn,
            interval: decoded.interval,
            receivedAt: now()
        )
    }

    public func pollAccessToken(
        clientID: String,
        deviceCode: String,
        interval: Int = 5,
        expiresAt: Date,
        sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async throws -> GitHubOAuthTokenResponse {
        let validatedClientID = try GitHubOAuthConfiguration.validateClientID(clientID)
        let trimmedDeviceCode = deviceCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedDeviceCode.isEmpty else {
            throw GitHubOAuthError.badVerificationCode
        }

        var currentInterval = max(1, interval)
        let formBody = Data(Self.formURLEncoded([
            ("client_id", validatedClientID),
            ("device_code", trimmedDeviceCode),
            ("grant_type", Self.deviceGrantType)
        ]).utf8)

        while true {
            try Task.checkCancellation()
            if now() >= expiresAt {
                throw GitHubOAuthError.deviceCodeExpired
            }

            var request = URLRequest(url: Self.accessTokenURL)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
            request.httpBody = formBody

            let (data, response) = try await sendRequest(request)
            if let oauthError = try? JSONDecoder().decode(OAuthErrorPayload.self, from: data),
               let code = oauthError.error, !code.isEmpty {
                switch code {
                case "authorization_pending":
                    try await sleep(.seconds(currentInterval))
                    continue
                case "slow_down":
                    let minimumNext = currentInterval + 5
                    currentInterval = max(minimumNext, oauthError.interval ?? minimumNext)
                    try await sleep(.seconds(currentInterval))
                    continue
                default:
                    throw mapOAuthError(code: code, description: oauthError.errorDescription)
                }
            }

            switch response.statusCode {
            case 200 ... 299:
                break
            case 401:
                throw GitHubOAuthError.unauthorized
            default:
                throw GitHubOAuthError.networkError("HTTP \(response.statusCode)")
            }

            let token: GitHubOAuthTokenResponse
            do {
                token = try JSONDecoder().decode(GitHubOAuthTokenResponse.self, from: data)
            } catch {
                throw GitHubOAuthError.networkError("GitHub 액세스 토큰 응답을 해석할 수 없습니다.")
            }
            guard !token.accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw GitHubOAuthError.unauthorized
            }
            return token
        }
    }

    public func fetchAuthenticatedUser(accessToken: String) async throws -> GitHubAuthenticatedUser {
        try Task.checkCancellation()
        let token = try validatedAccessToken(accessToken)
        var request = makeGitHubAPIRequest(url: Self.authenticatedUserURL, method: "GET", accessToken: token)
        request.httpBody = nil

        let (data, response) = try await sendRequest(request)
        try validateRESTStatus(response.statusCode, data: data)

        do {
            return try JSONDecoder().decode(GitHubAuthenticatedUser.self, from: data)
        } catch {
            throw GitHubOAuthError.networkError("GitHub 사용자 정보를 해석할 수 없습니다.")
        }
    }

    public func listWritableRepositories(
        accessToken: String,
        perPage: Int = 100
    ) async throws -> [GitHubRepositorySummary] {
        try Task.checkCancellation()
        let token = try validatedAccessToken(accessToken)
        let clampedPerPage = min(max(1, perPage), 100)
        guard var components = URLComponents(url: Self.userRepositoriesURL, resolvingAgainstBaseURL: false) else {
            throw GitHubOAuthError.networkError("GitHub 저장소 목록 URL을 구성할 수 없습니다.")
        }
        components.queryItems = [
            URLQueryItem(name: "affiliation", value: "owner,collaborator"),
            URLQueryItem(name: "sort", value: "updated"),
            URLQueryItem(name: "per_page", value: String(clampedPerPage))
        ]
        guard let url = components.url else {
            throw GitHubOAuthError.networkError("GitHub 저장소 목록 URL을 구성할 수 없습니다.")
        }

        let request = makeGitHubAPIRequest(url: url, method: "GET", accessToken: token)
        let (data, response) = try await sendRequest(request)
        try validateRESTStatus(response.statusCode, data: data)

        do {
            let repos = try JSONDecoder().decode([GitHubRepositorySummary].self, from: data)
            return repos.filter(\.canPush)
        } catch {
            throw GitHubOAuthError.networkError("GitHub 저장소 목록을 해석할 수 없습니다.")
        }
    }

    public func createPrivateRepository(
        accessToken: String,
        name: String,
        description: String = "",
        autoInit: Bool = false
    ) async throws -> GitHubRepositorySummary {
        try Task.checkCancellation()
        let token = try validatedAccessToken(accessToken)
        let validatedName = try Self.validateRepositoryName(name)

        struct CreateRepoBody: Encodable {
            let name: String
            let description: String
            let `private`: Bool
            let auto_init: Bool
        }

        var request = makeGitHubAPIRequest(url: Self.userRepositoriesURL, method: "POST", accessToken: token)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(CreateRepoBody(
            name: validatedName,
            description: description.trimmingCharacters(in: .whitespacesAndNewlines),
            private: true,
            auto_init: autoInit
        ))

        let (data, response) = try await sendRequest(request)
        if response.statusCode == 422 {
            throw parseRepositoryValidationError(data: data)
        }
        try validateRESTStatus(response.statusCode, data: data)

        let decoded: GitHubRepositorySummary
        do {
            decoded = try JSONDecoder().decode(GitHubRepositorySummary.self, from: data)
        } catch {
            throw GitHubOAuthError.networkError("생성된 GitHub 저장소 정보를 해석할 수 없습니다.")
        }
        // Newly created repositories belong to the authenticated user even when the 201 payload omits `permissions`.
        let hasExplicitPermissions = (try? JSONSerialization.jsonObject(with: data) as? [
            String: Any
        ])?["permissions"] !=
            nil
        return hasExplicitPermissions ? decoded : decoded.withCanPush(true)
    }

    public static func validateRepositoryName(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw GitHubOAuthError.validationFailed("저장소 이름을 입력해 주세요.")
        }
        guard trimmed.utf8.count <= 100 else {
            throw GitHubOAuthError.validationFailed("저장소 이름은 100자 이하여야 합니다.")
        }
        guard trimmed != ".", trimmed != "..", !trimmed.contains("..") else {
            throw GitHubOAuthError.validationFailed("저장소 이름에 사용할 수 없는 형식입니다.")
        }
        for scalar in trimmed.unicodeScalars {
            let isASCIIAlphaNum = (scalar.value >= 0x30 && scalar.value <= 0x39)
                || (scalar.value >= 0x41 && scalar.value <= 0x5A)
                || (scalar.value >= 0x61 && scalar.value <= 0x7A)
            let isAllowed = isASCIIAlphaNum || scalar == "." || scalar == "_" || scalar == "-"
            guard isAllowed else {
                throw GitHubOAuthError.validationFailed("저장소 이름은 영문, 숫자, 하이픈(-), 밑줄(_), 마침표(.)만 사용할 수 있습니다.")
            }
        }
        return trimmed
    }

    /// Generates a safe, valid GitHub repository name suggestion from a project title.
    public static func suggestedRepositoryName(from projectTitle: String) -> String {
        var result = ""
        var lastWasDash = false
        for scalar in projectTitle.lowercased().unicodeScalars {
            let isASCIIAlphaNum = (scalar.value >= 0x30 && scalar.value <= 0x39)
                || (scalar.value >= 0x61 && scalar.value <= 0x7A)
            if isASCIIAlphaNum {
                result.unicodeScalars.append(scalar)
                lastWasDash = false
            } else if !result.isEmpty, !lastWasDash {
                result.append("-")
                lastWasDash = true
            }
        }
        let cleaned = result.trimmingCharacters(in: CharacterSet(charactersIn: "-._"))
        guard !cleaned.isEmpty else {
            return "purlory-manuscript-backup"
        }
        let prefix = String(cleaned.prefix(64)).trimmingCharacters(in: CharacterSet(charactersIn: "-._"))
        if prefix.hasSuffix("-backup") {
            return prefix
        }
        return "\(prefix)-backup"
    }

    // MARK: - Private Helpers

    private struct OAuthErrorPayload: Decodable {
        let error: String?
        let errorDescription: String?
        let interval: Int?

        private enum CodingKeys: String, CodingKey {
            case error
            case errorDescription = "error_description"
            case interval
        }
    }

    private struct RESTErrorPayload: Decodable {
        struct Item: Decodable {
            let message: String?
            let code: String?
        }

        let message: String?
        let errors: [Item]?
    }

    private func validatedAccessToken(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw GitHubOAuthError.unauthorized
        }
        return trimmed
    }

    private func makeGitHubAPIRequest(url: URL, method: String, accessToken: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        return request
    }

    private func sendRequest(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            return try await transport.send(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as ProjectGitRemoteError {
            if Task.isCancelled { throw CancellationError() }
            if case .networkError(let message) = error {
                throw GitHubOAuthError.networkError(message)
            }
            throw GitHubOAuthError.networkError(error.localizedDescription)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw GitHubOAuthError.networkError(error.localizedDescription)
        }
    }

    private func validateRESTStatus(_ statusCode: Int, data: Data) throws {
        switch statusCode {
        case 200 ... 299:
            return
        case 401:
            throw GitHubOAuthError.unauthorized
        case 403:
            throw GitHubOAuthError.authorizationDenied
        case 422:
            throw parseRepositoryValidationError(data: data)
        default:
            throw GitHubOAuthError.networkError("GitHub API 요청 실패 (HTTP \(statusCode))")
        }
    }

    private func parseRepositoryValidationError(data: Data) -> GitHubOAuthError {
        if let payload = try? JSONDecoder().decode(RESTErrorPayload.self, from: data) {
            let messages = ([payload.message] + (payload.errors?.map(\.message) ?? [])).compactMap { $0 }
            if messages.contains(where: { $0.localizedCaseInsensitiveContains("already exists") }) {
                return .repositoryAlreadyExists
            }
            if let first = messages.first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                return .validationFailed("저장소 생성 실패: \(first)")
            }
        }
        return .validationFailed("저장소 생성 요청이 유효하지 않습니다.")
    }

    private func mapOAuthError(code: String, description: String?) -> GitHubOAuthError {
        switch code {
        case "access_denied":
            return .authorizationDenied
        case "expired_token":
            return .deviceCodeExpired
        case "incorrect_device_code", "bad_verification_code":
            return .badVerificationCode
        case "unauthorized_client", "unsupported_grant_type":
            return .deviceFlowDisabled
        case "incorrect_client_credentials", "invalid_client":
            return .invalidClientID
        default:
            if let description, description.localizedCaseInsensitiveContains("device flow") {
                return .deviceFlowDisabled
            }
            return .networkError(description ?? code)
        }
    }

    private static func formURLEncoded(_ fields: [(String, String)]) -> String {
        fields.map { "\(percentEncode($0.0))=\(percentEncode($0.1))" }.joined(separator: "&")
    }

    private static func percentEncode(_ string: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return string.addingPercentEncoding(withAllowedCharacters: allowed) ?? string
    }
}
