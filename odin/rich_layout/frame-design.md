# Layout surface publication

Amendment to [the Plan contract](design.md), approved by design review before
implementation. [Implemented here](surface.odin). Test results come from the
verification step and need their own independent review. Scope is `crates/emaki-gpui/src/kit/layout.rs`
at `6937479572a8e8fa83aecd514469fa73a44d409d`. Preserve the [prior review](review-r2.md).

## One owner and one commit

Rust `SurfaceState` retains a snapshot across invalidation. Both
`code_editor.rs` and `rich_editor/view.rs` map each logical line to its
zero-based ID and document byte start. They check revision and live inputs
again before returning line text. The overlay requests text at the frame
revision. Document version alone cannot identify that publication.

Use the existing move-only [Plan](plan_types.odin). Today [build_with](build.odin)
swaps staged data and [is_current](query.odin) checks presence and input
equality. Add a private u64 publication counter and invalidation flag to
that owner. Keep `live` for storage ownership. No second snapshot store,
editor generation changes or new imports into layout.

| Operation | Required observable |
| --- | --- |
| Zero Plan | No snapshot, current revision, frame, text or IME result. |
| Publish | Every successful `build`, `build_commands` or `build_catalog` commits once at the same swap. First stamp 1, then previous + 1 even on equal inputs or cache hits. Replace geometry and clear invalidation together. |
| Fail | Validation, shaping, allocation or revision failure preserves stamp, validity, data and borrows. Check before increment. MAX−1 may publish MAX once. Next attempt returns `.Overflow` even after invalidation. Rust saturates and can reuse MAX. This checked limit is an intentional difference. |
| Invalidate | Idempotently revoke freshness without freeing data, resetting the counter or evicting shapes. Raw `view` remains a borrowed snapshot. Only successful publication restores validity. |
| Destroy | Release retained data even if invalidated. End this surface lifetime. Stamps are comparable only within one owner lifetime. |

Retain existing signatures. Add public Plan operations for invalidation,
current revision lookup, revision check, frame, checked line text and
revision-checked local byte IME bounds. A stamp is current iff storage
exists, validity holds, [inputs_equal](query.odin) holds and the stamp
matches. Share the first three conditions with existing live hit, UTF-16
IME and character queries. A mismatched read never invalidates the owner.
Compare committed document version, selection and mark from Content plus
viewport, scroll, wrap mode and width, fold, font and content keys.
Callers must advance the appropriate key for unrepresented layout changes.

Rust clears IME rows on publish and accepts installation only for the valid
matching revision. Odin already stages stops and glyphs in `finalize`.
Publish those slabs atomically, including empty replacement. No asynchronous
setter or observable intermediate install. Reuse [ime_bounds](clip.odin)
on those rows, independent of composing target suppression. Keep window
origin translation and UTF-16 conversion at the existing boundary.

## Frame and text

Return absence separately from errors and a present empty frame. Check live
inputs before allocation. Use `snapshot_to_targets` on `View.visible` and
`View.media`, never raw media. Rust projects supplied media verbatim.
Odin clips it during build. Derive line starts from owned text using the
builder's LF rule including final empty lines. Share that mapping with text
lookup. Never use a wrap or first visible run as the line start. Return
complete line bytes excluding LF, missing for unknown IDs or stale stamps.

Frame targets are an independent caller-allocator slice with explicit
cleanup. Free temporary block refs and unwind on error. Old frames remain
readable after replacement, invalidation and destruction, with no authority
to read current text. Line strings borrow like View until successful swap
or destroy. Recheck before use. Keep Workspace scratch, native handles and
[cache](cache.odin) private and independent of frame lifetime.

## Acceptance after approval

1. Retain [split, clip and drift cases](layout_contract_test.odin), cache
   and native regressions. Pin the Rust fixture `猫😀\t。犬。` with cuts
   3 and 11 to ranges [0,3), [3,7), [8,11), [11,17). For viewport
   (40,0,100,30) assert ordered corner boxes (40,0,60,5) and
   (40,5,50,15) for runs [0,7) and [11,17). Drop the x=150 run.
   Suppress the second when composing. Check independently clipped media
   last with exact ID and box, touching edges, signed saturation and
   a visible row without runs. Keep synthetic geometry separate from
   font-dependent measurements.
