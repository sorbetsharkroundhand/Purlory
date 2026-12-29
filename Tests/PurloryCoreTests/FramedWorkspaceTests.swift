import AppKit
@testable import PurloryCore
@testable import PurloryIntelligence
@_spi(Benchmark) @testable import PurloryInference
@testable import PurloryWorkspaceUI
import SwiftUI
import XCTest

@MainActor
final class FramedWorkspaceTests: XCTestCase {
    func testWritingSurfaceSharesFrameAndKeepsTitleAtTopOfShortManuscript() async throws {
        let palette = PaletteSettings.shared
        let saved = (palette.preset, palette.enabled)
        palette.selectPreset(.purlory)
        defer {
            palette.preset = saved.0
            palette.enabled = saved.1
        }
        let h = try await FramedWorkspaceHarness(
            width: 1174,
            presentationDefaults: [PurloryUserDefaultsKeys.navigatorSortMode: NavigatorSortMode.manual.rawValue],
            reduceMotion: true, projectTitle: "겨울의 기록", mode: .fiction
        )
        defer { h.close() }
        h.window.styleMask.insert(.fullSizeContentView)
        h.window.titleVisibility = .hidden
        h.window.setFrame(NSRect(x: 90, y: 40, width: 1174, height: 984), display: true)
        let session = h.fixture.session
        let projectID = try XCTUnwrap(session.activeProject?.id)
        let manuscript = ProjectFolder(name: "원고")
        let first = ProjectFolder(name: "1부. 겨울의 시작", parentID: manuscript.id)
        let second = ProjectFolder(name: "2부. 눈이 그친 뒤", parentID: manuscript.id)
        let notes = ProjectFolder(name: "설정 · 자료")
        for folder in [ProjectFolder(name: "플롯"), notes, manuscript, second, first] {
            try session.applyNavigation(.createFolder(folder), projectID: projectID)
        }
        let initial = try XCTUnwrap(session.selectedDocumentID)
        session.renameSelectedDocument(to: "01. 첫눈")
        try session.applyNavigation(.drop(.document(initial), .inside(.folder(first.id))), projectID: projectID)
        session.createDocument(title: "등장인물 메모", kind: .note, in: notes.id)
        session.createDocument(title: "공간 아카이브", kind: .note, in: notes.id)
        session.createDocument(title: "02. 낡은 서점", in: first.id)
        session.createDocument(title: "03. 접힌 기차표", in: first.id)
        session.createDocument(title: "04. 새벽 첫차", in: second.id)
        let id = try XCTUnwrap(session.createDocument(title: "05. 돌아오지 않는 편지", in: second.id))
        await h.layout()
        let spatial = try XCTUnwrap(h.requests.spatialWorkspace)
        spatial.open(id)
        if spatial.layout.contains(.document(initial)) { XCTAssertTrue(spatial.close(.document(initial))) }
        h.fixture.session.updateSelectedDocumentBody("""
        우체통 안쪽에는 붉은 소인이 찍힌 봉투 하나가 비스듬히 기대어 있었다. 수신인란에는 익숙한 필체가 남아 있었다.

        눈이 그친 뒤 골목의 공기는 유난히 맑았다. 나는 봉투를 코트 안주머니에 넣은 채 역 앞 헌책방 쪽으로 천천히 발걸음을 옮겼다.

        서점 유리창에는 아직 밤사이 얼어붙은 성에가 반쯤 남아 있었다. 문손잡이를 당기자 낡은 경첩이 낮게 울렸다.
        """)
        h.window.orderFrontRegardless()
        let editor = try await h.editor()
        let sidebar = try XCTUnwrap(h.element("purlory.navigator.surface") as? NSView)
        let background = try XCTUnwrap(sidebar.layer?.backgroundColor)
        XCTAssertEqual(background.alpha, 0)
        let title = try XCTUnwrap(editor.headingField)
        let scroll = try XCTUnwrap(editor.enclosingScrollView)
        XCTAssertEqual(title.frame.minY - scroll.contentView.bounds.minY, 29, accuracy: 1)
        XCTAssertEqual(title.font?.pointSize, 29)
        XCTAssertEqual(editor.textContainerInset.height, 95, accuracy: 1)
        XCTAssertEqual(title.frame.width, 624, accuracy: 2)
        let manager = try XCTUnwrap(editor.layoutManager)
        let container = try XCTUnwrap(editor.textContainer)
        manager.ensureLayout(for: container)
        let text = editor.string as NSString
        let firstGlyph = manager.glyphIndexForCharacter(at: 0)
        let nextStart = text.range(of: "눈이 그친 뒤").location
        guard nextStart != NSNotFound else { return XCTFail("Missing second paragraph") }
        let nextGlyph = manager.glyphIndexForCharacter(at: nextStart)
        let firstLine = manager.lineFragmentRect(forGlyphAt: firstGlyph, effectiveRange: nil)
        let nextParagraph = manager.lineFragmentRect(forGlyphAt: nextGlyph, effectiveRange: nil)
        XCTAssertEqual(nextParagraph.minY - firstLine.minY, 84, accuracy: 1)
        let view = h.host
        // Check the rendered glyphs inside the editor subtree (converted from host space)
        // so non-ink background pixels stay transparent without triggering NSHostingView cacheDisplay cycles.
        let area = NSRect(x: 410, y: 75, width: 300, height: 110)
        editor.layoutSubtreeIfNeeded()
        let editorArea = view.convert(area, to: editor)
        let sample = try XCTUnwrap(editor.bitmapImageRepForCachingDisplay(in: editorArea))
        editor.cacheDisplay(in: editorArea, to: sample)
        let scale = CGFloat(sample.pixelsHigh) / editorArea.height
        let inkRows = (0 ..< sample.pixelsHigh).filter { row in
            stride(from: 0, to: sample.pixelsWide, by: 4).contains {
                guard let srgb = sample.colorAt(x: $0, y: row)?.usingColorSpace(.sRGB) else { return false }
                return srgb.alphaComponent > 0.25 && srgb.redComponent < 0.45
            }
        }
        let editorTop = CGFloat(try XCTUnwrap(inkRows.first)) / scale + editorArea.minY
        let top = editor.convert(NSPoint(x: editorArea.minX, y: editorTop), to: view).y
        XCTAssertEqual(top, 93, accuracy: 3)
        if let directory = ProcessInfo.processInfo.environment["PURLORY_WRITING_CAPTURE_DIR"] {
            try await Task.sleep(for: .milliseconds(500))
            let view = try XCTUnwrap(h.window.contentView)
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: directory).appendingPathComponent("workspace.png"))

