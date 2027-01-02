# Emaki package decisions

## Framework, toolkit and application

Gekko provides the general UI framework, including scene construction,
layout and input mechanisms, text services, windows and GPU rendering.
Emaki supplies reusable components, editor behavior and document views.
Bukko owns library workflows, persistence and application commands.

For example, Gekko dispatches a pointer drag, Emaki interprets the drag
as a selection in a page, and Bukko chooses how to use the selection.
Keep native GPU calls, shaders and GPU test instrumentation inside Gekko.
This boundary applies to tests and benchmarks throughout the migration.

`odin/key_rules` classifies text controls and delegates Darwin shortcut translation to Gekko.

`odin/modal_focus` restores AppKit keyboard focus for HandFile, Drawing and
Diagram after application-modal questions. HandFile's native package has no
Gekko dependency. The wrapper borrows the window and view for a synchronous
main-thread call. The [Hand6 design](docs/migration/emaki-hand6.md) records the
Gekko API needed to share this behavior at the framework boundary.

## Platform selection

macOS is the only implemented target. Keep product behavior in Odin packages
that accept values and callbacks. Bind OS services in the outer host at
construction time. Keep native implementations in target-specific files
such as `source_darwin.odin`. Use one backend per build and avoid per-frame
OS switches. Do not add no-op implementations for unsupported targets.

For embedded video, pass `media_playback.Source` into the session. The editor
host can supply a test source or use `media_playback/platform.source()`.
The Darwin binding chooses AVFoundation. The scheduler, document state,
transport commands and rich layout have no decoder dependency. The Darwin
video bridge owns the CoreVideo conversion and lease. Gekko owns texture
import, command submission and all Metal resources.

Darwin hosts may inject `ffmpeg_source/fallback.source` at the existing
`media_playback.Source` boundary. The fallback composes `media_access`,
AVFoundation via `media_playback/platform`, and `ffmpeg_source`. Keep it at a
stable address until all sessions close. The playback contract imports neither
decoder, and the direct platform source has no FFmpeg dependency.

When adding Windows or Linux, implement the same source contract in a
target-specific file, starting with RGBA frames. A native image requires
a compatible target-specific bridge and Gekko importer. Never reinterpret
a foreign handle as a CoreVideo object. Keep the same cancellation, seek,
lease and release tests for every provider. Run `python3 -B
odin/video_source/deps.py` to check the macOS dependency boundaries.

## Using Gekko through Emaki on macOS

Initialize Emaki recursively and register its Odin directory once from the
consumer repository (assuming Emaki is a submodule at `vendor/emaki`).

```sh
git submodule update --init --recursive vendor/emaki
odin build . -collection:emaki=vendor/emaki/odin
```

```odin
import scene "emaki:editor_scene"
import ui "emaki:gekko/ui"
```

Use `emaki:gekko/gpu`, `emaki:gekko/text` and other Gekko packages the
same way. Relative imports through `vendor/emaki/odin/gekko` also work
without collection flags. The public directory is a Git symlink to the
Gekko revision pinned by Emaki. Preserve symlinks when copying the tree.
No second pin or forwarding declarations are needed. See
`tests/gekko_consumer` for a compiled example.

## Package boundaries

Control geometry and density sizes live in `odin/controls`. It uses only Odin's
math library. `odin/controls/measure` shapes and measures with the pinned Gekko
text API. Sprite caches own the textures and retain only the measured advance,
capital rows, and ink columns alongside their existing entry data. The offscreen
checks use `odin/controls/inkcheck`, which production packages do not import.

Keep the document buffer, edit history and range validation in
`odin/document`. The buffer owns the bytes behind borrowed views. Consumers
must rebuild views after an edit. Neither UI resources nor GPU retirement
belong in the document package.

`rich_commands` and `editor` have no Gekko dependency. The
`editor_scene` adapter imports both editor and Gekko UI and owns the
staged scene update. The host must commit or discard it before reusing
the adapter. Keep platform windows and Metal out of this conversion.
Run `mise run verify:editor-boundary` to check these imports and the
adapter tests. The integration suite also exercises the host.

The portable Vim routing, decoding, dispatch and status policy lives in
`odin/vim_policy`, which imports neither Mac packages nor Gekko; editor
packages use it directly. `odin/mac/vim_route` aliases its names and keeps
text-client settling and event delivery. `test:vim-route` checks both
closures.

The headless syntax formatter uses the highlighter's language enum.
It borrows input, owns successful output and reports JSON diagnostics at
UTF-8 byte offsets. The external comparison CLI may depend on the
formatter but must stay independent of Gekko. Use `mise run test:format-native`
to check the library, external consumer and Rust reference.

