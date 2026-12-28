# Purlory Stitch Migration Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking. Execute inline, one reviewed slice at a time.

**Goal:** Bring the 26 writing surfaces onto one coherent workspace while preserving local-first writing, durable decisions, existing data routes and user-specified behavior.

**Architecture:** ProjectSession owns the manuscript. Separate view identities, one tool destination and document-scoped transactions coordinate multiple editors. Existing persistence, inference and document engines retain their boundaries.

**Tech Stack:** macOS 14+, Swift 6, SwiftUI, AppKit, TextKit, Core Animation, XCTest and Swift Testing in the independent reader.

**Spec:** [Owner decisions, live inventory, architecture and integration contracts](../specs/2026-12-27-stitch-migration.md). Read both documents before execution.

## Global Constraints

- Use warnings as errors and existing module checks. No network, model or telemetry requirement for editing. Local inference only. No surprise Keychain access.
- Never migrate legacy entries in place, delete user data with caches, weaken CI or use real manuscripts in tests. Use CFFIXED_USER_HOME for native harnesses.
- No retrieval or full scan in prediction. Cancel work by project and generation, memoize by revision, respect thermal state and yield to foreground Ghost.
- Capture user overrides before applying live Stitch. Stop on a concrete unresolved native conflict. Preserve opaque paper, actual window frame, IME and native undo.
- Work in English in the repository. This document is a plan. No production implementation or native verification is asserted.

---

## Delivery order and ownership

| ID | Deliverable | Needs | Screens |
|---|---|---|---|
| T01 | Freeze references and entry routes | — | all |
| T02 | Preserve binder width after a split closes | T01 | 03 04 |
| T03 | Introduce stable view identity and layout decoding | T02 | 03 04 07 |
| T04 | Register every surface and route focus precisely | T03 | 03 04 07 08 |
| T05 | Publish one edit and undo it once | T04 | 03 04 07 08 |
| T06 | Expose editable duplicate views | T05 | 03 04 |
| T07 | Replace the active tool in one host | T04 | 03 10 11 12 13 14 15 21 22 |
| T08 | Reconcile shell motion and responsive focus | T06 · T07 | 03 04 08 19 |
| T09 | Unify command resolution and help | T04 · T07 | 05 07 09 19 24 |
| T10 | Stream document hits before project hits | T06 · T09 | 04 09 24 |
| T11 | Persist separate per-document annotations | T05 | 05 12 22 |
| T12 | Transform anchors through real source edits | T11 | 05 06 07 12 15 22 |
| T13 | Add selection notes and per-view markers | T07 · T08 · T12 | 03 05 12 22 |
| T14 | Preserve formatting and media semantics | T09 · T12 | 05 06 18 |
| T15 | Keep scene boundaries and resume anchors | T06 · T12 | 01 07 22 |
| T16 | Restore safe onboarding and mode changes | T15 | 01 01-2 01-3 01-4 22 |
| T17 | Separate project consent from model availability | T16 | 01-4 08 19 20 |
| T18 | Unify navigation without losing evidence | T07 · T10 · T15 | 10 11 21 |
| T19 | Keep review, notes and diagnostics distinct | T13 · T18 | 10 12 14 21 |
| T20 | Fence local answers and drafting by scope | T17 · T18 · T19 | 08 12 13 20 21 22 |
| T21 | Qualify the independent Swift reader | T01 | 02 |
| T22 | Protect import, copy and direct Vault open | T11 · T16 | 01 01-3 02 16 |
| T23 | Compare histories before applying to live text | T05 · T07 · T12 | 15 17 22 |
| T24 | Separate local save, sync and remote backup | T07 · T22 | 16 17 |
| T25 | Resolve conflicts without implicit remote writes | T23 · T24 | 15 16 17 |
| T26 | Freeze one ordered export snapshot | T14 · T23 | 06 15 18 |
| T27 | Publish Markdown, EPUB and print safely | T26 | 06 18 19 |
| T28 | Commit typography without layout churn | T08 · T09 · T17 · T19 · T24 | 03 14 16 19 20 24 |
| T29 | Prove motion, accessibility and input budgets | T08 · T10 · T13 · T15 · T17 · T20 · T25 · T27 · T28 | all |
| T30 | Rehearse recovery and accept one candidate | T29 | all |

This is a dependency order, not a requirement to ship thirty PRs. Split a packet when a storage change, editor behavior or capability has an independent rollback boundary. Land red tests and the fix together. T21 runs in the sibling repository. T22 uses T21 only when enabling HWP or HWPX. T26 requires T14 caption behavior only when captions are enabled. T29 and T30 require every included predecessor and a written disposition for gated work.

Each card starts with paths and an example typed Swift contract. The snippets are individually testable policy examples. Select the smallest existing owner, preserve access control and avoid unused helpers or test-only production flags. For T01, T29 and T30 keep inventory or measurement assertions in the test harness. Add the named user-facing failure with actual production wiring. A passing example alone is insufficient. Use short edit-test cycles, stage only the listed changes after review, and inspect the staged diff before using the suggested commit subject.

## Preflight and integration gates

From a clean base, read the applicable guide and current issue body, recent comments and linked active PR. Do not overwrite or implicitly stage the four local split changes. Compare these specific tests before reproducing the bug on main.

- `testDualModeResizeCollapseCloseAndExpandKeepsSidebarAt254OnMaximizedWindow`
- `testClosingSplitDocumentResetsRemainingManuscriptWidthAndKeepsNavigatorFixed`
- `testTabMergeStackingAndNormalizationSelfHealFixedEditorialWidths`

Two local references differ. `docs/design/DESIGN.md` gives the palette radii 20 and 8, press 80/160 ms, inspector 12 pt over 260 ms and a scaled palette. `.stitch/DESIGN.md` gives radii 26 and 14, press 120/120 ms, inspector 4 pt over 180 ms and a vertically moving palette. The new-manuscript and Reduce Motion rules also differ. Do not choose by file age. Re-fetch live project, node details, HTML, screenshot and global definitions. Compare computed styles, DOM, script state transitions and owner overrides. Log control, parent, property, source selector and precedence, start and end, duration, delay, curve, interruption, pressed and hover states, shadow, accessibility fallback, native symbol, reference image and test. Do not change UI with an unresolved genuine native conflict.

**Reference geometry.** Use screen 03 for the desk with 10/10/10/12 pt outer padding, opaque 24 pt continuous paper, one transparent 46 pt header with 12/16/6/16 padding, default 254 pt sidebar, 46 pt internal rail plus 10 pt gap, five expanded footer actions and two collapsed. Preserve the focus-dot footer, native traffic lights moving left 12 pt while fading, Gaussian edge reveal, and sheen, crest, echo and tail with 180° rotation and click pulse. Bound native capsule radii at half the smaller dimension and mask to bounds. Center transforms. Verify the entire NSThemeFrame at 1280×1024 and 760 wide, with probes at 799/800 and 1079/1080, both appearances, single and multiple tabs, split, expanded, collapsed, hidden and peek. Inspect actual click targets, baseline, truncation, contrast, Reduce Motion, transparency and increased contrast. Compare unmasked images and log every deviation.

**Regression handoff.** Add the first case inside `SpatialWorkspaceControllerTests` with its existing project fixture, the second inside `SpatialWorkspaceTests`. Keep ordinary Open idempotent. Add view-level assertions once the v2 address exists. Replace the old expectation of three simultaneous tool tiles while retaining order, final-document safety, focus and keyboard behavior in the same change.

```swift
func testExplicitBesideKeepsBothOccurrences() throws {
    let id = WritingDocumentID()
    let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
    let model = SpatialWorkspaceController(defaults: defaults)
    model.configure(project: project([id]), selected: id)
    model.openBeside(id)
    XCTAssertEqual(model.layout.columns.flatMap(\.slots)
        .filter { $0.tile.documentID == id }.count, 2)
    XCTAssertEqual(Set(model.layout.openDocuments), [id])
}

func testLastToolReplacesPreviousOne() {
    var layout = SpatialWorkspaceLayout(documents: [a, b], selected: a)
    layout.toggle(.characters)
    layout.toggle(.margin)
    XCTAssertFalse(layout.contains(.characters))
    XCTAssertTrue(layout.contains(.margin))
    XCTAssertEqual(layout.openDocuments, [a, b])
}
```

**Build and deterministic checks.** Run from the Purlory root on a supported Mac. Prepare the pinned backend if missing. Run targeted tests for each slice and retain all current CI checks, including unsigned archive, privacy, notices and sandbox. Do not substitute performance measurements for correctness.

```bash
git status -sb
git fetch origin
git rev-list --left-right --count origin/main...HEAD
scripts/prepare-korean-backend.sh
swift build
swift test
swift build --product PurloryBench
python3 scripts/check-module-boundaries.py
scripts/lint.sh --analyze
scripts/test-fast.sh --all --skip-build
```

Use freshly built tests from the same revision for skip-build runs. If a new CPU-sensitive suite is created, include it in the serial performance partition. In the independent sibling checkout run:

```bash
cd ../kordoc_swift
swift test -Xswiftc -warnings-as-errors
COREHWP_CORPUS="$PWD/.build/checkouts/hwp-swift/Tests/CoreHwpTests" swift test -Xswiftc -warnings-as-errors
```

**Candidate gate.** Run benchmark baseline and candidate separately, each in a fresh directory. Use synthetic data. The full benchmark matrix includes start, middle, end and moving insertion points, Latin, Hangul, edits and paste, short and long paragraphs and plain and Markdown. Repeat the critical 230544-character split and annotation workload with two viewports, current-project search and a delayed background task. Record p50, p95, p99, maximum input latency, presentation interval distribution, dropped frames, committed edits, wrapping count and memory. Compare at equal refresh rate, energy mode and thermal state. A 120 Hz interval is about 8.33 ms. Never infer 120 Hz performance from 60 Hz runs. Use deterministic mid-flight frames via `frameAnimationTime` and viewport steps. Reject lost edits, stale results and unexplained regressions. Set any additional numerical threshold against measured baseline before collecting candidate results.

```bash
out=$(mktemp -d)
scripts/benchmark-editor-input.sh --output "$out/input" --configuration release --sizes 230544 --repetitions 3
scripts/prepare-metallib.sh
scripts/build-purlory-app.sh
scripts/smoke-purlory-app.sh
CFFIXED_USER_HOME="$(mktemp -d)" scripts/ui-smoke-purlory-app.sh
```

The final UI batch needs isolated preferences and synthetic projects. Keep native Hangul composition, VoiceOver, real display cadence and enabled-model evaluation as separate evidence. No real credentials, live backup push, public distribution, production import or simulated owner acceptance.

| Journey | Synthetic procedure | Release failure |
|---|---|---|
| A | Recent A enabled → new General B offline → first Hangul → media → export → reopen | Network, missing asset, duplicate input or cross-project consent |
| B | One long document twice → compare → type → reverse sidebar → close one → undo | Drift, lost peer edit, wrong width or broken undo |
| C | Ending token → whole-project review → pinned answer → first scene → Ghost and draft | Future token in actual model input |
| D | Duplicate clause → hover → annotation edit → branch → delete → undo → reopen | Wrong quote, note lost, leaked metadata or focus theft |
| E | External edit → compare → change again → preserve both → open recovery copy | Stale overwrite, accidental push or mixed save generations |
| F | Verified import → corrupt file → revoke access → output failure after staging | Previous project or destination changed on failure |

**Evidence row** per run: task, screen, decision, SHA, executable hash, reference version, fixture, build configuration, OS and device, state, expected result, observed result, artifact path, reviewer, pass/fail/unverified/excluded and reason. Only an explicit owner decision may mark something excluded. Every bug discovered in these paths receives a reproducing test before correction.

## Reference freeze

### T01 · Freeze references and entry routes

**Needs** —　·　**Screens** all　·　D01 D02 D03 D04 D05

- Read the supplied `AGENTS.md` contract
- Inspect or modify `.stitch/DESIGN.md`
- Inspect or modify `docs/design/DESIGN.md`
- Inspect or modify `Sources/PurloryWorkspaceUI/AppCommands.swift`
- Create `docs/verification/stitch-coverage.md`
- Test `Tests/PurloryCoreTests/WorkspaceBehaviorContractTests.swift`

**Integration boundary**　Inventory all 26 node IDs. Remove the legacy import route from a scratch inventory and confirm the comparison fails.

- [ ] Add this first contract check in `WorkspaceBehaviorContractTests`. Also reproduce the integration failure above using the existing fixture. Keep the integration assertion after the helper passes.

```swift
func testMigration01() {
    XCTAssertTrue(missingRoutes(["legacy","restore"], reachable: ["restore"]) == ["legacy"])
}
```

