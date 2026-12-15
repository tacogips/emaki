# Sprite cache: test evidence

## Status: no pass is claimed; evidence is stale until check.py is re-run on the current tree

The last review found no code defects. The existing logs predate the later edits to
`strip_window/*_test.odin`, `check.py`, `native_test.odin`, `consumer/consumer_test.odin` and the
`vendor/gekko` bumps, so they prove nothing about the current tree. The notes below are history.
Required: run the command under Reproduce and keep the log that postdates every edit.

The newest log I had seen earlier was `.raven/sprite-cache.b03l6_5k`. Every stage through the bench passed, then
the full `mise run test` failed in `test:drawing-window`
(`odin/drawing_window/layout_gekko_test.odin`: `Cannot determine type for implicit selector expression '.Save'`).
The current check requires exit zero from both strip-window tasks and the entire suite.
Any failure blocks acceptance, including errors in another package.

Latest evidence is `.raven/sprite-cache.94r3pk42/commands.log` (written by an earlier verify
attempt, 2026-12-15 22:35). It reached `strip/consumer -o:none` (3 tests, all successful) and then
failed with exit 1 at `odin test odin/strip_window/example -vet -o:none`:

    odin/drawing_view/acceptance_test.odin(387:3) Error: 'logf' is not declared by 'testing'

`strip_window/example` imports `odin/drawing_view`, which is owned by another workflow and has
uncommitted edits. It is outside `odin/sprite_cache/` and `odin/strip_window/`, so it was not edited,
and `check.py` was not weakened. The check therefore does **not** pass and no `ALL CHECKS PASSED`
line exists. Unblock: replace `testing.logf(...)` there with `testing.log(t, fmt.tprintf(...))`, then
re-run the command below. This step could not re-run it: approval for `mise`/`python3` was denied.

Earlier status, kept for history: independently reviewed by reading (two passes), not executed.

In the first pass the shell denied approval for `odin`, `mise`, `quint`, `lean`, and also for
`python3 -c` and `python3 -` (a bare `python3 --version` ran, which only shows the interpreter
is present). Nothing under `odin/sprite_cache` or `odin/strip_window` was compiled or run by this
step, and no log exists. Every "expected" below is a prediction from reading the source, not a
result. The previous step's warning stands: expect compile errors on the first real run.

## Reproduce

From the repository root, in the foreground:

    mise exec -- python3 -B odin/sprite_cache/check.py

The final line must be `ALL CHECKS PASSED`. Artifacts and `commands.log` (every command, full
output, exit status) go to a fresh `.raven/sprite-cache.XXXXXXXX/`. The script stops at the first
failure and treats missing tools, zero tests, missing banners and missing traces as failures.

Single steps, for bisecting a first-run failure:

    odin check odin/sprite_cache -no-entry-point -vet
    odin check odin/strip_window -no-entry-point -vet
    odin test odin/sprite_cache -vet -o:none  -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_THREADS=1 -out:.raven/sc-a
    odin test odin/sprite_cache -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_THREADS=1 -out:.raven/sc-b
    odin test odin/sprite_cache -vet -define:SPRITE_CACHE_INSTRUMENT=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_THREADS=1 -out:.raven/sc-c
    odin test odin/strip_window -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_THREADS=1 -out:.raven/sc-d
    odin test odin/sprite_cache/consumer -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sc-e

Real Metal tests are run by `check.py` with `MTL_DEBUG_LAYER=1 MTL_DEBUG_LAYER_ERROR_MODE=assert`
and `ODIN_TEST_NAMES` selecting one test at a time; the banner `Metal API Validation Enabled` is
required.

## What this step added

1. `reference_test.odin`: an independent reference model. The reference is an 8-entry array in
   recency order with linear scans and none of the production structures (no buckets, cells,
   marker, dense slice). A seeded xorshift stream (4 seeds per mode, 3000 steps each) drives both.
   After every step it requires equal statuses, equal resident order, text and charge, per-slot
   pins (slot mode), frame protection (frame mode), stable entry addresses on hits, and a passing
   `verify_invariants`. At the end it requires equal hit and eviction counts, zero pins and a
   balanced fake ledger (`made == destroyed`, no bad destroys) through `rig_close`.
   Both limits bind (capacity 8, 600 bytes, charges 110 to 130), so count-driven and
   byte-driven eviction and `Busy` are both exercised.
   - `slot_cache_matches_a_naive_reference_under_random_pins`
   - `frame_cache_matches_a_naive_reference_under_random_frames` (abort, discard and
     submit/complete endings chosen at random)
