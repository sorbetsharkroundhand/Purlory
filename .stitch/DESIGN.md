---
name: "Purlory — Pearl & Obsidian for macOS"
description: "A Korean writing studio with opaque paper, precision aluminum edges and interruptible native controls."
colors:
  background: "#C6C6CB"
  surface: "#F8F9FC"
  surface-dim: "#D8DADD"
  surface-container: "#ECEEF1"
  surface-container-high: "#E7E8EB"
  on-surface: "#191C1E"
  on-surface-variant: "#45474B"
  primary: "#12151B"
  on-primary: "#FFFFFF"
  outline: "#76777C"
  outline-variant: "#C6C6CB"
  error: "#BA1A1A"
  secondary: "#305C84"
  on-secondary: "#FFFFFF"
  secondary-container: "#DFEAF5"
  on-secondary-container: "#193D5D"
typography:
  manuscript-title:
    fontFamily: Noto Serif KR
    fontSize: 32px
    fontWeight: 700
    lineHeight: 44px
  manuscript-body:
    fontFamily: Noto Serif KR
    fontSize: 17px
    fontWeight: 400
    lineHeight: 30px
  headline-md:
    fontFamily: Inter
    fontSize: 20px
    fontWeight: 600
    lineHeight: 28px
  ui-body:
    fontFamily: Inter
    fontSize: 13px
    fontWeight: 400
    lineHeight: 20px
  metadata:
    fontFamily: JetBrains Mono
    fontSize: 11px
    fontWeight: 500
    lineHeight: 16px
rounded:
  sm: 6px
  DEFAULT: 8px
  md: 10px
  lg: 14px
  xl: 16px
  2xl: 24px
  full: 999px
spacing:
  xs: 4px
  sm: 8px
  md: 16px
  lg: 24px
  xl: 32px
---

# Purlory — Pearl & Obsidian for macOS

## 1. Visual theme

A dark tool strip sits to the left of a single pale sheet. The narrow silver edge catches the light. Within it, generous leading gives Korean sentences a quiet rhythm. When the tools recede, the line under the writer’s eye stays still.

**Reference.** Stitch project 16881355090223901048, December 19, 2026. Reviewed all 26 desktop designs. The existing system supplies the Pearl aluminum and Obsidian palettes and the serif, sans and mono hierarchy. Screen 03 uses a 20 px frame, 10 px inset and 14 px paper corner. Screen 09 uses an 18 px palette. Screen 01-2 includes a 650 ms scene slide and an 1100 ms line drawing.

**Direction.** Preserve the page, the black tool strip and the editorial rhythm. Align nested corners, reserve one cool accent for interaction, and shorten repeated travel. The following dimensions and timings are Purlory targets. Use points on Mac and the same numeric CSS pixels in a 1280 × 1024 Stitch reference. Let the system draw window corners, standard controls and focus rings.

## 2. Color and material

| Role | Pearl | Obsidian | Use |
|---|---|---|---|
| Desk | #C6C6CB | #0C0F11 | Exposed outer margin |
| Aluminum | #D8DADD | #191C1E | Frame and rail housing |
| Paper | #F8F9FC | #111416 | Fully opaque at every scroll position |
| Tool well | #ECEEF1 | #1D2022 | Inspector, solid popover fallback |
| Hover | #E7E8EB | #282A2D | A single row or button |
| Ink | #191C1E | #E1E2E5 | Manuscript and labels |
| Graphite | #45474B | #C6C6CB | Secondary copy |
| Ghost | #686D75 | #969DA6 | Proposed text on paper only, paired with a hint |
| Primary fill / label | #12151B / #FFFFFF | #C4C6CF / #2D3037 | One default action per surface |
| Rail well | #12151B | #0C0F11 | Resting glyphs use #E1E2E5 |
| Hairline | #C6C6CB | #45474B | Decorative separators only |
| Control edge | #76777C | #909095 | Essential outline on paper |
| Steel blue | #305C84 | #A6CFFF | Custom links and active marks |
| Selection fill / ink | #DFEAF5 / #193D5D | #223B50 / #D5EAFF | Custom selected row with checkmark |
| Error | #BA1A1A | #FFB4AB | Icon and explanation on paper |