- [ ] Run `swift test --filter WorkspaceBehaviorContractTests/testMigration01`. Confirm the missing contract or incorrect behavior, then require a real failing assertion against the old implementation. Zero matching tests is a failure.
- [ ] Use this minimal policy as a starting point. Consume it at the production boundary or exercise its equivalent directly in the existing implementation.

```swift
func missingRoutes(_ previous: Set<String>, reachable: Set<String>) -> Set<String> { previous.subtracting(reachable) }
```

- [ ] Capture live resources and review the full cascade and scripts. Record source order, computed values, sibling ownership, pseudo states and every motion token per element.
- [ ] Cross-check old commands against new destinations, including recovery, library and source mode. Reconcile user deviations with reference owners before changing UI.
- [ ] Attach the reference manifest and evidence paths without storing signed URLs or manuscripts. If resources are missing, continue nonvisual work only.
- [ ] Repeat the focused check and run `swift test --filter WorkspaceBehaviorContractTests`. Expected result — All screen rows resolve to an owner and a verification route. Missing official assets stay explicitly unverified.
- [ ] Review the scoped diff and commit only reviewed hunks once all associated gates pass.

```bash
git diff --check
git diff -- .stitch/DESIGN.md docs/design/DESIGN.md Sources/PurloryWorkspaceUI/AppCommands.swift docs/verification/stitch-coverage.md Tests/PurloryCoreTests/WorkspaceBehaviorContractTests.swift
git diff --cached --stat
git diff --cached --check
git commit -m "test: freeze references and entry routes"
```


## Editor ownership and spatial shell

### T02 · Preserve binder width after a split closes

**Needs** T01　·　**Screens** 03 04　·　D13

- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/SpatialWorkspaceGeometry.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/SpatialWorkspaceLayout.swift`
- Inspect or modify `Tests/PurloryCoreTests/FramedWorkspaceTests.swift`
- Test `Tests/PurloryCoreTests/SpatialWorkspaceTests.swift`

**Integration boundary**　Start at 1440 pt with binder 254 and two fixed paper widths. Close either paper. The first column must remain 254.

- [ ] Add this first contract check in `SpatialWorkspaceTests`. Also reproduce the integration failure above using the existing fixture. Keep the integration assertion after the helper passes.

```swift
func testMigration02() {
    XCTAssertTrue(surplusRecipients(editorial: [1], flexible: []) == [1])
}
```

- [ ] Run `swift test --filter SpatialWorkspaceTests/testMigration02`. Confirm the missing contract or incorrect behavior, then require a real failing assertion against the old implementation. Zero matching tests is a failure.
- [ ] Use this minimal policy as a starting point. Consume it at the production boundary or exercise its equivalent directly in the existing implementation.

```swift
func surplusRecipients(editorial: [Int], flexible: [Int]) -> [Int] { flexible.isEmpty ? editorial : flexible }
```

- [ ] Compare the four existing dirty files with main without resetting them. Reproduce both close and merge regressions on a clean base before integrating their reviewed diff.
- [ ] Normalize after close, move, merge, restore and layout undo. Clear the sole paper width and distribute excess to editorial columns before any navigator fallback.
- [ ] Check custom widths and a tools-only intermediate layout. Preserve divider resistance and saved preferences.
- [ ] Repeat the focused check and run `swift test --filter SpatialWorkspaceTests`. Expected result — Run the three locally proposed regressions plus drag, layout undo and narrow resize. No duplicate patch or discarded work.
- [ ] Review the scoped diff and commit only reviewed hunks once all associated gates pass.

```bash
git diff --check
git diff -- Sources/PurloryWorkspaceUI/Workspace/SpatialWorkspaceGeometry.swift Sources/PurloryWorkspaceUI/Workspace/SpatialWorkspaceLayout.swift Tests/PurloryCoreTests/FramedWorkspaceTests.swift Tests/PurloryCoreTests/SpatialWorkspaceTests.swift
git diff --cached --stat
git diff --cached --check
git commit -m "fix: preserve binder width after a split closes"
```


### T03 · Introduce stable view identity and layout decoding

**Needs** T02　·　**Screens** 03 04 07　·　D12 D13

- Create `Sources/PurloryWorkspaceUI/Workspace/ManuscriptViewID.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/SpatialWorkspaceLayout.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/SpatialWorkspaceController.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/SpatialWorkspaceGeometry.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/SpatialWorkspaceCanvas.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/SpatialManilaTabBar.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/SpatialTileHeader.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/WorkspaceShellView.swift`
- Test `Tests/PurloryCoreTests/SpatialWorkspaceControllerTests.swift`

**Integration boundary**　Decode a version 1 preference with A and B. Give A two occurrences. Moving or closing A2 must leave A1 and B intact.

- [ ] Add this first contract check in `SpatialWorkspaceControllerTests`. Also reproduce the integration failure above using the existing fixture. Keep the integration assertion after the helper passes.

```swift
func testMigration03() {
    XCTAssertTrue(Set([ManuscriptViewID(), ManuscriptViewID()]).count == 2)
}
```

- [ ] Run `swift test --filter SpatialWorkspaceControllerTests/testMigration03`. Confirm the missing contract or incorrect behavior, then require a real failing assertion against the old implementation. Zero matching tests is a failure.
- [ ] Use this minimal policy as a starting point. Consume it at the production boundary or exercise its equivalent directly in the existing implementation.

```swift
struct ManuscriptViewID: Codable, Hashable, Sendable { let rawValue: UUID; init(_ id: UUID = UUID()) { rawValue = id } }
```

- [ ] Add an occurrence UUID and a document key to each tab. Keep old enum payloads behind an explicit v1 decoder. Resolve drag, target frame, tile host and selected tab by occurrence ID.
- [ ] Write v2 to a separate preference key only after successful round trip. Preserve v1 bytes. Reject duplicate occurrence IDs, remove missing documents and select the nearest valid tab.
- [ ] Distinguish unique document enumeration for save and export from occurrence enumeration for layout. Keep the duplicate-open command disabled until task 06.
- [ ] Repeat the focused check and run `swift test --filter SpatialWorkspaceControllerTests`. Expected result — Old layouts round-trip. Two views produce distinct frame and host keys while project order and unique manuscript count remain unchanged.
- [ ] Review the scoped diff and commit only reviewed hunks once all associated gates pass.

```bash
git diff --check
git diff -- Sources/PurloryWorkspaceUI/Workspace/ManuscriptViewID.swift Sources/PurloryWorkspaceUI/Workspace/SpatialWorkspaceLayout.swift Sources/PurloryWorkspaceUI/Workspace/SpatialWorkspaceController.swift Sources/PurloryWorkspaceUI/Workspace/SpatialWorkspaceGeometry.swift Sources/PurloryWorkspaceUI/Workspace/SpatialWorkspaceCanvas.swift Sources/PurloryWorkspaceUI/Workspace/SpatialManilaTabBar.swift Sources/PurloryWorkspaceUI/Workspace/SpatialTileHeader.swift Sources/PurloryWorkspaceUI/Workspace/WorkspaceShellView.swift Tests/PurloryCoreTests/SpatialWorkspaceControllerTests.swift
git diff --cached --stat
git diff --cached --check
git commit -m "feat: introduce stable view identity and layout decoding"
```


### T04 · Register every surface and route focus precisely

**Needs** T03　·　**Screens** 03 04 07 08　·　D12 D15 D18 D19

- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/ProjectNavigatorView.swift`
- Create `Sources/PurloryWorkspaceUI/Workspace/EditorSurfaceRegistry.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Editor/PurloryBlockEditor.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Editor/ScriveningsSceneHostView.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/WorkspaceEditorInteraction.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Editor/OriginalSourceNavigation.swift`
- Test `Tests/PurloryCoreTests/ProjectEditorTransitionTests.swift`

**Integration boundary**　Register two native editors for A, focus A2 and detach A1. A2 must still receive search, paste and selection restoration.

- [ ] Add this first contract check in `ProjectEditorTransitionTests`. Also reproduce the integration failure above using the existing fixture. Keep the integration assertion after the helper passes.

```swift
func testMigration04() {
    XCTAssertTrue(!ownsRegistration(UUID(), current: UUID()))
}
```

- [ ] Run `swift test --filter ProjectEditorTransitionTests/testMigration04`. Confirm the missing contract or incorrect behavior, then require a real failing assertion against the old implementation. Zero matching tests is a failure.
- [ ] Use this minimal policy as a starting point. Consume it at the production boundary or exercise its equivalent directly in the existing implementation.

```swift
func ownsRegistration(_ token: UUID, current: UUID?) -> Bool { current == token }
```

- [ ] Use a weak registry indexed by view ID and a reverse document index. Remove only the expected registration on detach. Keep legacy document lookup deterministic during transition.
- [ ] Capture the active occurrence before menu focus changes. Scope focus, title edits, hover, decorations, jump and Ghost requests to that occurrence.
- [ ] For passive controls refuse first responder. Defer target changes while marked text exists. Retire subscriptions on detachment and project switch.
- [ ] Repeat the focused check and run `swift test --filter ProjectEditorTransitionTests`. Expected result — Closing a hidden host cannot clear another registration. Switching projects drops late focus and jump requests.
- [ ] Review the scoped diff and commit only reviewed hunks once all associated gates pass.

```bash
git diff --check
git diff -- Sources/PurloryWorkspaceUI/Workspace/ProjectNavigatorView.swift Sources/PurloryWorkspaceUI/Workspace/EditorSurfaceRegistry.swift Sources/PurloryWorkspaceUI/Editor/PurloryBlockEditor.swift Sources/PurloryWorkspaceUI/Editor/ScriveningsSceneHostView.swift Sources/PurloryWorkspaceUI/Workspace/WorkspaceEditorInteraction.swift Sources/PurloryWorkspaceUI/Editor/OriginalSourceNavigation.swift Tests/PurloryCoreTests/ProjectEditorTransitionTests.swift
git diff --cached --stat
git diff --cached --check
git commit -m "feat: register every surface and route focus precisely"
```


### T05 · Publish one edit and undo it once

**Needs** T04　·　**Screens** 03 04 07 08　·　D12 D18 D19

- Create `Sources/PurloryWorkspaceUI/Workspace/DocumentEditCoordinator.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/WorkspaceDocumentTransaction.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Project/ProjectSession.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Project/ProjectDocumentEdit.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Editor/PurloryBlockEditor.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Editor/EditorSerializationCache.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Editor/BlockTextView+Input.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/WorkspaceParagraphTransfer.swift`
- Test `Tests/PurloryCoreTests/SpatialDocumentEditingTests.swift`

**Integration boundary**　Type Hangul into A1, undo in A2, redo in A1, flush and reload. Assert one committed edit per action and no echo into the origin.

- [ ] Add this first contract check in `SpatialDocumentEditingTests`. Also reproduce the integration failure above using the existing fixture. Keep the integration assertion after the helper passes.

```swift
func testMigration05() {
    XCTAssertTrue(!acceptsEdit(epoch: 2, live: 2, base: 7, revision: 8, peerMarked: false))
}
```

- [ ] Run `swift test --filter SpatialDocumentEditingTests/testMigration05`. Confirm the missing contract or incorrect behavior, then require a real failing assertion against the old implementation. Zero matching tests is a failure.
- [ ] Use this minimal policy as a starting point. Consume it at the production boundary or exercise its equivalent directly in the existing implementation.

```swift
func acceptsEdit(epoch: UInt64, live: UInt64, base: UInt64, revision: UInt64, peerMarked: Bool) -> Bool { epoch == live && base == revision && !peerMarked }
```

- [ ] Use a document-scoped command owner with one undo history. Keep marked text local. Validate epoch, expected immutable source and origin view before accepting committed source deltas.
- [ ] Apply the accepted change once to ProjectSession. Fan out only the affected ranges to other live renderers with callback and native undo registration suppressed. Restore selection using transformed source ranges and a visible source anchor.
- [ ] Bridge native typing groups, attachment edits, Ghost and multi-document transactions. Group inverse edits once per document. Guard all sibling compositions before mutation. On a revision gap resynchronize a safe snapshot outside composition.
- [ ] Repeat the focused check and run `swift test --filter SpatialDocumentEditingTests`. Expected result — A1 and A2 converge before autosave. No second undo record, whole-document parse per key, lost IME text or edits sent to B.
- [ ] Review the scoped diff and commit only reviewed hunks once all associated gates pass.