2. `frame_hits_are_protected_and_older_residents_are_evicted_first`: a directed single-frame
   scenario. A hit moves the entry behind the marker, so the oldest unprotected resident is
   evicted first, the frame's own entries survive, the next admission is `Busy` with the
   observable state unchanged, and protection ends with `abort_frame`.
3. `check.py`:
   - step `reference_tests` requires exactly those three tests to run, at `-o:none` and `-o:speed`;
   - three more mutation controls, each on a scratch copy that must pass first, with one edit
     that must fail the named test:

     | label | edit | must fail |
     |---|---|---|
     | `release-leak` | `release_slot` stops decrementing `total_pins` | `duplicate_and_shared_pins_balance_per_slot` |
     | `frame-unprotected` | `cell_protected` returns false in frame mode | `frame_hits_are_protected_and_older_residents_are_evicted_first` |
     | `no-touch-on-hit` | a hit no longer moves the entry to most recent | `admission_evicts_the_shortest_eligible_prefix_in_recency_order` |

No production file was changed.

## Second review pass (reading only; shell still denied)

`odin check`, `mise exec` and compound commands were denied again, so this pass also has no log.
It read `consumer/`, `replay/`, `oracle/`, `bench/`, `proofs/Verified.lean` and `cache.qnt`, which
the previous pass had not read, and compared them against `cache.odin`, `arith.odin`, `key.odin`
and the Gekko and quint-odin signatures. Edits, none to production:

1. `replay/main.odin`, `compare`: a defect in the test driver. It required `ordered_entries` to
   return `listed == true`, but production returns `(0, false)` for a closed cache. Every trace
   step after a successful `destroy`, or after a failed `init` on a closed cache, would have been
   reported as a divergence, so the replay stage of `check.py` would have failed on
   `slotCrossSlotTest`, `reinitTest` and most random traces. It now expects `e.ready`, so
   an open cache must list and a closed one must not.
2. `bench/main.odin`: the nested `touch` parameter `c` shadowed the enclosing local `c`
   (a `-vet-shadowing` risk); renamed to `target`.
3. `check.py`: the boundary probe imported the package by absolute path, which Odin may refuse;
   it now uses the path relative to the probe directory.

Checked by hand and found consistent (a prediction, not a result):

- `consumer/main.odin` and its test: replayed the four frames against the production algorithm.
  Expected `hits=5 admissions=7 evictions=3 live=4 bytes=300` and 8 made, 8 destroyed, matching
  `check.py`. The directed test (`A`, `B`, `C` busy, abort, retry) balances at 4 made, 4 destroyed.
- `replay`: every `q.*` call exists with the used signature. The model's check order (not ready,
  mode, phase and id, slot or key) matches production, and so do the fault semantics (`fl`=1, 2, 3).
- Lean: the `pixI` and `fitsGuard` definitions are equal to `checked_pixel_bytes` and `fits_budget`
  clause by clause, including `4*w > max` against `w > max/4`. The `omega` steps use `height*stride`
  only as an atom. Proof scripts have not been elaborated by Lean.
- Oracle vector layout (6, 6 and 10 fields) matches the generator and `hash_vectors()`.
  `bits64` and `bits32` canonicalize `-0.0` the same way as the Python reference.
- `check.py` flags match `deps.py`, `strip_window/consumer` and `strip_window/example` exist,
  every test name used for GPU runs and mutations exists, and every mutation pattern occurs exactly once.

## Third pass (after the `instr_test.odin` fix; shell still denied)

`mise exec -- python3 -B odin/sprite_cache/check.py` was requested in the foreground, bare and
piped, and was refused approval both times. No new log exists; `.raven/sprite-cache-check.log`
is the old failure (`instr_test.odin(13:1) Constant alias declarations cannot have attributes`).

