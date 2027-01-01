import AppKit
@testable import PurloryWorkspaceUI
import SwiftUI
import XCTest

@MainActor final class StitchOrganicMotionTests: XCTestCase {
    func testSelectionGhostPaletteAndPublication() async throws {
        XCTAssertEqual(ExportPreview.Format.allCases.map(\.rawValue), ["EPUB 3 전자책", "통합 Markdown (.md)", "PDF · 인쇄"])
        XCTAssertEqual(CommandCatalog.ghost.map(\.1), ["전체 수락", "한 어절 수락", "제안 닫기"])
        let h = try await FramedWorkspaceHarness(width: 1280, reduceMotion: true)
        defer { h.close() }
        _ = try await h.editor()
        let host = NSHostingView(rootView: SelectionToolbarView(
            theme: .light,
            state: .init(),
            onAction: { _ in },
            onAnnotate: {}
        ))
        host.frame.size = host.fittingSize
        XCTAssertEqual(host.fittingSize.height, 36, accuracy: 0.1)
        let full = NSHostingView(rootView: SelectionToolbarView(
            theme: .light,
            state: .init(),
            onAction: { _ in },
            onAnnotate: {},
            onPolish: {}
        ))
        XCTAssertEqual(full.fittingSize.width, 388, accuracy: 1)
        h.host.addSubview(host)
        await h.layout()
        for id in ["h2", "quote", "annotation"] {
            XCTAssertTrue(
                h.elements(in: host).contains { $0.accessibilityIdentifier() == "purlory.selection." + id },
                id
            )
        }
        let panel = try XCTUnwrap(WorkspaceQuickCommandPanel.present(
            session: h.fixture.session,
            requests: h.requests,
            theme: .light,
            toggleTheme: {}
        ))
        defer { panel.close() }
        XCTAssertEqual(panel.window?.frame.height, 580)
        let content = try XCTUnwrap(panel.window?.contentView)
        content.layoutSubtreeIfNeeded()
        let table = try XCTUnwrap(h.elements(in: content).compactMap { $0 as? NSTableView }.first)
        XCTAssertEqual(try XCTUnwrap(table.enclosingScrollView).frame.width, 348.5, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(table.enclosingScrollView).frame.minX, 15, accuracy: 0.5)
    }

    func testWrappedGhostReservesRoomAndRestoresOriginalGeometryWithoutEditing() async throws {
        let h = try await FramedWorkspaceHarness(width: 1160, reduceMotion: true)
        defer { h.close() }
        h.fixture.session.updateSelectedDocumentBody("첫 문장입니다.\n다음 문단입니다.")
        let editor = try await h.editor()
        let interaction = try XCTUnwrap(editor.workspaceInteraction as? WorkspaceEditorInteraction)
        h.window.makeFirstResponder(editor)
        let next = (editor.string as NSString).range(of: "다음").location
        editor.setSelectedRange(.init(location: next - 1, length: 0))
        let original = editor.serialize()
        let position = try XCTUnwrap(interaction.paragraphRect(at: next)).minY
        editor.ghostText = String(repeating: "한글과 Emoji 🧑🏻‍💻 ", count: 15)
        let shifted = try XCTUnwrap(interaction.paragraphRect(at: next)).minY
        XCTAssertGreaterThan(shifted, position + 45)
        XCTAssertEqual(editor.serialize(), original)
        editor.ghostText = nil
        XCTAssertEqual(try XCTUnwrap(interaction.paragraphRect(at: next)).minY, position, accuracy: 1)
        XCTAssertEqual(editor.serialize(), original)
    }

