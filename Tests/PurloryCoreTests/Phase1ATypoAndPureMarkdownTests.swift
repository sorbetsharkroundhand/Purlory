import AppKit
import Combine
@testable import PurloryCore
@testable import PurloryDocumentEngine
@testable import PurloryFoundation
@testable import PurloryIntelligence
@testable import PurloryStorage
@testable import PurloryWorkspaceUI
import SwiftUI
import XCTest

@MainActor
final class Phase1ATypoAndPureMarkdownTests: XCTestCase {
    func testLineHeightMultipleScalesProportionallyAcrossFontSizes() {
        XCTAssertEqual(CompletionSettings.defaultLineHeightMultiple, 1.62, accuracy: 0.0001)
        XCTAssertEqual(CompletionSettings.resolvedLineSpacing(fontSize: 18.5, multiple: 1.62), 11.5, accuracy: 0.0001)

        for fontSize in [14.0, 18.5, 24.0, 30.0] {
            let spacing = CompletionSettings.resolvedLineSpacing(fontSize: fontSize, multiple: 1.62)
            let ratio = (fontSize + spacing) / fontSize
            XCTAssertEqual(
                ratio,
                1.62,
                accuracy: 0.03,
                "Font size \(fontSize)pt distorted line height ratio to \(ratio)"
            )
        }
    }

    func testLegacyFixedLineSpacingMigratesToMultiplierOnce() throws {
        let suite = "purlory-phase1a-legacy-migration-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(18.5, forKey: "editor.fontSize")
        defaults.set(11.5, forKey: "editor.lineSpacing")
        let defaultSettings = CompletionSettings(defaults: defaults)
        XCTAssertEqual(defaultSettings.lineHeightMultiple, 1.62, accuracy: 0.0001)
        XCTAssertEqual(defaults.double(forKey: "editor.lineHeightMultiple"), 1.62, accuracy: 0.0001)

        let suite2 = "purlory-phase1a-legacy-migration-2-\(UUID().uuidString)"
        let defaults2 = try XCTUnwrap(UserDefaults(suiteName: suite2))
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

    func testLineHeightMultipleClampsAndRoundsWithoutFloatDrift() throws {
        let suite = "purlory-phase1a-clamp-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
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
        storage
            .enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length),
                                options: []) { value, _, _ in
                if value is MathAtomAttachment { initialAttachmentCount += 1 }
            }
        XCTAssertEqual(initialAttachmentCount, 1)