Read-only check of the fix: `line_name` is an ordinary proc, so the `core:fmt` import stays used
under `-vet` with or without `SPRITE_CACHE_INSTRUMENT`. The three instrumented call sites use it,
and the non-instrumented branches only reference `Instr`. I found no further defect in this file.
Later compile stages (types, `-vet`, Lean, Quint, replay, bench, Metal) are still unrun.

## Fourth pass (after the `ODIN_TEST_NAMES` fix; shell still denied)

The foreground `mise exec -- python3 -B odin/sprite_cache/check.py` and a direct
`odin test ... -define:ODIN_TEST_NAMES=...` were both refused approval (simple `ls`, `tail` and
`grep` ran). No new log exists.

Evidence from the attempt-3 log, `.raven/sprite-cache-check.log` (real, not predicted): under
`-vet` at `-o:none` and `-o:speed`, `sprite_cache` ran 40 tests, `replay` 3, `strip_window` 79,
`strip_window/consumer` 3, `strip_window/example` 5 and `sprite_cache/consumer` 2, all passing.
The first failure was `reference -o:none: expected exactly 3 selected tests`, because the filter was
passed as an environment variable and Odin ignored it (all 40 tests ran).

Read-only check of the fix: `check.py` lines 138-143 and 164-166 now pass
`-define:ODIN_TEST_NAMES=<package>.<test>[,...]` with `emaki_sprite_cache.` for the package and
`main.` for the consumer. Stages after the reference step (Metal, Lean, oracle, Quint, bench,
mutations, `mise run test`) have still never run.

## Fifth pass (after the `Verified.lean` scan fix; shell still denied)

`mise exec -- python3 -B odin/sprite_cache/check.py` was refused approval again, bare, so there is
no new log. Redirecting to a file outside the checkout also needs approval. The latest log evidence
is still the attempt-4 log: every compile, test, GPU, consumer and private-helper stage passed, and
it stopped at the Lean scan.

Read-only check of the fix, `check.py` `lean_and_oracle`: the block-comment and line-comment
stripping removes the header comment that contains "No `sorry`, no `admit`, no `axiom`". The
remaining code has 9 declarations of the form `theorem NAME` at the start of a line
(`fitsGuard_iff`, `fits_representable`, `victim_subtraction`, `pixI_spec`, `pixI_in_range`,
`pixI_within_pixels`, `pixI_zero`, `pixI_negative`, `fitsGuard_negative`), so the `^\s*theorem\s`
count is nonzero. A grep found no `sorry`, `admit` or `axiom` outside comments. The scan still
fails closed on zero theorems or on any of those words in code. The vector generator
(`vectors`, `main`) uses only `Int`, `List` and `IO.println`, and its output lines start with `fits `
or `pix `, which is what `check.py` filters on. I found no defect and changed nothing.

Still never run: `raven lean prove`, `lean --run`, the oracle comparison, Quint typecheck, run,
test and ITF replay, tamper checks, witnesses, the six mutation controls, bench, and
`mise run test`. No pass is claimed for any of them.

## Sixth pass (after the `Verified.lean` repair; shell still denied)

`.raven/raven lean prove odin/sprite_cache/proofs/Verified.lean`, `mise exec -- python3 -B ...check.py`
and a redirected variant were all refused approval ("requires approval"). No new log exists.
`.raven/sprite-cache-check.log` still holds the failure that came from the Lean stage.

Evidence from that log (real): every stage before `lean prove` passed. Its Lean errors were the
deprecated `if_pos`/`if_neg`, an unused `hw`, a `Nat`/`Int` mismatch in `rangeI` and a failed
`omega` on the `height * stride` product in `pixI_spec`.

Read-only review of the repaired `Verified.lean` (a prediction, not a result):

- `simp only [h, ↓reduceIte]` on a case hypothesis, `by_cases` followed by `omega` and `simp at hh`
  on `none = some v` are the shapes the rest of the file already used. `omega` treats
  `height * stride` as one atom, which is why the contradiction needs `stride ≤ height * stride`.
- That one fact came from a bare `nlinarith`. This pass replaced it with
  `nlinarith [Int.mul_nonneg (0 ≤ height - 1) (0 ≤ stride)]`, which gives
  `(height - 1) * stride ≥ 0` directly, so the step no longer depends on which products nlinarith picks.
  The theorem statements are unchanged, so no invariant is weakened.
