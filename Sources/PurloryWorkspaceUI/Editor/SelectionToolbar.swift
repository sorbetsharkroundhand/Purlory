import AppKit
import PurloryDocumentEngine
import PurloryInference
import SwiftUI

/// 서식 툴바 액션 — `BlockTextView.perform(_:)`이 처리한다.
enum SelectionToolbarAction {
    /// 블록 전환 (같은 블록을 다시 누르면 본문으로 토글).
    case block(PurloryBlock)
    case toggleBold
    case toggleItalic
    case toggleStrikethrough
    case toggleHighlight
    case toggleCode
    case insertLink
}

/// 툴바 버튼 하이라이트용 — 선택 시작 위치의 현재 서식 상태.
struct SelectionStyleState: Equatable {
    var block: PurloryBlock = .p
    var bold = false
    var italic = false
    var strikethrough = false
    var highlight = false
    var code = false
}

/// 드래그 선택 위에 뜨는 플로팅 서식 툴바 (리퀴드 글래스 필 — 단축키 필과 동일 톤).
struct SelectionToolbarView: View {
    let theme: PurloryTheme
    let state: SelectionStyleState
    let onAction: (SelectionToolbarAction) -> Void
    var onAnnotate: (() -> Void)?
    var onPolish: (() -> Void)?

    var body: some View {
        // Keep formatting controls restricted to pure Markdown markers and block conversion.
        HStack(spacing: 2) {
            textButton("B", weight: .bold, active: state.bold, help: "굵게 (⌘B / **텍스트**)") {
                onAction(.toggleBold)
            }
            textButton("I", italic: true, active: state.italic, help: "기울임 (⌘I / *텍스트*)") {
                onAction(.toggleItalic)
            }
            iconButton(
                "strikethrough",
                active: state.strikethrough, help: "취소선 (⇧⌘X / ~~텍스트~~)",
                id: "purlory.selection.strikethrough"
            ) { onAction(.toggleStrikethrough) }
            iconButton(
                "highlighter",
                active: state.highlight, help: "형광펜 (⇧⌘H / ==텍스트==)",
                id: "purlory.selection.highlight"
            ) { onAction(.toggleHighlight) }
            iconButton(
                "chevron.left.forwardslash.chevron.right",
                active: state.code, help: "인라인 코드 (⌘⇧C / `텍스트`)"
            ) { onAction(.toggleCode) }
            iconButton(
                "link",
                active: false, help: "링크 삽입 (⌘L / [텍스트](주소))",
                id: "purlory.selection.link"
            ) { onAction(.insertLink) }
            if let onAnnotate {
                iconButton("note.text.badge.plus", active: false, help: "선택 구절 메모",
                           id: "purlory.selection.annotation", action: onAnnotate)
            }
            if let onPolish {
                divider
                iconButton("text.quote", active: state.block == .quote, help: "인용", id: "purlory.selection.quote") {
                    onAction(.block(state.block == .quote ? .p : .quote))
                }
                iconButton(
                    "wand.and.stars",
                    active: false,
                    help: "선택한 문장 다듬기",
                    tint: theme.novelC,
                    id: "purlory.selection.polish",
                    action: onPolish
                )
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(theme.pillC)
                .background(
                    .ultraThinMaterial,
                    in: RoundedRectangle(cornerRadius: 13, style: .continuous)
                )
        )
        .fixedSize()
    }

    // MARK: 구성 요소

    private var divider: some View {
        theme.sepStrongC.frame(width: 1, height: 14).padding(.horizontal, 2)
    }

    private func textButton(
        _ label: String, weight: Font.Weight = .semibold, italic: Bool = false,
        active: Bool, help: String, id: String = "", action: @escaping () -> Void
    ) -> some View {
        ToolbarButton(theme: theme, active: active, help: help, id: id, action: action) {
            Text(label)
                .font(PurloryFonts.serifUI(11, weight))
                .italic(italic)
        }
    }

    private func iconButton(
        _ systemName: String, active: Bool, help: String, tint: Color? = nil, id: String = "",
        action: @escaping () -> Void
    ) -> some View {
        ToolbarButton(theme: theme, active: active, help: help, id: id, tint: tint, action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11, weight: .semibold))
        }
    }
}

/// 툴바 공용 버튼 — hover/활성 배경.
private struct ToolbarButton<Label: View>: View {
    let theme: PurloryTheme
    let active: Bool
    let help: String
    var id: String = ""
    var value: String = ""
    var width: CGFloat = 24
    var tint: Color?
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            label()
                .foregroundStyle(active ? theme.blueC : (tint ?? theme.inkC))
                .frame(width: width, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(active ? theme.activeBgC : (hovered ? theme.hoverC : .clear))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help)
        .accessibilityLabel(help)
        .accessibilityIdentifier(id)
        .accessibilityValue(value)
        .background(WorkspaceAccessibilityProbe(identifier: id, label: help, value: value))
    }
}

final class WorkspaceSelectionPanel: NSPanel {
    override var canBecomeKey: Bool {
        true
    }

    override var canBecomeMain: Bool {
        false
    }
}