Resolve native selection, accent and keyboard focus from macOS preferences. Steel blue and the selection pair are preview defaults. Keep manuscript text selection native. Retain the writer’s chosen theme. Avoid recoloring the page when a tool gains focus.

Use one physical pixel for a seam. Separate paper from aluminum with a seam and a single soft contact shadow (y 1, blur 3, black 8% in Pearl). In Obsidian use a 6% white top edge instead. Remove inset bevels from individual rows. Use native material on one transient surface or toolbar at a time. When the palette opens above a material toolbar, give the palette a solid tool well. Never blur the page itself. Reduce Transparency replaces material with opaque tool wells. Increase Contrast uses a solid control edge and ink checkmarks.

## 3. Typography

| Role | Stitch face | Size / line | Weight | Mac equivalent |
|---|---|---|---|---|
| Manuscript title | Noto Serif KR | 32 / 44 | 700 | User serif or AppleMyungjo with available weight |
| Manuscript body | Noto Serif KR | 17 / 30 | 400 | User serif or AppleMyungjo |
| Window heading | Inter | 20 / 28 | 600 | System semibold |
| Tool section | Inter | 15 / 22 | 600 | System semibold |
| Control and row | Inter | 13 / 20 | 400, selected 500 | System with Korean fallback |
| Count and shortcut | JetBrains Mono | 11 / 16 | 500 | System monospaced digits |

Use local fonts. Preserve the user’s manuscript face, size and line spacing. Keep Hangul tracking natural, align Latin and Hangul baselines, and allow taller lines for fallback glyphs. Use mono only for digits and key hints. Never truncate a manuscript sentence. Let long Korean labels wrap before compressing the type.

## 4. Continuous corners and components

For custom shapes use SwiftUI RoundedRectangle with continuous style or AppKit layers with continuous cornerCurve. For concentric edges subtract the inset from the outer radius, clamped at zero and half the shorter side. Apply the same contour to clipping, fill and stroke. Keep shadows outside the clip.

| Assembly | Outer radius | Inset | Inner radius | Detail |
|---|---:|---:|---:|---|
| Frame → paper | 24 | 10 | 14 | Retains the current paper contour |
| Rail housing → well | 26 | 6 | 20 | 52 wide with a 40 wide well |
| Well → selected key | 20 | 4 | 16 | 32 square, 16 symbol |
| Command palette → field | 26 | 12 | 14 | Search field 36 high |
| Settings group → row | 16 | 8 | 8 | 32 minimum row height |

- **Buttons.** Use a capsule for short actions. Radius = min(height, width) / 2. A 32 pt button uses 16 pt corners and 12 pt horizontal padding. A 44 pt action uses 22 pt corners. Keep cards and inset panels concentric. Use a 16 pt SF Symbol with a localized accessible name. A hovered key gains a fill. Press darkens the fill immediately. A selected rail key inverts to light paper with dark ink and a persistent side mark. Show keyboard focus independently. Disabled controls use native disabled styling and suppress hover and press.
- **Fields.** Keep a persistent label. The focused field receives the system ring outside its clip. In Stitch preview use a 2 pt steel ring with 2 pt clearance. Place errors beside the field with an icon and correction. Use the same capsule silhouette for brief status hints.
- **01 series.** Keep the open canvas and serif heading. One primary action advances the step. Keep back and forward controls in stable positions. A static illustration is sufficient after the first visit.
- **03 and 08.** Keep the active line visible. Ghost shares the exact manuscript font and baseline. Display a separate key hint. Tab accepts, Right Arrow accepts partially, Esc rejects. Suppress generation and display during marked text. Hide suggestion tools when AI is off.
- **09.** Center the palette over the workspace at up to 880 × 640 with at least 24 clearance. Use one dim layer at 12% black and one shadow (y 8, blur 24, black 14%). Focus search on explicit invocation. Arrow keys move the highlighted result. Esc restores the prior editor selection.
- **12 and 24.** Align each margin note to its source line with a thin rule. Open the source on explicit activation. Settings use labeled rows and native switches. Retain the same geometry when labels wrap by growing the row vertically.

