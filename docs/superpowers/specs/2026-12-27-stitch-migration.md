# Purlory workspace migration design record

2026-12-27 · [Implementation plan](../plans/2026-12-27-stitch-migration.md) · source 5b9d3f048265501c04fdbae811859a2aa70cca20 · [Stitch 16881355090223901048](https://stitch.withgoogle.com/projects/16881355090223901048)

## Decision ledger

Owner answers v2, 31 A, 3 B, 6 direct. D numbers identify decisions. S numbers identify screens. T numbers identify work packets. A decision is a product direction, not a completion claim.

| ID | Choice | Contract | Verification owner |
|---|---|---|---|
| D01 | B | Limit the initial migration to supported capabilities plus explicit owner changes. Keep separately gated engine extensions visible. | T01 · T30 |
| D02 | A | Use 03 for shared chrome and the individual screen for its own content and intentional states. | T01 · T08 |
| D03 | A | Render preliminary comparisons from the same HTML revision. Verify official references before implementation and final parity. | T01 · T08 · T29 |
| D04 | A | Keep native menu operations and keyboard access to existing data. | T01 · T09 · T30 |
| D05 | A | Use one decision set, bounded serial reviews and one integrated candidate. | T01 · T29 · T30 |
| D06 | A | Last-scene excerpt only with current access. Persist the hide preference without retaining an unauthorized excerpt. | T16 |
| D07 | A | New projects start with suggestions off. Retain explicit existing choices independently of model installation. | T16 · T17 |
| D08 | A | Switch fiction and general presentation after explaining existing-project impact. Keep all data. | T16 · T18 |
| D09 | Direct | Evaluate the native Swift adapter in the independent private repository. Qualify each format separately. | T21 · T22 |
| D10 | A | Stop on missing text or uncertain order. Ask before accepting minor formatting loss in a copy. | T21 · T22 |
| D11 | B | Offer direct connection or copy only for verified Vault v2. Legacy and individual files are copy-only. | T22 · T24 |
| D12 | Direct | Use multiple editable views of one source, including same-document comparison. Edits propagate immediately upon commit. | T03 · T04 · T05 · T06 · T12 · T29 |
| D13 | A | Give spare width to surviving paper and preserve binder and tool widths. | T02 · T03 · T06 · T08 · T29 |
| D14 | Direct | Use a single replaceable tool host across the workspace. Narrow-window presentation is separate. | T07 · T08 · T13 · T29 |
| D15 | A | Restore the pre-focus workspace. Temporary edge reveal never overwrites it. | T04 · T07 · T08 |
| D16 | Direct | Attach notes from the selection bar. Theme-aware dots, hover cards and scrollbar marks identify their source. | T11 · T12 · T13 · T14 · T29 |
| D17 | A | Preserve independent captions per occurrence in addition to title, alt and original math. | T14 · T26 |
| D18 | A | Keep scene editing and undo boundaries distinct in continuous writing. | T04 · T05 · T15 |
| D19 | A | Show separate key hints only while a valid suggestion is visible. | T04 · T05 · T17 · T29 |
| D20 | Direct | One Command-F entry. Show the active document first and append broader matches progressively. | T09 · T10 · T29 |
| D21 | B | Prefer existing nonconflicting shortcuts and keep help in sync. The newer search direction takes precedence. | T09 · T10 · T14 · T28 |
| D22 | A | Preview evidence on selection. Navigate only on explicit activation. | T06 · T10 · T12 · T18 · T19 |
| D23 | A | Only writer-authored scene status and notes persist. Selection and editing indicators are transient. | T15 · T18 |
| D24 | A | Align the selected review to the source and list other reviews in the single inspector. | T07 · T11 · T13 · T19 |
| D25 | A | Explicitly select project-wide question or review scope. Ghost and drafts remain cursor-bounded. | T20 |
| D26 | A | Separate grounded answers and insertion drafts in one surface. Keep only explicitly saved conversations. | T20 |
| D27 | A | Separate local exceptions, project lexicon, writer style and Canon. | T19 · T28 |
| D28 | Direct | Store annotations separately with durable document, logical position, original selection and metadata for later authorized AI use. | T11 · T12 · T13 · T19 · T20 · T29 |
| D29 | A | Resume the last actual writing position. End-of-document jump is separate. | T15 · T16 · T18 |
| D30 | A | Allow two historical snapshots to be compared. Recompare with current source immediately before applying. | T23 · T25 |
| D31 | A | Preserve existing intervals and start new remote connections manually. | T24 |
| D32 | A | Share comparison presentation while separating provider actions. Default to preserving both. | T24 · T25 |
| D33 | A | Verify recovery metadata and open a new project copy. | T23 · T25 |
| D34 | A | Export the active flow in navigator order. Exclude other flows, trash, notes and reference material. | T26 · T27 |
| D35 | A | One Markdown file and adjacent media folder for whole-manuscript export. | T26 · T27 |
| D36 | A | Use one frozen input for preview and publication. Preserve system printing. | T14 · T26 · T27 |
| D37 | A | Update settings sample immediately. Commit actual reflow once when safe. | T08 · T28 |
| D38 | A | Use verified local catalog capabilities. Do not advertise unsupported pause or resume. | T17 · T20 · T28 |
| D39 | A | Provide category filters from real command definitions. | T09 · T28 |
| D40 | A | Compare references, functional results, recovery and long-document performance on the same candidate. | T29 · T30 |

## Live reference inventory

MCP planning snapshot updated 2026-12-27T14:36:13.629815Z. HTML fetched from all 26 nodes. Counts of style and script blocks are an inventory, not a computed style audit. No screen 23 was returned. Per-screen screenshot resources and the global design system were unavailable. T01, T29 and T30 cover every row. Re-fetch before UI changes.

| Screen | Surface | Decision | Direct work | Styles / scripts | Live node |
|---|---|---|---|---|---|
| 01 | Home and resume | D06 D29 | T15 · T16 · T22 | 1 / 0 | `node_95980a4f1f2e4710be4c14a1119ce4ed` |
| 01-2 | New manuscript | D07 D08 | T16 | 7 / 4 | `node_2626803551397354873` |
| 01-3 | Library selection | D06 D11 | T16 · T22 | 7 / 4 | `node_8343000944412550022` |
| 01-4 | Empty AI-off paper | D07 D08 | T16 · T17 | 9 / 5 | `node_8dc1ac112847439f93e9d1dcf52fc8d8` |
| 02 | Import and migration | D09 D10 D11 | T21 · T22 | 7 / 4 | `node_dc054ac897054d17a2b7e5304a4c3f4b` |
| 03 | Writing and document actions | D02 D12 D13 D14 D15 | T02 · T03 · T04 · T05 · T06 · T07 · T08 · T13 · T28 | 8 / 6 | `node_11148267992844267516` |
| 04 | Editable comparison | D12 D13 D22 | T02 · T03 · T04 · T05 · T06 · T08 · T10 | 9 / 4 | `node_6c9ea24b7bf64492b6079e04bce1d57e` |
| 05 | Selection and paragraph commands | D16 D21 D28 | T09 · T11 · T12 · T13 · T14 | 8 / 4 | `node_f79abf12f675414b8da85adf9562e657` |
| 06 | Images and math | D17 D36 | T12 · T14 · T26 · T27 | 9 / 4 | `node_f4961bdef31c45efa722fbc7e4642535` |
| 07 | Continuous scenes | D18 D29 | T03 · T04 · T05 · T09 · T12 · T15 | 8 / 4 | `node_03a3dd7c7fba4353b463fb2a360d826d` |
| 08 | Focus and Ghost | D15 D19 D25 | T04 · T05 · T08 · T17 · T20 | 9 / 4 | `node_c6b12b7c96f24ab1be7e75fff67530ff` |
| 09 | Progressive search and commands | D20 D21 D22 | T09 · T10 | 9 / 5 | `node_0cc7858e8d4b40ac956e74241257ed5c` |
| 10 | Characters and evidence | D22 D25 | T07 · T18 · T19 | 8 / 4 | `node_436219cf6f66447bba75d252d230f889` |
| 11 | Outline and story map | D22 D23 | T07 · T18 | 9 / 4 | `node_67ad053805d14cc399109ac89f6b5a71` |
| 12 | Review and margin notes | D16 D24 D25 D28 | T07 · T11 · T12 · T13 · T19 · T20 | 8 / 4 | `node_2c8137929c574893a9fc09a8cd2cfaeb` |
| 13 | Questions and drafts | D25 D26 | T07 · T20 | 8 / 4 | `node_6426dae3e82c4d9bbe21e30a3a424068` |
| 14 | Proofreading and dictionary | D27 | T07 · T19 · T28 | 8 / 4 | `node_7b787dbccdbc41cd99155a0866b31464` |
| 15 | Versions and alternate drafts | D30 | T07 · T12 · T23 · T25 · T26 | 8 / 4 | `node_3c5f0e32be7d44b3b7a4ad4936043b55` |
| 16 | Vault and backup | D11 D31 D32 | T22 · T24 · T25 · T28 | 8 / 4 | `node_3a8e6e32d3ea48109a45d31f86fb6d11` |
| 17 | External conflicts and recovery | D32 D33 | T23 · T24 · T25 | 8 / 5 | `node_10d80fe0c71942aa88026f305bf2e2d1` |
| 18 | Export and print | D34 D35 D36 | T14 · T26 · T27 | 8 / 4 | `node_b06883f29e224304800f5d78582ffb6b` |
| 19 | Writing preferences | D37 | T08 · T09 · T17 · T27 · T28 | 8 / 4 | `node_cbc70cdcbfd44bbe9c6891eaccec8b73` |
| 20 | Local completion and models | D07 D38 | T17 · T20 · T28 | 8 / 4 | `node_31cbcf87698b4b45b8e2a4f8e3c93166` |
| 21 | Author records and context | D25 D26 D27 | T07 · T18 · T19 · T20 | 8 / 4 | `node_528d68accd814707a3a78fb49efd4b3d` |
| 22 | Notes and resume | D16 D28 D29 | T07 · T11 · T12 · T13 · T15 · T16 · T20 · T23 | 8 / 4 | `node_46167d4bf4dd45da90bbc9677e1b940d` |
| 24 | Keyboard and Markdown reference | D21 D39 | T09 · T10 · T28 | 9 / 5 | `node_92fddf351b8042f28625f9708cbd9943` |

## Boundary register

The decision set is a product target. D01 B limits the first cut to working capabilities. User-specific D09, D12, D14, D16, D20 and D28 refine that boundary. If an approved outcome requires a new engine rather than presentation, implement and verify it as its own capability before enabling its entry. Do not count a disabled example control as delivered. Read the latest owner overrides before consulting the older screen labels.

| Area | Working interpretation | Reopen only when |
|---|---|---|
| Layout | A view means a paper pane or tab in the shared desk. D12 overrides screen 04's forced read-only comparison for live manuscripts. Historical records remain immutable. | Separate macOS top-level windows would require window restoration, termination and command ownership tests. Keep the registry window-agnostic. |
| Width | Trial thresholds from the local design note are 1080 and 800 available points. Allow one temporary inspector at medium widths. Below 800 prioritize one visible paper and an accessible tool menu. | Verify with global design source and owner before visual implementation. A narrow projection must never delete hidden tabs. |
| Search | Global means the active project. D20 overrides any split between document and project search. Prefer one result stream. | Wider cross-library scope, removal of legacy shortcuts or adding fields outside approved references needs an explicit decision. |
| Notes | D16 and D28 override the extract-to-first-note action for selected text. Keep existing standalone notes reachable. D24 concerns review placement. | Confirm toolbar placement, coalescing, overlap, keyboard and missing-state visuals. AI access remains off until separately authorized. |
| Engines | Spike and verify project consent, captions, scene metadata, historical comparison and whole-project output independently. No silent storage upgrade or invented controls. | When evidence requires a scope change, mark the slice excluded with owner approval or keep it open. |
| Conversion | Native file inspection is an independent qualification track. | Unsupported formats remain gaps. An unqualified dependency must not prevent an offline app build. |

## State ownership and handoffs

1. **Source.** Keep `ProjectDocumentKey(projectID:documentID:)` as the stable manuscript identity. `ProjectSession.updateDocumentSource(_:for:activationEpoch:)` already accepts an immutable `DocumentSource`. Use its version checks and range edits for normal typing. Keep the existing expected-body transaction path for explicit bulk operations. Never compute a whole-body digest in each keystroke.
2. **Presentation.** A v2 layout stores occurrence UUIDs with document IDs, an ordered tab list per slot and an active occurrence. Session-level undo and data are keyed by document. Host frames, drag and insertion targets, selection, top-visible source, search return and transient panel identity are keyed by occurrence. Preserve v1 defaults until a verified v2 decode succeeds. Discard stale handles on close, keep surviving tabs and preserve original preference bytes on decode errors.
3. **Binding.** Replace the single editor dictionary in `Workspace/ProjectNavigatorView.swift` and position dictionaries in `WorkspaceDocumentTransaction.swift` and `ManuscriptVersionActions.swift`. The same document in a continuous stream is another client of the same commit boundary. If a source transaction affects several documents, preflight all of them before the first write. Keep layout undo separate from text undo.
4. **Propagation.** A committed edit carries activation epoch, persistent key, originating occurrence, base revision, canonical source range and replacement. Preserve native typing coalescing. Never broadcast marked text. If any peer is composing, retain its composition and defer conflicting source replacement until revalidation. Reject mismatched base revisions. Update a passive peer with an incremental patch and no synthetic typing, duplicate save, extra Ghost generation or undo. Reconcile a missed revision from a safe snapshot only at recovery.
5. **Navigation.** A return point captures project, occurrence, document, revision, selection and first visible source with local offset. Opening a result is explicit. Closing a passive preview must not steal focus. If a view no longer exists resolve a confirmed matching source in another valid view or report the stale target. Never select a different project implicitly.
6. **Search.** Treat the user's committed input as one query generation. Invalidate immediately on query, project, scope, document revision or origin change. Render local hits first, even if project preparation is faster. Release the second batch after local completion including zero hits. Page unknown totals. Use a stable hit key of document, revision, range and hit kind. Never sort previously published rows underneath the cursor. Reject Return during marked input. Bind the direct search command and native Find selector to this same route.
7. **Tools.** Shared host routing owns one destination. Keep project-specific drafts outside disposable views. Replacing a tool cancels its computation and prevents stale publication. A transient picker, passive note and the document navigator do not consume another inspector. If a write is pending, preserve the draft and settle or cancel the operation before changing context.

### Small interfaces to establish in order

These are proposed internal shapes, not existing exports. Keep the first three types in the workspace module and the generic annotation value in Foundation. Add each interface in the task that uses it. Use the repository's current access levels and initializer conventions.

```swift
struct SurfaceAddress: Hashable {
    let key: ProjectDocumentKey
    let occurrence: ManuscriptViewID
}
struct CommittedReplacement {
    let origin: SurfaceAddress
    let epoch: UInt64
    let baseRevision: UInt64
    let sourceRange: NSRange
    let replacement: String
}
struct SearchOccurrence: Hashable {
    let key: ProjectDocumentKey
    let revision: UInt64
    let sourceRange: NSRange
    let kind: String
}
struct WriterAnnotation: Codable, Equatable, Sendable {
    enum Binding: String, Codable, Sendable { case attached, ambiguous, orphaned }
    let id: UUID
    let original: EvidenceAnchor
    let creationRevision: String
    var current: EvidenceAnchor?
    var revision: String
    var lengthUTF16: Int
    var paragraphHint: Int
    var columnUTF16: Int
    var prefix: String
    var suffix: String
    var binding: Binding
    var text: String
    var reviewOptIn: Bool
    let createdAt: Date
    var modifiedAt: Date
}
```

| Step | Proposed call | Invariant |
|---|---|---|
| T04 | `register(_ editor: BlockTextView, at address: SurfaceAddress) -> UUID` | Detach using the returned registration token. Keep references weak. |
| T05 | `commit(_ edit: CommittedReplacement, in session: ProjectSession) throws -> UInt64` | Validate source and epoch before commit. Return the new revision only after publication. |
| T10 | `append(_ hits: [SearchOccurrence])` on the current result batch | Caller matches generation and phase before this call. |
| T11 | `load(for key: ProjectDocumentKey, in session: ProjectSession) throws -> [WriterAnnotation]` | Missing key means empty. Unknown schema or malformed data is a recoverable error. |
| T12 | `rebind(_ note: WriterAnnotation, in source: DocumentSource, revision: String) -> WriterAnnotation` | A confirmed deletion cannot fall back to the remaining duplicate. |
| T21 | Existing `try HangulPreview(data: data)` | Top-level text preview and warnings only. Never a write authorization. |
| T26 | `capture(in session: ProjectSession, wholeManuscript: Bool) throws -> ManuscriptExportSnapshot` | Immutable source and asset identities, navigator order and active flow; no UI object on a worker. |

## Annotation storage and failure policy

Use logical key `annotations-<lowercase-document-uuid>.json` within the project user data envelope. Actual Vault v2 paths are controlled by `VaultV2Layout.userDataRelativePath(key:contentHash:)` under `.purlory/user-data`. Do not invent a second on-disk writer. Keep this data separate from `WriterDocumentData`, author prose, derived cache and remote credentials. Encode envelope fields schemaVersion, documentID, bodyRevision and annotations. Only explicitly selected notes become possible future review evidence. Do not copy manuscript contents into diagnostics, snapshots of test output or preferences.

| Event | Required transition |
|---|---|
| Save a note | Capture the validated editor-to-source projection before taking explicit note focus. Freeze creation quote and context. Keep an editable draft on failure. No manuscript mutation for a note-only event. |
| Insert at either edge | Proposed affinity excludes boundary insertion. Shift on insertion at the start. Leave unchanged at the end. Test grapheme boundaries before arithmetic. |
| Move or partial edit | Follow an explicit move token. For overlap, revalidate surviving context and current quote while preserving original evidence. Copy does not clone a note by default. |
| Delete or replace all | Preserve the author record and original quote. Mark orphaned. Undo restores the prior binding and command group. |
| External revision or historical restore | Use `SourceAnchor.uniqueOriginalRange` and surrounding context. Hint offsets are authoritative only on a verified revision. Never use a fuzzy hit alone. Ambiguity requires writer relinking. |
| Render many notes | Index by source interval. Calculate precise line fragments only for visible spans. Group collisions and map overview marks by source fraction without measuring the full document. No saved visual line number is authoritative. |
| Simultaneous writes | Encode from a frozen generation off the hot path. Check the generation before committing source and records as a single save unit. On a partial external conflict withhold dependent records or journal them for recovery. Never overwrite a newer note with rollback. |
| Backup, branch and deletion | Preserve annotations in verified project copies. Resolve cross-branch context explicitly, exclude mismatches from AI. Keep records through trash and undo. Purge only under the document deletion policy. Exclude author notes from publication. |

## Import qualification and publication

| Input | Activation rule |
|---|---|
| Existing project and legacy folder | Inspect manifest, referenced media and identity. Reopen verified copies. No in-place migration of entries.json. |
| Vault v2 | Verify layout and consent for explicit direct linking. Otherwise produce a copy. Preserve direct-open watchers only for the chosen source. |
| HWP and HWPX | Test separately using the private Swift prototype. Include paragraphs, tables, equations, images, notes, empty runs, headers, malformed and cancelled input. CoreHwp 0.19.0 plus OLEKit 0.3.1 are prototype dependencies only. Review licensing and reproducibility before app inclusion. |
| Markdown and TXT | Qualify encoding, line endings, headings, relative media and unsupported markup separately from the existing legacy journal route. |
| EPUB, DOCX, PDF, .purlory | Require a verified reader and representative samples for each. EPUB reading order, DOCX notes and PDF ordering need independent evidence. Unknown .purlory packaging requires a real format contract. No assumed OCR or protected-file bypass. |

Use local-only readers. Validate actual content and path confinement, cap uncompressed sizes, entry count and nesting before expansion, and stop on uncertain body loss. Do not fetch embedded remote resources. For unsupported features keep a documented gap and a usable existing path. Pair capture and activation with an explicit cancellation and cleanup owner. Archive cancellation must never remove a user-selected destination.

## Evidence and rollback protocol

- The [scope issue](https://github.com/sorbetsharkroundhand/Purlory/issues/99) and [release issue](https://github.com/sorbetsharkroundhand/Purlory/issues/119) are closed as superseded. Read current active contracts when starting a concrete issue. Retain the engineering checks in [verification and support](../../release/verification-and-support.md). This plan grants no release or merge permission.
- Record every candidate by clean SHA, executable hash, inventory, device, OS, display, settings, reference version and test result. Compare screenshots only at equal scale, viewport, fonts and color space. Keep original and difference images. A semantic mismatch is a failure even if pixels look close.
- Preserve v1 preferences, read old records before writing new ones, and rehearse downgrade with a verified copy. If an earlier writer drops unknown records, block its write access and use recovery. Never rewrite real manuscripts or discard unsaved work to roll back.
- Do not remove old entry points until the replacement passes functional and data access checks. Freeze failing slices, preserve artifacts, revert only reviewed isolated changes and retest dependencies against the new build.
