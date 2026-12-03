import AppKit
import SwiftUI
import XCTest
@testable import PurloryCore
@testable import PurloryDocumentEngine
@testable import PurloryFoundation
@testable import PurloryIntelligence
@testable import PurloryStorage
@testable import PurloryWorkspaceUI

@MainActor
final class Phase1ATypoAndPureMarkdownTests: XCTestCase {
    func testLineHeightMultipleScalesProportionallyAcrossFontSizes() {
        XCTAssertEqual(CompletionSettings.defaultLineHeightMultiple, 1.62, accuracy: 0.0001)
        XCTAssertEqual(CompletionSettings.resolvedLineSpacing(fontSize: 18.5, multiple: 1.62), 11.5, accuracy: 0.0001)

        for fontSize in [14.0, 18.5, 24.0, 30.0] {
            let spacing = CompletionSettings.resolvedLineSpacing(fontSize: fontSize, multiple: 1.62)
            let ratio = (fontSize + spacing) / fontSize
            XCTAssertEqual(ratio, 1.62, accuracy: 0.03, "Font size \(fontSize)pt distorted line height ratio to \(ratio)")
        }
    }

    func testLegacyFixedLineSpacingMigratesToMultiplierOnce() {
        let suite = "purlory-phase1a-legacy-migration-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(18.5, forKey: "editor.fontSize")
        defaults.set(11.5, forKey: "editor.lineSpacing")
        let defaultSettings = CompletionSettings(defaults: defaults)
        XCTAssertEqual(defaultSettings.lineHeightMultiple, 1.62, accuracy: 0.0001)
        XCTAssertEqual(defaults.double(forKey: "editor.lineHeightMultiple"), 1.62, accuracy: 0.0001)

        let suite2 = "purlory-phase1a-legacy-migration-2-\(UUID().uuidString)"
        let defaults2 = UserDefaults(suiteName: suite2)!
        defer { defaults2.removePersistentDomain(forName: suite2) }

        defaults2.set(25.0, forKey: "editor.fontSize")
        defaults2.set(7.0, forKey: "editor.lineSpacing")
        let customSettings = CompletionSettings(defaults: defaults2)
        XCTAssertEqual(customSettings.lineHeightMultiple, 1.28, accuracy: 0.0001)
        XCTAssertEqual(defaults2.double(forKey: "editor.lineHeightMultiple"), 1.28, accuracy: 0.0001)

        // Subsequent edits to legacy editor.lineSpacing must be ignored once editor.lineHeightMultiple exists.
        defaults2.set(20.0, forKey: "editor.lineSpacing")
        let reloaded = CompletionSettings(defaults: defaults2)
        XCTAssertEqual(reloaded.lineHeightMultiple, 1.28, accuracy: 0.0001)
    }

    func testLineHeightMultipleClampsAndRoundsWithoutFloatDrift() {
        let suite = "purlory-phase1a-clamp-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = CompletionSettings(defaults: defaults)
        settings.lineHeightMultiple = 0.5
        XCTAssertEqual(settings.lineHeightMultiple, 1.25, accuracy: 0.0001)

        settings.lineHeightMultiple = 3.0
        XCTAssertEqual(settings.lineHeightMultiple, 2.10, accuracy: 0.0001)

        settings.lineHeightMultiple = 1.60 + 0.05
        XCTAssertEqual(settings.lineHeightMultiple, 1.65)
        XCTAssertEqual(defaults.double(forKey: "editor.lineHeightMultiple"), 1.65)
    }

    func testSelectionToolbarExposesOnlyPureMarkdownAndPolishActions() async throws {
        let h = try await FramedWorkspaceHarness(width: 860, reduceMotion: true)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)
        h.fixture.session.updateSelectedDocumentBody("서식을 적용할 문장.")
        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        editor.setSelectedRange(NSRange(location: 0, length: 3))
        editor.updateSelectionToolbar()
        try await Task.sleep(for: .milliseconds(300))

