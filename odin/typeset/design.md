# Typesetting provider contract

> Superseded in part by [the full slice design](../../docs/migration/emaki-typeset-full.md). Typst input is no longer admitted by a closed
> grammar: it reaches the compiler unchanged under a sandbox profile, the prelaunch layout estimates no longer apply to it, and results without
> pages carry a `Detail` with a reason. See "Changed by the full slice" at the end.
>
> The LaTeX constructs and the files `inline.odin`, `latex_*.odin` are described in [the LaTeX structures design](../../docs/migration/emaki-typeset-latex.md).

Proposed for independent review before implementation. Checked against the public Odin contracts and Rust revision `6937479572a8e8fa83aecd514469fa73a44d409d` by inspection only.

## Publication invariant

One admitted request produces one ordered, complete set of real pages only after successful compiler exit, reap, validation of every page and scratch cleanup. Every other path publishes zero pages. A consumer can always show the original document run. No partial result, diagnostic, placeholder or stale completion can replace it.

Keep the dependency direction from `typeset` to `markup_cache` and `markup`. Odin owns parsing, translation, launch, validation and release. Darwin process details stay private. Typst 0.15.1 is a separately provisioned trusted compiler. Neither existing package acquires engine dependencies.

Expose synchronous direct and cached render operations taking a document, index, immutable configuration and fallible scratch allocator, plus a result allocator for direct use or a live cache for cached use. Internally bind a fresh call frame to each provider. Borrow the configuration and document through the outer render. Keep reply storage alive through its last copy, then free it even on cancellation or copy failure. Never share scratch between calls. Use thread-safe free-capable allocators for concurrent use. Return one independent `markup.Result` released by `result_destroy` with its originating allocator still live. Propagate transport errors with zero owner.

Use `Request.text` exactly, including quote cooking and final LF. Trim only for compilation after preflight and lookup. Preserve the cache key of epoch, collision-free host identity, immutable generation, route, syntax, placement and exact bytes. Change generation for any policy, engine or font change. Never key by anchor. Retire old submissions before invalidation. Keep the existing one-flight cache and FIFO of 32 entries, 8 MiB per entry and 16 MiB total PNG. Larger valid results bypass retention.

| Syntax | Placement | Interpretation |
|---|---|---|
| Typst | Standalone | Document |
| Typst_Fragment | Block | Djot drawing or document fragment |
| Typst_Math | Block | Display equation |
| Latex | Standalone or Block | Document, text or bare formula |
| Latex_Math | Inline, Display or Block | Formula |

Leave `inline_math` nil for raster output including inline math. A separate host text callback may replace inline LaTeX only with nonblank UTF-8 up to 65,536 bytes. Never return pages on that route. Preserve surrounding text, style, link, label attributes and run order. Derive every page's zero-based line from the current request anchor and first-page alternative text from its visible fallback run, later pages empty. Successful Pages carry no reply text. Show failures as the caller's code run, retaining subsequent blocks.

## Admission and layout

Keep markup's document limits of 8 MiB source, depth 64, 131072 blocks, 524288 runs, 65536 requests and 32 MiB cooked. Leave bad index, first 64 requests, 65536 body bytes before trimming, blank rejection and fallback allocation to markup. Only its preflight yields Limited. Reject impossible placement pairs.

Parse to typed nodes with complete consumption, matching delimiters, bounded explicit stack and forward progress. Cap nesting at 64 including translated groups, nodes at 65536 and generated UTF-8 including wrapper at 1 MiB. Charge before appending. Accept bounded decimals of magnitude at most 4096 with field-specific units, positive dimensions and percentages up to 100. Reject overflow, unknown or duplicate arguments and invalid combinations. No expansion, repeated traversal of suffixes or user-controlled iteration.

* Admit literal paragraphs, structured headings, strong and emphasized spans, inline and display math, explicit page breaks and typed rect, square, circle, ellipse, line and polygon geometry. Admit fixed palette fills, bounded stroke and literal labels with validated size, weight and color. Resolve relative widths against a fixed content width. Bound vertex counts, compound extents, margins and cumulative auto-size work before launch.
* Translate LaTeX in Odin without macro expansion. Parse optional article wrapper and paired document delimiters, section and subsection, text emphasis, dollar and paired math delimiters, equation and starred equation. Recognize single-line bare math by parsed scripts or math commands. Map grouped operands, powers, subscripts, division, fractions, square roots, sums, integrals, common Greek, operators and escaped text symbols to the same typed vocabulary. Reject unsupported preambles, definitions, unknown commands and malformed groups.
* Emit exclusively from fixed templates, canonical numbers, enumerated symbols and escaped literal strings. No raw source splice, substring gate, arbitrary calls, imports, files, packages, evaluation, bindings, loops, user page rules or repeated content. Reject outside the grammar before spawning.

