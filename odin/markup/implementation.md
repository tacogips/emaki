# odin/markup implementation

Pure Odin Djot structured-preview and image-asset-discovery layer, implementing
`design.md` as approved in `design-review.md`.

## Verification

The [approved review](review.md) covers the final repairs. The independent
gate passed 77 commands, including 50 native tests in each build mode. Run `mise run verify:markup` from the project root.
Earlier retry notes describe the evidence available during implementation.

## Files

| File | Role |
|---|---|
| `markup.odin` | public types, limits, contract helpers (`step_width`, `admit`, `piece_merges`, `lf_count`), `parse`, accessors, `destroy` |
| `scan.odin` | line reader, container frames (quote, list), line classification, group flushing |
| `opaque.odin` | fences and colon divs (inert interiors, depth-bounded div stack, unclosed region = Code to EOF) |
| `inline.odin` | pass A: tokenizer with a single delimiter stack; the main loop advances through `step_width` |
| `emit.odin` | pass B: runs, Image/Typeset/Code/Rule blocks, math requests, attribute handling |
| `render.odin` | typed renderer boundary: `Provider`, `render`, `view`, `result_destroy`; no engine |
| `*_test.odin` | independent tests (see `tests.md`) |
| `consumer/main.odin` | external consumer using only the public package |
| `oracle/main.odin` | compares Lean-generated vectors with the production helpers and public anchors |
| `replay/main.odin` | strict typed replay of ITF traces against `parse` |
| `proofs/Verified.lean`, `proofs/Oracle.lean` | theorems and vector generator |
| `markup.qnt` | Quint model, directed tests and reachability witnesses |
| `check.py` | the gate, controls included |

## Behavior summary

* `parse(source, allocator, format, limits)` validates limits, size and UTF-8 first, copies
  the source and returns a `Document` owner (stored allocator, borrowed views, zeroing
  `destroy`). Parsing is linear: scan work is observable through `stats` and tested by
  doubling hostile inputs.
* Blocks: Heading, Paragraph, Quote, List_Item, Code, Rule, Image, Typeset. Anchors are byte
  intervals on scalar boundaries plus the zero-based line (LF count before `lo`).
* Typst/LaTeX fenced regions and colon divs with the info words `typst`, `typ`, `typst-math`,
  `latex`, `tex`, `latex-math` become Typeset blocks with a request; other fences and divs
  are Code. Interiors are opaque, so hidden images are never targets. An unclosed region is a
  single Code block to the end of input.
* Inline math becomes a request-owning run; display math splits the paragraph around a
  Typeset block. `Format.Typst` and `Format.Latex` produce one standalone Typeset block.
* `render` validates caps, blank body, route (inline math through `inline_math` when set,
  otherwise `typeset`) and the reply. Text is valid only from the inline route, pages only
  from the typeset route (count, dimensions, pixel and PNG byte budgets, PNG signature).
  Invalid replies yield `Invalid_Result` with an owned fallback copy. No engine is included;
  actual Typst/LaTeX compilation, rasterization and page sizing are deferred.

## Differences from the Rust crate (`6937479`)

* No rasterization, font, layout or GUI: every assertion about PNG output, widths (192, 960,
  1..300 px), page counts or pixel content is deferred to engine integration.
* Djot is parsed by a bounded linear scanner, not a full Djot implementation: unsupported
  constructs degrade to literal text rather than failing. Footnote bodies and reference
  definitions are suppressed or literal as documented in `design.md`.
* Errors are an enum with caller-visible limits; the Rust crate reported strings.
* Image targets are exposed as an ordered list (`image_targets`) with the same parse as the
  blocks, so discovery cannot disagree with the preview.

## Proof and model scope

* `Verified.lean` proves arithmetic and sequence decisions only (advance strictness and
  bounds, termination of iterated advances, subtraction-first budget admission and
  no-wrap at the signed maximum, merge/split interval bookkeeping, LF-prefix line numbers).
  It does not prove UTF-8 validation, token recognition, allocator behavior or machine
  integers beyond the stated bound.
* `markup.qnt` models a finite alphabet of 13 line fragments (see its header) over modes
  outside / fence / div / inert fence, with production depth limit 2 and a 40-line cap, and
  projects the EOF view after each append. Joined prose lines, headings, quotes, lists,
  tables and inline styling are intentionally outside the model (native tests cover them).
* `replay/main.odin` compares: error, byte and line counters, block kind, line and byte start
  of every block (paragraphs included: a paragraph anchor starts at the group's first
  contributing byte, which is the line start for every fragment of the model), request syntax,
  placement, line, anchor start and body span, target order, plus image-block/target
  agreement. It does not compare exact block text, run ranges, quotes or `Request.text`; the
  native tests do. The "controlled suffix
  probe" variant of open-mode observation was not implemented: mode is a model-private
  value, checked only through its visible consequences.

