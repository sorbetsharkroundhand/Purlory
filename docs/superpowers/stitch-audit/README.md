# Stitch source audit

The live source for this pass is project `16881355090223901048` at `2026-12-28T19:47:19.759324Z`. The MCP inventory now has 29 screens. Eleven screens changed since 14:51 UTC (01-4, 02, 06, 10, 12, 13, 14, 17, 21, 22, 24). Three additional onboarding motion alternatives (01-A, 01-B, 01-C) have no corresponding decision in the original 40. They are recorded separately from the approved 01 route. The global Pearl & Obsidian DESIGN.md is unchanged. No project-scoped design system was returned.

The refresh used list_projects, get_project, list_screens, get_screen and download_file, and unfiltered list_design_systems for the global design. Each screen screenshot property was empty. The single downloaded project thumbnail depicts screen 24. Browser-rendered reference images are marked by the screen number and mode. Files named *-native.png in the source archive are Chromium at source dimensions. Actual AppKit captures are kept separately.

- [Inventory](inventory.md) identifies the HTML by digest and records the DOM, scripts, ordered CSS rules and browser errors. The 08 script still reports an unexpected closing parenthesis. The 11 script now loads.
- [Local comparison](local-comparison.md) compares each source against the working checkout. Twenty-one files matched, five differed, and three had no local counterpart.
- The local evidence archive Purlory-stitch-reference-20261229-v2.zip contains each HTML, the global design, downloaded thumbnail, stylesheet and script lists, computed DOM and screenshots at source and narrow widths in both themes. Each *-checklist.json maps motion and handlers to native owners and effects with the original indexes. The mappings are audit leads. The per-rule verification flags remain open until native parity is confirmed.

## Native comparison

At 1280 × 1024 the 03 script moves the sheet stage from x=276 to x=68. The 254-point sidebar is at (12,10), translates by −12 and fades out. The 46-point rail starts at x=12. The remaining horizontal margin is 10. The nominal sheet header is 46 points tall, the top of the manuscript heading is y=85 and the first text row starts at y=151. Source reference states include split, rail, single and expanded. The new 03 still contains right-hand marks and additional left-side sample marks. The owner's explicit right-hand marker design and D16 govern annotation placement.

Native checks use the FramedWorkspaceTests fixture with synthetic text. The window-frame screenshots include the traffic lights. The first pass showed a taller heading, different title offsets and different visible menu state. The host must be measured using equivalent viewport sizes. A visual mismatch is not a release pass. Checks of Reduce Motion, the rail, shared focus, selection, and typography deferral remain independent of the pixel review.
