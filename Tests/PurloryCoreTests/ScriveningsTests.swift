import AppKit
@testable import PurloryCore
@testable import PurloryDocumentEngine
@testable import PurloryFoundation
@testable import PurloryInference
@testable import PurloryIntelligence
@testable import PurloryStorage
@testable import PurloryWorkspaceUI
import SwiftUI
import XCTest

@MainActor
final class ScriveningsTests: XCTestCase {
    // MARK: - 1. Multi-Scene Ordering & Persistent Identity vs Content Hash

    func testMultiSceneOrderingPreservesExactDocumentAndManifestOrder() async throws {
        let docA = WritingDocument(id: WritingDocumentID(), title: "Scene A", body: "Opening rain.", kind: .manuscript)
        let docB = WritingDocument(id: WritingDocumentID(), title: "Scene B", body: "Opening rain.",
                                   kind: .manuscript) // identical body -> identical hash, distinct ID
        let docC = WritingDocument(
            id: WritingDocumentID(),
            title: "Scene C",
            body: "Station platform.",
            kind: .manuscript
        )
        let docD = WritingDocument(
            id: WritingDocumentID(),
            title: "Scene D",
            body: "Outside chapter.",
            kind: .manuscript
        )
        let trashed = WritingDocument(id: WritingDocumentID(), title: "Cut Scene", body: "Trashed.", kind: .manuscript)

        let chapterFolder = ProjectFolder(id: UUID(), name: "Chapter 1", parentID: nil)
        let subFolder = ProjectFolder(id: UUID(), name: "Chapter 1.1", parentID: chapterFolder.id)
        var nav = ProjectNavigation()
        nav.folders = [chapterFolder, subFolder]
        nav.documentFolders = [
            docA.id: chapterFolder.id,
            docB.id: subFolder.id,
            docC.id: chapterFolder.id,
            trashed.id: chapterFolder.id
        ]
        var project = WritingProject(
            id: WritingProjectID(),
            title: "Ordering Novel",
            mode: .fiction,
            documents: [docA, docB, docC, docD, trashed],
            trashedDocumentIDs: [trashed.id]
        )
        try nav.write(to: &project)

        // Folder scope collects folder + nested subfolder scenes in exact project document order, excluding trashed.
        let folderOrdered = ScriveningsController.orderedDocumentIDs(
            for: ScriveningsScope(kind: .folder(chapterFolder.id), title: "Chapter 1"),
            in: project,
            navigation: nav
        )
        XCTAssertEqual(folderOrdered, [docA.id, docB.id, docC.id])

        // Explicit multi-scene selection preserves exact document order regardless of input selection order,
        // deduplicates, and drops trashed.
        let selectionOrdered = ScriveningsController.orderedDocumentIDs(
            for: ScriveningsScope(kind: .selection([docC.id, docA.id, trashed.id, docC.id]), title: "Selected"),
            in: project,
            navigation: nav
        )
        XCTAssertEqual(selectionOrdered, [docA.id, docC.id])

        // Vault v2 manifest ordering preserves exact manifest order and keeps persistent ID distinct from content hash.
        let root = try makeTemporaryVaultDirectory(prefix: "purlory-scrivenings-order-")
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = VaultV2Store(vaultRoot: root)
        let manifest = try await vault.save(
            project,
            folderPaths: [
                docA.id: "Chapter 1",
                docB.id: "Chapter 1/Part B",
                docC.id: "Chapter 1",
                docD.id: "Chapter 2"
            ]
        )
        let manifestChapterIDs = ScriveningsController.orderedDocumentIDs(in: manifest, folderPath: "Chapter 1")
        XCTAssertEqual(manifestChapterIDs, [docA.id, docB.id, docC.id])

        let controller = ScriveningsController()
        controller.load(
            scope: ScriveningsScope(kind: .folder(chapterFolder.id), title: "Chapter 1"),
            project: project,
            navigation: nav
        )
        XCTAssertEqual(controller.slots.map(\.id), [docA.id, docB.id, docC.id])
        XCTAssertNotEqual(
            controller.slots[0].id,
            controller.slots[1].id,
            "Persistent WritingDocumentID must stay unique"
        )
        XCTAssertEqual(
            controller.slots[0].contentHash,
            controller.slots[1].contentHash,
            "Scene content hash reflects body digest independently of persistent WritingDocumentID"
        )
    }

    // MARK: - 2. Lazy Virtualization, Hydration Window, Pinning & Scroll-Stable Auto-Sizing

