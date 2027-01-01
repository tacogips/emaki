# odin/markup tests

## Verification

The [approved review](review.md) covers the final repairs. The independent
gate passed 77 commands, including 50 native tests in each build mode. Run `mise run verify:markup` from the project root.
Earlier retry notes describe the evidence available during implementation.

## Native tests (`odin test odin/markup`, both `-o:none -debug` and `-o:speed`)

Every Rust test of `6937479:crates/emaki-markup/src/tests.rs` has a hand-written independent
expectation (fixtures verbatim, expected records never derived by parsing the fixture):

| Rust test | Native test | Deferred to an engine |
|---|---|---|
| `djot_structure_anchors_and_styles` | `djot_structure_anchors_and_styles` | none |
| `standalone_typeset_pages` | `standalone_typeset_pages` | one raster per document |
| `rejected_inputs_remain_visible` | `rejected_inputs_remain_visible` (all five Typst inputs, recursive LaTeX `\newcommand`, closed div `#rect(`, missing and rejecting provider) | actual compiler rejection |
| `djot_embeds_and_literal_code` | `djot_embeds_and_literal_code` (five requests on lines 0,2,4,8,13; text substitution `The acceleration is formula.`) | four/five rasters |
| `fenced_math_has_compact_dimensions_and_unclosed_source_is_visible` | `fenced_math_and_unclosed_source_are_visible` | widths 1..300 |
| `images_without_alt_remain_visible` | `images_without_alt_remain_visible` | none |
| `explicit_page_break_is_preserved` | `explicit_page_break_is_preserved` (plus two ordered page fixtures through `render`) | actual pagination |
| `asset_discovery_skips_typeset_and_literal_content` | `asset_discovery_skips_typeset_and_literal_content` (Djot and Typst) | none |
| `embedded_drawing_uses_intrinsic_size_for_absolute_shapes` | `embedded_drawing_requests_keep_exact_source` | widths 192 and 960 |

Named groups from `design.md`:

* LinesAndMerges: `lines_empty_and_blank_documents`, `lines_crlf_soft_breaks_and_anchors`,
  `lines_breaks_escapes_and_literals`, `lines_merges_and_style_restoration`.
* Containers: `containers_headings_rules_and_empty_markers`,
  `containers_nested_ordered_lists_and_tasks`, `containers_tables`.
* OpaqueAndAssets: `opaque_language_aliases_for_fences_and_divs`,
  `opaque_closers_nesting_and_hidden_images`, `assets_follow_the_inline_grammar`.
* ReviewEdges: `media_split_forms_and_math_in_labels`, `invariants_hold_on_the_corpus`.
* ReviewRepairs (`review_test.odin`, all hand-counted, unverified):
  `quoted_typst_div_is_opaque_and_hides_images` (`> ::: typst` with a hidden image: one Typeset
  block, no target, request body span [14,36), cooked text without prefixes),
  `quoted_tilde_fence_is_inert_code`, `quoted_typst_fence_makes_a_request_without_prefixes` (raw
  span keeps the interior `> `, `Request.text` and the provider body do not),
  `quoted_region_ends_when_the_quote_drops` (unclosed quoted fence, then a visible image),
  `nested_quoted_unknown_div_is_one_code_block`,
  `quoted_opaque_regions_survive_every_allocation_failure`,
  `combined_nesting_is_bounded_by_the_depth_limit` (quote + brackets, list + brackets, quote +
  destination parentheses, quote + attribute braces, fences at depth 0/1/2, inert fence in a
  div, quoted nested divs; each boundary has an accepting and a rejecting side),
  `anchors_include_delimiters_next_to_a_split` (`[a](u)![](x)` {0,24}, `*a*![](x)` {0,3},
  `![](x)*bold*` {6,12}, `![](x)[label](u)` {6,16}, underscore and deletion pairs around media
  and display math), `split_forms_in_heading_list_and_quote_contexts` (display math in a list
  and a quote, image split in a quote and a list) and
  `ordered_marker_is_charged_before_allocation`.