`odin/document_file` owns the one Darwin file transaction: guard, staged
sibling, publication, verification and rollback. The text editor, diagram
window and drawing window keep their baseline bytes and supply a `Policy`.
`odin/file_editor` uses the same transaction and owns the root-confined path
walk, probes, authorization, save tickets and error mapping. The file
packages import no host, Gekko or UI package. `mise run test:mac` checks
`document_file` and `mise run verify:file-editor` requires that import from
`file_editor`.

`odin/frame_slots` owns the two completion slots of the diagram, drawing and
strip windows: reconciliation against the committed sequence and completion by
incarnation. It returns release counts and the acknowledged serial and imports
nothing. Each host keeps its damage, failure, wake, close and release rules.

`odin/drawing_tools` owns the drawing tool list, colours, widths and key plan,
and `odin/diagram_tools` owns the diagram key plan, tool actions and default
shape. The standalone windows and the workspace Draw and Diagram panes use
both, so a control is added in one place. Neither imports a window host.
`mise run verify:workspace-panes` checks their tests and imports.

Keep ordered columns, focus repair and integer viewport geometry together
in `odin/strip`. The host translates pointer outcomes to commands. A drag
can be cancelled or interrupted by a wheel event without editing the pane
list. Keep gesture samples out of the column allocator and timers out of
the reducer. Check the headless import boundary with `mise run verify:packages`
and the command and geometry contracts with `mise run test:strip`.

Keep measurement in rich_layout, glyph placement and cache policy in
rich_paint, and input and frame orchestration in rich_editor. Gekko's atlas
package handles uploads and ordered sprite draws. Require frame completion
before reusing an atlas slot. The chart painter owns span order and clipping
and uses Gekko's quad_store for persistent rectangle instances.

`rich_editor` composes reading behavior and application controls through
Gekko. `source_editor` borrows a rich editor panel and owns the gutter sprites
for the active renderer. Layered callers manage encoding and retirement.
`verify:source-editor` checks its production import closure and behavior.

`view_access` owns one Gekko accessibility bridge and its painted control regions
for a window. Hosts keep it at a stable address and close it before releasing
the view. The Rich toolbar supplies button nodes and handles queued presses.

Use gputest in test harnesses, benchmarks and replay tools. Import
`vendor/gekko/gputest/frame` for windowless frames with optional RGBA readback. Run
`mise run verify:paint-pixels` to compare the single-draw and instanced
atlas backends with identical Emaki sources. The baseline is reconstructed
in `"$(bin/raven home)/co-paint-base/atlas"`. Run
`mise exec -- python -B bench/rich_paint/run_ab.py diag` for dispatch counts.

Run from the checkout root after initializing submodules.

```sh
deps=.agents/skills/odin-package-design/scripts/deps.py
mise exec -- python "$deps" odin/document --forbid vendor/gekko
mise exec -- python "$deps" odin/rich_commands --forbid vendor/gekko
mise exec -- python "$deps" odin/rich_paint --require vendor/gekko/atlas --forbid vendor/gekko/gputest
```

## Shared application behavior

Emaki owns reusable application logic consumed by Bukko through its pinned
Emaki checkout. Keep document pages, diagram state, reader composition,
viewport demand and cache policies here. Gekko supplies macOS UI primitives
and ergonomic interfaces over AppKit, Core Text and Metal. It never imports
either application. New shared code must have a concrete caller and a tested
ownership contract. Keep domain types out of generic platform APIs.

For read-only text, rich documents and streaming history, import
`dv "emaki:document_view"`. Keep the view at a stable address. Refresh the
same feed with increasing versions and use `set_source` when switching feeds.
Finish measuring the scroll anchor before publishing text rows and media
together. The host supplies layout and discards borrowed frame data when
the pair retires. The [example](odin/document_view/example/main.odin)
exercises search, selection and a feed change with a tracking allocator.
Run `mise run verify:document-view` for the model and layout checks.

For Djot documents in the document view, `odin/markup_view` projects parsed
`odin/markup` blocks into text, a rich store, baseline shifts and table cells.
The dependency direction is `document_host/native` to `markup_view` to
`markup`, `rich` and `document_view`. `markup`, `document_view`,
`document_host` and `rich_layout` never import `markup_view`, and it never
imports them back through shaping or Gekko. A Surface borrows the view, so
release the Surface, then the Host, then the view. Run
`mise run verify:markup-styles`. See the
[design](docs/migration/emaki-markup-styles.md).

