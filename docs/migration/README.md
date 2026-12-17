# Odin delivery plan by user outcome

This is an open work list. A checked Rust file, an accepted historical plan,
a working library or a green synthetic test cannot close an application journey.
Keep useful behavior, including recovery, accessibility and performance.
Replace old signatures, file formats, CLI spelling, IPC and frameworks freely.
Use clean test profiles and preserve original documents. Retire an old path
only after recording which new operation covers it or the explicit scope cut.

See the [delivery sequence](delivery.md) for Noko priorities, shared library
consumers and Riela recovery checks.

## Evidence map

Read [cross-project decisions](decisions.md) and [body line references](gates.tsv)
alongside the path inventories before assigning implementation or review.

| Pinned tree | Tracked paths | Design / plan paths | Rust | Historical dispatch entries |
|---|---:|---:|---:|---:|
| [Emaki](emaki.tsv) 6937479 | 1,050 | 21 / 254 | 184 | 65 |
| [Bukko](bukko.tsv) de61b84 | 579 | 19 / 125 | 279 | 87 |
| [Soko](soko.tsv) b3bc31f | 295 | 12 / 45 | 145 | 2 |
| [Music Things](music-things.tsv) e46eda8 | 1,614 | 14 / 79 | 731 | 50 |

These counts include progress records, JSON, templates and empty markers.
Music's RT workflow uses fd3d57a. Its crates, designs and plans match e46eda8.
The broader inventory also captures the later verification files.

Run `python3 -B scripts/migration_sources.py --check` with sibling Git
checkouts and full history. The script reads committed blobs without checking
out old code. Without --check it regenerates the six tables. Path matches
suggest reviewers. Integration owns uncategorized items. Line numbers identify
Markdown checklist markers and candidate review headings, including examples.
Use `git -C ../bukko show de61b84:impl-plans/completed/mf-03-epub-adapter.md`
to inspect a source. Review the whole section, including prose constraints
and conflicting QA. A dash denotes no match. No source text is executed.

The check also compares every non-placeholder design and plan path with
three pinned companion inventories. Follow their detailed queues.