* BoundsAndProgress (`bounds_test.odin`): `limits_are_validated_in_scan_order`,
  `output_budgets_are_exact`, `standalone_respects_budgets`, `invalid_utf8_is_rejected_everywhere`,
  `depth_boundaries`, `huge_delimiter_runs_are_linear`,
  `repeated_attribute_tails_commit_one_construct`, `work_scales_linearly_when_the_input_doubles`,
  `large_plain_text_allocates_geometrically`, `zero_length_and_nil_entry_points`,
  `every_parse_allocation_failure_is_reported_and_clean` (failing-allocator sweep).
* Renderer boundary (`render_test.odin`): `bad_index_fails_before_any_callback`,
  `routes_select_exactly_one_provider_procedure`, `caps_come_before_blank_checks`,
  `text_replies_are_validated`, `page_replies_are_validated`,
  `results_own_their_bytes_and_outlive_documents`, `every_render_allocation_failure_is_reported_and_clean`,
  `zero_allocation_paths_never_allocate`.

Compiler flags: `-vet`, `-define:ODIN_TEST_THREADS=1`, `ODIN_TEST_TRACK_MEMORY=true`,
`ODIN_TEST_FAIL_ON_BAD_MEMORY=true`. `check.py` requires `Finished N tests` with N equal to
the number of `@(test)` procedures it finds, so a skipped or missing test fails the gate.

## External consumer (`consumer/main.odin`, both modes)

Parses with the public API only, frees the source and checks heading, ordered targets,
retained source, run slices, `Provider` page ownership (the provider's temporary buffers are
freed before the result is read), invalid text from the typeset route, short PNG rejection,
bad index, no provider, zeroing `destroy`, nil and zero entry points (`source_text`, `blocks`,
`requests`, `image_targets`, `destroy`, `render`, `view`, `result_destroy`), quoted fence and
div regions (no hidden target, provider receives the body without quote prefixes), and that
`otool -L` lists only `/usr/lib/libSystem.B.dylib`. All work runs in `run_consumer` under a
`mem.tracking_allocator` installed as `context.allocator`; `main` restores the context, prints
`consumer: leaks=<n> bad_frees=<n>` and exits nonzero for either violation. `replay/main.odin` has
the same outer tracker and prints `replay: tracker leaks=<n> bad_frees=<n>`.

## Proofs and oracle

* `proofs/Verified.lean`: the theorems listed in its header; `check.py` runs
  `raven lean prove`, builds the olean with `-DwarningAsError=true`, prints `#print axioms`
  for every theorem and allows only `propext`, `Classical.choice`, `Quot.sound`.
* `proofs/Oracle.lean` prints `step` (6^4 grid plus signed-maximum cases), `budget`, `merge`,
  `lf`, `split`, `doc`, `roman`, `cont` and `attr` vectors from the audited definitions; `oracle/main.odin` compares
  each family with `step_width`, `admit`, `piece_merges`, `lf_count` and with the anchor of
  the last paragraph of a parsed document (ASCII, CRLF, Japanese and astral prefixes). Missing
  families, mismatches, malformed lines, leaks and bad frees exit nonzero.

## Quint and replay

* `markup.qnt`: 13 line fragments, modes outside/fence/div/inert fence, depth limit 2, 40
  lines. Invariant `safe`; reachability witnesses `no_*` (each expected violated);
  directed runs `visibleOrderTest`, `literalResumeTest`, `typedCloseTest` (the design example
  `::: typ`, `![](a)`, `:::`, `![](b)` with body [8,15) and Image b at byte 19 line 3),
  `unclosedTest`, `inlineEscapeTest`, `nestedLimitResetTest`, `inertFenceDepthTest` (an inert
  fence in a div is one more level: fine at one div, `depth` error at two), `saturationTest`.
* `check.py` runs `quint test` (Rust backend, seed 194, `Test$`), exactly 100 random traces of
  41 states with Raven `simulate`, replays directed, random and `tests/*.itf.json` traces
  through both optimization modes, checks per-run init/step totals against decoded ITF and
  enforces coverage: exposed and suppressed images, typed and untyped close, inline math,
  resets, depth rejection and all four modes in the directed set.