    func testGhostClickUsesTabHandlerAndInvalidatesOnReplacement() async throws {
        final class Receiver: NSObject, NSTextViewDelegate {
            var calls = 0
            func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
                guard selector == #selector(NSTextView.insertTab(_:)) else { return false }
                calls += 1
                return true
            }
        }
        let h = try await FramedWorkspaceHarness(width: 1280, reduceMotion: true)
        defer { h.close() }
        let editor = try await h.editor()
        h.window.makeKeyAndOrderFront(nil)
        h.window.makeFirstResponder(editor)
        let previous = editor.delegate
        defer { editor.delegate = previous }
        let receiver = Receiver()
        editor.delegate = receiver
        editor.ghostText = "미리 보기"
        let caret = editor.selectedRange()
        let frame = NSRect(x: 10, y: 10, width: 80, height: 24)
        editor.ghostAcceptHint = (frame, caret)
        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: editor.convert(NSPoint(x: 25, y: 17), to: nil),
            modifierFlags: [],
            timestamp: 0,
            windowNumber: h.window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        ))
        editor.mouseDown(with: event)
        XCTAssertEqual(receiver.calls, 1)
        XCTAssertNil(editor.ghostAcceptHint)
        XCTAssertEqual(editor.selectedRange(), caret)
        editor.ghostAcceptHint = (frame, caret)
        editor.ghostText = "다음 제안"
        XCTAssertNil(editor.ghostAcceptHint)
        editor.ghostText = nil
    }

    func testFocusCommandRestoresSidebarTypewriterAndSelection() async throws {
        let h = try await FramedWorkspaceHarness(width: 1280, reduceMotion: true)
        defer { h.close() }
        let editor = try await h.editor()
        let model = try XCTUnwrap(h.requests.spatialWorkspace)
        h.window.makeKeyAndOrderFront(nil)
        h.window.makeFirstResponder(editor)
        if ProcessInfo.processInfo.environment["PURLORY_STITCH_CAPTURE"] != nil {
            h.fixture.session
                .updateSelectedDocumentBody(
                    "우체통 안쪽에는 붉은 소인이 찍힌 봉투 하나가 비스듬히 기대어 있었다.\n눈이 그친 뒤 골목의 공기는 유난히 맑았다.\n서점 유리창에는 아직 밤사이 얼어붙은 성에가 반쯤 남아 있었다. 문손잡이를 당기자 낡은 경첩이 낮게 울렸고, \n카운터 뒤편의 괘종시계가 아홉 시 정각을 알리며 천천히 추를 흔들었다."
                )
            await h.layout()
            let offset = (editor.string as NSString).range(of: "울렸고, ").upperBound
            if offset <= editor.string.utf16.count { editor.setSelectedRange(.init(location: offset, length: 0)) }
        }
        let range = editor.selectedRange()
        let navigator = model.layout.contains(.navigator)
        let typewriter = model.typewriter
        model.toggleWritingFocus()
        await h.layout()
        XCTAssertTrue(model.focusDimming && model.typewriter)
        XCTAssertFalse(model.layout.contains(.navigator) || model.showsMiniRail)
        XCTAssertNotNil(h.element("purlory.focus.theme"))
        if let directory = ProcessInfo.processInfo.environment["PURLORY_STITCH_CAPTURE"] {
            editor.ghostText = "안쪽 선반 위에는 삼 년 전 북쪽 종착역 소인이 찍힌 엽서 한 장이 놓여 있었다."
            try await Task.sleep(for: .milliseconds(500))
            let view = try XCTUnwrap(h.window.contentView?.superview)
            let bmp = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bmp)
            try XCTUnwrap(bmp.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: directory + "/focus.png"))
            editor.ghostText = nil
        }
        model.toggleWritingFocus()
        await h.layout()
        XCTAssertEqual(model.typewriter, typewriter)
        XCTAssertEqual(model.layout.contains(.navigator), navigator)
        XCTAssertEqual(editor.selectedRange(), range)
        XCTAssertTrue(h.window.firstResponder === editor)
    }

    func testOnboardingStartsWithFictionAndRepeatedSelectionKeepsNextAvailable() async throws {
        let h = try await FramedWorkspaceHarness(width: 1280, reduceMotion: true)
        defer { h.close() }
        let flow = FirstRunFlow(session: h.fixture.session, store: h.fixture.store, editorRequests: h.requests)
        let nav = FirstRunView.Navigation()
        let host = NSHostingView(rootView: FirstRunView(
            flow: flow,
            favoritesDefaults: h.fixture.defaults,
            navigation: nav
        )
        .defaultAppStorage(h.fixture.defaults))
        let window = FramedWorkspaceWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 1024),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        host.sizingOptions = []
        window.contentView = host
        window.setContentSize(NSSize(width: 1280, height: 1024))
        window.appearance = NSAppearance(named: .aqua)
        window.makeKeyAndOrderFront(nil)
        func settle(_ name: String) async throws {
            await h.layout()
            XCTAssertEqual(try XCTUnwrap(window.contentView).bounds.width, 1280, accuracy: 1)
            window.displayIfNeeded()
            if let directory = ProcessInfo.processInfo.environment["PURLORY_STITCH_CAPTURE"] {
                try await Task.sleep(for: .milliseconds(680))
                let view = try XCTUnwrap(window.contentView?.superview)
                let bmp = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bmp)
                try XCTUnwrap(bmp.representation(using: .png, properties: [:]))
                    .write(to: URL(fileURLWithPath: directory + "/" + name + ".png"))
            }
        }
        try await settle("home")
        nav.show(.newManuscript)
        try await settle("choice")
        XCTAssertEqual(nav.selectedMode, .fiction)
        nav.select(.fiction)
        XCTAssertEqual(nav.selectedMode, .fiction)
        nav.hoverMode = .general
        nav.select(.general)
        try await settle("general")
        XCTAssertEqual(nav.selectedMode, .general)
        nav.show(.openVault)
        XCTAssertNil(nav.hoverMode)
        try await settle("vault")
        nav.show(.newManuscript)
        XCTAssertEqual(nav.selectedMode, .fiction)
        guard ProcessInfo.processInfo.environment["PURLORY_STITCH_CAPTURE"] != nil else { return }
        window.appearance = NSAppearance(named: .darkAqua)
        nav.show(.home)
        try await settle("home-dark")
        nav.show(.newManuscript)
        try await settle("choice-dark")
        nav.show(.openVault)
        try await settle("vault-dark")
        window.appearance = NSAppearance(named: .aqua)
        let coordinator = ImportProjectCoordinator(store: h.fixture.store, session: h.fixture.session)
        let sheet = NSHostingView(rootView: ImportPreviewSheet(
            coordinator: coordinator,
            requests: h.requests,
            runtime: nil,
            close: {}
        ))
        sheet.sizingOptions = []
        window.contentView = sheet
        window.setContentSize(NSSize(width: 1280, height: 1024))
        try await settle("import")
        window.appearance = NSAppearance(named: .darkAqua)
        try await settle("import-dark")
        h.fixture.session
            .updateSelectedDocumentBody("우체통 안쪽에는 붉은 소인이 찍힌 봉투 하나가 비스듬히 기대어 있었다.\n\n눈이 그친 뒤 골목의 공기는 유난히 맑았다.")
        let id = try XCTUnwrap(h.initialDocumentID)
        let current = try ManuscriptExportSnapshot(
            session: h.fixture.session,
            documentID: id,
            whole: false,
            author: "작가"
        )
        let all = try ManuscriptExportSnapshot(session: h.fixture.session, documentID: id, whole: true, author: "작가")
        let export = NSHostingView(rootView: ExportPreview(
            session: h.fixture.session,
            selected: current,
            manuscript: all,
            close: {},
            format: .epub
        ).frame(width: 800, height: 520).frame(maxWidth: .infinity, maxHeight: .infinity))
        export.sizingOptions = []
        window.contentView = export
        window.setContentSize(NSSize(width: 1280, height: 1024))
        try await settle("export-dark")
        window.appearance = NSAppearance(named: .aqua)
        try await settle("export")
    }

    func testImportChipsCannotRelabelAReviewedFileOrEnableEPUB() {
        XCTAssertFalse(ImportFormat.epub.available)
        XCTAssertFalse(ImportFormat.epub.accepts(.manuscript))
        XCTAssertFalse(ImportFormat.vault.accepts(.legacy))
        XCTAssertTrue(ImportFormat.legacy.accepts(.legacy))
        XCTAssertTrue(ImportFormat.text.accepts(.manuscript))
        XCTAssertTrue(ImportFormat.vault.accepts(.vault))
        XCTAssertTrue(ImportFormat.library.accepts(.project))
    }

    func testMaskMatchesStitchScriptAtNineHeightsAndAcrossAllCells() {
        let bytes = WorkspaceThemeTransition.coverage
        let counts = (0 ..< 256).map { y in bytes[(720 * y) ..< (720 * (y + 1))].filter { $0 == 0 }.count }
        XCTAssertEqual(
            [0, 32, 64, 96, 128, 160, 192, 224, 255].map { counts[$0] },
            [401, 395, 332, 358, 375, 382, 389, 356, 314]
        )
        XCTAssertEqual(counts.reduce(0,+), 89959)
        XCTAssertEqual(InkRibbon.frameTime(elapsed: 12, reduced: true), 3.4)
        XCTAssertEqual(InkRibbon.frameTime(elapsed: 12, reduced: false), 12)
        let field = InkRibbon.indices(width: 1280, height: 1024, time: 3.4)
        XCTAssertEqual(field.count, 285 * 228)
        XCTAssertEqual(Set(field.suffix(285 * 90)), [0])
        XCTAssertGreaterThan(Set(field).count, 3)
        XCTAssertNotEqual(field, InkRibbon.indices(width: 1280, height: 1024, time: 5))
    }

    private func sweeps(above root: NSView) -> [NSView] {
        root.superview?.subviews.filter { $0.identifier?.rawValue == "purlory.theme.sweep" } ?? []
    }

    func testThemeUsesOneRightToLeftMaskAndNeverCapturesInput() throws {
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 400, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.orderFront(nil)
        let root = try XCTUnwrap(window.contentView)
        var changes = 0
        for _ in 0 ..< 2 {
            WorkspaceThemeTransition.perform(in: window) { changes += 1 }
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let overlays = sweeps(above: root)
                XCTAssertEqual(overlays.count, 1)
                let overlay = try XCTUnwrap(overlays.first)
                XCTAssertNil(overlay.hitTest(.zero))
                let mask = try XCTUnwrap(overlay.layer?.sublayers?.first?.mask)
                XCTAssertEqual(mask.bounds.width, 1440, accuracy: 0.01)
                XCTAssertEqual(mask.animation(forKey: "sweep")?.duration, 1.5)
            }
        }
        WorkspaceThemeTransition.perform(in: window, reduceMotion: true) { changes += 1 }
        XCTAssertEqual(changes, 3)
        XCTAssertTrue(root.subviews.isEmpty)
        XCTAssertTrue(sweeps(above: root).isEmpty)
        let settings = NSWindow(contentRect: .init(x: 0, y: 0, width: 920, height: 620),
                                styleMask: [.titled], backing: .buffered, defer: false)
        settings.isReleasedWhenClosed = false
        defer { settings.close() }
        WorkspaceThemeTransition.perform(in: settings, workspace: window) { changes += 1 }
        XCTAssertEqual(changes, 4)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            for surface in [root, try XCTUnwrap(settings.contentView)] {
                let overlay = try XCTUnwrap(sweeps(above: surface).first)
                let mask = try XCTUnwrap(overlay.layer?.sublayers?.first?.mask)
                XCTAssertEqual(mask.bounds.width, surface.bounds.width * 3.6, accuracy: 0.01)
                XCTAssertEqual(mask.animation(forKey: "sweep")?.duration, 1.5)
            }
        }
    }
}

