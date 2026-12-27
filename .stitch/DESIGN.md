# Purlory for macOS

The visual reference for the writing workspace is the rendered [Stitch project](https://stitch.withgoogle.com/projects/16881355090223901048), screen 03. Compare the final computed styles at the same viewport and appearance. Preserve the writer’s selected theme, font, size and line spacing.

## Interaction and accessibility

Keep native focus rings and accessible names. Keep Hangul tracking natural and allow taller lines for fallback glyphs. Never truncate manuscript sentences. Keep errors next to the field and explain how to correct them.

## Other components

| Assembly | Outer radius | Inset | Inner radius | Detail |
|---|---:|---:|---:|---|
| Command palette → field | 26 | 12 | 14 | Search field 36 high |
| Settings group → row | 16 | 8 | 8 | 32 minimum row height |

- **01 series.** Keep the open canvas and serif heading. One primary action advances the step. Keep back and forward controls in stable positions. A static illustration is sufficient after the first visit.
- **03 and 08.** Keep the active line visible. Ghost shares the exact manuscript font and baseline. Display a separate key hint. Tab accepts, Right Arrow accepts partially, Esc rejects. Suppress generation and display during marked text. Hide suggestion tools when AI is off.
- **09.** Center the palette over the workspace at up to 880 × 640 with at least 24 clearance. Use one dim layer at 12% black and one shadow (y 8, blur 24, black 14%). Focus search on explicit invocation. Arrow keys move the highlighted result. Esc restores the prior editor selection.
- **12 and 24.** Align each margin note to its source line with a thin rule. Open the source on explicit activation. Settings use labeled rows and native switches. Retain the same geometry when labels wrap by growing the row vertically.

### Screen relationships

- Start with the last scene and its excerpt. Resume opens 03. A new fiction or general document opens 01-4 with suggestions off. The library and import retain separate selection and preview states.
- Keep document actions behind the menu on 03. Focus mode hides the rail. Its View button exposes the options.
- Use one preferences sidebar. Combine writing with appearance and local completion with advanced options. Keep the keyboard reference searchable or filterable.
- Expand repository controls inside 16. Compare changes from an external folder or remote backup in 17. Preserve both copies by default. Version browsing in 15 remains separate.

## Resizing

| Window width | Behavior |
|---|---|
| 1080 and wider | Dock the inspector on request. Keep the column centered in remaining paper. |
| 800–1079 | Present the inspector temporarily from the trailing edge. Keep the same text measure during preview. |
| Below 800 | Use 12 outer margin and 20 paper padding. Move rail actions into an accessible toolbar menu. Let text wrap to available width. |

Use available content width after system chrome. When a larger font requires more room, collapse the inspector first. Preserve the top visible text anchor through resize. Keep one page even in narrow windows.

## Motion and interruption

| Trigger | Start → end | Timing | Reduce Motion |
|---|---|---|---|
| Hover / leave | Rest ↔ hover fill | 120 ms ease out | Immediate |
| Custom icon down / up | 1 → 0.97 → 1, fixed hit area | Immediate tint, 120 ms down, 120 ms return | Tint only |
| Inspector or focus mode | Tools travel 4 from their edge and fade in, reverse to close | 180 ms spring, zero bounce | Immediate |
| Command palette | Vertical offset 4 → 0, opacity 0 → 1 | 180 ms ease out, 140 ms exit | Immediate |
| New manuscript step | Reveal controls over 4 pt, keep paper still | 180 ms ease out, reverse on Back | Immediate, static drawing |
| Ghost ready | Opacity 0 → 1 at insertion point | 120 ms linear, immediate removal | Immediate |

Use SwiftUI smooth springs with the indicated duration in seconds and zero extra bounce. For Stitch previews use cubic-bezier(0.22, 1, 0.36, 1) for ease out. Reversals start from the displayed position and inherit velocity. Cancel pending completions. Direct drags follow the pointer one to one. Commit layout once and animate only the tool layer. Never interpolate line width, caret position, selection, text size or scroll offset. Typing always wins. Keep focus and selection through passive transitions.

## Verification

Check both palettes at 1280 × 1024 and at 760 wide. Verify normal text at 4.5:1 and essential control boundaries at 3:1 against actual adjacent fills. Toggle Reduce Motion, Reduce Transparency and Increase Contrast independently. Reverse an inspector transition halfway, type Korean during the reversal, then dismiss search. Confirm no caret jump, lost composition, stale suggestion or hidden keyboard focus. Repeat with AI disabled.