### Screen relationships

- Start with the last scene and its excerpt. Resume opens 03. A new fiction or general document opens 01-4 with suggestions off. The library and import retain separate selection and preview states.
- Keep document actions behind the menu on 03. Focus mode hides the rail. Its View button exposes the options.
- Use one preferences sidebar. Combine writing with appearance and local completion with advanced options. Keep the keyboard reference searchable or filterable.
- Expand repository controls inside 16. Compare changes from an external folder or remote backup in 17. Preserve both copies by default. Version browsing in 15 remains separate.

## 5. Space and resizing

Use 4, 8, 16, 24 and 32 for spacing. Reserve 6, 10 and 12 for fitted insets. At reference size leave 24 outside, 16 between rail and frame, and 32 minimum inside the page. Center a 620 wide text column in the available paper. Allow up to 660 in focus mode. Keep a 280 wide inspector when space permits.

| Window width | Behavior |
|---|---|
| 1080 and wider | Dock the inspector on request. Keep the column centered in remaining paper. |
| 800–1079 | Present the inspector temporarily from the trailing edge. Keep the same text measure during preview. |
| Below 800 | Use 12 outer margin and 20 paper padding. Move rail actions into an accessible toolbar menu. Let text wrap to available width. |

Use available content width after system chrome. When a larger font requires more room, collapse the inspector first. Preserve the top visible text anchor through resize. Keep one page even in narrow windows.

## 6. Motion and interruption

| Trigger | Start → end | Timing | Reduce Motion |
|---|---|---|---|
| Hover / leave | Rest ↔ hover fill | 120 ms ease out | Immediate |
| Custom icon down / up | 1 → 0.97 → 1, fixed hit area | Immediate tint, 120 ms down, 120 ms return | Tint only |
| Change rail tool | Move selection mark between keys | 160 ms spring, zero bounce | Swap mark |
| Inspector or focus mode | Tools travel 4 from their edge and fade in, reverse to close | 180 ms spring, zero bounce | Immediate |
| Command palette | Vertical offset 4 → 0, opacity 0 → 1 | 180 ms ease out, 140 ms exit | Immediate |
| New manuscript step | Reveal controls over 4 pt, keep paper still | 180 ms ease out, reverse on Back | Immediate, static drawing |
| Ghost ready | Opacity 0 → 1 at insertion point | 120 ms linear, immediate removal | Immediate |

Use SwiftUI smooth springs with the indicated duration in seconds and zero extra bounce. For Stitch previews use cubic-bezier(0.22, 1, 0.36, 1) for ease out. Reversals start from the displayed position and inherit velocity. Cancel pending completions. Direct drags follow the pointer one to one. Commit layout once and animate only the tool layer. Never interpolate line width, caret position, selection, text size or scroll offset. Typing always wins. Keep focus and selection through passive transitions.

## 7. Stitch generation and acceptance

Generate a single Korean macOS desktop state. Start from screen 03. Keep the dark 52 px rail and silver rim around a still sheet of Pearl paper. Use the 24 / 10 / 14 frame assembly. Place a single 620 px serif column at its center. Show one selected tool, one focus target and no decorative gradients. For 08, remove secondary tools and show the inline hint. For 09, retain the same manuscript behind the search surface. Change one state per iteration.

Check both palettes at 1280 × 1024 and at 760 wide. Verify normal text at 4.5:1 and essential control boundaries at 3:1 against actual adjacent fills. Toggle Reduce Motion, Reduce Transparency and Increase Contrast independently. Reverse an inspector transition halfway, type Korean during the reversal, then dismiss search. Confirm no caret jump, lost composition, stale suggestion or hidden keyboard focus. Repeat with AI disabled.