- `rangeI` annotates the lambda as `Nat → Int`; the `for (c, cap, ...) in list` destructuring and
  `s!` interpolation of `Int` are ordinary Lean 4.
- `check.py` strips comments before scanning, so the header text does not trip the `sorry` scan; 9
  theorems remain.

Production code, Odin tests, model, replay and `check.py` were not changed in this pass.

Still never run: `lean prove` (after the repair), `lean --run`, the oracle, Quint typecheck/run/test/replay,
tamper checks, witnesses, the six mutation controls, bench and `mise run test`. No pass is claimed.
To get evidence, run this from the repository root in a shell that is allowed to run it, and keep the
`commands.log` path it prints:

    .raven/raven lean prove odin/sprite_cache/proofs/Verified.lean
    mise exec -- python3 -B odin/sprite_cache/check.py

The final line must be `ALL CHECKS PASSED`.

## Seventh pass (test node after the Lean-toolchain fix; shell denied again)

`python3 -B odin/sprite_cache/check.py` (bare and under `mise exec`) and `odin check` were each refused
approval, so this pass ran nothing and the Lean fix is still unconfirmed.

Real evidence from the previous run, `.raven/sprite-cache.5xt8hk6o/commands.log` (not rerun here):
- deps, `odin check`, all `-vet` test runs at `-o:none` and `-o:speed`, the reference tests, the
  validated Metal tests, both external-consumer builds, the `otool -L` check and the private-helper
  probe passed.
- `raven lean prove` passed ("24 theorems, only propext/Classical.choice/Quot.sound").
- Failed at `lean --run`: the Homebrew elan shim has no default toolchain. Nothing after it ran.

Change in this pass (`check.py` only, unrun): `preflight` now runs `mise x -- lean --version` and fails
closed unless it reports 4.36.0, so a wrong toolchain stops the run before any stage starts. No
production code, test or invariant was changed or weakened.

Still no evidence for: the oracle comparison, Quint typecheck/run/test and ITF replay, tamper checks,
witnesses, the six mutation controls, bench and `mise run test`. Run from the repository root:

    mise exec -- python3 -B odin/sprite_cache/check.py

and keep the `commands.log` path it prints. The final line must be `ALL CHECKS PASSED`.

## Findings from reading the production code

No defect found in `cache.odin`, `key.odin`, `arith.odin`, or the `strip_window/textcache.odin` adapter.
Checked specifically:

- Plan and commit walks use the same predicate and the same stop (marker or list end), so the
  commit removes exactly the planned victims, and nothing fallible runs after the first removal
  (key clone happens before it). Backend failure, `Limit`, `Busy` and clone failure all destroy
  the just-made sprite once.
- A hit allocates nothing, does no resident scan, and costs one bucket walk plus an O(1) relink,
  so the 4096-entry case is not linear on hits.
- `release_slot` and `is_protected` validate the pointer against slab bounds, alignment, liveness
  and the dense slot before reading through it.
- `destroy` refuses while pins or a frame are outstanding, and otherwise destroys oldest first.

Known, by design, not a defect: a released `Entry` pointer whose cell was reused for another key
and still holds a pin for that slot can be released by the stale pointer. The test
`release_rejects_foreign_misaligned_free_and_stale_pointers` documents the narrower guarantee
(no recorded pin means no release). Callers must not keep entries past their last release.

## Not covered or still unverified

- Every command above is unrun. Compile errors, `-vet` findings (`reference_test.odin` was
  written to avoid shadowing and unused names, but it was never compiled), and the Odin
  diagnostic text that the private-helper probe and the mutation regexes match are all
  unconfirmed. The `check.py` edits also have not been parsed by Python.
- Whether the three new mutations fail only the named test is predicted from the test bodies.
  The check requires the named test among the failures, not that it be the only one.
- Lean, Quint replay, bench numbers, real Metal output and the strip_window deps comparison
  before the migration: no evidence from this step.
- No pass or failure of `mise run test` is claimed.

## Eighth pass (test node after the witness-regex fix; shell denied again)

`python3 -B odin/sprite_cache/check.py` was refused approval, bare and with log redirection plus an exit-status
echo. Nothing was run. No production code, test or invariant was changed or weakened by this pass.

