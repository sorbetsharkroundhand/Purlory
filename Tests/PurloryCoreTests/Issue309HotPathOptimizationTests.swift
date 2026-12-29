import AppKit
import Combine
import Foundation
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
final class Issue309HotPathOptimizationTests: XCTestCase {
    private var tempDirs: [URL] = []
    private var windows: [NSWindow] = []

    override func tearDown() async throws {
        for window in windows {
            window.contentView = nil
            window.close()
        }
        windows.removeAll()
        for dir in tempDirs {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirs.removeAll()
        try await super.tearDown()
    }

    private func makeTempDir(_ label: String = #function) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purlory-309-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirs.append(dir)
        return dir.standardizedFileURL.resolvingSymlinksInPath()
    }

    private func makeHostedBlockTextView(markdown: String)
        -> (window: NSWindow, scrollView: NSScrollView, editor: BlockTextView) {
        let storage = NSTextStorage()
        let layoutManager = PurloryLayoutManager()
        layoutManager.allowsNonContiguousLayout = true
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: 660, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)

        let editor = BlockTextView(frame: NSRect(x: 0, y: 0, width: 760, height: 600), textContainer: container)
        storage.delegate = editor
        editor.allowsUndo = true
        editor.isEditable = true
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.textContainerInset = NSSize(width: 48, height: 40)

        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 760, height: 600))
        scrollView.documentView = editor
        scrollView.hasVerticalScroller = true

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = scrollView
        window.makeFirstResponder(editor)
        windows.append(window)

        editor.load(markdown: markdown)
        return (window, scrollView, editor)
    }

    // MARK: - 1. [P0] SavePhase Observation Isolation & Incremental Vault v2 Mirroring

    func testSavePhaseTransitionsDoNotReevaluateWorkspaceSurfaceBodyOrPouch() async throws {
        let h = try await FramedWorkspaceHarness(mode: .fiction, autosaveDelay: .seconds(3600))
        defer { h.close() }

        h.window.makeKeyAndOrderFront(nil)
        let editor = try await h.editor()
        h.window.makeFirstResponder(editor)
        h.requests.pouch?.showTools(.overview)
        await h.layout()

        func findPouchView(_ view: NSView) -> WorkspacePouchView? {
            if let pouchView = view as? WorkspacePouchView { return pouchView }
            return view.subviews.lazy.compactMap(findPouchView).first
        }
        let pouchContent = try XCTUnwrap(
            findPouchView(h.host) ?? (h.requests.pouch?.panel?.contentView as? WorkspacePouchView)
        )
        XCTAssertTrue(pouchContent.toolsExpanded)
        let toolsUpdatesBefore = pouchContent.toolsHostUpdateCount

        // Trigger .saved -> .dirty -> .saving -> .saved via real session mutations + flush.
        let docID = try XCTUnwrap(h.fixture.session.selectedDocumentID)
        let projectID = try XCTUnwrap(h.fixture.session.activeProject?.id)
        let key = ProjectDocumentKey(projectID: projectID, documentID: docID)
        h.fixture.session.updateDocumentSource(
            DocumentSource("First edit triggering dirty savePhase.\n"),
            for: key,
            activationEpoch: h.fixture.session.activationEpoch
        )
        XCTAssertEqual(h.fixture.session.savePhase, .dirty)
        await h.layout()

        try await h.fixture.session.flush()
        XCTAssertEqual(h.fixture.session.savePhase, .saved)
        await h.layout()

        XCTAssertEqual(
            pouchContent.toolsHostUpdateCount,
            toolsUpdatesBefore,
            "ProjectSession.savePhase transitions (.saved -> .dirty -> .saving -> .saved) must not re-evaluate WorkspaceSurface.body or WorkspacePouchBridge"
        )
    }

    func testVaultV2SaveAndIncrementalUpdateAvoidReadingUnchangedMarkdownFiles() async throws {
        let root = try makeTempDir("vault-reads")
        let countingFS = CountingProjectFileSystem()
        let store = VaultV2Store(vaultRoot: root, fileSystem: countingFS)

        let docs = (0 ..< 8).map { i in
            WritingDocument(
                id: WritingDocumentID(),
                title: "Chapter \(i + 1)",
                body: "# Chapter \(i + 1)\n\n" + String(repeating: "Original prose line.\n", count: 20),
                kind: .manuscript
            )
        }
        var project = WritingProject(
            id: WritingProjectID(),
            title: "Incremental Vault Novel",
            mode: .fiction,
            documents: docs
        )
        let initialManifest = try await store.save(project)
        XCTAssertEqual(initialManifest.documents.count, 8)

        // 1. Single-document updateDocument(id:body:) must NOT read any of the other 7 unchanged .md files.
        countingFS.reset()
        let updatedBody0 = "# Chapter 1\n\nRevised opening paragraph.\n"
        let entry0 = try await store.updateDocument(id: docs[0].id, body: updatedBody0)
        XCTAssertEqual(entry0.contentHash, ProjectDigest.hash(Data(updatedBody0.utf8)))

        let readMDNamesAfterUpdate = countingFS.readMarkdownBasenames()
        let unchangedAfterUpdate = readMDNamesAfterUpdate.filter { $0 != "Chapter 1.md" }
        XCTAssertTrue(
            unchangedAfterUpdate.isEmpty,
            "VaultV2Store.updateDocument(id:body:) must not read unchanged sibling .md files, but read: \(unchangedAfterUpdate)"
        )

        // 2. Full store.save(project) when only Chapter 2 changed must skip reading unchanged Chapter 3..8.
        project.documents[0].body = updatedBody0
        project.documents[1].body = "# Chapter 2\n\nRevised second chapter.\n"
        countingFS.reset()
        _ = try await store.save(project)

        let readMDNamesAfterSave = countingFS.readMarkdownBasenames()
        let unchangedAfterSave = readMDNamesAfterSave.filter { $0 != "Chapter 2.md" }
        XCTAssertTrue(
            unchangedAfterSave.isEmpty,
            "VaultV2Store.save() must skip reading unchanged .md files with matching contentHash & lstat fileIdentity, but read: \(unchangedAfterSave)"
        )

        // Strict integrity round-trip still matches byte-for-byte.
        let strictLoaded = try await store.loadStrict()
        XCTAssertEqual(strictLoaded, project)
    }

    func testVaultWorkspaceRuntimeMirrorsOnlyDirtyDocumentsAndFallsBackOnMetadataChange() async throws {
        let root = try makeTempDir("vault-runtime-mirror")
        let location = PurloryStorageLocation(rootDirectory: root)
        let v1Store = ProjectStore(root: location.projectsDirectory)
        let suite = "purlory-309-mirror-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let session = ProjectSession(store: v1Store, defaults: defaults, autosaveDelay: .seconds(3600))
        let docs = (0 ..< 5).map { i in
            WritingDocument(
                id: WritingDocumentID(),
                title: "Scene \(i + 1)",
                body: "Body \(i + 1) initial.\n",
                kind: .manuscript
            )
        }
        let project = WritingProject(
            id: WritingProjectID(),
            title: "Mirror Novel",
            mode: .fiction,
            documents: docs
        )
        try await session.saveAndActivate(project)

        let runtime = VaultWorkspaceRuntime(storageLocation: location)
        defer { runtime.detach() }
        let vaultDest = location.vaultsDirectory.appendingPathComponent("MirrorVault", isDirectory: true)
        let report = try await runtime.migrateActiveProjectToVaultV2(session: session, destinationURL: vaultDest)

        let untouchedURLs = (1 ..< 5).map { report.destinationURL.appendingPathComponent("Scene \($0 + 1).md") }
        let beforeIdentities = try untouchedURLs.map { try VaultV2FileIdentity.capture(at: $0) }

        // Body-only edit to Scene 1 -> session.saveNow() must take incremental updateDocument path via
        // VaultV2ProjectPersistence,
        // leaving Scene 2..5 untouched while mirrorSavedProjectIfAttached performs zero redundant disk writes.
        let key0 = ProjectDocumentKey(projectID: project.id, documentID: docs[0].id)
        let editedSource0 = try docs[0].source.replacing(NSRange(location: 0, length: 0), with: "Edited ")
        let fullBefore = runtime.fullMirrorCount
        let incrementalBefore = runtime.incrementalMirrorCount
        session.updateDocumentSource(editedSource0, for: key0, activationEpoch: session.activationEpoch)
        try await session.saveNow()

        XCTAssertEqual(
            runtime.incrementalMirrorCount,
            incrementalBefore + 1,
            "Body-only edit save must use incremental per-document VaultV2Store.updateDocument"
        )
        XCTAssertEqual(
            runtime.fullMirrorCount,
            fullBefore,
            "Body-only edit save must not invoke full VaultV2Store.save(project)"
        )
        await runtime.mirrorSavedProjectIfAttached(session: session)
        XCTAssertEqual(
            runtime.incrementalMirrorCount,
            incrementalBefore + 1,
            "mirrorSavedProjectIfAttached must be a no-op when VaultV2ProjectPersistence already committed"
        )
        XCTAssertEqual(
            runtime.fullMirrorCount,
            fullBefore,
            "mirrorSavedProjectIfAttached must not invoke duplicate VaultV2Store.save(project)"
        )
        let afterIdentities = try untouchedURLs.map { try VaultV2FileIdentity.capture(at: $0) }
        XCTAssertEqual(afterIdentities, beforeIdentities)
        XCTAssertEqual(
            try String(contentsOf: report.destinationURL.appendingPathComponent("Scene 1.md"), encoding: .utf8),
            "Edited Body 1 initial.\n"
        )

        // Structural/title change -> must fall back to full store.save(project).
        session.renameDocument(ProjectDocumentKey(projectID: project.id, documentID: docs[2].id), to: "Scene 3 Renamed")
        try await session.saveNow()
        XCTAssertEqual(
            runtime.fullMirrorCount,
            fullBefore + 1,
            "Title/structural metadata change must fall back to full VaultV2Store.save(project)"
        )
        await runtime.mirrorSavedProjectIfAttached(session: session)
        XCTAssertEqual(
            runtime.fullMirrorCount,
            fullBefore + 1,
            "mirrorSavedProjectIfAttached must not duplicate full VaultV2Store.save(project)"
        )
        XCTAssertTrue(FileManager.default
            .fileExists(atPath: report.destinationURL.appendingPathComponent("Scene 3 Renamed.md").path))
    }

    // MARK: - 2. [P0] Scrivenings Hot-Path Bottlenecks

    func testScriveningsNoteSceneEditedAvoidsRopeMaterializationAndCursorBoundedPrefixSkipsPriorBodies() throws {
        let documents = (0 ..< 20).map { idx in
            WritingDocument(
                id: WritingDocumentID(),
                title: "Scene \(idx + 1)",
                body: String(repeating: "Scene \(idx + 1) narrative prose line.\n", count: 80),
                kind: .manuscript
            )
        }
        let project = WritingProject(
            id: WritingProjectID(),
            title: "Scrivenings Perf",
            mode: .fiction,
            documents: documents
        )
        let controller = ScriveningsController()
        controller.load(
            scope: ScriveningsScope(kind: .allManuscripts, title: "Scrivenings Perf"),
            project: project,
            navigation: nil,
            availableWidth: 720
        )

        // 1. noteSceneEdited must use O(1) utf16Length & newlineCount without materializing chunked DocumentSource or
        // running SHA-256.
        let targetDoc = documents[10]
        let unmaterializedEdit = try targetDoc.source.replacing(NSRange(location: 0, length: 0), with: "추가\n")
        XCTAssertEqual(unmaterializedEdit.materializationCount, 0)
        let digestsBefore = controller.digestComputationCount

        controller.noteSceneEdited(sceneID: targetDoc.id, source: unmaterializedEdit, session: nil)

        XCTAssertEqual(
            unmaterializedEdit.materializationCount,
            0,
            "ScriveningsController.noteSceneEdited must not materialize DocumentSource.string on keystrokes"
        )
        XCTAssertEqual(
            controller.digestComputationCount,
            digestsBefore,
            "ScriveningsController.noteSceneEdited must not run synchronous SHA-256 on keystrokes"
        )
        XCTAssertEqual(controller.slot(for: targetDoc.id)?.utf16Length, unmaterializedEdit.utf16Length)
        XCTAssertEqual(controller.slot(for: targetDoc.id)?.newlineCount, unmaterializedEdit.newlineCount)

        // 2. cursorBoundedPrefix must sum slots[priorIndex].utf16Length without calling bodyProvider for all prior
        // scenes.
        let lastDoc = documents[19]
        var requestedIDs: [WritingDocumentID] = []
        let context = try XCTUnwrap(controller.cursorBoundedPrefix(
            for: lastDoc.id,
            caretUTF16: 1500,
            characterLimit: 500,
            bodyProvider: { id in
                requestedIDs.append(id)
                return documents.first(where: { $0.id == id })?.body ?? ""
            }
        ))
        XCTAssertEqual(
            requestedIDs,
            [lastDoc.id],
            "cursorBoundedPrefix must use cached slot utf16Length for streamCaretUTF16 instead of materializing all 19 prior scenes"
        )
        let expectedStreamCaret = controller.slots.prefix(19).reduce(0) { $0 + $1.utf16Length + 2 } + 1500
        XCTAssertEqual(context.streamCaretUTF16, expectedStreamCaret)

        // 3. forwardGhostEditIfAllowed must early-return when autocomplete is disabled without calling bodyProvider.
        let suite = "purlory-309-scriv-ghost-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = CompletionSettings(defaults: defaults)
        settings.setCompletionEnabled(false)
        let completion = CompletionController(settings: settings)

        let streamView = ScriveningsScrollView(controller: controller)
        streamView.frame = NSRect(x: 0, y: 0, width: 720, height: 600)
        streamView.completionController = completion
        streamView.bodyProvider = { id in documents.first(where: { $0.id == id })?.body ?? "" }
        streamView.reloadStream()

        var ghostBodyReads = 0
        streamView.bodyProvider = { id in
            ghostBodyReads += 1
            return documents.first(where: { $0.id == id })?.body ?? ""
        }
        let host0 = try XCTUnwrap(streamView.materializedHosts[documents[0].id])
        let forwarded = streamView.forwardGhostEditIfAllowed(for: documents[0].id, textView: host0.textView)
        XCTAssertFalse(forwarded, "forwardGhostEditIfAllowed must short-circuit when autocomplete is disabled")
        XCTAssertEqual(ghostBodyReads, 0, "Disabled autocomplete must not invoke bodyProvider or build Ghost prefix")
    }

    func testScriveningsTypingInLongSceneDoesNotForceFullSceneLayout() throws {
        for scrollerStyle in [NSScroller.Style.overlay, NSScroller.Style.legacy] {
            let longBody = (0 ..< 800).map { "문단 \($0 + 1): 바람이 차갑게 불어오는 저녁의 골목길을 천천히 걸어갔다." }.joined(separator: "\n")
            let scene1 = WritingDocument(
                id: WritingDocumentID(),
                title: "Long Scene",
                body: longBody,
                kind: .manuscript
            )
            let scene2 = WritingDocument(
                id: WritingDocumentID(),
                title: "Next Scene",
                body: "Following scene body.",
                kind: .manuscript
            )
            let project = WritingProject(
                id: WritingProjectID(),
                title: "Scrivenings Layout Perf",
                mode: .fiction,
                documents: [scene1, scene2]
            )

            let controller = ScriveningsController(prefetchSceneCount: 1)
            controller.load(
                scope: ScriveningsScope(kind: .allManuscripts, title: "Scrivenings Layout Perf"),
                project: project,
                navigation: nil,
                availableWidth: 680
            )

            let streamView = ScriveningsScrollView(controller: controller)
            streamView.scrollerStyle = scrollerStyle
            streamView.frame = NSRect(x: 0, y: 0, width: 680, height: 600)
            streamView.bodyProvider = { id in project.documents.first(where: { $0.id == id })?.body ?? "" }
            streamView.reloadStream()

            let host1 = try XCTUnwrap(streamView.materializedHosts[scene1.id])
            let host2 = try XCTUnwrap(streamView.materializedHosts[scene2.id])
            let layoutManager = try XCTUnwrap(host1.textView.layoutManager)

            let counter = HotPathGlyphCounter()
            layoutManager.delegate = counter

            host1.textView.setSelectedRange(NSRange(location: 5, length: 0))
            let relayoutsBeforeTyping = host1.fullRelayoutCount
            counter.generated = 0
            host1.textView.insertText("가", replacementRange: NSRange(location: 5, length: 0))
            streamView.layoutSubtreeIfNeeded()

            XCTAssertEqual(
                host1.fullRelayoutCount,
                relayoutsBeforeTyping,
                "Typing a single character in a 30k-char Scrivenings scene (scrollerStyle=\(scrollerStyle.rawValue)) must not trigger full-scene relayoutAndMeasure / ensureLayout(for: textContainer)"
            )
            XCTAssertLessThan(
                counter.generated,
                500,
                "Typing a single character in a 30k-char Scrivenings scene (scrollerStyle=\(scrollerStyle.rawValue)) must only lay out the edited paragraph; generated \(counter.generated) glyphs"
            )

            // Adding multiple newlines must still grow host1 incrementally and push host2 down with zero overlap.
            let beforeHeight = host1.frame.height
            let beforeHost2Y = host2.frame.minY
            host1.textView.insertText("\n추가1\n추가2\n추가3\n추가4", replacementRange: host1.textView.selectedRange())
            streamView.layoutSubtreeIfNeeded()
            XCTAssertEqual(
                host1.fullRelayoutCount,
                relayoutsBeforeTyping,
                "Inserting a few lines in a long Scrivenings scene (scrollerStyle=\(scrollerStyle.rawValue)) must measure only the affected span incrementally"
            )
            XCTAssertGreaterThan(host1.frame.height, beforeHeight + 40)
            XCTAssertGreaterThan(host2.frame.minY, beforeHost2Y + 40)
            XCTAssertGreaterThanOrEqual(host2.frame.minY, host1.frame.maxY)
        }
    }

    // MARK: - 3. [P0] forwardEditEvent Short-Circuit, IME Guard & Foreground Notification Deduplication

    func testForwardEditEventShortCircuitsWhenDisabledOrComposingAndDeduplicatesForegroundNotifications() throws {
        let suite = "purlory-309-completion-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = CompletionSettings(defaults: defaults)
        settings.setCompletionEnabled(false)
        let controller = CompletionController(settings: settings)

        let key = ProjectDocumentKey(projectID: WritingProjectID(), documentID: WritingDocumentID())
        var contextReadCount = 0
        controller.projectDocumentProvider = {
            contextReadCount += 1
            return ProjectDocumentSnapshot(
                identity: .init(key: key, generation: 1),
                title: "Draft",
                source: DocumentSource("Body"),
                kind: .manuscript,
                mode: .general
            )
        }
        var foregroundEvents: [Bool] = []
        controller.foregroundCompletionDidChange = { foregroundEvents.append($0) }

        let body = String(repeating: "긴 장편 원고 문장입니다.\n", count: 800)
        let (_, _, editor) = makeHostedBlockTextView(markdown: body)
        var syncedSource = editor.serializedSource()
        var bindingWrites = 0
        let representable = PurloryBlockEditor(
            source: Binding(
                get: { syncedSource },
                set: {
                    bindingWrites += 1
                    syncedSource = $0
                }
            ),
            controller: controller,
            documentIdentity: .project(key)
        )
        let coordinator = representable.makeCoordinator()
        coordinator.loadedDocumentIdentity = .project(key)
        coordinator.attach(to: editor)
        editor.delegate = coordinator

        // 1. Autocomplete disabled + general mode + no conversation handler: typing must not spam
        // foregroundCompletionDidChange(false).
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        for ch in ["a", "b", "c", "d", "e"] {
            editor.insertText(ch, replacementRange: editor.selectedRange())
        }
        XCTAssertTrue(
            foregroundEvents.isEmpty,
            "notifyForegroundCompletion(false) must be deduplicated when foregroundIsBusy is already false, got: \(foregroundEvents)"
        )

        // 2. Hangul IME marked text defense in Coordinator.textDidChange:
        //    must dismiss any existing ghost, NOT mutate sourceBinding, and NOT query effectiveContextCharacters.
        settings.setCompletionEnabled(true)
        controller.publishCompletion(
            CompletionEngine.Completion(
                text: " 제안",
                timeToFirstChunk: 0.01,
                totalTime: 0.02,
                promptTokensPerSecond: nil,
                generationTokensPerSecond: nil,
                stoppedAtSentenceBoundary: false,
                promptTokenCount: 5,
                reusedPromptTokens: 0
            ),
            caretLocation: editor.selectedRange().location,
            mode: "fast"
        )
        XCTAssertNotNil(editor.ghostText)

        let bindingWritesBeforeIME = bindingWrites
        contextReadCount = 0
        editor.setMarkedText(
            "ㅎ",
            selectedRange: NSRange(location: 1, length: 0),
            replacementRange: editor.selectedRange()
        )
        XCTAssertTrue(editor.hasMarkedText())
        // Explicitly invoke Coordinator.textDidChange while marked text is active (defense against AppKit/IME flows).
        coordinator.textDidChange(Notification(name: NSText.didChangeNotification, object: editor))

        XCTAssertEqual(
            bindingWrites,
            bindingWritesBeforeIME,
            "Coordinator.textDidChange must not serialize or write sourceBinding while hasMarkedText() is true"
        )
        XCTAssertEqual(
            contextReadCount,
            0,
            "Composing forwardEditEvent must not query effectiveContextCharacters or projectDocumentProvider"
        )
        XCTAssertNil(editor.ghostText, "Active ghost must still be dismissed when IME composition begins")
        editor.unmarkText()
    }

    // MARK: - 4. [P0] Caret Blink Timer Reuse & Redundant Overlay Sync Suppression

    func testCaretBlinkTimerIsReusedAcrossKeystrokesInsteadOfRecreated() throws {
        let (_, _, editor) = makeHostedBlockTextView(markdown: "첫 문장입니다.")
        editor.setSelectedRange(NSRange(location: 4, length: 0))
        editor.refreshActiveLineHighlight(restartBlink: true)

        let initialTimer = try XCTUnwrap(editor.caretBlinkTimer)
        XCTAssertTrue(initialTimer.isValid)

        for ch in ["가", "나", "다", "라", "마"] {
            editor.insertText(ch, replacementRange: editor.selectedRange())
            editor.refreshActiveLineHighlight(restartBlink: true)
        }

        let currentTimer = try XCTUnwrap(editor.caretBlinkTimer)
        XCTAssertTrue(
            currentTimer === initialTimer,
            "restartCaretBlink() must reuse the existing Timer by shifting fireDate instead of invalidating and recreating a new Timer per keystroke"
        )
        XCTAssertTrue(initialTimer.isValid)
    }

    // MARK: - 5. [P1] Plain-Prose Gate, IME Media Skip & No Spurious needsDisplay on Unchanged Media

    func testPlainProseEditsInDocumentWithInlineDollarDoNotInvalidateDisplayOrScanDuringIME() {
        let body = "가격은 $5 입니다.\n" + (0 ..< 40).map { "평문 문단 \($0): 오늘 날씨는 맑다." }.joined(separator: "\n")
        let (_, _, editor) = makeHostedBlockTextView(markdown: body)
        editor.mayHaveInlineMathForTesting = true

        // Place caret at the very last plain-prose paragraph (far from "$5").
        let end = (editor.string as NSString).length
        editor.setSelectedRange(NSRange(location: end, length: 0))
        editor.refreshRenderedBlocks()

        // 1. Typing during active Hangul IME marked text must skip heavy media scans.
        editor.setMarkedText(
            "ㅎ",
            selectedRange: NSRange(location: 1, length: 0),
            replacementRange: editor.selectedRange()
        )
        editor.didChangeText()
        XCTAssertEqual(
            editor.lastMediaRenderParagraphCount,
            0,
            "didChangeText() during Hangul IME marked text must skip refreshRenderedBlocks() scans"
        )
        editor.unmarkText()

        // 2. Refreshing after an ordinary prose edit with no math/image changes must NOT force full-view needsDisplay =
        // true.
        editor.insertText("가", replacementRange: editor.selectedRange())
        editor.displayIfNeeded()
        editor.needsDisplay = false
        // Simulate a plain-prose edit in the last paragraph without changing any rendered math/image.
        let lastEditLoc = (editor.string as NSString).length
        editor.textStorage?.replaceCharacters(in: NSRange(location: lastEditLoc, length: 0), with: "나")
        editor.setSelectedRange(NSRange(location: lastEditLoc + 1, length: 0))
        editor.needsDisplay = false
        editor.refreshRenderedBlocks()
        XCTAssertFalse(
            editor.needsDisplay,
            "refreshRenderedBlocks() must not set full-view needsDisplay = true when no rendered media or temporary attributes changed"
        )
    }

    // MARK: - 6. [P1] WritingDiagnosticsDecorationLayer Lazy Rebase & SpatialWorkspaceController whisperTyping

    func testWritingDiagnosticsDecorationLayerDefersDictionaryRebuildAcrossKeystrokes() throws {
        let body = (0 ..< 120).map { "문단 \($0)에서 됬다 표현이 등장한다." }.joined(separator: "\n")
        let harness = WritingEditorHarness(body)
        defer { harness.close() }

        let editor = harness.editor
        let ns = harness.body as NSString
        var findings: [WritingDiagnosticsFinding] = []
        var search = NSRange(location: 0, length: ns.length)
        while findings.count < 80 {
            let found = ns.range(of: "됬다", range: search)
            guard found.location != NSNotFound else { break }
            findings.append(writingEditorFinding(harness, range: found))
            search = NSRange(location: found.upperBound, length: ns.length - found.upperBound)
        }
        XCTAssertEqual(findings.count, 80)

        editor.setWritingDiagnostics(findings, revision: editor.writingNativeRevision)
        let lookupsAfterInitial = editor.writingDecorationLookupCount
        let rebuildsBefore = editor.writingDecorations.rebaseRebuildCount

        // Perform 15 rapid keystrokes at the start of the document.
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        for _ in 0 ..< 15 {
            harness.edit("가", range: NSRange(location: 0, length: 0))
        }

        XCTAssertEqual(
            editor.writingDecorations.rebaseRebuildCount,
            rebuildsBefore,
            "Keystrokes must accumulate lightweight pending edit deltas instead of rebuilding the full resolvedRanges dictionary on every character"
        )

        // When findings are republished at the new revision (+15 UTF-16), pending edits flush once and reuse all 80
        // cached ranges!
        let identity = try XCTUnwrap(editor.writingRuntimeIdentityProvider?())
        let revision = editor.writingNativeRevision
        let shifted: [WritingDiagnosticsFinding] = findings.map { item in
            var copy = item
            let shiftedRange = WritingDiagnosticRange(
                location: item.sourceRanges[0].location + 15,
                length: item.sourceRanges[0].length
            )
            copy.sourceRanges = [shiftedRange]
            copy.contextRange = shiftedRange
            copy.evidence = EvidenceAnchor(
                documentID: item.evidence.documentID,
                sceneHash: item.evidence.sceneHash,
                quote: item.evidence.quote,
                utf16Hint: shiftedRange.location
            )
            copy.stamp = WritingDiagnosticsStamp(
                runtime: identity,
                nativeRevision: revision,
                profileRevision: item.stamp.profileRevision,
                providerRevision: item.stamp.providerRevision,
                ruleRevision: item.stamp.ruleRevision,
                windowDigest: item.stamp.windowDigest
            )
            return copy
        }
        editor.setWritingDiagnostics(shifted, revision: revision)
        XCTAssertEqual(
            editor.writingDecorationLookupCount,
            lookupsAfterInitial,
            "Flushed pending rebases must preserve O(1) cache hits for all 80 shifted findings"
        )
    }

    func testSpatialWhisperTypingDeduplicatesUnchangedAssignments() throws {
        let suite = "purlory-309-spatial-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let controller = SpatialWorkspaceController(defaults: defaults)
        var willChangeCount = 0
        let cancellable = controller.presentationWillChange.sink { willChangeCount += 1 }
        defer { cancellable.cancel() }

        // Assigning false when already false must be a complete no-op.
        controller.whisperTyping = false
        XCTAssertEqual(willChangeCount, 0)

        controller.whisperTyping = true
        XCTAssertEqual(willChangeCount, 1)

        // Assigning true again when already true must be a no-op.
        controller.whisperTyping = true
        XCTAssertEqual(willChangeCount, 1)

        controller.whisperTyping = false
        XCTAssertEqual(willChangeCount, 2)
    }

    // MARK: - 7. [Stitch ad527001] Dual-Split Peer Propagation (D12), Margin Notes (D16/D28) & Mini-Rail Auto-Hide

    func testDualSplitAnnotationsAndMiniRailAutoHideKeepLongNovelTypingIncremental() async throws {
        let h = try await FramedWorkspaceHarness(width: 1280, reduceMotion: true, mode: .fiction)
        defer { h.close() }
        let session = h.fixture.session
        let model = try XCTUnwrap(h.requests.spatialWorkspace)

        let sentence = "그들에게서 들으면 이러하였다. 마을 앞 넓은 들판에는 차가운 가을 바람이 불고 사람들은 긴 황톳길을 걸어갔다."
        var lines: [String] = ["# 합성 장편 소설", ""]
        lines.reserveCapacity(6604)
        for index in 0 ..< 3300 {
            lines.append("제\(index + 1)문단 \(sentence)")
            lines.append("")
        }
        let novel = lines.joined(separator: "\n")
        XCTAssertGreaterThan(novel.utf16.count, 230_544)
        session.updateSelectedDocumentBody(novel)
        await h.layout()

        // Attach anchored writer margin notes in middle and tail paragraphs before splitting.
        let identity = try XCTUnwrap(session.runtimeIdentity)
        let key = identity.key
        let nsNovel = novel as NSString
        let midRange = nsNovel.range(of: "제1500문단")
        let tailRange = nsNovel.range(of: "제3200문단")
        XCTAssertNotEqual(midRange.location, NSNotFound)
        XCTAssertNotEqual(tailRange.location, NSNotFound)
        try session.saveAnnotation(
            WriterAnnotation(
                id: UUID(),
                quote: "제1500문단",
                body: "중반 사건 전환 메모",
                location: midRange.location,
                length: midRange.length,
                line: 1,
                detached: false,
                createdAt: Date()
            ),
            replacing: nil,
            identity: identity
        )
        let refreshedIdentity = try XCTUnwrap(session.runtimeIdentity)
        try session.saveAnnotation(
            WriterAnnotation(
                id: UUID(),
                quote: "제3200문단",
                body: "후반 결말 복선 메모",
                location: tailRange.location,
                length: tailRange.length,
                line: 1,
                detached: false,
                createdAt: Date()
            ),
            replacing: nil,
            identity: refreshedIdentity
        )

        // Mount dual-split same-document peers (D12) and collapse binder sidebar to Stage 2 mini-rail.
        model.openBeside(key.documentID)
        model.toggle(.navigator)
        await h.layout()
        XCTAssertFalse(model.layout.contains(.navigator))
        XCTAssertTrue(model.showsMiniRail)

        let peers = h.requests.peers(for: key)
        XCTAssertEqual(peers.count, 2)
        guard peers.count == 2 else { return }
        let activeEditor = peers[0]
        let passiveEditor = peers[1]
        h.window.makeFirstResponder(activeEditor)
        await h.layout()

        let topTarget = (activeEditor.string as NSString).range(of: "제5문단")
        XCTAssertNotEqual(topTarget.location, NSNotFound)
        activeEditor.setSelectedRange(NSRange(location: topTarget.upperBound, length: 0))
        await h.layout()

        let activeRebuildsBefore = activeEditor.serialCacheRebuildCount
        let passiveRebuildsBefore = passiveEditor.serialCacheRebuildCount
        let statsScansBefore = WorkspaceWritingStatistics.scanCount

        // Type Hangul IME jamos + commits near the top of the 230k+ novel.
        let insertedPrefix = " 동해물과 백두산이"
        let syllables: [(jamos: [String], committed: String)] = [
            (["ㄷ", "도", "동"], " 동"),
            (["ㅎ", "해"], "해"),
            (["ㅁ", "무", "물"], "물"),
            (["ㄱ", "과"], "과"),
            (["ㅂ", "배", "백"], " 백"),
            (["ㄷ", "두"], "두"),
            (["ㅅ", "사", "산"], "산"),
            (["ㅇ", "이"], "이")
        ]

        let passiveLengthDuringExpectedIME = passiveEditor.string.utf16.count
        for (idx, syllable) in syllables.enumerated() {
            for jamo in syllable.jamos {
                let replacement = activeEditor.hasMarkedText() ? activeEditor.markedRange() : activeEditor
                    .selectedRange()
                activeEditor.setMarkedText(
                    jamo,
                    selectedRange: NSRange(location: (jamo as NSString).length, length: 0),
                    replacementRange: replacement
                )
                if idx == 0 {
                    XCTAssertEqual(
                        passiveEditor.string.utf16.count,
                        passiveLengthDuringExpectedIME,
                        "Intermediate Hangul IME jamo composition must not mutate or resync passive peer occurrences"
                    )
                }
            }
            activeEditor.insertText(syllable.committed, replacementRange: activeEditor.markedRange())
            model.noteTyping(at: .zero)
        }
        await h.layout()

        // Stage 2 -> Stage 3 mini-rail auto-hide activated cleanly.
        XCTAssertTrue(model.miniRailHiddenByWriting)
        XCTAssertFalse(model.showsMiniRail)

        // Zero full serial-cache rebuilds, zero stats UTF-16 scans, zero DocumentSource materializations!
        XCTAssertEqual(activeEditor.serialCacheRebuildCount, activeRebuildsBefore)
        XCTAssertEqual(passiveEditor.serialCacheRebuildCount, passiveRebuildsBefore)
        XCTAssertEqual(WorkspaceWritingStatistics.scanCount, statsScansBefore)
        let latestSource = try XCTUnwrap(session.selectedDocument?.source)
        XCTAssertEqual(
            latestSource.materializationCount,
            0,
            "Dual-split peer sync and AnnotationStore.rebase must stay incremental without materializing 230k+ DocumentSource"
        )

        // Passive peer received committed syllables incrementally, and downstream margin notes rebased by exact UTF-16
        // delta.
        XCTAssertEqual(passiveEditor.string.utf16.count, activeEditor.string.utf16.count)
        let delta = (insertedPrefix as NSString).length
        let annotationData = session.activeProject?.userData[AnnotationStore.key(key.documentID)]
        let rebasedNotes = try AnnotationStore.read(annotationData, for: key.documentID).notes
        XCTAssertEqual(rebasedNotes.count, 2)
        XCTAssertTrue(rebasedNotes.allSatisfy { !$0.detached })
        XCTAssertEqual(
            Set(rebasedNotes.map(\.location)),
            Set([midRange.location + delta, tailRange.location + delta])
        )
    }
}

