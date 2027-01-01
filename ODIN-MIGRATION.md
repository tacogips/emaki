# Emaki, Bukko, Gekko, Hako, Soko and Miko migration

Start with the [cross-project delivery plan and historical evidence](docs/migration/README.md).

The coordinator owns planning, sequencing, integration, failure diagnosis
and recovery. Use the [Codex-only Riela launcher](scripts/riela_codex.md)
from Emaki with one isolated checkout per feature. Astra 6.3 writes the
initial design once. Sol 6.2 handles design revisions, design review and
implementation review. Terra 6.1 implements, optimizes and tests. All steps
use medium effort. Preserve the proof, verification and acceptance gates.

Inspect the running process and its JSONL events before recovering a job.
Use the current checkout's design and prior findings for revisions. Keep
the original evidence and use a fresh run directory. The coordinator checks
pixel parity and timing before publishing Gekko performance changes.

The Rust baselines are Emaki 6937479572a8e8fa83aecd514469fa73a44d409d and Bukko de61b845157554df4256c8b072f969d11df87072. Use git show or isolated snapshots because both migration branches stage removal of Rust. Preserve existing index changes. Pin all external Odin packages as Git submodules. Use Odin dev-2026-12. Run verification with the Raven CLI built from each project’s pinned submodule. Develop Raven fixes in `../raven` and verify the new pin in each consumer.

## Design policy across all ports

Preserve user capabilities. Rust signatures, wire formats, file layouts,
buggy behavior and provider aliases impose no compatibility requirement.
Use the old programs as reference workloads. Record intentional differences
with their new invariants and tests. Redesign an unsafe or wasteful boundary
at its owner and update consumers together. Retain useful differential tests
where semantics still agree. Work only on disposable data in conversion tests.

## Package checks

Run `mise run verify:packages` in each checkout after initializing its
submodules. Use the [package skill](.agents/skills/odin-package-design/SKILL.md)
and each project's `ODIN-PACKAGES.md` to decide which dependencies the
compiler should see. Check the actual target and its final linked libraries
separately. The compiler source list can include test-only imports.

| Project | Constraint |
| --- | --- |
| Emaki | Document, editor and rich commands stay independent of Gekko. The scene adapter can import its UI. |
| Bukko | Local OCR can run without a provider. The host connects search and AI explicitly. |
| Gekko | UI and Metal compile independently. The bridge preserves draw order and clip boundaries. |
| Hako | A single search package owns SQLite and the index lifetime. |
| Soko | Local object storage can compile without HTTP or S3. |
| Miko | Agent contracts stay independent of the provider drivers. |
| Noko | Argument parsing has no Miko dependency. The adapter imports Miko and has no parser dependency. |
| Raven | The arithmetic kernel stays independent of CLI and Quint orchestration. |

The Odin starter in `ign-template/odin-v1` includes the same skill. Its
checks describe the example packages. Replace these assertions as the
project acquires its own consumers.

## AI agents

Bukko loads Miko from `vendor/miko`. Noko's Rust agent implementation
provides behavioral examples. Riela's Swift AgentGateway adapter provides
examples of explicit turn ownership, cancellation and permission handling.
Keep these roles separate from Riela's orchestration of the migration.

Use one owner per turn. Join outstanding work and release resources before
returning, including after errors. An acknowledgement alone cannot prove
completion. Never retry an uncertain outcome or replay a visible partial
answer. A provider name does not imply an installed driver. OCR runs locally
through Vision. Background knowledge extraction uses no AI. Chat and
AI tag suggestions require an explicit request with scoped content.

## GPU and API design

| Slice | Production status | Verification |
| --- | --- | --- |
| [Emaki controls](docs/migration/emaki-controls.md) | Shared whole-pixel label placement and sizing used by the Emaki window painters. The second slice still owns Bukko. | The Lean rounding proof, 33 focused tests and 272 offscreen pixel measurements at 1× and 2× passed. All five layout faults were rejected. Chart tick shortening, cap-height allocation refusals and Composer’s horizontal inset are covered by the repaired tests. |