            // Also capture Stitch 03 exact split-pane + multi-tab state (light & collapsed mini-rail) for 1:1 visual
            // audit.
            let docs = session.activeProject?.documents ?? []
            if let fourth = docs.first(where: { $0.title == "04. 새벽 첫차" })?.id,
               let charDoc = docs.first(where: { $0.title == "등장인물 메모" })?.id,
               let placeDoc = docs.first(where: { $0.title == "공간 아카이브" })?.id {
                session.selectDocument(charDoc)
                session.updateSelectedDocumentBody("""
                윤서진 (화자 · 31세)
                오래된 교정지 뭉치를 정리하며 삼 년 전 겨울의 행적을 되짚는다. 왼손으로 펜을 쥐는 버릇이 있으며, 역 앞 서점의 2층 창가를 자주 올려다본다.

                강도현 (편지의 발신인)
                마지막으로 남긴 엽서에는 날짜만 적혀 있고 소인은 북쪽 종착역의 것이다. 서진에게만 통하는 약호로 여백에 짧은 숫자를 남긴다.
                """)
                h.window.setContentSize(NSSize(width: 1280, height: 1024))
                session.selectDocument(id)
                spatial.open(fourth)
                spatial.open(id)
                spatial.openBeside(charDoc)
                spatial.open(placeDoc)
                spatial.open(charDoc)
                spatial.open(id)
                await h.layout()
                try await Task.sleep(for: .milliseconds(300))
                let splitBitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: splitBitmap)
                try XCTUnwrap(splitBitmap.representation(using: .png, properties: [:]))
                    .write(to: URL(fileURLWithPath: directory).appendingPathComponent("stitch03-split-light.png"))
                if let frameView = h.window.contentView?.superview {
                    let lightFrameBitmap = try XCTUnwrap(frameView
                        .bitmapImageRepForCachingDisplay(in: frameView.bounds))
                    frameView.cacheDisplay(in: frameView.bounds, to: lightFrameBitmap)
                    try XCTUnwrap(lightFrameBitmap.representation(using: .png, properties: [:]))
                        .write(to: URL(fileURLWithPath: directory)
                            .appendingPathComponent("stitch03-split-light-window.png"))
                }