## Negative controls (`check.py`, after the positive baseline)

1. Oracle: one `lf` count incremented; both oracle builds must exit 1 naming `lf_count`.
2. ITF: first target flipped, first request line bumped, one image-A token replaced by prose
   with the expected state untouched, and one state's `m` field removed; both replay builds
   must exit 1 with a first line `<path> step <n> action <name> kind STATE_MISMATCH|DECODE`
   at the tampered step and the named field. The target failure is also shrunk with
   `raven quint shrink` to the exact failing prefix.
3. False theorem appended to a copy of `Verified.lean`; `raven lean prove` must fail at its
   line (baseline copy first passes).
4. `m.tg.length() == 0` conjoined to `safe` in a copy of the model; Quint must report a
   violation whose last state is the first with a target; that witness replays cleanly
   against the original production projection.
5. Leak: a clean test that parses and destroys passes; the same test without `destroy` must
   fail with a leak report naming `parse_then_leaky` and positive bytes, in both modes.

## Test-node review (static only; every command was refused for approval)

Nothing was compiled or run. `mise exec -- python -B odin/markup/check.py`, `odin check`
and even `python -c ast.parse` were all refused, so the gate edits below are also unverified
(including that `check.py` still parses). Status of every claim in this file remains
**unverified** until the command node's `check.py` run.

Gate changes made by this review (`check.py` only, production untouched):

* The oracle control now tampers one vector of **every** family (`step`, `budget`, `merge`,
  `lf`, `split`, `doc`), not only `lf`. Each build mode must exit 1, print
  `oracle: MISMATCH (<why>): <tampered line>` with the label for that family (`step_width`,
  `admit`, `piece_merges`, `lf_count`, `split total`, `anchor`) and report `bad=1`.
* `test_names` also counts `@(test)` attributes and fails if any is not recognized, so a test
  written on one line cannot silently drop out of the `Finished N tests` equality.
* Coverage lookups use `.get` so a missing counter fails with a gate message, not a traceback.

Static findings for the command node and the implementer (not fixed here):

1. (Fixed in Retry 11: both comments now say `step_width` covers the inline tokenizer's main
   loop only. The line scanner's progress still rests on `read_line`'s `next > pos`, checked by
   the native line tests, not by a theorem.) `markup.odin` and `proofs/Verified.lean` stated
   that `step_width` is used by the line scanner
   and the inline tokenizer for every advance. `grep` shows production calls it only from
   `inline.odin` (two sites). `scan.odin` advances through `read_line`'s `next` and the
   delimiter-row skip. The termination theorems therefore cover the inline tokenizer only. The
   line scanner's progress rests on `read_line` returning `next > pos` for `pos < n`, which is
   true by construction (`next` is `i + 1` or `n`) but has no proof or counter test beyond
   `stats.lines` in the linearity tests. Reword the comments or add a line-scanner theorem.
2. `lf_count` is used by production only for the typeset body line offset. All other anchor
   lines come from the running line index `no`, so `doc` oracle vectors are the only check of
   that correspondence; the Lean `lines` theorem does not describe `no`.
3. Likely unobserved gate dependencies (flagged earlier, still unverified): Raven `simulate`
   and `shrink` trace locations, Lean's error line format for the false theorem (the second
   condition requires `Verified.lean:<line>` verbatim), the `odin test` leak wording
   (`(\d+) bytes`), and `quint test --out-itf` accepting the `{test}` placeholder.
4. `-vet` shadowing/unused rules and Lean's `unusedVariables` linter under
   `-DwarningAsError=true` (unused `have hlen`/`hstep` in `run_reaches`) could fail the first
   real run; neither could be checked here.
5. `oracle/main.odin` indexes `fields[0]` for any non-empty line; a whitespace-only line would
   panic instead of reporting `malformed`. Harmless for generated vectors.

## Retry 1 (test node, environment failure)

