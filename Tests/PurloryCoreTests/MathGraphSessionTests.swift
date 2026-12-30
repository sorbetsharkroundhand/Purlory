import AppKit
import Combine
@testable import PurloryDocumentEngine
@testable import PurloryFoundation
@testable import PurloryWorkspaceUI
import XCTest

@MainActor
final class MathGraphSessionTests: XCTestCase {
    func testCoalescedPreviewChecksOnlyTheLatestClosedEquationWithoutSampling() async throws {
        let (view, window) = editor()
        defer { window.close() }
        let recorder = EditorInputTraceRecorder()
        view.inputTraceRecorder = recorder
        view.refreshRenderedBlocks()
        for _ in 0 ..< 10 {
            view.insertText("x", replacementRange: view.selectedRange())
        }
        let displayed = await waitUntil { view.mediaState.mathPreviewHost?.superview != nil }
        XCTAssertTrue(displayed)
        try await eventually { view.mediaState.graphSession.program != nil }
        let kinds = recorder.finish().samples.map(\.kind)
        XCTAssertEqual(kinds.filter { $0 == "phase.begin.graphCompile" }.count, 1)
        XCTAssertFalse(kinds.contains("phase.begin.graphSample"))
    }

    func testMovingChangesCoalesceAndSettleAtTheExactLatestValue() async throws {
        let gate = Gate()
        let session = MathGraphSession(waitForFrame: { _ in await gate.tick() }, sample: { input in
            XCTAssertFalse(Thread.isMainThread)
            let frame = try input.sample()
            await gate.hold()
            return frame
        })
        let (view, window) = editor(session: session)
        defer { window.close() }
        let recorder = EditorInputTraceRecorder()
        view.inputTraceRecorder = recorder
        try await prepare(view)
        session.open(pixelWidth: 300, pixelHeight: 150)
        try await eventually { gate.blocked }
        gate.release()
        try await eventually { session.scene != nil }
        let original = try XCTUnwrap(session.scene)
        session.setParameter("a", value: 2, quality: .moving)
        try await eventually { gate.waiting }
        XCTAssertEqual(gate.samples, 1)
        gate.advance()
        try await eventually { gate.blocked }
        for index in 1 ... 1000 {
            session.setParameter("a", value: Double(index) / 400, quality: .moving)
        }
        XCTAssertEqual(session.scene, original)
        session.settle()
        XCTAssertEqual(gate.samples, 2)
        gate.release()
        try await eventually { gate.blocked }
        XCTAssertEqual(session.scene, original, "Late moving frame must not displace the last valid scene on release")
        gate.release()
        try await eventually { session.scene != original }
        let final = try XCTUnwrap(session.scene)
        XCTAssertEqual(session.values, ["a": 2.5])
        XCTAssertEqual(final.quality, .settled)
        let point = try XCTUnwrap(final.curves.first?.segments.first?.first)
        XCTAssertEqual(point.x, -2, accuracy: 0.01)
        XCTAssertEqual(gate.samples, 3)
        let kinds = recorder.finish().samples.map(\.kind)
        XCTAssertEqual(kinds.filter { $0 == "phase.begin.graphCompile" }.count, 1)
        XCTAssertEqual(kinds.filter { $0 == "phase.begin.graphSample" }.count, 3)
    }