                // Collapsed sidebar (46pt mini-rail) capture (content + full window frame with real traffic lights)
                spatial.toggle(.navigator)
                await h.layout()
                try await Task.sleep(for: .milliseconds(250))
                let collapsedBitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: collapsedBitmap)
                try XCTUnwrap(collapsedBitmap.representation(using: .png, properties: [:]))
                    .write(to: URL(fileURLWithPath: directory).appendingPathComponent("stitch03-split-collapsed.png"))
                if let frameView = h.window.contentView?.superview {
                    let frameBitmap = try XCTUnwrap(frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds))
                    frameView.cacheDisplay(in: frameView.bounds, to: frameBitmap)
                    try XCTUnwrap(frameBitmap.representation(using: .png, properties: [:]))
                        .write(to: URL(fileURLWithPath: directory)
                            .appendingPathComponent("stitch03-split-collapsed-window.png"))
                }

                // Dark mode expanded 2-pane capture for side-by-side audit against Stitch dark thumbnail.
                let darkHarness = try await FramedWorkspaceHarness(
                    width: 1174,
                    presentationDefaults: [PurloryUserDefaultsKeys.navigatorSortMode: NavigatorSortMode.manual
                        .rawValue],
                    appearance: .dark,
                    reduceMotion: true, projectTitle: "겨울의 기록", mode: .fiction
                )
                defer { darkHarness.close() }
                darkHarness.window.styleMask.insert(.fullSizeContentView)
                darkHarness.window.titleVisibility = .hidden
                darkHarness.window.setContentSize(NSSize(width: 1280, height: 1024))
                let dSession = darkHarness.fixture.session
                let dProjectID = try XCTUnwrap(dSession.activeProject?.id)
                let dManuscript = ProjectFolder(name: "원고")
                let dSecond = ProjectFolder(name: "2부. 눈이 그친 뒤", parentID: dManuscript.id)
                let dNotes = ProjectFolder(name: "설정 · 자료")
                for folder in [dNotes, dManuscript, dSecond] {
                    try dSession.applyNavigation(.createFolder(folder), projectID: dProjectID)
                }
                let dFirst = try XCTUnwrap(dSession.selectedDocumentID)
                dSession.renameSelectedDocument(to: "04. 새벽 첫차")
                try dSession.applyNavigation(
                    .drop(.document(dFirst), .inside(.folder(dSecond.id))),
                    projectID: dProjectID
                )
                let dChar = try XCTUnwrap(dSession.createDocument(title: "등장인물 메모", kind: .note, in: dNotes.id))
                dSession.updateSelectedDocumentBody("윤서진 (화자 · 31세)\n\n오래된 교정지 뭉치를 정리하며 삼 년 전 겨울의 행적을 되짚는다.")
                let dPlace = try XCTUnwrap(dSession.createDocument(title: "공간 아카이브", kind: .note, in: dNotes.id))
                let dMain = try XCTUnwrap(dSession.createDocument(title: "05. 돌아오지 않는 편지", in: dSecond.id))
                dSession
                    .updateSelectedDocumentBody("우체통 안쪽에는 붉은 소인이 찍힌 봉투 하나가 비스듬히 기대어 있었다.\n\n눈이 그친 뒤 골목의 공기는 유난히 맑았다.")
                await darkHarness.layout()
                let dSpatial = try XCTUnwrap(darkHarness.requests.spatialWorkspace)
                dSpatial.open(dFirst)
                dSpatial.open(dMain)
                dSpatial.openBeside(dChar)
                dSpatial.open(dPlace)
                dSpatial.open(dChar)
                dSpatial.open(dMain)
                darkHarness.window.orderFrontRegardless()
                await darkHarness.layout()
                try await Task.sleep(for: .milliseconds(300))
                XCTAssertNotNil(dSpatial.canvas?.geometry.tiles[.document(dMain)])
                XCTAssertNotNil(dSpatial.canvas?.geometry.tiles[.document(dChar)])
                let darkView = try XCTUnwrap(darkHarness.window.contentView?.superview)
                let darkBitmap = try XCTUnwrap(darkView.bitmapImageRepForCachingDisplay(in: darkView.bounds))
                darkView.cacheDisplay(in: darkView.bounds, to: darkBitmap)
                try XCTUnwrap(darkBitmap.representation(using: .png, properties: [:]))
                    .write(to: URL(fileURLWithPath: directory).appendingPathComponent("stitch03-split-dark.png"))
            }
        }
    }

    func testPocketToolActionsPreserveCompositionAndToggleStoredTools() async throws {
        let h = try await FramedWorkspaceHarness(mode: .fiction)
        defer { h.close() }
        let editor = try await h.editor(), manager = try XCTUnwrap(editor.undoManager)
        manager.groupsByEvent = false
        manager.beginUndoGrouping()
        defer { while manager.groupingLevel > 0 {
            manager.endUndoGrouping()
        } }
        editor.setMarkedText("한", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: NSRange(location: 0, length: 0))
        let selection = editor.selectedRange(), text = editor.string
        for (identifier, tile) in [
            ("purlory.workspace.characters", WorkspaceTileID.characters),
            ("purlory.workspace.narrative", .narrative)
        ] {
            try h.performPouchAction(identifier)
            await h.layout()
            XCTAssertTrue(h.requests.spatialWorkspace?.layout.contains(tile) == true)
            XCTAssertNotNil(h.fixture.defaults
                .data(forKey: "purlory.spatial-workspace.\(h.fixture.project.id.rawValue.uuidString)"))
            XCTAssertEqual(try h.pouchItem(identifier).state, .on)
            XCTAssertTrue(h.window.firstResponder === editor)
            XCTAssertTrue(editor.hasMarkedText())
            XCTAssertEqual(editor.string, text)
            XCTAssertEqual(editor.selectedRange(), selection)
            try h.performPouchAction(identifier)
            await h.layout()
            XCTAssertFalse(h.requests.spatialWorkspace?.layout.contains(tile) == true)
            XCTAssertEqual(try h.pouchItem(identifier).state, .off)
        }
        editor.unmarkText()
        editor.didChangeText()
    }

    func testLongProjectTitleKeepsNavigatorCloseInsideCard() async throws {
        let title = "Synthetic framed workspace matrix · 아주 긴 프로젝트 이름과 최근 작품 목록"
        for navigatorWidth in [200.0, 250.0, 360.0] {
            let h = try await FramedWorkspaceHarness(
                presentationDefaults: ["purlory.sidebarWidth": navigatorWidth], projectTitle: title
            )
            defer { h.close() }
            let editor = try await h.editor()
            for width: CGFloat in [860, 1180, 1440] {
                h.window.setContentSize(NSSize(width: width, height: 760))
                await h.layout()
                let navigator = try XCTUnwrap(h.element("purlory.tile.navigator") as? NSView)
                let close = try XCTUnwrap(h.element("purlory.navigator.close") as? NSButton)
                let navigatorRect = navigator.convert(navigator.bounds, to: nil)
                let closeRect = close.convert(close.bounds, to: nil)
                XCTAssertGreaterThanOrEqual(closeRect.minX, navigatorRect.minX + 12)
                XCTAssertLessThanOrEqual(closeRect.maxX, navigatorRect.maxX,
                                         "Long titles must not push the close button outside the clipped navigator")
                XCTAssertEqual(
                    close.bounds.width,
                    28,
                    accuracy: 0.5,
                    "Navigator close controls retain their 28-point hit target"
                )
                XCTAssertEqual(h.fixture.session.activeProject?.title, title)
            }
            try XCTUnwrap(h.element("purlory.navigator.close") as? NSButton).performClick(nil)
            await h.layout()
            XCTAssertTrue(h.window.firstResponder === editor)
        }
    }

    func testPouchExposesFunctionalActionsAndSelectedNavigatorState() async throws {
        let h = try await FramedWorkspaceHarness(presentationDefaults: ["purlory.sidebarVisible": true])
        defer { h.close() }
        await h.showRail()
        let trigger = try XCTUnwrap(h.element("purlory.writer-tools.compatibility") as? NSButton)
        XCTAssertEqual(trigger.accessibilityLabel(), "주머니 열기")
        XCTAssertNotNil(trigger.target)
        XCTAssertNotNil(trigger.action)
        trigger.performClick(nil)
        await h.layout()
        try XCTUnwrap(h.element("purlory.workspace.pouch.index.environment") as? NSButton).performClick(nil)
        await h.layout()
        XCTAssertNotNil(h.element("purlory.workspace.pouch.more"))
        let menu = try XCTUnwrap(h.requests.pouch).moreMenu()
        for identifier in [
            "purlory.workspace.navigator-toggle",
            "purlory.source-search.show",
            "purlory.workspace.settings"
        ] {
            let item = try XCTUnwrap(menu.items.first { $0.accessibilityIdentifier() == identifier })
            XCTAssertNotNil(item.target)
            XCTAssertNotNil(item.action)
        }
        let files = try h.pouchItem("purlory.workspace.navigator-toggle")
        XCTAssertEqual(files.title, "파일 목록 숨기기")
        XCTAssertEqual(files.state, .on)
        try h.performPouchAction("purlory.workspace.navigator-toggle")
        await h.layout()
        let hidden = try h.pouchItem("purlory.workspace.navigator-toggle")
        XCTAssertEqual(hidden.title, "파일 목록 보이기")
        XCTAssertEqual(hidden.state, .off)
        XCTAssertFalse(h.elements().contains { $0.accessibilityLabel() == "리빙 마진" })
    }

    func testRailToggleAndResizePreserveEditorAndPreferences() async throws {
        let h = try await FramedWorkspaceHarness(presentationDefaults: [
            "purlory.sidebarVisible": true, "purlory.sidebarWidth": 275.0, "purlory.toolDockPosition": "floating"
        ])
        defer { h.close() }
        let editor = try await h.editor(), manager = try XCTUnwrap(editor.undoManager)
        manager.beginUndoGrouping()
        editor.insertText("!", replacementRange: NSRange(location: 0, length: 0))
        manager.endUndoGrouping()
        editor.setSelectedRange(NSRange(location: 3, length: 4))
        await h.layout()
        let key = h.requests.nativeEditorKey, project = h.fixture.session.activeProject, text = editor.string
        XCTAssertTrue(h.window.makeFirstResponder(editor))
        for width: CGFloat in [860, 1180, 1440] {
            h.window.setContentSize(NSSize(width: width, height: 760))
            await h.layout()
            for _ in 0 ..< 2 {
                try h.performPouchAction("purlory.workspace.navigator-toggle")
                await h.layout()
                let current = try await h.editor()
                XCTAssertTrue(current === editor)
                XCTAssertTrue(h.window.firstResponder === editor)
                XCTAssertTrue(editor.undoManager === manager)
                XCTAssertTrue(manager.canUndo)
                XCTAssertEqual(editor.selectedRange(), NSRange(location: 3, length: 4))
                XCTAssertEqual(editor.string, text)
                XCTAssertEqual(h.requests.nativeEditorKey, key)
                XCTAssertEqual(h.fixture.session.activeProject, project)
            }
        }
        XCTAssertEqual(h.fixture.defaults.double(forKey: "purlory.sidebarWidth"), 275)
        XCTAssertEqual(h.fixture.defaults.string(forKey: "purlory.toolDockPosition"), "floating")
    }

    func testHiddenNavigatorSearchRequestIsConsumedOnce() async throws {
        let h = try await FramedWorkspaceHarness(presentationDefaults: ["purlory.sidebarVisible": false])
        defer { h.close() }
        let editor = try await h.editor()
        h.fixture.defaults.set(true, forKey: "purlory.sidebarVisible")
        h.requests.focusSearch()
        await h.layout()
        let search = try XCTUnwrap(h.field("프로젝트 검색"))
        let fieldEditor = try XCTUnwrap(search.currentEditor())
        XCTAssertTrue(h.window.firstResponder === fieldEditor)
        try XCTUnwrap(h.element("purlory.navigator.close") as? NSButton).performClick(nil)
        await h.layout()
        XCTAssertTrue(h.window.firstResponder === editor)
        h.fixture.defaults.set(true, forKey: "purlory.sidebarVisible")
        await h.layout()
        XCTAssertNil(
            h.field("프로젝트 검색"),
            "Closing consumes the search request; reopening restores the compact source navigator"
        )
        XCTAssertTrue(h.window.firstResponder === editor)
    }

    func testRailSearchHonorsMarkedTextAndEditability() async throws {
        let h = try await FramedWorkspaceHarness()
        defer { h.close() }
        let editor = try await h.editor()
        let manager = try XCTUnwrap(editor.undoManager)
        manager.groupsByEvent = false
        manager.beginUndoGrouping()
        editor.setMarkedText("한", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: NSRange(location: 0, length: 0))
        let selection = editor.selectedRange()
        let panels = NSApp.windows.filter { $0.title == "빠른 검색 및 명령" && $0.isVisible }.count
        try h.performPouchAction("purlory.source-search.show")
        await h.layout()
        XCTAssertTrue(editor.hasMarkedText())
        XCTAssertEqual(editor.selectedRange(), selection)
        XCTAssertEqual(NSApp.windows.filter { $0.title == "빠른 검색 및 명령" && $0.isVisible }.count, panels)
        editor.unmarkText()
        editor.didChangeText()
        manager.endUndoGrouping()
        h.fixture.session.selectDocument(nil)
        await h.layout()
        XCTAssertFalse(try h.pouchItem("purlory.source-search.show").isEnabled)
    }

    func testDocumentToolbarRetainsLocalControlsWithoutDuplicateGlobalActions() async throws {
        let h = try await FramedWorkspaceHarness()
        defer { h.close() }
        let host = NSHostingView(rootView: EditorToolbar(projectSession: h.fixture.session,
                                                         editorRequests: h.requests, completion: h.completion,
                                                         settings: h.completion.settings,
                                                         theme: .light).defaultAppStorage(h.fixture.defaults))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 52),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil
            window.close()
        }
        for _ in 0 ..< 25 {
            host.layoutSubtreeIfNeeded()
            await Task.yield()
        }
        let controls = h.elements(in: host)
        for identifier in [
            "purlory.source-search.show",
            "purlory.writer-tools.compatibility",
            "purlory.workspace.navigator-toggle",
            "purlory.workspace.settings"
        ] {
            XCTAssertFalse(controls.contains { $0.accessibilityIdentifier() == identifier })
        }
        XCTAssertEqual(host.bounds.height, 36, accuracy: 0.5)
        // SwiftUI-only title/model/notice visibility is verified in the integrated app batch.
    }

    func testNavigatorAndToolReserveIndependentSpatialColumns() async throws {
        let h = try await FramedWorkspaceHarness(width: 1000, presentationDefaults: [
            "purlory.sidebarSection": "bible", "purlory.toolDockPosition": "left"
        ])
        defer { h.close() }
        let editor = try await h.editor(), scroll = try XCTUnwrap(editor.enclosingScrollView)
        // Exact Stitch `#purlory-fullscreen-shell`: `padding: 10px 10px 10px 12px` = 22pt horizontal chrome reserve; 2
        // pane gaps (20pt).
        XCTAssertEqual(scroll.bounds.width, 448, accuracy: 1)
        let close = try XCTUnwrap(h.element("purlory.navigator.close") as? NSButton)
        let manuscriptRect = scroll.convert(scroll.bounds, to: nil)
        let closeRect = close.convert(close.bounds, to: nil)
        XCTAssertLessThanOrEqual(closeRect.maxX, manuscriptRect.minX - 8)
        XCTAssertTrue(h.requests.spatialWorkspace?.layout.contains(.characters) == true)
        XCTAssertEqual(h.fixture.defaults.string(forKey: "purlory.toolDockPosition"), "left")
    }

    func testNavigatorColumnKeepsEditorAllocationAndIdentityAtNarrowWidths() async throws {
        let h = try await FramedWorkspaceHarness(presentationDefaults: [
            "purlory.sidebarVisible": true, "purlory.sidebarWidth": 250.0, "purlory.toolDockPosition": "left"
        ],
        reduceMotion: true)
        defer { h.close() }
        let editor = try await h.editor()
        for width: CGFloat in [860, 1023, 1024, 1180, 1440] {
            let chromeReserve: CGFloat = 22 // Stitch `padding: 10px 10px 10px 12px` (12pt leading + 10pt trailing)
            let miniRailReserve = WorkspaceMiniRailView.totalReserve
            let expected = width - chromeReserve - 254 - SpatialWorkspaceGeometry.columnGap
            h.window.setContentSize(NSSize(width: width, height: 760))
            await h.layout()
            let current = try await h.editor()
            XCTAssertTrue(current === editor)
            XCTAssertEqual(try XCTUnwrap(editor.enclosingScrollView).bounds.width, expected, accuracy: 1)
            try XCTUnwrap(h.element("purlory.navigator.close") as? NSButton).performClick(nil)
            await h.layout()
            XCTAssertEqual(
                try XCTUnwrap(editor.enclosingScrollView).bounds.width,
                width - chromeReserve - miniRailReserve,
                accuracy: 1
            )
            h.requests.spatialWorkspace?.noteTyping(at: .zero)
            await h.layout()
            XCTAssertEqual(try XCTUnwrap(editor.enclosingScrollView).bounds.width, width - chromeReserve, accuracy: 1)
            h.fixture.defaults.set(true, forKey: "purlory.sidebarVisible")
            await h.layout()
            XCTAssertEqual(try XCTUnwrap(editor.enclosingScrollView).bounds.width, expected, accuracy: 1)
        }
        XCTAssertEqual(h.fixture.defaults.double(forKey: "purlory.sidebarWidth"), 250)
        XCTAssertEqual(h.fixture.defaults.string(forKey: "purlory.toolDockPosition"), "left")
        XCTAssertEqual(h.fixture.session.activeProject, h.initialProject)
    }

    func testResizePreservesEditorSelectionUndoAndMarkedText() async throws {
        for marked in [false, true] {
            let h = try await FramedWorkspaceHarness()
            defer { h.close() }
            let editor = try await h.editor(), manager = try XCTUnwrap(editor.undoManager)
            let key = h.requests.nativeEditorKey
            manager.beginUndoGrouping()
            if marked {
                editor.setMarkedText("한", selectedRange: NSRange(location: 1, length: 0),
                                     replacementRange: NSRange(location: 0, length: 0))
            } else {
                editor.insertText("!", replacementRange: NSRange(location: 0, length: 0))
                manager.endUndoGrouping()
                editor.setSelectedRange(NSRange(location: 3, length: 4))
            }
            defer { while manager.groupingLevel > 0 {
                manager.endUndoGrouping()
            } }
            let text = editor.string, selection = editor.selectedRange()
            XCTAssertTrue(h.window.makeFirstResponder(editor))
            for width: CGFloat in [860, 1023, 1024, 1180, 1440] {
                h.window.setContentSize(NSSize(width: width, height: 760))
                await h.layout()
                let current = try await h.editor()
                XCTAssertTrue(current === editor)
                XCTAssertTrue(editor.undoManager === manager)
                XCTAssertTrue(h.window.firstResponder === editor)
                XCTAssertEqual(h.requests.nativeEditorKey, key)
                XCTAssertEqual(editor.selectedRange(), selection)
                XCTAssertEqual(editor.string, text)
                XCTAssertEqual(editor.hasMarkedText(), marked)
            }
            if marked { editor.unmarkText()
                editor.didChangeText()
                manager.endUndoGrouping()
            } else { XCTAssertTrue(manager.canUndo)
                manager.undo()
                XCTAssertFalse(editor.string.hasPrefix("!"))
            }
        }
    }

    func testResizePreservesNavigatorSearchAndPendingRename() async throws {
        let h = try await FramedWorkspaceHarness(width: 1023)
        defer { h.close() }
        h.requests.focusSearch()
        await h.layout()
        let search = try XCTUnwrap(h.field("프로젝트 검색"))
        let searchEditor = try XCTUnwrap(search.currentEditor() as? NSTextView)
        searchEditor.insertText("original", replacementRange: NSRange(location: 0, length: 0))
        await h.layout()
        for width: CGFloat in [1024, 1023, 1180] {
            h.window.setContentSize(NSSize(width: width, height: 760))
            await h.layout()
            XCTAssertTrue(h.field("프로젝트 검색") === search)
            XCTAssertEqual(searchEditor.string, "original")
        }
        searchEditor.insertText("", replacementRange: NSRange(location: 0, length: searchEditor.string.utf16.count))
        await h.layout()
        h.requests.beginRename()
        await h.layout()
        let rename = try XCTUnwrap(h.field("문서 이름"))
        let renameEditor = try XCTUnwrap(rename.currentEditor() as? NSTextView)
        renameEditor.insertText(
            "Pending title",
            replacementRange: NSRange(location: 0, length: renameEditor.string.utf16.count)
        )
        for width: CGFloat in [1023, 1024, 1180] {
            h.window.setContentSize(NSSize(width: width, height: 760))
            await h.layout()
            XCTAssertTrue(h.field("문서 이름") === rename)
            XCTAssertEqual(renameEditor.string, "Pending title")
            XCTAssertEqual(h.fixture.session.selectedDocument?.title, "Manuscript")
        }
    }

    func testFrameSupportsDisplayAccessibilityOptions() async throws {
        for (scheme, motion, transparency, custom) in [
            (ColorScheme.light, false, false, false),
            (.dark, true, false, false),
            (.light, false, true, true),
            (
                .dark,
                true,
                true,
                true
            )
        ] {
            let h = try await FramedWorkspaceHarness(appearance: scheme,
                                                     reduceMotion: motion, reduceTransparency: transparency)
            defer { h.close() }
            h.palette.enabled = custom
            if custom {
                var light = h.palette.light
                light.hexes[0] = 0xDDEEDD
                h.palette.light = light
            }
            await h.layout()
            let editor = try await h.editor(), manager = try XCTUnwrap(editor.undoManager)
            manager.beginUndoGrouping()
            editor.insertText("!", replacementRange: NSRange(location: 0, length: 0))
            manager.endUndoGrouping()
            let frame = try XCTUnwrap(h.element("purlory.workspace.frame") as? NSView)
            XCTAssertEqual(frame.layer?.backgroundColor, h.palette.theme(for: scheme).editorSurface.cgColor)
            XCTAssertEqual(frame.layer?.backgroundColor?.alpha, 1)
            try XCTUnwrap(h.element("purlory.navigator.close") as? NSButton).performClick(nil)
            await h.layout()
            let current = try await h.editor()
            XCTAssertTrue(current === editor)
            XCTAssertTrue(h.window.firstResponder === editor)
            XCTAssertTrue(editor.undoManager === manager)
            XCTAssertTrue(manager.canUndo)
        }
    }

    func testFrameAndWindowTitleHaveSeparateSafeGeometry() async throws {
        let h = try await FramedWorkspaceHarness()
        defer { h.close() }
        var project = try XCTUnwrap(h.fixture.session.activeProject)
        project.title = String(repeating: "Long project title ", count: 30)
        try await h.fixture.session.saveAndActivate(project)
        await h.layout()
        let frame = try XCTUnwrap(h.element("purlory.workspace.frame") as? NSView)
        let chrome = try XCTUnwrap(h.element("purlory.workspace.chrome") as? NSView)
        let title = try XCTUnwrap(h.element("purlory.workspace.chrome.title") as? NSTextField)
        XCTAssertGreaterThan(chrome.bounds.height, 0)
        XCTAssertEqual(frame.layer?.backgroundColor?.alpha, 1)
        XCTAssertEqual(frame.layer?.cornerRadius, PurloryRadius.paper)
        XCTAssertEqual(frame.layer?.masksToBounds, false, "Decoration must not clip editor transients")
        XCTAssertTrue(chrome.mouseDownCanMoveWindow)
        XCTAssertEqual(
            title.stringValue,
            project.title + "  /  " + (h.fixture.session.selectedDocument?.title ?? "") + "   1개 열림"
        )
        let buttonsMaxX = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
            .compactMap { h.window.standardWindowButton($0) }
            .map { $0.convert($0.bounds, to: nil).maxX }.max() ?? 0
        let titleRect = title.convert(title.bounds, to: nil)
        XCTAssertGreaterThanOrEqual(titleRect.minX, buttonsMaxX + 12)
        XCTAssertLessThanOrEqual(titleRect.maxX, chrome.convert(chrome.bounds, to: nil).maxX)
        XCTAssertEqual(title.maximumNumberOfLines, 1)
        XCTAssertEqual(title.lineBreakMode, .byTruncatingMiddle)
    }

    func testWindowTitleHitTestingReachesNativeDragRegion() async throws {
        let h = try await FramedWorkspaceHarness()
        defer { h.close() }
        let chrome = try XCTUnwrap(h.element("purlory.workspace.chrome") as? NSView)
        let title = try XCTUnwrap(h.element("purlory.workspace.chrome.title") as? NSTextField)
        let point = title.convert(NSPoint(x: title.bounds.midX, y: title.bounds.midY), to: h.host.superview)
        XCTAssertTrue(
            h.host.hitTest(point) === chrome,
            "The passive title routes hit testing to native window dragging"
        )
        let empty = chrome.convert(NSPoint(x: 2, y: 2), to: h.host.superview)
        XCTAssertTrue(h.host.hitTest(empty) === chrome)
    }

    func testWindowTitleDragDelegatesOriginalPressToNativeWindowDragging() async throws {
        let h = try await FramedWorkspaceHarness()
        defer { h.close() }
        let chrome = try XCTUnwrap(h.element("purlory.workspace.chrome") as? NSView)
        let title = try XCTUnwrap(h.element("purlory.workspace.chrome.title") as? NSTextField)
        let editor = try await h.editor()
        editor.setSelectedRange(NSRange(location: 3, length: 4))
        let originalStyle = h.window.styleMask
        let originalBackgroundDragging = h.window.isMovableByWindowBackground
        h.window.makeKeyAndOrderFront(nil)
        h.window.makeFirstResponder(editor)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown,
                                                     location: title.convert(
                                                         NSPoint(x: title.bounds.midX, y: title.bounds.midY),
                                                         to: nil
                                                     ),
                                                     modifierFlags: [], timestamp: 1,
                                                     windowNumber: h.window.windowNumber,
                                                     context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        XCTAssertTrue(chrome.acceptsFirstMouse(for: event),
                      "An inactive title region must accept the first press")
        title.mouseDown(with: event)
        let moved = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDragged,
                                                     location: NSPoint(
                                                         x: event.locationInWindow.x + 10,
                                                         y: event.locationInWindow.y
                                                     ),
                                                     modifierFlags: [], timestamp: 1.1,
                                                     windowNumber: h.window.windowNumber,
                                                     context: nil, eventNumber: 2, clickCount: 1, pressure: 1))
        title.mouseDragged(with: moved)
        XCTAssertTrue(h.window.lastDragEvent === event,
                      "A title press must hand the original event to native window dragging")
        XCTAssertEqual(h.window.styleMask, originalStyle)
        XCTAssertEqual(h.window.isMovableByWindowBackground, originalBackgroundDragging)
        XCTAssertTrue(h.window.firstResponder === editor)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 3, length: 4))
    }

    func testNavigatorLocalCloseReturnsToEditor() async throws {
        let h = try await FramedWorkspaceHarness()
        defer { h.close() }
        let editor = try await h.editor()
        editor.setSelectedRange(NSRange(location: 3, length: 4))
        let before = h.fixture.session.activeProject
        let close = try XCTUnwrap(h.element("purlory.navigator.close") as? NSButton)
        XCTAssertGreaterThanOrEqual(close.bounds.width, 20)
        XCTAssertGreaterThanOrEqual(close.bounds.height, 20)
        XCTAssertEqual(close.accessibilityLabel(), "파일 목록 숨기기")
        close.performClick(nil)
        await h.layout()
        XCTAssertFalse(h.fixture.defaults.bool(forKey: "purlory.sidebarVisible"))
        XCTAssertTrue(h.window.firstResponder === editor)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 3, length: 4))
        XCTAssertEqual(h.fixture.session.activeProject, before)
    }

    func testSavedToolChoiceSurvivesWorkspaceAppearance() async throws {
        let baseline = try await FramedWorkspaceHarness(width: 1440)
        defer { baseline.close() }
        let baselineEditor = try await baseline.editor()
        let baselineWidth = try XCTUnwrap(baselineEditor.enclosingScrollView).bounds.width

        for section in ["bible", "timeline", "context"] {
            let h = try await FramedWorkspaceHarness(
                width: 1440,
                presentationDefaults: ["purlory.sidebarSection": section]
            )
            defer { h.close() }
            let project = h.initialProject
            let selected = h.initialDocumentID
            await h.layout()
            XCTAssertEqual(h.fixture.defaults.string(forKey: "purlory.sidebarSection"), section)
            let editor = try await h.editor()
            let withToolWidth = try XCTUnwrap(editor.enclosingScrollView).bounds.width
            XCTAssertLessThan(
                withToolWidth,
                baselineWidth,
                "The saved tool (\(section)) must reserve its visible side pane"
            )
            XCTAssertEqual(h.fixture.session.activeProject, project)
            XCTAssertEqual(h.fixture.session.selectedDocumentID, selected)
        }
    }

    func testUnknownAndDeferredToolChoicesRemainStoredAndQuiet() async throws {
        let baseline = try await FramedWorkspaceHarness()
        defer { baseline.close() }
        let baselineEditor = try await baseline.editor()
        let baselineWidth = try XCTUnwrap(baselineEditor.enclosingScrollView).bounds.width

        for section in ["margin", "unknown"] {
            let h = try await FramedWorkspaceHarness(presentationDefaults: ["purlory.sidebarSection": section])
            defer { h.close() }
            let project = h.initialProject
            let selected = h.initialDocumentID
            await h.layout()
            XCTAssertEqual(h.fixture.defaults.string(forKey: "purlory.sidebarSection"), section)
            let editor = try await h.editor()
            XCTAssertEqual(try XCTUnwrap(editor.enclosingScrollView).bounds.width, baselineWidth, accuracy: 1,
                           "Deferred and unknown tools must leave all writing space available")
            XCTAssertEqual(h.fixture.session.activeProject, project)
            XCTAssertEqual(h.fixture.session.selectedDocumentID, selected)
        }
    }

    func testDetachedRailPanelIsRemovedAndToolsLiveInSidebar() async throws {
        let h = try await FramedWorkspaceHarness(width: 1180, reduceMotion: true, mode: .fiction)
        defer { h.close() }
        h.window.makeKeyAndOrderFront(nil)
        await h.layout()
        XCTAssertNil(
            h.window.childWindows?
                .first { $0.contentView?.accessibilityIdentifier() == "purlory.workspace.rail.panel" },
            "Detached floating rail panel must not exist outside the main window"
        )
        let editor = try await h.editor()
        XCTAssertTrue(h.window.makeFirstResponder(editor))
        editor.setMarkedText("한", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: NSRange(location: 0, length: 0))
        let selection = editor.selectedRange()
        let text = editor.string

        let navigator = try XCTUnwrap(h.element("purlory.tile.navigator") as? NSView)
        for identifier in [
            "purlory.workspace.mode.write",
            "purlory.workspace.mode.map",
            "purlory.workspace.characters",
            "purlory.workspace.review",
            "purlory.workspace.margin",
            "purlory.workspace.versions",
            "purlory.workspace.settings",
            "purlory.workspace.pouch.index.environment",
            "purlory.workspace.theme"
        ] {
            let button = try XCTUnwrap(
                h.elements(in: navigator).first { $0.accessibilityIdentifier() == identifier } as? NSButton,
                "Expected \(identifier) inside the unified sidebar"
            )
            XCTAssertTrue(button.refusesFirstResponder, "\(identifier) must preserve editor focus")
        }

        let characters = try XCTUnwrap(
            h.elements(in: navigator)
                .first { $0.accessibilityIdentifier() == "purlory.workspace.characters" } as? NSButton
        )
        characters.performClick(nil)
        await h.layout()
        XCTAssertTrue(h.requests.spatialWorkspace?.layout.contains(.characters) == true)
        XCTAssertTrue(h.window.firstResponder === editor)
        XCTAssertTrue(editor.hasMarkedText())
        XCTAssertEqual(editor.string, text)
        XCTAssertEqual(editor.selectedRange(), selection)
        editor.unmarkText()
        editor.didChangeText()
    }

    func testThreeStageCollapsedMiniRailAutoHidesOnTypingAndRecoversViaGaussianEdgePeek() async throws {
        XCTAssertEqual(PurloryRadius.paper, 24)
        XCTAssertEqual(PurloryRadius.miniRail, 18)

        let h = try await FramedWorkspaceHarness(width: 1180, reduceMotion: true, mode: .fiction)
        defer { h.close() }
        let model = try XCTUnwrap(h.requests.spatialWorkspace)
        await h.layout()

        // Stage 1: expanded sidebar -> traffic lights visible inside sidebar header; mini rail is hidden.
        XCTAssertTrue(model.layout.contains(.navigator))
        XCTAssertFalse(model.showsMiniRail)
        XCTAssertFalse(model.showsLeftEdgePeek)
        if let close = h.window.standardWindowButton(.closeButton) {
            XCTAssertFalse(close.isHidden, "Traffic lights must be visible when sidebar is expanded")
            XCTAssertEqual(close.alphaValue, 1, accuracy: 0.01)
        }

        // Stage 2: collapse sidebar -> traffic lights hide with sidebar (exact Stitch `#binder-sidebar` behavior);
        // 46pt `#mini-rail` spans full height flush with the paper sheet with 10pt gap and exact 2 bottom buttons.
        model.toggle(.navigator)
        await h.layout()
        XCTAssertFalse(model.layout.contains(.navigator))
        XCTAssertTrue(model.showsMiniRail)
        XCTAssertFalse(model.showsLeftEdgePeek)
        if let close = h.window.standardWindowButton(.closeButton),
           let mini = h.window.standardWindowButton(.miniaturizeButton),
           let zoom = h.window.standardWindowButton(.zoomButton) {
            XCTAssertTrue(close.isHidden, "Traffic lights must hide with the collapsed sidebar (1:1 Stitch)")
            XCTAssertTrue(mini.isHidden)
            XCTAssertTrue(zoom.isHidden)
        }
        let miniRail = try XCTUnwrap(h.element("purlory.workspace.mini-rail") as? NSView)
        XCTAssertEqual(miniRail.bounds.width, WorkspaceMiniRailView.width, accuracy: 0.5)
        if let firstDocID = h.fixture.session.selectedDocumentID,
           let firstSheet = model.canvas?.hosts[.document(firstDocID)] {
            let miniRailInContent = miniRail.convert(miniRail.bounds, to: h.host)
            let sheetInContent = firstSheet.convert(firstSheet.bounds, to: h.host)
            XCTAssertEqual(miniRailInContent.minY, sheetInContent.minY, accuracy: 1.0,
                           "Collapsed mini rail must align flush with the top edge of the paper sheet")
            XCTAssertEqual(miniRailInContent.height, sheetInContent.height, accuracy: 1.0,
                           "Collapsed mini rail must span full sheet height")
            XCTAssertEqual(
                sheetInContent.minX - miniRailInContent.maxX,
                WorkspaceMiniRailView.marginRight,
                accuracy: 1.0,
                "Collapsed mini rail must keep Stitch's exact 10pt right margin"
            )
        }
        XCTAssertNotNil(h.element("purlory.workspace.settings"))
        XCTAssertNotNil(h.element("purlory.workspace.theme"))
        let expand = try XCTUnwrap(h.element("purlory.workspace.navigator-toggle") as? NSButton)
        XCTAssertTrue(expand.refusesFirstResponder)

        // Stage 3: typing hides mini rail; after idle, left-edge Gaussian peek activates and restores it.
        model.noteTyping(at: .zero)
        await h.layout()
        XCTAssertTrue(model.miniRailHiddenByWriting)
        XCTAssertFalse(model.showsMiniRail)
        model.noteWritingIdleForEdgePeek()
        await h.layout()
        XCTAssertTrue(model.showsLeftEdgePeek)

        model.revealMiniRail()
        await h.layout()
        XCTAssertTrue(model.showsMiniRail)
        XCTAssertFalse(model.showsLeftEdgePeek)

        let restoredExpand = try XCTUnwrap(h.element("purlory.workspace.navigator-toggle") as? NSButton)
        restoredExpand.performClick(nil)
        await h.layout()
        XCTAssertTrue(model.layout.contains(.navigator))
        XCTAssertFalse(model.showsMiniRail)
        if let close = h.window.standardWindowButton(.closeButton) {
            XCTAssertFalse(close.isHidden, "Traffic lights must return when sidebar expands")
            XCTAssertEqual(close.alphaValue, 1, accuracy: 0.01)
        }
    }

    func testGaussianEdgeCurvePeaksAtCursorRatioAndClampsEdges() {
        let mid = WorkspaceGaussianEdgeCurve.samplePoints(height: 1000, cursorRatio: 0.5)
        XCTAssertEqual(mid.first, CGPoint(x: 0, y: 0))
        XCTAssertEqual(mid.last, CGPoint(x: 0, y: 1000))
        let peak = mid.max(by: { $0.x < $1.x })
        XCTAssertEqual(peak?.x ?? 0, WorkspaceGaussianEdgeCurve.amplitude, accuracy: 0.5)
        XCTAssertEqual(peak?.y ?? 0, 500, accuracy: 30)

        let clampedTop = WorkspaceGaussianEdgeCurve.clampedCenterY(height: 1000, cursorRatio: 0.0)
        XCTAssertEqual(clampedTop, 220, accuracy: 0.5)
        let clampedBottom = WorkspaceGaussianEdgeCurve.clampedCenterY(height: 1000, cursorRatio: 1.0)
        XCTAssertEqual(clampedBottom, 780, accuracy: 0.5)
    }

    func testBreadcrumbShowsOnlyWhenNavigatorCollapsedAndHidesDuringTyping() async throws {
        XCTAssertFalse(SpatialBreadcrumbVisibility.showsLabel(navigatorVisible: true))
        XCTAssertEqual(SpatialBreadcrumbVisibility.labelOpacity(navigatorVisible: true, whisperTyping: false), 0)
        XCTAssertEqual(SpatialBreadcrumbVisibility.labelOpacity(navigatorVisible: true, whisperTyping: true), 0)
        XCTAssertTrue(SpatialBreadcrumbVisibility.showsLabel(navigatorVisible: false))
        XCTAssertEqual(SpatialBreadcrumbVisibility.labelOpacity(navigatorVisible: false, whisperTyping: false), 1)
        XCTAssertEqual(SpatialBreadcrumbVisibility.labelOpacity(navigatorVisible: false, whisperTyping: true), 0)

        let h = try await FramedWorkspaceHarness(width: 1180, reduceMotion: true, mode: .fiction)
        defer { h.close() }
        let model = try XCTUnwrap(h.requests.spatialWorkspace)
        let id = try XCTUnwrap(h.fixture.session.selectedDocumentID)
        await h.layout()
        XCTAssertTrue(model.layout.contains(.navigator))
        XCTAssertNotNil(h.element("purlory.binder.tab.\(id.rawValue.uuidString)"))

        model.toggle(.navigator)
        await h.layout()
        XCTAssertFalse(model.layout.contains(.navigator))
        XCTAssertNotNil(h.element("purlory.binder.tab.\(id.rawValue.uuidString)"))
        XCTAssertNotNil(h.element("purlory.workspace.settings"))
        XCTAssertNotNil(h.element("purlory.workspace.theme"))
    }

    func testDualModeResizeCollapseCloseAndExpandKeepsSidebarAt254OnMaximizedWindow() async throws {
        let captureDir = ProcessInfo.processInfo.environment["PURLORY_WORKSPACE_CAPTURE_DIR"]
        if let captureDir {
            try FileManager.default.createDirectory(atPath: captureDir, withIntermediateDirectories: true)
        }
        let cases: [(reduceMotion: Bool, scheme: ColorScheme)] = [
            (true, .light),
            (false, .light),
            (true, .dark)
        ]
        for (reduceMotion, scheme) in cases {
            let h = try await FramedWorkspaceHarness(
                width: 1180,
                appearance: scheme,
                reduceMotion: reduceMotion,
                mode: .fiction
            )
            defer { h.close() }
            let model = try XCTUnwrap(h.requests.spatialWorkspace)
            let canvas = try XCTUnwrap(model.canvas)
            var now = 100.0
            canvas.frameAnimationTime = { now }

            let docA = try XCTUnwrap(h.fixture.session.selectedDocumentID)
            let docB = try XCTUnwrap(h.fixture.session.createDocument(title: "Second"))
            await h.layout()

            // 1. Enter dual split mode and maximize window (1728x1080), resizing the split divider.
            model.open(docA)
            model.openBeside(docB)
            h.window.setContentSize(NSSize(width: 1728, height: 1080))
            await h.layout()
            now += 1.0
            canvas.stepFrames()

            func mouse(_ type: NSEvent.EventType, x: CGFloat) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(
                    with: type,
                    location: CGPoint(x: x, y: 400),
                    modifierFlags: [],
                    timestamp: now,
                    windowNumber: h.window.windowNumber,
                    context: nil,
                    eventNumber: 1,
                    clickCount: 1,
                    pressure: 1
                ))
            }
            canvas.beginResize(.column(1), event: try mouse(.leftMouseDown, x: 960))
            canvas.continueResize(try mouse(.leftMouseDragged, x: 900))
            canvas.finishResize()
            await h.layout()

            func capture(_ name: String) throws {
                guard let captureDir, reduceMotion else { return }
                let frame = try XCTUnwrap(h.window.contentView?.superview)
                let bitmap = try XCTUnwrap(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
                frame.cacheDisplay(in: frame.bounds, to: bitmap)
                let suffix = scheme == .dark ? "dark" : "light"
                let file = URL(fileURLWithPath: captureDir).appendingPathComponent("\(name)-\(suffix).png")
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: file)
            }
            if captureDir != nil { h.window.orderFront(nil)
                await h.layout()
            }
            try capture("split")
            // 2. Collapse the sidebar into the mini rail.
            model.toggle(.navigator)
            await h.layout()
            now += 1.0
            canvas.stepFrames()
            XCTAssertFalse(model.layout.contains(.navigator))

            try capture("split-mini")
            // 3. Close one of the dual-mode documents while sidebar is collapsed.
            XCTAssertTrue(model.close(.document(docB)))
            await h.layout()
            now += 1.0
            canvas.stepFrames()

            try capture("single-mini")
            // 4. Re-expand the sidebar and verify mid-flight & settled geometry.
            model.toggle(.navigator)
            await h.layout()
            if !reduceMotion {
                now += 0.12
                canvas.stepFrames()
                let midNav = try XCTUnwrap(canvas.hosts[.navigator])
                XCTAssertLessThanOrEqual(midNav.frame.width, 254.5)
            }
            now += 1.0
            canvas.stepFrames()
            await h.layout()

            let settledNav = try XCTUnwrap(canvas.hosts[.navigator])
            let settledDoc = try XCTUnwrap(canvas.hosts[.document(docA)])
            let chromeReserve: CGFloat = 22
            let expectedDocWidth = 1728 - chromeReserve - 254 - SpatialWorkspaceGeometry.columnGap
            XCTAssertEqual(
                settledNav.frame.width,
                254,
                accuracy: 0.5,
                "Re-expanded sidebar must stay fixed at 254pt instead of absorbing excess window width"
            )
            XCTAssertEqual(
                settledDoc.frame.width,
                expectedDocWidth,
                accuracy: 1.0,
                "Remaining manuscript sheet must fill the stage beside the 254pt sidebar"
            )
            if let captureDir, reduceMotion {
                h.window.orderFront(nil)
                await h.layout()
                let frameView = h.window.contentView?.superview ?? h.host
                let bitmap = try XCTUnwrap(frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds))
                frameView.cacheDisplay(in: frameView.bounds, to: bitmap)
                let suffix = scheme == .dark ? "dark" : "light"
                let url = URL(fileURLWithPath: captureDir).appendingPathComponent("reexpanded-\(suffix).png")
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
            }
        }
    }
}