Match the user-visible capabilities of GPUI. Gekko may change signatures,
memory layout, ownership and algorithms. Choose Odin data structures and
native Metal operations for the macOS target. Prefer contiguous instance
records, bounded scratch storage, reused GPU resources and visible-row
work. Preserve compositing order, clipping, Retina coordinates and input
semantics.

Measure CPU encoding, GPU time, submitted draws and allocation behavior
against the last working implementation. Check pixel output separately.
Use matched Rust workloads before drawing cross-language conclusions.

## Delivery sequence

1. Establish Gekko scene, hit testing and input routing. In parallel port Emaki heightmap and Bukko popup lifecycle. Compare source tests, Lean contracts and Quint state traces.
2. Target macOS only. Use AppKit windows and Metal rendering with CAMetalLayer or MTKView. Defer all other operating systems and graphics backends. Connect text shaping, layout, clipboard, IME, keyboard actions, focus and accessibility. Exercise overlaps, high DPI, resizing, teardown and frame latency on a native demo.
3. Port Emaki documents, editing, selections, history, highlighting, stream, Vim, decorations, rich content and virtual scrolling. Bind Gekko widgets, diagrams, charts, media, page rendering and protocol. Compare serialized documents, commands and rendered fixtures with Rust.
4. Integrate Bukko canvas, library, persistence, document popups and readers via pinned Gekko and Emaki modules. Port indexing, OCR, graph/search, client/server, AI chat, CLI and settings. Verify compatibility on disposable database copies and format fixtures.
5. Inventory every Rust crate, feature, test and example against Odin equivalents. Check recursive clean builds, native interaction, memory ownership and performance. Require Sol 6.2 review, resolved findings and passing mise run test in each checkout before cutover.

For each slice record the source contracts before implementation. Use Raven Lean for proofs with axiom audit and Quint for state invariants plus actual Odin replay. Generated outputs belong in the directory reported by `raven home`. Keep minimized regression traces under tests. Track proof assumptions and sampled coverage separately.

## Verification boundaries

The test suites invoke the pinned Raven CLI for the corresponding
Lean files. In Emaki, `mise run prove:mac-offsets` checks UTF-16 range
conversion and `mise run test:metalview` covers the viewport. In Gekko,
`mise run test:metal` checks the 127-instance batching model and
`mise run test:text` checks the fused composition model, including its
dependency on the batching proof. Re-run `mise run test` in each repository
after changes.

The composition proof assumes the encoder emits the modeled visible
records. It covers ordered updates, integer clip intersections and texture
bounds. Device readback checks the Odin implementation, Metal shaders,
blending and pixel rounding. Timings come from the device benchmark.

## Metal acceptance checks

Historical Gekko benchmarks include `metal-optimize` for text and
`window-backpressure` for frame deferral. Use a reviewed workflow with
an independent verification command for new optimizations. The coordinator also runs the Emaki
comparison against Gekko 1aec62e with `mise run bench:sprites`. It compares
BGRA readbacks at both scales and records CPU encoding and GPU timestamps
separately. Treat p95 under concurrent workloads as noisy.

The input model checks focus before any range or text choice. This keeps
the enabled transitions after blur unchanged and avoids enumerating the
disabled product of IME inputs. The three fixed runs in `odin/mac/input.qnt`
cover all seven reachability witnesses and replay against the real sync
adapter. Random walks exercise additional action combinations.

Raven isolates each custom replay executable under a fresh directory in
the directory reported by `raven home`. The mise tasks can run packages with the same basename concurrently.
The default replay driver retains its existing path.

Bukko embeds Hako as a separate Odin library for scoped FTS5 search with
Japanese substring matching. Hako builds the SQLite amalgamation from
the pinned upstream Git submodule. Keep Bukko data mapping in Bukko.

## Syntax highlighting verification

Run `mise run test:highlight` for native lexer, ownership and edit tests.
Raven audits the Lean checkpoint proofs and replays 100 Quint traces of up
to 60 steps against the Odin highlighter. The model tracks the requested
row separately from the furthest row reached by earlier requests.
The observer requests a visible range after three edits per revision, using
a five-line work budget and eight-line checkpoints. On a backward scroll,
catch-up saves one exact state at the requested row and continues toward
the furthest requested row. The regression drains all outstanding work
before requesting the viewport again, across five languages and eight
budgets. This also covers the JSON tokenizer's owned stack.

