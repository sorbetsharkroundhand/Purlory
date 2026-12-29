# Design System: Purlory for macOS
**Project ID:** 16881355090223901048

## 1. Visual Theme & Atmosphere
Purlory is a calm, opaque, local-first macOS literary workspace built around a fullscreen editorial desk and tactile continuous-superellipse paper sheets. Every manuscript surface is 100% opaque—never translucent whole-window glass or stacked vibrancy—creating a quiet, book-grade reading and writing environment with zero telemetry and no mandatory AI or network setup. Chrome recedes behind prose through a three-stage collapsible binder, whisper-quiet hairlines, and four curated literary palettes, while guaranteeing WCAG AA contrast (4.5:1 text, 3:1 essential UI boundaries) and full Reduce Motion, Reduce Transparency, and Increase Contrast support.

## 2. Color Palette & Roles
### Default Release Theme — Slate & Steel (`기본 · Purlory`)
* **Editorial Desk Backdrop (`frameSurface`):** Cool Pearl Slate (`#E9EBEE` light) / Deep Obsidian Desk (`#151719` dark) — Fullscreen window desk behind paper sheets and the transparent unified binder.
* **Active Manuscript Paper (`editorSurface`):** Crisp Warm-Cool Paper (`#FAFBFC` light) / Charcoal Editorial Sheet (`#1E2023` dark) — Opaque primary writing canvas and onboarding surface.
* **Secondary Split Paper (`inactiveEditorSurface`):** Recessed Mist Paper (`#F2F4F7` light) / Quiet Slate Sheet (`#15181B` dark) — Unfocused split-pane sheet surface (`0.92` resting opacity, `0.98` on hover).
* **Tool & Inspector Well (`activeToolSurface` / `washSurface`):** Soft Stone Well (`#ECEEF1` light, `#1D2022` dark) and Subtle Chrome Wash (`rgba(25, 28, 30, 0.04)` light, `rgba(255, 255, 255, 0.04)` dark) — Internal mini-rail, search wells, and docked inspector cards.
* **Primary Prose Ink (`ink`):** Deep Editorial Charcoal (`#191C1E` light) / Crisp Alabaster Ink (`#E1E2E5` dark) — Manuscript prose, headings, and active titles.
* **Secondary & Muted Chrome Ink (`ink2` / `ink3` / `mutedInk`):** Balanced Graphite (`#45474B` / `#484B52` light, `#C6C6CB` / `#9FA4AD` dark) and Quiet Metadata Slate (`#686D75` light, `#969DA6` dark) — Inactive tabs, folder paths, breadcrumbs, and word-count footers.
* **Steel Literary Accent & Caret (`blue` / `novel`):** Deep Steel Blue (`#305C84` light) / Luminous Ice Steel (`#A6CFFF` dark; selected row label `#A9CDEE`) — Caret bar, active mode pills, focus dots, selection tint (`16%` light / `22%` dark), and primary CTAs.
* **Interactive Fills & Hairlines (`activeBg` / `hover` / `borderHairline`):** Mist Blue Selection (`#DFEAF5` light, `#223B50` dark; selected document row `#30353B` dark), Tactile Hover (`#E7E8EB` light, `#282A2D` dark), and Whisper Hairline (`#C6C6CB` at `26%` alpha light, `#45474B` / `rgba(255,255,255,0.07)` dark).
* **Semantic Status (`danger` / `warning` / `ghostSuggestion`):** Crimson Alert (`#BA1A1A` light, `#FFB4AB` dark), Amber Conflict Warning (`#8F5300` light, `#FFB340` dark), and Readable Inline Ghost Prose (`#555961` light, `#9FA6B0` dark).

### Curated Warm Literary Presets
* **Claude (`양피지·클레이`):** Warm Parchment (`#F7F5EE` light / `#242320` dark) with Terracotta Clay accent (`#A64726` light / `#E18464` dark).
* **Sepia (`고서·월넛`):** Antique Book Paper (`#F5EEDB` light / `#201B17` dark) with Rich Walnut accent (`#8B421F` light / `#DFA06A` dark).
* **Sage (`서재·세이지`):** Calm Study Linen (`#F6F6EF` light / `#1A1D19` dark) with Botanical Forest Sage accent (`#2B5E42` light / `#8FBD9A` dark).

