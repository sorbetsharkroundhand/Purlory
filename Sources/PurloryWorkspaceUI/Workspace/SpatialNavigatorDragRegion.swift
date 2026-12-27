import PurloryFoundation
import SwiftUI

struct SpatialNavigatorPane: View {
    @Bindable var session: ProjectSession
    @ObservedObject var requests: ProjectEditorRequests
    @Bindable var model: SpatialWorkspaceController
    var completion: CompletionController?
    let theme: PurloryTheme
    let onClose: () -> Void
    var onToggleTheme: ((NSWindow?, CGPoint?) -> Void)?
    var onOpenVersions: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onOpenEnvironment: (() -> Void)?
    var onCreateProject: ((WritingMode) -> Void)?
    var onOpenVaultManagement: (() -> Void)?

    var body: some View {
        // Sidebar sits flush on the rounded 24pt frame housing (no separate floating box).
        ProjectNavigatorView(
            session: session,
            editorRequests: requests,
            theme: theme,
            onClose: onClose,
            spatial: model,
            completion: completion,
            onToggleTheme: onToggleTheme,
            onOpenVersions: onOpenVersions,
            onOpenSettings: onOpenSettings,
            onOpenEnvironment: onOpenEnvironment,
            onCreateProject: onCreateProject,
            onOpenVaultManagement: onOpenVaultManagement
        )
        .background(
            WorkspacePaperSurface(
                theme: theme,
                identifier: "purlory.navigator.surface",
                surface: .clear,
                cornerRadius: 0
            )
        )
    }
}