Run `mise run parity:highlight` with Rust 1.100.1 for a differential test.
It extracts the original lexers from the pinned Emaki Git history into
the directory reported by `raven home`. The comparison includes byte offsets, tags, language detection,
LF and CRLF lines, nested comments, and full scans after edits above the
viewport. Rust is used only by the independent comparison.

## Diagram editing verification

Run `mise run parity:diagram-edit` with Rust 1.100.1 and the locked serde
dependencies cached locally. It runs the pinned Rust command implementation
and the Odin typed reducer through 64 histories of 48 steps each. The driver
compares success or error code and operation index, undo and redo availability,
scene name, style count, element order, positions and flips, connector IDs,
endpoints and label positions. Numeric positions use exact f64 bits. It runs
both debug and speed-optimized Odin builds. The test covers all ten reducer
operations, including ambiguous prefixes and failures after partial batches.
Wire parsing, full-document equality and rendered output have separate tests.

`mise run test:diagram-edit` checks the native reducer and the Lean history,
identifier and batch proofs. It also replays 100 Quint histories against live
sessions. The Quint model restricts coordinates to integer translations of
one element and bounds the undo depth to three and the generation to 14.

`mise run parity:diagram-jsonl` generates a CRLF document with 256 elements,
Unicode, nested extensions, fractional coordinates, exponential numbers and
an unknown record. It requires exact output bytes from the pinned Rust
serializer on both passes and checks that the second save is stable.

## Diagram presentation and export

`mise run test:diagram-view` includes an offscreen Metal readback test using
the built-in flowchart library. It releases the initial JSONL parse before
rendering, checks the occupied and vacated positions across move, undo, redo
and reopen, and checks SVG color and retention of a Japanese extension
field. This test assembles the single fill entry directly.

`mise run parity:diagram-svg` uses the production presenter. It alternates
session replacement and repeated assembly to check invalidation and reuse.
The Rust exporter and Odin exporter must produce identical XML for 53
documents, including all 11 built-in shapes with four flip combinations,
a 270-class chain, three connector routing modes and decimal ties. A second
comparison checks 68,436 finite binary64 values against Rust Display.
Like the JSONL differential, it uses Rust 1.100.1 and cached dependencies.

## Soko storage

Port tacogips/soko at b3bc31fd55b53e565643ecd6ca0ede35b87aed96 to
Odin dev-2026-12. Keep the S3 client, with a simple filesystem adapter
on the server side. Use the toolchain's TLS, certificate store, crypto,
network and XML packages. Require no external curl executable, libcurl,
OpenSSL or Rust runtime. Pin Soko in Bukko after verifying both storage
backends against the Bukko storage contract. See Soko ODIN-MIGRATION.md
for individual gates. Maintain Hako as the independent embedded FTS5
library and keep Gekko focused on macOS Metal.

In Soko, `mise run test:storage` checks signed multipart uploads on
loopback. File uploads must send two parts concurrently. Unknown-length
readers reuse one part buffer. A completion error inside HTTP 200 must
trigger a signed abort for the same upload ID. `mise run test:multipart`
checks the Lean budget and offset proofs and replays the Quint controller.

## Integration checks