Evidence from the earlier run, `.raven/sprite-cache-check.log` (not rerun here): the ITF replay of 60 random
traces through production code reported `leaks=0 bad_frees=0`, coverage was 12 ops, 2 modes and 9 outcomes, and
the check then failed closed with `No witnesses in the model` (exit 1).

Static confirmation of the fix (read only, not an execution): `grep -nE '^\s*val no_' cache.qnt` lists nine
unannotated witnesses at lines 329-337 (`no_busy`, `no_limit`, `no_eviction`, `no_alloc_rollback`,
`no_inflight`, `no_frame_reject`, `no_shared_pin`, `no_destroy_refused`, `no_frame_protect`). The regex at
`check.py:293`, `^\s*val (no_\w+)\s*(?::[^=\n]+)?=` with `re.M`, matches that line shape. The old
`val (no_\w+)\s*:` required a type annotation and matched none. Whether each witness is reached
(`quint run --invariant=<name>` exits 1 with `[violation]`) is unconfirmed.

Still no evidence for: the witnesses, the Lean `lean --run` fix under `mise x --`, the oracle comparison, tamper
checks, the six mutation controls, bench, and `mise run test`. Run from the repository root:

    mise exec -- python3 -B odin/sprite_cache/check.py > .raven/sprite-cache-check.log 2>&1; echo "exit $?" >> .raven/sprite-cache-check.log

The log must show `witness reached:` nine times and end with `ALL CHECKS PASSED` and `exit 0`. A missing
witness means a real gap in `cache.qnt` and must not be handled by weakening the check.

## Ninth pass (test node after the four review blockers; shell denied again)

`mise exec -- python3 -B odin/sprite_cache/check.py` was refused approval, both with log redirection and as a bare
command. Nothing was compiled or run. No production code, test or invariant was changed or weakened. No pass is
claimed. The last executed log (`.raven/sprite-cache-check.log`) predates the review fixes.

Read-only static checks made in this pass (none is an execution):

- Every one of the 19 test names `check.py` selects by `ODIN_TEST_NAMES` (3 reference, 4 library GPU, 1 consumer
  GPU, 6 strip offscreen, 6 mutation targets, with overlap) exists as a `name :: proc` in `odin/sprite_cache` or
  `odin/strip_window`.
- `replay/main.odin` and `replay/replay_test.odin`: calls match the production signatures (`acquire_slot`,
  `acquire_frame` return `(^Entry, Status)`, `ordered_entries` returns `(int, bool)`, `Field_Diff.field`
  exists, `Entry.bytes` exists). The field names the new test looks for (`returned identity`,
  `returned identity on failure`, `ord[1] bytes`) are the ones `compare` emits. A hit calls `touch`, so the
  newest-resident check holds for hits as well as admissions.
- `bench/main.odin`: 2 capacities x 2 workloads x 3 implementations = 12 `impl=` rows. The header line contains
  no `impl=`. The shared warm rows are compared with `probes=0 ` / `victims=0 ` including the trailing space, so
  `probes=10 ` cannot match by substring.
- `deps()` against `deps.py`: its output is one repository-relative directory per line, and the local import
  closure of `odin/sprite_cache` is `gekko/text` -> `gekko/metal`, `gekko/paths`, which is exactly the allowed set.
  The `tc_destroy` regex does not match `tc_destroy_strict`, and the sole production definition is exempted by its
  `tc_destroy ::` line. Callers are all in `*_test.odin` files in the same package, so `@(private)` is enough.

Unconfirmed until executed: compile and `-vet` cleanliness of the edited files, the validated Metal runs under
`MTL_DEBUG_LAYER=1` at both optimization levels, the instrumented strip run, the bench rows, the mutations,
Lean, Quint, the replay and `mise run test`. Run from the repository root:

    mise exec -- python3 -B odin/sprite_cache/check.py

The last line must be `ALL CHECKS PASSED`; the complete log is `.raven/sprite-cache.*/commands.log`.

## Tenth pass (test node after the Limit-history fix; shell denied again)

`mise exec -- python3 -B odin/sprite_cache/check.py` and a direct `odin test odin/sprite_cache/replay ...` were
refused approval (compound and redirected forms too). Nothing was compiled or run, no new log exists, and no pass is
claimed. No production code or invariant was changed or weakened by this pass.