The command node's gate (`.raven/markup-djot-check.log`) stopped in preflight: `lean --version`
resolved to the `/opt/homebrew/bin/lean` elan shim with no default toolchain, so the Lean
pinned in `mise.toml` is not installed. No Odin, Lean, Quint or replay stage ran, so every
status in this file is still **unverified**. This turn every `mise`/`lean` command was again
refused for approval, so nothing could be re-run. `check.py` preflight (line ~117) now reports
this with the `mise install` remedy and still fails closed.

To reproduce: `mise install`, `mise run build:port-raven`, then
`mise exec -- python -B odin/markup/check.py`. Later stages may reveal further failures.

## Retry 2 (test node, still unverified)

The implement node added `pin_mise_lean()` to `check.py` (prepends the `mise where
github:leanprover/lean4` bin directory to the gate PATH when `lean` is not already a mise copy).
This turn `mise where`, `ls` of the mise installs and compound shell commands were refused or
blocked (the sandbox only lists files under the checkout, and mise installs live outside it), so
the fix was **not run** and nothing in this file is verified. `.raven/markup-djot-check.log` still
ends at the Lean preflight failure from the elan shim. Two possible outcomes for the next real
run: Lean 4.36.0 is installed and `pin_mise_lean()` gets past preflight (later stages then run for
the first time), or it is not installed and `mise install` is needed first.

## Limits

Replay does not compare block text or run ranges, and the model has no lists, quotes, headings
or tables (including quoted opaque regions); those are native-test territory. Paragraph byte
starts are compared since Retry 11. Random coverage is sampled, not exhaustive. No TLC or
Apalache claim is made. Multi-line inline or display math inside a quote or list group keeps a
raw `body` span and `Request.text` that contain the container prefixes of continuation lines;
only opaque fences and divs inside quotes get cooked text.

## Test-node status after Retry 3 (unverified)

The test node's attempt to run `mise exec -- python -B odin/markup/check.py` was refused
for approval, so nothing was executed and there is no new log. Static review only:

* `depth_boundaries` now builds `"> " * n + "a"`; `>` only opens a quote before
  space/tab/EOL, so depth 63/64 parse and 65/5000 return `Depth_Limit`. Consistent with the
  scanner rule.
* `standalone_typeset_pages` padded case uses `len(padded)` (8 bytes); the inner run anchor
  `{3,6}` line 1 matches the `= A` position.
* The last observed log (`.raven/markup-djot-check.log`, 40 tests, 2 failed) predates these
  edits. Stages after the debug `odin test` (optimized run, Lean audit, Quint replay, external
  consumer, controls) have never been observed to pass.

Reproduce: `mise run build:port-raven`, then `mise exec -- python -B odin/markup/check.py`
from the repo root; the log path and manifest are printed at the end.

## Retry 4 (test node, unverified)

Last observed log (`.raven/markup-djot-check.log`): debug and optimized `odin test` 40/40,
consumer at both optimization levels with `otool -L` showing only `libSystem`, then
`raven lean prove` failed with four deprecation errors (`if_pos`/`if_neg`, lines 159 and 167).
The Retry 4 edit replaced them with `simp [..] <;> omega`. This turn `check.py` and
`raven lean prove` were again refused for approval, so nothing ran.

Static strengthening (`proofs/Verified.lean` only, no theorem statement changed): the
`simp [hn] <;> omega` step in `partition_split` could fail if `simp` normalizes `0 < count`
before `hn` applies. Both `partition_merge` and `partition_split` now use
`first | A | B | C` with fallbacks that avoid deprecated lemma names (`simp only [.., ↓reduceIte]`,
plain `simp`, and `split` plus `absurd`/`omega`). A failure in all alternatives still fails the
proof, so no soundness is lost. A grep finds no `sorry`, `axiom`, `native_decide`, `if_pos` or
`if_neg` in `proofs/`.

Still never observed: Lean audit and `#print axioms` check, Oracle comparison, Quint tests,
ITF replay, and all negative controls. Reproduce with `mise run build:port-raven`, then
`mise exec -- python -B odin/markup/check.py`; read the log path printed at the end.