```bash
git diff --check
git diff -- Sources/PurloryWorkspaceUI/Workspace/DocumentEditCoordinator.swift Sources/PurloryWorkspaceUI/Workspace/WorkspaceDocumentTransaction.swift Sources/PurloryWorkspaceUI/Project/ProjectSession.swift Sources/PurloryWorkspaceUI/Project/ProjectDocumentEdit.swift Sources/PurloryWorkspaceUI/Editor/PurloryBlockEditor.swift Sources/PurloryWorkspaceUI/Editor/EditorSerializationCache.swift Sources/PurloryWorkspaceUI/Editor/BlockTextView+Input.swift Sources/PurloryWorkspaceUI/Workspace/WorkspaceParagraphTransfer.swift Tests/PurloryCoreTests/SpatialDocumentEditingTests.swift
git diff --cached --stat
git diff --cached --check
git commit -m "feat: publish one edit and undo it once"
```


### T06 · Expose editable duplicate views

**Needs** T05　·　**Screens** 03 04　·　D12 D13 D22

- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/SpatialWorkspaceController.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/ProjectNavigatorTree.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/WorkspaceDocumentMenu.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/SpatialWorkspaceCanvas.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/WorkspaceQuickCommandPanel.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/AppCommands.swift`
- Test `Tests/PurloryCoreTests/FramedWorkspaceTests.swift`

**Integration boundary**　Invoke Open Beside on the only open document A. Expect two independently scrollable editors and one manuscript in storage.

- [ ] Add this first contract check in `FramedWorkspaceTests`. Also reproduce the integration failure above using the existing fixture. Keep the integration assertion after the helper passes.

```swift
func testMigration06() {
    XCTAssertTrue(({ let existing = Set([UUID()]); return !existing.contains(allocateBeside(existing: existing)) })())
}
```

- [ ] Run `swift test --filter FramedWorkspaceTests/testMigration06`. Confirm the missing contract or incorrect behavior, then require a real failing assertion against the old implementation. Zero matching tests is a failure.
- [ ] Use this minimal policy as a starting point. Consume it at the production boundary or exercise its equivalent directly in the existing implementation.

```swift
func allocateBeside(existing: Set<UUID>) -> UUID { var id = UUID(); while existing.contains(id) { id = UUID() }; return id }
```

- [ ] Remove the same-document refusal in openBeside. Ordinary Open prefers the active matching occurrence. Explicit Open Beside allocates a new occurrence adjacent to the requester.
- [ ] Route source comparisons and document results through the same live renderer with validated source ranges. Preserve the original return point and never make historical snapshots editable.
- [ ] Test both directions of closing, moving a duplicate into a tab and reopening a restored layout. Treat a second macOS window as a separate pending decision.
- [ ] Repeat the focused check and run `swift test --filter FramedWorkspaceTests`. Expected result — In two views of the same novel, edits mirror while top visible text differs. Closing either does not trash, duplicate or reorder the document.
- [ ] Review the scoped diff and commit only reviewed hunks once all associated gates pass.

```bash
git diff --check
git diff -- Sources/PurloryWorkspaceUI/Workspace/SpatialWorkspaceController.swift Sources/PurloryWorkspaceUI/Workspace/ProjectNavigatorTree.swift Sources/PurloryWorkspaceUI/Workspace/WorkspaceDocumentMenu.swift Sources/PurloryWorkspaceUI/Workspace/SpatialWorkspaceCanvas.swift Sources/PurloryWorkspaceUI/Workspace/WorkspaceQuickCommandPanel.swift Sources/PurloryWorkspaceUI/AppCommands.swift Tests/PurloryCoreTests/FramedWorkspaceTests.swift
git diff --cached --stat
git diff --cached --check
git commit -m "feat: expose editable duplicate views"
```


### T07 · Replace the active tool in one host

Also modify `Tests/PurloryCoreTests/SpatialWorkspaceTests.swift` to preserve the distinct tab and single-tool invariants.
**Needs** T04　·　**Screens** 03 10 11 12 13 14 15 21 22　·　D14 D15 D24

- Create `Sources/PurloryWorkspaceUI/Workspace/WorkspaceToolRoute.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/WorkspaceShellView.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/SpatialWorkspaceController.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/SpatialWorkspaceLayout.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/WorkspacePouchController.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/WorkspacePouchTools.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/WorkspaceMiniRail.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/ProjectNavigatorTree.swift`
- Inspect or modify `Tests/PurloryCoreTests/WorkspaceCommandPaletteTests.swift`
- Test `Tests/PurloryCoreTests/WorkspaceRoutingTests.swift`

**Integration boundary**　Switch versions → characters → notes → versions while two papers are open. At most one inspector remains and its unsaved draft survives.

- [ ] Add this first contract check in `WorkspaceRoutingTests`. Also reproduce the integration failure above using the existing fixture. Keep the integration assertion after the helper passes.

```swift
func testMigration07() {
    XCTAssertTrue(nextTool(current: "versions", requested: "characters") == "characters")
}
```

- [ ] Run `swift test --filter WorkspaceRoutingTests/testMigration07`. Confirm the missing contract or incorrect behavior, then require a real failing assertion against the old implementation. Zero matching tests is a failure.
- [ ] Use this minimal policy as a starting point. Consume it at the production boundary or exercise its equivalent directly in the existing implementation.

```swift
func nextTool<T: Equatable>(current: T?, requested: T) -> T? { current == requested ? nil : requested }
```

- [ ] Route all peer tools through one optional destination. Separate the binder, papers, transient selection UI, system sheets and search overlay from this slot.
- [ ] Store per-project draft and filter state outside transient views. Cancel old async work and keep a pending destructive operation from being silently replaced.
- [ ] Update the three-tool assertion in SpatialWorkspaceTests in this same change. Migrate multi-tool preferences to one active destination. Verify one Escape consumes one layer. Rewrite obsolete simultaneous-tool expectations only after preserving focus assertions.
- [ ] Repeat the focused check and run `swift test --filter WorkspaceRoutingTests`. Expected result — A switch preserves editor instance, composition, undo, scroll, tool draft and binder width. No detached replacement rail.
- [ ] Review the scoped diff and commit only reviewed hunks once all associated gates pass.

```bash
git diff --check
git diff -- Sources/PurloryWorkspaceUI/Workspace/WorkspaceToolRoute.swift Sources/PurloryWorkspaceUI/Workspace/WorkspaceShellView.swift Sources/PurloryWorkspaceUI/Workspace/SpatialWorkspaceController.swift Sources/PurloryWorkspaceUI/Workspace/SpatialWorkspaceLayout.swift Sources/PurloryWorkspaceUI/Workspace/WorkspacePouchController.swift Sources/PurloryWorkspaceUI/Workspace/WorkspacePouchTools.swift Sources/PurloryWorkspaceUI/Workspace/WorkspaceMiniRail.swift Sources/PurloryWorkspaceUI/Workspace/ProjectNavigatorTree.swift Tests/PurloryCoreTests/WorkspaceCommandPaletteTests.swift Tests/PurloryCoreTests/WorkspaceRoutingTests.swift
git diff --cached --stat
git diff --cached --check
git commit -m "feat: replace the active tool in one host"
```


### T08 · Reconcile shell motion and responsive focus

**Needs** T06 · T07　·　**Screens** 03 04 08 19　·　D02 D03 D13 D14 D15 D37

- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/WorkspaceShellView.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/WorkspaceDisplayClock.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/SpatialWorkspaceCanvas.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/WorkspaceMiniRail.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/WorkspaceThemeWaveOverlay.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/WorkspaceLiquidGlass.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Editor/BlockTextView+Input.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Theme.swift`
- Test `Tests/PurloryCoreTests/WorkspaceMotionContinuityTests.swift`

**Integration boundary**　Sample a collapse, reverse at half progress and type during reversal. Assert continuous frames and zero intermediate container-width changes.

- [ ] Add this first contract check in `WorkspaceMotionContinuityTests`. Also reproduce the integration failure above using the existing fixture. Keep the integration assertion after the helper passes.

```swift
func testMigration08() {
    XCTAssertTrue(!needsWidthCommit(animating: true, applied: 620, target: 445))
}
```

- [ ] Run `swift test --filter WorkspaceMotionContinuityTests/testMigration08`. Confirm the missing contract or incorrect behavior, then require a real failing assertion against the old implementation. Zero matching tests is a failure.
- [ ] Use this minimal policy as a starting point. Consume it at the production boundary or exercise its equivalent directly in the existing implementation.

```swift
func needsWidthCommit(animating: Bool, applied: CGFloat, target: CGFloat) -> Bool { !animating && target.isFinite && target > 0 && applied != target }
```

- [ ] Compare every reference measurement to the AppKit frame. Drive binder, rail and stage from the existing single display clock and retarget from presentation values.
- [ ] Separate focused-writing state from idle auto-hide and pointer peek. Reapply pre-focus layout on exit. Use an overlay when the agreed width budget cannot hold a dock.
- [ ] Defer line reflow until settlement, preserving visible text through resize. Respect Reduce Motion, Reduce Transparency and Increase Contrast independently. Verify the theme wave and traffic lights in both directions.
- [ ] Repeat the focused check and run `swift test --filter WorkspaceMotionContinuityTests`. Expected result — No rewrap while animating, at most one width commit at settle, no cursor jump on reversal. Compare frame-inclusive states against approved references.
- [ ] Review the scoped diff and commit only reviewed hunks once all associated gates pass.

```bash
git diff --check
git diff -- Sources/PurloryWorkspaceUI/Workspace/WorkspaceShellView.swift Sources/PurloryWorkspaceUI/Workspace/WorkspaceDisplayClock.swift Sources/PurloryWorkspaceUI/Workspace/SpatialWorkspaceCanvas.swift Sources/PurloryWorkspaceUI/Workspace/WorkspaceMiniRail.swift Sources/PurloryWorkspaceUI/Workspace/WorkspaceThemeWaveOverlay.swift Sources/PurloryWorkspaceUI/Workspace/WorkspaceLiquidGlass.swift Sources/PurloryWorkspaceUI/Editor/BlockTextView+Input.swift Sources/PurloryWorkspaceUI/Theme.swift Tests/PurloryCoreTests/WorkspaceMotionContinuityTests.swift
git diff --cached --stat
git diff --cached --check
git commit -m "feat: reconcile shell motion and responsive focus"
```


## Commands, search and annotations

### T09 · Unify command resolution and help

**Needs** T04 · T07　·　**Screens** 05 07 09 19 24　·　D04 D20 D21 D39

- Create `Sources/PurloryWorkspaceUI/Workspace/CommandCatalog.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/AppCommands.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/SettingsView.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/ProjectNavigatorView.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/WorkspaceCommandSearch.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/WorkspaceQuickCommandPanel.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Editor/BlockTextView+Input.swift`
- Test `Tests/PurloryCoreTests/ProjectCommandRoutingTests.swift`

**Integration boundary**　Across title, search and manuscript inputs, send Command-F, Option-Up and Shift-Command-K. Resolve each once and leave marked input untouched.

- [ ] Add this first contract check in `ProjectCommandRoutingTests`. Also reproduce the integration failure above using the existing fixture. Keep the integration assertion after the helper passes.

```swift
func testMigration09() {
    XCTAssertTrue(!routeFind(isMarked: true, editorOwnsCommand: true))
}
```

- [ ] Run `swift test --filter ProjectCommandRoutingTests/testMigration09`. Confirm the missing contract or incorrect behavior, then require a real failing assertion against the old implementation. Zero matching tests is a failure.
- [ ] Use this minimal policy as a starting point. Consume it at the production boundary or exercise its equivalent directly in the existing implementation.

```swift
func routeFind(isMarked: Bool, editorOwnsCommand: Bool) -> Bool { editorOwnsCommand && !isMarked }
```

- [ ] Inventory selectors, menu bindings, key equivalents and responder chain before replacing any route. Command-F is the canonical find entry. Preserve safe existing keys elsewhere.
- [ ] Generate palette and help rows from the same enabled command descriptors. Keep category filters. Resolve the Option-arrow text navigation collision explicitly.
- [ ] Confirm menu-only recovery, library access, manuscript source and print still work with AI off. Record decisions on legacy search aliases before removal.
- [ ] Repeat the focused check and run `swift test --filter ProjectCommandRoutingTests`. Expected result — No double execution. Search-field, title and marked-text events remain local. Every help row has an executable destination or an explicit disabled reason.
- [ ] Review the scoped diff and commit only reviewed hunks once all associated gates pass.

```bash
git diff --check
git diff -- Sources/PurloryWorkspaceUI/Workspace/CommandCatalog.swift Sources/PurloryWorkspaceUI/AppCommands.swift Sources/PurloryWorkspaceUI/SettingsView.swift Sources/PurloryWorkspaceUI/Workspace/ProjectNavigatorView.swift Sources/PurloryWorkspaceUI/Workspace/WorkspaceCommandSearch.swift Sources/PurloryWorkspaceUI/Workspace/WorkspaceQuickCommandPanel.swift Sources/PurloryWorkspaceUI/Editor/BlockTextView+Input.swift Tests/PurloryCoreTests/ProjectCommandRoutingTests.swift
git diff --cached --stat
git diff --cached --check
git commit -m "feat: unify command resolution and help"
```