    func testSwitchingOccurrencesEditsUndoAndTeardownRejectLateFrames() async throws {
        for change in ["block", "equation", "shift", "undo", "project", "source", "sheet", "remove", "cancel", "ime"] {
            let gate = Gate()
            let session = MathGraphSession(sample: { input in
                let frame = try input.sample()
                await gate.hold()
                return frame
            })
            let (view, window) = editor("$$y=ax$$\n$$y=ax$$\nAfter", session: session)
            defer { window.close() }
            let document = WritingDocumentID()
            view.writingDocumentIdentity = .project(.init(projectID: .init(), documentID: document))
            if change == "undo" {
                view.insertText("x", replacementRange: view.selectedRange())
                view.breakUndoCoalescing()
                XCTAssertTrue(view.undoManager?.canUndo == true)
            }
            try await prepare(view)
            session.open(pixelWidth: 120, pixelHeight: 100)
            try await eventually { gate.blocked }
            switch change {
            case "block":
                view.setSelectedRange(NSRange(location: 7, length: 0))
                view.refreshRenderedBlocks()
            case "equation":
                view.insertText("b", replacementRange: NSRange(location: 2, length: 1))
                XCTAssertTrue(view.string.hasPrefix("y=bx"))
            case "shift": view.textStorage?.replaceCharacters(in: NSRange(location: 0, length: 0), with: "A\n")
            case "undo": view.undo(nil)
            case "project": view.writingDocumentIdentity = .project(.init(projectID: .init(), documentID: document))
            case "source": view.setSourceMode(true)
            case "sheet": NotificationCenter.default.post(name: NSWindow.willBeginSheetNotification, object: window)
            case "remove": window.contentView = nil
            case "cancel": view.mediaState.cancelAsyncWork()
            default:
                view.setMarkedText("ㅎ", selectedRange: NSRange(location: 1, length: 0),
                                   replacementRange: view.selectedRange())
                XCTAssertTrue(view.hasMarkedText())
            }
            XCTAssertFalse(session.isExpanded, change)
            XCTAssertNil(session.scene, change)
            gate.release()
            try await eventually { gate.cancelled }
            XCTAssertNil(session.scene, change)
            if change == "ime" {
                let trace = EditorInputTraceRecorder()
                view.inputTraceRecorder = trace
                view.refreshRenderedBlocks()
                session.open(pixelWidth: 100, pixelHeight: 100)
                try await Task.sleep(for: .milliseconds(180))
                XCTAssertFalse(trace.finish().samples.contains { $0.kind.hasPrefix("phase.begin.graph") })
                view.insertText("b", replacementRange: view.markedRange())
                try await eventually { session.program?.sharedParameters == ["a", "b"] }
                XCTAssertFalse(session.isExpanded)
            }
        }
    }

    func testGhostPausesWorkAndIndependentPeersNeverShareInteractiveOwnership() async throws {
        let (view, window) = editor()
        let (peer, second) = editor()
        defer { window.close()
            second.close()
        }
        let key = ProjectDocumentKey(projectID: .init(), documentID: .init())
        view.writingDocumentIdentity = .project(key)
        peer.writingDocumentIdentity = .project(key)
        let session = view.mediaState.graphSession
        session.foregroundChanged(true)
        view.refreshRenderedBlocks()
        try await eventually { view.mediaState.mathPreviewHost?.superview != nil }
        XCTAssertNil(session.program)
        session.foregroundChanged(false)
        try await eventually { session.program != nil }
        session.open(pixelWidth: 300, pixelHeight: 150)
        try await eventually { session.scene != nil }
        XCTAssertFalse(peer.mediaState.graphSession.isExpanded)
        XCTAssertNil(peer.mediaState.graphSession.scene)
        XCTAssertNotEqual(session.occurrenceID, peer.mediaState.graphSession.occurrenceID)
        view.textStorage?.replaceCharacters(in: NSRange(location: 2, length: 1), with: "b")
        XCTAssertNil(session.scene)
    }