For rendered text, share admission, exact key matching, byte accounting and
GPU pin lifetimes in `odin/sprite_cache`. The strip host submits several
frames concurrently. The chart and Bento painters keep one slot for their one
in-flight frame. The library window defers a frame while another is in
flight. The host chooses budgets and signals completion. Keep shaping and
line breaking in `odin/text_cache` separate from final raster storage.
Before switching Bukko, exercise both frame patterns and publish Emaki first.

## Checking remaining GPU dependencies

Run `python3 -B tests/gpu_boundary.py` to check direct backend references
in application code, native shims, tests and benchmarks. Every match fails
the build. Use Gekko diagnostics for offscreen targets and readback.
The lexical scan complements the Odin dependency checks in
`mise run verify:packages`. Neither check detects every indirect native call.

## Shared edit positions

Use `history_cursor.seek` to plan an undo or redo of a linear edit sequence
with a cursor between entries. Drawing retains ownership of shape buffers.
Only publish the next cursor after applying the edit. A no-op or cancelled
gesture leaves the redo suffix intact.

For a fixed number of self-contained, freely copyable snapshots, use
`history_cursor.Ring` as in Nodetto. Record the prior value once per commit.
The ring overwrites the oldest entry without moving retained documents.
Never store a resource that needs destruction in this ring. Text history
owns strings and tracks byte budgets. Diagram sessions own revision regions.
Keep those policies and store acknowledgements in their respective owners.

Run `mise run verify:history-cursor` for the Lean index proofs and Quint
replay of both stacks. `mise run test:drawing` also compares real drawings
and histories against Rust.

## Fencing tokens and effect lists

`odin/machine` is the portable port of the Rust `machine` module. A `Seq`
issues `Attempt` tokens for one request stream; `Effects($T)` collects
ordered effects with two inline slots. The package imports only `core:mem`.
Create the list with its zero value, pass it by pointer once it has spilled
and call `effects_destroy` with the allocator still alive. Read
`odin/machine/design.md` for ownership, error and wraparound rules. Run
`mise run verify:machine` for the proof, model replay, memory-checked tests
and the comparison with the pinned Rust source.

## Markup render cache

`odin/markup_cache` caches typeset renderer results for `markup.render` with
a bounded, thread-safe index. It imports only `base`, `core` and the sibling
`markup` package and uses no external engine. Native providers belong to a
separate layer. Read `odin/markup_cache/design.md` for the approved design and
`odin/markup_cache/design-review.md` and `review.md` for the historical
reviews, which describe earlier states of the work.

`mise run verify:markup-cache` runs `odin/markup_cache/check.py
--package-only`. It covers every package stage, including the existing markup
gate, the Lean proofs and independent oracle, Quint model replay, the mutation
controls and the ThreadSanitizer positive and negative controls. It excludes
only the enclosing `mise run test` and never writes evidence groups or a
completion marker. It refuses `EMAKI_CACHE_EVIDENCE`. Running
`python -B odin/markup_cache/check.py` without the flag is the exhaustive
workflow gate that also runs `mise run test` and keeps the required evidence.
A failure ends the output with the stage name, command and cause. See
`odin/markup_cache/tests.md` for the coverage list.

## Interactive PDF embeds

`odin/pdf_embed` hosts "pdf-page" and "pdf-book" slots for an external panel on top of
`element_host`, `pdf_reader` and the shared PDF cache. A page slot maps pointer samples through
its crop to page coordinates, runs the text drag or lasso tool and emits a selection that
carries the embed ID. A book slot hosts one `pdf_reader.Reader`, or for `view=catalog` one
`catalog_view.Owner` and Handle, with page choice, visibility, wheel bubbling and highlights.
A catalog slot forwards `layout` (pane, clip and an optional device scale) to `set_viewport`,
`set_tool` to `set_mode`, pointer calls to `pointer_down/move/up` and `cancel`, and the new
`key` to `catalog_view.key`. It forwards activation as an absolute page. It finishes a lasso
through `catalog_view.extract` and rewrites `embed_id` and `source_rev` to the slot's element
and original source. `choose_page` defers while hidden or unlaid out, then walks the focus with
Left and Right keys once visible. Retirement closes the child before the PDF mount. A cropped
book reads a derived source from a refcounted adapter that the host's `Derive` callback names
at `init`; without it the book resolves to an explicit fallback.