### T10 · Stream document hits before project hits

**Needs** T06 · T09　·　**Screens** 04 09 24　·　D20 D21 D22

- Create `Sources/PurloryWorkspaceUI/Workspace/ProgressiveSearchSession.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/ProjectSearch.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/WorkspaceCommandSearch.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/WorkspaceQuickCommandPanel.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/WorkspaceSearchPane.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/SpatialWorkspaceController.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Editor/EditorSearchJump.swift`
- Test `Tests/PurloryCoreTests/ProjectSearchTests.swift`

**Integration boundary**　Delay search A until after B. Emit B project results before its local results. Only B appears, local first, without moving the chosen row.

- [ ] Add this first contract check in `ProjectSearchTests`. Also reproduce the integration failure above using the existing fixture. Keep the integration assertion after the helper passes.

```swift
func testMigration10() {
    XCTAssertTrue(({ var b = SearchBatch<String>(); b.append(["A:1","A:5"]); b.append(["B:2","A:1"]); return b.rows == ["A:1","A:5","B:2"] })())
}
```

- [ ] Run `swift test --filter ProjectSearchTests/testMigration10`. Confirm the missing contract or incorrect behavior, then require a real failing assertion against the old implementation. Zero matching tests is a failure.
- [ ] Use this minimal policy as a starting point. Consume it at the production boundary or exercise its equivalent directly in the existing implementation.

```swift
struct SearchBatch<Key: Hashable> { var seen = Set<Key>(); var rows: [Key] = []; mutating func append(_ hits: [Key]) { for hit in hits where seen.insert(hit).inserted { rows.append(hit) } } }
```

- [ ] Freeze query, origin view, runtime generation and revision. Search the committed active document first, then page other eligible project documents off-main. Hold early remote-scope results behind the local boundary.
- [ ] Use document ID, revision and source range per occurrence. ProjectSearch currently pages unique documents. Expand matches only on requested pages and avoid duplicate current-document hits.
- [ ] Batch UI publication, preserve selection by ID, cancel stale tasks, suppress Enter while composing, distinguish pending from empty and test Escape versus explicit jump.
- [ ] Repeat the focused check and run `swift test --filter ProjectSearchTests`. Expected result — With A open twice, A has 3 hits and B has 2. Show 3 then 5, including repeated text at distinct offsets. No hit from trash, another project or stale generation.
- [ ] Review the scoped diff and commit only reviewed hunks once all associated gates pass.

```bash
git diff --check
git diff -- Sources/PurloryWorkspaceUI/Workspace/ProgressiveSearchSession.swift Sources/PurloryWorkspaceUI/Workspace/ProjectSearch.swift Sources/PurloryWorkspaceUI/Workspace/WorkspaceCommandSearch.swift Sources/PurloryWorkspaceUI/Workspace/WorkspaceQuickCommandPanel.swift Sources/PurloryWorkspaceUI/Workspace/WorkspaceSearchPane.swift Sources/PurloryWorkspaceUI/Workspace/SpatialWorkspaceController.swift Sources/PurloryWorkspaceUI/Editor/EditorSearchJump.swift Tests/PurloryCoreTests/ProjectSearchTests.swift
git diff --cached --stat
git diff --cached --check
git commit -m "feat: stream document hits before project hits"
```


### T11 · Persist separate per-document annotations

**Needs** T05　·　**Screens** 05 12 22　·　D16 D24 D28

- Create `Sources/PurloryFoundation/WriterAnnotation.swift`
- Create `Sources/PurloryWorkspaceUI/Project/AnnotationStore.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Project/ProjectSession.swift`
- Inspect or modify `Sources/PurloryStorage/ProjectUserDataKey.swift`
- Inspect or modify `Sources/PurloryStorage/VaultV2Layout.swift`
- Inspect or modify `Tests/PurloryStorageTests/ProjectUserDataTests.swift`
- Test `Tests/PurloryCoreTests/ProjectUserDataSessionTests.swift`

**Integration boundary**　Create two notes on identical text in two documents. Flush and reload, rebuild derived data and verify note IDs, original quotes and manuscript bytes.

- [ ] Add this first contract check in `ProjectUserDataSessionTests`. Also reproduce the integration failure above using the existing fixture. Keep the integration assertion after the helper passes.

```swift
func testMigration11() {
    XCTAssertTrue(annotationKey(UUID()).utf8.count == 53)
}
```

- [ ] Run `swift test --filter ProjectUserDataSessionTests/testMigration11`. Confirm the missing contract or incorrect behavior, then require a real failing assertion against the old implementation. Zero matching tests is a failure.
- [ ] Use this minimal policy as a starting point. Consume it at the production boundary or exercise its equivalent directly in the existing implementation.

```swift
func annotationKey(_ documentID: UUID) -> String { "annotations-" + documentID.uuidString.lowercased() + ".json" }
```

- [ ] Encode a schema-versioned envelope keyed by the persistent document UUID. Use the existing generic project userData path. Validate ownership, field bounds and schema before write. Preserve unknown bytes.
- [ ] Commit source revision and related annotations in one consistent save snapshot. Add conditional rollback on failure. Keep dirty edits and retry on partial writes. Exercise regular projects and Vault v2.
- [ ] Keep standalone notes, legacy writer records and derived review items separate. Test backup, restore, migration, trash, undo and copy with a remapped document ID.
- [ ] Repeat the focused check and run `swift test --filter ProjectUserDataSessionTests`. Expected result — A crash or failed save reopens either a consistent previous state or the verified new state. No annotation text appears in Markdown, diagnostics logs or cache cleanup.
- [ ] Review the scoped diff and commit only reviewed hunks once all associated gates pass.

```bash
git diff --check
git diff -- Sources/PurloryFoundation/WriterAnnotation.swift Sources/PurloryWorkspaceUI/Project/AnnotationStore.swift Sources/PurloryWorkspaceUI/Project/ProjectSession.swift Sources/PurloryStorage/ProjectUserDataKey.swift Sources/PurloryStorage/VaultV2Layout.swift Tests/PurloryStorageTests/ProjectUserDataTests.swift Tests/PurloryCoreTests/ProjectUserDataSessionTests.swift
git diff --cached --stat
git diff --cached --check
git commit -m "feat: persist separate per-document annotations"
```


### T12 · Transform anchors through real source edits

**Needs** T11　·　**Screens** 05 06 07 12 15 22　·　D12 D16 D22 D28

- Create `Sources/PurloryFoundation/AnnotationAnchorResolver.swift`
- Inspect or modify `Sources/PurloryFoundation/EvidenceAnchor.swift`
- Inspect or modify `Sources/PurloryFoundation/SourceAnchor.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Editor/EditorSerializationCache.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Editor/WritingEditorProjectionCapture.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/WorkspaceDocumentTransaction.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/WorkspaceParagraphTransfer.swift`
- Inspect or modify `Tests/PurloryFoundationTests/EvidenceAnchorTests.swift`
- Test `Tests/PurloryCoreTests/WorkspaceOriginalParagraphTests.swift`

**Integration boundary**　Anchor the second occurrence of identical prose. Delete it, keep the first, undo and restore an older revision. No automatic retarget to the survivor.

- [ ] Add this first contract check in `WorkspaceOriginalParagraphTests`. Also reproduce the integration failure above using the existing fixture. Keep the integration assertion after the helper passes.

```swift
func testMigration12() {
    XCTAssertTrue(unaffectedRange(NSRange(location: 5, length: 2), edit: NSRange(location: 1, length: 0), inserted: 3) == NSRange(location: 8, length: 2))
}
```

- [ ] Run `swift test --filter WorkspaceOriginalParagraphTests/testMigration12`. Confirm the missing contract or incorrect behavior, then require a real failing assertion against the old implementation. Zero matching tests is a failure.
- [ ] Use this minimal policy as a starting point. Consume it at the production boundary or exercise its equivalent directly in the existing implementation.

```swift
func unaffectedRange(_ anchor: NSRange, edit: NSRange, inserted: Int) -> NSRange? { guard anchor.location >= 0, edit.location >= 0, anchor.length > 0, edit.length >= 0, inserted >= 0, anchor.location <= Int.max - anchor.length, edit.location <= Int.max - edit.length, inserted <= Int.max - NSMaxRange(anchor) else { return nil }; if NSMaxRange(edit) <= anchor.location { return NSRange(location: anchor.location - edit.length + inserted, length: anchor.length) }; if edit.location >= NSMaxRange(anchor) { return anchor }; return nil }
```

- [ ] Map visible selection into canonical source UTF-16 coordinates. Reject split graphemes and ambiguous attachment mappings. Store immutable creation evidence alongside a mutable binding.
- [ ] Transform ranges from committed deltas and track explicit moves. Insertions before shift, after leave unchanged, interior changes revalidate. Full removal makes an orphan even if a duplicate remains.
- [ ] On an unknown revision require unique quote and supporting context. Offer manual relink on ambiguity. Save inverse anchor changes with text undo. Index by interval, avoiding a full scan per keystroke.
- [ ] Repeat the focused check and run `swift test --filter WorkspaceOriginalParagraphTests`. Expected result — Cover combining Hangul, emoji, CRLF, links, Markdown syntax, equations, repeated prose, paste and external reorder. Reflow alone never rewrites stored anchors.
- [ ] Review the scoped diff and commit only reviewed hunks once all associated gates pass.

```bash
git diff --check
git diff -- Sources/PurloryFoundation/AnnotationAnchorResolver.swift Sources/PurloryFoundation/EvidenceAnchor.swift Sources/PurloryFoundation/SourceAnchor.swift Sources/PurloryWorkspaceUI/Editor/EditorSerializationCache.swift Sources/PurloryWorkspaceUI/Editor/WritingEditorProjectionCapture.swift Sources/PurloryWorkspaceUI/Workspace/WorkspaceDocumentTransaction.swift Sources/PurloryWorkspaceUI/Workspace/WorkspaceParagraphTransfer.swift Tests/PurloryFoundationTests/EvidenceAnchorTests.swift Tests/PurloryCoreTests/WorkspaceOriginalParagraphTests.swift
git diff --cached --stat
git diff --cached --check
git commit -m "feat: transform anchors through real source edits"
```


### T13 · Add selection notes and per-view markers

**Needs** T07 · T08 · T12　·　**Screens** 03 05 12 22　·　D14 D16 D24 D28

- Inspect or modify `Sources/PurloryWorkspaceUI/Editor/SelectionToolbar.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Editor/EditorWorkspaceInteraction.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/WorkspaceEditorInteraction.swift`
- Create `Sources/PurloryWorkspaceUI/Workspace/AnnotationOverlay.swift`
- Create `Sources/PurloryWorkspaceUI/Workspace/AnnotationPopover.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/WorkspacePouchTools.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/ManuscriptVersionActions.swift`
- Test `Tests/PurloryCoreTests/LivingMarginWorkspaceTests.swift`

**Integration boundary**　Select a word and save a note. Hover the dot, edit it, jump from the scrollbar, and check both paper widths. No source change or second inspector.

- [ ] Add this first contract check in `LivingMarginWorkspaceTests`. Also reproduce the integration failure above using the existing fixture. Keep the integration assertion after the helper passes.

```swift
func testMigration13() {
    XCTAssertTrue(trackFraction(offset: 75, length: 100) == 0.75)
}
```

- [ ] Run `swift test --filter LivingMarginWorkspaceTests/testMigration13`. Confirm the missing contract or incorrect behavior, then require a real failing assertion against the old implementation. Zero matching tests is a failure.
- [ ] Use this minimal policy as a starting point. Consume it at the production boundary or exercise its equivalent directly in the existing implementation.

```swift
func trackFraction(offset: Int, length: Int) -> Double { guard length > 0 else { return 0 }; return Double(max(0, min(offset, length))) / Double(length) }
```

- [ ] Use the owner-provided marker position and the approved selection-bar slot. Take an immutable range before explicit note focus. Cancel blank drafts and keep failed drafts editable.
- [ ] Render one theme-aware dot per annotated paragraph, aligned to the first selected line. Group coincident marks, expose keyboard and VoiceOver access. Preview without focus and pin for editing on click.
- [ ] Compute visible anchors per renderer. Use a lightweight document overview index for scroll marks. Keep hit regions independent of native scrolling. Remove tracking and observers on reuse.
- [ ] Repeat the focused check and run `swift test --filter LivingMarginWorkspaceTests`. Expected result — At 230544 characters, scrolling does not remeasure the manuscript. Neither source serialization nor selection, IME, Ghost or undo changes on hover.
- [ ] Review the scoped diff and commit only reviewed hunks once all associated gates pass.

