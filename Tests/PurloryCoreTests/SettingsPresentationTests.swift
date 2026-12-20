import AppKit
@testable import PurloryCore
@testable import PurloryIntelligence
@testable import PurloryWorkspaceUI
import SwiftUI
import XCTest

@MainActor
final class SettingsPresentationTests: XCTestCase {
    func testInitialPaneLetsWritersEditAuthorWithoutChangingSavedPreferences() async throws {
        let h = SettingsPresentationHarness()
        defer { h.close() }
        await h.layout()
        let author = try XCTUnwrap(h.field(value: "Saved pen name"),
                                   "Shared writing and export settings must be reachable in the initial pane")
        XCTAssertEqual(author.stringValue, "Saved pen name")
        XCTAssertTrue(h.window.makeFirstResponder(author))
        let editor = try XCTUnwrap(author.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText("Updated pen name", replacementRange: editor.selectedRange())
        h.window.makeFirstResponder(nil)
        await h.layout()
        XCTAssertEqual(h.settings.authorName, "Updated pen name")
        XCTAssertEqual(h.defaults.string(forKey: "purlory.authorName"), "Updated pen name")
        XCTAssertEqual(h.settings.editorFontSize, 25)
        XCTAssertEqual(h.settings.lineHeightMultiple, 1.28, accuracy: 0.0001)
        XCTAssertEqual(h.settings.novelContextCharacters, 4800)
        XCTAssertEqual(h.defaults.string(forKey: "purlory.appearance"), "dark")
        XCTAssertFalse(h.settings.autocompleteEnabled)
    }

    func testAdvancedContextEditSurvivesPaneSwitches() async throws {
        let h = SettingsPresentationHarness()
        defer { h.close() }
        await h.layout()
        let modelID = h.settings.modelID
        h.navigation.selection = .predictionAndAdvanced
        h.navigation.advancedExpanded = true
        await h.layout()
        let steppers = h.steppers(in: h.host)
        XCTAssertEqual(steppers.count, 3, "Token limit, novel context and delay")
        let context = try XCTUnwrap(steppers.dropFirst().first?.cell as? any NSAccessibilityProtocol)
        _ = context.accessibilityPerformIncrement()
        await h.layout()
        XCTAssertEqual(h.settings.novelContextCharacters, 5200)
        XCTAssertEqual(h.defaults.integer(forKey: "completion.novelContextCharacters"), 5200)

        for section in SettingsView.SettingsSection.allCases + [.predictionAndAdvanced] {
            h.navigation.selection = section
            await h.layout()
            XCTAssertEqual(h.settings.novelContextCharacters, 5200)
            XCTAssertEqual(h.settings.authorName, "Saved pen name")
            XCTAssertEqual(h.settings.editorFontSize, 25)
            XCTAssertEqual(h.settings.lineHeightMultiple, 1.28, accuracy: 0.0001)
            XCTAssertEqual(h.defaults.string(forKey: "purlory.appearance"), "dark")
            XCTAssertFalse(h.settings.autocompleteEnabled)
            XCTAssertEqual(h.settings.modelID, modelID)
            if section == .writingAndAppearance {
                XCTAssertNotNil(h.field(value: "Saved pen name"))
            }
        }
    }
}

/// A native Settings fixture with a synthetic defaults suite; never launches Purlory.
@MainActor
private final class SettingsPresentationHarness {
    let suite = "purlory-settings-presentation-" + UUID().uuidString
    let defaults: UserDefaults
    let settings: CompletionSettings
    let window: NSWindow
    let host: NSView
    let navigation = SettingsView.Navigation()

    init() {
        _ = NSApplication.shared
        defaults = UserDefaults(suiteName: suite)!
        defaults.set("Saved pen name", forKey: "purlory.authorName")
        defaults.set(25.0, forKey: "editor.fontSize")
        defaults.set(7.0, forKey: "editor.lineSpacing")
        defaults.set(4800, forKey: "completion.novelContextCharacters")
        defaults.set("dark", forKey: "purlory.appearance")
        settings = CompletionSettings(defaults: defaults)
        settings.setCompletionEnabled(false)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 520),
                          styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Synthetic Settings"
        let content = SettingsView(settings: settings, navigation: navigation).defaultAppStorage(defaults)
        let controller = NSHostingController(rootView: content)
        host = controller.view
        window.contentViewController = controller
        window.makeKeyAndOrderFront(nil)
    }

    func layout() async {
        for _ in 0 ..< 25 {
            host.layoutSubtreeIfNeeded()
            await Task.yield()
        }
    }

    func field(value: String) -> NSTextField? {
        func find(_ view: NSView) -> NSTextField? {
            guard !view.isHiddenOrHasHiddenAncestor else { return nil }
            if let field = view as? NSTextField, field.isEditable, field.stringValue == value {
                return field
            }
            return view.subviews.compactMap(find).first
        }
        return find(host)
    }

    func steppers(in view: NSView) -> [NSStepper] {
        if let stepper = view as? NSStepper { return [stepper] }
        return view.subviews.flatMap { steppers(in: $0) }
    }

    func close() {
        window.contentViewController = nil
        window.close()
        defaults.removePersistentDomain(forName: suite)
    }
}
