import AppKit
import SwiftUI

struct WorkspaceSpatialChrome: View {
    @Bindable var session: ProjectSession
    @Bindable var model: SpatialWorkspaceController
    let theme: PurloryTheme

    var body: some View {
        WorkspaceWindowChrome(projectTitle: session.projectPresentation?.title ?? "프로젝트", theme: theme,
                              trailingInset: 16, documentTitle: session.selectedDocumentPresentation?.title,
                              openCount: model.layout.openDocuments.count, glass: true)
            .contextMenu {
                if let mode = session.projectPresentation?.mode {
                    ForEach(WorkspaceModePresentation.options(for: mode)) { option in
                        Button(option.label) { session.selectWorkspaceMode(option.mode) }
                    }
                }
            }
            .opacity(model.whisperTyping ? 0 : 0.001)
            .allowsHitTesting(!model.whisperTyping)
            .animation(WorkspaceHTMLStyle.animation(WorkspaceHTMLStyle.quickDuration), value: model.whisperTyping)
    }
}