Pass the host's ready `pdf_reader.Gpu` as the last `init` argument to paint through Gekko.
`prepare` snapshots one slot and returns a single-use `Frame_Handle`: a Page uploads its
decoded RGBA through a Gekko image, a reader book prepares one `pdf_reader.Ticket` and a
catalog book one frame id. `encode` draws into the caller's active encoder and `submit`
registers retirement before the caller commits; both check freshness again, so a stale frame
is discarded with `.Stale` and the caller discards its command buffer. `abort` releases an
unsubmitted frame. `poll` retires finished Page textures and Book tickets. `destroy` answers
`.Pending` while any frame or lease remains. `gpu_stats` counts uploads, releases and stale
frames, and `gpu_inject` fails the n-th upload for tests. Run `mise run verify:pdf-embed` for
the checks.

## Typesetting provider

`odin/typeset` is the real provider for markup requests. It imports only
`base`, `core`, `markup`, `markup_cache` and, in its Darwin adapter, the
headless `vendor/gekko/spawn_attrs` package. The dependency direction is
`typeset` to `markup_cache` to `markup`, so neither lower package learns about
the compiler. Its public surface is `Config`, `render`, `render_cached`,
`Image`, `decode_image`, `image_destroy`, `Stats` and the publication machine
(`Flight`, `flight_step`). Everything else is package private. The compiler is
a Typst 0.15.1 compiler supplied by absolute path and run under the macOS sandbox profile in
a private scratch tree. The host can require the recorded compiler pin and supply a session stop history and document budget. Read
`odin/typeset/design.md` for the contract and its recorded gaps.

`mise run --jobs 1 verify:typeset` runs `odin/typeset/check.py` under the
pinned `typst@0.15.1`.

The Darwin launch adapters of `typeset`, `ffmpeg_source` and `terminal/process`
take their spawn attributes from `vendor/gekko/spawn_attrs`, which imports no
framework and starts no process. That is the only Gekko package `typeset` and
`ffmpeg_source` may reach. File actions, argv, environment, the launch, its
PID, signals and reaping stay in each adapter.

## Mounted PDF panel

`pdf_source` owns the retained PDF and copied page text. Applications provide
OCR through `page.Text_Layer`. `pdf_reader` uses the page contract and accepts
normalized destinations.

`page_source_text_boxes` accepts a whole copy of a page's extracted text or of
one text-layer block, with a half-open UTF-8 byte range in that copy. The
characters must match in order after ignoring Unicode whitespace. A source
that leaves the optional slot nil returns `Unsupported`. Sources with supplied
word boxes can use the allocation-free `layer_text_boxes` helper.

`odin/document_pdf` mounts `pdf_embed` on the native document path. One Darwin `Panel` owns a
`document_host` surface, the embed host and the draw state. It loads the Markdown "pdf-page" and
"pdf-book" slots, lays them out in document coordinates and paints them through the custom
block provider into the composited frame, so no renderer is duplicated. `Panel_Frame` in
`document_host/native` carries the panel origin and ancestor clip, `Block_Request.target` gives
the provider the live color target and `pdf_embed.Host_Target` lets a book use that target.
Edit, undo, revision, scale and pan advance a monotone generation. A frame displays only after
a current successful completion, and hide, close and invalid resources retire handles and fall
back. Run `mise run verify:document-pdf` for the checks.

## Document blocks

`odin/document_blocks` is the one owner of what a read-only document shows besides text, for a
caller without drawing callbacks: images and posters, video players, canvas copies, custom
element rasters and drawing frames. `document_host/native` knows only `Block_Hooks`, which a
Surface borrows and detaches exactly once; it never imports the owner.
`odin/document_blocks/players` decides which visible videos own one of two decoders and imports
nothing from the host, playback or Gekko. `odin/media_access` decides which local file a
document string may open, and `odin/media_label` draws one line of text in a media slot for this
owner and for `editor_video`. Read `docs/migration/emaki-document-blocks.md` for the contract and
the Gekko gaps. Run `mise run verify:document-blocks` for the checks.

`document_host/native.run_viewer_with` owns document geometry, input routing
and the handover of the Gekko text view. Callers draw the pane and strip
through Gekko. `document_blocks.run_viewer_with` installs the Blocks hooks.
The portable document host keeps its existing import boundary.

## Pipe tables

`markup` owns allocation-bounded block recognition and source mapping.
`markup_view` owns text projection and column arithmetic. The native document
surface combines those APIs with `rich_layout` for independent cell wrapping
and with `document_host` for navigation within the resulting logical bands.
Cell and caret painting use the pinned Gekko text and rendering APIs. The
headless packages retain their original dependency direction. The native surface
measures unbreakable pieces and passes their widths to `markup_view`, which
computes column widths without importing native shaping.