## Known risks and open items

* Everything under "Verification status".
* `check.py` assumes `.raven/raven quint simulate` writes `*.itf.json` below
  `<cwd>/.raven`, that `raven quint shrink` accepts absolute paths, and that Lean prints
  `Verified.lean:<line>` for the appended false theorem. Adjust if the tools differ.
* The leak control matches `parse_then_leaky` and a positive byte count in the tracking
  allocator report of `odin test`; the exact wording was not observed.
* A tracked `tests/` directory of minimized regressions does not exist yet; `check.py`
  replays `odin/markup/tests/*.itf.json` when present.
* `.raven/markup-scratch/offsets.py` is a stray unused scratch file under `.raven`.

## Retry 1 (verify failure on `lean --version`)

`.raven/markup-djot-check.log` stopped in preflight, before any parser, proof or model
command ran: `mise exec -- lean` resolved to the `/opt/homebrew/bin/lean` elan shim ("no
default toolchain configured"). That is an environment fault, not a defect in
odin/markup: the pinned `github:leanprover/lean4` 4.36.0 from `mise.toml` is not installed
in the command node's mise. The package sources, proofs, model and tests were not changed.

Change: `check.py` preflight now runs `lean --version` itself, and on failure names the
resolved binary and the remedy (`mise install`, not elan/brew); it also warns when lean is
not a mise copy. It still fails closed; nothing is skipped.

Verification status: **unverified**. My own shell commands (`mise exec`, `mise ls`) were
refused in this turn, so no gate, Odin test, Lean audit or Quint replay was run after this
change. The next run must be `mise install` (needs the network, so outside this task) and
then `mise exec -- python -B odin/markup/check.py`. Other failures may surface once the
gate gets past preflight; none has been observed yet.

## Retry 2 (same Lean failure, second verify attempt)

The second verify attempt failed identically (log `.raven/markup-djot-check.log`, manifest
status FAILED after two commands: `odin version`, `quint --version`). Still preflight only.

Change: `check.py` gained `pin_mise_lean()`, called first in `preflight()`. If `lean` on PATH is
not under a `/mise/` directory, it asks `mise where github:leanprover/lean4` and prepends that
install's `bin` to the gate's PATH, so a stale elan/brew shim ahead of the pinned copy no
longer wins. If the pinned Lean is not installed, nothing is prepended and the preflight still
fails closed with the `mise install` remedy. No other file was changed.

Verification status: **unverified**. Bash was refused again for every command I tried
(`mise where`, `mise exec -- which lean`, listing the mise installs), so I could not tell
whether 4.36.0 is installed, and the edit has not been run. If it is not installed, this
retry will fail the same way and `mise install` (network) is required, which is outside this
task. Parser, proofs, model and tests remain unrun.

## Retry 3 (verify reached `odin test`; 2 of 40 tests failed)

The gate now got through every check/vet/dependency command and failed only at the
debug `odin test` run (`.raven/markup-djot-check.log`). Both failures were wrong
test expectations, not parser defects:

* `bounds_test.odin depth_boundaries`: the quote-depth source was `">" * n + " a"`.
  A `>` only opens a quote when followed by space, tab or end of line, so
  `>>>> a` is a plain paragraph (depth 0). The source is now `"> " * n + "a"`,
  which exercises depths 63/64 (accepted) and 65/5000 (`Depth_Limit`).
* `markup_test.odin standalone_typeset_pages`: the padded Typst input
  `"  \n= A\n\n"` is 8 bytes, not 9. Expectations now use `len(padded)`, so the
  anchor and request body must cover the whole input.

No parser, proof, model or gate code changed. Verification status: **unverified**
by me: my shell commands (`mise exec ... check.py`) were refused for this turn. The
command node must rerun `mise exec -- python -B odin/markup/check.py`. The
optimized (`-o:speed`) test run, Lean audit, Quint replay and external consumer
stages come after `odin test` in the gate and have not yet been observed to pass.

## Retry 4 (verify reached the Lean audit)

Everything before the Lean stage passed in `.raven/markup-djot-check.log`: debug and
optimized `odin test` (40 of 40 each), and the consumer at `-o:none` and `-o:speed`,
with `otool -L` showing only `libSystem`. The one failure was
`raven lean prove odin/markup/proofs/Verified.lean`: `if_pos` and `if_neg` are
deprecated in the pinned Lean and the deprecation is an error (lines 159 and 167,
in `partition_merge` and `partition_split`).

Fix: both proofs now run `simp [hcond] <;> omega` and `simp [hn] <;> omega`. These
use no lemma names, and `<;>` still works if `simp` closes the goal itself.
No statement, parser, model or gate code changed.

Verification status: **unverified** by me. The shell refused `raven lean prove` and
`mise exec -- python -B odin/markup/check.py` this turn. The command node must rerun
the gate. The Oracle comparison, Quint replay, and the tamper and failure controls
come after this point and have not been seen to pass. Other Lean proofs may carry
the same kind of deprecation or tactic failure that only appears once Lean reaches
them.

## Retry 5 (gate reached the Oracle vector check)

The log `.raven/markup-djot-check.log` showed every earlier stage passing (Odin debug and
optimized tests, Lean prove and axiom audit, Oracle generation) and then
`GATE FAILED: duplicate oracle vectors`. The cause: the directed `budget` list in
`proofs/Oracle.lean` repeated `budget 0 0 0 1` and `budget 0 0 1 0`, which the 6x6x6 grid
already emits. I removed those two directed entries (`(0, 0, 0)`, `(0, 0, 1)`). No other
vector family overlaps its grid, and the duplicate check in `check.py` was left as is,
so it still rejects any repeated vector. The two cases remain covered by the grid.

Verification status: **unverified** by me. The shell refused `mise exec -- python -B
odin/markup/check.py`, so the gate was not rerun after this edit. The failure was
identified from the log and the edit is confined to `Oracle.lean`. Stages after the
oracle comparison (Quint/ITF replay, consumer, failure controls) have not yet been
reached in any run, so they are also unverified.

## Retry 7: Quint built-in name clash

The previous gate run (`.raven/markup-djot-check.log`) passed the Lean audit, the Odin
debug and optimized tests, Oracle generation and comparison (`oracle: step=1305
budget=222 merge=32 lf=11 split=5 doc=9 bad=0`, in both `-o:none` and `-o:speed`) and
the replay build. It then failed at `raven quint check odin/markup/markup.qnt` with
`QNT101: Built-in name 'enabled' is redefined`. I renamed `enabled` to `can_step` in
`markup.qnt` (the definition, its use in `step`, and the saturation test). The other
definition names in the file were checked against Quint built-ins and none clash. The
model's logic and the design are unchanged.

Verification status: **unverified** by me. The shell refused `raven quint check`, so
the model was not re-parsed after this edit. The Quint typecheck, simulation, ITF replay,
consumer and failure controls have not yet been reached in any run.

## Retry 8: Quint set fold

The latest gate run (`.raven/markup-djot-check.log`) again passed Lean, Odin debug and
optimized tests, Oracle generation and comparison (`oracle: step=1305 budget=222
merge=32 lf=11 split=5 doc=9 bad=0`) and the replay build. The rename from Retry 7 got
past parsing, and `raven quint check odin/markup/markup.qnt` then failed in the
typechecker with `QNT000: Couldn't unify list and set` at `markup.qnt:181`.
`m.blocks.indices()` is a `Set[int]`, and `foldl` only exists for lists. I changed
`image_count` to use `.fold(0, (a, i) => ...)`. Counting is order-independent, so the
value is the same. No other `foldl` occurs in the model (checked by grep). Nothing else
in the model or the design changed.

Verification status: **unverified** by me. The shell refused `raven quint typecheck` and
`mise exec -- python -B odin/markup/check.py`, so the model was not re-checked after this
edit. Other typing errors could still follow in `markup.qnt`, since the typechecker
reports only the first. The simulation, ITF replay, consumer and failure controls have
not yet been reached in any run and remain unverified.

## Retry 9: control harness bug

The latest gate run (`.raven/markup-djot-check.log`) got through the Lean, Odin,
oracle, Quint typecheck, simulation, ITF replay and all witness runs, then crashed in
`controls()` at `check.py:456`. `run()` starts subprocesses with `stderr=subprocess.STDOUT`,
so `proc.stderr` is `None` and `proc.stderr + proc.stdout` raised `TypeError`. The oracle
did print the expected `oracle: MISMATCH (step_width): step 0 0 0 0 1` and `bad=1`.
I changed the check to read `proc.stdout` only. `check.py` has no other `.stderr` use
(checked by grep). No parser, proof or model code changed.

Verification status: **unverified** by me. The shell refused
`mise exec -- python -B odin/markup/check.py` (it asks for approval on the command), so
the controls stage, which includes the remaining ITF target, request line, input token and
malformed-decode controls, has not yet run past the first oracle control.

Retry 10 repair (`check.py`): a later run (`.raven/markup-djot-check.log`) passed
everything up to the last control and failed only on the malformed-decode control. The
control deletes `m` from the final ITF state; the replay decoder parses the whole file
before replaying, so the first diagnostic is `<path> step 0 action - kind DECODE` with
`detail: Missing_Field: m`. The gate wrongly demanded a DECODE at step >= 9. The control now
calls `expect_mismatch(..., 0, "DECODE", detail="Missing_Field: m")`, which still requires
the kind `DECODE`, exit 1, and the named missing field, so a swallowed or different
failure is still rejected. The three STATE_MISMATCH controls keep their step lower bounds.
No parser, proof or model code changed.

Verification status after retry 10: **unverified** by me. The shell refused
`mise exec -- python -B odin/markup/check.py` (approval required), so the repaired gate
has not been re-run, and `.raven/markup-djot-check.log` still holds the previous failure.

## Retry 11: review repairs (`review.md`, four blocking findings)

Starting point: the gate log passed 77 commands on the previous revision, and the review
asked for changes. All edits are under `odin/markup/`. **Nothing below was compiled or run**
(every command was refused), so the command node must run
`mise exec -- python -B odin/markup/check.py` and expect to fix compile, `-vet` or hand-counted
offset slips.

1. **Opaque regions inside quotes** (`scan.odin`, `opaque.odin`, `emit.odin`). `process_line`
   no longer skips `opaque_opener` when `qd > 0`. `run_opaque` takes `qd`, strips exactly `qd`
   quote prefixes from every interior line (`strip_quotes`, `body_line`), matches closers on the
   stripped line and ends the region unclosed when a line carries fewer prefixes. An unclosed
   region that ends at a quote drop is a Code block from the opener through the last
   consumed payload byte; scanning resumes at the dropping line. Block and request anchors of a
   quoted region start at the first quote prefix. The cooked text (prefixes removed) is built in
   a scratch buffer: Code/fallback text is copied into the block, and the request body is kept as
   the new `Request.text` (a view into document-owned chunks; for unquoted requests it is
   `source[body]`). `Request.body` stays the raw source span, from the first interior line's
   content to the closer line start. `render` hands `Request.text` to the provider. The quoted
   body copy is bounded by the source size and is not charged to `cooked_bytes`. Blocks carry
   `quote_depth`.
2. **Combined nesting depth** (`scan.odin`, `inline.odin`, `opaque.odin`). Every group records
   `cdepth` (open list frames plus quote prefixes at creation). The tokenizer rejects a pending
   bracket, star, underscore or deletion opener when `cdepth + len(stk) >= limits.depth`, and a
   destination parenthesis or attribute brace when `cdepth + len(stk) + local > limits.depth`.
   A fence or div opener needs `frames + qd + 1 <= depth`; nested divs add `len(lens)`, and an
   inert fence inside a div counts as one more level. `markup.qnt` models the last rule
   (`adv_div`: an inert fence at div depth 2 fails) and has a new directed test
   `inertFenceDepthTest`; `check.py` lists it.
3. **Block anchors around splits** (`emit.odin`). Matched link and style delimiters now call
   `touch_open` (sets `lo` and `line` of a resumed block) and `touch_close` (extends `hi` of a
   block that already has content), so `[a](u)![](x)`, `*a*![](x)`, `![](x)*bold*` and
   `![](x)[label](u)` anchor their delimiters.
4. **Checks and documentation.**
   * `consumer/main.odin` installs `mem.tracking_allocator` as `context.allocator`, runs all work
     in `run_consumer`, restores the context, prints `consumer: leaks=0 bad_frees=0`, exits
     nonzero on either violation, and checks nil and zero entry points (`source_text`, `blocks`,
     `requests`, `image_targets`, `destroy`, `render`, `view`, `result_destroy`) plus quoted
     regions end to end including the cooked body the provider receives.
   * `replay/main.odin` has the same outer tracker (`replay: tracker leaks=0 bad_frees=0`) and no
     longer skips `at.bytes.lo` for paragraphs.
   * `review_test.odin` adds ten tests: quoted typst div, tilde fence, typst fence (cooked body
     and provider), quote drop, nested quoted unknown div, allocation-failure sweep, combined
     depth boundaries, anchors next to splits, display-math and image splits in heading, list
     and quote, and charge-before-allocation for ordered markers.
   * `check.py`: `deps()` asserts the exact local directory sets of all four audited packages;
     `odin build` no longer receives `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY`.
   * `start_item` charges the ordered marker length before copying it.
   * The claim that `step_width` drives the line scanner was removed from `markup.odin` and
     `proofs/Verified.lean`: it governs the inline tokenizer's main loop; the line scanner
     advances by whole lines and runs (read_line, run_of) and is covered by the native
     progress and line tests, not by the theorem.

Remaining limitations: multi-line inline or display math inside a quote or list group keeps a raw
source `body` and `Request.text` that include the container prefixes of continuation lines; only
opaque fences and divs get cooked quote text. The Quint model has no quotes, so quoted regions are
checked only by native tests and the consumer. Block text is not compared by the replay.


## Pipe tables and editor geometry

`pipe_table.odin` preflights limits and counts output before allocating its exact slabs. `pipe_cut` handles backslash parity in one loop. `pipe_source_at` maps cooked offsets through the run intervals. The returned owner releases every slab through `pipe_table_destroy`.
