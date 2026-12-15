# list_nav test review and evidence

## Status: UNVERIFIED for the current gate (see Retry 9 and Retry 7 below)

Newest passing evidence is `.raven/list-nav-run.8ftjuuu_` (89 stages, verdict
pass, 325.3 s), which predates the Retry 6 edits to `check.py` and
`compare/main.odin`. Newest failing evidence is `.raven/list-nav-run.xsnzs3a6`
(stages 000-089 ran, verdict fail at the `length-only-equality` control).

## Retry 9 (tester): `re.M` repair desk-checked; gate not re-run

- `.raven/list-nav-check.log` is run `xsnzs3a6`. Every stage passed except the
  summary parse in `mutant-length-only-equality-compare`. The mutant behaved as
  intended (exit 1, `compare: cases=21603 bad=940`, disagreement lines such as
  `a.13.9.-2323871452601507519.8 string=0 flags=-`). The harness rejected it
  because `first()` searched multi-line stderr for `^...$` without `re.M`.
- `check.py:604` now calls `re.search(pattern, text, re.M)`. Desk check:
  - the summary regex then matches the final `compare: cases=N bad=M` line;
  - the disagreement regex at lines 713-714 already used `re.M` and matches the
    logged format, giving `(flags, string)` = `("-", "0")` for
    `a.2.3.-.3`, the declared witness;
  - the other callers of `first()` use `^`/`$`-free or single-line patterns, so
    `re.M` does not loosen them.
- My `mise exec -- python3 -B odin/list_nav/check.py` call was refused for
  approval, so nothing was compiled or run by me. I changed no production file.
- Next action for the command node: run `mise exec -- python -B odin/list_nav/check.py`.
  Accept only `verdict: pass` from a run newer than the `re.M` edit with
  `mutant-length-only-equality-compare` at exit 1 and four `otool-*-tests-*`
  stages. If it fails again, read the failing stage log first.
- Non-blocking review notes are still open: raw UTF-8 in
  `composed_and_decomposed_by_escape`, a `leaks=0 bad_frees=0` check on sampled
  replay, an extra `res.row` check for `drop-matches-guard`, and the
  `--edition 2021` header comment.

## Retry 7 (tester): Retry 6 repairs desk-checked; gate not re-run

- `.raven/list-nav-check.log` (01:23:35) is run `8ftjuuu_`. It predates the
  01:28 edits that answer the two defects `review.md` found in that run, so it
  does not cover the current gate.
- My attempts to run `mise exec -- python -B odin/list_nav/check.py` were refused
  for approval. Nothing was compiled or executed by me, and I changed no
  production file.

Desk check (reading only):

1. `-keep-executable`, the missing-file check and the "exactly 4 test binaries"
   check agree: `stage_boundary` returns one binary per label (package,
   consumer) per mode (none, speed), and `main()` runs `otool_libs` on each.
2. `length-only-equality` uses the `driver_disagree` path. The driver's stderr
   lines (`... disagree for ID string=X flags=Y`, `rejected line:`,
   `cases=N bad=M`) match the harness regexes. `(flags, string)` is
   (expected, actual) because only the string procedure is mutated, which
   matches the witness `("a.2.3.-.3", "-", "0")`. Disagreed ids print no row and
   are excluded from the stdout parse.
3. Residual risks: the disagreement regex against real stderr, and `otool -L` on
   kept test executables. If either fails, read the failure rather than
   relaxing the check.

Next action for the command node: `mise run build:port-raven`, then
`mise exec -- python -B odin/list_nav/check.py`. Accept only `verdict: pass`
from a run newer than 01:28 whose stages include four `otool-*-tests-*` entries
and `mutant-length-only-equality-compare` with exit 1.

---

(Earlier status, kept for history: nothing was compiled, proved or executed.)

Every command in this session was refused for approval, including a plain
`odin version`. Only file reads and writes worked, so everything below comes
from reading the sources, not from running them. There is no passing log and no
manifest. The command node must run the gate. Treat a failure in the lines I
changed (listed below) as the first suspect, because those lines have never
been through a compiler.

## Retry 6 (tester): `up-maps-to-down` repair desk-checked; gate still not re-run

Newest real evidence: `.raven/list-nav-run.7j602k5v` (verdict fail, 356.8 s).
Stages 000-085 passed as expected, including Lean, Quint, replay and 11 of 12
mutants. It failed only at the harness precondition for `up-maps-to-down`
("mutated condition occurs 0 times"), not at a surviving mutant.