```bash
git diff --check
git diff -- Sources/PurloryWorkspaceUI/Editor/SelectionToolbar.swift Sources/PurloryWorkspaceUI/Editor/EditorWorkspaceInteraction.swift Sources/PurloryWorkspaceUI/Workspace/WorkspaceEditorInteraction.swift Sources/PurloryWorkspaceUI/Workspace/AnnotationOverlay.swift Sources/PurloryWorkspaceUI/Workspace/AnnotationPopover.swift Sources/PurloryWorkspaceUI/Workspace/WorkspacePouchTools.swift Sources/PurloryWorkspaceUI/Workspace/ManuscriptVersionActions.swift Tests/PurloryCoreTests/LivingMarginWorkspaceTests.swift
git diff --cached --stat
git diff --cached --check
git commit -m "feat: add selection notes and per-view markers"
```


## Editing and entry

### T14 · Preserve formatting and media semantics

**Needs** T09 · T12　·　**Screens** 05 06 18　·　D16 D17 D21 D36

- Inspect or modify `Sources/PurloryWorkspaceUI/Editor/SelectionToolbar.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Editor/ImageToolbar.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Editor/ImageBoxOverlay.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Editor/EditorAttachmentValues.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Editor/BlockTextView+Attachments.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Editor/BlockTextView+Codec.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Editor/MathPreviewView.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Export/MarkdownExporter.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Export/EpubExporter.swift`
- Test `Tests/PurloryCoreTests/ImageMetadataTests.swift`

**Integration boundary**　Insert one asset twice with different captions. Edit one, move the other, undo, toggle source and reopen. Check two captions and unchanged alt text.

- [ ] Add this first contract check in `ImageMetadataTests`. Also reproduce the integration failure above using the existing fixture. Keep the integration assertion after the helper passes.

```swift
func testMigration14() {
    XCTAssertTrue(CaptionBinding(occurrence: UUID(), asset: "a", caption: "one") != CaptionBinding(occurrence: UUID(), asset: "a", caption: "one"))
}
```

- [ ] Run `swift test --filter ImageMetadataTests/testMigration14`. Confirm the missing contract or incorrect behavior, then require a real failing assertion against the old implementation. Zero matching tests is a failure.
- [ ] Use this minimal policy as a starting point. Consume it at the production boundary or exercise its equivalent directly in the existing implementation.

```swift
struct CaptionBinding: Codable, Equatable { let occurrence: UUID; let asset: String; var caption: String }
```

- [ ] Route headings, lists, paragraph moves, inline marks and polish through the captured selection. Revalidate before applying and handle multi-paragraph boundaries.
- [ ] Identify each image occurrence independently of asset hashes. Keep alt, hover title, caption and original math source distinct. Version caption metadata and preserve previous image records.
- [ ] Define a round-trip representation with an explicit caption association before enabling writes. Export a visible caption once. Validate attachment anchors and media GC on delete and undo.
- [ ] Repeat the focused check and run `swift test --filter ImageMetadataTests`. Expected result — No double caption, lost formula, changed title, deleted shared asset or mutation against a stale selection. Caption persistence is a separate capability gate.
- [ ] Review the scoped diff and commit only reviewed hunks once all associated gates pass.

```bash
git diff --check
git diff -- Sources/PurloryWorkspaceUI/Editor/SelectionToolbar.swift Sources/PurloryWorkspaceUI/Editor/ImageToolbar.swift Sources/PurloryWorkspaceUI/Editor/ImageBoxOverlay.swift Sources/PurloryWorkspaceUI/Editor/EditorAttachmentValues.swift Sources/PurloryWorkspaceUI/Editor/BlockTextView+Attachments.swift Sources/PurloryWorkspaceUI/Editor/BlockTextView+Codec.swift Sources/PurloryWorkspaceUI/Editor/MathPreviewView.swift Sources/PurloryWorkspaceUI/Export/MarkdownExporter.swift Sources/PurloryWorkspaceUI/Export/EpubExporter.swift Tests/PurloryCoreTests/ImageMetadataTests.swift
git diff --cached --stat
git diff --cached --check
git commit -m "feat: preserve formatting and media semantics"
```


### T15 · Keep scene boundaries and resume anchors

**Needs** T06 · T12　·　**Screens** 01 07 22　·　D18 D23 D29

- Inspect or modify `Sources/PurloryWorkspaceUI/Editor/ScriveningsController.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Editor/ScriveningsSceneHostView.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Editor/ScriveningsView.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Editor/PurloryBlockEditor.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Editor/OriginalSourceNavigation.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Onboarding/ProjectStartupCoordinator.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/WorkspacePouchTools.swift`
- Test `Tests/PurloryCoreTests/ProjectEditorTransitionTests.swift`

**Integration boundary**　Edit scene B mid-paragraph, inspect A, close, reopen and resume B. Backspace at a boundary must not join documents.

- [ ] Add this first contract check in `ProjectEditorTransitionTests`. Also reproduce the integration failure above using the existing fixture. Keep the integration assertion after the helper passes.

```swift
func testMigration15() {
    XCTAssertTrue(resumePoint(lastEdit: 70, candidate: 0, isWriting: false) == 70)
}
```

- [ ] Run `swift test --filter ProjectEditorTransitionTests/testMigration15`. Confirm the missing contract or incorrect behavior, then require a real failing assertion against the old implementation. Zero matching tests is a failure.
- [ ] Use this minimal policy as a starting point. Consume it at the production boundary or exercise its equivalent directly in the existing implementation.

```swift
func resumePoint<T>(lastEdit: T?, candidate: T, isWriting: Bool) -> T? { isWriting ? candidate : lastEdit }
```

- [ ] Reuse per-scene view registrations. Prevent cross-document deletion, replacement and implicit joins. Keep divider and saved-state metadata out of source.
- [ ] Record last committed writing position separately from navigation history and end-of-document commands. Verify project, document and quote on restore.
- [ ] On deletion or lost access show the accessible project selection. Label source excerpts separately from summaries. Preserve positions across scene virtualization.
- [ ] Repeat the focused check and run `swift test --filter ProjectEditorTransitionTests`. Expected result — Reopening never activates another project silently. Switching to or from the continuous stream preserves undo and selected scene.
- [ ] Review the scoped diff and commit only reviewed hunks once all associated gates pass.

```bash
git diff --check
git diff -- Sources/PurloryWorkspaceUI/Editor/ScriveningsController.swift Sources/PurloryWorkspaceUI/Editor/ScriveningsSceneHostView.swift Sources/PurloryWorkspaceUI/Editor/ScriveningsView.swift Sources/PurloryWorkspaceUI/Editor/PurloryBlockEditor.swift Sources/PurloryWorkspaceUI/Editor/OriginalSourceNavigation.swift Sources/PurloryWorkspaceUI/Onboarding/ProjectStartupCoordinator.swift Sources/PurloryWorkspaceUI/Workspace/WorkspacePouchTools.swift Tests/PurloryCoreTests/ProjectEditorTransitionTests.swift
git diff --cached --stat
git diff --cached --check
git commit -m "feat: keep scene boundaries and resume anchors"
```


### T16 · Restore safe onboarding and mode changes

**Needs** T15　·　**Screens** 01 01-2 01-3 01-4 22　·　D06 D07 D08 D29

- Inspect or modify `Sources/PurloryWorkspaceUI/Onboarding/FirstRunState.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Onboarding/FirstRunView.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Onboarding/ProjectCreationCoordinator.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Onboarding/ProjectStartupCoordinator.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Project/ProjectSession.swift`
- Inspect or modify `Sources/PurloryFoundation/WritingMode.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Settings.swift`
- Test `Tests/PurloryCoreTests/FirstRunStateTests.swift`

**Integration boundary**　Use two same-title projects, revoke access to one and filter it out. Ensure its excerpt disappears and a stale selection cannot open.

- [ ] Add this first contract check in `FirstRunStateTests`. Also reproduce the integration failure above using the existing fixture. Keep the integration assertion after the helper passes.

```swift
func testMigration16() {
    XCTAssertTrue(!mayOpenRecent(selected: UUID(), visible: [], authorized: true))
}
```

- [ ] Run `swift test --filter FirstRunStateTests/testMigration16`. Confirm the missing contract or incorrect behavior, then require a real failing assertion against the old implementation. Zero matching tests is a failure.
- [ ] Use this minimal policy as a starting point. Consume it at the production boundary or exercise its equivalent directly in the existing implementation.

```swift
func mayOpenRecent(selected: UUID?, visible: Set<UUID>, authorized: Bool) -> Bool { authorized && selected.map(visible.contains) == true }
```

- [ ] Fetch recent metadata outside the editor path after authorization. Respect hidden excerpts, missing volumes, favorites and empty recents. Revalidate on activation.
- [ ] Make fiction and general previews non-mutating until explicit confirmation. Guard double submit and failure. Toggle mode without removing fiction data or renaming document kinds.
- [ ] Initialize new projects with suggestions disabled. Preserve existing user choices. Exercise first Hangul input, mode round trip and save without a model.
- [ ] Repeat the focused check and run `swift test --filter FirstRunStateTests`. Expected result — No hidden excerpt leaks after revocation, duplicate project on double click, entry loss on mode switch or model initialization before consent.
- [ ] Review the scoped diff and commit only reviewed hunks once all associated gates pass.

```bash
git diff --check
git diff -- Sources/PurloryWorkspaceUI/Onboarding/FirstRunState.swift Sources/PurloryWorkspaceUI/Onboarding/FirstRunView.swift Sources/PurloryWorkspaceUI/Onboarding/ProjectCreationCoordinator.swift Sources/PurloryWorkspaceUI/Onboarding/ProjectStartupCoordinator.swift Sources/PurloryWorkspaceUI/Project/ProjectSession.swift Sources/PurloryFoundation/WritingMode.swift Sources/PurloryWorkspaceUI/Settings.swift Tests/PurloryCoreTests/FirstRunStateTests.swift
git diff --cached --stat
git diff --cached --check
git commit -m "feat: restore safe onboarding and mode changes"
```


## Local intelligence and review

### T17 · Separate project consent from model availability

**Needs** T16　·　**Screens** 01-4 08 19 20　·　D07 D19 D38

- Create `Sources/PurloryWorkspaceUI/Project/ProjectSuggestionPolicy.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Settings.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/SettingsView.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Components/ModelChip.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Editor/CompletionController.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Editor/BlockTextView+Overlays.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Editor/PurloryBlockEditor.swift`
- Test `Tests/PurloryCoreTests/GhostContextRuntimeTests.swift`

**Integration boundary**　Start enabled project A, create B, finish A load late, type in B. No suggestion, download or ghost hint in B. Reopen A with its existing choice.

- [ ] Add this first contract check in `GhostContextRuntimeTests`. Also reproduce the integration failure above using the existing fixture. Keep the integration assertion after the helper passes.

```swift
func testMigration17() {
    XCTAssertTrue(!suggestionAllowed(optIn: nil, modelReady: true, marked: false, active: true))
}
```

- [ ] Run `swift test --filter GhostContextRuntimeTests/testMigration17`. Confirm the missing contract or incorrect behavior, then require a real failing assertion against the old implementation. Zero matching tests is a failure.
- [ ] Use this minimal policy as a starting point. Consume it at the production boundary or exercise its equivalent directly in the existing implementation.

```swift
func suggestionAllowed(optIn: Bool?, modelReady: Bool, marked: Bool, active: Bool) -> Bool { optIn == true && modelReady && !marked && active }
```

- [ ] Separate installed model state, app permission and project preference. Migrate known legacy choices once without enabling fresh or externally imported projects. Refuse to infer approval from files.
- [ ] Invalidate work on active view, cursor, composition or project change. Tie key hints to the live suggestion outside editable storage. Never start a new request while marked.
- [ ] Bind model progress, retry, cancellation and removal to the approved catalog. Preserve the old model on replacement failure. Expose pause only for verified resumable transfers.
- [ ] Repeat the focused check and run `swift test --filter GhostContextRuntimeTests`. Expected result — Tab accepts all, Right one word and Escape rejects in both ordinary and continuous editors. No token or hint is serialized before explicit acceptance.
- [ ] Review the scoped diff and commit only reviewed hunks once all associated gates pass.

```bash
git diff --check
git diff -- Sources/PurloryWorkspaceUI/Project/ProjectSuggestionPolicy.swift Sources/PurloryWorkspaceUI/Settings.swift Sources/PurloryWorkspaceUI/SettingsView.swift Sources/PurloryWorkspaceUI/Components/ModelChip.swift Sources/PurloryWorkspaceUI/Editor/CompletionController.swift Sources/PurloryWorkspaceUI/Editor/BlockTextView+Overlays.swift Sources/PurloryWorkspaceUI/Editor/PurloryBlockEditor.swift Tests/PurloryCoreTests/GhostContextRuntimeTests.swift
git diff --cached --stat
git diff --cached --check
git commit -m "feat: separate project consent from model availability"
```