    func testSnapshotUsesBoundSettingsAndRejectsInvalidOrIncompleteSources() async throws {
        let (view, window) = editor("$$\n% plot: a=2, x=[-3,3], grid=0\ny=ax\n$$\nAfter")
        defer { window.close() }
        let session = view.mediaState.graphSession
        try await prepare(view)
        XCTAssertEqual(session.values, ["a": 2])
        XCTAssertFalse(session.gridEnabled)
        session.open(pixelWidth: 300, pixelHeight: 150)
        session.setParameter("a", value: .nan, quality: .moving)
        session.setParameter("a", value: -6, quality: .moving)
        XCTAssertEqual(session.values, ["a": 2])
        session.setViewport(xSpan: .standard, ySpan: .standard, quality: .settled)
        session.resize(pixelWidth: 200, pixelHeight: 100)
        try await eventually { session.scene?.xSpan == .standard }
        session.reset()
        try await eventually { session.scene?.xSpan == .init(lower: -3, upper: 3) }
        session.close()
        XCTAssertFalse(session.isExpanded)
        XCTAssertNil(session.scene)
        XCTAssertEqual(session.parameterSettings.map(\.name), ["a"])
        view.load(markdown: "$$y=\\sum x$$")
        view.setSelectedRange(NSRange(location: 2, length: 0))
        view.refreshRenderedBlocks()
        try await eventually { session.diagnostic != nil }
        XCTAssertNil(session.program)
        view.load(markdown: "$$\ny=ax")
        view.setSelectedRange(NSRange(location: 4, length: 0))
        view.refreshRenderedBlocks()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(session.program)
        XCTAssertNil(session.diagnostic)
    }

