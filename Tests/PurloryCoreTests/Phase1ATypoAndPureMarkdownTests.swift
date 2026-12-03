import AppKit
import XCTest
@testable import PurloryCore
@testable import PurloryDocumentEngine
@testable import PurloryFoundation
@testable import PurloryIntelligence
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
}