### T18 · Unify navigation without losing evidence

**Needs** T07 · T10 · T15　·　**Screens** 10 11 21　·　D08 D22 D23 D29

- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/WorkspaceCharacterCards.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/StoryMapView.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/StoryMapController.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/DocumentOutlineView.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/DocumentOutlineController.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Editor/OriginalSourceNavigation.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/UserData/ProjectWriterToolsView.swift`
- Test `Tests/PurloryCoreTests/StoryMapNavigationTests.swift`

**Integration boundary**　Filter by character, select a scene, change heading, then inspect a repeated quote. Selection alone must not jump or commit an inferred status.

- [ ] Add this first contract check in `StoryMapNavigationTests`. Also reproduce the integration failure above using the existing fixture. Keep the integration assertion after the helper passes.

```swift
func testMigration18() {
    XCTAssertTrue(jumpTarget(matches: [5,24], explicit: true) == nil)
}
```

- [ ] Run `swift test --filter StoryMapNavigationTests/testMigration18`. Confirm the missing contract or incorrect behavior, then require a real failing assertion against the old implementation. Zero matching tests is a failure.
- [ ] Use this minimal policy as a starting point. Consume it at the production boundary or exercise its equivalent directly in the existing implementation.

```swift
func jumpTarget<T>(matches: [T], explicit: Bool) -> T? { explicit && matches.count == 1 ? matches.first : nil }
```

- [ ] Host map and outline as alternate presentations with a shared scene selection. Resolve explicit jumps only against a validated current source and original document ID.
- [ ] Keep alias candidates separate from confirmed merges. Store writer-authored scene state separately from temporary selection and derived counts. Retain status through rename and reorder.
- [ ] Route explicit return via the captured view. Preserve model-free outline and access to previous fiction decisions after switching to General.
- [ ] Repeat the focused check and run `swift test --filter StoryMapNavigationTests`. Expected result — Identical names and repeated passages cannot silently select the wrong source. Renaming does not lose navigation, author status or aliases.
- [ ] Review the scoped diff and commit only reviewed hunks once all associated gates pass.

```bash
git diff --check
git diff -- Sources/PurloryWorkspaceUI/Workspace/WorkspaceCharacterCards.swift Sources/PurloryWorkspaceUI/Workspace/StoryMapView.swift Sources/PurloryWorkspaceUI/Workspace/StoryMapController.swift Sources/PurloryWorkspaceUI/Workspace/DocumentOutlineView.swift Sources/PurloryWorkspaceUI/Workspace/DocumentOutlineController.swift Sources/PurloryWorkspaceUI/Editor/OriginalSourceNavigation.swift Sources/PurloryWorkspaceUI/UserData/ProjectWriterToolsView.swift Tests/PurloryCoreTests/StoryMapNavigationTests.swift
git diff --cached --stat
git diff --cached --check
git commit -m "feat: unify navigation without losing evidence"
```


### T19 · Keep review, notes and diagnostics distinct

**Needs** T13 · T18　·　**Screens** 10 12 14 21　·　D22 D24 D27 D28

- Inspect or modify `Sources/PurloryWorkspaceUI/Intelligence/LivingMarginView.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/WorkspaceNarrativeCards.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/Review/ReviewDisposition.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/WritingQuality/WritingDiagnosticsSettingsView.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/WritingQuality/WritingDiagnosticsActions.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/WritingQuality/WritingStyleRepository+Session.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Editor/BlockTextView+WritingDiagnostics.swift`
- Test `Tests/PurloryCoreTests/WritingDiagnosticsWorkspaceTests.swift`

**Integration boundary**　Place three notes and a diagnostic on one sentence. Mark one deliberate choice, edit the source, then attempt an obsolete replacement.

- [ ] Add this first contract check in `WritingDiagnosticsWorkspaceTests`. Also reproduce the integration failure above using the existing fixture. Keep the integration assertion after the helper passes.

```swift
func testMigration19() {
    XCTAssertTrue(!replaceable(expected: "first", current: "second", marked: false))
}
```

- [ ] Run `swift test --filter WritingDiagnosticsWorkspaceTests/testMigration19`. Confirm the missing contract or incorrect behavior, then require a real failing assertion against the old implementation. Zero matching tests is a failure.
- [ ] Use this minimal policy as a starting point. Consume it at the production boundary or exercise its equivalent directly in the existing implementation.

```swift
func replaceable(expected: String, current: String, marked: Bool) -> Bool { !marked && expected.utf16.elementsEqual(current.utf16) }
```

- [ ] Show one selected review beside the source with a rule and list the rest in the active inspector. Keep author dots independent. Revalidate both comparison excerpts before resolving.
- [ ] Separate local ignore, learned project vocabulary, style profile and User Canon. Prevent a stale correction and schedule incremental reanalysis. Undo a valid replacement once.
- [ ] Use explicit local judgment only. Check no-model dictionary access, remember, forget, sensitivity controls, history and note persistence after cache rebuild.
- [ ] Repeat the focused check and run `swift test --filter WritingDiagnosticsWorkspaceTests`. Expected result — Uncertain claims stay quiet. Changing style cannot mutate Canon. A learned word in A does not change B.
- [ ] Review the scoped diff and commit only reviewed hunks once all associated gates pass.

```bash
git diff --check
git diff -- Sources/PurloryWorkspaceUI/Intelligence/LivingMarginView.swift Sources/PurloryWorkspaceUI/Workspace/WorkspaceNarrativeCards.swift Sources/PurloryWorkspaceUI/Workspace/Review/ReviewDisposition.swift Sources/PurloryWorkspaceUI/WritingQuality/WritingDiagnosticsSettingsView.swift Sources/PurloryWorkspaceUI/WritingQuality/WritingDiagnosticsActions.swift Sources/PurloryWorkspaceUI/WritingQuality/WritingStyleRepository+Session.swift Sources/PurloryWorkspaceUI/Editor/BlockTextView+WritingDiagnostics.swift Tests/PurloryCoreTests/WritingDiagnosticsWorkspaceTests.swift
git diff --cached --stat
git diff --cached --check
git commit -m "feat: keep review, notes and diagnostics distinct"
```


### T20 · Fence local answers and drafting by scope

**Needs** T17 · T18 · T19　·　**Screens** 08 12 13 20 21 22　·　D25 D26 D28 D38

- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/AskPurloryController.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/AskEvidencePacket.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/AskQuestionView.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/AskAnswerView.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/WorkspaceAssistance.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/WorkspaceAssistancePanel.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/UserData/ProjectWriterToolsView.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Editor/ConversationSuggestionCoordinator.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Editor/CompletionController.swift`
- Test `Tests/PurloryCoreTests/AskPurloryControllerTests.swift`

**Integration boundary**　Plant an ending-only token and a spoiler note in scene one. Pin a full-project answer, switch to a first-scene draft and inspect the actual assembled input.

- [ ] Add this first contract check in `AskPurloryControllerTests`. Also reproduce the integration failure above using the existing fixture. Keep the integration assertion after the helper passes.

```swift
func testMigration20() {
    XCTAssertTrue(permittedScope(requested: .wholeProject, explicitReview: true, drafting: true) == .prefix)
}
```

- [ ] Run `swift test --filter AskPurloryControllerTests/testMigration20`. Confirm the missing contract or incorrect behavior, then require a real failing assertion against the old implementation. Zero matching tests is a failure.
- [ ] Use this minimal policy as a starting point. Consume it at the production boundary or exercise its equivalent directly in the existing implementation.

```swift
enum PromptScope { case prefix, wholeProject }; func permittedScope(requested: PromptScope, explicitReview: Bool, drafting: Bool) -> PromptScope { explicitReview && !drafting ? requested : .prefix }
```

- [ ] Use one surface with explicit question or draft intent. Stamp responses with project, request, view, revision, mode and permitted scope. Reject stale and ungrounded answer publication.
- [ ] Build Ghost and drafts afresh from the permitted prefix. Exclude author annotations by default. Only separately approved explicit review may include selected verified annotations labeled as intent.
- [ ] Persist conversations only on explicit save. Revalidate target selection at insertion. Cancel on view, scope or project change, preserve intentional drafts and yield to typing.
- [ ] Repeat the focused check and run `swift test --filter AskPurloryControllerTests`. Expected result — A full-project query may cite the ending. Ghost and a cursor-bounded draft cannot contain that token. A late result cannot edit a different view.
- [ ] Review the scoped diff and commit only reviewed hunks once all associated gates pass.

```bash
git diff --check
git diff -- Sources/PurloryWorkspaceUI/Workspace/AskPurloryController.swift Sources/PurloryWorkspaceUI/Workspace/AskEvidencePacket.swift Sources/PurloryWorkspaceUI/Workspace/AskQuestionView.swift Sources/PurloryWorkspaceUI/Workspace/AskAnswerView.swift Sources/PurloryWorkspaceUI/Workspace/WorkspaceAssistance.swift Sources/PurloryWorkspaceUI/Workspace/WorkspaceAssistancePanel.swift Sources/PurloryWorkspaceUI/UserData/ProjectWriterToolsView.swift Sources/PurloryWorkspaceUI/Editor/ConversationSuggestionCoordinator.swift Sources/PurloryWorkspaceUI/Editor/CompletionController.swift Tests/PurloryCoreTests/AskPurloryControllerTests.swift
git diff --cached --stat
git diff --cached --check
git commit -m "feat: fence local answers and drafting by scope"
```


## Import, history and recovery

### T21 · Qualify the independent Swift reader

**Needs** T01　·　**Screens** 02　·　D09 D10

- Inspect or modify `../kordoc_swift/Sources/KorDocSwift/HangulPreview.swift`
- Inspect or modify `../kordoc_swift/Tools/make_fixtures.py`
- Inspect or modify `../kordoc_swift/README.md`
- Test `../kordoc_swift/Tests/KorDocSwiftTests/HangulPreviewTests.swift`

**Integration boundary**　Use a synthetic paragraph with an omitted note, nested table, equation and non-BMP character. Loss or uncertain order must be reported before a prose preview can be promoted.

- [ ] Add this first contract check in `HangulPreviewTests.swift`. Also reproduce the integration failure above using the existing fixture. Keep the integration assertion after the helper passes.

```swift
@Test func testMigration21() {
    #expect(!permitsCopy(.missingText, accepted: true))
}
```

- [ ] Run `swift test -Xswiftc -warnings-as-errors --filter testMigration21`. Confirm the missing contract or incorrect behavior, then require a real failing assertion against the old implementation. Zero matching tests is a failure.
- [ ] Use this minimal policy as a starting point. Consume it at the production boundary or exercise its equivalent directly in the existing implementation.

```swift
enum PreviewLoss { case none, formatting, missingText, uncertainOrder }; func permitsCopy(_ loss: PreviewLoss, accepted: Bool) -> Bool { loss == .none || (loss == .formatting && accepted) }
```

- [ ] Start at kordoc_swift a82cc7e. Keep preview read-only. Compare HWP and HWPX with independently transcribed expected text, paragraph order and asset counts. Agreement between parsers is insufficient.
- [ ] Classify each loss with source location and safe user message. Separate fatal content loss from acknowledged formatting loss. Test malformed, protected, oversized, unsupported and cancelled input.
- [ ] Record exact parser revisions, third-party notices, distribution assessment and isolated package resolution for CI. Avoid implicit credentials and a required Node runtime. Keep Purlory dependency-free until checked.
- [ ] Repeat the focused check and run `swift test -Xswiftc -warnings-as-errors`. Expected result — A format qualifies only with human-reviewed fixtures, resource limits, cancellation, loss report and a reproducible distribution path. Package work ships separately.
- [ ] Review the scoped diff and commit only reviewed hunks once all associated gates pass.

```bash
git diff --check
git diff -- Sources/KorDocSwift/HangulPreview.swift Tools/make_fixtures.py README.md Tests/KorDocSwiftTests/HangulPreviewTests.swift
git diff --cached --stat
git diff --cached --check
git commit -m "feat: qualify the independent swift reader"
```


### T22 · Protect import, copy and direct Vault open

**Needs** T11 · T16　·　**Screens** 01 01-3 02 16　·　D09 D10 D11

- Inspect or modify `Sources/PurloryWorkspaceUI/Onboarding/ProjectImportPanel.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Onboarding/ImportProjectCoordinator.swift`
- Create `Sources/PurloryWorkspaceUI/Onboarding/ImportPreview.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/AppCommands.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Project/ProjectSession.swift`
- Inspect or modify `Sources/PurloryStorage/ProjectFolderImporter.swift`
- Inspect or modify `Sources/PurloryStorage/VaultV2Migrator.swift`
- Inspect or modify `Tests/PurloryStorageTests/ProjectFolderImportTests.swift`
- Test `Tests/PurloryCoreTests/ImportProjectCoordinatorTests.swift`

