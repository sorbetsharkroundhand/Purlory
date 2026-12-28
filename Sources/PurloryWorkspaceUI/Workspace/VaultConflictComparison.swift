import AppKit
import PurloryDocumentEngine
import PurloryStorage
import SwiftUI

/// Read-only projections shared by the two providers. Decisions and revision checks remain provider-owned.
struct VaultConflictComparison {
    struct Column {
        let heading: String
        let text: String

        init(_ heading: String, _ value: String?, missing: String? = nil) {
            self.heading = heading
            if let missing { text = missing }
            else if let value { text = value.isEmpty ? "(파일이 비어 있음)" : value }
            else { text = "(바이너리 데이터)" }
        }
    }

    let columns: [Column]
    let firstChange: Int

    init(external conflict: VaultV2Conflict) {
        self.init([
            Column("이 앱에서 편집 중인 내용", conflict.localUnsavedBody),
            Column("디스크의 외부 파일 내용 (Obsidian/Finder)", conflict.externalDiskBody,
                   missing: conflict.isExternalDeletion ? "(외부에서 파일이 삭제됨)" : nil)
        ])
    }

    init(cloud conflict: VaultCloudKitConflict) {
        self.init([
            Column("이 기기 원고", conflict.localText),
            Column("다른 기기 원고", conflict.remoteText, missing: conflict.isRemoteDeletion ? "(다른 기기에서 삭제됨)" : nil)
        ])
    }

    init(rebaseline preview: VaultCloudKitRebaselinePreview) {
        self.init([
            Column("보존된 로컬 초안", preview.localDraftText),
            Column("현재 디스크 파일", preview.currentDiskText, missing: preview.diskExists ? nil : "(디스크 파일 없음)"),
            Column("다른 기기 원고", preview.remoteText, missing: preview.isRemoteDeletion ? "(다른 기기에서 삭제됨)" : nil)
        ])
    }

    private init(_ columns: [Column]) {
        self.columns = columns
        let first = columns[0].text
        firstChange = columns.dropFirst().compactMap { column -> Int? in
            guard !first.utf8.elementsEqual(column.text.utf8) else { return nil }
            return first.commonPrefix(with: column.text, options: .literal).utf16.count
        }.min() ?? 0
    }
}

struct VaultConflictComparisonView: View {
    let comparison: VaultConflictComparison
    let theme: PurloryTheme

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(comparison.columns.indices, id: \.self) { index in
                let column = comparison.columns[index]
                VStack(alignment: .leading, spacing: 6) {
                    Text(column.heading)
                        .purloryUIFont(11, .semibold)
                        .foregroundStyle(index == 0 ? theme.blueC : theme.warningC)
                        .frame(minHeight: 20)
                    VaultConflictText(column: column, offset: comparison.firstChange,
                                      color: index == 0 ? theme.ink : theme.ink2)
                        .frame(height: comparison.columns
                            .contains { $0.text.utf16.count > 64 || $0.text.contains("\n") } ? 154 : 44)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(
                    Color(nsColor: theme.activeToolSurface),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
            }
        }
    }
}

/// Keep all text available for inspection and selection even in book-length conflicts.
private struct VaultConflictText: NSViewRepresentable {
    let column: VaultConflictComparison.Column
    let offset: Int
    let color: NSColor

    final class Reader: NSTextView {
        var pendingOffset: Int?
        override func layout() {
            super.layout()
            guard let pendingOffset, visibleRect.width > 0, visibleRect.height > 0 else { return }
            self.pendingOffset = nil
            let source = string as NSString
            let target = pendingOffset < source.length
                ? source.rangeOfComposedCharacterSequence(at: pendingOffset)
                : NSRange(location: source.length, length: 0)
            scrollRangeToVisible(target)
        }
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let reader = Reader(frame: scroll.contentView.bounds)
        reader.isEditable = false
        reader.isSelectable = true
        reader.drawsBackground = false
        reader.isVerticallyResizable = true
        reader.isHorizontallyResizable = false
        reader.autoresizingMask = [.width]
        reader.textContainer?.widthTracksTextView = true
        reader.textContainer?.lineFragmentPadding = 0
        reader.textContainerInset = .zero
        reader.font = PurloryFonts.serif(13)
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = 22
        reader.defaultParagraphStyle = paragraph
        scroll.documentView = reader
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let reader = scroll.documentView as? Reader else { return }
        reader.setAccessibilityLabel(column.heading)
        reader.textColor = color
        guard !reader.string.utf8.elementsEqual(column.text.utf8) else { return }
        reader.string = column.text
        reader.pendingOffset = offset
        reader.needsLayout = true
    }
}
