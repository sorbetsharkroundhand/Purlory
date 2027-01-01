# Purlory — Agent Guide

Local macOS writing app (macOS 14+, Swift 6, `-warnings-as-errors`), Fiction First; General writing and AI-disabled editing remain supported.

## Read only what the task needs
- This file contains shared invariants. Do not reread it if already present in context.
- Before planning/coding an issue, refresh the checkout and read that issue's current body plus relevant recent comments/linked active PR. Follow actual blockers, not every related issue.
- Read [release epic #99](https://github.com/sorbetsharkroundhand/Purlory/issues/99) when deciding scope/dependencies; [gate #119](https://github.com/sorbetsharkroundhand/Purlory/issues/119) for RC work.
- Use `PLAN.md` as an optional code/document index. Search paths/symbols, then read relevant sections.
- Historical specs, plans, benchmarks and README vision are not current implementation contracts. Read them only to answer a concrete question.
- Old inline `CLAUDE.md §N` / `PLAN §N` citations are historical references, not live requirements. Verify any relevant invariant against this guide and the current issue; update stale citations opportunistically when touching that code, not through a bulk comment rewrite.
- Do not routinely fetch all open issues, unrelated PRs, or every plan/skill. Follow applicable higher-priority skill requirements; repository guidance cannot disable them.
- If sources conflict, report the specific conflict before coding. Current issue contracts take precedence over historical repo plans; user instructions remain authoritative.

## Architecture and module boundaries
- Layer order: `PurloryFoundation` → `PurloryStorage` / `PurloryInference` / `PurloryDocumentEngine` / `PurloryKoreanBackend` → `PurloryIntelligence` → `PurloryWorkspaceUI` → `PurloryCore` → `Purlory` / `PurloryBench`.
- Enforce boundaries with `scripts/check-module-boundaries.py`. Generic project/storage code must not depend on Fiction types.
- Keep Knowledge logic out of `BlockTextView` and `EntryStore`.
- All Swift targets compile with `-warnings-as-errors`; keep declarations used and clean (`scripts/check-unused-code.py`).

## Product, data, and security invariants
- Editor first; no model/network setup required to write. Local inference only, no telemetry.
- Manuscript and user decisions are durable; derived Intelligence is rebuildable.
- Never migrate legacy `entries.json` in place. Verify a new project before activation; failure preserves the previous valid state.
- Reject path traversal/symlink escape. Cache cleanup must not delete user data.
- Credentials/tokens (GitHub remote backup, OAuth) belong exclusively in macOS Keychain, never in plaintext files or `UserDefaults`. Avoid unprompted Keychain access when remote backup is not configured.
- Important claims require supporting original evidence; uncertain inference stays quiet.
- Cursor-bounded completion excludes future knowledge. Explicit whole-project inspection has its own scope.
- Keep scene hashes distinct from persistent manuscript IDs; use `EvidenceAnchor` across layers and `SourceAnchor` for re-anchoring.
- Style preferences belong to `WriterStyleProfile`, not User Canon.

## Editor and execution invariants
- Preserve Hangul IME; never generate Ghost during marked text.
- Preserve Ghost Tab accept / right-arrow partial / Esc reject, cursor-line highlight, undo, autosave/recovery and Markdown/EPUB/media/math round-trip.
- Tool transitions, sidebar actions, mini-rail actions, and edge-peek triggers must preserve editor focus, selection, undo stack, and active Hangul composition (`refusesFirstResponder = true` on native AppKit controls unless explicitly invoked to move focus).
- No disk scan, retrieval LLM call or rebuild in prediction hot paths.
- Background tasks are cancellable, project/generation scoped, stale-safe, hash-memoized where applicable, thermal/low-power aware, and yield immediately to foreground Ghost.
- Incremental work is normal; full rebuild is load/recovery/global-restyle.

## Workspace UI and Stitch design fidelity
- Current visual reference: Stitch project `16881355090223901048` (`03 · 기본 집필과 문서 메뉴`, `purlory-fullscreen-shell` + `HybridMultiDoc`) — single-window fullscreen desk shell (`10/10/10/12pt` padding, no detached external `NSPanel` rail), opaque `24pt` continuous superellipse paper sheets, single-row `46pt` transparent concentric tab headers (`12/16/6/16` padding, zero recessed gray tab strip), 3-stage sidebar collapse (`254pt` unified sidebar hosting the window traffic lights → full-height `46pt` internal mini rail with `10pt` trailing margin and 2 bottom icons while traffic lights slide `-12pt` and fade out with the sidebar → typing auto-hide with cursor-tracking Gaussian left-edge peek), focus-dot footers, and Reduce-Motion-aware 4-layer theme wave transition (`sheen` + `crest` + `echo` + `tail`) with `180°` icon rotation and click pulse.
- Keep manuscript surfaces opaque with zero whole-window or stacked glass; honor `Reduce Motion`, `Reduce Transparency`, and `Increase Contrast`.
- On AppKit `CALayer` circles/capsules, clamp `cornerRadius` to `min(bounds.width, bounds.height) / 2` with `masksToBounds = true` (never assign `999` to a `CALayer` directly). Use centered `CATransform3D` around `bounds.midX/midY` for press scales and rotations on AppKit layers.
- **Live Stitch MCP fetch first**: Before implementing or modifying any Stitch-driven UI or motion, fetch the live project screens, raw HTML/CSS/JS, thumbnail/screenshots, and global `DESIGN.md` directly via Stitch MCP (`list_projects`, `list_screens`, `get_screen`, `download_file`) and verify freshness against any local copy. Never rely on prior summaries, memory, or stale local caches.
- **Zero improvisation / 1:1 Stitch reproduction**: Reproduce the fetched Stitch screen 1:1. Never add, omit, rename, reorder, or substitute controls, icons, header rows, background strips, corner radii, padding, traffic-light placement/visibility, or surface layers based on personal preference or silent macOS compromises.
- **Full cascade, DOM, motion & script audit first**: Before editing code, audit the complete final effective CSS cascade (every `<style>` block in document order, especially the last override stylesheet), full DOM hierarchy/ownership (including where traffic lights and sibling flex containers live), and all `<script>` state transitions. Extract every `transition`, `@keyframes`, `duration`, `cubic-bezier`, `transform`/`translate`/`scale`, `opacity`, `delay`, `shadow`/`drop-shadow`, and `:hover`/`:active` rule into an explicit checklist and map each one 1:1 to Swift/AppKit/CoreAnimation.
- **Single-clock motion & 120fps non-rewrap reflow**: Drive coupled flex siblings (`#binder-sidebar` → `#mini-rail` → paper sheet stage) in exact Stitch DOM order from a single unified `120Hz` `CADisplayLink` clock—never mix separate SwiftUI `.animation` and AppKit `CADisplayLink` clocks on adjacent resizing panes. Honor Stitch `DESIGN.md §6` (*"Commit layout once ... Never interpolate line width"*): defer `NSTextContainer.size.width` re-wrapping on `BlockTextView` during active reflow animations (recentering horizontal inset only) and commit the final text container width once upon settle so long manuscripts (200k+ chars) remain locked at 120fps with zero braking/stutter.
- **Never bend Stitch design for stale visual tests**: Do not distort a new Stitch design (e.g., keeping an old tab strip height, gray strip background, extra header row, or retired button) to make outdated geometry/pixel tests pass. Preserve functional and safety invariants (IME, focus, undo, drag/split, data integrity), and update legacy visual-spec tests to match the new Stitch contract.
- **Escalate real conflicts before coding**: If a Stitch element genuinely conflicts with a macOS native invariant or user-data access rule, stop and report the exact conflict with options to the user instead of inventing a silent compromise.
- **Frame-inclusive visual & deterministic motion verification**: Before claiming Stitch work is complete, render and visually inspect actual app/harness PNG screenshots—including the real macOS window frame (`NSThemeFrame` with live traffic lights), not `contentView` alone—across every key state (split-pane multi-tab and single-tab sheets, light and dark appearances, expanded sidebar and collapsed mini-rail) side-by-side against the Stitch reference. Check header row count, concentric corner padding, traffic-light alignment/hiding, left/right title baseline alignment, exact button/icon counts, label truncation, and surface hierarchy until visual diff is zero, and lock motion continuity (mid-flight frames via `frameAnimationTime`, viewport steps, completion settle, `Reduce Motion`, traffic-light visibility transitions, and deferred text reflow) with deterministic regression tests.

## Verification and delivery
- Compile: `swift build`; tests: `swift test`; bench compile: `swift build --product PurloryBench`.
- Lint, format, boundaries & unused code: `scripts/lint.sh` (or `scripts/lint.sh --changed` / `--fix` / `--analyze`).
- Runtime & bundle: `scripts/prepare-korean-backend.sh` and `scripts/prepare-metallib.sh` when needed; bundle: `scripts/build-purlory-app.sh` (auto-selects local `Apple Development` / `Developer ID Application` / `Purlory Local Dev` or `PURLORY_CODESIGN_IDENTITY`, falling back to ad-hoc `-`); smoke: `scripts/smoke-purlory-app.sh`; UI: `scripts/ui-smoke-purlory-app.sh`.
- During the #99 implementation pass, batch local actual-app/UI tests after implementation. Keep deterministic correctness tests and required CI per PR; the final native/IME/accessibility checks identify one candidate artifact. See `docs/release/verification-and-support.md`.
- Isolate UI tests with `CFFIXED_USER_HOME`, not HOME alone; never use real manuscripts.
- Keep main buildable; compare stale branches before editing; prefer one bounded issue/PR.
- New behavior needs failing regression coverage before implementation. Never weaken CI.
- Preserve access to user data before retiring UI. Close issues only after main merge and required CI/E2E evidence.
- Ad-hoc bundle smoke is not Store distribution proof; follow #150/#119.
- English for repo docs, issues, PRs and implementation comments; localized UI/Korean-specific fixtures may use Korean.

## Graph rendering reference
- For graph rendering, scene structure, or an unfamiliar visualization, consult the original [3b1b/manim](https://github.com/3b1b/manim) implementation first. Follow [the native mapping](docs/graph-rendering.md) and record any relevant tradeoffs in the change. Keep the interactive editor, offline snapshots, and publishing pipeline on the same Swift geometry. Do not require Python, network access, or a Manim installation to open a document.