2. From [integration](../../tests/rich_layout_integration/) build Rich
   commands and plain Code content from an editor selection through public
   APIs. Use a multibyte prefix line, nonzero scroll hiding the first wrap,
   partial top and bottom rows and a changed selection start alone. Check
   absolute split offsets and exact line-local bytes against literal source
   slices. Pass stamps and targets through existing
   [Frame_Source and convert](../lasso/layout/adapter.odin) and matching
   [Snapshot and extract](../lasso/extract.odin) blocks. Assert every box,
   kind, ID and endpoint, second-row selection `犬。` and gutter miss.
   Reject stale text even with identical live inputs. Destroy both arrays.
3. Pin the Rust wrapped IME example with repeated [1,2) on two rows.
   Expect (50,0,5,5) for [1,2), (47,5,13,10) for [2,6) and
   (47,5,0,10) at byte 2. Check reversed and offscreen misses, reversed
   glyph edges and first visible match. Also query real wrapped Plan rows
   locally and through a nonzero window origin. Republish equal inputs,
   reject the old stamp, then replace with geometry lacking the old stop.
4. Replay a deterministic action table in the external tests from zero
   through publish A, equal A, drift and restore, failed build, repeated
   invalidate, failed rebuild and publish B. Record inputs and independent
   expected presence, stamps, old/current checks, targets, text and IME
   after every step. Vary each input separately including mark presence,
   either endpoint, viewport components and selection direction. Exercise
   two owners, cache reuse, allocation failure, retained frames and invalid
   teardown. Seed MAX−1 privately in package tests only. Extend
   [Layout.lean](proofs/Layout.lean) with bounded successor strictness,
   exhaustion preserving state and exclusion of earlier stamps after
   success. This proves arithmetic and freshness decisions only.
5. [The oracle](../../tests/rich_layout_oracle/check.py) currently strips
   Rust frame conversion and compares isolated Odin geometry. Retain its
   cases. Include pinned hit-box, target and frame bodies with data-only
   type shims. Compare ordered outputs and freshness traces on shared
   inputs against production Odin, including equal publication and
   invalidation. Keep MAX divergence separate. No new task or model runner.

Coordinator runs inventory and diff checks plus
`mise run --jobs 1 test:rich-layout ::: parity:rich-layout`, including
dependency, Lean, debug and optimized memory checks. Require final exit
status and complete log path per check. Only the [layout.rs inventory
row](../../ODIN-PARITY.md) is eligible after review with direct production,
test and review links. Leave unverified behavior explicit. Rich currently
uses [Plan](../rich_editor/layout.odin) and Code uses
[editor_scene](../workspace_host/code.odin). Editable pane attachment,
event delivery and native IME wiring remain separate UI gaps.

## Selection and scroll refresh

A command build (`build_commands`, the correction pass and
`stage_retained_commands`) keeps document-space geometry and the measurements
needed to stage another frame: row offsets within a line, the final x map,
source/display boundaries, each block or preview's exact content top, native
pen bounds and the glyph extents of rows with RTL runs. The public `build`
uses workspace scratch for the pen bounds and boxes during publication.

The caret, selection and marked rectangles stay relative to their row. The
frame projects them on the exact row top, with the placed integer top for
block rectangles. Backgrounds have separate document-space records in paint
order. Publication projects every background and every block or preview and
produces the same clipped and raw lists as a cold build.

On stacked rows with non-decreasing tops, the viewport range starts at the
first placed row with a bottom below the viewport top and ends after the last
row with a top above the viewport bottom. Binary search finds the last end
and bounds where the search for the first bottom needs to start, using the
greatest placed row height. Unordered rows take the complete walk. The paint
search uses a conservative bound on row-relative paint ordinates, then
evaluates the exact extent of each candidate. Large ordinates and unordered
rows take the complete walk. Neither search assumes that row bottoms are
ordered. IME bounds inspect the viewport candidates in document order.

A retained frame always borrows the document slabs, text, prefix tables and
measurements while the caller keeps the owner pinned and exclusive. An event
with unchanged selection placement also borrows the selection part. Otherwise
the stage owns a new selection part, computed from the measurements of the
logical lines the selection touches. Row-local marked rectangles and fixed
backgrounds belong to the document. Publication merges the selection entries
into the fixed background order and takes the caret from the selection part.

Commit validates the owner, moves each borrowed part into the new publication
and releases the preceding frame and any replaced selection. Discard releases
only the parts allocated by the stage. A suppressed caret remains hidden if
the stage fails or is discarded. A successful publication shows it again.

A command build also keeps the ID and start of every logical line. `plan_frame`
passes that table to `snapshot_to_targets` and `line_text` indexes it. Uncached
and hand-assembled plans scan the body as before. The editor's reveal searches
the rows by their byte ranges, which follow document order.

Both retained stagings refuse prefix tables that are empty, unequal, not zero
based or not ending at the body length.
