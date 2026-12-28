# Stitch migration candidate

Scope is the [decision register](../superpowers/specs/2026-12-27-stitch-migration.md) and [implementation plan](../superpowers/plans/2026-12-27-stitch-migration.md) at 5b9d3f04. The [source revision audit](../superpowers/stitch-audit/README.md) supersedes the historical screen counts. This is a development candidate. Production acceptance remains open.

## Implemented paths and outstanding checks

| Tasks | Native path | Remaining qualification |
|---|---|---|
| T01–02 | Fresh HTML, DOM, CSS, script and screenshot inventory. Resizing a split and reopening the sidebar retains the 254 pt binder. | Match the menu, sidebar contents and glyphs with the same documents and interaction state. The three new onboarding motion studies have no selected variant. |
| T03–06 | Option-Command-O on the active document creates another editable occurrence. Persist layout and reading position by occurrence. Share committed edits and undo. Block stale callbacks and editing through an IME peer. | Exercise composition with the macOS Korean input source and a manual undo sequence crossing a split and close. |
| T07–08 | Replace tools in a single slot. Retain native focus, deferred wrapping, existing edge peek, accessibility settings and the workspace display clock. Use 29 pt manuscript and 25 pt note headings. | Compare interrupted transitions on a physical high refresh display. Verify compact widths and contrast in the app. |
| T09–10 | Command-F starts with the current manuscript, then appends project results. Command-Shift-F remains a project shortcut. Option-Command-arrows move paragraphs. Menu bindings drive shortcut help, category filters and palette scope labels. The focused editor resolves Find through one route and leaves marked text alone. | Check localization and non-US keyboard layouts. Palette-only actions without shortcuts keep their own availability rules. |
| T11–13 | The selection toolbar adds a note. Paragraph and scroll markers belong to each renderer. Hover previews the group. Reconnect detached notes from the margin. Each annotations-UUID.json record in project user data includes a document UUID, UTF-16 location and length, logical line, quote, context, author text and timestamps. | No automatic transmission to a model. A changed or ambiguous selection may need manual reconnection. Test high-density notes with VoiceOver. |
| T14–15 | Captions use a versioned occurrence marker and visible escaped Markdown text. Preserve alt, title, asset, and original math through serialization. Keep per-view reading offsets and existing continuous scene boundaries. | The editor truncates long single-line captions. Check third-party Markdown readers and printed pagination. |
| T16–17 | Recent text requires a verified project and remembered manuscript. The context menu hides it. Explicit mode conversion keeps data. Separate suggestion consent by project. Ghost hints require a valid caret. | Exercise revocation and reauthorization on a removable volume. Confirm real model behavior with an authorized model. |
| T18–20 | Retain outline, map, evidence navigation, lexicon and diagnostics. Navigation remembers the specific open view. Opening a question or draft pairs evidence and coauthoring in one native window. The initial scope is local. A draft reads only up to the caret, rejects changed source or selection and requires explicit insertion. Closing the view dismisses its generators. | The native child window still differs from the reference inspector. Review states and the full scene status workflow remain unverified. |
| T21–22 | Qualify the Swift reader separately. Preview supported UTF-8, project, legacy and Vault sources. Revalidate after composition, reject replaced vaults and ambiguous project IDs, and copy into a verified project before switching. | HWP and HWPX remain outside the application pending fidelity and redistribution review. |
| T23–25 | History-to-history comparison is read-only. Recompare against live source to restore. The external-file and CloudKit flows share a read-only comparison, scroll to the first difference and distinguish missing, empty and binary values. Preserve the separate save, sync, remote backup and resolution controllers. | No external account, remote write, or real cross-device conflict tested. Verify conflict presentation with assistive technology. |
| T26–28 | Ordered manuscript snapshot for Markdown, EPUB and system print. Validate media, destination identity and ordering. Postpone restyling during composition. | Preview is a bounded sample. Physical print and typography parity across every preset are open. |
| T29–30 | Frame captures, deterministic layout tests, input probes, interrupted storage checks, forward-compatible note preservation and artifact identity gate. | No distribution approval. Require actual app, accessibility, recovery, CI, display and input evidence on a single clean candidate. |

## Verification procedure

Run in an isolated checkout with synthetic projects. Do not use production accounts or manuscripts. The normal suite is `swift test`. Capture tests use PURLORY_WRITING_CAPTURE_DIR and PURLORY_WORKSPACE_CAPTURE_DIR. PURLORY_INPUT_BENCHMARK=1 opts into native and workspace input comparisons. Pass a temporary CFFIXED_USER_HOME for each run. The independent Swift reader can be qualified via its own Tools/qualify.sh.

Build with scripts/build-purlory-app.sh after checking source status. The following commands create a new immutable inventory path and verify the same bundle before and after smoke testing. Verification checks the bundle's file set, byte hashes, dependency lockfile, host and Swift version. It cannot authenticate an untrusted record. Keep the original record separate from the tested artifact.

```sh
python3 scripts/test-stitch-candidate.py
python3 scripts/stitch-candidate.py record build/Purlory.app build/candidate.json --require-clean
python3 scripts/stitch-candidate.py verify build/Purlory.app build/candidate.json --require-clean
scripts/smoke-purlory-app.sh
scripts/ui-smoke-purlory-app.sh
python3 scripts/stitch-candidate.py verify build/Purlory.app build/candidate.json --require-clean
```

For rollback, preserve the complete project and previous manifest including media, notes and user data. Verify restoration into a separate location before any activation. The future-annotation regression writes unknown metadata, performs an unrelated save and verifies the bytes after reload. It does not establish that every previously distributed binary preserves unknown records. Do not open the sole copy in an older writer.