        h.completion.settings.lineHeightMultiple = 1.75
        let expectedSpacing = CGFloat(CompletionSettings.resolvedLineSpacing(
            fontSize: h.completion.settings.editorFontSize,
            multiple: 1.75
        ))
        for _ in 0 ..< 50 {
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
        XCTAssertEqual(
            delimsAfterRestyle,
            ["open", "mid", "mid", "mid", "close"],
            "restyleAll must preserve .purloryMathDelim"
        )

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
        storage
            .enumerateAttribute(.purloryMath, in: NSRange(location: 0, length: storage.length),
                                options: []) { value, range, _ in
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
        defer { window.contentView = nil
            window.close()
        }

        func findTextView(in view: NSView) -> BlockTextView? {
            (view as? BlockTextView) ?? view.subviews.lazy.compactMap(findTextView).first
        }
        for _ in 0 ..< 15 {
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

    func testLineHeightSteppingResetAndCorruptKeyIdempotency() throws {
        let suite = "purlory-phase1a-reset-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = CompletionSettings(defaults: defaults)
        XCTAssertTrue(settings.isDefaultLineHeightMultiple)

        for _ in 0 ..< 20 {
            settings.adjustLineHeightMultiple(by: CompletionSettings.lineHeightMultipleStep)
        }
        XCTAssertEqual(settings.lineHeightMultiple, 2.10, accuracy: 0.0001)
        XCTAssertFalse(settings.isDefaultLineHeightMultiple)

        for _ in 0 ..< 10 {
            settings.adjustLineHeightMultiple(by: -CompletionSettings.lineHeightMultipleStep)
        }
        XCTAssertEqual(settings.lineHeightMultiple, 1.60, accuracy: 0.0001)

        settings.resetLineHeightMultiple()
        XCTAssertEqual(settings.lineHeightMultiple, 1.62, accuracy: 0.0001)
        XCTAssertTrue(settings.isDefaultLineHeightMultiple)

        let corruptSuite = "purlory-phase1a-corrupt-\(UUID().uuidString)"
        let corruptDefaults = try XCTUnwrap(UserDefaults(suiteName: corruptSuite))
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
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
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

    func testPasteAndSourceModeRoundTripPreservesInlineMathAtom() async throws {
        let baseSample = "앞 $x^2$ 뒤\n$$\na + b\nc + d\n$$\n[테스트 링크](https://example.com)"
        let variants: [(name: String, text: String)] = [
            ("no-trailing-newline", baseSample),
            ("with-trailing-newline", baseSample + "\n")
        ]

        for variant in variants {
            let h = try await FramedWorkspaceHarness(appearance: .dark, reduceMotion: true, mode: .fiction)
            defer { h.close() }
            h.window.makeKeyAndOrderFront(nil)
            h.fixture.session.updateSelectedDocumentBody("")
            await h.layout()

            let editor = try await h.editor()
            h.window.makeFirstResponder(editor)
            await h.layout()

            func assertInlineMathIntact(_ context: String) throws {
                let ns = editor.string as NSString
                XCTAssertTrue(
                    ns.hasPrefix("앞 \u{FFFC} 뒤\n"),
                    "[\(variant.name) / \(context)] expected '앞 \\u{FFFC} 뒤\\n' prefix, got: \(editor.string.debugDescription)"
                )
                XCTAssertEqual(
                    editor.serialize(), variant.text,
                    "[\(variant.name) / \(context)] serialize() mismatch: \(editor.serialize().debugDescription)"
                )
                let storage = try XCTUnwrap(editor.textStorage)
                let attrs = storage.attributes(at: 2, effectiveRange: nil)
                let atom = try XCTUnwrap(
                    attrs[.attachment] as? MathAtomAttachment,
                    "[\(variant.name) / \(context)] missing MathAtomAttachment at index 2; attrs=\(attrs)"
                )
                XCTAssertEqual(atom.latex, "x^2", "[\(variant.name) / \(context)] latex mismatch")
                XCTAssertNotNil(atom.image, "[\(variant.name) / \(context)] atom.image is nil")
                XCTAssertGreaterThan(atom.bounds.width, 0, "[\(variant.name) / \(context)] atom.bounds=\(atom.bounds)")
                XCTAssertEqual(
                    attrs[.purloryMath] as? Bool,
                    true,
                    "[\(variant.name) / \(context)] missing .purloryMath"
                )
                let layoutManager = try XCTUnwrap(editor.layoutManager)
                let textContainer = try XCTUnwrap(editor.textContainer)
                layoutManager.ensureLayout(for: textContainer)
                let glyphs = layoutManager.glyphRange(
                    forCharacterRange: NSRange(location: 2, length: 1),
                    actualCharacterRange: nil
                )
                let rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
                XCTAssertGreaterThan(rect.width, 1, "[\(variant.name) / \(context)] zero-width glyph rect=\(rect)")
            }

            // (a) Paste sample via NSPasteboard
            let pb = NSPasteboard.withUniqueName()
            pb.clearContents()
            pb.setString(variant.text, forType: .string)
            XCTAssertTrue(editor.readSelection(from: pb), "[\(variant.name)] readSelection failed")
            await h.layout()

            // (b) Post-paste checks
            try assertInlineMathIntact("post-paste")

            // (c) Source mode ON
            editor.setSourceMode(true)
            await h.layout()
            XCTAssertTrue(editor.isSourceMode, "[\(variant.name)] expected source mode ON")
            XCTAssertEqual(editor.string, variant.text, "[\(variant.name)] source mode string mismatch")
            XCTAssertEqual(editor.serialize(), variant.text, "[\(variant.name)] source mode serialize mismatch")

            // (d) Source mode OFF
            editor.setSourceMode(false)
            await h.layout()
            XCTAssertFalse(editor.isSourceMode, "[\(variant.name)] expected source mode OFF")
            try assertInlineMathIntact("after-first-roundtrip")
            XCTAssertEqual(editor.mathRenders.count, 1, "[\(variant.name)] expected multiline math block rendered")

            // (e) Adjust lineHeightMultiple, move caret into "c + d" math block, then toggle source mode via menu
            // action twice
            h.completion.settings.adjustLineHeightMultiple(by: 0.10)
            let expectedSpacing = CGFloat(CompletionSettings.resolvedLineSpacing(
                fontSize: h.completion.settings.editorFontSize,
                multiple: h.completion.settings.lineHeightMultiple
            ))
            for _ in 0 ..< 50 {
                await h.layout()
                if abs(editor.lineSpacing - expectedSpacing) < 0.01 { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(editor.lineSpacing, expectedSpacing, accuracy: 0.01)
            try assertInlineMathIntact("after-line-height-1")

            let cdRange = (editor.string as NSString).range(of: "c + d")
            XCTAssertNotEqual(cdRange.location, NSNotFound)
            editor.setSelectedRange(NSRange(location: NSMaxRange(cdRange), length: 0))
            await h.layout()

            editor.purloryToggleSourceMode(nil)
            await h.layout()
            XCTAssertTrue(editor.isSourceMode)
            XCTAssertEqual(editor.string, variant.text)
            XCTAssertEqual(editor.serialize(), variant.text)

            editor.purloryToggleSourceMode(nil)
            await h.layout()
            XCTAssertFalse(editor.isSourceMode)
            try assertInlineMathIntact("after-toggle-action-roundtrip")
            XCTAssertEqual(
                editor.mathRenders.count,
                1,
                "[\(variant.name)] expected multiline math block rendered after second toggle"
            )
        }
    }

    func testConvertInlineMathUndoRestoresRawLatexWithoutOrphanAttachment() async throws {
        // Case 1: Paste multiline text containing inline math (triggers collapseRawInlineMath) then undo.
        do {
            let h = try await FramedWorkspaceHarness(appearance: .dark, reduceMotion: true, mode: .fiction)
            defer { h.close() }
            h.window.makeKeyAndOrderFront(nil)
            h.fixture.session.updateSelectedDocumentBody("")
            await h.layout()

            let editor = try await h.editor()
            h.window.makeFirstResponder(editor)
            let pb = NSPasteboard.withUniqueName()
            pb.clearContents()
            pb.setString("앞 $x^2$ 뒤\n다음 줄", forType: .string)
            XCTAssertTrue(editor.readSelection(from: pb))
            await h.layout()

            XCTAssertTrue(editor.string.contains("\u{FFFC}"))
            let storage = try XCTUnwrap(editor.textStorage)
            XCTAssertTrue(storage.attribute(.attachment, at: 2, effectiveRange: nil) is MathAtomAttachment)

            editor.undo(nil)
            await h.layout()

            XCTAssertFalse(
                editor.string.contains("\u{FFFC}"),
                "Undo after paste+convertInlineMath must not leave an orphan U+FFFC, got: \(editor.string.debugDescription)"
            )
            XCTAssertFalse(
                editor.serialize().contains("\u{FFFC}"),
                "Serialized text after undo must not contain U+FFFC"
            )
        }

        // Case 2: Paste, allow runloop undo group to close, then undo; also verify live typing `$x^2$` + undo.
        do {
            let h = try await FramedWorkspaceHarness(appearance: .dark, reduceMotion: true, mode: .fiction)
            defer { h.close() }
            h.window.makeKeyAndOrderFront(nil)
            h.fixture.session.updateSelectedDocumentBody("")
            await h.layout()

            let editor = try await h.editor()
            h.window.makeFirstResponder(editor)
            let pb = NSPasteboard.withUniqueName()
            pb.clearContents()
            pb.setString("앞 $x^2$ 뒤\n다음 줄", forType: .string)
            XCTAssertTrue(editor.readSelection(from: pb))
            await h.layout()
            try await Task.sleep(for: .milliseconds(30))
            XCTAssertTrue(editor.string.contains("\u{FFFC}"))

            editor.undo(nil)
            await h.layout()
            XCTAssertFalse(editor.string.contains("\u{FFFC}"))
            XCTAssertFalse(editor.serialize().contains("\u{FFFC}"))

            // Sub-case 2b: Type "앞 $x^2", break undo coalescing, type "$", verify atom, then undo.
            h.fixture.session.updateSelectedDocumentBody("")
            await h.layout()
            editor.setSelectedRange(NSRange(location: 0, length: 0))
            editor.insertText("앞 $x^2", replacementRange: editor.selectedRange())
            try await Task.sleep(for: .milliseconds(30))
            editor.breakUndoCoalescing()
            editor.insertText("$", replacementRange: editor.selectedRange())
            await h.layout()

            XCTAssertEqual(editor.string, "앞 \u{FFFC}")
            let storage = try XCTUnwrap(editor.textStorage)
            XCTAssertTrue(storage.attribute(.attachment, at: 2, effectiveRange: nil) is MathAtomAttachment)
            try await Task.sleep(for: .milliseconds(30))

            editor.undo(nil)
            await h.layout()
            XCTAssertFalse(
                editor.string.contains("\u{FFFC}"),
                "Undo after typed inline math conversion must not leave U+FFFC, got: \(editor.string.debugDescription)"
            )
            XCTAssertFalse(editor.serialize().contains("\u{FFFC}"))
            XCTAssertTrue(
                editor.string.hasPrefix("앞 $x^2"),
                "Expected raw LaTeX prefix after undo, got: \(editor.string.debugDescription)"
            )
        }
    }

    func testEmptyTrailingParagraphDoesNotInheritEarlierMathBlockTag() async throws {
        let h = try await FramedWorkspaceHarness(appearance: .dark, reduceMotion: true, mode: .fiction)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)

        let body = "앞 $x^2$ 뒤\n$$\na + b\nc + d\n$$\n[테스트 링크](https://example.com)\n"
        h.fixture.session.updateSelectedDocumentBody(body)
        await h.layout()

        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        let ns = editor.string as NSString
        let cdRange = ns.range(of: "c + d")
        XCTAssertNotEqual(cdRange.location, NSNotFound)

        // Put caret inside the earlier .math block while an empty trailing paragraph exists at EOF.
        editor.setSelectedRange(NSRange(location: NSMaxRange(cdRange), length: 0))
        editor.syncTypingAttributes()
        await h.layout()

        XCTAssertFalse(editor.isCaretOnEmptyTrailingParagraph)
        XCTAssertNil(
            editor.tailBlockInfo.block,
            "Caret inside earlier .math paragraph must not populate tailBlockInfo for trailing EOF line"
        )
        XCTAssertEqual(
            editor.blockInfo(in: NSRange(location: (editor.string as NSString).length, length: 0)).block,
            .p,
            "Empty trailing paragraph must remain .p when caret is in an earlier block"
        )

        // Positive case: when caret actually sits on the empty trailing paragraph and a block is applied, tailBlockInfo
        // tracks it.
        let eofRange = NSRange(location: (editor.string as NSString).length, length: 0)
        editor.setSelectedRange(eofRange)
        editor.applyBlock(.bullet, to: eofRange, registerUndo: false)
        XCTAssertEqual(editor.tailBlockInfo.block, PurloryBlock.bullet.rawValue)
        XCTAssertEqual(editor.blockInfo(in: eofRange).block, .bullet)
    }

    func testPasteAndSourceModeWithWritingDiagnosticsPreservesInlineMathAtom() async throws {
        let baseSample = "앞 $x^2$ 뒤\n$$\na + b\nc + d\n$$\n[테스트 링크](https://example.com)"
        let variants: [(name: String, text: String)] = [
            ("no-trailing-newline", baseSample),
            ("with-trailing-newline", baseSample + "\n")
        ]

        for variant in variants {
            let writingDiagnostics = WritingDiagnosticsRuntime(observeEnergy: false)
            defer { writingDiagnostics.stop() }
            let h = try await FramedWorkspaceHarness(
                appearance: .dark,
                reduceMotion: true,
                writingDiagnostics: writingDiagnostics,
                mode: .fiction
            )
            defer { h.close() }
            h.window.makeKeyAndOrderFront(nil)

            func assertInlineMathIntact(_ editor: BlockTextView, context: String) throws {
                let ns = editor.string as NSString
                XCTAssertTrue(
                    ns.hasPrefix("앞 \u{FFFC} 뒤\n"),
                    "[\(variant.name) / \(context)] expected '앞 \\u{FFFC} 뒤\\n', got: \(editor.string.debugDescription)"
                )
                XCTAssertEqual(
                    editor.serialize(), variant.text,
                    "[\(variant.name) / \(context)] serialize() mismatch"
                )
                let storage = try XCTUnwrap(editor.textStorage)
                let attrs = storage.attributes(at: 2, effectiveRange: nil)
                let atom = try XCTUnwrap(
                    attrs[.attachment] as? MathAtomAttachment,
                    "[\(variant.name) / \(context)] missing MathAtomAttachment at index 2"
                )
                XCTAssertEqual(atom.latex, "x^2", "[\(variant.name) / \(context)] latex mismatch")
                XCTAssertNotNil(atom.image, "[\(variant.name) / \(context)] atom.image is nil")
                XCTAssertGreaterThan(atom.bounds.width, 0, "[\(variant.name) / \(context)] zero atom bounds")
                XCTAssertEqual(
                    attrs[.purloryMath] as? Bool,
                    true,
                    "[\(variant.name) / \(context)] missing .purloryMath"
                )
                let layoutManager = try XCTUnwrap(editor.layoutManager)
                let textContainer = try XCTUnwrap(editor.textContainer)
                layoutManager.ensureLayout(for: textContainer)
                let glyphs = layoutManager.glyphRange(
                    forCharacterRange: NSRange(location: 2, length: 1),
                    actualCharacterRange: nil
                )
                let rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
                XCTAssertGreaterThan(rect.width, 1, "[\(variant.name) / \(context)] zero glyph rect=\(rect)")
            }

            func pasteSample(into editor: BlockTextView) async {
                let pb = NSPasteboard.withUniqueName()
                pb.clearContents()
                pb.setString(variant.text, forType: .string)
                XCTAssertTrue(editor.readSelection(from: pb))
                await h.layout()
                try? await Task.sleep(for: .milliseconds(30))
                await h.layout()
            }

            func waitForLineSpacing(_ editor: BlockTextView) async {
                let expected = CGFloat(CompletionSettings.resolvedLineSpacing(
                    fontSize: h.completion.settings.editorFontSize,
                    multiple: h.completion.settings.lineHeightMultiple
                ))
                for _ in 0 ..< 50 {
                    await h.layout()
                    if abs(editor.lineSpacing - expected) < 0.01 { break }
                    try? await Task.sleep(for: .milliseconds(10))
                }
                XCTAssertEqual(editor.lineSpacing, expected, accuracy: 0.01)
            }

            // 1. Empty doc -> paste -> setSourceMode(true) -> setSourceMode(false)
            h.fixture.session.updateSelectedDocumentBody("")
            await h.layout()
            let editor = try await h.editor()
            h.window.makeFirstResponder(editor)
            await pasteSample(into: editor)
            try assertInlineMathIntact(editor, context: "seq1-post-paste")
            editor.setSourceMode(true)
            await h.layout()
            editor.setSourceMode(false)
            await h.layout()
            try assertInlineMathIntact(editor, context: "seq1-after-source-roundtrip")

            // 2. Empty doc -> paste -> adjust line height (+0.15) -> setSourceMode(true) -> setSourceMode(false)
            h.fixture.session.updateSelectedDocumentBody("")
            await h.layout()
            await pasteSample(into: editor)
            h.completion.settings.adjustLineHeightMultiple(by: 0.15)
            await waitForLineSpacing(editor)
            editor.setSourceMode(true)
            await h.layout()
            editor.setSourceMode(false)
            await h.layout()
            try assertInlineMathIntact(editor, context: "seq2-after-lineheight-and-source")

            // 3. Empty doc -> paste -> setSourceMode(true) -> adjust line height (-0.10) in source mode ->
            // setSourceMode(false)
            h.fixture.session.updateSelectedDocumentBody("")
            await h.layout()
            await pasteSample(into: editor)
            editor.setSourceMode(true)
            await h.layout()
            h.completion.settings.adjustLineHeightMultiple(by: -0.10)
            await waitForLineSpacing(editor)
            editor.setSourceMode(false)
            await h.layout()
            try assertInlineMathIntact(editor, context: "seq3-lineheight-in-source-mode")

            // 4. Non-empty doc -> selectAll -> paste -> setSourceMode(true) -> setSourceMode(false)
            h.fixture.session.updateSelectedDocumentBody("기존 텍스트")
            await h.layout()
            editor.selectAll(nil)
            await pasteSample(into: editor)
            editor.setSourceMode(true)
            await h.layout()
            editor.setSourceMode(false)
            await h.layout()
            try assertInlineMathIntact(editor, context: "seq4-replace-non-empty")

            // 5. Paste -> saveNow -> reload from disk store
            try await h.fixture.session.saveNow()
            let reloaded = try await h.fixture.store.load(id: h.fixture.project.id)
            let docID = try XCTUnwrap(h.initialDocumentID)
            let saved = try XCTUnwrap(reloaded.documents.first { $0.id == docID })
            XCTAssertTrue(
                saved.body.contains("앞 $x^2$ 뒤"),
                "[\(variant.name) / seq5-save] got: \(saved.body.debugDescription)"
            )
        }
    }

    // MARK: - #319 follow-up audit & #320 inline math regression tests

    func testLinkColorsMeetContrastTargetsOnBothActiveAndInactiveSurfaces() {
        let themes: [(name: String, theme: PurloryTheme)] = [
            ("Purlory Light", .light),
            ("Purlory Dark", .dark),
            ("Claude Light", .claudeLight),
            ("Claude Dark", .claudeDark)
        ]

        for entry in themes {
            for increaseContrast in [false, true] {
                let target: CGFloat = increaseContrast ? 7.0 : 4.5
                let labelColor = entry.theme.linkLabelColor(increaseContrast: increaseContrast)
                let syntaxColor = entry.theme.linkSyntaxColor(increaseContrast: increaseContrast)

                for (surfaceName, surface) in [
                    ("active", entry.theme.editorSurface),
                    ("inactive", entry.theme.inactiveEditorSurface)
                ] {
                    let labelRatio = PurloryTheme.composited(labelColor, over: surface)
                        .contrastRatio(against: surface)
                    XCTAssertGreaterThanOrEqual(
                        labelRatio, target,
                        "[\(entry.name) / \(surfaceName) / ic=\(increaseContrast)] linkLabelColor contrast \(labelRatio) < \(target)"
                    )
                    let syntaxRatio = PurloryTheme.composited(syntaxColor, over: surface)
                        .contrastRatio(against: surface)
                    XCTAssertGreaterThanOrEqual(
                        syntaxRatio, target,
                        "[\(entry.name) / \(surfaceName) / ic=\(increaseContrast)] linkSyntaxColor contrast \(syntaxRatio) < \(target)"
                    )
                }
            }
        }
    }

    func testLineHeightMultipleRejectsCorruptBooleanAndPersistsNormalizedNonFinite() throws {
        let corruptCases: [(name: String, value: Any)] = [
            ("bool-true", true),
            ("bool-false", false),
            ("nan", Double.nan),
            ("pos-inf", Double.infinity),
            ("neg-inf", -Double.infinity)
        ]

        for testCase in corruptCases {
            let suite = "purlory-phase1a-corrupt-\(testCase.name)-\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }

            defaults.set(testCase.value, forKey: "editor.lineHeightMultiple")
            let settings = CompletionSettings(defaults: defaults)
            XCTAssertEqual(
                settings.lineHeightMultiple,
                CompletionSettings.defaultLineHeightMultiple,
                accuracy: 0.0001,
                "[\(testCase.name)] expected default 1.62x, got \(settings.lineHeightMultiple)"
            )
            let persisted = defaults.object(forKey: "editor.lineHeightMultiple")
            XCTAssertNotNil(persisted, "[\(testCase.name)] normalized value must be written back")
            if let persisted {
                XCTAssertNotEqual(
                    CFGetTypeID(persisted as CFTypeRef),
                    CFBooleanGetTypeID(),
                    "[\(testCase.name)] persisted key must not remain CFBoolean"
                )
            }
            let persistedDouble = defaults.double(forKey: "editor.lineHeightMultiple")
            XCTAssertTrue(persistedDouble.isFinite, "[\(testCase.name)] persisted key must be finite")
            XCTAssertEqual(
                persistedDouble,
                CompletionSettings.defaultLineHeightMultiple,
                accuracy: 0.0001,
                "[\(testCase.name)] persisted key must equal normalized 1.62x"
            )
        }

        // Legacy editor.lineSpacing corrupt Boolean must not migrate as 0pt (1.25x) or 1pt.
        let legacySuite = "purlory-phase1a-legacy-bool-\(UUID().uuidString)"
        let legacyDefaults = try XCTUnwrap(UserDefaults(suiteName: legacySuite))
        defer { legacyDefaults.removePersistentDomain(forName: legacySuite) }
        legacyDefaults.set(false, forKey: "editor.lineSpacing")
        let legacySettings = CompletionSettings(defaults: legacyDefaults)
        XCTAssertEqual(
            legacySettings.lineHeightMultiple,
            CompletionSettings.defaultLineHeightMultiple,
            accuracy: 0.0001
        )
    }

    func testSettingsLineHeightStepperDisablesAtBoundsAndDoesNotRepublish() async throws {
        let suite = "purlory-phase1a-stepper-bounds-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = CompletionSettings(defaults: defaults)
        settings.lineHeightMultiple = CompletionSettings.maxLineHeightMultiple

        var emissions: [Double] = []
        let cancellable = settings.$lineHeightMultiple
            .dropFirst()
            .sink { emissions.append($0) }
        defer { cancellable.cancel() }

        // Adjusting past upper bound must not re-publish 2.10.
        settings.adjustLineHeightMultiple(by: CompletionSettings.lineHeightMultipleStep)
        XCTAssertTrue(emissions.isEmpty, "Upper-bound adjust must not re-publish, got \(emissions)")

        // Mount real SettingsView and verify the line-height increment control is disabled at 2.10x.
        _ = NSApplication.shared
        let controller = NSHostingController(rootView: SettingsView(settings: settings).defaultAppStorage(defaults))
        let host = controller.view
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 520),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.makeKeyAndOrderFront(nil)
        defer { window.contentViewController = nil
            window.close()
        }

        func pumpLayout() async {
            for _ in 0 ..< 15 {
                window.layoutIfNeeded()
                host.layoutSubtreeIfNeeded()
                try? await Task.sleep(for: .milliseconds(10))
                await Task.yield()
            }
        }
        await pumpLayout()

        func findSteppers(in view: NSView) -> [NSStepper] {
            var result: [NSStepper] = []
            if let stepper = view as? NSStepper { result.append(stepper) }
            for child in view.subviews {
                result += findSteppers(in: child)
            }
            return result
        }

        let steppers = findSteppers(in: host)
        // Writing tab has 2 native steppers: font size (index 0) and line height (index 1).
        // SwiftUI AppKitStepper centers doubleValue at 0 and disables an arrow by collapsing minValue/maxValue to 0.
        XCTAssertEqual(steppers.count, 2, "Expected font-size and line-height native steppers")
        let lineHeightStepper = try XCTUnwrap(steppers.last)
        XCTAssertEqual(
            lineHeightStepper.maxValue,
            lineHeightStepper.doubleValue,
            accuracy: 0.0001,
            "Increment arrow must be disabled (maxValue == doubleValue) at upper bound 2.10x"
        )
        XCTAssertLessThan(
            lineHeightStepper.minValue,
            lineHeightStepper.doubleValue,
            "Decrement arrow must remain enabled at upper bound 2.10x"
        )

        // Incrementing native stepper at upper bound 2.10x must remain clamped and emit 0 publications.
        let stepperCell: any NSAccessibilityProtocol = try XCTUnwrap(lineHeightStepper.cell)
        let arrowButtons = (stepperCell.accessibilityChildren() ?? []).compactMap { $0 as? any NSAccessibilityProtocol }
        XCTAssertEqual(arrowButtons.count, 2)
        emissions.removeAll()
        _ = stepperCell.accessibilityPerformIncrement()
        await pumpLayout()
        XCTAssertEqual(settings.lineHeightMultiple, 2.10, accuracy: 0.0001)
        XCTAssertTrue(emissions.isEmpty, "Incrementing native stepper at 2.10x must not re-publish, got \(emissions)")

        // Decrementing from 2.10x steps down to 2.05x cleanly and re-enables the increment arrow.
        _ = stepperCell.accessibilityPerformDecrement()
        await pumpLayout()
        XCTAssertEqual(settings.lineHeightMultiple, 2.05, accuracy: 0.0001)
        XCTAssertGreaterThan(
            lineHeightStepper.maxValue,
            lineHeightStepper.doubleValue,
            "Increment arrow must re-enable below upper bound"
        )

        // Lower bound 1.25x: decrement arrow disables and emits 0 publications.
        settings.lineHeightMultiple = CompletionSettings.minLineHeightMultiple
        await pumpLayout()
        XCTAssertEqual(
            lineHeightStepper.minValue,
            lineHeightStepper.doubleValue,
            accuracy: 0.0001,
            "Decrement arrow must be disabled (minValue == doubleValue) at lower bound 1.25x"
        )
        XCTAssertGreaterThan(
            lineHeightStepper.maxValue,
            lineHeightStepper.doubleValue,
            "Increment arrow must remain enabled at lower bound 1.25x"
        )
        emissions.removeAll()
        settings.adjustLineHeightMultiple(by: -CompletionSettings.lineHeightMultipleStep)
        _ = stepperCell.accessibilityPerformDecrement()
        await pumpLayout()
        XCTAssertEqual(settings.lineHeightMultiple, 1.25, accuracy: 0.0001)
        XCTAssertTrue(emissions.isEmpty, "Decrementing at 1.25x must not re-publish, got \(emissions)")
    }

    func testConvertingParagraphWithInlineMathToCodeOrMathBlockPreservesLatexAndUndo() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true, mode: .fiction)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)

        h.fixture.session.updateSelectedDocumentBody("앞 $x^2$ 뒤")
        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        await h.layout()

        // Confirm atom exists before block conversion.
        XCTAssertEqual(editor.string, "앞 \u{FFFC} 뒤")
        editor.setSelectedRange(NSRange(location: 5, length: 0))

        // Convert to code block.
        editor.convertSelectionBlock(to: .code)
        await h.layout()

        XCTAssertEqual(editor.string, "앞 $x^2$ 뒤")
        XCTAssertFalse(
            editor.string.contains("\u{FFFC}"),
            "Code block must expand inline math instead of leaving U+FFFC"
        )
        XCTAssertEqual(editor.serialize(), "```\n앞 $x^2$ 뒤\n```")

        // Save and reload from disk store to verify durable persistence.
        try await h.fixture.session.saveNow()
        let reloaded = try await h.fixture.store.load(id: h.fixture.project.id)
        let documentID = try XCTUnwrap(h.initialDocumentID)
        let saved = try XCTUnwrap(reloaded.documents.first { $0.id == documentID })
        XCTAssertEqual(saved.body, "```\n앞 $x^2$ 뒤\n```")
        XCTAssertFalse(saved.body.contains("\u{FFFC}"))

        // Undo must restore .p block with MathAtomAttachment intact.
        editor.undo(nil)
        await h.layout()
        XCTAssertEqual(editor.string, "앞 \u{FFFC} 뒤")
        let storage = try XCTUnwrap(editor.textStorage)
        let restoredAtom = try XCTUnwrap(storage.attribute(
            .attachment,
            at: 2,
            effectiveRange: nil
        ) as? MathAtomAttachment)
        XCTAssertEqual(restoredAtom.latex, "x^2")
        XCTAssertEqual(editor.serialize(), "앞 $x^2$ 뒤")

        // Multi-paragraph selection conversion to .code must expand inline math in every paragraph cleanly.
        h.fixture.session.updateSelectedDocumentBody("첫 $a^2$ 줄\n둘 $b^2$ 줄")
        await h.layout()
        editor.setSelectedRange(NSRange(location: 0, length: (editor.string as NSString).length))
        editor.convertSelectionBlock(to: .code)
        await h.layout()
        XCTAssertEqual(editor.string, "첫 $a^2$ 줄\n둘 $b^2$ 줄")
        XCTAssertFalse(editor.string.contains("\u{FFFC}"))
        XCTAssertEqual(editor.serialize(), "```\n첫 $a^2$ 줄\n둘 $b^2$ 줄\n```")

        // Converting a paragraph with inline math to .math block must also expand instead of leaving U+FFFC.
        h.fixture.session.updateSelectedDocumentBody("앞 $z^2$ 뒤")
        await h.layout()
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        editor.convertSelectionBlock(to: .math)
        await h.layout()
        XCTAssertEqual(editor.string, "앞 $z^2$ 뒤")
        XCTAssertFalse(editor.string.contains("\u{FFFC}"))
    }

    func testAdjacentInlineMathAtomsRerenderOnFontSizeAndThemeChange() throws {
        let editor = BlockTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 800))
        editor.textStorage?.delegate = editor
        editor.baseFontSize = 18.5
        editor.load(markdown: "$x$$y$\n$x$ $y$")