    func testLazyVirtualizationWindowPinsFocusedAndComposingHostsAndStabilizesScroll() throws {
        let documents = (0 ..< 40).map { index in
            let body = String(repeating: "Scene \(index) literary prose paragraph line. ", count: 10)
            return WritingDocument(id: WritingDocumentID(), title: "Scene \(index + 1)", body: body, kind: .manuscript)
        }
        let project = WritingProject(
            id: WritingProjectID(),
            title: "Long Novel",
            mode: .fiction,
            documents: documents
        )

        let controller = ScriveningsController(prefetchSceneCount: 2)
        controller.load(
            scope: ScriveningsScope(kind: .allManuscripts, title: "Long Novel"),
            project: project,
            navigation: nil,
            availableWidth: 760
        )

        let streamView = ScriveningsScrollView(controller: controller)
        streamView.frame = NSRect(x: 0, y: 0, width: 760, height: 600)
        streamView.bodyProvider = { id in
            documents.first(where: { $0.id == id })?.body ?? ""
        }
        streamView.theme = .light
        streamView.reloadStream()

        // Only visible + bounded prefetch window should be materialized, NEVER all 40 scenes at once.
        let initialMaterialized = streamView.materializedHosts.count
        XCTAssertGreaterThan(initialMaterialized, 0)
        XCTAssertLessThan(initialMaterialized, 12, "40-scene stream must stay lazily virtualized")
        XCTAssertEqual(controller.materializedSceneIDs.count, initialMaterialized)

        // Pin scene 0 as focused and scene 1 as actively composing (Hangul IME marked text).
        let scene0ID = documents[0].id
        let scene1ID = documents[1].id
        controller.setFocusedScene(scene0ID)
        let host1 = try XCTUnwrap(streamView.materializedHosts[scene1ID])
        host1.textView.setMarkedText(
            "ㅎ",
            selectedRange: NSRange(location: 1, length: 0),
            replacementRange: NSRange(location: 0, length: 0)
        )
        controller.setComposing(true, for: scene1ID)

        // Scroll far down to scene 25.
        let scene25Frame = try XCTUnwrap(controller.slotFrame(for: documents[25].id))
        streamView.scrollToOffset(scene25Frame.minY)
        streamView.reconcileVisibleHosts()

        // Scene 25 must now be materialized, scene 10 (unfocused, clean, far off-screen) must be dehydrated,
        // and BOTH scene 0 (focused) and scene 1 (IME composing) MUST remain materialized!
        XCTAssertNotNil(streamView.materializedHosts[documents[25].id], "Visible scene 25 must be materialized")
        XCTAssertNil(streamView.materializedHosts[documents[10].id], "Far off-screen clean scene 10 must be dehydrated")
        XCTAssertNotNil(streamView.materializedHosts[scene0ID], "Focused scene must NEVER be dehydrated")
        XCTAssertNotNil(
            streamView.materializedHosts[scene1ID],
            "Composing scene with IME marked text must NEVER be dehydrated"
        )
        XCTAssertLessThan(
            streamView.materializedHosts.count,
            14,
            "Hydrated host count stays bounded even with pinned hosts"
        )

        // Scroll stability: when a scene ABOVE the current viewport changes measured height by +120pt,
        // scroll offset compensates by +120pt so visible prose does not jump.
        let scrollBefore = streamView.currentScrollY
        let aboveID = documents[20].id
        let oldHeight = try XCTUnwrap(controller.slot(for: aboveID)?.resolvedHeight)
        let adjustedY = controller.recordMeasuredHeight(
            oldHeight + 120,
            for: aboveID,
            currentScrollY: scrollBefore,
            viewportHeight: 600
        )
        XCTAssertEqual(adjustedY, scrollBefore + 120, accuracy: 0.5)

        // When a scene BELOW the viewport changes height, scroll offset must NOT shift.
        let belowID = documents[35].id
        let oldBelowHeight = try XCTUnwrap(controller.slot(for: belowID)?.resolvedHeight)
        let unshiftedY = controller.recordMeasuredHeight(
            oldBelowHeight + 90,
            for: belowID,
            currentScrollY: scrollBefore,
            viewportHeight: 600
        )
        XCTAssertEqual(unshiftedY, scrollBefore, accuracy: 0.5)
    }

    // MARK: - 3. Per-Scene Dirty Save Isolation (ProjectSession & Vault v2)

