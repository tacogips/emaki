# list_nav implementation

Implements the approved `design.md` (review: `design-review.md`, approved). All
new files are under `odin/list_nav/`; no sibling was changed and nothing was
written to git.

## Verification status: UNVERIFIED

Every shell command that compiles or runs something was refused in this
session (`odin version`, `python3 -c ...`, `mise exec`, `lean`, `quint`). Only
`ls`, `cat` and file reads and writes ran. **Nothing below has been compiled,
proved, replayed or executed.** The files were desk-checked against the Odin,
Lean 4, Quint and Raven APIs in the repository, not against their compilers.
The command node must run the gate and treat any failure as the first thing
to repair:

    mise run build:port-raven
    mise exec -- python -B odin/list_nav/check.py

### Retry 1 (from `.raven/list-nav-check.log`)

The gate failed at stage `version-lean`: `lean --version` hit an elan shim
("no default toolchain configured"), exit 1. Odin and the Raven build were fine.
Repair: `check.py` now resolves Lean with `mise which lean`, requires pinned
4.36.0, and prepends that directory to the PATH used by every stage (including
`raven lean prove`). It fails closed if mise returns no executable. In this
retry my shell commands were again refused, so the fix is **unverified**; later
stages have not yet been reached by any run and may expose further failures.

### Retry 2 (from `.raven/list-nav-check.log`, run `list-nav-run.tydeydkb`)

Stages 000-024 passed (Odin tests in none and speed, consumer, compare and
replay builds, int-bits, native compare, git commit and blob, rustc oracle,
Rust oracle). It failed at `lean-prove` (exit 1) on `ListNav.lean` only:

- `by_contra` is an unknown tactic here: `step_none_iff` now uses
  `by_cases hn : n ≤ 0`.
- Unused binder `hhi` (linter errors are fatal): renamed `_hhi`.
- `if_pos`/`if_neg` are deprecated (errors): `act_valid`, `act_fallback` and
  `act_bound` now use `split` and explicit contradictions, with no lemma names
  to go stale.

No statement was changed, only proof scripts. My own `raven lean prove`
invocations were refused, so this repair is **unverified**; stages after
`lean-prove` (olean build, Oracle, Quint, replay, mutants) have not run yet and
may expose further failures.

### Retry 3 (from `.raven/list-nav-check.log`, run `list-nav-run.rxmcncke`)

Stages 000-024 passed again; `lean-prove` still failed. Line 286 of
`ListNav.lean`: in `act_fallback` the second `split` found no `if` left (the
first `split` had already resolved the inner condition using `hv`), leaving
`fallback ne = fallback ne`. Repair: the proof is now
`simp [activation, hn, hv]`; the statement is unchanged and no other theorem
was touched (only that one error was reported). My `raven lean prove` and
`check.py` invocations were refused, so this is **unverified**. Stages after
`lean-prove` have still not run and may expose further failures.

### Retry 4 (from `.raven/list-nav-check.log`, run `list-nav-run.64bow6d3`)

Stages 000-070 passed, including `lean-prove`, `lean-oracle`, all Quint stages,
directed and sampled replay, and the first eight mutants (killed for the
intended reasons). The gate failed closed at mutant
`backward-without-zero-clamp`: its `old` text had two leading tabs, but
`if i == 0 {` in `step_index` sits at one tab, so the text matched 0 times
(`expected exactly once`). Repair: `check.py` now uses the one-tab text for both
`old` and `new`. No package source, proof or driver changed. The mutant's
predicate and witness (`s.0.3.0`, expected 0, mutant -1) were not touched. This
was a harness defect, not a design defect. The mutants after it
(`negative-index-is-selected` through `up-maps-to-down`) and the final
verdict have not run yet. My own `check.py` invocations were refused, so this
repair is **unverified**. The command node must re-run the gate.

### Retry 5 (from `.raven/list-nav-check.log`, run `list-nav-run.7j602k5v`)

Every stage through mutant `length-only-equality` passed (000-085), including
Lean, Quint, directed and sampled replay and the intended-reason kills. The
gate failed closed at the last mutant, `up-maps-to-down`: its `old` text used
three leading tabs, but in `list_key` the `if key == .Up {` block sits at two
tabs (inside `case .Up, .Down:`), so it matched 0 times. Repair: `check.py` now
uses the two-tab text for `old` and `new`. The mutant's predicate and witness
(`k.up.0.0`, expected U, mutant D) are unchanged; no package source, proof or
driver changed. This was a harness defect. The final verdict and manifest have
not been produced for the repaired text. My own `check.py` invocation was
refused ("variable can't be checked"), so this repair is **unverified**. The
command node must re-run `mise exec -- python -B odin/list_nav/check.py`.

## Files

