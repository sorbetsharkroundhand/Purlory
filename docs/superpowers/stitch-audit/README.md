# Stitch source audit

The source for this pass is Stitch project `16881355090223901048`, refreshed through `2026-12-29T03:20:50.986615Z`. MCP returned 28 screens. The second refresh superseded 05, 08, 09 and 18. The three 01-A/B/C motion studies are alternatives. The live set no longer includes 01-4, although navigation references remain. The direct General route remains available. The global Pearl & Obsidian DESIGN.md was unchanged.

Both refreshes used list_projects, get_project, list_screens, get_screen and download_file. The global design was checked using list_design_systems. Individual screenshot fields were empty. The archive contains the downloaded project thumbnail and rendered Chromium reference frames. The *-native.png files in that archive denote browser renders at source dimensions. AppKit captures are separate.

- [Inventory](inventory.md) records raw HTML digests, ordered stylesheet and script counts, DOM size, motion rules, state handlers and browser errors. The refreshed 08 script parses successfully.
- [Local comparison](local-comparison.md) compares raw bytes against the parent checkout's design cache. Live resources take precedence.
- Purlory-stitch-reference-20261229-v3.zip includes raw HTML, computed DOM, ordered rules, scripts, state captures, motion samples, and *-checklist.json files. Checklist entries point to the source sheet or script index, exact rule, intended native owner and effects. Their verification flags remain open pending an equivalent native visual and motion comparison.

## Native mapping for this revision

| Source | Native implementation and checks |
|---|---|
| 21 organic sweep scripts | WorkspaceThemeTransition retains one input-transparent snapshot. The inverse 720 × 256 Bayer mask moves from 0 to −2.6 viewport widths over 1500 ms with control points (.36,.66,.38,1). Check cell counts, replacement, hit testing, and reduced motion in StitchOrganicMotionTests. |
| 01, 01-2, 01-3, 02 | InkRibbon samples the shader at 4.5 pt with two five-color ramps. Reduced motion freezes time at 3.4 seconds. InkMotion handles entry staggering, hover arrows, theme and action controls. FirstRunView handles choice accents, manuscript marks, waveform and graph strokes, Vault filtering and keyboard navigation. |
| 02 | ImportPreviewSheet keeps verification, destination checks and cancellation in ImportProjectCoordinator. EPUB input remains unavailable. |
| 05 | SelectionToolbar presents B, I, strike, code, H2, quote, link, annotation and polish in one 36 pt row. The menu retains highlight. Quote and H2 work without the polish callback. |
| 08 | SpatialDocumentTile owns the focus badge and a 680 ms circular reveal centered on the local button. WorkspaceEditorInteraction uses .34 before and .28 after the active paragraph. BlockTextView delegates the leading Ghost chip to the same command as Tab. |
| 09 | WorkspaceQuickCommandPanel uses a centered 880 × 580 frame when space permits. The current document sorts first during search. Each passage preview uses its own evidence quote. |
| 18 | ExportPreview presents a two-column 800 × 520 sheet. It keeps explicit range selection, validation and destination approval. Counts come from the rendered snapshot. System printing supplies PDF output. |

The shared desktop follows 03 per the common-shell decision. The compact sidebar scripts embedded in 05, 08, 09 and 18 describe a different transition for the same shell. Only the dedicated focus control uses their circular animation. Native font metrics, card materials, system window controls and fixture text need separate comparison. No pixel-perfect equivalence is asserted.

## Native comparison

At 1280 × 1024 the 03 script moves the sheet stage from x=276 to x=68. The 254-point sidebar is at (12,10), translates by −12 and fades out. The 46-point rail starts at x=12. The remaining horizontal margin is 10. The nominal sheet header is 46 points tall, the top of the manuscript heading is y=85 and the first text row starts at y=151. Source reference states include split, rail, single and expanded. The new 03 still contains right-hand marks and additional left-side sample marks. The owner's explicit right-hand marker design and D16 govern annotation placement.

Native checks use the FramedWorkspaceTests fixture with synthetic text. The window-frame screenshots include the traffic lights. The first pass showed a taller heading, different title offsets and different visible menu state. The host must be measured using equivalent viewport sizes. A visual mismatch is not a release pass. Checks of Reduce Motion, the rail, shared focus, selection, and typography deferral remain independent of the pixel review.