extension StitchOrganicMotionTests {
    func testFocusThemeUsesTheWorkspaceSweepAndKeepsTheSelection() async throws {
        let h = try await FramedWorkspaceHarness(width: 1280)
        defer { h.close() }
        h.fixture.session.updateSelectedDocumentBody("첫 문장입니다.")
        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        let selection = NSRange(location: 1, length: 2)
        editor.setSelectedRange(selection)
        let spatial = try XCTUnwrap(h.requests.spatialWorkspace)
        spatial.toggleWritingFocus()
        await h.layout()
        let button = try XCTUnwrap(h.element("purlory.focus.theme") as? WorkspaceSidebarUtilityButton.UtilityIconButton)
        XCTAssertTrue(button.rotatesOnDark)
        button.performClick(nil)
        XCTAssertEqual(editor.selectedRange(), selection)
        let overlay = sweeps(above: h.host).first
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            XCTAssertNil(overlay)
        } else {
            let mask = try XCTUnwrap(overlay?.layer?.sublayers?.first?.mask)
            let move = try XCTUnwrap(mask.animation(forKey: "sweep") as? CABasicAnimation)
            XCTAssertEqual(move.duration, 1.5)
            XCTAssertEqual(move.fromValue as? Double, 0)
            XCTAssertEqual(try XCTUnwrap(move.toValue as? Double), -2.6 * h.host.bounds.width, accuracy: 0.001)
            XCTAssertNil(overlay?.hitTest(.zero))
        }
    }
}

