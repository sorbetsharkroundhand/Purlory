import AppKit
import PurloryFoundation
import PurloryStorage
import SwiftUI

/// Dedicated editorial sheet for configuring and running project-wide GitHub remote backup.
/// Separates one-time setup from everyday one-click backup and offers direct conflict recovery.
struct RemoteBackupSheet: View {
    @Bindable var session: ProjectSession
    let requests: ProjectEditorRequests
    @Bindable var controller: ProjectRemoteBackupController
    let theme: PurloryTheme
    let close: () -> Void
    var onToast: ((String) -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "icloud.and.arrow.up")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(theme.novelC)
                    Text("원격 백업")
                        .purloryUIFont(15, .semibold)
                        .foregroundStyle(theme.inkC)
                }
                Spacer()
                Button("닫기", action: close)
                    .buttonStyle(EditorialGhostButtonStyle(theme: theme))
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("purlory.remote.close")
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 16)

            Rectangle().fill(theme.sepC).frame(height: 1)

            ScrollView {
                RemoteBackupContentView(
                    session: session,
                    requests: requests,
                    controller: controller,
                    theme: theme,
                    onToast: onToast
                )
                .padding(22)
            }
        }
        .frame(width: 500, height: 570)
        .background(theme.editorSurfaceC)
        .foregroundStyle(theme.inkC)
        .accessibilityElement(children: .contain)
        .onAppear {
            controller.bind(session: session, requests: requests)
        }
    }
}

/// Shared remote backup experience used by both `RemoteBackupSheet` and `SettingsView`.
struct RemoteBackupContentView: View {
    private enum OAuthRepoMode: String, CaseIterable {
        case createNew
        case selectExisting
    }

    @Bindable var session: ProjectSession
    let requests: ProjectEditorRequests?
    @Bindable var controller: ProjectRemoteBackupController
    let theme: PurloryTheme
    var onToast: ((String) -> Void)?

    @State private var remoteURL = ""
    @State private var branch = "main"
    @State private var token = ""
    @State private var customMemo = ""
    @State private var showMemoField = false
    @State private var showBranchEditor = false
    @State private var showAdvancedSettings = false
    @State private var showManualFallback = false
    @State private var showClientIDEditor = false
    @State private var clientIDInput = ""
    @State private var repoMode: OAuthRepoMode = .createNew
    @State private var newRepoName = ""
    @State private var repoSearchQuery = ""
    @State private var copiedUserCode = false
    @State private var confirmingOverwrite = false
    @State private var confirmingDisconnect = false
    @State private var pendingPublicRepository: GitHubRepositorySummary?
    @State private var pendingManualPublicRepoName: String?
    @State private var localValidationError: String?

    private static let githubTokenCreationURL = URL(string: "https://github.com/settings/personal-access-tokens/new")!
    private static let githubOAuthAppCreationURL = URL(string: "https://github.com/settings/applications/new")!

    private var oauth: GitHubOAuthController {
        controller.githubOAuth
    }

    private var activeManuscriptCount: Int {
        guard let project = session.projectPresentation else { return 0 }
        return project.documents.filter {
            $0.kind == .manuscript && !project.trashedDocumentIDs.contains($0.id)
        }.count
    }