## Retry 8 (test node, unverified)

Last observed log: Lean audit, debug and optimized `odin test`, Oracle comparison and both
replay builds passed; `raven quint check` then stopped at `QNT000` (`foldl` on a set, line 181).
The implementer's `fold` replacement is present in `markup.qnt`. This turn `raven quint check`
and `check.py` were refused for approval, so nothing ran.

Static review of `markup.qnt` for further typechecker errors: the other set/list operations
(`indices().forall/exists/fold`, list indexing, `append`, `concat`, `reps`, record spread) are
type-consistent, and the seven directed runs were re-traced by hand against `tlen`
(`typedCloseTest` body [8,15), Image b at byte 19 line 3; `literalResumeTest` image at byte 23
line 4; `inlineEscapeTest` request at byte 19 line 4 and image at byte 25 line 6). No
mismatch found. This is not a substitute for the typechecker.

`check.py` strengthening this turn (production untouched, unverified):

* False-theorem control must now also show a failed decision (`decide` / `false` / `failed`) and
  must not be an elaboration error (`unknown identifier|constant`, parse errors), so a typo in
  the control cannot pass as a rejected theorem.
* Leak control accepts `bytes`, `b` or binary-unit sizes and requires the word `leak`, so a
  different Odin wording does not fail a correct control, while a missing report still fails.
* Random traces must contain at least 90 distinct (op, input) sequences and at least 1000
  appends, so identical or reset-only traces are not a vacuous success.

Reproduce: `mise run build:port-raven`, then `mise exec -- python -B odin/markup/check.py`.

## Retry 10 (test node, unverified)

`mise exec -- python -B odin/markup/check.py` (plain, redirected and `||`-chained) was refused for
approval, so nothing was executed and there is no new log. Static review only.

Last observed log (`.raven/markup-djot-check.log`, run dir `.raven/markup-djot-8ivzmq2c`, 60 commands):
everything through the Lean audit, Odin tests, oracle, Quint, ITF replay and the target,
request-line and input-token controls passed. It failed only at the malformed-ITF control, where
the replay printed `step 0 action - kind DECODE` / `detail: Missing_Field: m (offset 0)`.

Checks made against the current `check.py` (no edits this turn):

* `expect_mismatch(..., "DECODE", detail="Missing_Field: m")` uses a prefix `re.search` on
  `^\s*detail: Missing_Field: m`, so the observed `(offset 0)` suffix is accepted, step bound 0
  accepts step 0, and the first-line regex `<path> step 0 action - kind DECODE$` matches the
  logged head. The failing control should now pass.
* False-theorem control: `stepWidth 0 1 1 1` is 1 (proposed width 1 fits), so
  `= 0 := by decide` is false and `decide` fails by evaluation. `Verified.lean` ends with a newline,
  so the appended theorem sits at line `count("\n") + 2`, matching `false_line`. The elaboration
  guard (`unknown identifier`, parse errors) does not match a plain false decision.
* Quint conjunction control: `  val safe = and {\n` occurs exactly once (line 233) and `m.tg` is a
  `List[int]`, so the injected `m.tg.length() == 0,` typechecks; a violating state is the first
  with a target, which `quint run --invariant=safe` stops on.
* Shrink control relies on `raven quint shrink` accepting `--runner`; this was inferred from the
  earlier simulate usage and is the least certain remaining step.

Never observed passing: shrink control, false-theorem control, Quint conjunction control, leak
control. Reproduce: `mise run build:port-raven`, then `mise exec -- python -B odin/markup/check.py`.

## Test-node status after Retry 11 (static review only, unverified)

`mise exec -- python -B odin/markup/check.py` needs approval in this session and was not
granted, so no gate ran and there is no new log. The last observed log
(`.raven/markup-djot-check.log`, 77 commands, `ALL CHECKS PASSED`) predates the Retry 11 edits;
it is evidence for the 40-test baseline only. Nothing from Retry 11 has been observed.