/// Hosts only a synthetic project; never launches the Purlory application.
@MainActor
final class FramedWorkspaceHarness {
    let fixture: LegacyBoundaryFixture
    let requests = ProjectEditorRequests()
    let initialProject: WritingProject?
    let initialDocumentID: WritingDocumentID?
    let window: FramedWorkspaceWindow
    let host: NSView
    let palette: PaletteSettings
    let completion: CompletionController
    let indexer: BackgroundIndexer

    init(width: CGFloat = 1180, presentationDefaults: [String: Any] = [:],
         appearance: ColorScheme = .light, preset: PurloryThemePreset = .purlory,
         reduceMotion: Bool = false, reduceTransparency: Bool = false,
         projectTitle: String = "Project",
         writingDiagnostics: WritingDiagnosticsRuntime? = nil,
         livingMargin: LivingMarginModel? = nil, mode: WritingMode = .general,
         completionEngine: CompletionEngine = CompletionEngine(),
         autosaveDelay: Duration = .seconds(3600)) async throws {
        fixture = try await LegacyBoundaryFixture(projectTitle: projectTitle, mode: mode, autosaveDelay: autosaveDelay)
        initialProject = fixture.session.activeProject
        initialDocumentID = fixture.session.selectedDocumentID
        for (key, value) in presentationDefaults {
            fixture.defaults.set(value, forKey: key)
        }
        palette = PaletteSettings(defaults: fixture.defaults)
        palette.selectPreset(preset)
        let settings = CompletionSettings(defaults: fixture.defaults)
        settings.setCompletionEnabled(false)
        completion = CompletionController(settings: settings, engine: completionEngine)
        indexer = BackgroundIndexer(engine: CompletionEngine(), settings: settings)
        window = FramedWorkspaceWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.testUndo.groupsByEvent = false
        window.appearance = NSAppearance(named: appearance == .dark ? .darkAqua : .aqua)
        host = NSHostingView(rootView: ContentView(projectSession: fixture.session,
                                                   startup: ProjectStartupCoordinator(
                                                       session: fixture.session,
                                                       store: fixture.store,
                                                       storageLocation: .init(rootDirectory: fixture.legacyRoot)
                                                   ), editorRequests: requests, completion: completion,
                                                   indexer: indexer, livingMargin: livingMargin ?? LivingMarginModel(),
                                                   firstRunFlow: FirstRunFlow(
                                                       session: fixture.session,
                                                       store: fixture.store,
                                                       editorRequests: requests
                                                   ),
                                                   positionStore: WritingPositionStore(defaults: fixture.defaults),
                                                   palette: palette,
                                                   writingDiagnostics: writingDiagnostics)
                .defaultAppStorage(fixture.defaults)
                .environment(\.colorScheme, appearance)
                .environment(\.purloryWorkspaceAccessibilityOptions, WorkspaceAccessibilityOptions(
                    systemReduceMotionOverride: reduceMotion, reduceMotion: reduceMotion,
                    reduceTransparency: reduceTransparency
                )))
        window.contentView = host
        await layout()
    }