**Integration boundary**　Drop and pick identical content. Cancel after preview or lose access mid-copy. Existing project, source bytes and assets must remain untouched.

- [ ] Add this first contract check in `ImportProjectCoordinatorTests`. Also reproduce the integration failure above using the existing fixture. Keep the integration assertion after the helper passes.

```swift
func testMigration22() {
    XCTAssertTrue(!directOpen(.legacy, explicitlyLinked: true))
}
```

- [ ] Run `swift test --filter ImportProjectCoordinatorTests/testMigration22`. Confirm the missing contract or incorrect behavior, then require a real failing assertion against the old implementation. Zero matching tests is a failure.
- [ ] Use this minimal policy as a starting point. Consume it at the production boundary or exercise its equivalent directly in the existing implementation.

```swift
enum ImportSource { case legacy, file, verifiedVault }; func directOpen(_ source: ImportSource, explicitlyLinked: Bool) -> Bool { source == .verifiedVault && explicitlyLinked }
```

- [ ] Provide one typed inspection route for file, folder and drop. Detect actual supported content. Bound archive entries, expanded size, nesting, duplicate destinations and external references. Keep security scope only while reading.
- [ ] For verified Vault v2 offer explicit direct connection or verified copy. Legacy entries and imported files are copy-only. Require acknowledgement for noncritical formatting loss and stop on missing text.
- [ ] Use isolated staging, reopen and compare project, assets and writer data before activation. On failure preserve previous session and clean only owned staging. Add task 21 formats only after qualification.
- [ ] Repeat the focused check and run `swift test --filter ImportProjectCoordinatorTests`. Expected result — Cancel, low space, symlink escape, duplicate names, revoked access and corrupt payloads cannot mutate the prior project. Unsupported formats never appear functional.
- [ ] Review the scoped diff and commit only reviewed hunks once all associated gates pass.

```bash
git diff --check
git diff -- Sources/PurloryWorkspaceUI/Onboarding/ProjectImportPanel.swift Sources/PurloryWorkspaceUI/Onboarding/ImportProjectCoordinator.swift Sources/PurloryWorkspaceUI/Onboarding/ImportPreview.swift Sources/PurloryWorkspaceUI/AppCommands.swift Sources/PurloryWorkspaceUI/Project/ProjectSession.swift Sources/PurloryStorage/ProjectFolderImporter.swift Sources/PurloryStorage/VaultV2Migrator.swift Tests/PurloryStorageTests/ProjectFolderImportTests.swift Tests/PurloryCoreTests/ImportProjectCoordinatorTests.swift
git diff --cached --stat
git diff --cached --check
git commit -m "feat: protect import, copy and direct vault open"
```


### T23 · Compare histories before applying to live text

**Needs** T05 · T07 · T12　·　**Screens** 15 17 22　·　D30 D33

- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/ManuscriptVersionActions.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/ManuscriptVersionsView.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/WorkspaceDocumentTransaction.swift`
- Inspect or modify `Sources/PurloryStorage/ProjectGitRepository.swift`
- Inspect or modify `Tests/PurloryCoreTests/ManuscriptVersionReviewRegressionTests.swift`
- Test `Tests/PurloryCoreTests/ManuscriptVersionWorkspaceTests.swift`

**Integration boundary**　Compare A against B, edit C in the other view, then restore an A hunk. A stale diff must not apply to C.

- [ ] Add this first contract check in `ManuscriptVersionWorkspaceTests`. Also reproduce the integration failure above using the existing fixture. Keep the integration assertion after the helper passes.

```swift
func testMigration23() {
    XCTAssertTrue(({ let id = UUID(); return RestoreBase(document: id, revision: 1, branch: "A") != RestoreBase(document: id, revision: 2, branch: "A") })())
}
```

- [ ] Run `swift test --filter ManuscriptVersionWorkspaceTests/testMigration23`. Confirm the missing contract or incorrect behavior, then require a real failing assertion against the old implementation. Zero matching tests is a failure.
- [ ] Use this minimal policy as a starting point. Consume it at the production boundary or exercise its equivalent directly in the existing implementation.

```swift
struct RestoreBase: Equatable { let document: UUID; let revision: UInt64; let branch: String }
```

- [ ] Pin immutable versions and scope. Before apply recompute chosen snapshot against the current document. Show the effective hunk and require a new choice if the base changed.
- [ ] Restore and merge through a single validated transaction including anchor updates and safety capture. Audit version-specific position dictionaries for per-view restoration.
- [ ] Preserve branch ancestry and separate local version operations from remote mutations. Cover keep base, adopt alternative, keep both and cancel.
- [ ] Repeat the focused check and run `swift test --filter ManuscriptVersionWorkspaceTests`. Expected result — Concurrent typing invalidates preview. A successful restore is reversible once in either view. A failed merge leaves both histories accessible.
- [ ] Review the scoped diff and commit only reviewed hunks once all associated gates pass.

```bash
git diff --check
git diff -- Sources/PurloryWorkspaceUI/Workspace/ManuscriptVersionActions.swift Sources/PurloryWorkspaceUI/Workspace/ManuscriptVersionsView.swift Sources/PurloryWorkspaceUI/Workspace/WorkspaceDocumentTransaction.swift Sources/PurloryStorage/ProjectGitRepository.swift Tests/PurloryCoreTests/ManuscriptVersionReviewRegressionTests.swift Tests/PurloryCoreTests/ManuscriptVersionWorkspaceTests.swift
git diff --cached --stat
git diff --cached --check
git commit -m "feat: compare histories before applying to live text"
```


### T24 · Separate local save, sync and remote backup

**Needs** T07 · T22　·　**Screens** 16 17　·　D11 D31 D32

- Inspect or modify `Sources/PurloryWorkspaceUI/SettingsView.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/RemoteBackupView.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/ProjectRemoteBackupController.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/VaultSyncCoordinator.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/VaultSyncViews.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/ManuscriptVersionActions.swift`
- Inspect or modify `Sources/PurloryStorage/ProjectGitRemote.swift`
- Test `Tests/PurloryCoreTests/VaultSyncSeparationTests.swift`

**Integration boundary**　Open an unconfigured project and inspect settings with a fake credential accessor and transport. Both call counts must stay zero.

- [ ] Add this first contract check in `VaultSyncSeparationTests`. Also reproduce the integration failure above using the existing fixture. Keep the integration assertion after the helper passes.

```swift
func testMigration24() {
    XCTAssertTrue(!mayScheduleBackup(configured: false, interval: 600))
}
```

- [ ] Run `swift test --filter VaultSyncSeparationTests/testMigration24`. Confirm the missing contract or incorrect behavior, then require a real failing assertion against the old implementation. Zero matching tests is a failure.
- [ ] Use this minimal policy as a starting point. Consume it at the production boundary or exercise its equivalent directly in the existing implementation.

```swift
func mayScheduleBackup(configured: Bool, interval: TimeInterval?) -> Bool { configured && (interval ?? 0) > 0 }
```

- [ ] Model independent local, sync and backup progress and actual last success. Use the approved settings sidebar and inline details without copying example paths or schedules.
- [ ] New connections start manually. Preserve existing configured schedules. Hold credentials in Keychain only and serialize credential rollback with config mutations.
- [ ] Test local save while offline, failed sign-in, delayed remote completion and disconnect. Cancel only owned tasks and retain manuscript history.
- [ ] Repeat the focused check and run `swift test --filter VaultSyncSeparationTests`. Expected result — No secrets in files, defaults, logs or fixtures. A completed local save cannot be labeled as a successful remote push.
- [ ] Review the scoped diff and commit only reviewed hunks once all associated gates pass.

```bash
git diff --check
git diff -- Sources/PurloryWorkspaceUI/SettingsView.swift Sources/PurloryWorkspaceUI/Workspace/RemoteBackupView.swift Sources/PurloryWorkspaceUI/Workspace/ProjectRemoteBackupController.swift Sources/PurloryWorkspaceUI/Workspace/VaultSyncCoordinator.swift Sources/PurloryWorkspaceUI/Workspace/VaultSyncViews.swift Sources/PurloryWorkspaceUI/Workspace/ManuscriptVersionActions.swift Sources/PurloryStorage/ProjectGitRemote.swift Tests/PurloryCoreTests/VaultSyncSeparationTests.swift
git diff --cached --stat
git diff --cached --check
git commit -m "feat: separate local save, sync and remote backup"
```


### T25 · Resolve conflicts without implicit remote writes

**Needs** T23 · T24　·　**Screens** 15 16 17　·　D30 D32 D33

- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/VaultExternalChangeCoordinator.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/VaultSyncViews.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/ProjectRecoveryPanel.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Project/ProjectRecoveryFlow.swift`
- Inspect or modify `Sources/PurloryStorage/ProjectBackup.swift`
- Inspect or modify `Sources/PurloryStorage/VaultV2Store.swift`
- Inspect or modify `Tests/PurloryCoreTests/ProjectRecoveryFlowTests.swift`
- Test `Tests/PurloryCoreTests/VaultIntegrityReviewTests.swift`

**Integration boundary**　Change the external file after compare, then choose Keep Both twice. Refuse the stale choice and create exactly one copy after fresh confirmation.

- [ ] Add this first contract check in `VaultIntegrityReviewTests`. Also reproduce the integration failure above using the existing fixture. Keep the integration assertion after the helper passes.

```swift
func testMigration25() {
    XCTAssertTrue(CompareStamp(localRevision: 7, providerID: "disk", externalVersion: "a") != CompareStamp(localRevision: 7, providerID: "disk", externalVersion: "b"))
}
```

- [ ] Run `swift test --filter VaultIntegrityReviewTests/testMigration25`. Confirm the missing contract or incorrect behavior, then require a real failing assertion against the old implementation. Zero matching tests is a failure.
- [ ] Use this minimal policy as a starting point. Consume it at the production boundary or exercise its equivalent directly in the existing implementation.

```swift
struct CompareStamp: Equatable { let localRevision: UInt64; let providerID: String; let externalVersion: String }
```

- [ ] Tag source and direction. Pin local revision and provider identity. Separate external apply, local keep, copy and explicit remote operations. Default to both copies where supported.
- [ ] Compare again immediately before writing. Reject stale provider tokens and detect delete versus edit. Keep unresolved conflicts on cancellation or failure.
- [ ] Open verified recovery snapshots as new projects after metadata and asset checks. Reconcile note IDs, orphan status and links without overwriting originals.
- [ ] Repeat the focused check and run `swift test --filter VaultIntegrityReviewTests`. Expected result — Offline, access loss, disk full and cancellation leave recoverable copies and no false success. No hidden force push.
- [ ] Review the scoped diff and commit only reviewed hunks once all associated gates pass.

```bash
git diff --check
git diff -- Sources/PurloryWorkspaceUI/Workspace/VaultExternalChangeCoordinator.swift Sources/PurloryWorkspaceUI/Workspace/VaultSyncViews.swift Sources/PurloryWorkspaceUI/Workspace/ProjectRecoveryPanel.swift Sources/PurloryWorkspaceUI/Project/ProjectRecoveryFlow.swift Sources/PurloryStorage/ProjectBackup.swift Sources/PurloryStorage/VaultV2Store.swift Tests/PurloryCoreTests/ProjectRecoveryFlowTests.swift Tests/PurloryCoreTests/VaultIntegrityReviewTests.swift
git diff --cached --stat
git diff --cached --check
git commit -m "feat: resolve conflicts without implicit remote writes"
```


## Publication and preferences

### T26 · Freeze one ordered export snapshot

**Needs** T14 · T23　·　**Screens** 06 15 18　·　D17 D34 D35 D36

- Create `Sources/PurloryWorkspaceUI/Export/ManuscriptExportSnapshot.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Project/ProjectNavigation.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/AppCommands.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Export/MarkdownExporter.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Export/EpubExporter.swift`
- Inspect or modify `Sources/PurloryStorage/ProjectAssetAccess.swift`
- Test `Tests/PurloryCoreTests/MarkdownExporterTests.swift`

**Integration boundary**　Place a marker in notes, trash, references, another branch and two open views. Export the current manuscript tree and assert unique source IDs in binder order.

- [ ] Add this first contract check in `MarkdownExporterTests`. Also reproduce the integration failure above using the existing fixture. Keep the integration assertion after the helper passes.

```swift
func testMigration26() {
    XCTAssertTrue(exportOrder(["B","memo","A","B"], eligible: ["A","B"]) == ["B","A"])
}
```

