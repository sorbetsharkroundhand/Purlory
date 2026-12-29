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
            textButton(
                "S",
                active: state.strikethrough,
                help: "취소선 (⇧⌘X / ~~텍스트~~)",
                id: "purlory.selection.strikethrough"
            ) {
                onAction(.toggleStrikethrough)
            }
            ToolbarButton(theme: theme, active: state.code, help: "인라인 코드 (⌘⇧C / `텍스트`)", action: {
                onAction(.toggleCode)
            }) { Text("</>").font(.system(size: 11, design: .monospaced)) }
            divider
            ToolbarButton(
                theme: theme,
                active: state.block == .h2,
                help: "제목 2",
                id: "purlory.selection.h2",
                width: 32,
                action: {
                    onAction(.block(state.block == .h2 ? .p : .h2))
                }
            ) { Text("H2").font(.system(size: 11, weight: .medium, design: .monospaced)) }
            iconButton("text.quote", active: state.block == .quote, help: "인용", id: "purlory.selection.quote") {
                onAction(.block(state.block == .quote ? .p : .quote))
            }
            iconButton(
                "link",
                active: false, help: "링크 삽입 (⌘L / [텍스트](주소))",
                id: "purlory.selection.link"
            ) { onAction(.insertLink) }
            if onAnnotate != nil || onPolish != nil { divider }
            if let onAnnotate {
                ToolbarButton(
                    theme: theme,
                    active: true,
                    help: "선택 구절 메모",
                    id: "purlory.selection.annotation",
                    width: 60.25,
                    action: onAnnotate
                ) {
                    HStack(spacing: 4) { Image(systemName: "square.and.pencil").font(.system(size: 13))
                        Text("메모").font(.system(size: 11.5, weight: .semibold))
                    }
                }
            }
            if let onPolish {
                ToolbarButton(
                    theme: theme,
                    active: false,
                    help: "선택한 문장 다듬기",
                    id: "purlory.selection.polish",
                    width: 71.25,
                    action: onPolish
                ) {
                    HStack(spacing: 4) { Image(systemName: "sparkles").font(.system(size: 13))
                        Text("다듬기").font(.system(size: 11.5, weight: .medium))
                    }
                }
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 36)
        .background(theme.pillC, in: Capsule())
        .overlay(Capsule().strokeBorder(theme.sepStrongC, lineWidth: 0.5))
        .fixedSize()
    }

    // MARK: 구성 요소

    private var divider: some View {
        theme.sepStrongC.frame(width: 1, height: 16).padding(.horizontal, 4)
    }

    private func textButton(
        _ label: String, weight: Font.Weight = .regular, italic: Bool = false,
        active: Bool, help: String, id: String = "", action: @escaping () -> Void
    ) -> some View {
        ToolbarButton(theme: theme, active: active, help: help, id: id, action: action) {
            Text(label)
                .font(PurloryFonts.serifUI(17, weight))
                .italic(italic)
                .strikethrough(label == "S")
        }
    }

    private func iconButton(
        _ systemName: String, active: Bool, help: String, tint: Color? = nil, id: String = "",
        action: @escaping () -> Void
    ) -> some View {
        ToolbarButton(theme: theme, active: active, help: help, id: id, tint: tint, action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13, weight: .medium))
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
    var width: CGFloat = 28
    var tint: Color?
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            label()
                .foregroundStyle(active ? theme.blueC : (tint ?? theme.inkC))
                .frame(width: width, height: width >= 60 ? 26 : 28)
                .background(
                    Capsule()
                        .fill(active ? theme.activeBgC : (hovered ? theme.hoverC : .clear))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(WorkspacePillButtonStyle())
        .animation(reduceMotion ? nil : WorkspaceHTMLStyle.animation(0.12), value: hovered)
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