    func layout(maxPasses: Int = 12) async {
        /// Geometry fixtures use overlay scrollers independently of host preferences.
        func prepare(_ view: NSView) -> Int {
            if let scroll = view as? NSScrollView, scroll.scrollerStyle != .overlay {
                scroll.scrollerStyle = .overlay
            }
            return 1 + view.subviews.reduce(0) { $0 + prepare($1) }
        }
        func hasDirtyLayout(_ view: NSView) -> Bool {
            if view.needsLayout { return true }
            return view.subviews.contains(where: hasDirtyLayout)
        }
        var lastCount = -1
        var stablePasses = 0
        for pass in 0 ..< maxPasses {
            let count = prepare(host)
            host.layoutSubtreeIfNeeded()
            await Task.yield()
            let dirty = hasDirtyLayout(host)
            if pass >= 1, !dirty, count == lastCount {
                stablePasses += 1
                if stablePasses >= 2 { break }
            } else {
                stablePasses = 0
            }
            lastCount = count
        }
    }

    func editor() async throws -> BlockTextView {
        await layout()
        if let key = fixture.session.runtimeIdentity?.key, let editor = requests.editor(for: key) { return editor }
        func find(_ view: NSView) -> BlockTextView? {
            (view as? BlockTextView) ?? view.subviews.compactMap { find($0) }.first
        }
        return try XCTUnwrap(find(host))
    }