    func testDirtySceneSaveIsolationUpdatesOnlyEditedSceneInSessionAndVaultV2() async throws {
        let root = try makeTemporaryVaultDirectory(prefix: "purlory-scrivenings-save-")
        defer { try? FileManager.default.removeItem(at: root) }

        let scene1 = WritingDocument(
            id: WritingDocumentID(),
            title: "Scene 1",
            body: "First scene untouched.\n",
            kind: .manuscript
        )
        let scene2 = WritingDocument(
            id: WritingDocumentID(),
            title: "Scene 2",
            body: "Second scene original.\n",
            kind: .manuscript
        )
        let scene3 = WritingDocument(
            id: WritingDocumentID(),
            title: "Scene 3",
            body: "Third scene untouched.\n",
            kind: .manuscript
        )
        let project = WritingProject(
            id: WritingProjectID(),
            title: "Three Scene Novel",
            mode: .fiction,
            documents: [scene1, scene2, scene3]
        )

        let vault = VaultV2Store(vaultRoot: root)
        let initialManifest = try await vault.save(project)
        let entry1 = try XCTUnwrap(initialManifest.documents.first { $0.id == scene1.id })
        let entry2 = try XCTUnwrap(initialManifest.documents.first { $0.id == scene2.id })
        let entry3 = try XCTUnwrap(initialManifest.documents.first { $0.id == scene3.id })

        let url1 = root.appendingPathComponent(entry1.relativePath)
        let url2 = root.appendingPathComponent(entry2.relativePath)
        let url3 = root.appendingPathComponent(entry3.relativePath)

        let beforeBytes1 = try Data(contentsOf: url1)
        let beforeBytes3 = try Data(contentsOf: url3)
        let beforeStat1 = try VaultV2FileIdentity.capture(at: url1)
        let beforeStat3 = try VaultV2FileIdentity.capture(at: url3)

        // Also back with a live ProjectSession
        let storeRoot = try makeTemporaryVaultDirectory(prefix: "purlory-scrivenings-session-")
        defer { try? FileManager.default.removeItem(at: storeRoot) }
        let projectStore = ProjectStore(root: storeRoot)
        let session = ProjectSession(
            store: projectStore,
            defaults: try XCTUnwrap(UserDefaults(suiteName: "test.scrivenings.\(UUID().uuidString)"))
        )
        try await session.saveAndActivate(project)

        let controller = ScriveningsController()
        controller.load(
            scope: ScriveningsScope(kind: .allManuscripts, title: "Three Scene Novel"),
            project: project,
            navigation: nil
        )

        // Edit ONLY scene 2
        let updatedBody2 = "Second scene revised in Scrivenings.\n"
        controller.noteSceneEdited(
            sceneID: scene2.id,
            source: DocumentSource(updatedBody2),
            session: session
        )

        XCTAssertEqual(controller.dirtySceneIDs, [scene2.id])
        XCTAssertEqual(session.document(scene1.id)?.body, scene1.body)
        XCTAssertEqual(session.document(scene2.id)?.body, updatedBody2)
        XCTAssertEqual(session.document(scene3.id)?.body, scene3.body)

        // Persist dirty scenes to VaultV2Store
        let savedIDs = try await controller.saveDirtyScenes(to: vault) { id in
            session.document(id)?.body
        }
        XCTAssertEqual(savedIDs, [scene2.id])
        XCTAssertTrue(controller.dirtySceneIDs.isEmpty)

        // Verify disk: ONLY scene 2 changed; scenes 1 and 3 keep exact bytes, hashes, inodes, and mtimes!
        let afterBytes1 = try Data(contentsOf: url1)
        let afterBytes2 = try Data(contentsOf: url2)
        let afterBytes3 = try Data(contentsOf: url3)
        let afterStat1 = try VaultV2FileIdentity.capture(at: url1)
        let afterStat3 = try VaultV2FileIdentity.capture(at: url3)

        XCTAssertEqual(afterBytes1, beforeBytes1)
        XCTAssertEqual(afterBytes2, Data(updatedBody2.utf8))
        XCTAssertEqual(afterBytes3, beforeBytes3)
        XCTAssertEqual(afterStat1, beforeStat1, "Scene 1 file identity/mtime must remain completely untouched")
        XCTAssertEqual(afterStat3, beforeStat3, "Scene 3 file identity/mtime must remain completely untouched")

        let afterManifest = try await vault.manifest()
        XCTAssertEqual(afterManifest.documents.first { $0.id == scene1.id }?.contentHash, entry1.contentHash)
        XCTAssertNotEqual(afterManifest.documents.first { $0.id == scene2.id }?.contentHash, entry2.contentHash)
        XCTAssertEqual(afterManifest.documents.first { $0.id == scene3.id }?.contentHash, entry3.contentHash)
    }

    // MARK: - 4. Cross-Scene Up/Down Arrow Navigation & Hangul IME Guard

    func testCrossSceneArrowNavigationAndHangulIMEGuard() throws {
        let scene1 = WritingDocument(
            id: WritingDocumentID(),
            title: "Scene 1",
            body: "Line 1A\nLine 1B",
            kind: .manuscript
        )
        let scene2 = WritingDocument(
            id: WritingDocumentID(),
            title: "Scene 2",
            body: "Line 2A\nLine 2B",
            kind: .manuscript
        )
        let project = WritingProject(
            id: WritingProjectID(),
            title: "Nav Novel",
            mode: .fiction,
            documents: [scene1, scene2]
        )

        let controller = ScriveningsController()
        controller.load(
            scope: ScriveningsScope(kind: .allManuscripts, title: "Nav Novel"),
            project: project,
            navigation: nil,
            availableWidth: 680
        )

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 600),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        defer { window.orderOut(nil) }

        let streamView = ScriveningsScrollView(controller: controller)
        streamView.frame = NSRect(x: 0, y: 0, width: 720, height: 600)
        streamView.bodyProvider = { id in
            project.documents.first(where: { $0.id == id })?.body ?? ""
        }
        window.contentView = streamView
        streamView.reloadStream()
        window.layoutIfNeeded()

        let host1 = try XCTUnwrap(streamView.materializedHosts[scene1.id])
        let host2 = try XCTUnwrap(streamView.materializedHosts[scene2.id])

        // Focus scene 1, put caret on line 1 (NOT last line) -> Down must NOT cross to scene 2.
        XCTAssertTrue(window.makeFirstResponder(host1.textView))
        host1.textView.setSelectedRange(NSRange(location: 2, length: 0))
        XCTAssertTrue(host1.textView.scriveningsIsCaretOnFirstVisualLine())
        XCTAssertFalse(host1.textView.scriveningsIsCaretOnLastVisualLine())
        let midDownHandled = host1.textView.delegate?.textView?(
            host1.textView,
            doCommandBy: #selector(NSStandardKeyBindingResponding.moveDown(_:))
        ) ?? false
        XCTAssertFalse(midDownHandled, "Down arrow on non-last line must stay within scene 1")
        XCTAssertTrue(window.firstResponder === host1.textView)

        // Move caret to last line of scene 1 -> Down arrow crosses cleanly to scene 2 first line.
        let endOfScene1 = (host1.textView.string as NSString).length
        host1.textView.setSelectedRange(NSRange(location: endOfScene1, length: 0))
        XCTAssertTrue(host1.textView.scriveningsIsCaretOnLastVisualLine())
        let crossDownHandled = host1.textView.delegate?.textView?(
            host1.textView,
            doCommandBy: #selector(NSStandardKeyBindingResponding.moveDown(_:))
        ) ?? false
        XCTAssertTrue(crossDownHandled, "Down arrow at last line of scene 1 must cross to scene 2")
        XCTAssertTrue(window.firstResponder === host2.textView, "Focus must move cleanly to scene 2")
        XCTAssertEqual(controller.focusedSceneID, scene2.id)
        XCTAssertTrue(
            host2.textView.scriveningsIsCaretOnFirstVisualLine(),
            "Caret must land on first visual line of scene 2"
        )