| File | Role |
| --- | --- |
| `list_nav.odin` | Production, package `list_nav`, no imports. `Key`, `Command`, `list_key`, `step_index`, `activation_target_flags`, `activation_target`. All `proc "contextless"`, allocation-free. |
| `list_nav_test.odin` | Native tests (`#+test`): all 11 key, 7 step and 7 activation upstream assertions, the documented 9-up-at-3 correction, exhaustive domains against an independent `i128` reference, 16 modifier masks x IME x keys, exact bytes (Japanese, NUL, whitespace, case, composed/decomposed), min/max int endpoints. 9 tests. |
| `consumer/consumer.odin`, `consumer_test.odin` | External host imported through `emaki:list_nav`: key-name adapter, negative sentinel, normalized-flag activation, and counting-allocator checks (normal and temporary context) around every public call. 3 tests. |
| `compare/main.odin` | Native driver: reads case lines, calls the real procedures, prints `ID RESULT`. Does no comparing. |
| `compare/rust_driver.rs.in` | Test-only Rust driver and minimal `Keystroke` shim. `check.py` splices in the unchanged original `ListKey`, `list_key`, `step_index`, `activation_target` extracted exactly once from the pinned blob. |
| `ListNav.lean` | Pure definitions and proofs (see below). |
| `Oracle.lean` | Evaluates the proved definitions on the same case lines; checks each operand and result is representable in the Odin `int` width. |
| `list_nav.qnt` | Bounded model: edit, outdate, publish, begin/end composition, select/clear, key. `safe` invariant plus six directed `...Test` runs. |
| `replay/main.odin` | Real-operation replay of ITF traces through `quint-odin`; counts 16 witnesses from the actual state. |
| `check.py` | Fail-closed gate; per-run evidence under `.raven/list-nav-run.*`. |

## API decisions

* `list_key(key, modified, composing)`: composing wins, then Enter (any
  modifiers) activates, then unmodified Up/Down, else Pass. Up and Down share a
  single `if modified` guard.
* `step_index`: `n <= 0` fails; missing or negative selection starts at 0
  (forward) or `n-1`; `i >= n` lands on `n-1` both ways; otherwise guarded
  `i+1`/`i-1`. No arithmetic precedes its guard, so min/max int cannot overflow.
* `activation_target_flags(matches, nonempty, selected, n)`: ineligible or empty
  returns no row, a valid selection wins, otherwise row 0 only if nonempty.
  `activation_target` is `query == shown_query` plus `len(query) != 0`, exact
  bytes, no normalization.
* Failed row results are always `(0, false)`.
* Intentional correction versus Rust (documented in the source): a stale high
  index stepping up lands on the last row (9 up, three rows: 2, not 8), and
  `usize::MAX + 1` can no longer overflow. Valid and absent inputs are unchanged.

## Proof scope (ListNav.lean)

Over unbounded `Int`: `listKey` table; `step` absent iff `n <= 0`, result always
`0 <= r < n`, unselected start, stale repair, edge stability, unit movement,
singleton; `step_no_overflow` and `step_repr` for any signed bounds with
`lo <= -1`, `1 <= hi`, `n <= hi` (operands and results of `n-1`, `i+1`, `i-1`
representable, guards equal the branch conditions); `activation` ineligible and
empty suppression, valid-selection priority, fallback iff nonempty, `act_bound`.
Not covered by Lean: correspondence to the Odin text, byte equality, machine
execution. Those are covered by the Lean-versus-Odin native comparison
(`Oracle.lean`), the Rust comparison and replay, on tested inputs only.

## What check.py enforces