    func elements(in root: NSView? = nil) -> [any NSAccessibilityProtocol] {
        var visited = Set<ObjectIdentifier>()
        func walk(_ object: AnyObject, depth: Int = 0) -> [any NSAccessibilityProtocol] {
            guard depth < 80, visited.insert(ObjectIdentifier(object)).inserted else { return [] }
            var result: [any NSAccessibilityProtocol] = []
            if let element = object as? any NSAccessibilityProtocol {
                result.append(element)
                for child in element.accessibilityChildren() ?? [] {
                    result += walk(child as AnyObject, depth: depth + 1)
                }
            }
            if let view = object as? NSView {
                for child in view.subviews {
                    result += walk(child, depth: depth + 1)
                }
            }
            return result
        }
        var result: [any NSAccessibilityProtocol] = []
        result += walk(root ?? host)
        if root == nil, let pouch = requests.pouch?.panel?.contentView { result += walk(pouch) }
        return result
    }

    func element(_ identifier: String) -> (any NSAccessibilityProtocol)? {
        elements().first { $0.accessibilityIdentifier() == identifier }
    }

    func showRail() async {
        window.orderFront(nil)
        await layout()
        requests.pouch?.syncAttachment()
    }

    func pouchItem(_ identifier: String) throws -> NSMenuItem {
        window.orderFront(nil)
        requests.pouch?.syncAttachment()
        let menu = try XCTUnwrap(requests.pouch).moreMenu()
        return try XCTUnwrap(menu.items.first { $0.accessibilityIdentifier() == identifier })
    }

    func performPouchAction(_ identifier: String) throws {
        let item = try pouchItem(identifier)
        XCTAssertTrue(item.isEnabled)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
    }

    func field(_ placeholder: String) -> NSTextField? {
        elements().compactMap { $0 as? NSTextField }.first { $0.placeholderString == placeholder }
    }

    func close() {
        window.testUndo.removeAllActions()
        window.contentView = nil
        window.close()
        completion.shutdown()
        indexer.shutdown()
        fixture.cleanUp()
    }
}

@MainActor
final class FramedWorkspaceWindow: NSWindow {
    /// Keep requested matrix sizes even on a hosted runner's 1024-point display.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    let testUndo = UndoManager()
    var lastDragEvent: NSEvent?
    override var undoManager: UndoManager? {
        testUndo
    }

    override func performDrag(with event: NSEvent) {
        lastDragEvent = event
    }
}
