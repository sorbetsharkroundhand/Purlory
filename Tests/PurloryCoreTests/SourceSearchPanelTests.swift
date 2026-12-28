import AppKit
import Combine
@testable import PurloryCore
@testable import PurloryIntelligence
@testable import PurloryWorkspaceUI
import XCTest

@MainActor
final class SourceSearchPanelTests: XCTestCase {
    func testCoauthorSharesSourceWindowAndClosesWhenChangingOccurrence() async throws {
        let h = try await FramedWorkspaceHarness(width: 1280, reduceMotion: true)
        defer { h.close() }
        let session = h.fixture.session
        let editor = try await h.editor()
        let before = editor.string
        let spatial = try XCTUnwrap(h.requests.spatialWorkspace)
        let key = try XCTUnwrap(session.runtimeIdentity?.key)
        let draft = WorkspaceAssistance(session: session, requests: h.requests,
                                        margin: LivingMarginModel()) { _, _ in
            XCTFail("Opening a draft must not start generation")
            return AskAnswerGeneration { _ in }
        }
        let panel = try XCTUnwrap(SourceSearchPanel.present(session: session, requests: h.requests))
        defer { panel.close()
            WorkspaceAssistancePanel.active?.close()
        }
        panel.searchField.stringValue = "ending-only"
        panel.scopePicker.selectItem(at: 2)
        WorkspaceAssistancePanel.present(.coauthor, model: draft, requests: h.requests, theme: .light)
        await h.layout()
        XCTAssertEqual(panel.window?.title, "원문 질문 · 공동 집필")
        XCTAssertNil(WorkspaceAssistancePanel.active)
        XCTAssertFalse(panel.searchField.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(draft.coauthorPrompt, "")
        XCTAssertEqual(editor.string, before)
        spatial.openBeside(key.documentID)
        await h.layout()
        XCTAssertFalse(panel.window?.isVisible == true)
    }

    func testDraftCanRegenerateAfterReopeningAndReleasesModelForInlineActions() async throws {
        let h = try await FramedWorkspaceHarness(width: 1280, reduceMotion: true)
        defer { h.close() }
        let session = h.fixture.session
        let editor = try await h.editor()
        let model = WorkspaceAssistance(session: session, requests: h.requests,
                                        margin: LivingMarginModel()) { _, _ in
            AskAnswerGeneration { emit in try emit("제안") }
        }
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        try model.openCoauthor(editor: editor)
        model.coauthorPrompt = "이어 쓰기"
        await model.generate(prompt: model.coauthorPrompt)
        editor.setSelectedRange(NSRange(location: 3, length: 0))
        let panel = try XCTUnwrap(SourceSearchPanel.present(session: session, requests: h.requests))
        defer { panel.close() }
        panel.showDraft(model, theme: .light, focus: true)
        XCTAssertFalse(model.canInsertResult)
        XCTAssertTrue(panel.prepareDraftGeneration())
        await model.generate(prompt: model.coauthorPrompt)
        XCTAssertTrue(model.canInsertResult)
        XCTAssertEqual(model.coauthorPrompt, "이어 쓰기")
        try model.capture(.margin, editor: editor)
        XCTAssertFalse(panel.window?.isVisible == true)
    }

    func testNativePanelUsesAccessibleControlsAndCancelRestoresWritingWithoutMutation() async throws {
        let h = try await SourceNavigationHarness(short: true)
        defer { h.close() }
        let view = try await h.editor(), before = h.fixture.session.activeProject
        view.setSelectedRange(NSRange(location: 3, length: 4))
        let selection = view.selectedRange(), focus = h.requests.editorFocusRequest
        let panel = try XCTUnwrap(SourceSearchPanel.present(session: h.fixture.session, requests: h.requests))
        defer { panel.close() }
        XCTAssertTrue(panel.searchField.delegate === panel)
        XCTAssertEqual(panel.searchField.accessibilityIdentifier(), "purlory.source-search.query")
        XCTAssertEqual(panel.scopePicker.numberOfItems, 3)
        XCTAssertEqual(panel.scopePicker.indexOfSelectedItem, 0, "Project inspection requires explicit scope")
        XCTAssertEqual(panel.resultTable.accessibilityIdentifier(), "purlory.source-search.results")
        XCTAssertEqual(panel.searchField.maximumRecents, 0)
        XCTAssertLessThanOrEqual(try XCTUnwrap(panel.window).frame.width, h.window.frame.width)
        XCTAssertTrue(panel.control(
            panel.searchField,
            textView: NSTextView(),
            doCommandBy: #selector(NSResponder.cancelOperation(_:))
        ))
        await h.layout()
        XCTAssertEqual(h.requests.editorFocusRequest, focus + 1)
        XCTAssertEqual(h.fixture.session.activeProject, before)
        XCTAssertEqual(view.selectedRange(), selection)
        XCTAssertTrue(h.window.firstResponder === view)
    }

    func testKeyboardSelectsOriginalResultAndReturnUsesNativeWritingPosition() async throws {
        let h = try await SourceNavigationHarness(short: true)
        defer { h.close() }
        let view = try await h.editor()
        view.setSelectedRange(NSRange(location: 0, length: 0))
        let panel = try XCTUnwrap(SourceSearchPanel.present(session: h.fixture.session, requests: h.requests))
        defer { panel.close() }
        panel.scopePicker.selectItem(at: 2)
        let ready = expectation(description: "Original results")
        let sub = panel.model.$hits.filter { $0.count == 2 }.prefix(1).sink { _ in ready.fulfill() }
        panel.searchField.stringValue = "needle"
        panel.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: panel.searchField))
        await fulfillment(of: [ready], timeout: 10)
        XCTAssertEqual(panel.resultTable.numberOfRows, 2)
        XCTAssertEqual(panel.resultTable.selectedRow, 0)
        XCTAssertTrue(panel.control(
            panel.searchField,
            textView: NSTextView(),
            doCommandBy: #selector(NSResponder.moveDown(_:))
        ))
        XCTAssertEqual(panel.resultTable.selectedRow, 1)
        XCTAssertTrue(panel.control(
            panel.searchField,
            textView: NSTextView(),
            doCommandBy: #selector(NSResponder.insertNewline(_:))
        ))
        await h.layout()
        XCTAssertEqual(
            view.selectedRange().location,
            (view.string as NSString).range(of: "needle", options: .backwards).location
        )
        XCTAssertFalse(panel.window?.isVisible == true)
        XCTAssertTrue(h.requests.returnToWriting(in: h.fixture.session))
        await h.layout()
        XCTAssertEqual(view.selectedRange(), NSRange(location: 0, length: 0))
        withExtendedLifetime(sub) {}
    }

    func testCompositionKeepsNavigationKeysAndDocumentSwitchClosesPanel() async throws {
        let h = try await SourceNavigationHarness(short: true)
        defer { h.close() }
        let panel = try XCTUnwrap(SourceSearchPanel.present(session: h.fixture.session, requests: h.requests))
        defer { panel.close() }
        let composer = NSTextView()
        composer.allowsUndo = false
        composer.setMarkedText(
            "한",
            selectedRange: NSRange(location: 1, length: 0),
            replacementRange: NSRange(location: 0, length: 0)
        )
        for command in [
            #selector(NSResponder.moveDown(_:)),
            #selector(NSResponder.moveUp(_:)),
            #selector(NSResponder.insertNewline(_:)),
            #selector(NSResponder.cancelOperation(_:))
        ] {
            XCTAssertFalse(panel.control(panel.searchField, textView: composer, doCommandBy: command))
        }
        XCTAssertTrue(composer.hasMarkedText())
        XCTAssertFalse(panel.model.isInvalidated)
        _ = h.fixture.session.createDocument(title: "Other")
        await h.layout()
        XCTAssertTrue(panel.model.isInvalidated)
        XCTAssertFalse(panel.window?.isVisible == true)
        XCTAssertTrue(panel.model.hits.isEmpty)
    }

    func testMarkedManuscriptCannotBeInterruptedByOpeningSearch() async throws {
        let h = try await SourceNavigationHarness(short: true)
        defer { h.close() }
        let view = try await h.editor(), manager = try XCTUnwrap(view.undoManager)
        manager.beginUndoGrouping()
        view.setMarkedText(
            "한",
            selectedRange: NSRange(location: 1, length: 0),
            replacementRange: NSRange(location: 0, length: 0)
        )
        XCTAssertNil(SourceSearchPanel.present(session: h.fixture.session, requests: h.requests))
        XCTAssertTrue(view.hasMarkedText())
        view.unmarkText()
        view.didChangeText()
        manager.endUndoGrouping()
    }
}