My attempts to run `mise run build:port-raven` and the gate were refused for
approval, so there is no new log or manifest. `.raven/list-nav-check.log` still
holds the failed 7j602k5v run.

Desk check (not a run): `od -c` on `list_nav.odin` lines 50-58 shows
`\t\tif key == .Up {\n\t\t\treturn .Up\n\t\t}\n`. The `old` string at
`check.py:670` is byte-identical to that, so the search should now find exactly one
occurrence. The mutant's `new` text, predicate (`pred_key({"up"}, False)`) and
witness (`k.up.0.0`, expected U, mutant D) are unchanged. I changed no production
code, proofs or drivers.

Still unverified: the verdict and manifest for the repaired text. Run
`mise run build:port-raven`, then `mise exec -- python -B odin/list_nav/check.py`,
and read the first failing stage.

## Retry 5 (tester): newest real evidence reaches stage 085; verdict still unverified

My own foreground attempts were refused for approval: the full
`mise exec -- python3 -B odin/list_nav/check.py` and an `ast.parse` syntax check
of `check.py`. No stage ran, and there is no new log or manifest.

Newest real evidence: `.raven/list-nav-run.avk3bgqq` (verdict fail, 406.6 s).
Stages 000-084 exited as expected, including every mutant before
`length-only-equality`. The failure was a harness expectation, not a surviving
mutant: `mutant-length-only-equality-compare` exited 1 where the harness required 0.

Desk checks of the Retry 5 repair, none of them run:

* `compare/main.odin:186-189` cross-checks `activation_target` against
  `activation_target_flags` on every `A` line. On a disagreement it prints
  `compare: string and flag procedures disagree for <id>` and rejects the line.
  The mutant changes only the string procedure (`query == shown_query` becomes a
  length comparison), so exit 1 is the expected kill.
* Log `stages/085-...log` already contains
  `string and flag procedures disagree for a.2.3.-.3` (lead query `lean`, shown
  `Lean`, same length, different bytes, selection absent, n = 3). The same log ends
  `cases=21603 bad=940`. The driver keeps going after a rejected line, so one run
  reports every disagreement, and the witness cannot be hidden by an early exit.
* `check.py` now allows exit 0 or 1 for this mutant and requires the witness line
  with `\b` after the id, so `a.2.3.-.3` cannot match `a.2.3.-.30`. Any other exit
  code, or a missing line, fails closed. The bare exit code is not trusted as the
  verdict.
* Weakness left in place: a driver crash that exits 1 *after* printing the witness
  would count as a kill. I did not strengthen this, because I cannot compile or run
  anything this round.

Remaining unverified: `up-maps-to-down`, the final verdict and the manifest. Read
the `FAIL:` line at the end of `.raven/list-nav-check.log` first. A `Fail` for
"expected 'string and flag procedures disagree...'" means the witness id changed.
I made no production, proof or test-source change.

## Retry 4 (tester): newest real evidence reaches stage 070; verdict still unverified

Both `mise exec -- python3 -B odin/list_nav/check.py` attempts were refused for
approval, so I ran no stage and there is no new log or manifest.

Newest real evidence: `.raven/list-nav-run.64bow6d3` (seed 20261216, verdict
fail, 318.2 s). Stages 000-070 exited as expected:

* everything from Retry 3 plus `lean-prove`, the olean build, Oracle, Quint runs
  1-5 and the sampled and directed replays in both `-o:none` and `-o:speed`;
* mutants whose controls behaved correctly: `skip-composition-guard` (replay
  exit 1, then `shrink`, baseline replay of the minimized trace exit 0, mutant
  replay exit 1), `enter-requires-unmodified`, `remove-plain-arrow-guard`,
  `remove-stale-high-repair`, `drop-matches-guard` (replay exit 1),
  `fallback-before-selection`, `drop-nonempty-guard` and
  `forward-without-last-clamp`. The compare-mode mutants finished with exit 0,
  which `check.py` reads as "detected", so confirm the verdict from the manifest
  and not from the exit codes alone.

The failure was a tool error, not a control result: `backward-without-zero-clamp`
used a two-tab `old` string that occurs 0 times. The implementer changed it to
the one-tab form.

What I verified by reading, with no tool run:

* `list_nav.odin` lines 94-96 are `\tif i == 0 {\n\t\treturn 0, true\n\t}\n`
  (checked with `od -c`). The new `old` string matches it, once.
