import Foundation

enum CommandCatalog {
    enum Category: String, CaseIterable {
        case all = "전체", document = "문서", navigation = "검색·이동", ghost = "Ghost", markdown = "Markdown"
    }

    static let find = ("⌘F", "현재 문서부터 프로젝트까지 검색")
    static let ghost = [("Tab", "전체 수락"), ("→", "한 단어"), ("Esc", "닫기")]
    static let groups: [(Category, String, [(String, String)])] = [
        (.document, "문서 명령", [
            ("⌘N", "새 문서 만들기"), ("⌥⌘O", "나란히 열기"), ("⌘S", "저장"),
            ("⇧⌘E", "내보내기"), ("⌘P", "인쇄"), ("⇧⌘I", "이미지 삽입"),
            ("⌘+ / ⌘− / ⌘0", "글자 크기 조절")
        ]),
        (.navigation, "검색 및 이동", [
            find, ("⌘G / ⇧⌘G", "다음 · 이전 찾기"), ("⇧⌘F", "프로젝트 검색"),
            ("⇧⌘P", "명령 팔레트 열기"), ("⇧⌘K", "이전 집필 위치로 돌아가기"),
            ("⌥⌘K", "원문 확인·질문"), ("⇧⌘D", "집중 모드")
        ]),
        (.ghost, "Ghost 및 로컬 제안", ghost),
        (.markdown, "Markdown · 수식 서식", [
            ("⌘B / ⌘I / ⇧⌘C", "굵게 · 기울임 · 인라인 코드"),
            ("⌥⌘1~6 / ⌥⌘0", "제목 1~6 · 본문"), ("⌥⌘↑ / ⌥⌘↓", "문단 위·아래 이동")
        ])
    ]
}