Read-only check (not an execution): the implement node changed the `Limit` expectation in
`replay/replay_test.odin` from an empty destroy history to `[]int{3}`. That matches the stated production order
(make handle 3 with 400 bytes against the 300-byte limit, destroy it, return `.Limit`) and `KEY_CHARGE[4] == 400` in
`replay/main.odin`. `replay/main.odin` keeps `last_entry`/`acquired` (lines 223-224, 312, 327, 355) and `compare`
emits `returned identity`, `returned identity on failure` and `ord[%d] bytes` (lines 447-464), which are the
field names the test looks for. `check.py` defines `GPU_ENV` with `MTL_DEBUG_LAYER=1`, runs the instrumented library
and strip builds, and the only non-test `tc_destroy` references are `tc_destroy_strict` and the private definition.

Still no evidence for anything after the replay failure in the last log. Run from the repository root:

    mise exec -- python3 -B odin/sprite_cache/check.py > .raven/sprite-cache-check.log 2>&1; echo "exit $?" >> .raven/sprite-cache-check.log

The last lines must be `ALL CHECKS PASSED` and `exit 0`. If the replay test still fails, bisect with
`odin test odin/sprite_cache/replay -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_THREADS=1 -out:.raven/replay-none`.

## Eleventh pass (test node after retry 4; shell denied again)

`mise exec -- python3 -B odin/sprite_cache/check.py`, a redirected variant and `odin check odin/sprite_cache
-no-entry-point -vet` were each refused approval. Nothing was compiled or run in this pass, so no new log exists.
No production code, test, `check.py` or invariant was changed or weakened. No pass is claimed for the full check.

Real evidence (from the earlier run, not rerun here), `.raven/sprite-cache.f_1ajwo2/commands.log`:
- Every stage before the last passed: dependency checks, `-vet` tests at `-o:none` and `-o:speed`, the
  instrumented builds, the validated Metal tests, both external consumers, Lean, the oracle, Quint
  typecheck/run/test and ITF replay, witnesses, tamper checks, all mutation controls (each baseline exit 0,
  each mutant exit 1 with the named failure) and the bench.
- The last command, `mise run test`, exited 1 (log line 82761). The sprite_cache and strip_window tasks in it
  reported all tests successful. It stopped in `odin/drawing_view/acceptance_test.odin:387`
  (`'logf' is not declared by 'testing'`). That file is modified by another workflow and is outside
  `odin/sprite_cache` and `odin/strip_window`, so it was not edited.

Because `check.py` requires `mise run test` to exit 0, `ALL CHECKS PASSED` cannot appear until the owner of
`odin/drawing_view` fixes that call. Do not relax the check to get around it. After that fix, run from the
repository root:

    mise exec -- python3 -B odin/sprite_cache/check.py > .raven/sprite-cache-check.log 2>&1; echo "exit $?" >> .raven/sprite-cache-check.log

The last lines must be `ALL CHECKS PASSED` and `exit 0`. To confirm this package independently of drawing_view
in the meantime, run the package tasks and stages above on their own.

## Twelfth pass (test node after the owned-task gate; shell denied again)

`mise exec -- python3 -B ...` and bare `odin version` were refused approval, so nothing was compiled or run.
No production code, test or invariant was changed or weakened. No pass is claimed.

Read-only checks (not executions):

- `mise.toml` defines `test:strip-window` (lines 1255-1266: `odin test` of `.`, `consumer` and `example` at
  `-o:none` and `-o:speed` with `ODIN_TEST_FAIL_ON_BAD_MEMORY`) and `verify:strip-window` (1268-1287), so the
  two names `check.py` `main_checks` requires exist. A wrong name would fail closed on a nonzero exit.
- `mise.toml` has no sprite_cache test task (only `bench:sprites`), and `mise run test` does not list one.
  Sprite_cache is therefore covered only by `check.py` and not by the whole-repo task. Build files are out of
  scope, so this was not changed.

Unrun, from the repository root, in a shell that is allowed to run it (the whole-repo task alone took about 50
minutes last time):

    mise exec -- python3 -B odin/sprite_cache/check.py

The last line must be `ALL CHECKS PASSED`; the complete log is `.raven/sprite-cache.*/commands.log` and the
full-suite log sits beside it as `*-full-suite.log`.