        let storage = try XCTUnwrap(editor.textStorage)
        let adjX = try XCTUnwrap(storage.attribute(.attachment, at: 0, effectiveRange: nil) as? MathAtomAttachment)
        let adjY = try XCTUnwrap(storage.attribute(.attachment, at: 1, effectiveRange: nil) as? MathAtomAttachment)
        let sepX = try XCTUnwrap(storage.attribute(.attachment, at: 3, effectiveRange: nil) as? MathAtomAttachment)
        let sepY = try XCTUnwrap(storage.attribute(.attachment, at: 5, effectiveRange: nil) as? MathAtomAttachment)

        let initialAdjXHeight = adjX.bounds.height
        let initialAdjYHeight = adjY.bounds.height

        editor.baseFontSize = 32
        editor.palette = .dark
        editor.restyleAll()

        XCTAssertGreaterThan(
            adjX.bounds.height,
            initialAdjXHeight * 1.4,
            "Adjacent first inline math atom failed to resize"
        )
        XCTAssertGreaterThan(
            adjY.bounds.height,
            initialAdjYHeight * 1.4,
            "Adjacent second inline math atom failed to resize"
        )
        XCTAssertEqual(adjX.bounds.height, sepX.bounds.height, accuracy: 0.01)
        XCTAssertEqual(adjY.bounds.height, sepY.bounds.height, accuracy: 0.01)
    }

    func testCopyAndCutInlineMathWritesLatexInsteadOfReplacementCharacter() {
        let editor = BlockTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 800))
        editor.textStorage?.delegate = editor
        editor.load(markdown: "앞 $x^2$ 뒤")
        XCTAssertEqual(editor.string, "앞 \u{FFFC} 뒤")

        let pb = NSPasteboard.withUniqueName()
        editor.setSelectedRange(NSRange(location: 0, length: (editor.string as NSString).length))
        XCTAssertTrue(editor.writeSelection(to: pb, types: [.string]))
        let copied = pb.string(forType: .string)
        XCTAssertEqual(copied, "앞 $x^2$ 뒤", "Copying inline math must write $latex$, not bare U+FFFC")
        XCTAssertFalse(copied?.contains("\u{FFFC}") ?? true)

        // Pasting copied text into a second editor restores a valid MathAtomAttachment and round-trips.
        let editor2 = BlockTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 800))
        editor2.textStorage?.delegate = editor2
        editor2.load(markdown: "")
        XCTAssertTrue(editor2.readSelection(from: pb))
        XCTAssertEqual(editor2.serialize(), "앞 $x^2$ 뒤")
        XCTAssertFalse(editor2.serialize().contains("\u{FFFC}"))

        // Pasting a URL onto a selection containing inline math must not emit bare U+FFFC.
        let urlPb = NSPasteboard.withUniqueName()
        urlPb.clearContents()
        urlPb.setString("https://example.com", forType: .string)
        editor.setSelectedRange(NSRange(location: 0, length: 3)) // "앞 \u{FFFC}"
        XCTAssertTrue(editor.readSelection(from: urlPb))
        XCTAssertFalse(editor.string.contains("\u{FFFC}"))
        XCTAssertTrue(editor.serialize().contains("[앞 $x^2$](https://example.com)"))
    }

    func testDoubleClickRevealInlineMathStripsAttachmentAndSupportsEditAndUndo() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true, mode: .fiction)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)

        h.fixture.session.updateSelectedDocumentBody("앞 $x^2$ 뒤\n다음 줄")
        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        await h.layout()

        let storage = try XCTUnwrap(editor.textStorage)
        let layoutManager = try XCTUnwrap(editor.layoutManager)
        let textContainer = try XCTUnwrap(editor.textContainer)
        layoutManager.ensureLayout(for: textContainer)
        let glyphs = layoutManager.glyphRange(
            forCharacterRange: NSRange(location: 2, length: 1),
            actualCharacterRange: nil
        )
        let rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
        let clickPoint = NSPoint(
            x: rect.midX + editor.textContainerOrigin.x,
            y: rect.midY + editor.textContainerOrigin.y
        )

        XCTAssertTrue(editor.revealInlineMathSource(at: clickPoint))
        await h.layout()

        XCTAssertTrue(
            editor.string.hasPrefix("앞 $x^2$ 뒤\n"),
            "Expected expanded source, got: \(editor.string.debugDescription)"
        )
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 3, length: 3), "Expected inner LaTeX selected")

        for idx in 2 ..< 7 {
            let attrs = storage.attributes(at: idx, effectiveRange: nil)
            XCTAssertNil(attrs[.attachment], "Revealed source index \(idx) must not retain .attachment")
            XCTAssertNil(attrs[.purloryMath], "Revealed source index \(idx) must not retain .purloryMath")
        }

        // Editing revealed source updates serialization cleanly and re-collapses on leaving paragraph.
        editor.insertText("x^3", replacementRange: editor.selectedRange())
        await h.layout()
        XCTAssertEqual(editor.serialize(), "앞 $x^3$ 뒤\n다음 줄")

        let nextLineLoc = (editor.string as NSString).range(of: "다음 줄").location
        editor.setSelectedRange(NSRange(location: nextLineLoc, length: 0))
        await h.layout()
        XCTAssertEqual(editor.serialize(), "앞 $x^3$ 뒤\n다음 줄")
        let updatedAtom = try XCTUnwrap(storage.attribute(
            .attachment,
            at: 2,
            effectiveRange: nil
        ) as? MathAtomAttachment)
        XCTAssertEqual(updatedAtom.latex, "x^3")

        // Immediate undo after reveal restores original MathAtomAttachment without bare U+FFFC.
        h.fixture.session.updateSelectedDocumentBody("앞 $x^2$ 뒤")
        await h.layout()
        layoutManager.ensureLayout(for: textContainer)
        let glyphs2 = layoutManager.glyphRange(
            forCharacterRange: NSRange(location: 2, length: 1),
            actualCharacterRange: nil
        )
        let rect2 = layoutManager.boundingRect(forGlyphRange: glyphs2, in: textContainer)
        let clickPoint2 = NSPoint(
            x: rect2.midX + editor.textContainerOrigin.x,
            y: rect2.midY + editor.textContainerOrigin.y
        )
        XCTAssertTrue(editor.revealInlineMathSource(at: clickPoint2))
        await h.layout()
        editor.undo(nil)
        await h.layout()
        XCTAssertEqual(editor.string, "앞 \u{FFFC} 뒤")
        let undoneAtom = try XCTUnwrap(storage.attribute(
            .attachment,
            at: 2,
            effectiveRange: nil
        ) as? MathAtomAttachment)
        XCTAssertEqual(undoneAtom.latex, "x^2")
        XCTAssertEqual(editor.serialize(), "앞 $x^2$ 뒤")
    }

    // MARK: - 34a67456 follow-up audit regression tests

    func testInsertMarkdownLinkAtSelectionPreservesInlineMathLatex() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true, mode: .fiction)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)

        h.fixture.session.updateSelectedDocumentBody("앞 $x^2$ 뒤")
        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        await h.layout()

        // Case 1: Select "앞 \u{FFFC}" and invoke ⌘L (insertMarkdownLinkAtSelection).
        editor.setSelectedRange(NSRange(location: 0, length: 3))
        editor.insertMarkdownLinkAtSelection()
        await h.layout()

        XCTAssertFalse(
            editor.string.contains("\u{FFFC}"),
            "⌘L link label must not contain bare U+FFFC: \(editor.string.debugDescription)"
        )
        XCTAssertTrue(
            editor.serialize().hasPrefix("[앞 $x^2$]("),
            "Expected expanded $x^2$ in link label, got: \(editor.serialize().debugDescription)"
        )

        try await h.fixture.session.saveNow()
        let reloaded = try await h.fixture.store.load(id: h.fixture.project.id)
        let docID = try XCTUnwrap(h.initialDocumentID)
        let saved = try XCTUnwrap(reloaded.documents.first { $0.id == docID })
        XCTAssertFalse(saved.body.contains("\u{FFFC}"))
        XCTAssertTrue(saved.body.hasPrefix("[앞 $x^2$]("))

        // Case 2: Select ONLY the inline math atom ("\u{FFFC}") and invoke ⌘L — must not leak .attachment/.purloryMath.
        h.fixture.session.updateSelectedDocumentBody("앞 $x^2$ 뒤")
        await h.layout()
        editor.setSelectedRange(NSRange(location: 2, length: 1))
        editor.insertMarkdownLinkAtSelection()
        await h.layout()

        let storage = try XCTUnwrap(editor.textStorage)
        XCTAssertFalse(editor.string.contains("\u{FFFC}"))
        XCTAssertTrue(editor.serialize().hasPrefix("앞 [$x^2$]("), "Got: \(editor.serialize().debugDescription)")
        for idx in 2 ..< min(storage.length, 10) {
            let attrs = storage.attributes(at: idx, effectiveRange: nil)
            XCTAssertNil(attrs[.attachment], "Link text at \(idx) must not inherit .attachment")
            XCTAssertNil(attrs[.purloryMath], "Link text at \(idx) must not inherit .purloryMath")
        }
    }

    func testConvertSelectionBlockIgnoresActiveHangulIMEComposition() async throws {
        for initial in ["앞 $x^2$ 뒤", "일반 문단 뒤"] {
            let h = try await FramedWorkspaceHarness(reduceMotion: true, mode: .fiction)
            defer { h.close() }
            h.window.makeKeyAndOrderFront(nil)

            h.fixture.session.updateSelectedDocumentBody(initial)
            let editor = try await h.editor()
            h.window.makeFirstResponder(editor)
            await h.layout()

            let endLoc = (editor.string as NSString).length
            editor.setSelectedRange(NSRange(location: endLoc, length: 0))
            editor.setMarkedText(
                "ㅎ",
                selectedRange: NSRange(location: 1, length: 0),
                replacementRange: NSRange(location: NSNotFound, length: 0)
            )
            XCTAssertTrue(editor.hasMarkedText())

            // Triggering block conversion mid-composition must not tear down marked text.
            editor.convertSelectionBlock(to: .code)
            XCTAssertTrue(
                editor.hasMarkedText(),
                "[\(initial)] convertSelectionBlock must preserve active Hangul composition"
            )

            // Committing "한" replaces the marked "ㅎ" cleanly (producing "뒤한", never "뒤ㅎ한").
            editor.insertText("한", replacementRange: NSRange(location: NSNotFound, length: 0))
            await h.layout()

            try await h.fixture.session.saveNow()
            let reloaded = try await h.fixture.store.load(id: h.fixture.project.id)
            let docID = try XCTUnwrap(h.initialDocumentID)
            let saved = try XCTUnwrap(reloaded.documents.first { $0.id == docID })
            XCTAssertEqual(saved.body, "\(initial)한", "[\(initial)] expected committed '한' without orphaned 'ㅎ'")
            XCTAssertFalse(saved.body.contains("뒤ㅎ한"))
        }
    }

    func testMultiSelectionCopyAndPasteWithInlineMathPreservesMultipleTextSelection() {
        let editor = BlockTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 800))
        editor.isRichText = false
        editor.textStorage?.delegate = editor
        editor.load(markdown: "앞 $x^2$ 뒤\n둘째 줄")
        // Line 1: "앞 \u{FFFC} 뒤" (0..<5), Line 2: "둘째 줄" (6..<10)
        editor.selectedRanges = [
            NSValue(range: NSRange(location: 0, length: 5)),
            NSValue(range: NSRange(location: 6, length: 4))
        ]

        let pb = NSPasteboard.withUniqueName()
        XCTAssertTrue(editor.writeSelection(to: pb, types: editor.writablePasteboardTypes))
        XCTAssertEqual(pb.string(forType: .string), "앞 $x^2$ 뒤\n둘째 줄")
        XCTAssertNotNil(
            pb.propertyList(forType: .multipleTextSelection),
            "Multi-selection copy with inline math must preserve .multipleTextSelection pasteboard metadata"
        )

        // Pasting into two disjoint target ranges must replace each independently.
        let target = BlockTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 800))
        target.isRichText = false
        target.textStorage?.delegate = target
        target.load(markdown: "ONE keep\nTWO keep")
        target.selectedRanges = [
            NSValue(range: NSRange(location: 0, length: 3)),
            NSValue(range: NSRange(location: 9, length: 3))
        ]
        XCTAssertTrue(target.readSelection(from: pb))
        XCTAssertEqual(target.serialize(), "앞 $x^2$ 뒤 keep\n둘째 줄 keep")
    }

    func testCustomInvertedPaletteLinkColorsMaintainHighContrast() {
        let blackPalette = PurloryPalette(hexes: Array(repeating: 0x000000, count: 5))
        let lightOnBlack = PurloryTheme.light.tinted(with: blackPalette, dark: false)

        let whitePalette = PurloryPalette(hexes: Array(repeating: 0xFFFFFF, count: 5))
        let darkOnWhite = PurloryTheme.dark.tinted(with: whitePalette, dark: true)

        for (name, theme) in [("Light-on-Black", lightOnBlack), ("Dark-on-White", darkOnWhite)] {
            for ic in [false, true] {
                let target: CGFloat = ic ? 7.0 : 4.5
                for surface in [theme.editorSurface, theme.inactiveEditorSurface] {
                    let labelRatio = PurloryTheme.composited(theme.linkLabelColor(increaseContrast: ic), over: surface)
                        .contrastRatio(against: surface)
                    let syntaxRatio = PurloryTheme.composited(
                        theme.linkSyntaxColor(increaseContrast: ic),
                        over: surface
                    )
                    .contrastRatio(against: surface)
                    XCTAssertGreaterThanOrEqual(
                        labelRatio,
                        target,
                        "[\(name) ic=\(ic)] label contrast \(labelRatio) < \(target)"
                    )
                    XCTAssertGreaterThanOrEqual(
                        syntaxRatio,
                        target,
                        "[\(name) ic=\(ic)] syntax contrast \(syntaxRatio) < \(target)"
                    )
                }
            }
        }

        // Mid-gray (#777777): neither black nor white reaches 7.0:1, so color must still choose the optimal contrast
        // (>= 4.5:1).
        let grayPalette = PurloryPalette(hexes: Array(repeating: 0x777777, count: 5))
        let lightOnGray = PurloryTheme.light.tinted(with: grayPalette, dark: false)
        for ic in [false, true] {
            let labelRatio = PurloryTheme.composited(
                lightOnGray.linkLabelColor(increaseContrast: ic),
                over: lightOnGray.editorSurface
            )
            .contrastRatio(against: lightOnGray.editorSurface)
            let syntaxRatio = PurloryTheme.composited(
                lightOnGray.linkSyntaxColor(increaseContrast: ic),
                over: lightOnGray.editorSurface
            )
            .contrastRatio(against: lightOnGray.editorSurface)
            XCTAssertGreaterThanOrEqual(
                labelRatio,
                4.5,
                "Mid-gray label contrast should pick optimal black/white (>= 4.5:1), got \(labelRatio)"
            )
            XCTAssertGreaterThanOrEqual(
                syntaxRatio,
                4.5,
                "Mid-gray syntax contrast should pick optimal black/white (>= 4.5:1), got \(syntaxRatio)"
            )
        }
    }

    func testBulkMultiParagraphConvertSelectionBlockRebuildsSerialCacheAtMostOnce() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true, mode: .fiction)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)

        let lineCount = 48
        let body = (0 ..< lineCount).map { "문단 \($0) $x_\($0)$ 끝" }.joined(separator: "\n")
        h.fixture.session.updateSelectedDocumentBody(body)
        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        await h.layout()

        // Prime serialization cache before measuring conversion rebuild count.
        _ = editor.serialize()
        let beforeRebuilds = editor.serialCacheRebuildCount

        editor.setSelectedRange(NSRange(location: 0, length: (editor.string as NSString).length))
        editor.convertSelectionBlock(to: .code)
        await h.layout()
        let serialized = editor.serialize()
        let rebuildDelta = editor.serialCacheRebuildCount - beforeRebuilds

        XCTAssertLessThanOrEqual(
            rebuildDelta, 1,
            "Bulk converting \(lineCount) paragraphs must rebuild serial cache at most once, got \(rebuildDelta)"
        )
        XCTAssertFalse(serialized.contains("\u{FFFC}"))
        XCTAssertEqual(serialized, "```\n\(body)\n```")
    }

    func testMultiParagraphBlockConversionRestoresSelectionAcrossUndoAndRedo() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true, mode: .fiction)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)

        let initial = "# 제목 줄\n앞 **굵은** $x^2$ 뒤\n셋째 $y^2$ 줄\n넷째 줄"
        h.fixture.session.updateSelectedDocumentBody(initial)
        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        await h.layout()

        let originalSelection = NSRange(location: 2, length: 18)
        editor.setSelectedRange(originalSelection)
        editor.convertSelectionBlock(to: .code)
        await h.layout()

        let convertedSelection = editor.selectedRange()
        XCTAssertGreaterThan(
            convertedSelection.length,
            originalSelection.length,
            "Expanded math should widen selection cleanly"
        )
        XCTAssertFalse(editor.string.contains("\u{FFFC}"))

        editor.undo(nil)
        await h.layout()
        XCTAssertEqual(editor.serialize(), initial)
        XCTAssertEqual(
            editor.selectedRange(), originalSelection,
            "Undo after multi-paragraph block conversion must restore exact original selection"
        )

        editor.redo(nil)
        await h.layout()
        XCTAssertFalse(editor.string.contains("\u{FFFC}"))
        XCTAssertEqual(
            editor.selectedRange(), convertedSelection,
            "Redo after multi-paragraph block conversion must restore exact converted selection"
        )
    }

    func testCorruptLegacyLineSpacingMarksMigrationCompleteOnce() throws {
        let corruptLegacyValues: [(name: String, value: Any)] = [
            ("bool-true", true),
            ("bool-false", false),
            ("nan", Double.nan),
            ("pos-inf", Double.infinity),
            ("string", "corrupt")
        ]

        for testCase in corruptLegacyValues {
            let suite = "purlory-phase1a-legacy-corrupt-\(testCase.name)-\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }

            defaults.set(testCase.value, forKey: "editor.lineSpacing")
            let first = CompletionSettings(defaults: defaults)
            XCTAssertEqual(first.lineHeightMultiple, CompletionSettings.defaultLineHeightMultiple, accuracy: 0.0001)
            XCTAssertNotNil(
                defaults.object(forKey: "editor.lineHeightMultiple"),
                "[\(testCase.name)] corrupt legacy migration must still persist default 1.62x to mark migration complete"
            )
            XCTAssertEqual(defaults.double(forKey: "editor.lineHeightMultiple"), 1.62, accuracy: 0.0001)

            // Mutating legacy key later must NOT re-trigger migration.
            defaults.set(7.0, forKey: "editor.lineSpacing")
            let second = CompletionSettings(defaults: defaults)
            XCTAssertEqual(
                second.lineHeightMultiple,
                CompletionSettings.defaultLineHeightMultiple,
                accuracy: 0.0001,
                "[\(testCase.name)] subsequent reload must ignore later legacy editor.lineSpacing edits"
            )
        }
    }
}