* Every other mutant `old` string, including the seven not yet reached
  (`negative-index-is-selected`, `stale-selection-activates`,
  `empty-list-allowed`, `length-only-equality`, `up-maps-to-down`), occurs
  exactly once in `list_nav.odin` (`grep -c` returned 1 for each of the four
  I counted separately; the multi-line ones I matched against lines 41-59 and
  94-121 by eye).
* For `backward-without-zero-clamp` the mutant returns -1 for `cur == 0`,
  `n > 0`, backward, matching the predicate and witness `s.0.3.0` 0 -> -1. No
  other input reaches that branch, so a disagreement outside the predicate
  cannot occur.

Remaining unverified: the last five mutant controls, the final verdict and the
manifest. If one of them fails, read the `FAIL:` line at the end of
`.raven/list-nav-check.log` first. A "disagrees outside its predicate" message
means a predicate is too narrow, and an "occurs N times" message means a
pattern drifted. I strengthened nothing in this round, because I cannot compile
what I would add.

## Retry 3 (tester): partial real evidence, final stages still unverified

My own `mise exec -- python -B odin/list_nav/check.py` was refused for approval
again, so I ran nothing. The newest real evidence is gate run
`.raven/list-nav-run.rxmcncke` (seed 20261216, verdict fail, 177.8 s), which
postdates the four added tests and seven added mutants.

Passed in that run (exit 0, logs under `stages/`):

* tool versions, `odin-paths`, `deps-production`, `deps-consumer` (000-009);
* package tests, `-vet`, bad memory fatal: **13 tests, all successful** in both
  `-o:none` and `-o:speed` (010, 011);
* external consumer tests: **3 tests, all successful** in both modes (012, 013);
* compare and replay driver builds in both modes (014-017) and `odin-int-bits`;
* native compare: **`cases=22543 bad=0`** in both modes (019, 020);
* pinned commit and blob resolution (021, 022), `rustc-oracle` and the compiled
  Rust original: **`cases=12177`** (023, 024).