    func testGraphUpdatesNeverReachTheDocumentOrWorkspace() async throws {
        let harness = try await SourceNavigationHarness(short: true)
        defer { harness.close() }
        let project = harness.fixture.session
        project.updateSelectedDocumentBody("$$y=ax$$\nAfter")
        let view = try await harness.editor()
        view.window?.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: 3, length: 0))
        try await prepare(view)
        try await project.flush()
        let session = view.mediaState.graphSession
        let revision = view.storageEditGeneration
        let builds = view.mediaIndexBuildCount
        let serializations = view.serialCacheRebuildCount
        var publications = 0, saves = 0
        let subscription = project.activeProjectChanges.dropFirst().sink { _ in publications += 1 }
        defer { subscription.cancel() }
        project.didCommitPersistence = { _, _ in saves += 1 }
        let trace = EditorInputTraceRecorder()
        view.inputTraceRecorder = trace
        session.open(pixelWidth: 300, pixelHeight: 150)
        try await eventually { session.scene != nil }
        for index in 1 ... 5 {
            session.setParameter("a", value: Double(-index), quality: .moving)
            try await eventually { session.scene?.quality == .moving }
            session.settle()
            try await eventually { session.scene?.quality == .settled }
        }
        let kinds = trace.finish().samples.map(\.kind)
        XCTAssertEqual(kinds.filter { $0 == "phase.begin.graphSample" }.count, 11)
        for phase in ["serialization", "binding", "projection", "footerWrite", "forcedTextLayout", "graphCompile"] {
            XCTAssertFalse(kinds.contains("phase.begin." + phase), phase)
        }
        XCTAssertEqual(view.storageEditGeneration, revision)
        XCTAssertEqual(view.mediaIndexBuildCount, builds)
        XCTAssertEqual(view.serialCacheRebuildCount, serializations)
        XCTAssertEqual(project.savePhase, .saved)
        try await project.flush()
        XCTAssertEqual(publications, 0)
        XCTAssertEqual(saves, 0)
    }

    func testRepeatedUnsupportedPreviewKeepsDiagnosticAndDirectiveChangesReplaceDefaults() async throws {
        let (view, window) = editor("$$y=\\sum x$$")
        defer { window.close() }
        let session = view.mediaState.graphSession
        view.refreshRenderedBlocks()
        try await eventually { session.diagnostic != nil }
        let reason = try XCTUnwrap(session.diagnostic)
        let range = try XCTUnwrap(view.overlayState.mathPreviewReservedRange)
        view.presentMathPreview(source: "y=\\sum x", in: range)
        XCTAssertEqual(reason, session.diagnostic)
        view.presentMathPreview(source: "% plot: a=1\ny=ax", in: range)
        try await eventually { session.values == ["a": 1] }
        session.open(pixelWidth: 120, pixelHeight: 90)
        try await eventually { session.scene != nil }
        view.presentMathPreview(source: "% plot: a=2\ny=ax", in: range)
        XCTAssertNil(session.scene)
        try await eventually { session.values == ["a": 2] }
    }

    func testBlockedSamplerDoesNotRetainTheSessionAfterTeardown() async throws {
        let gate = Gate()
        let (view, window) = editor(session: .init(sample: { input in
            let frame = try input.sample()
            await gate.hold()
            return frame
        }))
        defer { window.close() }
        try await prepare(view)
        let released = { [weak session = view.mediaState.graphSession] in session == nil }
        view.mediaState.graphSession.open(pixelWidth: 200, pixelHeight: 100)
        try await eventually { gate.blocked }
        view.mediaState.cancelAsyncWork()
        view.mediaState = EditorMediaRenderState()
        XCTAssertTrue(released())
        gate.release()
        try await eventually { gate.cancelled }
    }

    func testPowerPressureDefersEligibilityWithoutPermanentlyDisablingExploration() async throws {
        let session = MathGraphSession(underPressure: { true })
        let (view, window) = editor(session: session)
        defer { window.close() }
        view.refreshRenderedBlocks()
        try await eventually { view.mediaState.mathPreviewHost?.superview != nil }
        XCTAssertNil(session.program)
        try await eventually { session.program != nil }
        XCTAssertNil(session.scene)
    }

    func testProjectTransitionRetiresAnAttachedOccurrenceEvenBeforeIdentityRebinding() async throws {
        let fixture = try await LegacyBoundaryFixture()
        defer { fixture.cleanUp() }
        let key = try XCTUnwrap(fixture.session.runtimeIdentity?.key)
        let (view, window) = editor()
        defer { window.close() }
        let requests = ProjectEditorRequests()
        requests.register(view, for: key, session: fixture.session)
        view.writingDocumentIdentity = .project(key)
        try await prepare(view)
        let session = view.mediaState.graphSession
        session.open(pixelWidth: 250, pixelHeight: 150)
        try await eventually { session.scene != nil }
        try await fixture.session.saveAndActivate(fixture.project)
        XCTAssertNil(session.scene)
        XCTAssertNil(session.program)
        XCTAssertFalse(session.isExpanded)
    }

    private func prepare(_ view: BlockTextView) async throws {
        view.refreshRenderedBlocks()
        try await eventually { view.mediaState.graphSession.program != nil }
    }

    private func eventually(file: StaticString = #filePath, line: UInt = #line,
                            _ condition: @MainActor () -> Bool) async throws {
        let satisfied = await waitUntil(condition: condition)
        XCTAssertTrue(satisfied, file: file, line: line)
        if !satisfied { throw CancellationError() }
    }

    @MainActor private final class Gate {
        private var cadence: CheckedContinuation<Void, Never>?
        private var sampling: CheckedContinuation<Void, Never>?
        var samples = 0
        var cancelled = false
        var waiting: Bool {
            cadence != nil
        }

        var blocked: Bool {
            sampling != nil
        }

        func tick() async {
            await withCheckedContinuation { cadence = $0 }
        }

        func advance() {
            cadence?.resume()
            cadence = nil
        }

        func hold() async {
            samples += 1
            await withCheckedContinuation { sampling = $0 }
            cancelled = Task.isCancelled
        }

        func release() {
            sampling?.resume()
            sampling = nil
        }
    }

    private func editor(_ markdown: String = "$$y=ax$$\nAfter",
                        session: MathGraphSession = .init()) -> (BlockTextView, NSWindow) {
        let storage = NSTextStorage(), layout = PurloryLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(containerSize: NSSize(width: 700, height: CGFloat.greatestFiniteMagnitude))
        layout.addTextContainer(container)
        let view = BlockTextView(frame: NSRect(x: 0, y: 0, width: 700, height: 900), textContainer: container)
        view.mediaState = EditorMediaRenderState(graphSession: session)
        storage.delegate = view
        view.allowsUndo = true
        view.automaticallyFocusOnAttachment = false
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.load(markdown: markdown)
        window.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: 3, length: 0))
        return (view, window)
    }
}