        // Hangul IME Guard: while hasMarkedText() is true on scene 2's first line, pressing Up must NOT cross scenes!
        host2.textView.setSelectedRange(NSRange(location: 0, length: 0))
        host2.textView.setMarkedText(
            "가",
            selectedRange: NSRange(location: 1, length: 0),
            replacementRange: NSRange(location: 0, length: 0)
        )
        XCTAssertTrue(host2.textView.hasMarkedText())
        let imeUpHandled = host2.textView.delegate?.textView?(
            host2.textView,
            doCommandBy: #selector(NSStandardKeyBindingResponding.moveUp(_:))
        ) ?? false
        XCTAssertFalse(imeUpHandled, "Hangul IME marked text MUST block cross-scene Up arrow jump")
        XCTAssertTrue(window.firstResponder === host2.textView, "Focus must remain on scene 2 during IME composition")
        host2.textView.unmarkText()

        // After committing IME, Up arrow at first visual line of scene 2 crosses cleanly back to scene 1 last line.
        host2.textView.setSelectedRange(NSRange(location: 0, length: 0))
        let crossUpHandled = host2.textView.delegate?.textView?(
            host2.textView,
            doCommandBy: #selector(NSStandardKeyBindingResponding.moveUp(_:))
        ) ?? false
        XCTAssertTrue(crossUpHandled, "Up arrow at first line of scene 2 must cross to scene 1")
        XCTAssertTrue(window.firstResponder === host1.textView, "Focus must return to scene 1")
        XCTAssertEqual(controller.focusedSceneID, scene1.id)
        XCTAssertTrue(
            host1.textView.scriveningsIsCaretOnLastVisualLine(),
            "Caret must land on last visual line of scene 1"
        )
    }

    // MARK: - 5. Cursor-Bounded Ghost Context (Strict No-Future-Knowledge & IME Guard)

    func testCursorBoundedGhostContextExcludesFutureTextAndFutureScenes() throws {
        let scene1 = WritingDocument(
            id: WritingDocumentID(),
            title: "Scene 1",
            body: "PRIOR_SCENE_FACT: Mina carried a brass compass.",
            kind: .manuscript
        )
        let scene2 = WritingDocument(
            id: WritingDocumentID(),
            title: "Scene 2",
            body: "CURRENT_BEFORE_CURSOR: She stepped into the hallway. FUTURE_AFTER_CURSOR_SECRET: The traitor was Jisu.",
            kind: .manuscript
        )
        let scene3 = WritingDocument(
            id: WritingDocumentID(),
            title: "Scene 3",
            body: "FUTURE_SCENE_SECRET: The tower collapsed at midnight.",
            kind: .manuscript
        )
        let project = WritingProject(
            id: WritingProjectID(),
            title: "Mystery Novel",
            mode: .fiction,
            documents: [scene1, scene2, scene3]
        )

        let controller = ScriveningsController()
        controller.load(
            scope: ScriveningsScope(kind: .allManuscripts, title: "Mystery Novel"),
            project: project,
            navigation: nil
        )

        let cursorMarker = "CURRENT_BEFORE_CURSOR: She stepped into the hallway."
        let caretUTF16 = (cursorMarker as NSString).length

        let context = try XCTUnwrap(controller.cursorBoundedPrefix(
            for: scene2.id,
            caretUTF16: caretUTF16,
            characterLimit: 2000,
            bodyProvider: { id in project.documents.first(where: { $0.id == id })?.body ?? "" }
        ))

        XCTAssertEqual(context.activeSceneID, scene2.id)
        XCTAssertEqual(context.activeSceneIndex, 1)
        XCTAssertEqual(context.localCaretUTF16, caretUTF16)
        XCTAssertEqual(context.includedSceneIDs, [scene1.id, scene2.id])
        XCTAssertTrue(
            context.prefix.contains("PRIOR_SCENE_FACT"),
            "Prior scene context should be available before cursor"
        )
        XCTAssertTrue(
            context.prefix.contains("CURRENT_BEFORE_CURSOR"),
            "Current scene prefix before cursor must be included"
        )
        XCTAssertFalse(
            context.prefix.contains("FUTURE_AFTER_CURSOR_SECRET"),
            "Text after cursor in active scene MUST be excluded"
        )
        XCTAssertFalse(
            context.prefix.contains("FUTURE_SCENE_SECRET"),
            "Future scenes (k+1...) MUST be strictly excluded"
        )

        // Verify Hangul IME guard blocks Ghost forwarding completely during marked text.
        let completion =
            CompletionController(
                settings: CompletionSettings(
                    defaults: try XCTUnwrap(UserDefaults(suiteName: "test.scrivenings.ghost.\(UUID().uuidString)"))
                )
            )
        completion.settings.setCompletionEnabled(true)

        let streamView = ScriveningsScrollView(controller: controller)
        streamView.frame = NSRect(x: 0, y: 0, width: 720, height: 600)
        streamView.completionController = completion
        streamView.bodyProvider = { id in project.documents.first(where: { $0.id == id })?.body ?? "" }
        streamView.reloadStream()

        let host2 = try XCTUnwrap(streamView.materializedHosts[scene2.id])
        host2.textView.setSelectedRange(NSRange(location: caretUTF16, length: 0))
        host2.textView.setMarkedText(
            "하",
            selectedRange: NSRange(location: 1, length: 0),
            replacementRange: NSRange(location: caretUTF16, length: 0)
        )
        XCTAssertTrue(host2.textView.hasMarkedText())
        XCTAssertFalse(
            streamView.forwardGhostEditIfAllowed(for: scene2.id, textView: host2.textView),
            "Ghost completion MUST NOT trigger while Hangul IME hasMarkedText() is true"
        )
        host2.textView.unmarkText()
    }

    // MARK: - 6. Per-Scene Undo/Redo Isolation Across Consecutive Scenes

    func testPerSceneUndoRedoIsolationAcrossConsecutiveScenes() throws {
        let scene1 = WritingDocument(id: WritingDocumentID(), title: "Scene 1", body: "Alpha", kind: .manuscript)
        let scene2 = WritingDocument(id: WritingDocumentID(), title: "Scene 2", body: "Beta", kind: .manuscript)
        let project = WritingProject(
            id: WritingProjectID(),
            title: "Undo Novel",
            mode: .fiction,
            documents: [scene1, scene2]
        )

        let controller = ScriveningsController()
        controller.load(
            scope: ScriveningsScope(kind: .allManuscripts, title: "Undo Novel"),
            project: project,
            navigation: nil,
            availableWidth: 680
        )

        let streamView = ScriveningsScrollView(controller: controller)
        streamView.frame = NSRect(x: 0, y: 0, width: 680, height: 600)
        streamView.bodyProvider = { id in project.documents.first(where: { $0.id == id })?.body ?? "" }
        streamView.reloadStream()

        let host1 = try XCTUnwrap(streamView.materializedHosts[scene1.id])
        let host2 = try XCTUnwrap(streamView.materializedHosts[scene2.id])

        // Strict TextKit 1 storage & UndoManager isolation.
        XCTAssertFalse(
            host1.textView.textStorage === host2.textView.textStorage,
            "Each scene MUST own an isolated NSTextStorage"
        )
        XCTAssertFalse(
            host1.textView.undoManager === host2.textView.undoManager,
            "Each scene MUST own an isolated UndoManager"
        )

        // Edit scene 1, then edit scene 2.
        host1.textView.breakUndoCoalescing()
        host1.textView.insertText(
            " one",
            replacementRange: NSRange(location: (host1.textView.string as NSString).length, length: 0)
        )
        host1.textView.breakUndoCoalescing()
        XCTAssertEqual(host1.textView.serialize(), "Alpha one")

        host2.textView.breakUndoCoalescing()
        host2.textView.insertText(
            " two",
            replacementRange: NSRange(location: (host2.textView.string as NSString).length, length: 0)
        )
        host2.textView.breakUndoCoalescing()
        XCTAssertEqual(host2.textView.serialize(), "Beta two")

        // Undo in scene 2 must ONLY revert scene 2; scene 1 must stay "Alpha one".
        host2.textView.undo(nil as Any?)
        XCTAssertEqual(host2.textView.serialize(), "Beta")
        XCTAssertEqual(host1.textView.serialize(), "Alpha one", "Undoing scene 2 must never corrupt scene 1")

        // Redo in scene 2 restores scene 2 without affecting scene 1.
        host2.textView.redo(nil as Any?)
        XCTAssertEqual(host2.textView.serialize(), "Beta two")
        XCTAssertEqual(host1.textView.serialize(), "Alpha one")

        // Undo in scene 1 must ONLY revert scene 1; scene 2 stays "Beta two".
        host1.textView.undo(nil as Any?)
        XCTAssertEqual(host1.textView.serialize(), "Alpha")
        XCTAssertEqual(host2.textView.serialize(), "Beta two", "Undoing scene 1 must never corrupt scene 2")
    }

    // MARK: - 7. Docked Layout Integration & Opaque Single-Material Surface

    func testScriveningsIntegratesWithDockedLayoutAndPreservesSingleDocumentMode() throws {
        let doc1 = WritingDocument(id: WritingDocumentID(), title: "Ch 1", body: "One", kind: .manuscript)
        let doc2 = WritingDocument(id: WritingDocumentID(), title: "Ch 2", body: "Two", kind: .manuscript)
        let project = WritingProject(
            id: WritingProjectID(),
            title: "Docked Novel",
            mode: .fiction,
            documents: [doc1, doc2]
        )

        let suite = try XCTUnwrap(UserDefaults(suiteName: "test.scrivenings.layout.\(UUID().uuidString)"))
        let spatial = SpatialWorkspaceController(defaults: suite)
        spatial.configure(project: project, selected: doc1.id, defaults: suite)

        XCTAssertNil(spatial.scriveningsScope)
        XCTAssertFalse(spatial.layout.contains(.scrivenings))

        // Open Scrivenings mode -> docks flush with 0pt gap and 1pt hairline divider against navigator.
        spatial.openScrivenings(documents: [doc1.id, doc2.id], title: "Part 1")
        XCTAssertEqual(spatial.scriveningsScope?.title, "Part 1")
        XCTAssertTrue(spatial.layout.contains(.scrivenings))

        let geom = SpatialWorkspaceGeometry(layout: spatial.layout, viewport: CGSize(width: 1200, height: 700))
        let navRect = try XCTUnwrap(geom.tiles[.navigator])
        let scriveningsRect = try XCTUnwrap(geom.tiles[.scrivenings])
        XCTAssertEqual(scriveningsRect.minX, navRect.maxX + SpatialWorkspaceGeometry.columnGap, accuracy: 0.01)
        XCTAssertEqual(scriveningsRect.maxX, 1200, accuracy: 0.01)
        XCTAssertEqual(scriveningsRect.height, 700, accuracy: 0.01)

        // Closing Scrivenings returns cleanly to single-document mode.
        spatial.closeScrivenings(activating: doc2.id)
        XCTAssertNil(spatial.scriveningsScope)
        XCTAssertFalse(spatial.layout.contains(.scrivenings))
        XCTAssertTrue(spatial.layout.contains(.document(doc2.id)))
    }

    // MARK: - 8. Auto-Sizing Growth, On-Demand Boundary Materialization, Ghost Accept & Opaque Themes

    func testAutoSizingGrowthPushesSubsequentSceneWithoutOverlapAndThemeStaysOpaque() throws {
        let scene1 = WritingDocument(id: WritingDocumentID(), title: "Scene 1", body: "Short line.", kind: .manuscript)
        let scene2 = WritingDocument(
            id: WritingDocumentID(),
            title: "Scene 2",
            body: "Following scene.",
            kind: .manuscript
        )
        let project = WritingProject(
            id: WritingProjectID(),
            title: "Grow Novel",
            mode: .fiction,
            documents: [scene1, scene2]
        )

        let controller = ScriveningsController(prefetchSceneCount: 1)
        controller.load(
            scope: ScriveningsScope(kind: .allManuscripts, title: "Grow Novel"),
            project: project,
            navigation: nil,
            availableWidth: 680
        )

        let streamView = ScriveningsScrollView(controller: controller)
        streamView.frame = NSRect(x: 0, y: 0, width: 680, height: 600)
        streamView.bodyProvider = { id in project.documents.first(where: { $0.id == id })?.body ?? "" }
        streamView.reloadStream()

        let host1 = try XCTUnwrap(streamView.materializedHosts[scene1.id])
        let host2 = try XCTUnwrap(streamView.materializedHosts[scene2.id])
        let initialHost1Height = host1.frame.height
        let initialHost2MinY = host2.frame.minY
        XCTAssertGreaterThanOrEqual(initialHost2MinY, host1.frame.maxY)

        // Insert 6 new lines into scene 1 -> host1 auto-grows and pushes host2 down with zero overlap.
        let insertion = "\nLine 2\nLine 3\nLine 4\nLine 5\nLine 6\nLine 7"
        let endLoc = (host1.textView.string as NSString).length
        host1.textView.insertText(insertion, replacementRange: NSRange(location: endLoc, length: 0))

        XCTAssertGreaterThan(
            host1.frame.height,
            initialHost1Height + 60,
            "Auto-sizing host must grow vertically with added lines"
        )
        XCTAssertGreaterThan(host2.frame.minY, initialHost2MinY + 60, "Subsequent scene must shift downward cleanly")
        XCTAssertGreaterThanOrEqual(host2.frame.minY, host1.frame.maxY, "Stacked scenes must never overlap")

        // Verify opaque surface & zero stacked glass across all curated themes (light/dark + Increase Contrast).
        for preset in PurloryThemePreset.allCases {
            for scheme in [ColorScheme.light, .dark] {
                let theme = PurloryTheme.of(scheme, preset: preset)
                streamView.theme = theme
                streamView.increaseContrast = true
                XCTAssertEqual(streamView.backgroundColor.alphaComponent, 1.0, accuracy: 0.001)
                XCTAssertEqual(host1.layer?.backgroundColor?.alpha ?? -1, 1.0, accuracy: 0.001)
                XCTAssertEqual(host1.layer?.cornerRadius, 0)
            }
        }
    }

    func testGhostTabRightArrowEscAndOnDemandBoundaryMaterialization() throws {
        let scene1 = WritingDocument(
            id: WritingDocumentID(),
            title: "Scene 1",
            body: "Start line\n" + String(repeating: "Filler\n", count: 16) + "Last line",
            kind: .manuscript
        )
        let scene2 = WritingDocument(
            id: WritingDocumentID(),
            title: "Scene 2",
            body: "Next scene opening",
            kind: .manuscript
        )
        let project = WritingProject(
            id: WritingProjectID(),
            title: "Ghost Novel",
            mode: .fiction,
            documents: [scene1, scene2]
        )

        let controller = ScriveningsController(prefetchSceneCount: 0)
        controller.load(
            scope: ScriveningsScope(kind: .allManuscripts, title: "Ghost Novel"),
            project: project,
            navigation: nil,
            availableWidth: 680
        )

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 680, height: 220),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        defer { window.orderOut(nil) }

        let completion = CompletionController(
            settings: CompletionSettings(
                defaults: try XCTUnwrap(UserDefaults(suiteName: "test.scrivenings.accept.\(UUID().uuidString)"))
            )
        )
        let streamView = ScriveningsScrollView(controller: controller)
        streamView.frame = NSRect(x: 0, y: 0, width: 680, height: 220)
        streamView.completionController = completion
        streamView.bodyProvider = { id in project.documents.first(where: { $0.id == id })?.body ?? "" }
        window.contentView = streamView
        streamView.reloadStream()

        // Scene 2 is off-screen with prefetchSceneCount == 0, so it starts virtualized (not materialized).
        let host1 = try XCTUnwrap(streamView.materializedHosts[scene1.id])
        XCTAssertNil(
            streamView.materializedHosts[scene2.id],
            "Off-screen scene 2 should start virtualized with prefetch == 0"
        )

        // Activate scene 1, publish a Ghost suggestion, test right-arrow partial accept + Esc dismiss.
        XCTAssertTrue(window.makeFirstResponder(host1.textView))
        let endLoc = (host1.textView.string as NSString).length
        host1.textView.setSelectedRange(NSRange(location: endLoc, length: 0))
        completion.publishCompletion(
            CompletionEngine.Completion(
                text: " softly fading",
                timeToFirstChunk: 0.005,
                totalTime: 0.01,
                promptTokensPerSecond: nil,
                generationTokensPerSecond: nil,
                stoppedAtSentenceBoundary: false,
                promptTokenCount: 10,
                reusedPromptTokens: 0
            ),
            caretLocation: endLoc,
            mode: "fast"
        )
        XCTAssertEqual(host1.textView.ghostText, " softly fading")

        let partialHandled = host1.textView.delegate?.textView?(
            host1.textView,
            doCommandBy: #selector(NSStandardKeyBindingResponding.moveRight(_:))
        ) ?? false
        XCTAssertTrue(partialHandled)
        XCTAssertTrue(host1.textView.string.hasSuffix(" softly"))
        XCTAssertEqual(host1.textView.ghostText, " fading")

        let escHandled = host1.textView.delegate?.textView?(
            host1.textView,
            doCommandBy: #selector(NSStandardKeyBindingResponding.cancelOperation(_:))
        ) ?? false
        XCTAssertTrue(escHandled)
        XCTAssertNil(host1.textView.ghostText)

        // Verify Tab full accept inserts remaining ghost suggestion on focused scene only.
        let tabLoc = (host1.textView.string as NSString).length
        host1.textView.setSelectedRange(NSRange(location: tabLoc, length: 0))
        completion.publishCompletion(
            CompletionEngine.Completion(
                text: " away.",
                timeToFirstChunk: 0.005,
                totalTime: 0.01,
                promptTokensPerSecond: nil,
                generationTokensPerSecond: nil,
                stoppedAtSentenceBoundary: true,
                promptTokenCount: 10,
                reusedPromptTokens: 0
            ),
            caretLocation: tabLoc,
            mode: "fast"
        )
        let tabHandled = host1.textView.delegate?.textView?(
            host1.textView,
            doCommandBy: #selector(NSStandardKeyBindingResponding.insertTab(_:))
        ) ?? false
        XCTAssertTrue(tabHandled)
        XCTAssertTrue(host1.textView.string.hasSuffix(" softly away."))
        XCTAssertNil(host1.textView.ghostText)

        // Pressing Down at the last line of scene 1 materializes scene 2 on demand and moves focus cleanly.
        let updatedEnd = (host1.textView.string as NSString).length
        host1.textView.setSelectedRange(NSRange(location: updatedEnd, length: 0))
        let jumped = host1.textView.delegate?.textView?(
            host1.textView,
            doCommandBy: #selector(NSStandardKeyBindingResponding.moveDown(_:))
        ) ?? false
        XCTAssertTrue(jumped)
        let host2 = try XCTUnwrap(
            streamView.materializedHosts[scene2.id],
            "Boundary jump must materialize adjacent scene on demand"
        )
        XCTAssertTrue(window.firstResponder === host2.textView)
        XCTAssertEqual(controller.focusedSceneID, scene2.id)
    }

    // MARK: - 9. O(1) DocumentSource Version Caching & Post-Autosave Dehydration

    func testLoadUsesO1DocumentSourceVersionCacheAndAvoidsRehashingUnchangedScenes() async throws {
        let documents = (0 ..< 40).map { index in
            WritingDocument(
                id: WritingDocumentID(),
                title: "Scene \(index + 1)",
                body: "Scene \(index) prose body for O(1) reload digest check.",
                kind: .manuscript
            )
        }
        var project = WritingProject(
            id: WritingProjectID(),
            title: "Performance Novel",
            mode: .fiction,
            documents: documents
        )

        let storeRoot = try makeTemporaryVaultDirectory(prefix: "purlory-scrivenings-perf-")
        defer { try? FileManager.default.removeItem(at: storeRoot) }
        let session = ProjectSession(
            store: ProjectStore(root: storeRoot),
            defaults: try XCTUnwrap(UserDefaults(suiteName: "test.scrivenings.perf.\(UUID().uuidString)"))
        )
        try await session.saveAndActivate(project)

        let scope = ScriveningsScope(kind: .allManuscripts, title: "Performance Novel")
        let controller = ScriveningsController()
        let activeProject = try XCTUnwrap(session.activeProject)
        controller.load(scope: scope, project: activeProject, navigation: nil, availableWidth: 760)
        XCTAssertEqual(controller.digestComputationCount, 40, "Initial load hashes each scene once")

        // Reloading with identical DocumentSource versions must perform zero SHA-256 computations.
        controller.load(scope: scope, project: activeProject, navigation: nil, availableWidth: 760)
        XCTAssertEqual(controller.digestComputationCount, 40, "Unchanged reload must skip SHA-256 in O(1)")

        // Typing into scene 5 via noteSceneEdited avoids synchronous SHA-256 on keystrokes; the immediate SwiftUI load
        // cycle also hashes zero scenes.
        let scene5ID = documents[5].id
        let editedSource = DocumentSource("Scene 5 typed revision.")
        controller.noteSceneEdited(sceneID: scene5ID, source: editedSource, session: session)
        XCTAssertEqual(
            controller.digestComputationCount,
            40,
            "Single-scene keystroke edit must perform zero synchronous SHA-256 computations"
        )

        let updatedProject = try XCTUnwrap(session.activeProject)
        controller.load(scope: scope, project: updatedProject, navigation: nil, availableWidth: 760)
        XCTAssertEqual(
            controller.digestComputationCount,
            40,
            "Immediate load after noteSceneEdited must reuse cached DocumentSource version with zero re-hashing"
        )

        // External edit to a single scene in project hashes ONLY that 1 changed scene, never the other 39.
        project = updatedProject
        project.documents[12].body = "Scene 12 external revision."
        controller.load(scope: scope, project: project, navigation: nil, availableWidth: 760)
        XCTAssertEqual(controller.digestComputationCount, 41, "External edit to 1 scene must rehash only that 1 scene")
    }

    func testDirtyEditedSceneStaysPinnedUntilAutosaveCleanThenDehydratesOffScreen() async throws {
        let documents = (0 ..< 30).map { index in
            WritingDocument(
                id: WritingDocumentID(),
                title: "Scene \(index + 1)",
                body: String(repeating: "Scene \(index) narrative line.\n", count: 8),
                kind: .manuscript
            )
        }
        let project = WritingProject(
            id: WritingProjectID(),
            title: "Autosave Dehydration Novel",
            mode: .fiction,
            documents: documents
        )

        let storeRoot = try makeTemporaryVaultDirectory(prefix: "purlory-scrivenings-autosave-")
        defer { try? FileManager.default.removeItem(at: storeRoot) }
        let session = ProjectSession(
            store: ProjectStore(root: storeRoot),
            defaults: try XCTUnwrap(UserDefaults(suiteName: "test.scrivenings.autosave.\(UUID().uuidString)")),
            autosaveDelay: .seconds(30)
        )
        try await session.saveAndActivate(project)

        let controller = ScriveningsController(prefetchSceneCount: 1)
        let activeProject = try XCTUnwrap(session.activeProject)
        controller.load(
            scope: ScriveningsScope(kind: .allManuscripts, title: "Autosave Dehydration Novel"),
            project: activeProject,
            navigation: nil,
            availableWidth: 720
        )

        let streamView = ScriveningsScrollView(controller: controller)
        streamView.frame = NSRect(x: 0, y: 0, width: 720, height: 500)
        streamView.projectSession = session
        streamView.bodyProvider = { id in session.document(id)?.body ?? "" }
        streamView.reloadStream()

        // Edit scene 0 -> marks scene 0 dirty and session savePhase == .dirty.
        let scene0ID = documents[0].id
        let scene25ID = documents[25].id
        XCTAssertNotNil(streamView.materializedHosts[scene0ID])
        controller.noteSceneEdited(
            sceneID: scene0ID,
            source: DocumentSource("Scene 0 unsaved draft.\n"),
            session: session
        )
        XCTAssertTrue(controller.dirtySceneIDs.contains(scene0ID))
        XCTAssertEqual(session.savePhase, .dirty)

        // Move focus away to scene 25 and scroll far away from scene 0.
        controller.setFocusedScene(scene25ID)
        let scene25Frame = try XCTUnwrap(controller.slotFrame(for: scene25ID))
        streamView.scrollToOffset(scene25Frame.minY)
        streamView.syncSessionSavePhase(session.savePhase)
        streamView.reconcileVisibleHosts()

        // While session has not saved yet, scene 0 MUST stay pinned (materialized).
        XCTAssertNotNil(
            streamView.materializedHosts[scene0ID],
            "Unsaved dirty scene must remain pinned while savePhase is dirty"
        )
        XCTAssertNotNil(streamView.materializedHosts[scene25ID])

        // Flush ProjectSession autosave -> savePhase becomes .saved -> syncSessionSavePhase clears dirtySceneIDs and
        // dehydrates scene 0.
        try await session.flush()
        XCTAssertEqual(session.savePhase, .saved)
        streamView.syncSessionSavePhase(session.savePhase)

        XCTAssertTrue(controller.dirtySceneIDs.isEmpty, "Completed ProjectSession save must clear dirtySceneIDs")
        XCTAssertEqual(controller.slot(for: scene0ID)?.isDirty, false)
        XCTAssertNil(
            streamView.materializedHosts[scene0ID],
            "Off-screen edited scene must dehydrate cleanly once autosave completes"
        )
        XCTAssertNotNil(streamView.materializedHosts[scene25ID], "Focused visible scene must remain materialized")

        // When backed by VaultV2Store directly, ProjectSession .saved must NOT prematurely clear dirtySceneIDs.
        let vaultRoot = try makeTemporaryVaultDirectory(prefix: "purlory-scrivenings-vaultpin-")
        defer { try? FileManager.default.removeItem(at: vaultRoot) }
        streamView.vaultStore = VaultV2Store(vaultRoot: vaultRoot)
        controller.noteSceneEdited(
            sceneID: scene25ID,
            source: DocumentSource("Scene 25 vault dirty.\n"),
            session: nil
        )
        streamView.syncSessionSavePhase(.saved)
        XCTAssertTrue(
            controller.dirtySceneIDs.contains(scene25ID),
            "VaultV2-backed streams must retain dirtySceneIDs until saveDirtyScenes(to:) persists them"
        )
        controller.markClean([scene25ID])
        XCTAssertTrue(controller.dirtySceneIDs.isEmpty)
    }

    // MARK: - Helpers

    private func makeTemporaryVaultDirectory(prefix: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(prefix + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
