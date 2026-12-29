# Display Math Graph v1 (Milestone 1 · Non-Destructive Exploration) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deliver Milestone 1 of Epic #341 (#343, #344, #345, #346, #347, #348) so a writer can enter a closed display-math block such as `$$y=a\sin(bx)$$` or a multi-row system, open the Stitch Screen `06` **그래프** card inside `MathPreviewView`, scrub shared parameter sliders, pan, zoom, and reset at 60/120fps, and return to the manuscript with zero document mutations and zero prose/IME hot-path overhead.

**Architecture:** `PurloryDocumentEngine` owns pure, UI-independent graph value types: delimiter-aware group lookup in `ParagraphRenderIndex` (#343), raw-vs-equation `% plot: v=1` projection in `MathGraphSource` / `MathPlotSettings` (#344), a bounded deterministic LaTeX Cartesian expression compiler in `MathExpressionCompiler` (#345), and a fixed-budget discontinuity-splitting `AdaptivePlotSampler` (#346). `PurloryWorkspaceUI` owns a cooperative off-main-actor `MathGraphSession` keyed by `(ProjectDocumentKey, ManuscriptViewID, blockOccurrence)` (`D12` multi-occurrence safe, #347) and reproduces Stitch project `16881355090223901048` Screen `06 · 이미지와 수식` (`node_f4961bdef31c45efa722fbc7e4642535`) 1:1 inside `MathPreviewView` (#348).

**Tech Stack:** Swift 6 (`-warnings-as-errors`), Foundation, SwiftMath 1.7.3 (typography and MathML only), AppKit (`BlockTextView`, `NSHostingView`), SwiftUI (`Canvas`), XCTest (`PurloryDocumentEngineTests`, `PurloryCoreTests`).

**Spec:**
- GitHub Epic [#341](https://github.com/sorbetsharkroundhand/Purlory/issues/341) and child contracts [#343](https://github.com/sorbetsharkroundhand/Purlory/issues/343), [#344](https://github.com/sorbetsharkroundhand/Purlory/issues/344), [#345](https://github.com/sorbetsharkroundhand/Purlory/issues/345), [#346](https://github.com/sorbetsharkroundhand/Purlory/issues/346), [#347](https://github.com/sorbetsharkroundhand/Purlory/issues/347), [#348](https://github.com/sorbetsharkroundhand/Purlory/issues/348) (aligned to `main` @ `f0953bf1`).
- Stitch visual reference: `16881355090223901048` Screen `06 · 이미지와 수식` (`.stitch/designs/06-images-and-math.html`, SHA-256 `e89a3ec0e5e09f7ba477228592fa8da78c59d7bc4bfa2112fb3b248c0e7d1709`) and `.stitch/DESIGN.md`.
- Workspace architecture invariants: `AGENTS.md` and `docs/superpowers/specs/2026-12-27-stitch-migration.md` (`D12`, `D17`, `D21`, `D34`–`D36`).
- Follow-up plans for Epic #341:
  - Milestone 2 (`#349` static reading snapshot LRU, `#350` unified `ManuscriptExportSnapshot` / `ExportPreview` / Print / EPUB / verbatim Markdown export, `#351` atomic `Pin` / `Update` / `Unpin` + `CommandCatalog` sync) -> `docs/superpowers/plans/2026-12-30-math-graph-v1-publish.md`.
  - Milestone 3 (`#352` numerical curve snap/extrema/intersections/tangents, `#353` view-local parameter ping-pong playback, `#354` explicit parametric curves `(x(t), y(t))`) -> `docs/superpowers/plans/2026-12-30-math-graph-v1-investigate.md`.

## Global Constraints

- Layer order strictly enforced by `scripts/check-module-boundaries.py`: `PurloryFoundation` -> `PurloryDocumentEngine` -> `PurloryWorkspaceUI` -> `PurloryCore` -> `Purlory`. Zero AppKit/SwiftUI UI dependencies in `MathGraph` value models inside `PurloryDocumentEngine`.
- All Swift targets compile with `-warnings-as-errors` and zero unused declarations (`scripts/lint.sh`, `scripts/check-unused-code.py`).
- Ordinary prose typing and Hangul IME marked text (`hasMarkedText() == true`) start **zero** graph compilations, evaluations, or forced TextKit layouts.
- Continuous slider, pan, and zoom gestures in `#348` cause **zero** manuscript text edits, formula re-typesets, forced `ensureLayout`, autosaves, or undo entries.
- Multi-occurrence safety (`D12`): key interactive sessions by `(ProjectDocumentKey?, UUID, NSRange)` (`ManuscriptViewID` occurrence + storage range/revision) so dual-split panes (`04`) and Scrivenings (`07`) keep at most one interactive host per `BlockTextView` occurrence.
- Stitch Screen `06` 1:1 visual fidelity: 100% opaque editorial container (`18pt` continuous superellipse, `theme.activeToolSurface` / `well`, `1.5pt` `steel` 42% border when active, zero translucent glass/blur), `Pretendard Variable` (`11–12.5pt`) controls, `JetBrains Mono` (`9.5–11.5pt`, `tabular-nums`) ticks/values/probe badges, **Slate & Steel** (`#305C84` Light / `#A6CFFF` Dark) primary curve + high-contrast dashed secondary curve (`#B85C38` Light / `#F0A47A` Dark, `Increase Contrast` >= 3:1).

---

## File Structure & Responsibility Map

1. **Task 1 (`#343` · Bounded Math Group Lookup & Per-View Trace Phases)**
   - Modify: `Sources/PurloryDocumentEngine/ParagraphRenderIndex.swift` (add `owningMathGroup(containing:)` bounded by delimiter records while retaining `mathRun(containing:)` for delimiter repair).
   - Modify: `Sources/PurloryWorkspaceUI/Benchmark/EditorInputTraceRecorder.swift` (extend `Phase` with `.mathGroupLookup`, `.graphCompile`, `.graphSample`, `.graphSnapshot`, `.footerWrite`, `.forcedTextLayout`).
   - Modify: `Sources/PurloryWorkspaceUI/Editor/BlockTextView+Attachments.swift` (use `owningMathGroup(containing:)` in `mediaRenderWorkRanges` and `mathGroup(containing:)`, replace `O(G * P)` `paras.filter` in `refreshRenderedBlocks` with a single ordered cursor pass, and expose `lastExaminedMathRecordsForTesting`).
   - Test: `Tests/PurloryDocumentEngineTests/ParagraphRenderIndexTests.swift`, `Tests/PurloryCoreTests/DirtyMediaRenderTests.swift`.

2. **Task 2 (`#344` · Display Math Source Projection & `% plot: v=1` Parser)**
   - Create: `Sources/PurloryDocumentEngine/MathGraph/MathPlotSettings.swift` (`MathAxisSpan`, `MathParameterSetting`, `MathPlotSettings` v1 parser, deterministic encoder, and `binding(to:)` validator).
   - Create: `Sources/PurloryDocumentEngine/MathGraph/MathGraphSource.swift` (`MathGraphSource` raw/equation projection, exact raw UTF-16 `directiveRange`, `DelimiterForm`, and `DirectiveStatus`).
   - Modify: `Sources/PurloryDocumentEngine/MathRenderer.swift` (extract equation via `MathGraphSource` before `adaptEscapedPhysicalNewlines` / `normalizePlainMultilineDisplaySource` when `isCompleteDisplay` is true).
   - Modify: `Sources/PurloryWorkspaceUI/Export/EpubExporter.swift` & `Sources/PurloryWorkspaceUI/Export/ManuscriptExportSnapshot.swift` (pass `isCompleteDisplay: !eofUnclosed` so closed `% plot:` blocks typeset and export equation-only MathML/alt text while incomplete EOF blocks retain literal text).
   - Test: `Tests/PurloryDocumentEngineTests/MathGraphSourceTests.swift`, `Tests/PurloryCoreTests/MathPlotProjectionTests.swift`.

3. **Task 3 (`#345` · Bounded Cartesian Expression Compiler & Shared Parameters)**
   - Create: `Sources/PurloryDocumentEngine/MathGraph/MathExpressionCompiler.swift` (independent deterministic tokenizer + recursive-descent AST/bytecode compiler for `y = f(x)`, `f(x) = ...`, `g(x) = ...`, and bare `f(x)` rows; implicit multiplication, `\frac`, `\sqrt`, `|...|`, `^`, trig/inverse-trig/exp/ln/log, `\pi`, `e`; ordered shared `MathGraphParameter` extraction across rows; explicit `MathCompileDiagnostic` for unsupported tokens without guessing).
   - Test: `Tests/PurloryDocumentEngineTests/MathExpressionCompilerTests.swift`.

4. **Task 4 (`#346` · Fixed-Budget Adaptive Curve Sampler & Discontinuity Splitting)**
   - Create: `Sources/PurloryDocumentEngine/MathGraph/AdaptivePlotSampler.swift` (`MathPlotViewport`, `MathSampledSegment`, `MathSampledCurve`, `MathSampledScene`, 8,192 moving / 32,768 settled evaluation budget, recursive curvature subdivision, non-finite/pole/sign-flip asymptote splitting for `1/x` and `\tan(x)`).
   - Test: `Tests/PurloryDocumentEngineTests/AdaptivePlotSamplerTests.swift`.

5. **Task 5 (`#347` · Multi-Occurrence Editor-Local Graph Session & Cancellable Worker)**
   - Create: `Sources/PurloryWorkspaceUI/Editor/MathGraphSession.swift` (`MathGraphSessionIdentity` keyed by `(ProjectDocumentKey?, UUID, NSRange)`, compiled-program memoization by equation text, cooperative actor worker with 1 in-flight + 1 latest pending request, stale-generation rejection, immediate pause/invalidation on `hasMarkedText()`, document/project switch, source mode, or teardown).
   - Modify: `Sources/PurloryWorkspaceUI/Editor/EditorMediaRenderState.swift` & `Sources/PurloryWorkspaceUI/Editor/BlockTextView.swift` (attach one `MathGraphSession` per `BlockTextView` occurrence and tear down in `cancelAsyncWork()`).
   - Test: `Tests/PurloryCoreTests/MathGraphSessionTests.swift`.

6. **Task 6 (`#348` · Stitch Screen `06` 1:1 `MathPreviewView` Graph Toggle, Canvas & Sliders)**
   - Create: `Sources/PurloryWorkspaceUI/Editor/MathGraphCanvasView.swift` (Stitch Screen `06` 1:1 `Canvas` coordinate plane with adaptive grid, `JetBrains Mono` `tabular-nums` ticks, Slate & Steel primary + copper dashed secondary curves, pointer drag pan, cursor-anchored magnify/zoom, `+`/`−`/`맞춤` corner controls, and VoiceOver summary elements).
   - Modify: `Sources/PurloryWorkspaceUI/Editor/MathPreviewView.swift` & `Sources/PurloryWorkspaceUI/Editor/BlockTextView+Overlays.swift` (Stitch `18pt` opaque editorial card, localized `그래프` toggle, `초기화` button, `a` parameter slider bar with `JetBrains Mono` `tabular-nums` readout, stable `NSHostingView` session reuse, focus retention across graph controls with Escape return to text view, and one-shot `applyMathPreviewReservation` height updates without per-frame relayout).
   - Test: `Tests/PurloryCoreTests/MathGraphPreviewIntegrationTests.swift`.

---

### Task 1: Bounded Math Group Lookup & Per-View Trace Phases (#343)

**Files:**
- Modify: `Sources/PurloryDocumentEngine/ParagraphRenderIndex.swift`
- Modify: `Sources/PurloryWorkspaceUI/Benchmark/EditorInputTraceRecorder.swift`
- Modify: `Sources/PurloryWorkspaceUI/Editor/BlockTextView+Attachments.swift`
- Test: `Tests/PurloryDocumentEngineTests/ParagraphRenderIndexTests.swift`
- Test: `Tests/PurloryCoreTests/DirtyMediaRenderTests.swift`

**Interfaces:**
- Consumes: `ParagraphRenderIndex.Record(length:block:open:close:newlines:)`
- Produces:
  - `ParagraphRenderIndex.owningMathGroup(containing offset: Int) -> NSRange?`
  - `EditorInputTraceRecorder.Phase.mathGroupLookup`, `.graphCompile`, `.graphSample`, `.graphSnapshot`, `.footerWrite`, `.forcedTextLayout`
  - `BlockTextView.lastExaminedMathRecordsForTesting: Int`

- [ ] **Step 1: Write the failing tests in `ParagraphRenderIndexTests.swift` and `DirtyMediaRenderTests.swift`**

Append to `Tests/PurloryDocumentEngineTests/ParagraphRenderIndexTests.swift`:

```swift
    func testOwningMathGroupBoundsVisitsAcrossThousandAdjacentGroups() {
        for groupCount in [1, 10, 1000] {
            var records: [Record] = []
            records.reserveCapacity(groupCount * 3)
            for _ in 0 ..< groupCount {
                records.append(Record(length: 3, block: .math, open: true))
                records.append(Record(length: 4, block: .math))
                records.append(Record(length: 3, block: .math, close: true))
            }
            let index = ParagraphRenderIndex(records: records)
            let targetGroup = groupCount / 2
            let interiorOffset = targetGroup * 10 + 4
            let owner = index.owningMathGroup(containing: interiorOffset)
            XCTAssertEqual(owner, NSRange(location: targetGroup * 10, length: 10), "groupCount=\(groupCount)")
            XCTAssertLessThan(
                index.lastLookupVisits,
                160,
                "Delimiter-aware lookup must scale with tree depth plus owning group size, not \(groupCount * 3) paragraphs"
            )
        }
    }

    func testOwningMathGroupDistinguishesStandaloneNeighborsAndUnclosedTail() {
        let koreanPrefix = "서문🙂\n".utf16.count
        let records: [Record] = [
            Record(length: koreanPrefix, block: .p),
            Record(length: 8, block: .math), // standalone single-line display math
            Record(length: 3, block: .math, open: true),
            Record(length: 5, block: .math),
            Record(length: 3, block: .math, close: true),
            Record(length: 3, block: .math, open: true), // unclosed tail at EOF
            Record(length: 4, block: .math)
        ]
        let index = ParagraphRenderIndex(records: records)
        XCTAssertNil(index.owningMathGroup(containing: 0))
        XCTAssertEqual(index.owningMathGroup(containing: koreanPrefix + 2), NSRange(location: koreanPrefix, length: 8))
        let groupStart = koreanPrefix + 8
        XCTAssertEqual(index.owningMathGroup(containing: groupStart + 4), NSRange(location: groupStart, length: 11))
        let unclosedStart = groupStart + 11
        XCTAssertEqual(index.owningMathGroup(containing: unclosedStart + 4), NSRange(location: unclosedStart, length: 7))
    }
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter ParagraphRenderIndexTests/testOwningMathGroup`
Expected: FAIL with `value of type 'ParagraphRenderIndex' has no member 'owningMathGroup'`.

- [ ] **Step 3: Implement `owningMathGroup(containing:)`, trace phases, and single-pass group membership**

In `Sources/PurloryDocumentEngine/ParagraphRenderIndex.swift`, add `owningMathGroup(containing:)`:

```swift
    /// Returns the delimiter-bounded display-math span owning `offset` in O(tree depth + group size).
    /// Standalone single-line math paragraphs (`!open && !close` without an enclosing open delimiter)
    /// return their own paragraph range; multiline `open ... close` groups return only that group.
    package func owningMathGroup(containing offset: Int) -> NSRange? {
        lastLookupVisits = 0
        guard offset >= 0, offset < utf16Length else { return nil }
        var totalVisits = 0
        guard let current = paragraph(containing: offset, visits: &totalVisits),
              current.record.block == .math else {
            lastLookupVisits = totalVisits
            return nil
        }

        // Walk backward at most to the nearest opener or non-member boundary.
        var groupStart = current.range.location
        var foundOpen = current.record.open
        if !foundOpen, !current.record.close {
            var probe = current.range.location
            var steps = 0
            while probe > 0, steps < 512,
                  let prev = paragraph(containing: probe - 1, visits: &totalVisits),
                  prev.record.block == .math, !prev.record.close {
                steps += 1
                if prev.record.open {
                    groupStart = prev.range.location
                    foundOpen = true
                    break
                }
                // Stop if prev is a standalone single-line math block unless an opener precedes it.
                groupStart = prev.range.location
                probe = prev.range.location
            }
            if !foundOpen {
                lastLookupVisits = totalVisits
                return current.range
            }
        } else if !foundOpen, current.record.close {
            var probe = current.range.location
            var steps = 0
            while probe > 0, steps < 512,
                  let prev = paragraph(containing: probe - 1, visits: &totalVisits),
                  prev.record.block == .math, !prev.record.close {
                steps += 1
                groupStart = prev.range.location
                if prev.record.open {
                    foundOpen = true
                    break
                }
                probe = prev.range.location
            }
            if !foundOpen {
                lastLookupVisits = totalVisits
                return current.range
            }
        }

        // From confirmed `foundOpen` at `groupStart`, walk forward to matching `close` (or run end if unclosed).
        var groupEnd = current.range.upperBound
        if foundOpen, !current.record.close || current.range.location == groupStart && !current.record.close {
            var probe = current.range.upperBound
            var steps = 0
            while probe < utf16Length, steps < 512,
                  let next = paragraph(containing: probe, visits: &totalVisits),
                  next.record.block == .math {
                if next.record.open { break }
                steps += 1
                groupEnd = next.range.upperBound
                if next.record.close { break }
                probe = next.range.upperBound
            }
        }
        lastLookupVisits = totalVisits
        return NSRange(location: groupStart, length: groupEnd - groupStart)
    }

    private func paragraph(containing offset: Int, visits: inout Int) -> Paragraph? {
        var node = root
        var base = 0
        while let current = node {
            visits += 1
            let leftLen = current.left?.length ?? 0
            if offset < base + leftLen {
                node = current.left
            } else if offset < base + leftLen + current.record.length {
                return Paragraph(
                    range: NSRange(location: base + leftLen, length: current.record.length),
                    record: current.record
                )
            } else {
                base += leftLen + current.record.length
                node = current.right
            }
        }
        return nil
    }
```

In `Sources/PurloryWorkspaceUI/Benchmark/EditorInputTraceRecorder.swift`, update `Phase`:

```swift
    enum Phase: String {
        case coordinator, serialization, binding, projection, forwarding, renderRefresh
        case mathGroupLookup, graphCompile, graphSample, graphSnapshot, footerWrite, forcedTextLayout
    }
```

In `Sources/PurloryWorkspaceUI/Editor/BlockTextView+Attachments.swift`:
- Update `mediaRenderWorkRanges(full:)` to expand viewport/selection edges via `owningMathGroup(containing: edge)` (keeping `previousMathGroups` union for dissolved delimiters).
- Update `mathGroup(containing:)` to query `owningMathGroup(containing: loc)` first (wrapped in `inputTraceRecorder?.beginPhase(.mathGroupLookup)`).
- Replace `for group in groups { let members = paras.filter { ... } }` in `refreshRenderedBlocks` with a single ordered `var paraCursor = 0` advance over `paras` so group membership runs in `O(G + P)` instead of `O(G * P)`.

- [ ] **Step 4: Run tests and lint to verify GREEN**

Run: `swift test --filter "ParagraphRenderIndexTests|DirtyMediaRenderTests|MultilineMathLifecycleTests|MultilineMathUXTests" && scripts/lint.sh --changed`
Expected: All tests PASS with 0 errors and 0 warnings.

- [ ] **Step 5: Commit**

```bash
git add Sources/PurloryDocumentEngine/ParagraphRenderIndex.swift \
        Sources/PurloryWorkspaceUI/Benchmark/EditorInputTraceRecorder.swift \
        Sources/PurloryWorkspaceUI/Editor/BlockTextView+Attachments.swift \
        Tests/PurloryDocumentEngineTests/ParagraphRenderIndexTests.swift \
        Tests/PurloryCoreTests/DirtyMediaRenderTests.swift
git commit -m "Bound adjacent display-math group lookup and add graph trace phases (#343)"
```

---

### Task 2: Display Math Source Projection & `% plot: v=1` Parser (#344)

**Files:**
- Create: `Sources/PurloryDocumentEngine/MathGraph/MathPlotSettings.swift`
- Create: `Sources/PurloryDocumentEngine/MathGraph/MathGraphSource.swift`
- Modify: `Sources/PurloryDocumentEngine/MathRenderer.swift`
- Modify: `Sources/PurloryWorkspaceUI/Export/EpubExporter.swift`
- Modify: `Sources/PurloryWorkspaceUI/Export/ManuscriptExportSnapshot.swift`
- Test: `Tests/PurloryDocumentEngineTests/MathGraphSourceTests.swift`
- Test: `Tests/PurloryCoreTests/MathPlotProjectionTests.swift`

**Interfaces:**
- Consumes: Raw display-math interior string from `BlockTextView`, `ManuscriptExportSnapshot`, and `EpubExporter`.
- Produces:
  - `package struct MathAxisSpan: Equatable, Sendable { package let lower: Double; package let upper: Double }`
  - `package struct MathParameterSetting: Equatable, Sendable { package let name: String; package let value: Double; package let range: MathAxisSpan; package let hasCustomRange: Bool }`
  - `package struct MathPlotSettings: Equatable, Sendable` (`version`, `xSpan`, `ySpan`, `gridEnabled`, `parameters`, `encodedDirective() -> String`, `binding(to parameterNames: [String]) -> Result<[MathParameterSetting], String>`)
  - `package struct MathGraphSource: Equatable, Sendable` (`rawSource`, `equationSource`, `isCompleteDisplay`, `directiveRange: NSRange?`, `status: DirectiveStatus`)

- [ ] **Step 1: Write the failing tests in `Tests/PurloryDocumentEngineTests/MathGraphSourceTests.swift`**

```swift
import Foundation
@testable import PurloryDocumentEngine
import XCTest

final class MathGraphSourceTests: XCTestCase {
    func testParsesVersionedAndUnversionedV1HeadersWithExactRawUTF16Range() throws {
        let raw = "\n  % plot: v=1, x=[-4,4], y=[-3,3], b=2, a=1.5[-3,3], grid=0\ny = a\\sin(bx)\n"
        let projected = MathGraphSource.extract(rawSource: raw, isCompleteDisplay: true)
        XCTAssertEqual(projected.rawSource, raw)
        XCTAssertEqual(projected.equationSource.trimmingCharacters(in: .whitespacesAndNewlines), "y = a\\sin(bx)")
        let directiveRange = try XCTUnwrap(projected.directiveRange)
        XCTAssertEqual((raw as NSString).substring(with: directiveRange), "  % plot: v=1, x=[-4,4], y=[-3,3], b=2, a=1.5[-3,3], grid=0")
        guard case .supported(let settings) = projected.status else {
            return XCTFail("Expected supported settings, got \(projected.status)")
        }
        XCTAssertEqual(settings.xSpan, MathAxisSpan(lower: -4, upper: 4))
        XCTAssertEqual(settings.ySpan, MathAxisSpan(lower: -3, upper: 3))
        XCTAssertFalse(settings.gridEnabled)
        XCTAssertEqual(
            settings.encodedDirective(),
            "% plot: v=1, x=[-4,4], y=[-3,3], grid=0, a=1.5[-3,3], b=2"
        )
    }

    func testRejectsFutureVersionsDuplicatesMalformedNumbersAndIncompleteBlocksSafely() {
        let future = MathGraphSource.extract(
            rawSource: "% plot: v=9, kind=hypermesh\ny = x",
            isCompleteDisplay: true
        )
        if case .unsupportedVersion(let v) = future.status {
            XCTAssertEqual(v, 9)
        } else {
            XCTFail("Expected unsupportedVersion, got \(future.status)")
        }
        XCTAssertEqual(future.equationSource.trimmingCharacters(in: .whitespacesAndNewlines), "y = x")

        let duplicate = MathGraphSource.extract(
            rawSource: "% plot: v=1, a=1, a=2\ny = ax",
            isCompleteDisplay: true
        )
        if case .invalid = duplicate.status {} else { XCTFail("Expected invalid on duplicate key") }

        let incomplete = MathGraphSource.extract(
            rawSource: "% plot: v=1, x=[-4,4]\ny = x",
            isCompleteDisplay: false
        )
        XCTAssertEqual(incomplete.status, .absent)
        XCTAssertEqual(incomplete.equationSource, "% plot: v=1, x=[-4,4]\ny = x")

        let escapedPercent = MathGraphSource.extract(
            rawSource: "\\% plot: v=1\ny = x",
            isCompleteDisplay: true
        )
        XCTAssertEqual(escapedPercent.status, .absent)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter MathGraphSourceTests`
Expected: FAIL with `cannot find 'MathGraphSource' in scope`.

- [ ] **Step 3: Implement `MathPlotSettings`, `MathGraphSource`, and `MathRenderer` / `EpubExporter` equation extraction**

Create `Sources/PurloryDocumentEngine/MathGraph/MathPlotSettings.swift` and `Sources/PurloryDocumentEngine/MathGraph/MathGraphSource.swift`:
- Cap `% plot:` line at `1024` UTF-8 bytes; only inspect the **first non-blank interior line** when `isCompleteDisplay == true`.
- If a second `% plot:` line appears later in the block, mark status `.invalid("중복된 % plot 헤더가 있습니다")` so automatic rewriting is disabled while keeping authored bytes intact.
- Parse ASCII decimal numbers (`[-+]?[0-9]+(\.[0-9]+)?([eE][-+]?[0-9]+)?`), require `lower.isFinite && upper.isFinite && lower < upper && (upper - lower).isFinite && (upper - lower) > 1e-9 && abs(lower) <= 1e6 && abs(upper) <= 1e6`.
- Default `x` and `y` spans to `[-5, 5]`, `gridEnabled` to `true`, parameter default range to `[-5, 5]` (or custom `val[lo,hi]` requiring `lo <= val && val <= hi`).
- Update `MathRenderer.renderingSource(_:labelMode:isCompleteDisplay:)` (default `isCompleteDisplay: Bool = true` for `.display`) to extract `MathGraphSource.extract(rawSource: latex, isCompleteDisplay: labelMode == .display && isCompleteDisplay).equationSource` **before** `adaptEscapedPhysicalNewlines` and `normalizePlainMultilineDisplaySource`, and key `MathRenderer.render` cache by extracted `equationSource` so transient `% plot:` header edits reuse cached formula images!
- Update `EpubExporter.flushMath(isComplete: Bool)` to pass `isCompleteDisplay: false` on unclosed EOF flush and `equationSource` to `MTMathListBuilder` / MathML `alttext`.

- [ ] **Step 4: Run tests to verify GREEN**

Run: `swift test --filter "MathGraphSourceTests|MathPlotProjectionTests|MathRoundTripTests|MultilineMathUXTests" && scripts/lint.sh --changed`
Expected: PASS (0 failures, 0 warnings).

- [ ] **Step 5: Commit**

```bash
git add Sources/PurloryDocumentEngine/MathGraph/ \
        Sources/PurloryDocumentEngine/MathRenderer.swift \
        Sources/PurloryWorkspaceUI/Export/EpubExporter.swift \
        Sources/PurloryWorkspaceUI/Export/ManuscriptExportSnapshot.swift \
        Tests/PurloryDocumentEngineTests/MathGraphSourceTests.swift \
        Tests/PurloryCoreTests/MathPlotProjectionTests.swift
git commit -m "Extract display-math % plot v1 settings and share equation projection (#344)"
```

---

### Task 3: Bounded Cartesian Expression Compiler & Shared Parameters (#345)

**Files:**
- Create: `Sources/PurloryDocumentEngine/MathGraph/MathExpressionCompiler.swift`
- Test: `Tests/PurloryDocumentEngineTests/MathExpressionCompilerTests.swift`

**Interfaces:**
- Consumes: `equationSource: String` from `MathGraphSource`.
- Produces:
  - `package struct MathCompiledRow: Equatable, Sendable` (`label: String`, `expressionSource: String`, `parameterNames: [String]`, `evaluate(x: Double, parameters: [String: Double]) -> Double`)
  - `package struct MathCompiledProgram: Equatable, Sendable` (`rows: [MathCompiledRow]`, `sharedParameters: [String]`)
  - `package enum MathCompileResult: Equatable, Sendable { case compiled(MathCompiledProgram); case unsupported(reason: String) }`
  - `package enum MathExpressionCompiler { package static func compileCartesian(_ equationSource: String) -> MathCompileResult }`

- [ ] **Step 1: Write the failing tests in `Tests/PurloryDocumentEngineTests/MathExpressionCompilerTests.swift`**

Cover:
1. Implicit multiplication & functions: `y = a\sin(bx)`, `2ax`, `\sin^2(x) + \cos^2(x) == 1`, `\frac{1}{x}`, `\sqrt{1 - x^2}`, `|x - a|`, `\pi`, `e^{-x}`.
2. Multi-row shared parameter extraction:
   ```latex
   f(x) = x^3 - 3ax
   g(x) = 3x^2 - 3a
   ```
   Asserts `program.rows.count == 2`, `program.sharedParameters == ["a"]`, and exact evaluations at `x = 1, a = 1` (`f(1) == -2`, `g(1) == 0`).
3. Strict rejection without guessing: subscripts `y = x_2`, inequalities `y \le x`, unknown commands `\oint f`, matrices `\begin{bmatrix}...\end{bmatrix}`, or free `y` on RHS `x^2 + y^2 = 1` return `.unsupported(reason:)` (never silently dropping subscripts like `SwiftMath` atoms do).

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter MathExpressionCompilerTests`
Expected: FAIL with `cannot find 'MathExpressionCompiler' in scope`.

- [ ] **Step 3: Implement `MathExpressionCompiler`**

Implement a deterministic, zero-allocation-per-eval stack bytecode VM (`[Instruction]`: `.const(Double)`, `.loadX`, `.loadParam(Int)`, `.neg`, `.add`, `.sub`, `.mul`, `.div`, `.pow`, `.unary(UnaryOp)`) compiled by a full-consumption LaTeX lexer + Pratt/recursive-descent parser over normalized rows (splitting top-level newlines / `\\` outside `\begin{...}`, stripping optional `\left` / `\right` / `\,` spacing tokens, rejecting unconsumed tokens, subscripts `_`, relations `<, >, \le, \ge`, or `y` on RHS).

- [ ] **Step 4: Run tests to verify GREEN**

Run: `swift test --filter MathExpressionCompilerTests && scripts/lint.sh --changed`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/PurloryDocumentEngine/MathGraph/MathExpressionCompiler.swift \
        Tests/PurloryDocumentEngineTests/MathExpressionCompilerTests.swift
git commit -m "Compile bounded Cartesian LaTeX expressions and shared parameters (#345)"
```

---

### Task 4: Fixed-Budget Adaptive Curve Sampler & Discontinuity Splitting (#346)

**Files:**
- Create: `Sources/PurloryDocumentEngine/MathGraph/AdaptivePlotSampler.swift`
- Test: `Tests/PurloryDocumentEngineTests/AdaptivePlotSamplerTests.swift`

**Interfaces:**
- Consumes: `MathCompiledProgram`, `MathAxisSpan` (`xSpan`, `ySpan`), parameter values `[String: Double]`, `quality: SamplingQuality` (`.moving` max `8_192` evals, `.settled` max `32_768` evals).
- Produces:
  - `package struct MathPlotPoint: Equatable, Sendable { package let x: Double; package let y: Double }`
  - `package struct MathSampledCurve: Equatable, Sendable { package let label: String; package let segments: [[MathPlotPoint]] }`
  - `package struct MathSampledScene: Equatable, Sendable { package let xSpan: MathAxisSpan; package let ySpan: MathAxisSpan; package let curves: [MathSampledCurve]; package let evaluationsUsed: Int; package let budgetExhausted: Bool }`

- [ ] **Step 1: Write the failing tests in `Tests/PurloryDocumentEngineTests/AdaptivePlotSamplerTests.swift`**

Cover:
1. Smooth accuracy on `y = \sin(10x)` within budget.
2. Pole & asymptote splitting on `y = \frac{1}{x}` and `y = \tan(x)` over `x \in [-4, 4], y \in [-3, 3]`: assert `segments.count >= 2` and **zero** segment bridges across `x = 0` or `x = \pm \pi/2` with opposite-sign steep jump.
3. Domain gap splitting on `y = \sqrt{x^2 - 1}` over `[-3, 3]`: two disjoint segments (`x <= -1` and `x >= 1`).
4. Hard evaluation ceiling enforcement (`evaluationsUsed <= 8_192` for `.moving` and `<= 32_768` for `.settled`).

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter AdaptivePlotSamplerTests`
Expected: FAIL with `cannot find 'AdaptivePlotSampler' in scope`.

- [ ] **Step 3: Implement `AdaptivePlotSampler`**

Sample an initial uniform grid (`192` intervals `.moving`, `384` `.settled`), recursively bisect intervals up to depth `8` where screen-normalized midpoint deviation exceeds `0.35 px` while remaining under the shared evaluation budget across all rows, clip boundary crossings linearly against `[yMin - margin, yMax + margin]`, and split segments whenever `y` is non-finite or exhibits monotonic reversal / jump ratio characteristic of a pole.

- [ ] **Step 4: Run tests to verify GREEN**

Run: `swift test --filter AdaptivePlotSamplerTests && scripts/lint.sh --changed`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/PurloryDocumentEngine/MathGraph/AdaptivePlotSampler.swift \
        Tests/PurloryDocumentEngineTests/AdaptivePlotSamplerTests.swift
git commit -m "Sample Cartesian curves with adaptive refinement and pole splitting (#346)"
```

---

### Task 5: Multi-Occurrence Editor-Local Graph Session & Cancellable Worker (#347)

**Files:**
- Create: `Sources/PurloryWorkspaceUI/Editor/MathGraphSession.swift`
- Modify: `Sources/PurloryWorkspaceUI/Editor/EditorMediaRenderState.swift`
- Modify: `Sources/PurloryWorkspaceUI/Editor/BlockTextView.swift`
- Test: `Tests/PurloryCoreTests/MathGraphSessionTests.swift`

**Interfaces:**
- Consumes: `MathGraphSource`, `MathExpressionCompiler`, `AdaptivePlotSampler`, `EditorInputTraceRecorder`.
- Produces:
  - `@MainActor final class MathGraphSession: ObservableObject` owned 1-per-`BlockTextView` occurrence (`ManuscriptViewID` / view UUID), tracking `(documentIdentity, viewUUID, blockRange, storageEditGeneration, requestGeneration)`, bounded worker queue (1 in-flight + 1 latest pending), and immediate cancellation/invalidation on `hasMarkedText()`, document switch, source mode, or `cancelAsyncWork()`.

- [ ] **Step 1: Write the failing tests in `Tests/PurloryCoreTests/MathGraphSessionTests.swift`**

Verify:
1. Submitting 1,000 rapid parameter updates bounds worker execution (1 in-flight + 1 latest pending), performs **0** recompiles for unchanged equation source, and converges on exact final parameter values.
2. Stale completions from an older block range, different `BlockTextView` occurrence (`D12` dual-split), or superseded equation text are discarded.
3. Active Hangul IME (`setMarkedText`) blocks publication and schedules **0** graph tasks during ordinary prose typing.

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter MathGraphSessionTests`
Expected: FAIL with `cannot find 'MathGraphSession' in scope`.

- [ ] **Step 3: Implement `MathGraphSession` and wire teardown into `BlockTextView.cancelAsyncWork()`**

Keep compilation memoized by `equationSource` (bounded 32-entry dictionary) and run `AdaptivePlotSampler.sample(...)` on a dedicated cooperative worker actor checking `Task.isCancelled` between rows, publishing back to `@MainActor` only when `(ownerIdentity, blockRange, sourceRevision, requestGeneration)` still match and `!editor.hasMarkedText()`.

- [ ] **Step 4: Run tests to verify GREEN**

Run: `swift test --filter MathGraphSessionTests && scripts/lint.sh --changed`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/PurloryWorkspaceUI/Editor/MathGraphSession.swift \
        Sources/PurloryWorkspaceUI/Editor/EditorMediaRenderState.swift \
        Sources/PurloryWorkspaceUI/Editor/BlockTextView.swift \
        Tests/PurloryCoreTests/MathGraphSessionTests.swift
git commit -m "Add multi-occurrence editor-local graph session and bounded worker (#347)"
```

---

### Task 6: Stitch Screen `06` 1:1 `MathPreviewView` Graph Toggle, Canvas & Sliders (#348)

**Files:**
- Create: `Sources/PurloryWorkspaceUI/Editor/MathGraphCanvasView.swift`
- Modify: `Sources/PurloryWorkspaceUI/Editor/MathPreviewView.swift`
- Modify: `Sources/PurloryWorkspaceUI/Editor/BlockTextView+Overlays.swift`
- Modify: `Sources/PurloryWorkspaceUI/Editor/BlockTextView+Attachments.swift`
- Test: `Tests/PurloryCoreTests/MathGraphPreviewIntegrationTests.swift`

**Stitch Screen `06 · 이미지와 수식` (`node_f4961bdef31c45efa722fbc7e4642535`) 1:1 Token Mapping:**
- Card container (`.mgraph-card`): `18pt` continuous superellipse, 100% opaque `theme.activeToolSurfaceC` (`--well`), `1.5pt` stroke `theme.blueC.opacity(0.42)` when expanded (`1pt` `theme.paperRimC` when collapsed), `padding: 11pt 15pt`, `gap: 8pt`, zero translucent blur/vibrancy.
- Header bar: `DISPLAY MATH · 그래프 탐색` (`JetBrains Mono` `10pt` semibold `theme.blueC`) + `미고정 · 원문 유지` badge + segmented `26pt` pill group (`그래프` toggle button, `초기화` reset button; `고정` stays hidden until Milestone 2 `#351` lands!).
- Formula row (`.mg-eq`): `11pt` radius opaque `theme.editorSurfaceC` (`--paper`), `1pt` `theme.paperRimC`, rendered formula `NSImage` + curve legend (`f(x)` solid Slate & Steel `theme.blueC`, `g(x)` `6,4` dashed `#B85C38` Light / `#F0A47A` Dark).
- Coordinate plane (`.mg-stage`): `176–204pt` height, `12pt` radius opaque `theme.editorSurfaceC`, `1pt` `theme.paperRimC`, adaptive grid (`theme.hairlineC`), major axes, `JetBrains Mono` `9.5pt` `tabular-nums` ticks, drag-to-pan, pointer-anchored magnify/scroll-zoom, bottom-right `−` / `+` / `맞춤` cluster (`20pt` buttons, tactile `scale(0.97)` press).
- Parameter bar (`.mg-pbar`): `11pt` radius opaque `theme.editorSurfaceC`, symbol label (`JetBrains Mono` `12pt` semibold `theme.blueC`), continuous slider, `JetBrains Mono` `11.5pt` `tabular-nums` value field (`44pt` right-aligned) + bounds label `[-5, 5]`.

- [ ] **Step 1: Write the failing integration tests in `Tests/PurloryCoreTests/MathGraphPreviewIntegrationTests.swift`**

Verify:
1. Entering `$$y=a\sin(bx)$$`, expanding **그래프**, dragging sliders 100 times, panning, zooming, and resetting leaves `editor.serialize()` byte-identical (`$$y=a\sin(bx)$$`), produces **0** undo entries, **0** dirty save flags, **0** forced TextKit relayouts per slider tick, and reserves non-overlapping paragraph spacing once via `applyMathPreviewReservation`.
2. Two-row cubic + derivative (`f(x)=x^3-3ax` and `g(x)=3x^2-3a`) shares one `a` slider and exposes accessible equation, axes, and parameter elements outside `Canvas`.
3. Narrow dual-split column (`< 600pt` sheet width) constrains `MathPreviewView` cleanly within `maxWidth` with zero horizontal clipping, while preserving editor focus, Hangul IME composition, and Escape return.

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter MathGraphPreviewIntegrationTests`
Expected: FAIL because `MathPreviewView` has no graph toggle or `MathGraphSession` integration yet.

- [ ] **Step 3: Implement `MathGraphCanvasView` and `MathPreviewView` integration**

- Keep a single `NSHostingView<MathPreviewView>` instance in `overlayState.mathPreviewHost` while updating `rootView` bound to the stable `mediaState.graphSession`.
- Call `applyMathPreviewReservation` only when `isGraphExpanded` or parameter row count changes height—never on slider value, pan, or zoom updates.
- Keep `isEditingMath` active while a child control inside `overlayState.mathPreviewHost` holds window first responder, and return focus cleanly to `BlockTextView` on `Escape` or when caret leaves the owning math group.

- [ ] **Step 4: Run full Milestone 1 verification**

Run:
```bash
scripts/lint.sh
swift build
swift build --product PurloryBench
scripts/test-fast.sh --all --skip-build
```
Expected: All builds, lints, module-boundary checks, unused-declaration checks, and all test suites PASS with 0 warnings and 0 failures.

- [ ] **Step 5: Commit**

```bash
git add Sources/PurloryWorkspaceUI/Editor/MathGraphCanvasView.swift \
        Sources/PurloryWorkspaceUI/Editor/MathPreviewView.swift \
        Sources/PurloryWorkspaceUI/Editor/BlockTextView+Overlays.swift \
        Sources/PurloryWorkspaceUI/Editor/BlockTextView+Attachments.swift \
        Tests/PurloryCoreTests/MathGraphPreviewIntegrationTests.swift
git commit -m "Integrate Stitch Screen 06 interactive math graph preview (#348)"
```