Match the historical 14 pt margin and 14 pt text. Use auto width for an absolute drawing fragment beginning with a shape and for a standalone display equation, otherwise 480 pt. Use auto height through 3000 translated body bytes and 60 lines, otherwise 720 pt. Exclude the wrapper and final empty line. Count explicit pages before launch. Guard auto geometry conservatively using bounded glyph advances and line heights for the fixed fonts, shape boxes and math extents. Reject unbounded estimates. Enforce 4096 pt per axis and 144 ppi, two pixels per point. Translation length and font coverage can differ from Rust.

## Process and result

Accept only a host-supplied absolute pinned compiler path. Directly spawn once with fixed argv for compile, PNG numbered output, `--ppi 144`, `-j 1`, `--ignore-system-fonts`, fixed creation timestamp and explicit root, package and package-cache paths. Use embedded fonts only. Create an exclusive private directory per invocation with empty package directories and only the generated input. Use it for cwd, home and temporary state. Replace the environment, close inherited descriptors, redirect standard streams to null and disable interaction. No PATH search, shell, user flags, other inputs or network resolution. The trusted compiler and closed grammar are assumptions, not an OS sandbox.

Use a monotonic deadline of at most 10 seconds. On timeout or abort, signal the child and its group, and poll for a reap for at most two seconds. The flight reports unresolved waits, and subsequent renders attempt to reap the PIDs still under its ownership. A parent lifeline kills the group if the parent exits. CPU and per-file output limits are set before entering confinement. Complete output has one declared total and every page from 1 through that total. The host can pass a session stop history, a compiler pin and a document budget. See [the Typst guard design](../../docs/migration/emaki-typst-guard.md). A page read that fails or finds an unlinked file, a listed page that disappears or changes size while it is read, and a directory listing that ends in an error, are scratch IO failures, not invalid output. Cleanup treats only ENOENT as absence: any other inspection failure fails cleanup. Close handles and remove only this invocation's tree on all paths. Surface cleanup failure and suppress publication. Cache invalidation cancels delivery, with no callback interrupt hook. The leader still completes bounded teardown.

| Event | Cache outcome | Visible result |
|---|---|---|
| Grammar or deterministic policy rejection | Reply with Rejected | Cached fallback |
| Definitive compiler rejection | Worker_Failed | Cached Rejected |
| Resource, launch, timeout, signal, wait, scratch I/O or provider allocation failure | Temporary | Unsupported for this flight, retry next call |
| Successful exit with corrupt or incomplete output | Reply with Invalid_Result | Cached invalid result fallback |
| Explicit cancellation | Cancelled | Failure.Cancelled, no admission |
| Fully validated set | Reply with Pages | Independent pages |

Direct rendering uses the corresponding visible statuses without cache transport. Preserve cache close, invalidation and result allocation errors. Never return provider Limited.

Require contiguous ordered filenames starting at one, regular private files without links, no extras and at least the explicit page count. Check file sizes before reading and exact EOF. Validate PNG signature, chunk lengths and order, CRCs, IHDR, supported color format, bounded inflate, checksums, row filters and terminal IEND without trailing data. Decode each page before commit. Compare fixed dimensions with layout and derive actual dimensions from IHDR. Reject any violation across the whole set.

Use checked unsigned 64-bit arithmetic before narrowing. Require 1..32 pages, each axis 1..8192 pixels, cumulative area at most 16000000 and cumulative encoded length at most 64 MiB. Guard addition by remaining capacity and multiplication by division before allocation. Stream one page's decode at a time, at most 64000000 RGBA bytes plus 8192 filter bytes. Cap total live provider allocation requests at 160 MiB including arenas, PNG storage and decoder workspace. Account for caller, cache and external process memory separately. Post-exit checks alone cannot bound compiler work or disk use. Require prelaunch bounds for generated pages and output volume before accepting the implementation.

## Acceptance evidence required