        let toolbar = try XCTUnwrap(editor.workspaceSelectionPanel?.contentView)
        let controls = h.elements(in: toolbar)
        for identifier in ["strikethrough", "highlight", "link", "quote", "polish"] {
            XCTAssertTrue(
                controls.contains { $0.accessibilityIdentifier() == "purlory.selection.\(identifier)" },
                "Missing pure Markdown control \(identifier)"
            )
        }
        for retired in ["font-size.smaller", "font-size.value", "font-size.larger", "color.default", "color.FF453A"] {
            XCTAssertFalse(
                controls.contains { $0.accessibilityIdentifier() == "purlory.selection.\(retired)" },
                "Retired HTML control \(retired) must not be present"
            )
        }
    }

    func testLegacyFontAndAlignMarkdownStillLoadsAndRoundTrips() throws {
        let editor = BlockTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 800))
        editor.textStorage?.delegate = editor
        let legacy = "<p align=\"center\"><font color=\"#FF453A\" size=\"22\">레거시 본문</font></p>"
        editor.load(markdown: legacy)

        XCTAssertEqual(editor.string, "레거시 본문")
        let storage = try XCTUnwrap(editor.textStorage)
        let attrs = storage.attributes(at: 0, effectiveRange: nil)
        XCTAssertEqual(attrs[.purloryAlign] as? String, "center")
        XCTAssertEqual(attrs[.purloryColor] as? String, "FF453A")
        XCTAssertEqual(attrs[.purloryFontSize] as? Double, 22)
        let style = try XCTUnwrap(attrs[.paragraphStyle] as? NSParagraphStyle)
        XCTAssertEqual(style.alignment, .center)
        XCTAssertEqual((attrs[.foregroundColor] as? NSColor)?.hexValue, 0xFF453A)
        XCTAssertEqual((attrs[.font] as? NSFont)?.pointSize ?? 0, 22, accuracy: 0.1)
        XCTAssertEqual(editor.serialize(), legacy)
    }

    func testChangingLineHeightPreservesInlineAndMultilineMathThroughEditSaveAndReload() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true, mode: .fiction)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)

        let initial = "앞 $x^2$ 뒤\n$$\na + b\ne + f\nc + d\n$$"
        h.fixture.session.updateSelectedDocumentBody(initial)
        let editor = try await h.editor()
        await h.layout()

        let storage = try XCTUnwrap(editor.textStorage)
        var initialAttachmentCount = 0
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length), options: []) { value, _, _ in
            if value is MathAtomAttachment { initialAttachmentCount += 1 }
        }
        XCTAssertEqual(initialAttachmentCount, 1)

        h.completion.settings.lineHeightMultiple = 1.75
        let expectedSpacing = CGFloat(CompletionSettings.resolvedLineSpacing(
            fontSize: h.completion.settings.editorFontSize,
            multiple: 1.75
        ))
        for _ in 0..<50 {
            await h.layout()
            if abs(editor.lineSpacing - expectedSpacing) < 0.01 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(editor.lineSpacing, expectedSpacing, accuracy: 0.01)

        var attachmentAfterRestyle = 0
        var mathFlagAfterRestyle = 0
        var delimsAfterRestyle: [String] = []
        let ns = editor.string as NSString
        var loc = 0
        while loc < ns.length {
            let para = ns.paragraphRange(for: NSRange(location: loc, length: 0))
            if let delim = storage.attribute(.purloryMathDelim, at: para.location, effectiveRange: nil) as? String {
                delimsAfterRestyle.append(delim)
            }
            loc = para.upperBound
        }
        storage.enumerateAttributes(in: NSRange(location: 0, length: storage.length), options: []) { attrs, _, _ in
            if attrs[.attachment] is MathAtomAttachment { attachmentAfterRestyle += 1 }
            if attrs[.purloryMath] as? Bool == true { mathFlagAfterRestyle += 1 }
        }
        XCTAssertEqual(attachmentAfterRestyle, 1, "restyleAll must preserve MathAtomAttachment")
        XCTAssertEqual(mathFlagAfterRestyle, 1, "restyleAll must preserve .purloryMath")
        XCTAssertEqual(delimsAfterRestyle, ["open", "mid", "mid", "mid", "close"], "restyleAll must preserve .purloryMathDelim")

        h.window.makeFirstResponder(editor)
        let tailRange = ns.range(of: "뒤")
        XCTAssertNotEqual(tailRange.location, NSNotFound)
        editor.setSelectedRange(NSRange(location: NSMaxRange(tailRange), length: 0))
        editor.insertText("!", replacementRange: editor.selectedRange())
        await h.layout()

        try await h.fixture.session.saveNow()
        let reloaded = try await h.fixture.store.load(id: h.fixture.project.id)
        let documentID = try XCTUnwrap(h.initialDocumentID)
        let savedDoc = try XCTUnwrap(reloaded.documents.first { $0.id == documentID })
        XCTAssertEqual(savedDoc.body, "앞 $x^2$ 뒤!\n$$\na + b\ne + f\nc + d\n$$")
    }

    func testTypingImmediatelyAfterInlineMathDoesNotCopyAttachment() throws {
        let editor = BlockTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 800))
        editor.textStorage?.delegate = editor
        editor.load(markdown: "앞 $x^2$")

        let storage = try XCTUnwrap(editor.textStorage)
        var atomUpperBound: Int?
        storage.enumerateAttribute(.purloryMath, in: NSRange(location: 0, length: storage.length), options: []) { value, range, _ in
            if value as? Bool == true { atomUpperBound = NSMaxRange(range) }
        }
        let caret = try XCTUnwrap(atomUpperBound)
        editor.setSelectedRange(NSRange(location: caret, length: 0))
        editor.syncTypingAttributes()

        XCTAssertNil(editor.typingAttributes[.attachment])
        XCTAssertNil(editor.typingAttributes[.purloryMath])
    }

    func testIncreaseContrastNotificationRefreshesOpenDocumentLinkColors() async throws {
        let editorView = PurloryBlockEditor(
            text: .constant("[링크](https://example.com)"),
            theme: .claudeLight,
            documentIdentity: .legacy(UUID())
        )
        let host = NSHostingView(rootView: editorView)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }

        func findTextView(in view: NSView) -> BlockTextView? {
            (view as? BlockTextView) ?? view.subviews.lazy.compactMap(findTextView).first
        }
        for _ in 0..<15 {
            host.layoutSubtreeIfNeeded()
            await Task.yield()
        }
        let textView = try XCTUnwrap(findTextView(in: host))
        let storage = try XCTUnwrap(textView.textStorage)

        var contrastEnabled = false
        textView.systemIncreaseContrast = { contrastEnabled }
        textView.restyleAll()

        let normalSyntax = storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        let normalLabel = storage.attribute(.foregroundColor, at: 1, effectiveRange: nil) as? NSColor
        XCTAssertEqual(normalSyntax, PurloryTheme.claudeLight.linkSyntaxColor(increaseContrast: false))
        XCTAssertEqual(normalLabel, PurloryTheme.claudeLight.linkLabelColor(increaseContrast: false))

        contrastEnabled = true
        NSWorkspace.shared.notificationCenter.post(
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: NSWorkspace.shared
        )
        try await Task.sleep(for: .milliseconds(50))

        let highSyntax = storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        let highLabel = storage.attribute(.foregroundColor, at: 1, effectiveRange: nil) as? NSColor
        XCTAssertEqual(highSyntax, PurloryTheme.claudeLight.linkSyntaxColor(increaseContrast: true))
        XCTAssertEqual(highLabel, PurloryTheme.claudeLight.linkLabelColor(increaseContrast: true))
    }

    func testLineHeightSteppingResetAndCorruptKeyIdempotency() {
        let suite = "purlory-phase1a-reset-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = CompletionSettings(defaults: defaults)
        XCTAssertTrue(settings.isDefaultLineHeightMultiple)

        for _ in 0..<20 {
            settings.adjustLineHeightMultiple(by: CompletionSettings.lineHeightMultipleStep)
        }
        XCTAssertEqual(settings.lineHeightMultiple, 2.10, accuracy: 0.0001)
        XCTAssertFalse(settings.isDefaultLineHeightMultiple)

        for _ in 0..<10 {
            settings.adjustLineHeightMultiple(by: -CompletionSettings.lineHeightMultipleStep)
        }
        XCTAssertEqual(settings.lineHeightMultiple, 1.60, accuracy: 0.0001)

        settings.resetLineHeightMultiple()
        XCTAssertEqual(settings.lineHeightMultiple, 1.62, accuracy: 0.0001)
        XCTAssertTrue(settings.isDefaultLineHeightMultiple)

        let corruptSuite = "purlory-phase1a-corrupt-\(UUID().uuidString)"
        let corruptDefaults = UserDefaults(suiteName: corruptSuite)!
        defer { corruptDefaults.removePersistentDomain(forName: corruptSuite) }
        corruptDefaults.set("corrupt", forKey: "editor.lineHeightMultiple")
        corruptDefaults.set(7.0, forKey: "editor.lineSpacing")
        corruptDefaults.set(25.0, forKey: "editor.fontSize")

        let repaired = CompletionSettings(defaults: corruptDefaults)
        XCTAssertEqual(repaired.lineHeightMultiple, 1.62, accuracy: 0.0001)
        XCTAssertEqual(corruptDefaults.double(forKey: "editor.lineHeightMultiple"), 1.62, accuracy: 0.0001)
    }

    func testSelectionPolishAndQuickCommandResolveActivePresetTheme() async throws {
        let suite = "purlory-phase1a-theme-resolve-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let palette = PaletteSettings(defaults: defaults)
        palette.preset = .claude
        XCTAssertEqual(PurloryCommands.resolvedTheme(palette: palette, effectiveDark: false), .claudeLight)
        XCTAssertEqual(PurloryCommands.resolvedTheme(palette: palette, effectiveDark: true), .claudeDark)

        let h = try await FramedWorkspaceHarness(appearance: .dark, reduceMotion: true)
        defer {
            WorkspaceAssistancePanel.active?.close()
            h.close()
        }
        h.window.makeKeyAndOrderFront(nil)
        h.fixture.session.updateSelectedDocumentBody("다듬을 문장입니다.")
        let editor = try await h.editor()
        editor.palette = .claudeDark
        editor.setSelectedRange(NSRange(location: 0, length: 4))

        let model = WorkspaceAssistance(
            session: h.fixture.session,
            requests: h.requests,
            margin: LivingMarginModel()
        ) { _, _ in
            AskAnswerGeneration { emit in try emit("다듬은 문장입니다.") }
        }
        _ = await model.runInline(.polish, editor: editor)
        XCTAssertEqual(WorkspaceAssistancePanel.activeTheme, .claudeDark)
    }
}