extension Phase1ATypoAndPureMarkdownTests {
    // MARK: - 512b251f follow-up audit regression tests

    func testMultiSelectionPasteWithInlineMathInFirstRangeSurvivesProjectEditorAndUndo() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true, mode: .fiction)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)

        h.fixture.session.updateSelectedDocumentBody("첫 $a^2$ 꼬리\n둘 $b$ 꼬리")
        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        await h.layout()

        // Line 1: "첫 \u{FFFC} 꼬리\n" ("첫 \u{FFFC}" is {0, 3})
        // Line 2: "둘 \u{FFFC} 꼬리" ("둘 \u{FFFC}" is {7, 3})
        editor.selectedRanges = [
            NSValue(range: NSRange(location: 0, length: 3)),
            NSValue(range: NSRange(location: 7, length: 3))
        ]
        let pb = NSPasteboard.withUniqueName()
        XCTAssertTrue(editor.writeSelection(to: pb, types: editor.writablePasteboardTypes))
        XCTAssertEqual(pb.string(forType: .string), "첫 $a^2$\n둘 $b$")
        XCTAssertNotNil(pb.propertyList(forType: .multipleTextSelection))

        // Switch to target content and paste across two disjoint selections.
        h.fixture.session.updateSelectedDocumentBody("ONE A\nTWO B")
        await h.layout()
        editor.undoManager?.removeAllActions()
        editor.selectedRanges = [
            NSValue(range: NSRange(location: 0, length: 3)),
            NSValue(range: NSRange(location: 6, length: 3))
        ]
        XCTAssertTrue(editor.readSelection(from: pb))
        await h.layout()

        XCTAssertEqual(editor.serialize(), "첫 $a^2$ A\n둘 $b$ B")
        let storage = try XCTUnwrap(editor.textStorage)
        var atoms: [String] = []
        storage
            .enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length),
                                options: []) { value, _, _ in
                if let atom = value as? MathAtomAttachment { atoms.append(atom.latex) }
            }
        XCTAssertEqual(
            atoms,
            ["a^2", "b"],
            "Both pasted ranges should render as MathAtomAttachment after paste finishes"
        )

        try await h.fixture.session.saveNow()
        let reloaded = try await h.fixture.store.load(id: h.fixture.project.id)
        let docID = try XCTUnwrap(h.initialDocumentID)
        let saved = try XCTUnwrap(reloaded.documents.first { $0.id == docID })
        XCTAssertEqual(saved.body, "첫 $a^2$ A\n둘 $b$ B")

        // Undo must cleanly restore target text without orphan U+FFFC or crash.
        editor.undo(nil)
        await h.layout()
        XCTAssertFalse(
            editor.string.contains("\u{FFFC}"),
            "Undo after multi-paste must not leave bare U+FFFC: \(editor.string.debugDescription)"
        )
        XCTAssertFalse(editor.serialize().contains("\u{FFFC}"))
    }

    func testInsertMarkdownLinkAtSelectionPreservesInlineFormattingAndRoundTrips() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true, mode: .fiction)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)

        // Case A: Selection starts plain, spans bold + inline math ("앞 **굵게** $x$ 뒤").
        h.fixture.session.updateSelectedDocumentBody("앞 **굵게** $x$ 뒤")
        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        await h.layout()

        // Storage string: "앞 굵게 \u{FFFC} 뒤" -> "앞 굵게 \u{FFFC}" is {0, 6}
        editor.setSelectedRange(NSRange(location: 0, length: 6))
        editor.insertMarkdownLinkAtSelection()
        await h.layout()
        let caseASerialized = editor.serialize()
        XCTAssertTrue(
            caseASerialized.hasPrefix("[앞 **굵게** $x$]("),
            "Case A must preserve **굵게** and $x$ inside link label, got: \(caseASerialized.debugDescription)"
        )
        XCTAssertTrue(caseASerialized.hasSuffix(") 뒤"))

        let freshA = BlockTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 800))
        freshA.textStorage?.delegate = freshA
        freshA.load(markdown: caseASerialized)
        XCTAssertEqual(freshA.serialize(), caseASerialized, "Case A must round-trip cleanly after reload")

        // Case B: Selection starts directly on bold text ("**굵게** $x$ 뒤").
        h.fixture.session.updateSelectedDocumentBody("**굵게** $x$ 뒤")
        await h.layout()
        // Storage string: "굵게 \u{FFFC} 뒤" -> "굵게 \u{FFFC}" is {0, 4}
        editor.setSelectedRange(NSRange(location: 0, length: 4))
        editor.insertMarkdownLinkAtSelection()
        await h.layout()
        let caseBSerialized = editor.serialize()
        XCTAssertTrue(
            caseBSerialized.hasPrefix("[**굵게** $x$]("),
            "Case B must not bleed bold onto brackets, $x$, or URL; got: \(caseBSerialized.debugDescription)"
        )
        XCTAssertTrue(caseBSerialized.hasSuffix(") 뒤"))

        let freshB = BlockTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 800))
        freshB.textStorage?.delegate = freshB
        freshB.load(markdown: caseBSerialized)
        XCTAssertEqual(freshB.serialize(), caseBSerialized, "Case B must round-trip cleanly after reload")

        // Undo / Redo after Case B link wrap must cleanly restore bold + inline math atom.
        editor.undo(nil)
        await h.layout()
        XCTAssertEqual(editor.serialize(), "**굵게** $x$ 뒤")
        let storageB = try XCTUnwrap(editor.textStorage)
        XCTAssertEqual(storageB.attribute(.purloryBold, at: 0, effectiveRange: nil) as? Bool, true)
        XCTAssertTrue(storageB.attribute(.attachment, at: 3, effectiveRange: nil) is MathAtomAttachment)
        editor.redo(nil)
        await h.layout()
        XCTAssertEqual(editor.serialize(), caseBSerialized)

        // Case C: URL paste over formatted selection containing bold + inline math.
        h.fixture.session.updateSelectedDocumentBody("앞 **굵게** $x$ 뒤")
        await h.layout()
        let urlPb = NSPasteboard.withUniqueName()
        urlPb.clearContents()
        urlPb.setString("https://example.com", forType: .string)
        editor.setSelectedRange(NSRange(location: 0, length: 6))
        XCTAssertTrue(editor.readSelection(from: urlPb))
        await h.layout()
        XCTAssertEqual(editor.serialize(), "[앞 **굵게** $x$](https://example.com) 뒤")
    }

    func testSingleParagraphBlockConversionUsesIncrementalSerialCacheOnLargeDocument() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true, mode: .fiction)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)

        let body = (0 ..< 1000).map { "문단 \($0)" }.joined(separator: "\n")
        h.fixture.session.updateSelectedDocumentBody(body)
        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        await h.layout()

        _ = editor.serialize()
        let beforeRebuilds = editor.serialCacheRebuildCount

        // Convert only paragraph 0 to H1: must update cache incrementally (0 full rebuilds).
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        editor.convertSelectionBlock(to: .h1)
        await h.layout()
        let afterH1 = editor.serialize()
        XCTAssertEqual(
            editor.serialCacheRebuildCount,
            beforeRebuilds,
            "Single-paragraph heading conversion must use incremental serial cache (0 full rebuilds)"
        )
        XCTAssertTrue(afterH1.hasPrefix("# 문단 0\n문단 1\n"))

        // Convert paragraph 0 to code block: must still avoid full rebuild and emit code fences accurately.
        editor.convertSelectionBlock(to: .code)
        await h.layout()
        let afterCode = editor.serialize()
        XCTAssertEqual(
            editor.serialCacheRebuildCount,
            beforeRebuilds,
            "Single-paragraph code conversion must use incremental serial cache (0 full rebuilds)"
        )
        XCTAssertTrue(afterCode.hasPrefix("```\n문단 0\n```\n문단 1\n"))
    }

    func testRejectedConvertSelectionBlockDoesNotCreateEmptyUndoAction() {
        final class RejectingTextDelegate: NSObject, NSTextViewDelegate {
            var calls = 0
            func textView(
                _ textView: NSTextView,
                shouldChangeTextIn affectedCharRange: NSRange,
                replacementString: String?
            ) -> Bool {
                calls += 1
                return false
            }

            func textView(
                _ textView: NSTextView,
                shouldChangeTextInRanges affectedRanges: [NSValue],
                replacementStrings: [String]?
            ) -> Bool {
                calls += 1
                return false
            }
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let editor = BlockTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        editor.allowsUndo = true
        editor.textStorage?.delegate = editor
        editor.load(markdown: "앞 $x^2$ 뒤")
        window.contentView = editor
        window.makeKeyAndOrderFront(nil)
        defer { window.contentView = nil
            window.close()
        }

        let delegate = RejectingTextDelegate()
        editor.delegate = delegate
        editor.undoManager?.removeAllActions()
        XCTAssertEqual(editor.undoManager?.canUndo, false)

        editor.setSelectedRange(NSRange(location: 0, length: (editor.string as NSString).length))
        editor.convertSelectionBlock(to: .code)

        XCTAssertGreaterThan(delegate.calls, 0, "Delegate must be consulted by shouldChangeText")
        XCTAssertEqual(editor.serialize(), "앞 $x^2$ 뒤")
        XCTAssertEqual(
            editor.undoManager?.canUndo,
            false,
            "Rejected block conversion must not push an empty undo action"
        )
    }

    // MARK: - a9103987 follow-up audit regression tests

    func testInsertMarkdownLinkInsideMultilineMathPreservesMathDelimiter() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true, mode: .fiction)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)

        h.fixture.session.updateSelectedDocumentBody("$$\na+b\nc+d\n$$")
        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        await h.layout()

        let ns = editor.string as NSString
        let abRange = ns.range(of: "a+b")
        XCTAssertNotEqual(abRange.location, NSNotFound)
        editor.setSelectedRange(abRange)
        editor.insertMarkdownLinkAtSelection()
        await h.layout()

        let storage = try XCTUnwrap(editor.textStorage)
        let delim = storage.attribute(.purloryMathDelim, at: abRange.location, effectiveRange: nil) as? String
        XCTAssertEqual(delim, "mid", "Link insertion at start of multiline math row must preserve .purloryMathDelim")

        let serialized = editor.serialize()
        XCTAssertFalse(
            serialized.contains("$$[a+b]"),
            "Multiline math mid row must not gain extra $$ delimiters, got: \(serialized.debugDescription)"
        )
        XCTAssertTrue(serialized.hasPrefix("$$\n[a+b]("), "Got: \(serialized.debugDescription)")
        XCTAssertTrue(serialized.hasSuffix("\nc+d\n$$"), "Got: \(serialized.debugDescription)")

        try await h.fixture.session.saveNow()
        let reloaded = try await h.fixture.store.load(id: h.fixture.project.id)
        let docID = try XCTUnwrap(h.initialDocumentID)
        let saved = try XCTUnwrap(reloaded.documents.first { $0.id == docID })
        XCTAssertEqual(saved.body, serialized)
        XCTAssertFalse(saved.body.contains("$$[a+b]"))
    }

    func testPastingPlainBoldMarkdownAppliesInlineBoldWithoutMathPresent() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true, mode: .fiction)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)

        h.fixture.session.updateSelectedDocumentBody("")
        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        await h.layout()

        let pb = NSPasteboard.withUniqueName()
        pb.clearContents()
        pb.setString("**굵게**", forType: .string)
        XCTAssertTrue(editor.readSelection(from: pb))
        await h.layout()

        XCTAssertEqual(editor.string, "굵게", "Pasting **굵게** must consume asterisks and style bold")
        let storage = try XCTUnwrap(editor.textStorage)
        XCTAssertEqual(storage.attribute(.purloryBold, at: 0, effectiveRange: nil) as? Bool, true)
        XCTAssertEqual(editor.serialize(), "**굵게**")
    }

    func testMultiSelectionPasteWithTrailingTextAfterInlineMathCollapsesAllChunksImmediately() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true, mode: .fiction)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)

        h.fixture.session.updateSelectedDocumentBody("첫 $a^2$ 꼬리\n둘 $b$ 끝")
        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        await h.layout()

        // Line 1: "첫 \u{FFFC} 꼬리\n" -> "첫 \u{FFFC} 꼬리" is {0, 6}
        // Line 2: "둘 \u{FFFC} 끝" -> {7, 5}
        editor.selectedRanges = [
            NSValue(range: NSRange(location: 0, length: 6)),
            NSValue(range: NSRange(location: 7, length: 5))
        ]
        let pb = NSPasteboard.withUniqueName()
        XCTAssertTrue(editor.writeSelection(to: pb, types: editor.writablePasteboardTypes))
        XCTAssertEqual(pb.string(forType: .string), "첫 $a^2$ 꼬리\n둘 $b$ 끝")
        XCTAssertNotNil(pb.propertyList(forType: .multipleTextSelection))

        h.fixture.session.updateSelectedDocumentBody("ONE A\nTWO B")
        await h.layout()
        editor.selectedRanges = [
            NSValue(range: NSRange(location: 0, length: 3)),
            NSValue(range: NSRange(location: 6, length: 3))
        ]
        XCTAssertTrue(editor.readSelection(from: pb))
        await h.layout()

        XCTAssertEqual(editor.serialize(), "첫 $a^2$ 꼬리 A\n둘 $b$ 끝 B")
        let storage = try XCTUnwrap(editor.textStorage)
        var atoms: [String] = []
        storage
            .enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length),
                                options: []) { value, _, _ in
                if let atom = value as? MathAtomAttachment { atoms.append(atom.latex) }
            }
        XCTAssertEqual(
            atoms, ["a^2", "b"],
            "Both pasted chunks with trailing text after math must collapse immediately without leaving caret"
        )
    }

    func testRejectedURLPasteLinkWrapDoesNotFallThroughToPlainTextPaste() {
        final class SelectiveURLDelegate: NSObject, NSTextViewDelegate {
            var calls = 0
            func textView(
                _ textView: NSTextView,
                shouldChangeTextIn affectedCharRange: NSRange,
                replacementString: String?
            ) -> Bool {
                calls += 1
                if let replacementString, replacementString.hasPrefix("[") {
                    return false
                }
                return true
            }

            func textView(
                _ textView: NSTextView,
                shouldChangeTextInRanges affectedRanges: [NSValue],
                replacementStrings: [String]?
            ) -> Bool {
                calls += 1
                if let first = replacementStrings?.first, first.hasPrefix("[") {
                    return false
                }
                return true
            }
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let editor = BlockTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        editor.allowsUndo = true
        editor.textStorage?.delegate = editor
        editor.load(markdown: "원고")
        window.contentView = editor
        window.makeKeyAndOrderFront(nil)
        defer { window.contentView = nil
            window.close()
        }

        let delegate = SelectiveURLDelegate()
        editor.delegate = delegate
        editor.undoManager?.removeAllActions()
        XCTAssertEqual(editor.undoManager?.canUndo, false)

        let pb = NSPasteboard.withUniqueName()
        pb.clearContents()
        pb.setString("https://example.com", forType: .string)

        editor.setSelectedRange(NSRange(location: 0, length: (editor.string as NSString).length))
        XCTAssertFalse(editor.readSelection(from: pb))
        XCTAssertEqual(editor.serialize(), "원고", "Rejected URL link wrap must not overwrite selection with raw URL")
        XCTAssertEqual(delegate.calls, 1, "Delegate must only be consulted once on rejected URL link wrap")
        XCTAssertEqual(editor.undoManager?.canUndo, false, "Rejected URL link wrap must leave canUndo == false")
    }

    // MARK: - 0f49170e follow-up audit regression tests

    func testMultiSelectionPasteInSameParagraphPreservesCaretBeforeFollowingMath() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true, mode: .fiction)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)

        h.fixture.session.updateSelectedDocumentBody("가\n둘 $longformula$ 끝")
        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        await h.layout()

        // Line 1: "가\n" -> "가" is {0, 1}
        // Line 2: "둘 \u{FFFC} 끝" -> {2, 5}
        editor.selectedRanges = [
            NSValue(range: NSRange(location: 0, length: 1)),
            NSValue(range: NSRange(location: 2, length: 5))
        ]
        let pb = NSPasteboard.withUniqueName()
        XCTAssertTrue(editor.writeSelection(to: pb, types: editor.writablePasteboardTypes))
        XCTAssertEqual(pb.string(forType: .string), "가\n둘 $longformula$ 끝")
        XCTAssertNotNil(pb.propertyList(forType: .multipleTextSelection))

        h.fixture.session.updateSelectedDocumentBody("ONE A TWO B")
        await h.layout()
        editor.selectedRanges = [
            NSValue(range: NSRange(location: 0, length: 3)),
            NSValue(range: NSRange(location: 6, length: 3))
        ]
        XCTAssertTrue(editor.readSelection(from: pb))
        await h.layout()

        let storage = try XCTUnwrap(editor.textStorage)
        var atoms: [String] = []
        storage
            .enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length),
                                options: []) { value, _, _ in
                if let atom = value as? MathAtomAttachment { atoms.append(atom.latex) }
            }
        XCTAssertEqual(atoms, ["longformula"], "Inline math in second pasted chunk must collapse immediately")
        XCTAssertEqual(
            editor.selectedRange(),
            NSRange(location: 1, length: 0),
            "Caret after first chunk must not shift backward when collapsing a following math span in the same paragraph"
        )

        editor.insertText("!", replacementRange: NSRange(location: NSNotFound, length: 0))
        await h.layout()
        XCTAssertEqual(
            editor.serialize(),
            "가! A 둘 $longformula$ 끝 B",
            "Subsequent typing must land immediately after first pasted chunk"
        )
    }

    func testMultiSelectionPasteWithBoldAndMathAppliesBothImmediately() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true, mode: .fiction)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)

        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        // Build a genuine native multi-selection pasteboard containing raw "**굵게**" and "$x$ 뒤".
        editor.load(markdown: "**굵게**\n$x$ 뒤", sourceMode: true)
        editor.selectedRanges = [
            NSValue(range: NSRange(location: 0, length: 6)),
            NSValue(range: NSRange(location: 7, length: 5))
        ]
        let pb = NSPasteboard.withUniqueName()
        XCTAssertTrue(editor.writeSelection(to: pb, types: editor.writablePasteboardTypes))
        XCTAssertEqual(pb.string(forType: .string), "**굵게**\n$x$ 뒤")
        XCTAssertNotNil(pb.propertyList(forType: .multipleTextSelection))

        editor.load(markdown: "ONE A\nTWO B", sourceMode: false)
        await h.layout()
        editor.selectedRanges = [
            NSValue(range: NSRange(location: 0, length: 3)),
            NSValue(range: NSRange(location: 6, length: 3))
        ]
        XCTAssertTrue(editor.readSelection(from: pb))
        await h.layout()

        let storage = try XCTUnwrap(editor.textStorage)
        XCTAssertEqual(
            editor.string,
            "굵게 A\n\u{FFFC} 뒤 B",
            "Multi-selection paste must convert bold markdown in first chunk and collapse math in second chunk immediately"
        )
        XCTAssertEqual(storage.attribute(.purloryBold, at: 0, effectiveRange: nil) as? Bool, true)
        XCTAssertEqual(storage.attribute(.purloryBold, at: 1, effectiveRange: nil) as? Bool, true)
        XCTAssertNil(storage.attribute(.purloryBold, at: 2, effectiveRange: nil))
        let atom = storage.attribute(.attachment, at: 5, effectiveRange: nil) as? MathAtomAttachment
        XCTAssertEqual(atom?.latex, "x")
        XCTAssertEqual(editor.serialize(), "**굵게** A\n$x$ 뒤 B")

        // Typing right after the converted bold chunk must land after "굵게" without bleeding bold.
        editor.insertText("!", replacementRange: NSRange(location: NSNotFound, length: 0))
        await h.layout()
        XCTAssertEqual(editor.serialize(), "**굵게**! A\n$x$ 뒤 B")
    }

    func testMultiSelectionPasteReversedMathAndBoldAppliesBothAndPreservesCaret() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true, mode: .fiction)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)

        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        editor.load(markdown: "$x$ 뒤\n**굵게**", sourceMode: true)
        editor.selectedRanges = [
            NSValue(range: NSRange(location: 0, length: 5)),
            NSValue(range: NSRange(location: 6, length: 6))
        ]
        let pb = NSPasteboard.withUniqueName()
        XCTAssertTrue(editor.writeSelection(to: pb, types: editor.writablePasteboardTypes))
        XCTAssertNotNil(pb.propertyList(forType: .multipleTextSelection))

        editor.load(markdown: "ONE A\nTWO B", sourceMode: false)
        await h.layout()
        editor.selectedRanges = [
            NSValue(range: NSRange(location: 0, length: 3)),
            NSValue(range: NSRange(location: 6, length: 3))
        ]
        XCTAssertTrue(editor.readSelection(from: pb))
        await h.layout()

        let storage = try XCTUnwrap(editor.textStorage)
        XCTAssertEqual(editor.string, "\u{FFFC} 뒤 A\n굵게 B")
        XCTAssertEqual((storage.attribute(.attachment, at: 0, effectiveRange: nil) as? MathAtomAttachment)?.latex, "x")
        XCTAssertEqual(storage.attribute(.purloryBold, at: 7, effectiveRange: nil) as? Bool, true)
        XCTAssertEqual(editor.serialize(), "$x$ 뒤 A\n**굵게** B")

        editor.insertText("!", replacementRange: NSRange(location: NSNotFound, length: 0))
        await h.layout()
        XCTAssertEqual(editor.serialize(), "$x$ 뒤! A\n**굵게** B")
    }

    func testMultiSelectionPasteSameParagraphBoldAndMathPreservesCaretAndUndoRedo() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true, mode: .fiction)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)

        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        editor.load(markdown: "**굵게**\n둘 $longformula$ 끝", sourceMode: true)
        editor.selectedRanges = [
            NSValue(range: NSRange(location: 0, length: 6)),
            NSValue(range: NSRange(location: 7, length: 17))
        ]
        let pb = NSPasteboard.withUniqueName()
        XCTAssertTrue(editor.writeSelection(to: pb, types: editor.writablePasteboardTypes))
        XCTAssertNotNil(pb.propertyList(forType: .multipleTextSelection))

        editor.load(markdown: "ONE A TWO B", sourceMode: false)
        editor.undoManager?.removeAllActions()
        await h.layout()

        editor.selectedRanges = [
            NSValue(range: NSRange(location: 0, length: 3)),
            NSValue(range: NSRange(location: 6, length: 3))
        ]
        XCTAssertTrue(editor.readSelection(from: pb))
        await h.layout()

        let storage = try XCTUnwrap(editor.textStorage)
        XCTAssertEqual(editor.string, "굵게 A 둘 \u{FFFC} 끝 B")
        XCTAssertEqual(storage.attribute(.purloryBold, at: 0, effectiveRange: nil) as? Bool, true)
        XCTAssertEqual(storage.attribute(.purloryBold, at: 1, effectiveRange: nil) as? Bool, true)
        XCTAssertNil(storage.attribute(.purloryBold, at: 2, effectiveRange: nil))
        XCTAssertEqual(
            (storage.attribute(.attachment, at: 7, effectiveRange: nil) as? MathAtomAttachment)?.latex,
            "longformula"
        )
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 2, length: 0))
        XCTAssertEqual(editor.serialize(), "**굵게** A 둘 $longformula$ 끝 B")

        editor.insertText("!", replacementRange: NSRange(location: NSNotFound, length: 0))
        await h.layout()
        XCTAssertEqual(editor.serialize(), "**굵게**! A 둘 $longformula$ 끝 B")

        // Undo through typing and paste back to original paragraph, then redo back to final state.
        var undoSteps = 0
        while editor.undoManager?.canUndo == true, undoSteps < 10 {
            editor.undoManager?.undo()
            undoSteps += 1
        }
        await h.layout()
        XCTAssertEqual(editor.serialize(), "ONE A TWO B")

        var redoSteps = 0
        while editor.undoManager?.canRedo == true, redoSteps < 10 {
            editor.undoManager?.redo()
            redoSteps += 1
        }
        await h.layout()
        XCTAssertEqual(editor.serialize(), "**굵게**! A 둘 $longformula$ 끝 B")
    }

    // MARK: - e6ad6d30 follow-up audit regression tests

    func testMultiSelectionPasteWrappingExistingMathAtomPreservesAtom() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true, mode: .fiction)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)

        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        editor.load(markdown: "**가\n끝**", sourceMode: true)
        editor.selectedRanges = [
            NSValue(range: NSRange(location: 0, length: 3)),
            NSValue(range: NSRange(location: 4, length: 3))
        ]
        let pb = NSPasteboard.withUniqueName()
        XCTAssertTrue(editor.writeSelection(to: pb, types: editor.writablePasteboardTypes))
        XCTAssertNotNil(pb.propertyList(forType: .multipleTextSelection))

        h.fixture.session.updateSelectedDocumentBody("ONE $x$ TWO B")
        await h.layout()
        editor.undoManager?.removeAllActions()
        // "ONE \u{FFFC} TWO B": ONE={0,3}, TWO={6,3}
        editor.selectedRanges = [
            NSValue(range: NSRange(location: 0, length: 3)),
            NSValue(range: NSRange(location: 6, length: 3))
        ]
        XCTAssertTrue(editor.readSelection(from: pb))
        await h.layout()

        let storage = try XCTUnwrap(editor.textStorage)
        var atoms: [String] = []
        var bareObjectReplacements = 0
        let ns = storage.string as NSString
        for i in 0 ..< ns.length where ns.character(at: i) == 0xFFFC {
            if let atom = storage.attribute(.attachment, at: i, effectiveRange: nil) as? MathAtomAttachment {
                atoms.append(atom.latex)
            } else {
                bareObjectReplacements += 1
            }
        }
        XCTAssertEqual(
            bareObjectReplacements,
            0,
            "Wrapping an existing inline math atom in bold markers must not strip its attachment"
        )
        XCTAssertEqual(atoms, ["x"], "Existing inline math atom must survive wrapping emphasis markers")
        XCTAssertEqual(editor.serialize(), "**가 $x$ 끝** B")

        try await h.fixture.session.saveNow()
        let reloaded = try await h.fixture.store.load(id: h.fixture.project.id)
        let docID = try XCTUnwrap(h.initialDocumentID)
        let saved = try XCTUnwrap(reloaded.documents.first { $0.id == docID })
        XCTAssertEqual(saved.body, "**가 $x$ 끝** B")
        XCTAssertFalse(saved.body.contains("\u{FFFC}"), "Saved Markdown must never contain bare U+FFFC")

        editor.load(markdown: saved.body)
        let reloadedStorage = try XCTUnwrap(editor.textStorage)
        var reloadedAtoms: [String] = []
        reloadedStorage.enumerateAttribute(
            .attachment,
            in: NSRange(location: 0, length: reloadedStorage.length),
            options: []
        ) { value, _, _ in
            if let atom = value as? MathAtomAttachment { reloadedAtoms.append(atom.latex) }
        }
        XCTAssertEqual(reloadedAtoms, ["x"])

        // Also verify inline-code markers wrapping an existing math atom expand it to literal `$x$` (never bare
        // U+FFFC).
        editor.load(markdown: "`가\n끝`", sourceMode: true)
        editor.selectedRanges = [
            NSValue(range: NSRange(location: 0, length: 2)),
            NSValue(range: NSRange(location: 3, length: 2))
        ]
        let codePb = NSPasteboard.withUniqueName()
        XCTAssertTrue(editor.writeSelection(to: codePb, types: editor.writablePasteboardTypes))
        editor.load(markdown: "ONE $x$ TWO B", sourceMode: false)
        await h.layout()
        editor.selectedRanges = [
            NSValue(range: NSRange(location: 0, length: 3)),
            NSValue(range: NSRange(location: 6, length: 3))
        ]
        XCTAssertTrue(editor.readSelection(from: codePb))
        await h.layout()
        XCTAssertFalse(
            editor.string.contains("\u{FFFC}"),
            "Wrapping math atom in inline code must expand to literal $x$"
        )
        XCTAssertEqual(editor.serialize(), "`가 $x$ 끝` B")
    }

    func testMultiSelectionPasteCrossChunkEmphasisKeepsCaretAfterFirstChunk() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true, mode: .fiction)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)

        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)

        for (openChunk, closeChunk, expected) in [
            ("**가", "나**", "**가! A 나** B"),
            ("~~가", "나~~", "~~가! A 나~~ B")
        ] {
            editor.load(markdown: "\(openChunk)\n\(closeChunk)", sourceMode: true)
            editor.selectedRanges = [
                NSValue(range: NSRange(location: 0, length: (openChunk as NSString).length)),
                NSValue(range: NSRange(
                    location: (openChunk as NSString).length + 1,
                    length: (closeChunk as NSString).length
                ))
            ]
            let pb = NSPasteboard.withUniqueName()
            XCTAssertTrue(editor.writeSelection(to: pb, types: editor.writablePasteboardTypes))
            XCTAssertNotNil(pb.propertyList(forType: .multipleTextSelection))

            editor.load(markdown: "ONE A TWO B", sourceMode: false)
            await h.layout()
            editor.selectedRanges = [
                NSValue(range: NSRange(location: 0, length: 3)),
                NSValue(range: NSRange(location: 6, length: 3))
            ]
            XCTAssertTrue(editor.readSelection(from: pb))
            await h.layout()

            XCTAssertEqual(
                editor.selectedRange(),
                NSRange(location: 1, length: 0),
                "Caret must remain right after first chunk '가', not jump to end of cross-chunk emphasis"
            )
            editor.insertText("!", replacementRange: NSRange(location: NSNotFound, length: 0))
            await h.layout()
            XCTAssertEqual(editor.serialize(), expected)
        }
    }

    func testBoldInlineMathRoundTripsWithoutDroppingOrSplittingEmphasis() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true, mode: .fiction)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)

        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)

        for (chunk1, expectedLine1) in [
            ("**$x$**", "**$x$** A"),
            ("**앞 $x$ 뒤**", "**앞 $x$ 뒤** A")
        ] {
            editor.load(markdown: "\(chunk1)\n둘", sourceMode: true)
            editor.selectedRanges = [
                NSValue(range: NSRange(location: 0, length: (chunk1 as NSString).length)),
                NSValue(range: NSRange(location: (chunk1 as NSString).length + 1, length: 1))
            ]
            let pb = NSPasteboard.withUniqueName()
            XCTAssertTrue(editor.writeSelection(to: pb, types: editor.writablePasteboardTypes))
            XCTAssertNotNil(pb.propertyList(forType: .multipleTextSelection))

            h.fixture.session.updateSelectedDocumentBody("ONE A\nTWO B")
            await h.layout()
            editor.selectedRanges = [
                NSValue(range: NSRange(location: 0, length: 3)),
                NSValue(range: NSRange(location: 6, length: 3))
            ]
            XCTAssertTrue(editor.readSelection(from: pb))
            await h.layout()

            let expected = "\(expectedLine1)\n둘 B"
            XCTAssertEqual(
                editor.serialize(),
                expected,
                "First serialization must preserve emphasis around math for \(chunk1)"
            )

            try await h.fixture.session.saveNow()
            let reloaded = try await h.fixture.store.load(id: h.fixture.project.id)
            let docID = try XCTUnwrap(h.initialDocumentID)
            let saved = try XCTUnwrap(reloaded.documents.first { $0.id == docID })
            XCTAssertEqual(saved.body, expected)

            editor.load(markdown: saved.body)
            XCTAssertEqual(
                editor.serialize(),
                expected,
                "Reload + reserialize must preserve emphasis around math for \(chunk1)"
            )
        }
    }

    func testMultiSelectionPasteSameParagraphUndoRedoPasteOnlyRestoresCaret() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true, mode: .fiction)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)

        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        editor.load(markdown: "**굵게**\n둘 $longformula$ 끝", sourceMode: true)
        editor.selectedRanges = [
            NSValue(range: NSRange(location: 0, length: 6)),
            NSValue(range: NSRange(location: 7, length: 17))
        ]
        let pb = NSPasteboard.withUniqueName()
        XCTAssertTrue(editor.writeSelection(to: pb, types: editor.writablePasteboardTypes))
        XCTAssertNotNil(pb.propertyList(forType: .multipleTextSelection))

        editor.load(markdown: "ONE A TWO B", sourceMode: false)
        editor.undoManager?.removeAllActions()
        await h.layout()

        editor.selectedRanges = [
            NSValue(range: NSRange(location: 0, length: 3)),
            NSValue(range: NSRange(location: 6, length: 3))
        ]
        XCTAssertTrue(editor.readSelection(from: pb))
        await h.layout()
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 2, length: 0))

        // Undo only the paste, then redo only the paste.
        editor.undoManager?.undo()
        await h.layout()
        XCTAssertEqual(editor.serialize(), "ONE A TWO B")

        editor.undoManager?.redo()
        await h.layout()
        XCTAssertEqual(editor.serialize(), "**굵게** A 둘 $longformula$ 끝 B")
        XCTAssertEqual(
            editor.selectedRange(),
            NSRange(location: 2, length: 0),
            "Redoing only the multi-selection paste must restore caret to {2, 0}, not after the math atom"
        )
        XCTAssertNil(editor.pendingPostUndoObserver, "Post-undo observer must be cleaned up synchronously")

        editor.insertText("?", replacementRange: NSRange(location: NSNotFound, length: 0))
        await h.layout()
        XCTAssertEqual(editor.serialize(), "**굵게**? A 둘 $longformula$ 끝 B")
    }

    func testUndoSingleCharAndRestyleAfterBoldPastePreserveCleanTypingAttributes() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true, mode: .fiction)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)

        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)

        func drainUndoEvent(_ manager: UndoManager) {
            let deadline = Date().addingTimeInterval(1)
            while manager.groupingLevel > 0, Date() < deadline {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.001))
            }
            XCTAssertEqual(manager.groupingLevel, 0)
        }

        // Subcase A: Undo only the "!" typed after converted bold paste (using native groupsByEvent), then type "?".
        let manager = try XCTUnwrap(editor.undoManager)
        let originalGroupsByEvent = manager.groupsByEvent
        manager.groupsByEvent = true
        defer { manager.groupsByEvent = originalGroupsByEvent }

        editor.load(markdown: "**굵게**\n둘 $longformula$ 끝", sourceMode: true)
        editor.selectedRanges = [
            NSValue(range: NSRange(location: 0, length: 6)),
            NSValue(range: NSRange(location: 7, length: 17))
        ]
        let pb = NSPasteboard.withUniqueName()
        XCTAssertTrue(editor.writeSelection(to: pb, types: editor.writablePasteboardTypes))

        editor.load(markdown: "ONE A TWO B", sourceMode: false)
        manager.removeAllActions()
        await h.layout()
        editor.selectedRanges = [
            NSValue(range: NSRange(location: 0, length: 3)),
            NSValue(range: NSRange(location: 6, length: 3))
        ]
        XCTAssertTrue(editor.readSelection(from: pb))
        drainUndoEvent(manager)
        await h.layout()

        editor.insertText("!", replacementRange: NSRange(location: NSNotFound, length: 0))
        drainUndoEvent(manager)
        await h.layout()
        XCTAssertEqual(editor.serialize(), "**굵게**! A 둘 $longformula$ 끝 B")

        manager.undo()
        drainUndoEvent(manager)
        await h.layout()
        XCTAssertEqual(editor.serialize(), "**굵게** A 둘 $longformula$ 끝 B")
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 2, length: 0))

        // Redo and undo "!" a second time to verify symmetric clean-caret undo restoration.
        manager.redo()
        drainUndoEvent(manager)
        await h.layout()
        XCTAssertEqual(editor.serialize(), "**굵게**! A 둘 $longformula$ 끝 B")

        manager.undo()
        drainUndoEvent(manager)
        await h.layout()
        XCTAssertEqual(editor.serialize(), "**굵게** A 둘 $longformula$ 끝 B")
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 2, length: 0))

        editor.insertText("?", replacementRange: NSRange(location: NSNotFound, length: 0))
        drainUndoEvent(manager)
        await h.layout()
        XCTAssertEqual(
            editor.serialize(),
            "**굵게**? A 둘 $longformula$ 끝 B",
            "Undoing only '!' must preserve clean non-bold typing attributes at the bold boundary"
        )

        // Subcase B: Restyling (font size change) right after pasting "**굵게**" must preserve clean typing attributes.
        let singlePb = NSPasteboard.withUniqueName()
        singlePb.clearContents()
        singlePb.setString("**굵게**", forType: .string)
        editor.load(markdown: "", sourceMode: false)
        await h.layout()
        XCTAssertTrue(editor.readSelection(from: singlePb))
        await h.layout()
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 2, length: 0))

        editor.baseFontSize = 22
        editor.restyleAll()
        await h.layout()

        editor.insertText("?", replacementRange: NSRange(location: NSNotFound, length: 0))
        await h.layout()
        XCTAssertEqual(
            editor.serialize(),
            "**굵게**?",
            "Font-size restyleAll right after bold conversion must not re-inherit bold onto subsequent typing"
        )
    }

    // MARK: - 2da15833 follow-up audit regression tests

    func testStyledMathContainingAsterisksSurvivesSaveReloadAndEdit() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true, mode: .fiction)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)

        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        let docID = try XCTUnwrap(h.initialDocumentID)

        for latex in ["x^{**}", "a*b"] {
            h.fixture.session.updateSelectedDocumentBody("앞 $\(latex)$ 뒤")
            await h.layout()
            // "앞 \u{FFFC} 뒤": math atom is at index 2
            editor.setSelectedRange(NSRange(location: 2, length: 1))
            editor.toggleInlineStyle(.purloryBold)
            await h.layout()

            let expectedBold = "앞 **$\(latex)$** 뒤"
            XCTAssertEqual(editor.serialize(), expectedBold)

            try await h.fixture.session.saveNow()
            let reloaded = try await h.fixture.store.load(id: h.fixture.project.id)
            let saved = try XCTUnwrap(reloaded.documents.first { $0.id == docID })
            XCTAssertEqual(saved.body, expectedBold)

            // Reload from persisted Markdown into a clean editor buffer and append "!" at EOF.
            editor.load(markdown: saved.body)
            await h.layout()

            let storage = try XCTUnwrap(editor.textStorage)
            XCTAssertEqual(
                editor.string,
                "앞 \u{FFFC} 뒤",
                "Reloaded bold $\(latex)$ must not leak asterisks or corrupt text"
            )
            let atom = try XCTUnwrap(storage.attribute(.attachment, at: 2, effectiveRange: nil) as? MathAtomAttachment)
            XCTAssertEqual(atom.latex, latex, "Reloaded LaTeX must remain verbatim without stripping asterisks")
            XCTAssertEqual(storage.attribute(.purloryBold, at: 2, effectiveRange: nil) as? Bool, true)
            XCTAssertEqual(editor.serialize(), expectedBold)

            editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
            editor.insertText("!", replacementRange: NSRange(location: NSNotFound, length: 0))
            await h.layout()
            XCTAssertEqual(editor.serialize(), "\(expectedBold)!")

            try await h.fixture.session.saveNow()
            let reloadedAfterEdit = try await h.fixture.store.load(id: h.fixture.project.id)
            let savedAfterEdit = try XCTUnwrap(reloadedAfterEdit.documents.first { $0.id == docID })
            XCTAssertEqual(savedAfterEdit.body, "\(expectedBold)!")
        }
    }

    func testMultiSelectionPasteCrossChunkInlineCodePreservesLiteralMarkdown() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true, mode: .fiction)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)

        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        let docID = try XCTUnwrap(h.initialDocumentID)

        for literal in ["**가**", "~~가~~"] {
            let openChunk = "`\(literal)"
            let closeChunk = "끝`"
            editor.load(markdown: "\(openChunk)\n\(closeChunk)", sourceMode: true)
            editor.selectedRanges = [
                NSValue(range: NSRange(location: 0, length: (openChunk as NSString).length)),
                NSValue(range: NSRange(
                    location: (openChunk as NSString).length + 1,
                    length: (closeChunk as NSString).length
                ))
            ]
            let pb = NSPasteboard.withUniqueName()
            XCTAssertTrue(editor.writeSelection(to: pb, types: editor.writablePasteboardTypes))
            XCTAssertNotNil(pb.propertyList(forType: .multipleTextSelection))

            h.fixture.session.updateSelectedDocumentBody("ONE A TWO B")
            await h.layout()
            editor.selectedRanges = [
                NSValue(range: NSRange(location: 0, length: 3)),
                NSValue(range: NSRange(location: 6, length: 3))
            ]
            XCTAssertTrue(editor.readSelection(from: pb))
            await h.layout()

            let expectedCode = "`\(literal) A 끝` B"
            XCTAssertEqual(
                editor.string,
                "\(literal) A 끝 B",
                "Literal delimiters inside cross-chunk inline code must not be stripped"
            )
            XCTAssertEqual(editor.serialize(), expectedCode)

            try await h.fixture.session.saveNow()
            let reloaded = try await h.fixture.store.load(id: h.fixture.project.id)
            let saved = try XCTUnwrap(reloaded.documents.first { $0.id == docID })
            XCTAssertEqual(saved.body, expectedCode)
        }
    }

    func testWrappingExistingItalicWithBoldRoundTripsCleanly() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true, mode: .fiction)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)

        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        let docID = try XCTUnwrap(h.initialDocumentID)

        editor.load(markdown: "**가\n끝**", sourceMode: true)
        editor.selectedRanges = [
            NSValue(range: NSRange(location: 0, length: 3)),
            NSValue(range: NSRange(location: 4, length: 3))
        ]
        let pb = NSPasteboard.withUniqueName()
        XCTAssertTrue(editor.writeSelection(to: pb, types: editor.writablePasteboardTypes))

        h.fixture.session.updateSelectedDocumentBody("ONE *속* TWO B")
        await h.layout()
        // "ONE 속 TWO B": ONE={0,3}, TWO={6,3}
        editor.selectedRanges = [
            NSValue(range: NSRange(location: 0, length: 3)),
            NSValue(range: NSRange(location: 6, length: 3))
        ]
        XCTAssertTrue(editor.readSelection(from: pb))
        await h.layout()

        XCTAssertEqual(editor.serialize(), "**가 *속* 끝** B")
        XCTAssertFalse(
            editor.serialize().contains("*****"),
            "Nested bold+italic must not emit colliding five-asterisk runs"
        )

        try await h.fixture.session.saveNow()
        let reloaded = try await h.fixture.store.load(id: h.fixture.project.id)
        let saved = try XCTUnwrap(reloaded.documents.first { $0.id == docID })
        XCTAssertEqual(saved.body, "**가 *속* 끝** B")

        editor.load(markdown: saved.body)
        XCTAssertEqual(editor.string, "가 속 끝 B", "Reloading nested bold+italic must not expose raw asterisks")
        let storage = try XCTUnwrap(editor.textStorage)
        XCTAssertEqual(storage.attribute(.purloryBold, at: 0, effectiveRange: nil) as? Bool, true)
        XCTAssertNil(storage.attribute(.purloryItalic, at: 0, effectiveRange: nil))
        XCTAssertEqual(storage.attribute(.purloryBold, at: 2, effectiveRange: nil) as? Bool, true)
        XCTAssertEqual(storage.attribute(.purloryItalic, at: 2, effectiveRange: nil) as? Bool, true)
        XCTAssertEqual(storage.attribute(.purloryBold, at: 4, effectiveRange: nil) as? Bool, true)
        XCTAssertNil(storage.attribute(.purloryItalic, at: 4, effectiveRange: nil))
        XCTAssertEqual(editor.serialize(), "**가 *속* 끝** B")

        // Also verify wrapping existing strikethrough with bold does not emit colliding `****`.
        h.fixture.session.updateSelectedDocumentBody("ONE ~~속~~ TWO B")
        await h.layout()
        editor.selectedRanges = [
            NSValue(range: NSRange(location: 0, length: 3)),
            NSValue(range: NSRange(location: 6, length: 3))
        ]
        XCTAssertTrue(editor.readSelection(from: pb))
        await h.layout()
        XCTAssertEqual(editor.serialize(), "**가 ~~속~~ 끝** B")
        editor.load(markdown: editor.serialize())
        XCTAssertEqual(editor.string, "가 속 끝 B")
        XCTAssertEqual(editor.serialize(), "**가 ~~속~~ 끝** B")
    }

    func testMultiSelectionPasteAndTypingInSameUndoGroupRedoPreservesFinalCaret() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true, mode: .fiction)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)

        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        let manager = try XCTUnwrap(editor.undoManager)
        let originalGroupsByEvent = manager.groupsByEvent
        manager.groupsByEvent = true
        defer { manager.groupsByEvent = originalGroupsByEvent }

        func drainUndoEvent(_ manager: UndoManager) {
            let deadline = Date().addingTimeInterval(1)
            while manager.groupingLevel > 0, Date() < deadline {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.001))
            }
            XCTAssertEqual(manager.groupingLevel, 0)
        }

        editor.load(markdown: "**굵게**\n둘 $longformula$ 끝", sourceMode: true)
        editor.selectedRanges = [
            NSValue(range: NSRange(location: 0, length: 6)),
            NSValue(range: NSRange(location: 7, length: 17))
        ]
        let pb = NSPasteboard.withUniqueName()
        XCTAssertTrue(editor.writeSelection(to: pb, types: editor.writablePasteboardTypes))

        editor.load(markdown: "ONE A TWO B", sourceMode: false)
        manager.removeAllActions()
        await h.layout()
        editor.selectedRanges = [
            NSValue(range: NSRange(location: 0, length: 3)),
            NSValue(range: NSRange(location: 6, length: 3))
        ]

        // Paste and immediate typing in the exact same Undo group (one event turn before drain).
        XCTAssertTrue(editor.readSelection(from: pb))
        editor.insertText("!", replacementRange: NSRange(location: NSNotFound, length: 0))
        drainUndoEvent(manager)
        await h.layout()

        XCTAssertEqual(editor.serialize(), "**굵게**! A 둘 $longformula$ 끝 B")
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 3, length: 0))

        manager.undo()
        drainUndoEvent(manager)
        await h.layout()
        XCTAssertEqual(editor.serialize(), "ONE A TWO B")

        manager.redo()
        drainUndoEvent(manager)
        await h.layout()
        XCTAssertEqual(editor.serialize(), "**굵게**! A 둘 $longformula$ 끝 B")
        XCTAssertEqual(
            editor.selectedRange(),
            NSRange(location: 3, length: 0),
            "Redoing a combined paste+typing undo group must preserve the post-typing caret {3, 0}, not overwrite it with {2, 0}"
        )

        editor.insertText("?", replacementRange: NSRange(location: NSNotFound, length: 0))
        await h.layout()
        XCTAssertEqual(editor.serialize(), "**굵게**!? A 둘 $longformula$ 끝 B")
    }

    func testApplyingInlineCodeToSelectedMathAtomExpandsImmediately() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true, mode: .fiction)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)

        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)

        // Entry point A: Inline Code command (`purloryFormatCode` / `toggleInlineStyle(.purloryCode)`).
        editor.load(markdown: "앞 $x$ 뒤", sourceMode: false)
        editor.undoManager?.removeAllActions()
        await h.layout()
        editor.setSelectedRange(NSRange(location: 2, length: 1))
        editor.purloryFormatCode(nil)
        await h.layout()

        let storageA = try XCTUnwrap(editor.textStorage)
        XCTAssertEqual(
            editor.string,
            "앞 $x$ 뒤",
            "Applying inline code to a math atom must expand it to 3 editable characters immediately"
        )
        XCTAssertFalse(editor.string.contains("\u{FFFC}"))
        XCTAssertEqual(storageA.attribute(.purloryCode, at: 2, effectiveRange: nil) as? Bool, true)
        XCTAssertEqual(storageA.attribute(.purloryCode, at: 3, effectiveRange: nil) as? Bool, true)
        XCTAssertEqual(storageA.attribute(.purloryCode, at: 4, effectiveRange: nil) as? Bool, true)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 2, length: 3))
        XCTAssertEqual(editor.serialize(), "앞 `$x$` 뒤")

        editor.undoManager?.undo()
        await h.layout()
        XCTAssertEqual(editor.string, "앞 \u{FFFC} 뒤")
        XCTAssertEqual((storageA.attribute(.attachment, at: 2, effectiveRange: nil) as? MathAtomAttachment)?.latex, "x")
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 2, length: 1))

        editor.undoManager?.redo()
        await h.layout()
        XCTAssertEqual(editor.string, "앞 $x$ 뒤")
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 2, length: 3))
        XCTAssertEqual(editor.serialize(), "앞 `$x$` 뒤")

        // Entry point B: Typing backtick (`) while `$x$` is selected.
        editor.load(markdown: "앞 $x$ 뒤", sourceMode: false)
        await h.layout()
        editor.setSelectedRange(NSRange(location: 2, length: 1))
        editor.insertText("`", replacementRange: NSRange(location: NSNotFound, length: 0))
        await h.layout()

        let storageB = try XCTUnwrap(editor.textStorage)
        XCTAssertEqual(
            editor.string,
            "앞 $x$ 뒤",
            "Typing backtick over a selected math atom must expand it to 3 editable characters immediately"
        )
        XCTAssertFalse(editor.string.contains("\u{FFFC}"))
        XCTAssertEqual(storageB.attribute(.purloryCode, at: 2, effectiveRange: nil) as? Bool, true)
        XCTAssertEqual(editor.serialize(), "앞 `$x$` 뒤")
    }

    func testUndoingSecondFormattedPastePreservesFirstCleanTypingBoundary() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true, mode: .fiction)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)

        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        let manager = try XCTUnwrap(editor.undoManager)
        let originalGroupsByEvent = manager.groupsByEvent
        manager.groupsByEvent = true
        defer { manager.groupsByEvent = originalGroupsByEvent }

        func drainUndoEvent(_ manager: UndoManager) {
            let deadline = Date().addingTimeInterval(1)
            while manager.groupingLevel > 0, Date() < deadline {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.001))
            }
            XCTAssertEqual(manager.groupingLevel, 0)
        }

        editor.load(markdown: "", sourceMode: false)
        manager.removeAllActions()
        await h.layout()

        let pb1 = NSPasteboard.withUniqueName()
        pb1.clearContents()
        pb1.setString("**가**", forType: .string)
        XCTAssertTrue(editor.readSelection(from: pb1))
        drainUndoEvent(manager)
        await h.layout()
        XCTAssertEqual(editor.serialize(), "**가**")

        let pb2 = NSPasteboard.withUniqueName()
        pb2.clearContents()
        pb2.setString("~~나~~", forType: .string)
        XCTAssertTrue(editor.readSelection(from: pb2))
        drainUndoEvent(manager)
        await h.layout()
        XCTAssertEqual(editor.serialize(), "**가**~~나~~")

        manager.undo()
        drainUndoEvent(manager)
        await h.layout()
        XCTAssertEqual(editor.serialize(), "**가**")
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 1, length: 0))

        editor.insertText("?", replacementRange: NSRange(location: NSNotFound, length: 0))
        drainUndoEvent(manager)
        await h.layout()
        XCTAssertEqual(
            editor.serialize(),
            "**가**?",
            "Undoing a second formatted paste must restore the first paste's clean typing boundary"
        )
    }

    // MARK: - 6de69c9a follow-up audit regression tests

    func testOuterItalicWithBoldAtBothEndsRoundTripsWithoutCorruptingMiddleProse() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true, mode: .fiction)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)

        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)

        // Build `"a"(bold+italic) + " x "(italic) + "b"(bold+italic)` via `**a** x **b**` + italic all.
        editor.load(markdown: "**a** x **b**", sourceMode: false)
        editor.setSelectedRange(NSRange(location: 0, length: (editor.string as NSString).length))
        editor.toggleInlineStyle(.purloryItalic)
        await h.layout()
        XCTAssertEqual(editor.serialize(), "***a** x **b***")

        // Reload and verify middle " x " remains italic-only (NOT polluted with bold).
        editor.load(markdown: "***a** x **b***", sourceMode: false)
        let storage = try XCTUnwrap(editor.textStorage)
        XCTAssertEqual(editor.string, "a x b")
        XCTAssertEqual(storage.attribute(.purloryBold, at: 0, effectiveRange: nil) as? Bool, true)
        XCTAssertEqual(storage.attribute(.purloryItalic, at: 0, effectiveRange: nil) as? Bool, true)
        XCTAssertNil(storage.attribute(.purloryBold, at: 2, effectiveRange: nil), "Middle prose 'x' must stay non-bold")
        XCTAssertEqual(storage.attribute(.purloryItalic, at: 2, effectiveRange: nil) as? Bool, true)
        XCTAssertEqual(storage.attribute(.purloryBold, at: 4, effectiveRange: nil) as? Bool, true)
        XCTAssertEqual(storage.attribute(.purloryItalic, at: 4, effectiveRange: nil) as? Bool, true)
        XCTAssertEqual(editor.serialize(), "***a** x **b***")

        // Adjacent bold runs inside outer italic (`***a** **b***`) and symmetric outer bold (`***a* x *b***`).
        for source in ["***a** **b***", "***a* x *b***"] {
            editor.load(markdown: source, sourceMode: false)
            XCTAssertEqual(editor.serialize(), source, "Nested emphasis \(source) must round-trip intact")
        }

        // Verify sync/async parity in MarkdownInlineScanner for `***a** x **b***`.
        let syncSpans = MarkdownInlineScanner.scan("***a** x **b***")
        let asyncSpans = await MarkdownInlineScanner.scan("***a** x **b***") { true }
        XCTAssertEqual(syncSpans.map(\.text), ["a", " x ", "b"])
        XCTAssertEqual(syncSpans.map(\.style.bold), [true, false, true])
        XCTAssertEqual(syncSpans.map(\.style.italic), [true, true, true])
        XCTAssertEqual(asyncSpans?.map(\.text), syncSpans.map(\.text))
        XCTAssertEqual(asyncSpans?.map(\.style), syncSpans.map(\.style))
    }

    func testUnconvertedRawInlineCodeProtectsInnerDelimitersDuringMultiAndSinglePaste() async throws {
        let h = try await FramedWorkspaceHarness(reduceMotion: true, mode: .fiction)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)

        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)

        // Multi-selection paste: chunk 0 is complete raw code `` `**가` ``, chunk 1 is unmatched closing `끝**`.
        for (codeChunk, tailChunk, expected) in [
            ("`**가`", "끝**", "`**가` A 끝** B"),
            ("`~~가`", "끝~~", "`~~가` A 끝~~ B")
        ] {
            editor.load(markdown: "\(codeChunk)\n\(tailChunk)", sourceMode: true)
            editor.selectedRanges = [
                NSValue(range: NSRange(location: 0, length: (codeChunk as NSString).length)),
                NSValue(range: NSRange(
                    location: (codeChunk as NSString).length + 1,
                    length: (tailChunk as NSString).length
                ))
            ]
            let pb = NSPasteboard.withUniqueName()
            XCTAssertTrue(editor.writeSelection(to: pb, types: editor.writablePasteboardTypes))
            XCTAssertNotNil(pb.propertyList(forType: .multipleTextSelection))

            editor.load(markdown: "ONE A TWO B", sourceMode: false)
            await h.layout()
            editor.selectedRanges = [
                NSValue(range: NSRange(location: 0, length: 3)),
                NSValue(range: NSRange(location: 6, length: 3))
            ]
            XCTAssertTrue(editor.readSelection(from: pb))
            await h.layout()
            XCTAssertEqual(
                editor.serialize(),
                expected,
                "Trailing unmatched delimiter must not pair with delimiter inside unconverted raw inline code"
            )
        }

        // Single paste: `` `**가` 끝** `` must not consume `**` inside raw backtick span.
        editor.load(markdown: "", sourceMode: false)
        await h.layout()
        let singlePb = NSPasteboard.withUniqueName()
        singlePb.clearContents()
        singlePb.setString("`**가` 끝**", forType: .string)
        XCTAssertTrue(editor.readSelection(from: singlePb))
        await h.layout()
        XCTAssertEqual(
            editor.string,
            "`**가` 끝**",
            "Single paste must not consume bold delimiters inside raw inline code"
        )
        XCTAssertNil(editor.textStorage?.attribute(.purloryBold, at: 3, effectiveRange: nil))
        XCTAssertEqual(editor.serialize(), "`**가` 끝**")
    }

    func testSourceCursorOffsetExactAcrossPartiallyOverlappingStyles() {
        let editor = BlockTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        editor.textStorage?.delegate = editor
        let source = "~~**가**나**다**~~**라**"
        editor.load(markdown: source, sourceMode: false)
        XCTAssertEqual(editor.serialize(), source)
        // Native string is "가나다라" (length 4).
        // Source offsets:
        // 0 -> 0 ("")
        // 1 -> 7 ("~~**가**")
        // 2 -> 8 ("~~**가**나")
        // 3 -> 15 ("~~**가**나**다**~~")
        // 4 -> 20 ("~~**가**나**다**~~**라**")
        XCTAssertEqual(editor.sourceCursorOffset(at: 0), 0)
        XCTAssertEqual(editor.sourceCursorOffset(at: 1), 7)
        XCTAssertEqual(editor.sourceCursorOffset(at: 2), 8)
        XCTAssertEqual(editor.sourceCursorOffset(at: 3), 15)
        XCTAssertEqual(editor.sourceCursorOffset(at: 4), 20)
    }
}