1. Copy exact original inputs from Rust `src/tests.rs` into private fixtures. Parse real documents and check direct, cold, joined and warm public consumer results. Test Test and Orbit/Gravity at line zero with one page each. Check the mixed Djot requests on lines 0, 2, 4, 8 and 13 with exact bodies, five rasters or four plus `The acceleration is formula.`, and untouched literal code at 17. Check quoted bodies, moved anchors, styled labels, ordinary Japanese structure, empty alt and asset discovery.
2. Independently decode real offscreen PNGs and compare every reported dimension. Require absolute blue rectangle and orange circle width 192, relative 50% rectangle page width 960, interior colors, background, margin and measured shape extents at 2 px/pt. Require fenced x squared width 1..300 and exact unclosed LaTeX at line 4. Require First and Second as two distinct ordered pages with correct metadata. Exercise height thresholds on both sides and real automatic pagination. Check translated math and text against independently authored expected expressions and rendered ink.
3. Preserve exact read, import, while, eval, broken rect, recursive newcommand and broken div with After at line 4. Require zero launches on parser rejection. Add escaped delimiters, literal metacharacters, nested calls, macro and file variants, wrong units, depth 64/65, numeric extremes and every budget at limit and one over. Reject signature-only, bad CRC, truncated, oversized, trailing, missing, linked and corrupt later pages atomically.
4. Exercise actual launch failure, nonzero exit, deadline kill and reap, cleanup and successful retry with the pinned compiler and controlled test faults. Distinguish injected events from real exits. Synchronize an attached duplicate, count one launch, test warm reuse, negative reuse, temporary retry, cancellation during work and generation isolation. Poison scratch, destroy document and cache, mutate one result and verify independent survivors. Sweep allocation failures, track peak, leaks, bad frees, child and descriptor counts and scratch residue.
5. Prove executable Lean admission equivalence, monotone cursor progress, bounded depth and emission, scale, area, scanline and aggregate page, byte and allocation folds with no wrap. Compare Lean-generated boundary vectors against production Odin helpers including zero and machine maxima. No proof holes. Keep existing proof contracts intact.
6. Model prepare, launch, wait, abort, reap, validate, discard, cleanup, publish and retry in Quint. Record init and each operation with all inputs. Check single child ownership, no double reap, no early or partial publication and retry after transient failure. Replay mandatory success and failure witnesses through the actual Odin transition function from a separate package. Compare phase, ownership, counts, totals, outcome and publication after every step using only inputs to drive execution. Require targeted failures for skipped reap, early commit, dropped aggregate charge, retained temporary failure and altered expected observable. Preserve minimized divergences under tests.
7. The coordinator owns `git diff --check HEAD` and `mise run --jobs 1 verify:typeset`. Require pinned isolated tooling, exact enumerated debug and speed test counts with no skips, tracking in both modes, external public import success and private import rejection, production dependency closure excluding tests, GUI and unrelated engines, complete logs and final exit statuses. Keep generated evidence under Raven isolation. No aggregate or parity changes.

## Implementation status

The implementation, tests, proofs, Quint model, replay package, consumer and `check.py` were written by the author without running commands. They were later verified separately: `mise run --jobs 1 verify:typeset` passed as recorded (152.54 seconds, compiler tests and ALL CHECKS PASSED), and an independent review accepted the provider. That run happened before `verify:typeset` was wired into `[tasks.test]`, so this integration makes no claim that the combined `mise run test` has passed.

Recorded gaps.

* A shape argument list may span lines and is re-emitted on one line. Labels and `#text` calls stay on one line.
* The PNG decoder accepts non-interlaced types 0, 2, 4 and 6 at 8 or 16 bits and type 3 at 1, 2, 4 or 8 bits, with tRNS alpha. A 16 bit sample keeps its high byte. Interlaced images and grayscale below 8 bits are refused as Unsupported.
* The prelaunch layout estimates are conservative bounds, so some documents that Typst could lay out are rejected.
* Post-exit checks cannot bound compiler work or disk use. The deadline, the closed grammar and the generated page and area bounds are the only controls. There is no operating system sandbox.
* The Lean theorems state the arithmetic contracts over unbounded naturals. That the Odin parser and driver call them as stated rests on the native tests, the exhaustive flight walk and the Quint replay.
* The Quint model and the production transition function share one author. The replay shows agreement, not independent derivation.
* `Retry` is enabled after a failed cleanup that left a scratch directory. The production driver never retries a flight and always removes the tree, so the model does not forbid it.
* Real compiler tests run on macOS only. Other targets compile failing process stubs.
* Typst font coverage and translation length can differ from the Rust implementation. No raster parity claim is made.

The recorded gaps above remain open. No parity with the Rust implementation is claimed.

## Changed by the full slice

The typed Typst grammar (`typst.odin`, `document.odin`) is unused by `render`. It is kept, with its tests, until a later slice deletes it.
The LaTeX translator admits only `article` as a document class. The symbol table holds 549 entries (the design says 551; the stated rule gives 549).

Test expectations that changed, because the behaviour changed:

* `process_test.odin`, `rejected_inputs_remain_visible_without_launching`: forbidden Typst now launches and is refused by the compiler with a
  reason; `#eval` now draws; LaTeX keeps "no launch".
* `process_test.odin`: the tampering case that removed page 2 is gone with `min_pages`. The page count of a Typst document is no longer
  estimated before the launch, so a page that disappears from the end of the listing is not detected. A gap in the numbering still is.
  The wrong-size case uses a LaTeX document, whose size is still checked exactly.
* `cache_test.odin`: a refused Typst document counts one launch instead of none.
* `document_raster_test.odin`: the native URL expectation is `https://example.org//path`; `- a` followed by `second`, `a /* b` and `// only`
  now give pages; `a/*x*/#read` is refused with `File_Access` after a launch.
* `multiline_test.odin`: a forbidden tail is refused with `File_Access` instead of never launching.
* `grammar_test.odin`: `/` in math is emitted as `\/` in two expectations; `\text{no}` moved from the rejected list to an expected body.
* `migration_test.odin`: `\/` in LaTeX expectations; quotes and dashes in Typst fragments are smart, as in Rust.
* Tests that need a running child use the built program `tests/stall` instead of a shell script, which the profile does not allow.