Checked by hand against production source, no edits made this turn:

* Test count: `@(test)` attributes are 10 (`review_test`) + 11 (`bounds_test`) + 20
  (`markup_test`) + 9 (`render_test`) = 50, matching the expected total the gate derives.
* `review_test.odin` byte offsets recounted: quoted typst div (12 + 24 + 5 = 41, body
  [14,36)), quoted tilde fence (6 + 18 + 5 = 29, run {8,24}), quoted typst fence (11 + 10 +
  4 + 5 = 30, raw body [13,25) = `#rect()\n> y\n`), dropped quote (region ends at 18), nested
  quote div (13 + 15 + 7 = 35). All agree with the comments and expectations.
* Combined-depth cases agree with the rules in `scan.odin`/`opaque.odin`: a fence needs
  `frames + qd + 1 <= depth`; in a div, `base + len(lens) + 1` is checked for an inert fence
  and for a nested div, so the lim 1/2 pairs for `::: a` + fence, `::: a`/`::: b` + fence and
  the quoted nested divs (lim 2 rejects, lim 3 accepts) are on the correct side.
* `inertFenceDepthTest` is listed in `check.py` and defined at `markup.qnt:360`; no `sorry`,
  `native_decide` or `axiom` in `proofs/`.

Remaining risks for the command node's first Retry 11 run: `-vet` unused/shadow findings in the
new tests (`before` and the `lim` proc literal), `expect_error`/`expect_ok` signatures taking
a `Limits` argument in `support_test.odin`, the exact-directory-set assertions in `check.py`,
and the new tracker lines the consumer and replay must print. Reproduce with
`mise run build:port-raven`, then `mise exec -- python -B odin/markup/check.py`.

## Added Djot constructs (awaiting independent review)

[Design](../../docs/migration/emaki-djot-constructs.md). `mise run verify:djot-constructs`
runs the current frozen differential and
[ten consumer tests](../../tests/djot_constructs/constructs_test.odin) in both
modes, then six mutation controls (renumber, last_definition,
definition_interrupts, heading_level, right_colon, autolink_scheme). The oracle
gained `roman` and `cont` vector families. Four existing assertions changed
because the Rust record contradicts them: defined references resolve, roman
letters and `(a)` open lists, `- x` then `b. y` is two items, and `|:-:|` is a
delimiter row. `^` joined the units of `huge_delimiter_runs_are_linear`.

Open: block starters on a footnote marker line, column alignment display, and no
layout draws the new flags yet.

## Raw inline, braced emphasis, attributes, divs and heading references (awaiting independent review)

[Design](../../docs/migration/emaki-djot-rest.md). `mise run verify:djot-rest`
runs the current frozen differential,
[nine consumer tests](../../tests/djot_rest/rest_test.odin) in the modes of
`scripts/check_modes.py`, the model [blocks.qnt](blocks.qnt) (seven directed
tests, six witnesses, 300 random traces) replayed by `blocks_replay`, and eight
mutation controls (raw_keeps_code, braced_plain_closer, invalid_set_accepted,
first_heading_wins, number_reused, delimiter_needs_dash, closer_ignores_length,
id_survives_blank). `verify:markup` gained the `attr` oracle family (the full
table of 12 states by 256 bytes) with its tamper control. Ten existing
assertions changed because the Rust record contradicts them; section 9 of the
design lists each.

## Rust test map with production paths

Markup tests live in `markup_test.odin`. Real compiler tests live in `odin/typeset/process_test.odin` (process) and `odin/typeset/migration_test.odin` (migration). `verify:markup` runs the first and `verify:typeset` runs the other two. `parse` and `image_targets` are in `odin/markup/markup.odin`, `render` in `odin/markup/render.odin`, and the compiler path starts at `odin/typeset/typeset.odin` `render` with `run.odin`.