Tool versions (Odin `dev-2026-12`, Quint 0.35.0, Rust 1.100.1, Lean, mise),
cached Quint Rust evaluator (no download), `.raven/raven`; pinned commit and
blob resolved from history, SHA-256 equal to the frozen input; zero imports;
`deps.py` directory sets exactly `{odin/list_nav}` and
`{odin/list_nav, odin/list_nav/consumer}`; `odin test -vet` in `none` and
`speed` with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` and the executed test count
equal to the number of `@(test)` procedures; Rust (overflow checks on), Lean and
Odin outputs each equal to an independent Python reference, case set and count
exact; proof audit through `.raven/raven lean prove`, then the olean build and
the Oracle; `quint typecheck`, `quint test --backend rust` (six directed
traces), six seeded `quint run --backend rust` traces, both Odin builds replay
all of them; every witness must be positive over the directed traces alone;
`otool -L` shows only `/usr/lib/libSystem.B.dylib`.

Mutation controls run only after every baseline stage is green. Each starts
from a fresh copy of `list_nav.odin` in the run directory, requires exactly
one replacement, compiles the unchanged drivers (SHA-256 compared) against the
copy, and requires the compiler source list to contain the copy and not the
original. Detected for the intended reason, or the run fails:

| Mutant | Detection |
| --- | --- |
| skip composition guard | replay `composingTest` step 5 `res.cmd` expected 0 actual 3, then shrunk with the CLI and replayed against baseline (pass) and mutant (fail) |
| Enter requires unmodified | compare: only noncomposing modified Enter cases, `k.enter.1.0` A -> P |
| remove plain-arrow guard | compare: only noncomposing modified Up/Down, `k.up.8.0`, `k.down.1.0` |
| remove stale-high repair | compare: only stale `cur > n` backward, `s.9.3.0` Lean 2 -> 8 |
| drop `!matches` | replay `outdatedTest` step 5 `res.has` expected false actual true |
| fallback before selection | compare: only matching nonempty valid nonzero selections, `f.11.2.3` 2 -> 0 |
| drop nonempty guard | compare: only eligible blank cases without a valid selection, `f.10.-.3` none -> 0 |

A mutant that builds but disagrees on a case outside its predicate fails the
run as an unintended failure. A surviving mutant fails the run.

## Regression traces

None are checked in: no divergence has been observed or minimized yet.
`check.py` replays anything already in `odin/list_nav/tests/*.itf.json` against
the baseline. `--promote-regressions` copies the confirmed minimized
composition trace there (never the repository-root `tests/`).

## Known risks to look at first if the gate fails

1. `ListNav.lean`: proofs use `repeat' split` then `omega`; warnings are errors,
   so a linter warning (unused variable) would fail `lean-olean`.
2. `quint run --out-itf` is assumed to write a trace when the invariant holds;
   if not, `quint-run-*` fails with "wrote no trace".
3. Odin `-vet`/`-vet-packages:main` on `compare` and `replay`; mutants build
   without vet on purpose.
4. Replay and compare mutant trees reach `vendor/` through a symlink.
5. `Oracle.lean` uses `String.toInt?`, `splitOn`, `IO.getStdin` as in Lean 4.36.

## Retry 5 repair (verification status: UNVERIFIED)

The previous run (`.raven/list-nav-run.avk3bgqq`) passed every stage through
`quint-run-*`, replay, the shrink control and 11 of 12 mutant kills. It failed
only at `mutant-length-only-equality-compare`: that mutant changes only the
string `activation_target`, so the compare driver's own string-versus-flag
cross-check fires and the driver exits 1. `stage_mutants` required exit 0 and
then compared reference results, which are never produced after that exit.

Fix in `check.py`: the mutant is flagged `driver_disagree`. It is run with exit
0 or 1 allowed, and the run must report
`string and flag procedures disagree for a.2.3.-.3`, the witness case (the
pattern is anchored with `\b`). Detections are counted in the manifest. The
other mutants are unchanged and still require reference-result mismatches
with only the intended predicate. No production code, proof or test changed.

This session's commands (`check.py` and a syntax check) were refused by the
sandbox, so the edit has not been run. The command node must re-run
`odin/list_nav/check.py`.

## Retry 6 repair (verification status: UNVERIFIED)

The previous gate run (`.raven/list-nav-run.8ftjuuu_`, 89 stages, `verdict: pass`)
was rejected by `review.md` for two defects in `check.py`. Both are fixed; no
production code, proof or test changed.

1. **Unexecuted `otool -L` on test binaries.** `odin test` deleted its
   executables, so the later `glob("*-tests-*")` matched nothing. `stage_boundary`
   now passes `-keep-executable`, fails if a kept executable is missing, and
   `main()` keeps its returned list (it requires exactly 4: package and consumer
   in `none` and `speed`). Each one goes through `otool_libs`, and the result is
   recorded in `facts["linked"]` under the binary name.
2. **Weak `length-only-equality` control.** The compare driver now prints
   `string=<idx|-> flags=<idx|->` on a string/flag disagreement
   (`compare/main.odin`, new `result_text`). The mutant branch in `stage_mutants`
   now requires: exit exactly 1; a `compare: cases=N bad=M` summary with
   `N + M == total cases`; one disagreement line and one rejected-line per bad
   case, with no duplicates; the disagreed set equal to the cases selected by
   `m["fam"]` and `m["pred"]` (neither missing nor extra); every remaining stdout
   row equal to the reference; and on witness `a.2.3.-.3` flags `-` (expected)
   versus string `0` (actual).

Not done: the non-blocking notes (raw UTF-8 in `composed_and_decomposed_by_escape`,
`leaks=0 bad_frees=0` on sampled replay, extra `res.row` check for
`drop-matches-guard`, the `--edition 2021` header comment).

**Unverified:** this session was refused permission to run `check.py` or the
patch script, so neither edit has been executed or syntax-checked. The command
node must run `mise exec -- python -B odin/list_nav/check.py` and
inspect `.raven/list-nav-check.log`. The driver's stderr format changed, so the
first thing to check on failure is the regex in `stage_mutants`.

## Retry 9: regex flag in `first`

The gate run after the previous repair failed in the `length-only-equality`
control only: the mutant behaved as intended (exit 1, `cases=21603 bad=940`),
but `first()` in `check.py` searched the multi-line stderr for
`^compare: cases=(\d+) bad=(\d+)$` without `re.M`, so the anchors only matched
the whole string. `first()` now uses `re.search(pattern, text, re.M)`. That is the
only change; the other `first()` patterns are unanchored or unaffected.

**Unverified:** running `check.py` was refused in this session. The command node
must run it and inspect `.raven/list-nav-check.log`.