## 3. Typography Rules
* **Manuscript & Display Serif (`Noto Serif KR` Variable):** Used for all manuscript prose (`16px–20px`, default `17px`, proportional line-height `1.6–2.0`, natural Hangul `keep-all` cadence), inline Ghost suggestions (matching exact baseline), document titles (`22px–28px` semibold), match previews, and the `66px` (`-2.5px` tracking) onboarding wordmark.
* **Workspace UI Sans (`Pretendard Variable`):** Clean geometric Korean/Latin UI sans for binder navigation (`12.5px`), concentric pill tabs (`11.5px`), buttons, sheets, and settings rows (`12px–13.5px`, weights `400` / `500` / `600`).
* **Technical & Eyebrow Monospace (`JetBrains Mono` Variable):** Reserved for uppercase section eyebrows (`8.5px–9.5px`, wide tracking), keyboard shortcut badges (`ESC`, `⌘F`, `⇧⌘P`), character/scene counters, and `LOCAL VAULT · ZERO TELEMETRY` status bars.

## 4. Component Stylings
* **Paper Sheets & Single-Row Concentric Headers:** Opaque `24px` continuous superellipse cards (`PurloryRadius.paper = 24`) with soft ambient lift (`0 4px 14px rgba(0,0,0,0.06)` light / `0.24` dark). Each sheet has a transparent `46px` single-row header (`padding: 12px 16px 6px 16px`) hosting `28px` capsule tabs (`999px`), a `+` button on the primary sheet, `vertical_split` + `close` buttons on secondary split sheets, and a bottom focus-dot footer (`6px` steel active dot vs `5px` muted dot).
* **3-Stage Unified Binder & Mini Rail:**
  1. **Expanded (`#binder-sidebar`):** `254px` fixed width (`10px` right gap), transparent over the desk backdrop, hosting macOS traffic lights (`22px` leading, `30px` top center) + `<` collapse button, 7 mode buttons (`집필 원고`, `검색`, `이야기 지도`, `인물·작품 설정`, `서사 검토`, `마진 노트`, `버전 기록`, `10px` radius), project/folder tree, and 5 footer icons (`환경설정`, `보관함`, `휴지통`, `정렬`, `테마`).
  2. **Collapsed (`#mini-rail`):** Full-height `46px` superellipse (`18px` radius, `10px` trailing margin, `var(--wash)` fill) aligned flush with paper top/bottom while traffic lights slide `-12px` and fade out; hosts expand `>` + divider + 7 mode icons (`34×34px`, `11px` radius) and 2 bottom icons (`환경설정`, `테마`).
  3. **Writing Auto-Hide & Edge Peek:** Typing hides `#mini-rail` (`translateX(-12px)`, `opacity: 0`) and enables a `38px` left-edge cursor-tracking Gaussian curve (`46px` peak amplitude, `σ = 210`).
* **Overlays, Sheets & Onboarding:**
  * **Search & Command Palette (`09`):** Centered up to `880×640` (`26px` continuous outer shell, `24px` inner search/preview wells) over a `12%` black dim layer (`0 8px 24px rgba(0,0,0,0.14)`), segmented scope pills (`현재 문서 ⌘F` / `프로젝트 ⇧⌘F` / `명령 ⇧⌘P`), `52px` result rows, and live `Noto Serif KR` preview.
  * **3-Column Preferences (`19` / `20`):** `920×620` window with `210px` left capsule nav (`글쓰기 · 모양`, `자동완성 · 고급`, `보관함 · 백업`, `사용 방법 · 단축키`), borderless center controls + 2×2 curated theme cards with `3px` vertical steel bar, and `274px` right live opaque paper preview.
  * **Open-Canvas Onboarding (`01` / `01-2` / `01-3`):** Full-window opaque paper surface (zero outer wrapper card), blinking `3×54px` steel caret, `24px` Fiction/General interactive preview cards (with damped harmonic wave illustration), and searchable/filterable Vault list (`전체` / `즐겨찾기` / `소설` / `일반`).

## 5. Layout & Motion Principles
* **Spatial Desk Grid:** Outer fullscreen shell padding `10px 10px 10px 12px` (`22px` horizontal reserve) with `10px` tonal gaps between columns and rows (`10px` split resizer with `3×36px` → `52px` hover pill). Closing or merging split panes restores surviving manuscript columns to flexible full-stage width while keeping `#binder-sidebar` strictly at `254px`. Responsive breakpoints dock inspectors at `≥ 1080px`, overlay from trailing edge at `800–1079px`, and collapse chrome cleanly `< 800px`.
* **120Hz Single-Clock Micro-Motion:** Driven by `cubic-bezier(0.22, 1, 0.36, 1)` — hover `120ms`, tactile press `scale(0.97)` (`80ms` down / `160ms` return), pill tabs `140ms`, surface/palette `180–200ms`, mini-rail `220ms`, sidebar `240ms` (`-12px` slide `260ms`), and 4-layer theme wave (`sheen` + `crest` + `echo` + `tail`, `820ms` clip-path + `680ms` `180°` icon rotation + `520ms` pulse). Line-wrapping is deferred during active pane transitions and committed once on settle; `prefers-reduced-motion` disables transforms and waves immediately.