| Rust test | Production path | Independent expected output | Executed test |
|---|---|---|---|
| `djot_structure_anchors_and_styles` | `parse`, `image_targets` | hand written blocks, styles, line 2 and `photo.png` | `djot_structure_anchors_and_styles` |
| `standalone_typeset_pages` | `parse`, typeset `render` | one 960 px raster each, pages of hand written Typst | process `original_standalone_typst_renders_one_page`, `original_standalone_latex_renders_one_page`, migration `historical_raster_examples_meet_the_original_raster_checks`, `historical_sources_match_hand_written_typst_pages` |
| `rejected_inputs_remain_visible` | `parse`, typeset `render` | original source as fallback text, no launch, `After` at line 4 | process `rejected_inputs_remain_visible_without_launching` |
| `djot_embeds_and_literal_code` | `parse`, `render`, host text route | five or four rasters, `formula`, literal `100pt` code at line 17 | `djot_embeds_and_literal_code`, process `original_mixed_djot_document_renders_five_rasters`, `inline_latex_can_be_replaced_by_a_host_text_route` |
| `fenced_math_has_compact_dimensions_and_unclosed_source_is_visible` | `parse`, typeset `render` | width 1 to 300 and unclosed source at line 4 | process `fenced_math_is_compact_and_unclosed_latex_stays_visible` |
| `images_without_alt_remain_visible` | `parse` | Image block with target `photo.png` | `images_without_alt_remain_visible` |
| `explicit_page_break_is_preserved` | typeset `render` | two distinct ordered pages | process `explicit_page_break_makes_two_distinct_ordered_pages` |
| `asset_discovery_skips_typeset_and_literal_content` | `image_targets` | only `real.png`, nothing for Typst | `asset_discovery_skips_typeset_and_literal_content` |
| `embedded_drawing_uses_intrinsic_size_for_absolute_shapes` | typeset `render` | widths 192 and 960 with shape boxes and colors | process `absolute_drawing_is_cropped_with_the_historical_margins`, `relative_drawing_uses_the_fixed_page_width` |

`render` returns the inline text reply and the host composes it into the paragraph. Rust `parse_with_inline_math` composed it inside the parser. The test helper `substituted` performs that step for the markup test.

The migration tests hand the pinned compiler a document written in the test with the Rust wrapper header, bypassing the Odin translator, and compare decoded size and pixels with the translated page. Typst bodies are the Rust sources. LaTeX bodies are authored Typst equivalents, not MiTeX output. No Rust pixels or PNG bytes were measured, and no pixel identity with Rust is claimed.

## Integrated typeset mapping

The pinned Typst provider tests in `odin/typeset/process_test.odin` parse the original fixtures under `tests/typeset/fixtures` with this package and render them with the real compiler. They check requests on lines 0, 2, 4, 8 and 13, decoded page dimensions, pixel colors, fallback text and zero launches for rejected input. They need the compiler named in the typeset check configuration. The [review](review.md) records an independent approval of the process and cache tests. No review covers `migration_test.odin` yet.


## Sign runs and less common lines

[The consumer cases](../../tests/markup_rest/rest_test.odin) pin cooked text
and source anchors for individual delimiters in a run, quote continuation,
block starts on list marker lines, div classes, and raw reference labels.
They also check work, depth, allocation failure and scanner termination on
4,096 seeded short inputs with and without a trailing LF. The debug run
passed nine markup tests, six typeset tests and all four mutation controls.
The expanded Rust differential passed 393 strict cases and 21 declared
divergences. The block model replay passed seven directed traces and 300
seeded random traces, and its two replay mutation controls diverged as expected.

`mise run verify:last-markup` runs [its consumer tests](../../tests/last_markup/last_test.odin):
deletions, quotes, dash and dot source positions, labels with brackets, captions, repeated delimiter lines, work,
depth, allocation failure and 6,000 seeded inputs with and without a final LF. It
compares 656 strict cases and 31 declared divergences with Rust, renders the figure
and table documents and requires nine mutation controls to fail.


## Pipe tables and editor geometry

`verify:pipe-tables` exercises limits, delimiter recognition, escapes and source mapping. The Lean oracle in `verify:markup` compares production cuts with the proved splitter.