extension StitchOrganicMotionTests {
    func testThemeIconRemainsVisibleWhenHighlightChanges() throws {
        let button = WorkspaceSidebarUtilityButton.UtilityIconButton(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        button.rotatesOnDark = true
        button.image = NSImage(systemSymbolName: "circle.lefthalf.filled", accessibilityDescription: nil)
        button.refresh()
        let icon = try XCTUnwrap(button.subviews.compactMap { $0 as? NSImageView }.first)
        XCTAssertNotNil(icon.image)
        button.highlight(true)
        button.highlight(false)
        XCTAssertNotNil(icon.image)
    }
}

extension StitchOrganicMotionTests {
    func testSweepStaysAboveRebuiltContentDuringAppearanceChange() throws {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 420, height: 325),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: Color.white)
        window.orderFront(nil)
        let rebuilt = NSHostingView(rootView: Color.black)
        WorkspaceThemeTransition.perform(in: window) {
            window.contentView = rebuilt
        }
        window.displayIfNeeded()
        CATransaction.flush()
        let overlay = try XCTUnwrap(sweeps(above: rebuilt).first)
        XCTAssertTrue(overlay.window === window)
        XCTAssertEqual(overlay.frame, rebuilt.frame)
        let layer = try XCTUnwrap(overlay.layer)
        XCTAssertNotNil(layer.superlayer)
        XCTAssertGreaterThan(layer.zPosition, try XCTUnwrap(rebuilt.layer).zPosition)
        XCTAssertNotNil(layer.sublayers?.first?.contents)
    }
}