    private var parsedPreviewRepo: String? {
        let trimmed = remoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let preview = ProjectGitRemoteConfig(remoteURL: trimmed, branch: branch)
        guard (try? preview.validated()) != nil else { return nil }
        return preview.displayRepositoryName
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let conflict = controller.divergedConflict {
                conflictResolutionCard(conflict)
            } else if controller.isConfigured, let config = controller.config {
                connectedDashboard(config)
            } else {
                onboardingView
            }

            if let errorText = localValidationError ?? controller.lastErrorMessage ?? oauth.lastErrorMessage {
                feedbackBanner(errorText, isError: true)
            } else if let statusText = controller.lastStatusMessage {
                feedbackBanner(statusText, isError: false)
            }
        }
        .purloryUIFont(12)
        .onAppear {
            syncDraftFromController()
            prefillOAuthDraftsIfNeeded()
        }
        .task {
            await oauth.restoreSavedAccountIfNeeded()
        }
        .onChange(of: controller.config) { _, _ in syncDraftFromController() }
        .onChange(of: session.projectPresentation?.title) { _, _ in
            prefillOAuthDraftsIfNeeded(forceRepoName: newRepoName.trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty)
        }
        .alert(
            "이 저장소는 공개 저장소입니다",
            isPresented: Binding(
                get: { pendingPublicRepository != nil },
                set: { presented in
                    if !presented { pendingPublicRepository = nil }
                }
            ),
            presenting: pendingPublicRepository
        ) { repo in
            Button("취소", role: .cancel) {
                pendingPublicRepository = nil
            }
            Button("위험을 이해하고 연결", role: .destructive) {
                pendingPublicRepository = nil
                connectExistingOAuthRepository(repo, allowPublicRepository: true)
            }
        } message: { repo in
            Text("‘\(repo.fullName)’ 저장소에 백업한 원고는 인터넷에서 누구나 열람할 수 있습니다.\n\n미공개 집필 원고는 비공개(Private) 저장소를 사용하시길 권장합니다.")
        }
        .alert(
            "이 저장소는 공개 저장소입니다",
            isPresented: Binding(
                get: { pendingManualPublicRepoName != nil },
                set: { presented in
                    if !presented { pendingManualPublicRepoName = nil }
                }
            ),
            presenting: pendingManualPublicRepoName
        ) { _ in
            Button("취소", role: .cancel) {
                pendingManualPublicRepoName = nil
            }
            Button("위험을 이해하고 연결", role: .destructive) {
                pendingManualPublicRepoName = nil
                connectRemote(allowPublicRepository: true)
            }
        } message: { repoName in
            Text("‘\(repoName)’ 저장소에 백업한 원고는 인터넷에서 누구나 열람할 수 있습니다.\n\n미공개 집필 원고는 비공개(Private) 저장소를 사용하시길 권장합니다.")
        }
    }

    // MARK: - State 1: Onboarding (GitHub OAuth Primary + Collapsible Manual PAT)

    private var onboardingView: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .center, spacing: 8) {
                ZStack {
                    Circle()
                        .fill(theme.novelBgC)
                        .frame(width: 48, height: 48)
                    Image(systemName: "icloud.and.arrow.up")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(theme.novelC)
                }
                Text("원고를 GitHub에 안전하게 백업하세요")
                    .purloryUIFont(15, .semibold)
                    .foregroundStyle(theme.inkC)
                Text("노트와 AI 데이터는 제외하고 원고(.md)만 비공개 저장소에 올립니다.\n브라우저에서 권한만 허용하면 토큰을 복사하지 않아도 바로 연결할 수 있어요.")
                    .purloryUIFont(11.5)
                    .foregroundStyle(theme.ink2C)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 4)
            .padding(.bottom, 4)

            githubOAuthOnboardingCard

            manualPATDisclosureCard
        }
    }

    @ViewBuilder
    private var githubOAuthOnboardingCard: some View {
        switch oauth.state {
        case .signedOut, .requestingCode:
            oauthSignedOutCard
        case .awaitingAuthorization(let deviceCode):
            oauthAwaitingAuthorizationCard(deviceCode)
        case .signedIn(let user, let repositories):
            oauthSignedInRepoPickerCard(user: user, repositories: repositories)
        }
    }

    private var oauthSignedOutCard: some View {
        let isRequesting = oauth.state == .requestingCode
        return editorialCard {
            VStack(alignment: .leading, spacing: 12) {
                if oauth.hasConfiguredClientID, !showClientIDEditor {
                    HStack(spacing: 8) {
                        Image(systemName: "person.badge.key.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(theme.novelC)
                        Text("GitHub 계정으로 간편 연결")
                            .purloryUIFont(12.5, .semibold)
                        Spacer()
                        if oauth.isUsingCustomClientIDOnly {
                            Button("Client ID 변경") {
                                clientIDInput = oauth.customClientID
                                showClientIDEditor = true
                            }
                            .buttonStyle(EditorialGhostButtonStyle(theme: theme))
                        }
                    }

                    Text(
                        "브라우저에서 GitHub 권한 허용 페이지를 열고, 저장소 생성 또는 선택만으로 설정을 끝냅니다. 개인 접근 토큰(PAT)을 직접 발급하거나 붙여넣을 필요가 없습니다."
                    )
                    .purloryUIFont(11)
                    .foregroundStyle(theme.ink2C)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)

                    Button {
                        localValidationError = nil
                        oauth.startBrowserAuthorization()
                    } label: {
                        HStack(spacing: 8) {
                            if isRequesting {
                                ProgressView().controlSize(.small).tint(.white)
                            } else {
                                Image(systemName: "safari")
                            }
                            Text(isRequesting ? "GitHub 인증 코드 발급 중…" : "GitHub로 권한 허용하고 연결")
                                .purloryUIFont(13, .semibold)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                    }
                    .buttonStyle(EditorialPrimaryButtonStyle(theme: theme))
                    .disabled(isRequesting || controller.isSyncing)
                    .accessibilityIdentifier("purlory.remote.oauth.start")
                } else {
                    HStack {
                        Image(systemName: "key.horizontal.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(theme.novelC)
                        Text("GitHub OAuth 앱 연결")
                            .purloryUIFont(12.5, .semibold)
                        Spacer()
                        Button {
                            NSWorkspace.shared.open(Self.githubOAuthAppCreationURL)
                        } label: {
                            HStack(spacing: 3) {
                                Text("GitHub OAuth 앱 만들기")
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 9, weight: .semibold))
                            }
                            .purloryUIFont(10.5, .medium)
                            .foregroundStyle(theme.novelC)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(theme.novelBgC, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }

                    Text(
                        "이 빌드에는 기본 GitHub OAuth Client ID가 포함되어 있지 않습니다. GitHub OAuth 앱에서 ‘Enable Device Flow’를 켠 뒤 공개 Client ID(Ov23…)만 붙여넣으세요. Client Secret은 필요하지 않습니다."
                    )
                    .purloryUIFont(11)
                    .foregroundStyle(theme.ink2C)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)

                    editorialTextField("Ov23li… (GitHub OAuth Client ID)", text: $clientIDInput)
                        .accessibilityIdentifier("purlory.remote.oauth.client-id")

                    HStack(spacing: 8) {
                        Button {
                            localValidationError = nil
                            if oauth.saveCustomClientID(clientIDInput) {
                                showClientIDEditor = false
                            }
                        } label: {
                            Text("저장하고 계속")
                                .purloryUIFont(12, .semibold)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                        }
                        .buttonStyle(EditorialPrimaryButtonStyle(theme: theme))
                        .disabled(clientIDInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("purlory.remote.oauth.save-client-id")

                        if showClientIDEditor {
                            Button("취소") {
                                showClientIDEditor = false
                                oauth.clearError()
                            }
                            .buttonStyle(EditorialGhostButtonStyle(theme: theme))
                        }
                        Spacer()
                    }
                }
            }
        }
    }

    private func oauthAwaitingAuthorizationCard(_ deviceCode: GitHubDeviceCodeResponse) -> some View {
        editorialCard(borderColor: theme.novelC.opacity(0.45)) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("브라우저에서 권한 허용 대기 중…")
                        .purloryUIFont(12.5, .semibold)
                        .foregroundStyle(theme.inkC)
                    Spacer()
                }

                Text("열린 GitHub 페이지에 아래 8자리 코드를 붙여넣고 권한을 허용해 주세요. 코드는 클립보드에 자동으로 복사되었습니다.")
                    .purloryUIFont(11)
                    .foregroundStyle(theme.ink2C)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)

                HStack {
                    Spacer()
                    Text(deviceCode.userCode)
                        .font(.system(size: 22, weight: .bold, design: .monospaced))
                        .tracking(2.5)
                        .foregroundStyle(theme.inkC)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("purlory.remote.oauth.user-code")
                    Spacer()
                }
                .padding(.vertical, 12)
                .background(theme.editorSurfaceC, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(theme.sepStrongC, lineWidth: 1)
                )

                HStack(spacing: 8) {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(deviceCode.userCode, forType: .string)
                        copiedUserCode = true
                        onToast?("인증 코드(\(deviceCode.userCode))를 복사했습니다")
                    } label: {
                        Label(
                            copiedUserCode ? "복사됨" : "코드 복사",
                            systemImage: copiedUserCode ? "checkmark" : "doc.on.doc"
                        )
                    }
                    .buttonStyle(EditorialSecondaryButtonStyle(theme: theme))
                    .accessibilityIdentifier("purlory.remote.oauth.copy-code")

                    Button {
                        NSWorkspace.shared.open(deviceCode.verificationURIComplete ?? deviceCode.verificationURI)
                    } label: {
                        Label("GitHub 인증 페이지 다시 열기", systemImage: "safari")
                    }
                    .buttonStyle(EditorialSecondaryButtonStyle(theme: theme))
                    .accessibilityIdentifier("purlory.remote.oauth.open-browser")

                    Spacer()

                    Button("취소") {
                        copiedUserCode = false
                        oauth.cancelAuthorization()
                    }
                    .buttonStyle(EditorialGhostButtonStyle(theme: theme))
                    .accessibilityIdentifier("purlory.remote.oauth.cancel")
                }
            }
        }
    }

    private func oauthSignedInRepoPickerCard(
        user: GitHubAuthenticatedUser,
        repositories: [GitHubRepositorySummary]
    ) -> some View {
        let filteredRepos = filteredRepositories(repositories)
        return editorialCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "person.crop.circle.badge.checkmark")
                        .font(.system(size: 14))
                        .foregroundStyle(theme.novelC)
                    HStack(spacing: 5) {
                        Text("@\(user.login)")
                            .purloryUIFont(12.5, .semibold)
                            .foregroundStyle(theme.inkC)
                        Text("GitHub 연결됨")
                            .purloryUIFont(10, .medium)
                            .foregroundStyle(theme.novelC)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(theme.novelBgC, in: Capsule())
                    }
                    Spacer()
                    Button("로그아웃") {
                        localValidationError = nil
                        Task { @MainActor in await oauth.signOut() }
                    }
                    .buttonStyle(EditorialGhostButtonStyle(theme: theme))
                    .disabled(controller.isSyncing || oauth.isCreatingRepository)
                    .accessibilityIdentifier("purlory.remote.oauth.sign-out")
                }

                Rectangle().fill(theme.sepC).frame(height: 1)

                HStack(spacing: 6) {
                    repoModeButton(
                        .createNew,
                        title: "새 비공개 저장소 바로 만들기",
                        identifier: "purlory.remote.oauth.mode.create"
                    )
                    repoModeButton(.selectExisting, title: "기존 저장소 선택", identifier: "purlory.remote.oauth.mode.select")
                }

                if repoMode == .createNew {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Text("새 저장소 이름")
                                .purloryUIFont(11, .medium)
                                .foregroundStyle(theme.ink2C)
                            Label("비공개(Private)", systemImage: "lock.fill")
                                .purloryUIFont(10, .medium)
                                .foregroundStyle(theme.ink3C)
                        }

                        editorialTextField("my-novel-backup", text: $newRepoName)
                            .accessibilityIdentifier("purlory.remote.oauth.new-repo-name")

                        Text(
                            "내 GitHub 계정(@\(user.login))에 비공개 저장소를 만들고 원고 \(activeManuscriptCount)편의 백업 대상으로 바로 연결합니다."
                        )
                        .purloryUIFont(10.5)
                        .foregroundStyle(theme.ink3C)
                        .fixedSize(horizontal: false, vertical: true)

                        Button {
                            createAndConnectOAuthRepository()
                        } label: {
                            HStack(spacing: 8) {
                                if oauth.isCreatingRepository || controller.isSyncing {
                                    ProgressView().controlSize(.small).tint(.white)
                                } else {
                                    Image(systemName: "lock.icloud")
                                }
                                Text(oauth.isCreatingRepository || controller
                                    .isSyncing ? "저장소 만들고 연결 중…" : "비공개 저장소 만들고 연결")
                                    .purloryUIFont(12.5, .semibold)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                        }
                        .buttonStyle(EditorialPrimaryButtonStyle(theme: theme))
                        .disabled(
                            oauth.isCreatingRepository
                                || controller.isSyncing
                                || newRepoName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        )
                        .accessibilityIdentifier("purlory.remote.oauth.create-connect")
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            editorialTextField("저장소 이름 검색…", text: $repoSearchQuery)
                                .accessibilityIdentifier("purlory.remote.oauth.repo-search")
                            Button {
                                Task { @MainActor in await oauth.refreshRepositories() }
                            } label: {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(theme.ink2C)
                                    .frame(width: 32, height: 32)
                                    .background(theme.hoverC, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .disabled(oauth.isLoadingRepositories)
                            .help("저장소 목록 새로고침")
                        }

                        if oauth.isLoadingRepositories, repositories.isEmpty {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("저장소 목록을 불러오는 중…")
                                    .purloryUIFont(11)
                                    .foregroundStyle(theme.ink3C)
                            }
                            .padding(.vertical, 12)
                        } else if filteredRepos.isEmpty {
                            Text(repositories.isEmpty
                                ? "쓰기 권한이 있는 저장소가 없습니다. 위에서 새 비공개 저장소를 바로 만들어 보세요."
                                : "검색어와 일치하는 저장소가 없습니다.")
                                .purloryUIFont(11)
                                .foregroundStyle(theme.ink3C)
                                .padding(.vertical, 10)
                        } else {
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 6) {
                                    ForEach(filteredRepos) { repo in
                                        HStack(spacing: 8) {
                                            Image(systemName: repo.isPrivate ? "lock.fill" : "globe")
                                                .font(.system(size: 11))
                                                .foregroundStyle(repo.isPrivate ? theme.novelC : theme.ink3C)
                                                .frame(width: 16)
                                            VStack(alignment: .leading, spacing: 2) {
                                                HStack(spacing: 5) {
                                                    Text(repo.fullName)
                                                        .purloryUIFont(11.5, .medium)
                                                        .foregroundStyle(theme.inkC)
                                                        .lineLimit(1)
                                                    if !repo.isPrivate {
                                                        Text("공개")
                                                            .purloryUIFont(9.5, .semibold)
                                                            .foregroundStyle(theme.dangerC)
                                                            .padding(.horizontal, 5)
                                                            .padding(.vertical, 1)
                                                            .background(theme.dangerBgC, in: Capsule())
                                                    }
                                                }
                                                Text(repo.defaultBranch)
                                                    .purloryUIFont(10)
                                                    .foregroundStyle(theme.ink3C)
                                            }
                                            Spacer(minLength: 6)
                                            Button("이 저장소에 연결") {
                                                if repo.isPrivate {
                                                    connectExistingOAuthRepository(repo)
                                                } else {
                                                    pendingPublicRepository = repo
                                                }
                                            }
                                            .buttonStyle(EditorialSecondaryButtonStyle(theme: theme))
                                            .disabled(controller.isSyncing)
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 8)
                                        .background(
                                            theme.editorSurfaceC,
                                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .stroke(theme.sepC, lineWidth: 1)
                                        )
                                    }
                                }
                            }
                            .frame(maxHeight: 190)
                        }
                    }
                }
            }
        }
    }

    private func repoModeButton(_ mode: OAuthRepoMode, title: String, identifier: String) -> some View {
        let selected = repoMode == mode
        return Button {
            repoMode = mode
        } label: {
            Text(title)
                .purloryUIFont(11, selected ? .semibold : .regular)
                .foregroundStyle(selected ? theme.novelC : theme.ink2C)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(selected ? theme.novelBgC : theme.hoverC,
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(selected ? theme.novelC.opacity(0.35) : .clear, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }

    private var manualPATDisclosureCard: some View {
        editorialCard {
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    withAnimation(.easeOut(duration: 0.16)) { showManualFallback.toggle() }
                } label: {
                    HStack {
                        Label("고급: 토큰(PAT) 또는 다른 Git 서버 직접 입력", systemImage: "terminal")
                            .purloryUIFont(11.5, .medium)
                            .foregroundStyle(theme.ink2C)
                        Spacer()
                        Image(systemName: showManualFallback ? "chevron.up" : "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(theme.ink3C)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("purlory.remote.manual.toggle")

                if showManualFallback {
                    Rectangle().fill(theme.sepC).frame(height: 1)

                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            stepBadge("1")
                            Text("원격 저장소 주소 (GitHub · GitLab · Codeberg 등)")
                                .purloryUIFont(11.5, .semibold)
                            Spacer()
                            Button {
                                showBranchEditor.toggle()
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "arrow.triangle.branch")
                                    Text(branch.trimmingCharacters(in: .whitespacesAndNewlines)
                                        .isEmpty ? "main" : branch)
                                }
                                .purloryUIFont(10.5, .medium)
                                .foregroundStyle(theme.ink2C)
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(theme.hoverC, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .help("대상 브랜치 변경")
                        }

                        editorialTextField("https://github.com/아이디/저장소.git", text: $remoteURL)
                            .accessibilityIdentifier("purlory.remote.url")

                        if let repoName = parsedPreviewRepo {
                            HStack(spacing: 6) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(theme.novelC)
                                    .font(.system(size: 11))
                                Text(repoName)
                                    .purloryUIFont(11, .medium)
                                    .foregroundStyle(theme.inkC)
                                Text("· 원고 \(activeManuscriptCount)편 대상")
                                    .purloryUIFont(11)
                                    .foregroundStyle(theme.ink3C)
                            }
                        }

                        if showBranchEditor {
                            HStack(spacing: 8) {
                                Text("브랜치")
                                    .purloryUIFont(11)
                                    .foregroundStyle(theme.ink2C)
                                editorialTextField("main", text: $branch)
                                    .frame(maxWidth: 180)
                                    .accessibilityIdentifier("purlory.remote.branch")
                            }
                        }

                        HStack {
                            stepBadge("2")
                            Text("접근 토큰 (PAT)")
                                .purloryUIFont(11.5, .semibold)
                            Spacer()
                            Button {
                                NSWorkspace.shared.open(Self.githubTokenCreationURL)
                            } label: {
                                HStack(spacing: 3) {
                                    Text("토큰 만들기")
                                    Image(systemName: "arrow.up.right")
                                        .font(.system(size: 9, weight: .semibold))
                                }
                                .purloryUIFont(10.5, .medium)
                                .foregroundStyle(theme.novelC)
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(theme.novelBgC, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.top, 2)

                        editorialSecureField(
                            controller.hasStoredToken
                                ? "Keychain에 토큰이 저장되어 있습니다 (교체 시 입력)"
                                : "github_pat_… 또는 ghp_… 붙여넣기",
                            text: $token
                        )
                        .accessibilityIdentifier("purlory.remote.token")

                        HStack(spacing: 5) {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(theme.ink3C)
                            Text("토큰은 이 Mac의 Keychain에만 저장되며 프로젝트 파일에는 남지 않습니다. (Contents: Read and write 권한 필요)")
                                .purloryUIFont(10.5)
                                .foregroundStyle(theme.ink3C)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Button {
                            connectRemote()
                        } label: {
                            HStack(spacing: 8) {
                                if controller.isSyncing {
                                    ProgressView().controlSize(.small).tint(.white)
                                } else {
                                    Image(systemName: "checkmark.icloud")
                                }
                                Text(controller.isSyncing ? "연결 확인 중…" : "연결 확인하고 시작하기")
                                    .purloryUIFont(12.5, .semibold)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                        }
                        .buttonStyle(EditorialPrimaryButtonStyle(theme: theme))
                        .disabled(controller.isSyncing || !canAttemptConnect)
                        .accessibilityIdentifier("purlory.remote.connect")
                    }
                }
            }
        }
    }

    // MARK: - State 2: Connected Dashboard

    private func connectedDashboard(_ config: ProjectGitRemoteConfig) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            // Hero Status Card
            editorialCard {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top, spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(theme.novelBgC)
                                .frame(width: 38, height: 38)
                            Image(systemName: controller
                                .isSyncing ? "arrow.triangle.2.circlepath" : "checkmark.icloud.fill")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(theme.novelC)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(config.shortRepositoryName)
                                    .purloryUIFont(14, .semibold)
                                    .foregroundStyle(theme.inkC)
                                Text(config.branch)
                                    .purloryUIFont(10.5, .medium)
                                    .foregroundStyle(theme.novelC)
                                    .padding(.horizontal, 7).padding(.vertical, 2)
                                    .background(theme.novelBgC, in: Capsule())
                                if config.authMethod == .oauth {
                                    Text("GitHub OAuth")
                                        .purloryUIFont(10, .medium)
                                        .foregroundStyle(theme.ink2C)
                                        .padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(theme.hoverC, in: Capsule())
                                }
                            }
                            Text(config.displayRepositoryName)
                                .purloryUIFont(11)
                                .foregroundStyle(theme.ink3C)
                                .lineLimit(1)
                        }
                        Spacer()
                        if let webURL = config.webURL {
                            Button {
                                NSWorkspace.shared.open(webURL)
                            } label: {
                                HStack(spacing: 3) {
                                    Text("GitHub")
                                    Image(systemName: "arrow.up.right")
                                        .font(.system(size: 9, weight: .semibold))
                                }
                                .purloryUIFont(11, .medium)
                                .foregroundStyle(theme.ink2C)
                                .padding(.horizontal, 9).padding(.vertical, 5)
                                .background(theme.hoverC, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Rectangle().fill(theme.sepC).frame(height: 1)

                    // Metadata Strip
                    HStack(spacing: 12) {
                        Label("원고 \(activeManuscriptCount)편", systemImage: "doc.text")
                            .purloryUIFont(11)
                            .foregroundStyle(theme.ink2C)
                        if let sha = config.lastPushedCommitSHA {
                            Label(String(sha.prefix(7)), systemImage: "number")
                                .purloryUIFont(11)
                                .foregroundStyle(theme.ink2C)
                        }
                        Spacer()
                        if let lastAt = config.lastPushedAt {
                            Text("마지막 백업 · \(lastAt.formatted(.relative(presentation: .named)))")
                                .purloryUIFont(11)
                                .foregroundStyle(theme.ink3C)
                        } else {
                            Text("아직 백업 전")
                                .purloryUIFont(11)
                                .foregroundStyle(theme.ink3C)
                        }
                    }

                    // Optional Memo & One-Click Backup (when opened from workspace with active editor requests)
                    if requests != nil {
                        if showMemoField {
                            editorialTextField("백업 메모 (비워두면 자동 요약)", text: $customMemo)
                                .accessibilityIdentifier("purlory.remote.memo")
                        }

                        HStack(spacing: 8) {
                            Button {
                                triggerBackup()
                            } label: {
                                HStack(spacing: 7) {
                                    if controller.isSyncing {
                                        ProgressView().controlSize(.small).tint(.white)
                                    } else {
                                        Image(systemName: "arrow.up.circle.fill")
                                    }
                                    Text(controller.isSyncing ? "백업 중…" : "지금 원고 백업하기")
                                        .purloryUIFont(12.5, .semibold)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                            }
                            .buttonStyle(EditorialPrimaryButtonStyle(theme: theme))
                            .disabled(controller.isSyncing || !session.isEditorEditable)
                            .accessibilityIdentifier("purlory.remote.backup-now")

                            Button {
                                withAnimation(.easeOut(duration: 0.16)) { showMemoField.toggle() }
                            } label: {
                                Image(systemName: showMemoField ? "text.bubble.fill" : "text.bubble")
                                    .font(.system(size: 13))
                                    .foregroundStyle(showMemoField ? theme.novelC : theme.ink2C)
                                    .frame(width: 36, height: 35)
                                    .background(showMemoField ? theme.novelBgC : theme.hoverC,
                                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .help("백업 메모 직접 입력")
                        }
                    } else {
                        Text("집필 도구의 ‘지금 백업’ 버튼으로 원고를 즉시 백업할 수 있습니다.")
                            .purloryUIFont(11)
                            .foregroundStyle(theme.ink3C)
                    }
                }
            }

            // Auto-Backup Card (Obsidian Git inspired)
            editorialCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("자동 백업", systemImage: "clock.arrow.2.circlepath")
                            .purloryUIFont(12, .semibold)
                        Spacer()
                        Text(autoBackupDescription(config.autoBackupPolicy))
                            .purloryUIFont(10.5)
                            .foregroundStyle(theme.ink3C)
                    }

                    HStack(spacing: 6) {
                        ForEach(ProjectGitAutoBackupPolicy.allCases, id: \.self) { policy in
                            let selected = config.autoBackupPolicy == policy
                            Button {
                                Task { @MainActor in
                                    await controller.updateAutoBackupPolicy(policy, session: session)
                                }
                            } label: {
                                Text(autoBackupLabel(policy))
                                    .purloryUIFont(11, selected ? .semibold : .regular)
                                    .foregroundStyle(selected ? theme.novelC : theme.ink2C)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                                    .background(selected ? theme.novelBgC : theme.hoverC,
                                                in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .stroke(selected ? theme.novelC.opacity(0.35) : .clear, lineWidth: 1)
                                    )
                            }
                            .buttonStyle(.plain)
                            .disabled(controller.isSyncing)
                        }
                    }

                    Text("한글 입력 중이거나 변경 사항이 없을 때는 자동으로 건너뜁니다.")
                        .purloryUIFont(10.5)
                        .foregroundStyle(theme.ink3C)
                }
            }

            // Collapsible Connection Settings (keeps everyday UI calm & uncluttered)
            editorialCard {
                VStack(alignment: .leading, spacing: 10) {
                    Button {
                        withAnimation(.easeOut(duration: 0.16)) { showAdvancedSettings.toggle() }
                    } label: {
                        HStack {
                            Label("연결 설정 변경", systemImage: "slider.horizontal.3")
                                .purloryUIFont(12, .medium)
                                .foregroundStyle(theme.ink2C)
                            Spacer()
                            Image(systemName: showAdvancedSettings ? "chevron.up" : "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(theme.ink3C)
                        }
                    }
                    .buttonStyle(.plain)

                    if showAdvancedSettings {
                        Rectangle().fill(theme.sepC).frame(height: 1)
                        VStack(alignment: .leading, spacing: 8) {
                            Text("저장소 URL").purloryUIFont(10.5, .medium).foregroundStyle(theme.ink2C)
                            editorialTextField("https://github.com/아이디/저장소.git", text: $remoteURL)
                            Text("브랜치").purloryUIFont(10.5, .medium).foregroundStyle(theme.ink2C)
                            editorialTextField("main", text: $branch)
                            Text("토큰 교체 (비워두면 Keychain 토큰 유지)").purloryUIFont(10.5, .medium)
                                .foregroundStyle(theme.ink2C)
                            editorialSecureField("새 GitHub PAT 입력", text: $token)

                            HStack(spacing: 8) {
                                Button("변경 저장 및 확인") { connectRemote() }
                                    .buttonStyle(EditorialSecondaryButtonStyle(theme: theme))
                                    .disabled(controller.isSyncing || remoteURL
                                        .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                                Spacer()

                                if confirmingDisconnect {
                                    Button("정말 해제") {
                                        confirmingDisconnect = false
                                        Task { @MainActor in await controller.disconnect(session: session) }
                                    }
                                    .buttonStyle(EditorialDangerButtonStyle(theme: theme))
                                    Button("취소") { confirmingDisconnect = false }
                                        .buttonStyle(EditorialGhostButtonStyle(theme: theme))
                                } else {
                                    Button("연결 해제") { confirmingDisconnect = true }
                                        .buttonStyle(EditorialDangerButtonStyle(theme: theme))
                                        .disabled(controller.isSyncing)
                                }
                            }
                            .padding(.top, 4)
                        }
                    }
                }
            }
        }
    }

    // MARK: - State 3: Actionable Conflict Resolution (No Dead-End Errors)

    private func conflictResolutionCard(_ conflict: ProjectRemoteBackupController.DivergedConflict) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            editorialCard(borderColor: theme.warningC.opacity(0.45)) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(theme.warningC)
                        Text("원격 ‘\(conflict.branch)’에 다른 기록이 있습니다")
                            .purloryUIFont(13.5, .semibold)
                    }
                    Text(
                        "원격 저장소에 이 Mac에 없는 커밋(\(conflict.remoteSHA.prefix(7)))이 있어 기존 내용을 실수로 지우지 않도록 백업을 멈췄습니다. 원하시는 방식을 선택해 바로 해결하세요."
                    )
                    .purloryUIFont(11.5)
                    .foregroundStyle(theme.ink2C)
                    .lineSpacing(3)
                }
            }

            // Option 1: Safe backup branch (Recommended)
            Button {
                resolveConflict(policy: .createBackupBranch(conflict.suggestedBackupBranch))
            } label: {
                HStack(alignment: .center, spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(theme.novelBgC)
                            .frame(width: 34, height: 34)
                        Image(systemName: "arrow.triangle.branch")
                            .foregroundStyle(theme.novelC)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("새 브랜치로 안전하게 올리기")
                                .purloryUIFont(12.5, .semibold)
                                .foregroundStyle(theme.inkC)
                            Text("추천")
                                .purloryUIFont(9.5, .semibold)
                                .foregroundStyle(theme.novelC)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(theme.novelBgC, in: Capsule())
                        }
                        Text("원격 ‘\(conflict.branch)’를 건드리지 않고 ‘\(conflict.suggestedBackupBranch)’ 브랜치에 백업합니다.")
                            .purloryUIFont(11)
                            .foregroundStyle(theme.ink2C)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.ink3C)
                }
                .padding(12)
                .background(theme.cardSurfaceC, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(theme.novelC.opacity(0.4), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .disabled(controller.isSyncing || requests == nil)
            .accessibilityIdentifier("purlory.remote.conflict.new-branch")

            // Option 2: Explicit Overwrite (Force Push with confirmation)
            editorialCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(theme.dangerBgC)
                                .frame(width: 34, height: 34)
                            Image(systemName: "arrow.up.to.line")
                                .foregroundStyle(theme.dangerC)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text("현재 내 원고로 원격 ‘\(conflict.branch)’ 덮어쓰기")
                                .purloryUIFont(12.5, .semibold)
                                .foregroundStyle(theme.inkC)
                            Text("원격 저장소에 초기 README나 테스트 커밋만 있다면 이 선택으로 바로 교체할 수 있습니다.")
                                .purloryUIFont(11)
                                .foregroundStyle(theme.ink2C)
                        }
                        Spacer()
                    }

                    if confirmingOverwrite {
                        HStack(spacing: 8) {
                            Text("원격 ‘\(conflict.branch)’의 기존 기록을 현재 원고로 교체합니다.")
                                .purloryUIFont(11, .medium)
                                .foregroundStyle(theme.dangerC)
                            Spacer()
                            Button("취소") { confirmingOverwrite = false }
                                .buttonStyle(EditorialGhostButtonStyle(theme: theme))
                            Button("덮어쓰기 실행") {
                                confirmingOverwrite = false
                                resolveConflict(policy: .overwriteRemote)
                            }
                            .buttonStyle(EditorialDangerButtonStyle(theme: theme))
                            .disabled(controller.isSyncing || requests == nil)
                            .accessibilityIdentifier("purlory.remote.conflict.overwrite-confirm")
                        }
                    } else {
                        HStack {
                            Spacer()
                            Button("덮어쓰기 선택…") { confirmingOverwrite = true }
                                .buttonStyle(EditorialDangerButtonStyle(theme: theme))
                                .disabled(controller.isSyncing || requests == nil)
                                .accessibilityIdentifier("purlory.remote.conflict.overwrite")
                        }
                    }
                }
            }

            HStack(spacing: 8) {
                if let webURL = conflict.webURL {
                    Button {
                        NSWorkspace.shared.open(webURL)
                    } label: {
                        Label("GitHub에서 기존 내용 확인", systemImage: "safari")
                    }
                    .buttonStyle(EditorialSecondaryButtonStyle(theme: theme))
                }
                Spacer()
                Button("나중에 해결") {
                    confirmingOverwrite = false
                    controller.clearConflict()
                }
                .buttonStyle(EditorialGhostButtonStyle(theme: theme))
            }
        }
    }

    // MARK: - Editorial Components

    private func editorialCard<Content: View>(
        borderColor: Color? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.cardSurfaceC, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(borderColor ?? theme.sepStrongC, lineWidth: 1)
            )
    }

    private func stepBadge(_ text: String) -> some View {
        Text(text)
            .purloryUIFont(10, .bold)
            .foregroundStyle(theme.novelC)
            .frame(width: 18, height: 18)
            .background(theme.novelBgC, in: Circle())
    }

    private func editorialTextField(_ placeholder: String, text: Binding<String>) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.plain)
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(theme.editorSurfaceC, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(theme.sepStrongC, lineWidth: 1)
            )
    }

    private func editorialSecureField(_ placeholder: String, text: Binding<String>) -> some View {
        SecureField(placeholder, text: text)
            .textFieldStyle(.plain)
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(theme.editorSurfaceC, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(theme.sepStrongC, lineWidth: 1)
            )
    }

    private func feedbackBanner(_ text: String, isError: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(isError ? theme.dangerC : theme.novelC)
                .padding(.top, 1)
            Text(text)
                .purloryUIFont(11.5)
                .foregroundStyle(isError ? theme.dangerC : theme.ink2C)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(isError ? theme.dangerBgC : theme.novelBgC,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - Actions

    private var canAttemptConnect: Bool {
        let hasURL = !remoteURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasToken = controller.hasStoredToken || !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return hasURL && hasToken
    }

    private func filteredRepositories(_ repositories: [GitHubRepositorySummary]) -> [GitHubRepositorySummary] {
        let query = repoSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return repositories }
        return repositories.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || $0.fullName.localizedCaseInsensitiveContains(query)
        }
    }

    private func syncDraftFromController() {
        if let config = controller.config {
            remoteURL = config.remoteURL
            branch = config.branch
        } else if branch.isEmpty {
            branch = "main"
        }
    }

    private func prefillOAuthDraftsIfNeeded(forceRepoName: Bool = false) {
        if clientIDInput.isEmpty {
            clientIDInput = oauth.customClientID
        }
        if forceRepoName || newRepoName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let projectTitle = session.projectPresentation?.title ?? ""
            newRepoName = GitHubOAuthClient.suggestedRepositoryName(from: projectTitle)
        }
    }

    private func createAndConnectOAuthRepository() {
        localValidationError = nil
        let targetName = newRepoName.trimmingCharacters(in: .whitespacesAndNewlines)
        let projectTitle = session.projectPresentation?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let description = projectTitle.isEmpty
            ? "Purlory manuscript backup"
            : "Purlory manuscript backup: \(projectTitle)"
        let currentPolicy = controller.config?.autoBackupPolicy ?? .manual

        Task { @MainActor in
            do {
                guard let credentials = await oauth.currentAccessToken() else {
                    localValidationError = GitHubOAuthError.unauthorized.localizedDescription
                    return
                }
                let created = try await oauth.createPrivateRepository(
                    name: targetName,
                    description: description
                )
                _ = try await controller.connectWithGitHubOAuth(
                    repository: created,
                    branch: created.defaultBranch,
                    accessToken: credentials.token,
                    username: credentials.login,
                    autoBackupPolicy: currentPolicy,
                    session: session,
                    verifyConnection: false
                )
                onToast?("새 비공개 저장소(\(created.name))에 연결되었습니다")
            } catch {
                localValidationError = error.localizedDescription
            }
        }
    }

    private func connectExistingOAuthRepository(
        _ repository: GitHubRepositorySummary,
        allowPublicRepository: Bool = false
    ) {
        localValidationError = nil
        let currentPolicy = controller.config?.autoBackupPolicy ?? .manual

        Task { @MainActor in
            do {
                guard let credentials = await oauth.currentAccessToken() else {
                    localValidationError = GitHubOAuthError.unauthorized.localizedDescription
                    return
                }
                _ = try await controller.connectWithGitHubOAuth(
                    repository: repository,
                    branch: repository.defaultBranch,
                    accessToken: credentials.token,
                    username: credentials.login,
                    autoBackupPolicy: currentPolicy,
                    allowPublicRepository: allowPublicRepository,
                    session: session,
                    verifyConnection: true
                )
                onToast?("GitHub 저장소(\(repository.name))에 연결되었습니다")
            } catch {
                localValidationError = error.localizedDescription
            }
        }
    }

    private func connectRemote(allowPublicRepository: Bool = false) {
        localValidationError = nil
        let targetURL = remoteURL
        let targetBranch = branch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "main" : branch
        let enteredToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let currentPolicy = controller.config?.autoBackupPolicy ?? .manual
        Task { @MainActor in
            do {
                _ = try await controller.connectAndSave(
                    remoteURL: targetURL,
                    branch: targetBranch,
                    token: enteredToken.isEmpty ? nil : enteredToken,
                    autoBackupPolicy: currentPolicy,
                    allowPublicRepository: allowPublicRepository,
                    session: session
                )
                token = ""
                showAdvancedSettings = false
                onToast?("원격 저장소에 연결되었습니다")
            } catch ProjectGitRemoteError.publicRepositoryConfirmationRequired(let fullName) {
                pendingManualPublicRepoName = fullName
            } catch {
                localValidationError = error.localizedDescription
            }
        }
    }

    private func triggerBackup() {
        guard let requests else { return }
        localValidationError = nil
        let memo = customMemo
        Task { @MainActor in
            let result = await controller.backupNow(
                message: memo,
                session: session,
                requests: requests,
                onToast: onToast
            )
            if result != nil {
                customMemo = ""
                showMemoField = false
            }
        }
    }

    private func resolveConflict(policy: ProjectGitPushConflictPolicy) {
        guard let requests else { return }
        localValidationError = nil
        Task { @MainActor in
            _ = await controller.backupNow(
                conflictPolicy: policy,
                session: session,
                requests: requests,
                onToast: onToast
            )
        }
    }

    private func autoBackupLabel(_ policy: ProjectGitAutoBackupPolicy) -> String {
        switch policy {
        case .manual: "수동"
        case .every10Minutes: "10분마다"
        case .every30Minutes: "30분마다"
        case .onClose: "앱 닫을 때"
        }
    }

    private func autoBackupDescription(_ policy: ProjectGitAutoBackupPolicy) -> String {
        switch policy {
        case .manual: "직접 누를 때만 백업"
        case .every10Minutes: "집필 중 10분 간격"
        case .every30Minutes: "집필 중 30분 간격"
        case .onClose: "종료 시 자동 백업"
        }
    }
}