* [Noko at 9433553](https://github.com/tacogips/noko/tree/9433553/docs/migration)
  covers 369 design and plan files within 436 references, 1,692 capability
  rows, 833 issue IDs, 58 CLI differences and 61 postponed cases. Count
  operations separately even if several aliases converge. Review the other
  exclusions against the replacements table before closing the owning route.
* [Riela comparison](https://github.com/tacogips/noko/blob/9433553/docs/migration/riela.tsv)
  covers 1,117 files at 627cecc. Use its failure cases to challenge the
  contracts below. Follow the [recovery cases](https://github.com/tacogips/noko/blob/9433553/docs/migration/recovery-cases.md)
  for interrupted answers, unrelated corrupt history, oversized handovers
  and scheduled work during ownership transfer. Mark each consumer pending
  until the actual operator path has passed its crash and retry scenarios.
* [Gauge at 3bb4ba5](https://github.com/tacogips/ai-usage-gauge/tree/3bb4ba5/docs/migration)
  covers 130 design and plan files within 347 sources and 1,976 cases.
  Keep the login work at f306893 in scope.

### What the historical schedule misses

[Dispatch](dispatch.tsv) resolves all 204 plan entries in 30 manifests,
including moves from active to completed. Eighteen entries depend on IDs
outside their own manifest. For example the GPUI demo requires the composer,
protocol, proof oracle and lasso. The composer itself depends on the code,
rich and document views. Build that composition before accepting the demo.
An external ID can refer to an earlier accepted wave. Verify its actual
replacement and pin before scheduling a dependent.

Four entries have zero literal non-plan write targets in the final tree.
Check native builds through a clean Odin consumer for Tauri p05 and Wails
p06. Check Airwindows batch 2 integration against the effect registry and
fixtures. Bukko mf-03 says In Progress inside completed and names a single
file that became a directory. Its Rust module and tests survive. An EPUB
canvas label alone cannot establish chapter decoding. Inspect the directories
and tests even when the historical manifest declares a missing file.
Literal matches ignore globs and renames. The manifest omits entire slices
such as Bukko's active pve-01 through pve-09 performance series.

## Execution order and acceptance

Independent rows may run concurrently once their stated inputs exist. Every
row remains open until the named consumer succeeds at the reviewed revision.
The package names below include proposed boundaries.

### 1. Gekko and Emaki foundations

| Route | Design choice | Required observation |
|---|---|---|
| Host | Gekko owns AppKit events, surfaces, CoreText and Metal resources. Emaki owns editor views, reusable controls, commands and styling. Bukko imports Emaki's pinned Gekko once through the same collection. | Build a separate consumer. Open two windows, change scale and focus, resize during rendering, then close with work in flight. Check marked text placement, clipping, alpha, frame retirement and idle wakeups. Reject direct Metal access in both applications. |
| Performance | Evaluate GPUI and Blade resource lifetimes. Use bounded frame slots, persistent uploads and contiguous batches only where measured. | Compare identical pixels and workloads. Report CPU encoding, bytes copied, GPU execution, drawable wait and completion wait separately. Compare p50/p95 and peak memory after warmup at both scales. Keep the existing default on a regression. |
| Editor | Replace Tauri, Wails and browser bridges with a native document owner, reversible changes, typed commands and host callbacks. Keep language families, incremental highlighting, diff, plugins, Vim keymaps, pending status and dirty confirmation. | Replay Japanese composition, select across scalars, undo, reject a dirty close, save and reopen. Compare incremental and cold styles after edits. Run language fixtures and large documents. Verify native focus, remapped keys, status and extension failure. |
| Terminal | Keep PTY and shell policy in the host. Emaki projects a bounded grid with independent cursor, selection, history and composition state. | Replay split escapes and wide glyphs, resize during selection, check clipboard and IME, cancel a completion, inject a late result and compare visible cells and copied bytes. |

### 2. Shared views before product-specific flows

| Route | Design choice | Required observation |
|---|---|---|
| Content | Compose code or rich input over a virtual transcript. Keep networking in the app. Index rows incrementally and publish a prepared page only after storage succeeds. | Interleave two responses, split CR/LF and multi-byte boundaries, scroll away, append above, resize through a hidden viewport and return. Verify the locked anchor, selection, follow mode, exact submit count and input retention on allocation failure. Finish and reject stale updates after reset. |
| Rich media | Share layout, custom elements, text cache and clipping. Give each image and video a document-scoped lifetime. | Edit during playback and seek while clipped. Verify hit targets, dimensions, stale frame rejection, resource release and unchanged surrounding text. |
| Pages | Emaki supplies strip gestures, virtual catalog, reader geometry, overlays and embeds. Bukko supplies native PDF extraction and rasterization. | Exercise mixed sizes, pan, wheel, zoom, all rotations, cropped pages, page anchors, eviction and selection at 1× and 2×. Compare independent page images. Check image books separately. |
| Drawing | Share board, lasso, projected space, charts, bento, diagram commands, hit index and SVG presentation. Keep graph meaning in Bukko. | Move a nested shape through zoom and occlusion, reconnect, undo and export. Compare hit order, chart totals, stacked bars, tooltips and reload. Reject malformed library updates while preserving the live scene. |

### 3. Storage, search and agent boundaries

* Soko client owns signed object operations, pagination, range reads and
  retry classification. Compare signing vectors and a local HTTP transcript.
  Exercise session credentials, bad certificates, interrupted writes,
  repeated pages and short bodies. Run without external curl or Rust.
  The server scope is a simple filesystem adapter. Test root containment,
  duplicate keys, atomic replacement and restart. Park the packed store,
  console, auth administration, GraphQL server and distributed features.
  Reuse odin-graphql for Noko service needs independently.
* Hako owns an embedded FTS5 index. Pin SQLite through a submodule and
  build a static amalgamation. Check dependency notices and linkage.
  Compare Japanese trigram hits with exact short-query fallback, quotes,
  ranking ties, replacement, deletion and index rebuild from committed data.
  No LGPL dependency is required by this design.
* Miko owns provider streams, tool permissions, accounting and cancellation.
  Noko chooses allowed routes. Bukko supplies bounded OCR jobs and consumes
  typed results. Test a fake provider emitting fragmented text, denial,
  timeout, cancellation, duplicate completion and late output after closing
  a book. Keep source page, region and model provenance. Never let a failed
  extraction overwrite manually corrected text.

### 4. Bukko vertical slices

1. **Library and reading**. Start with an empty library and the synthetic
   demo dataset. Import PDF, image book, EPUB, Markdown, Djot and code.
   Store immutable bytes separately from editable sections. Preserve
   relative assets and reject unsafe archive paths. For EPUB compare OPF
   spine order, NAV and NCX navigation, lazy chapter loads and malformed
   images. Reopen at a logical anchor. Check local and S3 materialization
   with the origin unavailable. If replacing Turso, separately demonstrate
   remote access, offline edits and conflict reporting before retiring it.
2. **Annotations**. Select, capture, edit, cancel and explicitly confirm
   deletion in a narrow and a wide reader. Reopen twice, verify thumbnails,
   note identity and search hits, then compare stored rows and PDF bytes.
   Test native actions and interrupted commits independently.
3. **Workspace**. Share pane geometry across embedded and floating readers.
   Drag several popups, resize against screen edges, change typography,
   attach a captured page, check focus, carousel, Vim status, rounded
   clipping, blur and backdrop dismissal. Close one document and verify
   the other's images remain valid. Synchronize object list and minimap.
4. **Knowledge and assistant**. Extract links and tags, rank related books,
   navigate a tag hub, spotlight, attach context from two books, stream
   a reply and follow each citation back to the right passage. Preserve
   manual corrections through reindex and stale AI results. Test local and
   remote query failure independently of canvas layout.
5. **Performance**. Run pve-01 probes before each change. Compare startup
   reads, invalidated regions, visible PDF demand, transcript work, chapter
   loads, filtered lists and minimap work from pve-02 through pve-08.
   For pve-09 record settled idle CPU and draws, input latency, memory
   after repeated close, and a second cold run on the same machine.

### 5. Independent application lanes

* Noko can advance the compiler, durable run model and provider policy
  concurrently. Join after inspection and execution agree on one immutable
  plan, claims survive restart and denied routes launch nothing. Then test
  nested execution, catalog revision changes, MainBot topics, work graph,
  search, CLI, GraphQL reads and writes, connector permissions, leases,
  remote worker loss and operator interfaces. Run each deferred journey
  with a successful operation, denial and restart. Keep one domain handler
  for equivalent command and service operations.
* Gauge can scan synthetic sources while Gekko develops transparent windows.
  Compare rotation, truncation and duplicates against a cold scan. Then
  verify pricing, unknown models, reset boundaries and persistence. Join
  tray and dashboard on one snapshot. Check transparency over light and
  dark backgrounds, hit testing, reopen, sleep/wake and idle rendering.
* Music Things starts with RT ring, transport, note lifecycle and sample
  scheduling. Check wraparound, concurrent publication, dropped events
  and callback allocations. In parallel inventory all three Airwindows
  batches by actual registered effect, render each fixture at multiple
  block sizes, and compare finite outputs, state reset and channel isolation.
  Exercise synth voices, FX, MIDI, SoundFont loading and each pitch path
  with invalid inputs and reference audio. Join them in an offline render
  with parameter changes at exact sample offsets. A passing RT kernel
  covers only the first step.

## Riela orchestration and review

Use Astra 6.3 for design and Neon for design review, Lean verification
and implementation review. Muse Ember 1.1 high handles implementation
and tests. For small, behavior-preserving optimizations, assign the
implementation step to GPT 6.1 Terra high with [the launcher's
`--refactor` option](../../ODIN-MIGRATION.md). Keep Gekko performance
measurement, verification and repairs with Neon. The historical route
inventory records the assignments at capture time.
The coordinator resolves conflicts, failed checks, stalled retries and
integration. Pin external Odin dependencies with Git submodules.

Apply three Riela designs at 627cecc to each replacement workflow.

1. `design-fanout-dependency-waves-and-change-evidence.md`. Validate the
   full graph, including inputs from earlier waves, before starting children.
   Test a rejected middle branch with accepted siblings, duplicated results,
   stale completion and independent retries. Join in original input order.
2. `design-rerun-input-carryover-and-finalization-evidence.md`. Record the
   accepted producer, ordered input cut and source digest. On resume, reject
   input from a superseded attempt. Kill a worker between effect and receipt.
   Reconcile uncertain effects before allowing another write.
3. `design-open-model-provider-routing.md`. Keep policy and transport
   separate. Reject an invalid provider and adapter pair before launch.
   Confirm model, route and usage agree through execution and inspection.

For each row record the historical source, replacement decision, consumer,
test command, negative case, exact commit and pins, result and reviewer.
Review the invariant before coding. Run the original Lean proof successfully
before a targeted mutation. Require failure at the expected theorem and
a successful restored proof. Run Quint with the Rust backend, replay directed
and randomized traces against production Odin, and reject tampered traces.
Use tracking and optimized builds, native checks where applicable and
`mise run test`. Keep generated evidence under .raven. On failure, repair,
rerun and return to review. Merge independently verified increments only
with explicit Neon approval for the tested sources. Continue remaining
work after each merge and invalidate evidence affected by changed pins.