private final class CountingProjectFileSystem: ProjectFileSystem, @unchecked Sendable {
    private let underlying = LocalProjectFileSystem()
    private let lock = NSLock()
    private var readURLs: [URL] = []

    func reset() {
        lock.withLock { readURLs.removeAll() }
    }

    func readMarkdownBasenames() -> [String] {
        lock.withLock {
            readURLs
                .filter { $0.pathExtension.lowercased() == "md" }
                .map(\.lastPathComponent)
        }
    }

    func createDirectory(at url: URL) throws {
        try underlying.createDirectory(at: url)
    }

    func writeAtomically(_ data: Data, to url: URL) throws {
        try underlying.writeAtomically(data, to: url)
    }

    func read(_ url: URL) throws -> Data {
        lock.withLock { readURLs.append(url) }
        return try underlying.read(url)
    }

    func fileExists(at url: URL) -> Bool {
        underlying.fileExists(at: url)
    }

    func version(of url: URL) throws -> ProjectFileVersion? {
        try underlying.version(of: url)
    }
}

private final class HotPathGlyphCounter: NSObject, NSLayoutManagerDelegate {
    var generated = 0

    func layoutManager(
        _ layoutManager: NSLayoutManager,
        shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
        properties props: UnsafePointer<NSLayoutManager.GlyphProperty>,
        characterIndexes charIndexes: UnsafePointer<Int>,
        font aFont: NSFont,
        forGlyphRange glyphRange: NSRange
    ) -> Int {
        generated += glyphRange.length
        return 0
    }
}