- Bukko pins [Hako](https://github.com/tacogips/hako) at `vendor/hako`.
  Inspect the selected commit with `git submodule status vendor/hako` in Bukko.
  SQLite is a nested submodule. Build the FTS5 amalgamation before compiling
  a consumer. Run `mise run test:public` in Hako for the native suite.
  Hako skips the public Raven submodule by default (`update = none`).
  For Lean and Quint, run `git submodule update --init --checkout vendor/raven`
  followed by `mise run test` in Hako.
- Emaki pins Gekko at `vendor/gekko` and exposes it through `odin/gekko`.
  Bukko pins Emaki once. From Bukko run
  `git submodule update --init --recursive vendor/emaki` and inspect
  `git -C vendor/emaki submodule status vendor/gekko`. See the
  [consumer imports](ODIN-PACKAGES.md#using-gekko-through-emaki-on-macos).
  Use Gekko for window events, layout, text and GPU operations. Keep
  reusable editor and document interactions in Emaki and library workflows
  in Bukko. Use `gputest` for diagnostic targets and readback in tests.
  Run `python3 -B tests/gpu_boundary.py --strict` in both consumers to
  find remaining direct GPU calls, including test and benchmark code.
  Run `mise run bench:interleave` in Gekko for matched Metal pass timings
  and BGRA comparisons. Verify each consumer independently before
  attributing those timings to application frames.
- Run `mise run parity:stream` and `mise run parity:diagram-command` in
  Emaki to compare with Rust. Run `MTL_DEBUG_LAYER=1 mise run smoke:diagram-window`
  on a graphical Mac for the initial frame, drag, undo and redo.
- Bukko's Emaki and Soko integration commits are local snapshots. Publish
  reachable dependency commits before distributing a recursive checkout.
  Run `mise run test:storage` for adapter validation including the busy-put
  regression. Soko's TLS preparation copies the Odin core package under
  the directory reported by `raven home` and checks the zero-progress read and write guards. Recheck the
  upstream implementation on toolchain upgrades.

## Editor and command checks

- `mise run test:vim` checks classification over all Unicode scalar values and compares 16,306
  controller replies in debug and speed builds. The trace supplies document
  and selection inputs and compares the requested effect before host edits.
  Quint simulates 1,000 traces. Raven replays 100 traces against the Odin
  controller and document, comparing the effect and resulting state at each step.
  `parity:vim-unicode` compares the ranges and scalar classifications with
  stored answers. A new Unicode version requires another source.
- `mise run test:editor-integration` covers ordinary editing and modal
  editing on one history. `mise run test:decor` checks mark ownership,
  precedence and edit mapping independently of the renderer.
- `mise run test:window-commands` checks the main-thread JSONL bridge.
  Build the executable with `mise run build:window-commands` and supply
  `"$(bin/raven home)/window-commands" [--read-only] PATH`. Edits are in memory only.
- In Bukko, `mise run bench:canvas-interleave` first validates identical
  pixel output and then runs diagnostics and timing with validation off.
  The single-pass path was retained for Bukko. Emaki's diagram renderer
  already used one pass and retained its scalar sprite loop after the
  batching experiment failed the timing gate.
- Keep `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` for native tests. The separate
  sized-free regression in Bukko caught spare capacity lost by the Soko
  listing API. In 32 isolated runs per revision, the same caller failed
  on e8cdd13 in all 32 runs and passed on e3883d8 in all 32.

## Native Vim and editor styles

Run `mise run build:mac` then `"$(bin/raven home)/emaki" --vim [PATH]` to opt into modal editing.
Without the switch the native text client remains the default. The host handles
argument-free `:w` and `:write`; unsupported commands show a diagnostic.
`mise run smoke:mac-vim` checks real AppKit delivery and completed Metal frames
on an in-memory document. File and clipboard operations are disabled in this check.

- `test:vim-binding` checks the controller and document history together,
  including equal-text undo after loading another document. The editor swaps
  staged document storage only after all fallible work succeeds.
- `test:vim-route` checks key ownership and finishing a mark once on blur.
  A repeated blur cannot finish the same mark twice. The native host tests
  exercise insertion and Command-Z against an initialized Metal view.
- `test:editor-styles` checks owner mapping, style changes, token requests
  and resets. The model encodes Rust as 1. The replay maps it to the named
  Odin enum value explicitly. A single slash distinguishes Rust from JSON.
- The Metal view requests tokens from the editor engine. It owns the
  visible decoration index, the committed color runs and refinement state.
  `mise run test:metal-styles` checks revision limits, cache reuse and
  invalidation with a real view. The minimized owned-edit trace covers a
  mark followed by an insertion. A successful edit advances the store
  revision once when an owner exists. The bounded replay uses short
  documents. Native far-row tests cover catch-up and requery.

## Bukko workspace import

Build the Bukko canvas window in the sibling checkout. Its `--workspace`
option loads a standalone V1 snapshot into the Gekko Metal viewer.
`mise run smoke:workspace-turso` builds a synthetic snapshot with the
original Turso version and selects the Japanese heading via AppKit.
The Rust engine generates fixtures. The viewer opens in read-only mode.
Use `--workspace FILE --edit` on a native workspace to move nodes in
the active canvas. Close other editors first. A drag previews the new
position and saves once on release. The host waits for earlier frames
to retire before publishing a refreshed graph. Resizing cancels a
gesture that has not reached the store. In Bukko, `mise run build:workspace` builds the Odin CLI for
creating a native database or importing a closed V1 file into a new path.
Use `mise run smoke:workspace-persist` to compare typed data, save canvas
edits across process boundaries and select the repositioned Japanese
heading in Metal. `verify:workspace-store` and `verify:workspace-import`
exercise the database operations against the Quint models.

Run `mise run verify:canvas-drag` in Bukko to check the gesture and
publication model against the controller with scripted storage and GPU
effects. The regrab regression reacquires the moved heading after a
save. `mise run smoke:workspace-edit` uses the actual database, AppKit
events and Metal. It waits for the opening window to settle, pans, zooms,
drags and checks the persisted position in a separate process. It compares
every row in the fixture and permits only the heading coordinates and
its modification time to change.

## Diff and decoration checks

- `mise run test:diff` compares the Odin Myers implementation with the
  original Rust source in debug and speed builds. The oracle checks every
  ordered pair of binary strings through length six, six additional strings,
  exact edit ordering, cost limits and saturating split-pane alignment.
  Lean covers reconstruction, frontier arithmetic and alignment. The
  bounded Quint replay checks actual script application and rejection.
- `mise run test:metalview` includes readback of line and range backgrounds,
  underlines and strikethroughs. The independent restoration test compares
  every byte before adding decorations and after clearing their owners at
  both 1x and 2x. Keep the viewport scheduling model separate from the
  pixel comparisons.

## Rich text and playback

`mise run test:rich` compares the original Rust implementation with
both debug and speed builds. It checks endpoint affinity for 4,704 spans,
784 anchor mappings, 729 metric triples and 1,080 video playback steps.
The oracle includes times beyond the exact integer range of a double,
zero rates, loading and failure transitions and saturated slot arithmetic.
Native tests cover nested ownership and allocation failure. Lean checks
the mapping, clamp and timing algorithms. File interoperability and
rendering are separate checks.

Accepted difference: text without a colour of its own takes the base colour of the
caller, where Rust took `palette.text`. A caller that wants the Rust result passes
`palette.text` as the base colour. `tests/rich_layout_integration/tab_style_test.odin`
pins both cases.

## Drawing, interchange and paragraph checks

- `mise run test:drawing` checks 40,000 operations in four-step histories,
  343 camera samples, topmost hit selection, undo and redo, and ownership.
  `mise run test:drawing-input` compares 864 gestures with the original
  handlers. The Rust harness substitutes event containers and notification
  sinks. This comparison does not exercise a native window or a GPU.
- `mise run test:rich-codec` checks accepted document bytes and error offsets
  against the baseline. The live edit test inserts Japanese text and an emoji,
  draws an arrow, undoes and redoes it, then compares the saved document
  with Rust and reopens it in both languages. The Odin reader imposes
  [resource limits](odin/rich_codec/design.md), including 1,024 bytes per
  number. Four overlong inputs accepted by Rust exercise this difference.
- `mise run test:justify` compares 1,024 measured paragraphs with Rust.
  The oracle checks exact line breaks, candidate counts, floating-point
  bits for each line metric and cost, and the orphan-control pass.
- `mise run test:drawing-input` replays 864 pointer sequences against the
  original Rust handlers and checks the input proofs.
- `mise run test:drawing-view` checks frame ownership and grid arithmetic.
  With Metal validation enabled, it compares BGRA bytes at 1× and 2×
  after preview, undo, redo and reopening a Japanese canvas.
- `mise run test:typography` compares 108 styles and 12,174 UTF-8 strings
  in both build modes. It compares the Unicode 18 alphabetic, lowercase
  and contextual sigma tables with the stored original tables byte for byte.
- `mise run test:rich-commands` compares 4,608 edits, selections, IME
  marked ranges, history depths and serialized bytes with Rust in each
  build mode, then runs allocation failure and ownership tests.
- `mise run test:rich-layout` compares 1,024 Rust cases for row geometry,
  wrapping, markers, tabs, caret placement and IME ranges. It also tests
  CoreText layout and editor integration in both build modes. See the
  [second review](odin/rich_layout/review-r2.md) for remaining coverage gaps.
- `mise run test:rich-paint` runs the layout checks first, then checks
  Metal panel seams, glyph placement, clipping, ordering and frame
  retirement with API validation enabled. It replays the Quint model
  against the Odin ledger and checks nine corrupted traces.

## Chart and PDF geometry

- `mise run test:charts` compares 8,192 compact values and 1,024 charts
  with the original Rust. Arc points, segment metrics, tooltip geometry,
  labels, ticks and hit decisions use exact scalar comparisons.
- `mise run test:pdf-viewport` covers 8,192 Rust cases with a real sparse
  heightmap, including DPI, zoom, prefetch, scrollbars and page navigation.
- The cache comparison in `tests/pdf_cache_oracle` builds the original
  Rust residency policy with inert image handles and cancellation flags.
  It checks 8,192 transitions including generation, eviction and cancellation.
  Native Metal tests separately cover actual texture upload and retirement.

## Drawing application

Run `mise run build:drawing-window` and launch `"$(bin/raven home)/drawing-window"` for
a temporary canvas. Use `"$(bin/raven home)/drawing-window" --read-only --file FILE`
to inspect the first canvas of an existing emaki-doc-v1 document. Omit
`--read-only` to edit an eligible local file. Command-S saves, Command-Z
undoes, Shift-Command-Z redoes, and Escape cancels a gesture. A dirty
close requires a decision. Keep other writers closed while editing.

`mise run test:drawing-window` checks the headless host, Lean proofs,
Quint replay and rejection of corrupted traces.
`mise run smoke:drawing-window` needs a macOS GUI session. It exercises a
temporary demo and a private two-canvas file with synthetic AppKit events,
Metal completion checks and an exact comparison against Rust serialization.
The first canvas receives a red rectangle and the second is preserved.
The smoke driver rejects another write to the changed file.

## Native Hop and rich text

The macOS editor opens Word Hop with Command-J and Line Hop with
Command-Shift-J. Command-Control-J takes a character and adds Shift for
the current row only. Type the displayed label to jump or Escape to
cancel. A resize cancels an active selection. Run `mise run smoke:mac-hop`
on a logged-in Metal desktop. It uses synthetic events targeted at its
own in-memory window and checks completion before advancing.

Use `mise run test:rich-editor` for the windowless text input bridge.
AppKit requires the main thread even if Odin uses only one worker.
The task uses `-define:ODIN_TEST_INLINE=true`. The separate native
editor smoke scripts exercise real AppKit delivery.

For rich text sprites, adjacent records with the same atlas page and
clip use one instanced strip within the constant upload limit. A clip
change begins a new run. See [the measurements](odin/rich_paint/optimization-results.md)
and run `mise run verify:paint-pixels` for independent baseline and
candidate builds. These measurements compare two Odin implementations.


### Unsaved work recovery

The standalone Code editor, file window, drawing and diagram editors, and the workspace Code, Rich and Stream panes use the same snapshot store. Recovery runs only in editable interactive entry points or with an injected test directory. Close hooks flush before releasing the editor and its composition. The file window preserves its existing unsaved-close decision. Its example owns the shared recovery guard and passes plain callbacks into the file window package, keeping Gekko outside that package’s import closure.

The recovery task is part of the test suite. The migration remains open for the workspace Draw and Diagram panes, inline diagram label drafts, the Rich example and Source Editor, and the shown-window dialog check. [Design and acceptance matrix](docs/migration/emaki-recovery.md)
