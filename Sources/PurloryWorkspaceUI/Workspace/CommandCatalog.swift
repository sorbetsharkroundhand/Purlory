import SwiftUI

enum CommandCatalog {
    enum Category: String, CaseIterable {
        case all = "전체", document = "문서", navigation = "검색·이동", ghost = "Ghost", markdown = "Markdown"
    }

    enum Shortcut: CaseIterable {
        case newDocument
        case fiction
        case general
        case save
        case openBeside
        case export
        case printDocument
        case bold
        case italic
        case strike
        case highlight
        case inlineCode
        case link
        case body
        case heading1
        case heading2
        case heading3
        case heading4
        case heading5
        case heading6
        case bullets
        case numbered
        case paragraphUp
        case paragraphDown
        case image
        case sourceMode
        case palette
        case ask
        case returnToWriting
        case find
        case next
        case previous
        case projectSearch
        case sidebar
        case focus
        case larger
        case smaller
        case reset

        var binding: KeyboardShortcut {
            switch self {
            case .newDocument: KeyboardShortcut("n", modifiers: .command)
            case .fiction: KeyboardShortcut("n", modifiers: [.command, .shift])
            case .general: KeyboardShortcut("n", modifiers: [.command, .option])
            case .save: KeyboardShortcut("s", modifiers: .command)
            case .openBeside: KeyboardShortcut("o", modifiers: [.option, .command])
            case .export: KeyboardShortcut("e", modifiers: [.command, .shift])
            case .printDocument: KeyboardShortcut("p", modifiers: .command)
            case .bold: KeyboardShortcut("b", modifiers: .command)
            case .italic: KeyboardShortcut("i", modifiers: .command)
            case .strike: KeyboardShortcut("x", modifiers: [.command, .shift])
            case .highlight: KeyboardShortcut("h", modifiers: [.command, .shift])
            case .inlineCode: KeyboardShortcut("c", modifiers: [.command, .shift])
            case .link: KeyboardShortcut("l", modifiers: .command)
            case .body: KeyboardShortcut("0", modifiers: [.command, .option])
            case .heading1: KeyboardShortcut("1", modifiers: [.command, .option])
            case .heading2: KeyboardShortcut("2", modifiers: [.command, .option])
            case .heading3: KeyboardShortcut("3", modifiers: [.command, .option])
            case .heading4: KeyboardShortcut("4", modifiers: [.command, .option])
            case .heading5: KeyboardShortcut("5", modifiers: [.command, .option])
            case .heading6: KeyboardShortcut("6", modifiers: [.command, .option])
            case .bullets: KeyboardShortcut("8", modifiers: [.command, .shift])
            case .numbered: KeyboardShortcut("7", modifiers: [.command, .shift])
            case .paragraphUp: KeyboardShortcut(.upArrow, modifiers: [.option, .command])
            case .paragraphDown: KeyboardShortcut(.downArrow, modifiers: [.option, .command])
            case .image: KeyboardShortcut("i", modifiers: [.command, .shift])
            case .sourceMode: KeyboardShortcut("/", modifiers: .command)
            case .palette: KeyboardShortcut("p", modifiers: [.command, .shift])
            case .ask: KeyboardShortcut("k", modifiers: [.command, .option])
            case .returnToWriting: KeyboardShortcut("k", modifiers: [.command, .shift])
            case .find: KeyboardShortcut("f", modifiers: .command)
            case .next: KeyboardShortcut("g", modifiers: .command)
            case .previous: KeyboardShortcut("g", modifiers: [.command, .shift])
            case .projectSearch: KeyboardShortcut("f", modifiers: [.command, .shift])
            case .sidebar: KeyboardShortcut("s", modifiers: [.command, .control])
            case .focus: KeyboardShortcut("d", modifiers: [.command, .shift])
            case .larger: KeyboardShortcut("+", modifiers: .command)
            case .smaller: KeyboardShortcut("-", modifiers: .command)
            case .reset: KeyboardShortcut("0", modifiers: .command)
            }
        }

        var label: String {
            let shortcut = binding
            let modifiers = shortcut.modifiers
            var text = ""
            if modifiers.contains(.control) { text += "⌃" }
            if modifiers.contains(.option) { text += "⌥" }
            if modifiers.contains(.shift) { text += "⇧" }
            if modifiers.contains(.command) { text += "⌘" }
            switch shortcut.key {
            case .upArrow: text += "↑"
            case .downArrow: text += "↓"
            case "-": text += "−"
            default: text += String(shortcut.key.character).uppercased()
            }
            return text
        }
    }

    private static func labels(_ shortcuts: Shortcut...) -> String {
        shortcuts.map(\.label).joined(separator: " / ")
    }

    static let find = (Shortcut.find.label, "현재 문서부터 프로젝트까지 검색")
    static let ghost = [("Tab", "전체 수락"), ("→", "한 어절 수락"), ("Esc", "제안 닫기")]
    static let groups: [(Category, String, [(String, String)])] = [
        (.document, "문서 명령", [
            (Shortcut.newDocument.label, "새 문서 만들기"), (Shortcut.openBeside.label, "나란히 열기"), (
                Shortcut.save.label,
                "저장"
            ),
            (Shortcut.export.label, "내보내기"), (Shortcut.printDocument.label, "인쇄"), (Shortcut.image.label, "이미지 삽입"),
            (labels(.larger, .smaller, .reset), "글자 크기 조절")
        ]),
        (.navigation, "검색 및 이동", [
            find, (labels(.next, .previous), "다음 · 이전 찾기"), (Shortcut.projectSearch.label, "프로젝트 검색"),
            (Shortcut.palette.label, "명령 팔레트 열기"), (Shortcut.returnToWriting.label, "이전 집필 위치로 돌아가기"),
            (Shortcut.ask.label, "원문 확인·질문"), (Shortcut.focus.label, "집중 모드")
        ]),
        (.ghost, "Ghost 및 로컬 제안", ghost),
        (.markdown, "Markdown · 수식 서식", [
            (labels(.bold, .italic, .inlineCode), "굵게 · 기울임 · 인라인 코드"),
            (Shortcut.heading1.label + "~6 / " + Shortcut.body.label, "제목 1~6 · 본문"), (
                labels(.paragraphUp, .paragraphDown),
                "문단 위·아래 이동"
            )
        ])
    ]
}