- [ ] Run `swift test --filter MarkdownExporterTests/testMigration26`. Confirm the missing contract or incorrect behavior, then require a real failing assertion against the old implementation. Zero matching tests is a failure.
- [ ] Use this minimal policy as a starting point. Consume it at the production boundary or exercise its equivalent directly in the existing implementation.

```swift
func exportOrder<T: Hashable>(_ ordered: [T], eligible: Set<T>) -> [T] { var remaining = eligible; return ordered.filter { remaining.remove($0) != nil } }
```

- [ ] Capture project, flow, generation, document order, effective source, title, author, asset identities and inclusion options in an immutable snapshot after valid composition settlement.
- [ ] Resolve nested folders in visible navigator order. Filter non-manuscript records, trash and secondary views before collecting assets. Define current document independently of current scene.
- [ ] Resolve collisions and relative media paths deterministically. Detect missing or unsafe assets before publication. Abort on source changes pending confirmation.
- [ ] Repeat the focused check and run `swift test --filter MarkdownExporterTests`. Expected result — No private note or excluded branch marker in any output, including captions, filenames, metadata and table of contents.
- [ ] Review the scoped diff and commit only reviewed hunks once all associated gates pass.

```bash
git diff --check
git diff -- Sources/PurloryWorkspaceUI/Export/ManuscriptExportSnapshot.swift Sources/PurloryWorkspaceUI/Project/ProjectNavigation.swift Sources/PurloryWorkspaceUI/AppCommands.swift Sources/PurloryWorkspaceUI/Export/MarkdownExporter.swift Sources/PurloryWorkspaceUI/Export/EpubExporter.swift Sources/PurloryStorage/ProjectAssetAccess.swift Tests/PurloryCoreTests/MarkdownExporterTests.swift
git diff --cached --stat
git diff --cached --check
git commit -m "feat: freeze one ordered export snapshot"
```


### T27 · Publish Markdown, EPUB and print safely

**Needs** T26　·　**Screens** 06 18 19　·　D34 D35 D36

- Create `Sources/PurloryWorkspaceUI/Export/ExportPreview.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/AppCommands.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Export/ExportDestination.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Export/MarkdownExporter.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Export/EpubExporter.swift`
- Inspect or modify `Tests/PurloryCoreTests/ExportDestinationSafetyTests.swift`
- Test `Tests/PurloryCoreTests/EpubArchiveValidationTests.swift`

**Integration boundary**　Modify a source while rendering a preview and fail the second publish step for a Markdown and media pair. Existing destination must remain intact.

- [ ] Add this first contract check in `EpubArchiveValidationTests`. Also reproduce the integration failure above using the existing fixture. Keep the integration assertion after the helper passes.

```swift
func testMigration27() {
    XCTAssertTrue(!mayPublish(preview: UUID(), current: UUID(), assetsReady: true))
}
```

- [ ] Run `swift test --filter EpubArchiveValidationTests/testMigration27`. Confirm the missing contract or incorrect behavior, then require a real failing assertion against the old implementation. Zero matching tests is a failure.
- [ ] Use this minimal policy as a starting point. Consume it at the production boundary or exercise its equivalent directly in the existing implementation.

```swift
func mayPublish(preview: UUID, current: UUID, assetsReady: Bool) -> Bool { assetsReady && preview == current }
```

- [ ] Render preview from the same snapshot as the writers. Display representative EPUB flow, chapter and media counts, math and estimated size. Preserve system print via Command-P.
- [ ] Validate staged EPUB links and archive paths. For Markdown stage one file plus adjacent media. Use a generation-specific media directory, publish the referencing document last and retain pre-existing user data.
- [ ] Verify destination identity again, prompt on changes, and clean only owned staging. On print cancel or conversion failure leave the source and prior output untouched.
- [ ] Repeat the focused check and run `swift test --filter EpubArchiveValidationTests`. Expected result — Reopen exported fixtures, verify relative assets and compare text/manifest counts. Print cancellation creates no file and changes no project.
- [ ] Review the scoped diff and commit only reviewed hunks once all associated gates pass.

```bash
git diff --check
git diff -- Sources/PurloryWorkspaceUI/Export/ExportPreview.swift Sources/PurloryWorkspaceUI/AppCommands.swift Sources/PurloryWorkspaceUI/Export/ExportDestination.swift Sources/PurloryWorkspaceUI/Export/MarkdownExporter.swift Sources/PurloryWorkspaceUI/Export/EpubExporter.swift Tests/PurloryCoreTests/ExportDestinationSafetyTests.swift Tests/PurloryCoreTests/EpubArchiveValidationTests.swift
git diff --cached --stat
git diff --cached --check
git commit -m "feat: publish markdown, epub and print safely"
```


### T28 · Commit typography without layout churn

**Needs** T08 · T09 · T17 · T19 · T24　·　**Screens** 03 14 16 19 20 24　·　D21 D27 D37 D38 D39

- Inspect or modify `Sources/PurloryWorkspaceUI/Settings.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/SettingsView.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Theme.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Editor/PurloryBlockEditor.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Editor/BlockTextView+Input.swift`
- Inspect or modify `Sources/PurloryWorkspaceUI/Workspace/WorkspaceThemeWaveOverlay.swift`
- Test `Tests/PurloryCoreTests/WorkspaceThemeAndChromeTests.swift`

**Integration boundary**　Rapidly preview three line heights during active Hangul composition. Cancel, then apply once. Preserve the custom palette and top source line.

- [ ] Add this first contract check in `WorkspaceThemeAndChromeTests`. Also reproduce the integration failure above using the existing fixture. Keep the integration assertion after the helper passes.

```swift
func testMigration28() {
    XCTAssertTrue(!commitTypography(settled: true, marked: true, changed: true))
}
```

- [ ] Run `swift test --filter WorkspaceThemeAndChromeTests/testMigration28`. Confirm the missing contract or incorrect behavior, then require a real failing assertion against the old implementation. Zero matching tests is a failure.
- [ ] Use this minimal policy as a starting point. Consume it at the production boundary or exercise its equivalent directly in the existing implementation.

```swift
func commitTypography(settled: Bool, marked: Bool, changed: Bool) -> Bool { settled && !marked && changed }
```

- [ ] Share one preferences navigation model for writing, local completion, vault and help. Keep settings row heights elastic and text untruncated.
- [ ] Apply live preview to the sample surface immediately. Commit settled changes to paper once, only when composition permits. Reflow each visible occurrence independently.
- [ ] Validate old presets, custom colors, author metadata, dynamic help categories and settings round trip. Avoid writes on presentation alone.
- [ ] Repeat the focused check and run `swift test --filter WorkspaceThemeAndChromeTests`. Expected result — Theme, paper, typography, keyboard reference and underlying settings agree after restart with AI both disabled and enabled.
- [ ] Review the scoped diff and commit only reviewed hunks once all associated gates pass.

```bash
git diff --check
git diff -- Sources/PurloryWorkspaceUI/Settings.swift Sources/PurloryWorkspaceUI/SettingsView.swift Sources/PurloryWorkspaceUI/Theme.swift Sources/PurloryWorkspaceUI/Editor/PurloryBlockEditor.swift Sources/PurloryWorkspaceUI/Editor/BlockTextView+Input.swift Sources/PurloryWorkspaceUI/Workspace/WorkspaceThemeWaveOverlay.swift Tests/PurloryCoreTests/WorkspaceThemeAndChromeTests.swift
git diff --cached --stat
git diff --cached --check
git commit -m "feat: commit typography without layout churn"
```


## Acceptance

### T29 · Prove motion, accessibility and input budgets

**Needs** T08 · T10 · T13 · T15 · T17 · T20 · T25 · T27 · T28　·　**Screens** all　·　D03 D05 D12 D13 D14 D16 D19 D20 D28 D40

- Inspect or modify `Tests/PurloryCoreTests/FramedWorkspaceTests.swift`
- Inspect or modify `Tests/PurloryCoreTests/SpatialWorkspaceCaptureTests.swift`
- Inspect or modify `Tests/PurloryCoreTests/EditorInputBenchmarkTests.swift`
- Inspect or modify `scripts/benchmark-editor-input.sh`
- Test `Tests/PurloryCoreTests/WorkspaceMotionContinuityTests.swift`

**Integration boundary**　Reproduce a second rewrap or duplicate editor publication during a controlled frame step and ensure the profiler observes it.

- [ ] Add this first contract check in `WorkspaceMotionContinuityTests`. Also reproduce the integration failure above using the existing fixture. Keep the integration assertion after the helper passes.

```swift
func testMigration29() {
    XCTAssertTrue((frameBudgetMS(refreshHz: 120) ?? 0) < 8.34)
}
```

- [ ] Run `swift test --filter WorkspaceMotionContinuityTests/testMigration29`. Confirm the missing contract or incorrect behavior, then require a real failing assertion against the old implementation. Zero matching tests is a failure.
- [ ] Use this minimal policy as a starting point. Consume it at the production boundary or exercise its equivalent directly in the existing implementation.

```swift
func frameBudgetMS(refreshHz: Double) -> Double? { refreshHz > 0 ? 1000 / refreshHz : nil }
```

- [ ] Compare a clean baseline and candidate using identical synthetic data, hardware, display mode and configuration. Accept no unexplained regression or lost event.
- [ ] Capture native frame and content at rest and interrupted states. Record display scale, color space, fonts, viewport, contrast and accessibility settings.
- [ ] Run module and UI regression partitions plus the six integrated journeys. Keep new regression discovery in CI. Repeat after any corrective patch.
- [ ] Repeat the focused check and run `swift test --filter WorkspaceMotionContinuityTests`. Expected result — No unresolved data, input, accessibility, stale-publication or reference mismatch. Missing hardware or references remain explicitly unverified.
- [ ] Review the scoped diff and commit only reviewed hunks once all associated gates pass.

```bash
git diff --check
git diff -- Tests/PurloryCoreTests/FramedWorkspaceTests.swift Tests/PurloryCoreTests/SpatialWorkspaceCaptureTests.swift Tests/PurloryCoreTests/EditorInputBenchmarkTests.swift scripts/benchmark-editor-input.sh Tests/PurloryCoreTests/WorkspaceMotionContinuityTests.swift
git diff --cached --stat
git diff --cached --check
git commit -m "test: prove motion, accessibility and input budgets"
```


### T30 · Rehearse recovery and accept one candidate

**Needs** T29　·　**Screens** all　·　D01 D04 D05 D40

- Create `docs/verification/stitch-candidate.md`
- Inspect or modify `docs/release/verification-and-support.md`
- Inspect or modify `scripts/build-purlory-app.sh`
- Inspect or modify `scripts/smoke-purlory-app.sh`
- Inspect or modify `scripts/ui-smoke-purlory-app.sh`
- Test `Tests/PurloryCoreTests/ProjectFaultRecoveryTests.swift`

**Integration boundary**　Change the artifact hash in a copied evidence inventory. Reject the inconsistent record before sign-off. Simulate reverting UI after new annotation writes.

- [ ] Add this first contract check in `ProjectFaultRecoveryTests`. Also reproduce the integration failure above using the existing fixture. Keep the integration assertion after the helper passes.

```swift
func testMigration30() {
    XCTAssertTrue(!oneCandidate(["build-A","build-B"]))
}
```

- [ ] Run `swift test --filter ProjectFaultRecoveryTests/testMigration30`. Confirm the missing contract or incorrect behavior, then require a real failing assertion against the old implementation. Zero matching tests is a failure.
- [ ] Use this minimal policy as a starting point. Consume it at the production boundary or exercise its equivalent directly in the existing implementation.

```swift
func oneCandidate(_ hashes: [String]) -> Bool { !hashes.isEmpty && !hashes.contains("") && Set(hashes).count == 1 }
```

- [ ] Collect clean commit, executable hash, resources, dependencies, candidate environment and test results. Record whether the qualified import adapter is included.
- [ ] Rehearse rollback from verified backups, preserve unknown user records and refuse destructive old writers. Confirm all legacy access routes. Batch manual app checks on this identical artifact.
- [ ] Recheck required CI and owner evidence. Document unresolved exceptions by decision and screen. A changed artifact requires a new record and affected reruns.
- [ ] Repeat the focused check and run `swift test --filter ProjectFaultRecoveryTests`. Expected result — Every covered screen points to evidence or an explicit exclusion. No implied distribution approval, issue closure, push or release.
- [ ] Review the scoped diff and commit only reviewed hunks once all associated gates pass.

```bash
git diff --check
git diff -- docs/verification/stitch-candidate.md docs/release/verification-and-support.md scripts/build-purlory-app.sh scripts/smoke-purlory-app.sh scripts/ui-smoke-purlory-app.sh Tests/PurloryCoreTests/ProjectFaultRecoveryTests.swift
git diff --cached --stat
git diff --cached --check
git commit -m "test: rehearse recovery and accept one candidate"
```
