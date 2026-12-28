import AppKit
import PurloryDocumentEngine

/// Document metadata is edited separately so the body, IME and undo stack stay intact.
final class ManuscriptTitleField: NSTextField, NSTextFieldDelegate {
    private var original = ""
    private var rename: ((String) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        drawsBackground = false
        focusRingType = .none
        // Single-line cell mode draws the Korean serif above the editable field.
        maximumNumberOfLines = 1
        lineBreakMode = .byTruncatingTail
        font = PurloryFonts.serif(29, weight: .bold)
        placeholderString = "제목 없음"
        delegate = self
        setAccessibilityIdentifier("purlory.document.title")
        setAccessibilityLabel("문서 제목")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("ManuscriptTitleField is created programmatically")
    }

    func configure(title: String, editable: Bool, theme: PurloryTheme, rename: @escaping (String) -> Void) {
        isEditable = editable
        textColor = theme.ink
        guard currentEditor() == nil else { return }
        self.rename = rename
        original = title
        if stringValue != title { stringValue = title }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        let value = stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value != original else {
            stringValue = original
            return
        }
        stringValue = value
        rename?(value)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard command == #selector(cancelOperation(_:)), !textView.hasMarkedText() else { return false }
        textView.string = original
        window?.makeFirstResponder(superview)
        return true
    }
}