// MARK: - Editorial Button Styles

struct EditorialPrimaryButtonStyle: ButtonStyle {
    let theme: PurloryTheme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white)
            .background(
                theme.novelC.opacity(isEnabled ? (configuration.isPressed ? 0.82 : 1.0) : 0.42),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
    }
}

struct EditorialSecondaryButtonStyle: ButtonStyle {
    let theme: PurloryTheme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .purloryUIFont(11.5, .medium)
            .foregroundStyle(theme.inkC.opacity(isEnabled ? 1 : 0.45))
            .padding(.horizontal, 11).padding(.vertical, 6)
            .background(
                theme.hoverC.opacity(configuration.isPressed ? 1.5 : 1),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(theme.sepStrongC, lineWidth: 1)
            )
    }
}

struct EditorialDangerButtonStyle: ButtonStyle {
    let theme: PurloryTheme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .purloryUIFont(11.5, .medium)
            .foregroundStyle(theme.dangerC.opacity(isEnabled ? 1 : 0.45))
            .padding(.horizontal, 11).padding(.vertical, 6)
            .background(
                theme.dangerBgC.opacity(configuration.isPressed ? 1.3 : 1),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
    }
}

struct EditorialGhostButtonStyle: ButtonStyle {
    let theme: PurloryTheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .purloryUIFont(11.5, .medium)
            .foregroundStyle(theme.ink2C)
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(
                configuration.isPressed ? theme.hoverC : .clear,
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
    }
}