Failed: `lean-prove` (025), `act_fallback` at the second `split` ("no `if` left
to split"). The implementer replaced that proof with
`simp [activation, hn, hv]`. I desk-checked it: after unfolding, the guard
`true = true ∧ 0 < n` simplifies to true through `hn`, and `hv` is a negated
conjunction, which `simp` uses as `(0 ≤ sel s ∧ sel s < n) = False`, matching the
inner condition syntactically. I expect it to close, but I did not run it. I
re-read the other theorems for linter hits (unused binders, deprecated lemmas)
and found none, but the earlier run stopped at the first failing theorem's
file, so later errors remain possible.

Never executed, so unverified: `lean-olean` with `-DwarningAsError=true`,
`Oracle.lean` and its comparison, Quint run and invariant, replay and witness
counts, the fourteen mutant controls, and the minimized-trace replay. No
manifest with `verdict: pass` exists. No production file or other document was
changed by this node. The command node must rerun the gate and start from the
first failing stage, with the order of suspects in Retry 2 below still
applying (minus suspect 1 if `lean-prove` now passes).

## Retry 1 (tester)

`.raven/list-nav-check.log` now exists. The gate run `list-nav-run.dctp4zdf`
(seed 20261216) passed `version-odin` and failed `version-lean` (exit 1, an elan
shim with no default toolchain). The implementer changed `require_tools` in
`check.py` to resolve Lean through `mise which lean`, require 4.36.0, and put
that directory first on PATH. I re-read that change against the repo `mise.toml`
(`github:leanprover/lean4`, bins `lean` and `lake`) and found nothing wrong
with it. I could not run it, because `mise which lean`, `odin version` and
every other tool command were refused for approval again. Treat the fix as
unverified. Stages after `version-lean` (quint and rustc versions, Lean proofs,
native tests, replay, mutants) have still never run, so more failures may
appear. If `mise which lean` fails in the command node, Lean 4.36.0 is not
installed under mise (`mise install`).

## Retry 2 (tester): still unverified

Commands were refused for approval again (`mise exec -- python -B
odin/list_nav/check.py` and plain `odin version` both). No stage was run by me,
so there is no new log, manifest or timing. The last real evidence is
`.raven/list-nav-run.tydeydkb` (seed 20261216): stages 000-024 exit 0, then
`lean-prove` exit 1 (`step_none_iff` used the unknown tactic `by_contra`,
unused binder `hhi`, deprecated `if_pos`/`if_neg`). That run predates the four
added tests and seven added mutants, so none of those has ever executed.

What I did instead, by reading only (no file other than this one was changed):

* Checked the Lean repairs in `ListNav.lean` against the failure log. Each
  reported line (195, 227, 272, 281, 306-314) has been replaced. Binders that
  `omega` does not need were the only linter hits in the last run, and the new
  `have hn` in `act_bound` is used on its fallback branch.
* Read `Oracle.lean` (the next unexecuted stage). The case-line grammar matches
  the header comment, operands and results are range-checked against INT_BITS,
  and an empty or all-bad input exits 1. Found nothing wrong.
* Read the four added native tests against `list_nav.odin`. They type-check by
  inspection (implicit `int` to `Maybe(int)`, constant array indexing,
  `switch` with a default `case:`). The `é` bytes are as intended: line 300 is
  the 2-byte composed form, line 221 and line 308 pair composed with
  decomposed correctly, and `composed_and_decomposed_by_escape` asserts the
  lengths 2 and 3, so a wrong editor normalization fails loudly instead of
  passing vacuously.

First suspects when the gate is run, in order of likelihood:

1. `act_fallback` in `ListNav.lean`: after the inner `split`, the negative
   branch is `fallback ne = fallback ne` and is closed by `rfl`. If `split`
   already closes that goal, `· rfl` fails with "no goals". Fix by using
   `split <;> simp_all` or `by_cases` plus `simp [activation, ...]`.
2. `lean-olean` uses `-DwarningAsError=true`. Any linter warning in
   `ListNav.lean` fails this stage even if `raven lean prove` passed.
3. `lean --run Oracle.lean` needs `ListNav.olean` through `LEAN_PATH`; a missing
   olean looks like a Lean import error, not a proof error.
4. Quint: whether `quint run --out-itf` writes a trace when the invariant holds.
5. The seven added mutants: each must hit its pattern exactly once and
   disagree only inside its predicate. A pattern that does not match fails the
   gate (a tool error, never a green control), which is the intended behavior
   but would still need a fix to `check.py`.

Do not treat any item in this file as passing until a manifest with
`verdict: pass` exists.

## Reproduce

    mise run build:port-raven
    mise exec -- python -B odin/list_nav/check.py [--seed N]

Evidence goes to `.raven/list-nav-run.*` (`manifest.json`, `combined.log`, one
log per stage with argv, cwd, exit code and elapsed time). The manifest records
seed, tool versions, case counts, witness counts, mutant records and the final
verdict. Exit 0 means every stage and every mutant control passed. A tool error,
a timeout or a missing artifact is a `fail`, never a green control.

Run the native tests alone, for a quick signal:

    odin test odin/list_nav -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
    odin test odin/list_nav -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
    odin test odin/list_nav/consumer -vet -collection:emaki=odin -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true

Expected counts: 13 package tests (9 existing plus 4 added) and 3 consumer
tests. `check.py` derives the expected count from the number of `@(test)`
attributes, so adding tests needs no gate edit.

## What I added (no production file touched)

### `list_nav_test.odin`, four new tests

| Test | What it pins |
| --- | --- |
| `composed_and_decomposed_by_escape` | The two `é` entries of `QUERIES` look identical in an editor and I could not tell the bytes apart from the text. The test builds both forms with `\u` escapes (2 and 3 bytes), checks all four equality directions, and requires table entries 12 and 13 to be exactly that pair. |
| `step_properties` | n in 1..6, cur in -4..10. Unselected gives 0 forward and n-1 back, stale gives n-1 both ways, and in range moves by at most one, with edge stability stated as an iff. These are property statements, not a second clamp formula like `ref_step`. |
| `activation_properties` | Every eligibility, nonempty, selection and length combination. A row implies matches, n > 0, in range, and either the valid selection or row 0 for a nonempty query. No row implies `(0, false)` and one of the three denial reasons. |
| `key_properties` | Activate, Up, Down and Pass each stated as an iff over composing, modified and key. |

### `check.py`

* Two import-time assertions: `QUERIES` has 14 pairwise distinct entries, and
  entries 12 and 13 are exactly `c3 a9` and `65 cc 81` as a set. This guards the
  Rust, Lean and Odin comparison against a silent editor normalization that
  would make the composed and decomposed cases identical. A failure is an
  uncaught `AssertionError` before any evidence directory exists, which is
  fail-closed but leaves no manifest.
* Seven more mutants, bringing the total to fourteen. Each is one condition in a
  fresh copy of `list_nav.odin`, must occur exactly once, is detected through
  the compare driver, may only disagree on cases inside its predicate, and must
  reproduce a named witness.

| Mutant | Condition removed or changed | Witness (reference -> mutant) |
| --- | --- | --- |
| forward-without-last-clamp | `i == last` returns the last row | `s.2.3.1` 2 -> 3 |
| backward-without-zero-clamp | `i == 0` stays at row 0 | `s.0.3.0` 0 -> -1 |
| negative-index-is-selected | `i < 0` counts as unselected | `s.-2.3.1` 0 -> -1 |
| stale-selection-activates | `i < n` in the valid-selection test | `f.11.5.3` 0 -> 5 |
| empty-list-allowed | `n <= 0` in the eligibility guard | `f.11.-.0` none -> 0 |
| length-only-equality | `query == shown_query` | `a.2.3.-.3` none -> 0 (`lean` vs `Lean`) |
| up-maps-to-down | Up returns Down | `k.up.0.0` U -> D |

The first seven mutants did not cover step clamping at either end, negative
selections, stale selections at the activation step, the empty-list guard, byte
equality, or the Up/Down mapping. A bug in any of those would have passed the
gate's mutation controls, even though the baseline comparisons would have
caught it. The new mutants close that.

I checked by hand that each witness id exists in the generated case set
(`QUERIES` indices 2 and 3 are `lean` and `Lean`; selections cover -2..7 and
lengths -2..5), that each `old` string occurs once in `list_nav.odin`, and that
each predicate covers every case where the mutant differs from the reference.
A mutant that disagrees outside its predicate fails the run, so a predicate
that is too narrow shows up as an unintended failure and not as a pass.

## Desk review of what already existed

* `list_nav.odin` matches the design tables and the Lean definitions line by
  line. Each addition or subtraction sits behind a comparison, so none can
  overflow.
* `step_index(9, 3, up)` returns 2. That is the documented correction, and the
  tests and the Python reference agree with it. The Rust comparison excludes
  the cases where Rust's behaviour is undefined (`rust_defined`).
* `compare/main.odin` parses min(int) correctly, rejects malformed lines with a
  nonzero exit, and cross-checks the string and flag procedures against each
  other on every `A` case.
* `Oracle.lean` checks every operand and result against the target int width
  before printing it.
* `consumer_test.odin` runs every public call under an allocator that counts and
  refuses every request, in both `context.allocator` and
  `context.temp_allocator`, then expects zero attempts.

## Gaps I found and did not fix

1. **The Lean no-overflow theorem is weaker than its docstring.** `ListNav.lean`
   says the guards before each `n - 1`, `i + 1` and `i - 1` are exactly the
   branch conditions. The theorem `step_no_overflow` only shows that results
   stay inside any signed bounds under hypotheses `i < n - 1` and `0 < i`. It
   never states that those hypotheses are what the Odin branches check. The
   native min/max endpoint tests and the case comparison cover that link on
   tested inputs only. Proving it needs a machine-integer model of `step`, and I
   did not add Lean I could not compile.
2. **Proofs are about the Lean definitions, not the Odin text.** The package
   documents this itself. The Lean/Odin correspondence rests on the case
   comparison, which uses the small exhaustive domains, seeded wide samples and the large endpoints, not
   on an extraction. `raven-ir` could close that gap if it is wanted.
3. **No mutant exercises the Rust-undefined region.** That is correct, since
   Rust is not the oracle there. The Python reference, the Lean oracle and the
   native tests are.
4. **No NUL-truncating equality mutant.** `length-only-equality` catches
   `a\x00b` against `a\x00c` as well, but a mutant that compares only up to the
   first NUL would additionally need a case pair with equal prefixes before the
   NUL and different suffixes of different lengths. `a\x00b` / `a\x00c` have
   equal length, so only the length-based mutant is demonstrated. The native
   test `exact_bytes_and_flags` does cover "NUL suffix differs".
5. **`check.py` cannot be tested by running it here.** The assertions and the
   seven new mutant records are the highest-risk lines of this change.

## Risks to check first when the gate runs

1. Lean linter warnings turned into errors by `-DwarningAsError=true`
   (unused variable in theorem signatures).
2. `quint run --out-itf` may write no trace when the invariant holds. The gate
   treats a missing trace as a failure.
3. `-vet -vet-packages:main` on the `compare` and `replay` drivers.
4. Odin `é` escapes in the new test: these are valid Odin string
   escapes, but I did not compile them.
5. The new properties use `switch { case cur < 0: ... case: ... }`, with a bare
   `case:` as the default. That is valid Odin and was not compiled.
