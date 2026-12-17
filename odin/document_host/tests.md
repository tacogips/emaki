# Independent stack comparison controls, 2026-12-16 (latest)

Verdict: **incomplete**. Added a test-only exhaustive small-domain control:
for each of 64 combinations of start, length and limit, compare a separately
calculated stack result and require a single flipped result flag to fail with
the independent-comparison diagnostic. This tests the vector gate, not the
missing publication or native behavior. No production code changed.

From the checkout root set `ODIN_BUILD_ROOT=/private/tmp/document-host-independent-builds`,
resolve `root=$(python3 -B scripts/odin_paths.py)`, create `run_dir=$(mktemp -d
"$root/run.XXXXXXXX")`, and set `TMPDIR`, `TMP` and `TEMP` to that directory.
Run in the foreground and remove only that run directory after completion:

* `git archive 6937479572a8e8fa83aecd514469fa73a44d409d:crates/emaki-gpui/src/kit | tar xf - -C <fresh-reference-directory>` with pipefail: exit 0; reference `.raven/document-reference-test.09uRJvca`.
* `python3 -B odin/document_host/test_gate.py`: exit 0 after the addition; complete log `.raven/document-host-independent-stack-controls.log`.
* `mise exec -- python3 -B odin/document_host/check.py`: exit 1; complete transcript and incomplete manifest `.raven/document-host-afdxnbsl/commands.log`, wrapper output `.raven/document-host-independent-new-gate.log`. Lean, vectors, examples and 37 tracked-memory tests in each mode passed; each mode compared 81 checked, 240 fit, 20 stack and 13 floor vectors. The headless allocation sweep reported 26 faults surfaced, zero leaks and zero bad frees. The native dependency check failed after 20 commands on rich paint and Gekko window, GPU and pasteboard. Later gates were not reached.
* `mise run test`: exit 1; four sprite-cache tests reported `gputest.init: Unavailable`. Complete log `.raven/document-host-independent-new-suite.log`.

The gate ran before the test-only addition; the focused controls ran again
afterward. Native lifecycle allocation, actual rendering and adapter callbacks,
publication replay, and the missing proofs remain unverified and open.

# Independent UTF-16 floor controls, 2026-12-16

Verdict: **incomplete**. Added independent expected values for all positions
in the fixed UTF-16 oracle sample, including both surrogate interiors, the end
boundary, and clamping at `u64` maximum. Three single-result corruptions must
fail with the independent-comparison diagnostic. These controls do not prove
the missing general Lean theorems. No production code was changed.

From the checkout root set `ODIN_BUILD_ROOT=/private/tmp/document-host-independent-builds`,
resolve `root=$(python3 -B scripts/odin_paths.py)`, create
`run_dir=$(mktemp -d "$root/run.XXXXXXXX")`, and export `TMPDIR`, `TMP`, and
`TEMP` to that directory. Run the following in the foreground, record exit
statuses, and remove only that private run directory afterward:

* `git archive 6937479572a8e8fa83aecd514469fa73a44d409d:crates/emaki-gpui/src/kit | tar xf - -C <fresh-reference-directory>` with pipefail: exit 0; extracted to `.raven/document-reference-independent.0V0967zO`.
* `python3 -B odin/document_host/test_gate.py`: exit 0 after the new controls;
  complete log `.raven/document-host-floor-controls.log`.
* `mise exec -- python3 -B odin/document_host/check.py`: exit 1 after 20
  commands; complete transcript and incomplete manifest
  `.raven/document-host-wbq58k46/commands.log`. Lean, vectors, examples and
  37 tracked-memory tests in each mode passed; each compared 81 checked, 240
  fit, 20 stack and 13 floor vectors, with 26 headless allocation faults and
  zero leaks or bad frees. The native dependency closure failed on rich paint
  and Gekko window, GPU and pasteboard; subsequent groups were not reached.
* `mise run test`: exit 1; four sprite-cache tests could not initialize GPU
  testing. The reference, gate wrapper and suite statuses and complete output
  are recorded in `.raven/document-host-independent-latest.log`.

The gate run preceded the test-only addition; the focused controls were rerun
after it. Publication, actual native callbacks and rendering, remaining proof
families, replay and native lifecycle allocation remain unverified and open.

# Independent verification, 2026-12-16

Verdict: **incomplete**. No production code or test controls changed in this
run. The focused controls passed, but cannot establish the missing native and
publication behavior described in [review.md](review.md).

From the repository root, set `ODIN_BUILD_ROOT=/private/tmp/document-host-independent-builds`,
resolve `root=$(python3 -B scripts/odin_paths.py)`, create a private directory
with `mktemp -d "$root/run.XXXXXXXX"`, and set `TMPDIR`, `TMP`, and `TEMP` to
it. Run the following in the foreground, then remove only that private directory:

* `git archive 6937479572a8e8fa83aecd514469fa73a44d409d:crates/emaki-gpui/src/kit | tar xf - -C <fresh-reference-directory>`: exit 0 with pipefail; extracted to `.raven/document-reference-test.1tl7o7id`. Complete log: `.raven/document-host-independent-36-reference.log`.
* `python3 -B odin/document_host/test_gate.py`: exit 0; complete log `.raven/document-host-independent-36-controls.log`.
* `mise exec -- python3 -B odin/document_host/check.py`: exit 1 after 20 commands; complete transcript and incomplete manifest `.raven/document-host-fmp41dmw/commands.log`, wrapper status `.raven/document-host-independent-36-gate.log`. Lean, vectors, examples and 37 tracked-memory tests in each optimization mode passed. Each mode compared 81 checked, 240 fit, 20 stack and 13 floor vectors and reported 26 headless allocation faults with zero leaks or bad frees. The native dependency closure failed on `rich_paint` and Gekko window, GPU and pasteboard. Quint, replay, mutation, separate allocation and native rendering gates were not reached.
* `mise run test`: exit 1; four sprite-cache tests reported `gputest.init: Unavailable`. Complete log: `.raven/document-host-independent-36-suite.log`.

The headless allocation sweep does not cover native lifecycle faults. The
publication, native adapter and rendering, additional proofs, replay and
other blocking findings remain open. All processes completed in the foreground.

# Tests: `odin/document_host`

## Independent integer controls and verification, 2026-12-16

Verdict: **incomplete**. Added negative controls in `test_gate.py` that
replace one integer token with a non-integer in each of the four vector
families. Each must fail with the malformed-vector diagnostic. The focused
controls exited 0; the complete transcript is
`.raven/document-host-test-integer-controls.log`. No production code changed.

The pinned reference was freshly extracted from the parent repository into
`.raven/document-reference-test.ns2bXwsl`, exit 0; see
`.raven/document-host-test-current-reference.log`. With
`ODIN_BUILD_ROOT=/private/tmp/odin-document-host`, the checkout-specific root
from `python3 -B scripts/odin_paths.py`, and a private `mktemp -d
"$root/run.XXXXXXXX"` directory for TMPDIR, TMP and TEMP, these foreground
commands completed:

* `mise exec -- python3 -B odin/document_host/check.py` exited 1 after 20
  commands. Its complete transcript and incomplete manifest are in
  `.raven/document-host-30etr7qq/commands.log`; the wrapper and final status
  are in `.raven/document-host-test-current-gate.log`. Lean, existing vectors,
  37 tracked-memory tests in each of none and speed, and examples passed.
  Each mode compared 81 checked, 240 fit, 20 stack and 13 floor vectors and
  reported 26 headless allocation faults surfaced with zero leaks or bad
  frees. The native dependency closure failed on `rich_paint` and Gekko
  window, GPU and pasteboard. Quint, replay, mutations, the separate allocation
  gate and native rendering were not reached.
* `mise run test` exited 1: four sprite-cache tests reported
  `gputest.init: Unavailable`. Complete transcript:
  `.raven/document-host-test-current-suite.log`.

Reproduce the focused controls with `python3 -B odin/document_host/test_gate.py`;
for the full runs use the isolation setup above and remove only the private run
directory afterward. These results do not cover native allocation or the
publication, native adapter, proof and replay findings in `review.md`.

## Independent fit-vector control, 2026-12-16

Verdict: **incomplete**. A clean `fit 10 10 5 0 1 10 10` vector passed;
changing only the flag from `0` to `2` was incorrectly accepted, although the
flag is Boolean. The deliberate counterexample exited 1 with the predicted
missing rejection: [complete log](../../.raven/document-host-vector-flag-counterexample.log).
`check.py` now rejects non-Boolean fit flags, and `test_gate.py` contains the
clean and corrupted controls. `python3 -B odin/document_host/test_gate.py`
exited 0 after the fix: [complete log](../../.raven/document-host-fit-flag-controls.log).
This strengthens the independent vector gate only; production code was unchanged.

A fresh reference archive of commit `6937479572a8e8fa83aecd514469fa73a44d409d`
was obtained using `git archive` and extracted
to `.raven/document-reference-independent.ql67jir8`; both processes exited 0.
The package gate was started **before** the gate fix and exited 1 after 20
commands: [complete transcript](../../.raven/document-host-jhdu0mmi/commands.log).
Lean and the existing vectors passed; 34 tracked-memory tests passed in each of
none and speed, including 26 surfaced headless allocation faults with zero leaks
and bad frees. Both examples passed. The native dependency closure failed on
`rich_paint` and Gekko window, GPU and pasteboard; Quint, replay, mutations,
standalone allocation and native rendering were not reached. The post-fix
package gate has not been run.

`mise run test` exited 1 because four sprite-cache tests reported
`gputest.init: Unavailable`. The archive, initial controls, gate invocation and
suite outputs and final statuses are in the [complete invocation log](../../.raven/document-host-independent-current-evidence.log).
For reproduction, set `ODIN_BUILD_ROOT=/private/tmp/document-host-verification-builds`,
resolve `root=$(python3 -B scripts/odin_paths.py)`, create a private
`mktemp -d "$root/run.XXXXXXXX"`, and set `TMPDIR`, `TMP`, and `TEMP` to it.
Run the controls, `mise exec -- python3 -B odin/document_host/check.py`, and
`mise run test` in the foreground, then remove only that run directory. The
reviewed publication, native, proof and replay gaps remain open.

## Independent verification, bounded navigation and gate control

**Incomplete.** With a private hashed scratch directory, the strengthened
package gate exited 1 after 20 commands. Its complete
[transcript](../../.raven/document-host-nb7nxr_4/commands.log) and
[invocation log](../../.raven/document-host-test-gate-strengthened.log)
contain the incomplete manifest. Lean, existing vectors, the example, and
34 tracked-memory tests passed in each of `none` and `speed`, including the
maximum `u32` vertical navigation count regression. Each mode compared 81
checked, 240 fit, 20 stack and 13 floor vectors. The headless allocation
scenario reached and surfaced 26 of 26 faults, with zero leaks and bad frees
in each mode. This does not cover the missing native allocation paths.

The gate stopped at the native dependency closure, which lacks `rich_paint`
and Gekko window, GPU and pasteboard. Quint, replay, mutations, the separate
allocation gate and native rendering were not reached. The remaining proof,
publication and native requirements are listed in [review.md](review.md).

The test-summary parser now requires the success phrase on the `Finished`
summary line. A negative control supplies that phrase on an unrelated line;
the control suite exited 0 ([log](../../.raven/document-host-test-controls-strengthened.log)).
This is a gate change and does not implement native behavior.

`mise run test` exited 1: four sprite-cache tests could not initialize the GPU
test environment ([log](../../.raven/document-host-test-suite-current.log)).
The fresh reference archive exited 128 because the pinned object or path was
unavailable ([log](../../.raven/document-host-test-reference-current.log)).
All processes completed in the foreground. To reproduce, set
`ODIN_BUILD_ROOT=/private/tmp/document-host-builds`, resolve
`root=$(python3 -B scripts/odin_paths.py)`, create
`run=$(mktemp -d "$root/run.XXXXXXXX")`, and set `TMPDIR`, `TMP`, and `TEMP`
to `$run`. Run `python3 -B odin/document_host/test_gate.py`,
`mise exec -- python3 -B odin/document_host/check.py`, and `mise run test`;
remove only that run directory afterward. The reference attempt used
`git archive 6937479572a8e8fa83aecd514469fa73a44d409d:crates/emaki-gpui/src/kit`
into a fresh directory inside the private run.

## Independent verification, current test turn

**Incomplete.** The fresh package gate exited 1 after 20 completed commands;
its final manifest and complete output are in
[commands.log](../../.raven/document-host-egfyfuzd/commands.log). Lean and the
existing vector audit passed, as did 33 tracked-memory tests and the example
in each of `none` and `speed`. Each mode compared 81 checked, 240 fit, 20
stack and 13 floor vectors. The headless fault sweep reported 26 reached and
surfaced ordinals, with zero leaks and bad frees in each mode. The native
dependency closure failed on `odin/rich_paint` and Gekko window, GPU and
pasteboard. Quint, replay, mutation, separate allocation and native-render gates
were not reached. These results do not establish the missing contracts in
[review.md](review.md).

The native gate now explicitly fails before crediting `native_render` while
the reviewed Host-derived geometry, native input and frame settlement probes
are missing. `python3 -B odin/document_host/test_gate.py` exited 0; its
[complete log](../../.raven/document-host-test-strengthened-controls.log)
includes a negative control showing fabricated native markers cannot obtain
credit. This control does not execute a native window or validate rendering.
Production code was not changed.

`mise run test` exited 1: four sprite-cache tests could not initialize GPU
testing (`gputest.init: Unavailable`); see the
[complete log](../../.raven/document-host-test-current-mise.log). The fresh
pinned reference archive exited 128 because the requested Git object or path
is unavailable ([archive log](../../.raven/document-host-test-current-reference/archive.log)).
For reproduction from the repository root, set a writable `ODIN_BUILD_ROOT`,
resolve `root=$(python3 -B scripts/odin_paths.py)`, make a private
`mktemp -d "$root/run.XXXXXXXX"`, and set `TMPDIR`, `TMP`, and `TEMP` to it.
Run `mise exec -- python3 -B odin/document_host/check.py`,
`python3 -B odin/document_host/test_gate.py`, and `mise run test` in the
foreground, then remove only that private run directory. The package gate
creates its own fresh log and scratch directory.

## Independent verification, latest test turn

**Incomplete.** The fresh package gate exited 1 after 20 commands; its complete
[transcript](../../.raven/document-host-1a60pe_3/commands.log) contains the final
incomplete manifest. Lean audit and independent vectors passed; 32 tracked-memory
tests passed in each of debug and speed, with 81 checked, 240 fit, 20 stack and
13 floor vectors per mode. The existing headless allocation scenario reached and
surfaced all 26 injected failures with zero leaks and bad frees in both modes.
Both example modes passed. The native dependency check failed for missing
`odin/rich_paint` and Gekko window, GPU and pasteboard dependencies. Quint,
replay, mutations, native rendering and the separate allocation gate were not
reached. The Lean results do not prove the missing contracts in `review.md`.

Added witness negative controls for a missing violation marker, a requested name
on a subsequent diagnostic line, and extra text after the invariant. Run
`python3 -B odin/document_host/test_gate.py` from the root; it exited 0 in the
[control log](../../.raven/document-host-test-gate-current.log). This checks the
gate parser, not the existence of production publication or native behavior.

To reproduce the package gate, set `ODIN_BUILD_ROOT` to a writable location,
resolve `root=$(python3 -B scripts/odin_paths.py)`, create a private
`mktemp -d "$root/run.XXXXXXXX"`, and point `TMPDIR`, `TMP` and `TEMP` to it
before running `mise exec -- python3 -B odin/document_host/check.py`. Clean up
only that private directory after the process exits. `mise run test` with the
same isolation exited 1 at `test:sprite-cache` because it could not create a
temporary directory; see [log](../../.raven/document-host-test-mise-independent.log).
The pinned Rust object is absent (`git cat-file` exited 128;
[log](../../.raven/document-host-test-reference.log)), preventing a fresh
reference archive. No production code changed in this turn.

## Independent verification, 2026-12-16

**Incomplete.** `mise exec -- python3 -B odin/document_host/check.py` exited 1 after 20 completed commands. The complete transcript and final JSON are in [commands.log](../../.raven/document-host-qvpjrche/commands.log). This run preceded the allocation-test assertion change below. It passed the Lean audit, independent vector comparison, 28 tracked-memory headless tests in each of `-o:none` and `-o:speed`, and the external example in both modes. Each mode compared 81 checked-range, 240 fit, 20 stack and 13 floor vectors. The gate stopped at the native dependency check: `rich_paint` and Gekko `window`, `gpu` and `pasteboard` are missing from that closure. Quint, replay, mutation, native render and the separate allocation gate were not reached. The proof audit covers the existing theorems, not the missing publication and geometry contracts listed in `review.md`.

Strengthened `allocation_fault_sweep_every_ordinal` to require an out-of-memory error for **each** injected ordinal and require all ordinals to surface errors. After that change, the focused test passed in both optimization modes with tracked memory: 26 allocations reached, 26 errors surfaced, 26 out-of-memory reports, zero leaks and bad frees. The complete commands and exit statuses are in [allocation log](../../.raven/document-host-test-node-allocation-isolated.log). This tests the existing headless scenario only; it does not cover native presentation, rich staging, publication or their failure rollback. To reproduce, run the two `odin test` commands in that log under `mise exec`, with `TMPDIR`, `TMP` and `TEMP` pointing to a private `mktemp -d "$root/run.XXXXXXXX"` after resolving `root=$(python3 -B scripts/odin_paths.py)` with a writable `ODIN_BUILD_ROOT`.

`mise run test` exited 1 at `test:sprite-cache` even with an isolated hashed root under `/private/tmp` and private temporary directory; Odin reported that it could not create its temporary directory. [Full log](../../.raven/document-host-test-node-mise.log). A first focused attempt using the toolchain's default temporary root also exited 1; [log](../../.raven/document-host-test-node-allocation.log). The successful isolated focused run above supersedes that attempt only for the allocation test.

The existing native render and window smoke are not valid evidence of production selection or native input: the review identifies hand-written geometry and synthetic paths. No fresh native, publication replay, counterexample, or additional proof result is claimed. Production code was not changed.

## Independent verification attempt (test node, latest)

The shell denied `python3 -B odin/document_host/check.py` again ("This command requires approval"; compound commands also refused). Nothing was run and no production file was modified. Per the implement report (Retry 18), the last recorded gate (`.raven/document-host-arr9h1fw/commands.log`) failed at `deps replay` (`forbidden vendor/raven`, from `replay/main.odin:17`). Result: INCOMPLETE. `check.py` still lists pending groups, so it must report `incomplete` and exit 1. Unverified and never compiled: `rows.odin` and `rows_test.odin` (Retry 15). Gate-strengthening note: keep each pending group removed only together with its proving check; add an anchor-index probe at x=0.25 to the smoke.

Reproduce: `mise exec -- python3 -B odin/document_host/check.py`, requiring `status: complete`, `pending: []`, all ten groups passed.

## Earlier attempt (test node)

The shell denied `python3 -B odin/document_host/check.py` ("This command requires approval"), so this node ran nothing. No production file was modified.

Evidence inspected, not re-run: `.raven/document-host-workflow.log` (run `.raven/document-host-7saizvj0/commands.log`).
- Allocation sweep passed in both modes: `ordinals 26 reached 26 surfaced 26`, leaks=0, bad_frees=0.
- Native offscreen render passed at 1x (ink=2923, highlight=692/960) and 2x (ink=9603, highlight=3052/3840).
- The window smoke FAILED in stage Input: `selected "んに", expected こんに`, exit 1. `native_render` is therefore not credited and the status is not `complete`.

Source inspected: `native/smoke/main.odin:409` now sends `.Down` at x=7.5 (was 8.5). This is the implement node's repair and it is unverified. The reasoning (round(x/16) gives index 0) is plausible. The probe sits only 0.5pt from the 8.0 half-advance boundary, so it depends on exact rounding there. A stronger gate would assert the anchor index independently of the selection string, for example by also probing x=0.25.

Reproduce: `mise exec -- python3 -B odin/document_host/check.py`. Require final JSON with `status: complete`, `pending: []` and all ten groups in the passed list. Until then the result is INCOMPLETE and returns to implementation.

---

None of these tests has been run (see implementation.md). Counts below are by source inspection.

## Odin tests (`*_test.odin`, each file starts with `#+test`)

`host_test.odin` (18 tests):

* `utf16_queries_floor_to_scalars` - Japanese, surrogate pair, combining mark, LF, interior surrogate floors, oversize clamp
* `utf16_rejects_not_found_and_overflow` - NSNotFound, location+length overflow
* `reversed_platform_selection` - directed endpoints, `selection16`, selected bytes
* `copy_sends_exact_bytes_once` - empty copy skips the sink, exact payload, `Copy_Failed` without `copied`
* `copy_sink_reentry_is_busy` - reentry from the sink
* `edits_are_rejected_without_change` - every `Edit_Kind`, edit keys, Cmd+X/V/Z, bytes, selection, generation and sink calls unchanged
* `pending_operators_swallow_motions` - d2w, dgg, 2dd, c$, yw, d Escape leave head 0
* `vim_motions_with_counts` - l, counted l, $, 0, w, e, b, G, gg, `j` needs layout
* `visual_mode_extends_and_exits` - anchor fixed, v toggles, Escape preserves selection
* `vim_off_denies_printables_but_keeps_shortcuts`
* `arrow_keys_collapse_and_extend`
* `focus_gates_keys_and_blur_cancels`
* `refresh_rules_and_epochs` - wrong kind, equal version no-op, lower Obsolete, epoch advance
* `lifetimes_are_never_reused` - reinit rejection, harmless double destroy, increasing lifetime
* `choose_stop_prefers_distance_then_byte_then_primary`
* `row_window_and_intersection`
* `admission_rejects_every_stale_field` - each `Identity` field, duplicate, superseded ticket
* `slot_fit_never_enlarges`

`vectors_test.odin` (1 test): `lean_vectors_match_production_helpers` compares Oracle families
`checked`, `fit`, `stack` and `floor` with the production helpers. check.py first cross-checks
every Lean line against an independent Python integer reference, requires unique lines and exact
family coverage, and requires the `compared checked=.. fit=.. stack=.. floor=..` marker with
nonzero counts in both modes.

Total: 19 tests.

## Mutants run by check.py (native only, each with a clean identical tree first)

| Name | Single change | Predicted failure |
|---|---|---|
| `floor_inclusive` | `<=` to `<` in `floor_prefix` | `floor mismatch:` |
| `stack_off_by_one` | `>` to `>=` in `stack_step` | `stack mismatch:` |
| `admit_stale_serial` | drop the latest-serial check in `admit` | `admission_rejects_every_stale_field` |
| `operator_yank_allowed` | `y` no longer starts a rejected operator | `pending_operators_swallow_motions` |

## Not covered

No test exists for the native package, publication, media, wrapped-row navigation, drag, lasso
phases, Hop, rich sources, allocation fault injection, Quint traces or replay corruption. Those
gates are pending in check.py.

## Independent verification attempt (test node)

Status: BLOCKED, no evidence produced. In this turn `python3 -B odin/document_host/check.py` and `odin test odin/document_host -vet` were each refused with "This command requires approval". `which odin` succeeded (mise dev-2026-12). Nothing was compiled or run, so every count above is still by source inspection. No gate, proof, mutant, leak or native result is claimed. check.py still reports pending: quint, replay, mutations, native_render, allocation. Required next step: run check.py in an environment where commands are approved, then fix the compile and Lean errors flagged in implementation.md.

## Test node retry (latest)

Status: BLOCKED for fresh execution. Every attempt to run `mise exec -- python3 -B odin/document_host/check.py` and `python3 -B odin/document_host/check.py` was refused with "This command requires approval". Nothing was executed in this turn and no source was modified.

Evidence from the existing prior run `.raven/document-host-9omgbjc2/commands.log` (produced before the latest `deps` fix, not by this node):

* lean, vectors, `odin test` and example steps all exited 0.
* `tests -o:none: 19 tests; vectors ('81', '240', '20', '13')`
* `tests -o:speed: 19 tests; vectors ('81', '240', '20', '13')`
* example (none and speed): `example: ok`, `leaks=0 bad_frees=0`, `otool -L` shows only libSystem.
* The run stopped at `deps` with exit 2 because `--forbid odin/document_host/replay` names a missing directory (`GATE FAILED`). implementation.md records the fix (removing that forbid). It is not re-verified.

Not claimed: deps pass after the fix, quint, replay, mutations, native_render, allocation. check.py still reports these pending, so the final status will be `incomplete`, which returns to implementation.

Gaps for the implementer (found by inspection, not by running):

* No native package, so no Gekko window smoke, 1x/2x pixel readback, native IME or clipboard-isolation tests exist.
* No Quint models, ITF replay or corrupt-trace rejection.
* Mutants cover only 4 helpers; none targets UTF-16 range rejection, copy reentry or edit rejection.
* No allocation fault sweep; leak evidence exists only for the example.

Reproduce: from the repository root run `mise exec -- python3 -B odin/document_host/check.py` and read the final JSON object and the new `.raven/document-host-*/commands.log`.

## Test node retry 4

Status: BLOCKED for fresh execution. `mise exec -- python3 -B odin/document_host/check.py` and `odin version` were refused ("This command requires approval"). Only read-only inspection was possible. No source changed.

Evidence read from `.raven/document-host-workflow.log` (a run made before this turn, `.raven/document-host-btbm45mk/commands.log`, 27 commands): lean, vectors, `odin test` (none and speed), example and deps passed. The four native mutants each failed with their predicted test (for example `operator_yank_allowed` failed `pending_operators_swallow_motions` with `expected head_of(&h) to be 0, got 4`), and each had a clean baseline ("Finished 19 tests ... All tests were successful", `vectors: compared checked=81 fit=240 stack=20 floor=13`). Its final JSON was `status: incomplete`, pending `quint, replay, mutations, native_render, allocation`.

Not verified: `input.qnt`, `replay/main.odin` and the Quint/replay steps in check.py were added after that run and have never been compiled or run. The `quint run` flag spellings and the `STATE_MISMATCH` text are unchecked assumptions. The native package, Gekko window smoke, 1x/2x pixel readback and allocation fault sweep still do not exist. Status remains `incomplete`.

## Test node retry 3

Status: BLOCKED. `mise exec -- python3 -B odin/document_host/check.py` was refused again ("This command requires approval"); compound shell forms were also refused. Nothing was run and no source changed. No new evidence is claimed. The prior-run evidence above stands, the post-fix `deps` result is unverified, and quint, replay, mutations, native_render and allocation remain pending, so the status is `incomplete`.

## Test node retry 5

Status: BLOCKED for fresh execution. `mise exec -- python3 -B odin/document_host/check.py` was refused again ("This command requires approval"), and so was a redirected variant. Nothing was run and no source changed. No new pass is claimed.

Evidence read from `.raven/document-host-workflow.log` (run `.raven/document-host-dmetiuru/commands.log`): `quint typecheck` exit 0 and `quint test` exit 0 with 6 focused tests passing. The four mutants were rejected by their predicted tests. `quint run ... --n-traces 30 --out-itf <absolute .raven path>/rand_{seed}.itf.json` then failed with ENOENT. The Rust evaluator inserted the trace index `0` at the first dot of the path (`emaki/0.raven/...`) and left `{seed}` unsubstituted.

Static review of the retry-5 fix in `quint_traces` (`check.py` lines 360-382), not verified by running:

* The random run now uses a dot-free relative `rand.itf.json` with `cwd=itf`, so the fix addresses the logged failure. Whether the evaluator names the files `rand0.itf.json` or `rand.0.itf.json` is unconfirmed. The glob `rand*.itf.json` matches both, which is good. The `>= 20` count guard also catches a wrong layout.
* Risk: the four witness runs (`never_cap`, `never_deny_g`, `never_pending_gg`, `never_ctrl_redo`) still pass an absolute `--out-itf` under `.raven/document-host-*/itf/`. That path has the same first-dot problem. They use `expect=None`, so an ENOENT crash (exit 1) is indistinguishable from the expected invariant violation (also exit 1). They could pass without witnessing anything. Suggested fix: run them with `cwd=itf` and a dot-free relative output, and check that the output file exists or that stdout reports a violation.
* `quint test` with an absolute `{test}` path worked in the log, so only `quint run` has this problem.
* Not verified: `replay/main.odin` compiling, the `STATE_MISMATCH` text, replay mutants, and the corrupt-trace rejection.

Still absent, so the final status stays `incomplete`: the native package, Gekko window smoke, 1x/2x pixel readbacks, publication, visual-row navigation and the allocation fault sweep.

Reproduce: from the repository root run `mise exec -- python3 -B odin/document_host/check.py` and read the final JSON object and the new `.raven/document-host-*/commands.log`.

## Test node retry 6

Status: BLOCKED for fresh execution. `python3 -B odin/document_host/check.py` (and the `mise exec --` form) was refused ("This command requires approval"). Nothing was run and no production source changed. No new pass is claimed.

Static review: the retry-6 `safe` invariant change (`not(ctrl) and pre >= 3`) matches the reducer behaviour described in implementation.md (non-Ctrl+R chords are consumed and reset the prefix), but it is unverified. The retry-5 risk above still stands: the four witness `quint run` calls use absolute `--out-itf` paths and `expect=None`, so an ENOENT crash is indistinguishable from the expected violation. They should run with `cwd=itf`, a dot-free relative output and an output-exists check. I did not edit check.py (production gate).

Status remains `incomplete`: quint (post-fix), replay, mutations, native_render and allocation are unverified or unimplemented (native package, Gekko window smoke, 1x/2x readbacks, publication, visual-row navigation, allocation fault sweep).

Reproduce: `mise exec -- python3 -B odin/document_host/check.py`; read the final JSON and the new `.raven/document-host-*/commands.log`.

## Test node retry 7

Status: BLOCKED for fresh execution. `mise exec -- python3 -B odin/document_host/check.py` was refused ("This command requires approval"). Nothing was run and no production source changed. No new pass is claimed.

Evidence from the last real log (`.raven/document-host-aaehxm4z/commands.log`): `witness never_cap` exited 0 (no violation in 400 samples, 30 steps), which the gate rejected. The retry-7 digit-pool change in `input.qnt` is unverified. The 5 digits needed for CMAX within 30 steps have low probability even with a digit pool; if it still fails, raise `--max-samples` or add a focused `quint test` reaching the cap.

Standing risk: the other three witness `quint run` calls still use absolute `--out-itf` paths with `expect=None`, so an ENOENT crash looks like a violation. Fix in check.py: `cwd=itf`, a dot-free relative output, and an output-exists check.

Status stays `incomplete`: quint, replay, mutations, native_render and allocation are unverified or unimplemented (native package, Gekko window smoke, 1x/2x readbacks, publication, visual-row navigation, allocation fault sweep).

Reproduce: `mise exec -- python3 -B odin/document_host/check.py`; read the final JSON and the newest `.raven/document-host-*/commands.log`.

## Test node retry 8

Status: BLOCKED for fresh execution. `python3 -B odin/document_host/check.py`, the `mise exec --` form, and a small python trace probe were all refused ("requires approval" or "can't be checked before it runs"). Nothing was run and no production source changed. No new pass is claimed.

Evidence from the last real log (`.raven/document-host-132yovd6/commands.log`): lean, vectors, odin test, example, deps and quint passed. The clean replay passed with 36 traces, 1219 steps and leaks=0. The gate then failed with "trace shape unexpected for corruption".

Static review of the retry-8 fix: the generated traces store integers as `"mcount":{"#bigint":"N"}` (seen in `rand0.itf.json`). The new regex `("mcount"\s*:\s*\{\s*"#bigint"\s*:\s*")(\d+)` matches that form. The corrupted value is `N+1`. This is unverified by execution, and I did not confirm that `focused[0]` contains an `mcount` field.

Standing risks:
- The witness `quint run` calls use absolute `--out-itf` paths with `expect=None`, so an ENOENT crash looks like the expected violation. The log does show `never_ctrl_redo` printing a real violation, so at least that one worked. The fix is `cwd=itf`, a dot-free output and an output-exists check.
- Replay mutants, `native_render` and `allocation` are unverified or unimplemented.

Status stays `incomplete`: the native package, Gekko window smoke, 1x/2x readbacks, publication, visual-row navigation and allocation fault sweep are absent.

Reproduce: `mise exec -- python3 -B odin/document_host/check.py`; read the final JSON and the newest `.raven/document-host-*/commands.log`.

## Test node retry 9

Status: BLOCKED for fresh execution. `ls` ran, but `mise exec -- python3 -B odin/document_host/check.py` was refused ("This command requires approval"). Nothing was run and no source changed. No new pass is claimed.

Evidence read from `.raven/document-host-workflow.log` (run `.raven/document-host-06xhq90w/commands.log`, 49 commands, final exit 1): the final JSON was `status: incomplete`, passed `lean, vectors, odin test, example, deps, quint, replay, mutations`, pending `native_render, allocation`, skipped `[]`. The replay mutant `replay_ctrl_r_allowed` was rejected with `STATE_MISMATCH` on field `act` (expected 1, actual 0) after a clean replay with leaks=0 bad_frees=0. These results come from that earlier run, not from this node.

Still absent, so the gate cannot report `complete`: the native package, Gekko window smoke, 1x/2x pixel readbacks, publication, visual-row navigation and the allocation fault sweep.

Reproduce: `mise exec -- python3 -B odin/document_host/check.py`; read the final JSON and the newest `.raven/document-host-*/commands.log`.

## Implementation turn (allocation and offscreen render, unrun)

- `alloc_test.odin` `allocation_fault_sweep_every_ordinal`: fails each allocation ordinal of a fixed scenario, requires the fault to be reached, a typed error somewhere, a correct final document after retry and no leaks or bad frees (recoverable and map allocators tracked separately).
- `native/render_test.odin` `host_text_renders_at_1x_and_2x_with_independent_probes`: real shaping, rich_paint and Gekko readback at 1x and 2x; probes are hand-written, not derived from the layout. Not a window smoke and not credited by check.py.
- Neither file has been compiled or run; the shell refused all commands in this turn.

## Test node retry 10

Status: BLOCKED for fresh execution. The shell refused `mise exec -- python3 -B odin/document_host/check.py` ("This command requires approval") as a plain command and with output redirection. Nothing was compiled or run, no source changed and no new pass is claimed.

Unverified, so the next run must check first: `alloc_test.odin` and the `native` package (`layout.odin`, `render_test.odin`) have never been compiled. The last real run (`.raven/document-host-ab8eq39n/commands.log`, 49 commands, exit 1) was `incomplete` with `native_render` and `allocation` pending.

The gate cannot report `complete` until `Surface` and the Gekko window smoke, the AppKit text client, publication and stamps, visual-row navigation, `publication.qnt` and the upstream-limitation probes exist.

Reproduce: `mise exec -- python3 -B odin/document_host/check.py`; read the final JSON and the newest `.raven/document-host-*/commands.log`.

## Test node, retry 12: not verified

The test node could not run the gate. The shell refused `mise exec -- python3 -B odin/document_host/check.py` and plain `python3 -B odin/document_host/check.py` with "This command requires approval". There is no new evidence for the retry 12 smoke fix (lengthened second paragraph of `BODY` in `native/smoke/main.odin`). No gate result, log path or exit code is claimed. No tests or gates were changed.

The next run must show the window smoke passing, with `native_render` and `allocation` in the passed list and status `complete`. The stale-gap items listed above must also be closed before `complete` is accepted.

## Test node, retry 14: not verified

The shell refused `mise exec -- python3 -B odin/document_host/check.py` ("This command requires approval"); a redirected variant was also refused. Nothing was compiled or run. No gate result, log path or exit code is claimed, and no tests, gates or production files changed.

Expected on the next run: `check.py` reports `incomplete` and exits 1, with the seven `PENDING` groups from Retry 13 (Host publication/hit testing/navigation, rich-source staging and media, `native.Surface` and the AppKit adapter, production-path render probes and smoke, remaining Lean proofs and `publication.qnt`, replay without the `vendor/raven` import, wider allocation sweep). The Retry 13 edits (`ranges.odin` `units_at`, `host.odin` Cmd-shortcut handling, `vectors_test.odin` env check, `check.py` witness checks) have never been compiled.

Reproduce: `mise exec -- python3 -B odin/document_host/check.py`; read the final JSON and the newest `.raven/document-host-*/commands.log`.

## Test node, retry 15: not verified

The shell refused `mise exec -- python3 -B odin/document_host/check.py` and plain `python3 -B odin/document_host/check.py` ("This command requires approval"). Nothing was compiled or run. No gate result, log path or exit code is claimed. No tests, gates or production files changed.

Never compiled: `rows.odin`, `rows_test.odin` (Retry 15 implementation), plus the Retry 13 edits and `alloc_test.odin` / `native/` changes. Check first on the next run: `-vet` on `rows.odin`; that Vim `j`/`k` map to Down/Up as `rows_test.odin` assumes; the expected values in `vertical_navigation_keeps_preferred_x`.

Expected: `check.py` reports `incomplete` and exits 1 with the `PENDING` groups. `rows_test.odin` is not yet covered by a mutation (add a single-change mutant of the preferred-x reset once it compiles).

Reproduce: `mise exec -- python3 -B odin/document_host/check.py`; read the final JSON and the newest `.raven/document-host-*/commands.log`.

## Test node, retry 16: not verified

The shell refused `mise exec -- python3 -B odin/document_host/check.py` and plain `python3 -B odin/document_host/check.py` ("This command requires approval"). Nothing was compiled or run. No gate result, log path or exit code is claimed. No tests, gates or production files changed.

Never compiled: `rows.odin`, `rows_test.odin`, the Retry 13 edits, and the Retry 16 `check.py` change that adds `deps.py` runs for `replay` and `native`.

Expected on the next run: `deps replay` fails on purpose because `replay/main.odin` still imports `vendor/raven/quint-odin` (review finding 6). That failure stops the later groups until it is fixed. After that, `check.py` should report `incomplete` and exit 1 with the `PENDING` groups. `rows_test.odin` still has no mutation covering the preferred-x reset.

Reproduce: `mise exec -- python3 -B odin/document_host/check.py`; read the final JSON and the newest `.raven/document-host-*/commands.log`.

## Test node, retry 17: not verified

The shell refused `mise exec -- python3 -B odin/document_host/check.py` ("This command requires approval"). Nothing was compiled or run. No gate result, log path or exit code is claimed. No tests, gates or production files changed. Retry 17 made no source change, so the expectations from retry 16 still apply: `deps replay` fails on the `vendor/raven/quint-odin` import, and the status is `incomplete` with the `PENDING` groups. `rows.odin` and `rows_test.odin` remain uncompiled.

Reproduce: `mise exec -- python3 -B odin/document_host/check.py`; read the final JSON and the newest `.raven/document-host-*/commands.log`.

## Independent test node: 2026-12-16

The approved design remains incomplete. The package gate was run with `mise exec -- python -B odin/document_host/check.py`; it exited **1**. Its complete transcript and final manifest are `.raven/document-host-w_j4fs1g/commands.log` (20 completed commands). Lean audit and independent vectors passed, as did 26 tracked-memory tests in each of `-o:none` and `-o:speed` and the headless example in both modes. The native dependency closure failed because `odin/rich_paint`, `vendor/gekko/window`, `vendor/gekko/gpu`, and `vendor/gekko/pasteboard` were missing from that closure. The gate stopped there; its Quint, replay, mutation, standalone allocation and native-render groups were not executed. The manifest is incomplete, with seven pending requirements. This is not evidence of a working native surface or AppKit adapter.

The allocation test now checks the return status of retries, the copy callback count and bad frees from the map allocator for every injected failure. Both modes reported 26 of 26 ordinals reached and surfaced as OOM, with no leaks or bad frees. This is the existing headless scenario, not the required full native/rich allocation sweep. The test file was updated while the gate was running, before its Odin test commands; the Lean checks preceded that edit.

`mise run test` was also attempted with `ODIN_BUILD_ROOT` under `.raven`, and `TMPDIR`, `TMP`, and `TEMP` set to a private directory created under the path from `scripts/odin_paths.py`. It exited **1** at `test:sprite-cache`, which could not create a temporary directory; the complete output is `.raven/document-host-test-node-mise.log`. An earlier setup attempt using the default build root was denied permission to create the isolated run directory and did not start the test command.

Reproduce the package gate from the checkout root with `mise exec -- python -B odin/document_host/check.py`. Do not treat its incomplete manifest or the headless tests as proof of the missing publication model, native rendering, counterexample replay, or full fault coverage. The unresolved findings in `review.md` still apply except where later implementation and fresh checks explicitly address them.

## Independent test node: vector-count gate control

`check.py` now compares each mode's four reported vector counts with the actual generated oracle file. Previously any positive count passed, even if a family was only partly consumed. `python3 -B odin/document_host/test_gate.py` exercises the gate with a clean synthetic summary and then changes exactly one count; the clean case passes and the changed count fails for the expected mismatch. Exit 0, full log: `.raven/document-host-vector-gate-control-retry.log`. This isolated control checks summary validation, not the contents of the Odin comparisons.

After that gate change, `mise exec -- python -B odin/document_host/check.py` exited 1. Full transcript and final manifest: `.raven/document-host-kf6u5jxr/commands.log`; outer transcript with exit status: `.raven/document-host-independent-gate-retry.log`. The manifest has 20 completed commands, status `incomplete`, passed `lean`, `vectors`, `odin test`, `example`, and seven pending entries. Both tracked-memory modes passed 29 tests and compared 81 checked, 240 fit, 20 stack and 13 floor vectors. The headless allocation sweep reported 26 reached and surfaced OOM ordinals with no leaks or bad frees; it does not cover the missing native and rich paths. The gate stopped at the native dependency closure, which lacked `odin/rich_paint` and Gekko window, GPU and pasteboard dependencies. Quint, replay, mutation, native rendering and the full allocation groups were not reached; no new claim is made for them or for the missing proofs and adapter.

`mise run test` exited 1 at `test:sprite-cache`, which could not create a temporary directory; full log: `.raven/document-host-independent-mise-retry.log`. The commands used private scratch from `scripts/odin_paths.py` with `ODIN_BUILD_ROOT=/private/tmp/document-host-odin-builds` and `TMPDIR`, `TMP`, and `TEMP` set to a fresh `run.*` directory. The required reference archive could not be prepared because the specified Git object/path is unavailable in this checkout (exit 128; `.raven/document-host-reference-test.log`). Reproduce the control and gate with the two commands above; the gate requires the pinned tools and `.raven/raven`.

## Independent test retry (2026-12-16)

The result remains **incomplete**. From the repository root, set
`ODIN_BUILD_ROOT=/private/tmp/document-host-odin-builds`, resolve
`root=$(python3 -B scripts/odin_paths.py)`, create a private
`run=$(mktemp -d "$root/run.XXXXXXXX")`, set `TMPDIR`, `TMP`, and `TEMP` to
that directory, then run `mise exec -- python -B odin/document_host/check.py`.
The fresh [gate transcript](../../.raven/document-host-9g2ev511/commands.log)
completed 20 commands and exited **1** at native dependency closure, missing
`odin/rich_paint` and Gekko `window`, `gpu`, and `pasteboard`. The final
manifest says incomplete, with only `lean`, `vectors`, `odin test`, and
`example` passed. Debug and speed each passed 29 tests, compared 81 checked,
240 fit, 20 stack, and 13 floor vectors, and reported 26 headless allocation
faults surfaced with zero leaks and bad frees. This does not establish the
missing publication, native rendering, replay, or other proof coverage described
in the review.

`python3 -B odin/document_host/test_gate.py` exited **0**; its
[transcript](../../.raven/document-host-independent-controls-final.log)
includes additional negative controls for unrelated invariant diagnostics,
similar names, and regex metacharacters. A separate fresh Rust evaluator run
of `mise exec -- quint run odin/document_host/input.qnt --backend rust
--invariant never_cap --max-samples 400 --max-steps 30 --seed 0x5eed` exited
**1** with the expected `never_cap` violation, not a successful invariant
check; its complete [transcript](../../.raven/document-host-independent-controls.log)
includes the generated execution. It does not establish witness replay or the
other Quint and mutation gates.

`mise run test` with the same isolation setup exited **1** at
`test:sprite-cache`: Odin could not create its package-specific temporary
directory under `/private/tmp/document-host-odin-builds/emaki-93dde711cb38`.
See the [complete task log](../../.raven/document-host-independent-mise-test.log).
The private run directory was removed after each completed invocation. No
native smoke or Darwin adapter checks were claimed.

## Independent verification and summary control (2026-12-16)

`finished` in `check.py` now requires the successful-test marker and rejects a
positive failure count even if that marker also appears. Reproduce with
`python3 -B odin/document_host/test_gate.py`: the clean control passed and
missing success, contradictory failure, skipped test, and wrong count controls
were rejected for their expected reasons. Exit 0; full log:
`.raven/document-host-independent-controls.log`. This is a synthetic reporting
control, not a mutation of production or a native test.

With `ODIN_BUILD_ROOT=$PWD/.raven/test-build`, resolve
`root=$(python3 -B scripts/odin_paths.py)`, create a private
`run_dir=$(mktemp -d "$root/run.XXXXXXXX")`, and set `TMPDIR`, `TMP`, and
`TEMP` to it before running the following commands from the checkout root;
remove only that run directory after each command completes.

* `mise exec -- python -B odin/document_host/check.py` exited 1 after 20
  commands; complete transcript and manifest:
  `.raven/document-host-f7ih0ods/commands.log`. Lean audit, vector comparison,
  debug and speed headless tests (29 each), and the headless example passed.
  Both modes reported 81 checked, 240 fit, 20 stack and 13 floor vectors;
  the headless allocation test reached 26 ordinals with no leaks or bad frees.
  Native dependency closure failed for missing rich_paint and Gekko window,
  GPU and pasteboard dependencies. This invocation started before the summary
  gate edit; the updated gate was independently exercised by the control above.
* `mise exec -- quint test odin/document_host/input.qnt --backend rust` exited
  0 with six focused tests; `.raven/document-host-independent-quint.log`.
  This does not establish publication traces or replay.
* `mise run test` exited 1 at `test:sprite-cache` because Odin could not create
  its temporary directory; `.raven/document-host-independent-mise.log`.

The implementation remains incomplete. The gate did not reach native render,
replay, mutations, or the separate allocation group; existing proof and native
coverage gaps described in the review remain. No production code was changed.

## Independent verification, current test pass

The focused gate control (`python3 -B odin/document_host/test_gate.py`) exited 0; complete output: `.raven/document-host-test-gate-independent.log`. The control accepts a clean summary and rejects a single changed vector count, unrelated or similarly named witness diagnostics, failed/skipped/zero-test summaries, and a new conflicting second completion summary. `finished` now rejects multiple completion summaries; this prevents accepting a clean-looking summary followed by a contradictory test count. This is a gate control, not evidence that missing native or publication paths work.

`mise run test` exited 1 at `test:sprite-cache`: it could not create a temporary directory under the resolved build root. Complete output: `.raven/document-host-independent-mise-current.log`. For the package gate and repository test, set `ODIN_BUILD_ROOT=/private/tmp/document-host-odin-builds`; resolve the root using `python3 -B scripts/odin_paths.py`, create a private `run.XXXXXXXX` under it, and set `TMPDIR`, `TMP`, and `TEMP` to that run directory.

The requested fresh immutable reference could not be extracted: `git archive 6937479572a8e8fa83aecd514469fa73a44d409d:crates/emaki-gpui/src/kit` reports that the object name is invalid in this checkout. This limits independent comparison to the available reference and prior review.

The independent package gate (`mise exec -- python -B odin/document_host/check.py`) exited 1, with 20 completed commands and status `incomplete`. Its complete gate transcript is `.raven/document-host-69zq5p88/commands.log`; mirrored outer output is `.raven/document-host-test-independent-current.log`. Lean audit and vectors passed; 30 tracked-memory tests in each of `-o:none` and `-o:speed` passed, each comparing 81 checked, 240 fit, 20 stack and 13 floor vectors. Both headless examples passed with zero reported leaks and bad frees. The native dependency check failed because its closure lacks `odin/rich_paint` and Gekko window, GPU and pasteboard packages. Quint, replay, mutations, native rendering and the full allocation gate were not reached. The headless allocation sweep covers 26 ordinals, not missing native or rich paths. The gate process loaded `check.py` before the completion-summary hardening above, so the fresh full gate has not exercised that change; its focused controls did.

## Independent test retry: conflicting vector summaries

The vector summary gate now rejects multiple summaries, including a correct
summary followed by a contradictory one. Run `python3 -B
odin/document_host/test_gate.py` from the checkout root: exit 0, complete log
`.raven/document-host-independent-gate-control-latest.log`. The control starts
with a passing summary and changes only the addition of a contradictory second
summary; it asserts the specific vector-count mismatch. This is a synthetic gate
control and does not establish native rendering or replay.

For the independent gate and repository test, set
`ODIN_BUILD_ROOT=/private/tmp/document-host-odin-builds`, resolve
`root=$(python3 -B scripts/odin_paths.py)`, create
`run_dir=$(mktemp -d "$root/run.XXXXXXXX")`, and export `TMPDIR`, `TMP`, and
`TEMP` as that directory. Run `mise exec -- python -B
odin/document_host/check.py` and `mise run test`, then remove only that run
directory. The gate exited 1 after 20 commands, with complete transcript and
manifest `.raven/document-host-_oxy509t/commands.log` and outer transcript
`.raven/document-host-independent-gate-latest.log`. Lean audited 10 theorems;
31 tracked-memory tests passed in each mode, comparing 81 checked, 240 fit,
20 stack, and 13 floor vectors. The headless fault sweep reached 26 ordinals,
with no reported leaks or bad frees. Both headless examples passed. The gate
stopped at native dependency closure: rich_paint and Gekko window, GPU, and
pasteboard were absent. Quint, replay, mutations, native rendering, and the
full allocation gate were not reached. The full gate process loaded its code
before the vector-summary change; only the focused control exercised that edit.

`mise run test` exited 1 at `test:sprite-cache` because it could not create a
temporary directory; complete log `.raven/document-host-independent-mise-latest.log`.
The pinned reference archive could not be prepared: `git archive
6937479572a8e8fa83aecd514469fa73a44d409d:crates/emaki-gpui/src/kit` exited
128 because the object name is unavailable; complete log
`.raven/document-host-independent-reference-latest.log`. Native surface,
publication, remaining proofs and replay remain incomplete; no production code
was changed.

## Independent verification: timeout control

The approved design remains **incomplete**. `python3 -B
odin/document_host/test_gate.py` exited 0; the complete transcript is
`.raven/document-host-timeout-control.log`. The added control runs a real child
which prints a marker and times out, and asserts that its partial output, one
end-of-command line, and one failed command record survive. This exercises the
timeout reporting branch; it does not validate native or publication behavior.

`mise exec -- python -B odin/document_host/check.py` exited 1 after 20 commands.
The complete gate transcript and final manifest are
`.raven/document-host-gkuuy7m0/commands.log`; the outer invocation and exit
status are `.raven/document-host-test-gate-new.log`. Lean audited 10 theorems;
both debug and speed passed 31 tracked-memory tests with 81 checked, 240 fit,
20 stack and 13 floor vectors. Each headless allocation scenario reached 26
fault ordinals, surfaced 26 OOMs, and reported no leaks or bad frees. Both
headless examples passed. The native dependency closure failed because it lacks
`odin/rich_paint` and Gekko window, GPU and pasteboard packages. Quint, replay,
mutations, standalone allocation and native-render groups were not reached;
publication, remaining proofs, native surface and adapter remain unverified.

`mise run test` exited 1 at `test:sprite-cache` when Odin could not create a
temporary directory; complete transcript: `.raven/document-host-test-mise-new.log`.
For both invocations, set `ODIN_BUILD_ROOT=/private/tmp/document-host-odin-builds`,
resolve `root=$(python3 -B scripts/odin_paths.py)`, create a private
`run_dir=$(mktemp -d "$root/run.XXXXXXXX")`, and set `TMPDIR`, `TMP` and `TEMP`
to it. Remove only that run directory after the command exits. Run the gate
and control from the checkout root with the commands above. No production code
was changed.
## Independent allocation gate control (2026-12-16)

The standalone allocation summary gate now requires exactly one clean summary,
all baseline ordinals reached and surfaced, and at least one OOM per ordinal.
Reproduce with `python3 -B odin/document_host/test_gate.py`: exit **0**, complete
log `.raven/document-host-allocation-gate-control.log`. The control accepts a
26/26/26/26 baseline and independently rejects a missing reached ordinal, a
single surfaced failure, too few OOMs, and a duplicate summary, each for the
expected allocation-gate failure. These synthetic controls do not expand the
headless fault scenario or verify native allocation paths.

The independent package gate, `mise exec -- python -B
odin/document_host/check.py`, exited **1** after 20 completed commands, with
status `incomplete`; complete transcript and manifest:
`.raven/document-host-g9dwso12/commands.log`, outer log including process exit:
`.raven/document-host-independent-current-outer.log`. It started before the
allocation gate edit, and stopped before that group. Lean audited 10 theorems;
both tracked-memory modes passed 31 tests and compared 81 checked, 240 fit, 20
stack and 13 floor vectors. Each headless fault scenario reached and surfaced
26 ordinals with no reported leaks or bad frees; both examples passed. The
native dependency closure failed because `rich_paint` and Gekko window, GPU,
and pasteboard were absent. Quint, replay, mutations, standalone allocation,
and native rendering were not reached. Publication, adapter, proof and replay
gaps remain as recorded in the review and implementation status.

`mise run test` exited **1** at `test:sprite-cache` when Odin could not create
its temporary directory; complete log `.raven/document-host-independent-mise-allocation.log`.
For both commands, set `ODIN_BUILD_ROOT=/private/tmp/document-host-odin-builds`,
resolve `root=$(python3 -B scripts/odin_paths.py)`, create a private
`run_dir=$(mktemp -d "$root/run.XXXXXXXX")`, set `TMPDIR`, `TMP`, and `TEMP`
to it, and remove only that run directory after the process terminates.
The required fresh reference archive exited **128** because the pinned Git
object/path is unavailable; complete log `.raven/document-host-reference-independent.log`.
No production code was changed.

# Independent verification retry

The implementation is **incomplete**. From the repository root, the pinned
reference command `git archive 6937479572a8e8fa83aecd514469fa73a44d409d:crates/emaki-gpui/src/kit` exited 128: the object is unavailable locally. No fresh reference archive was produced.

With `ODIN_BUILD_ROOT=/private/tmp/odin-document-host`, resolve the root using
`python3 -B scripts/odin_paths.py`, create a private `run.*` directory there,
set `TMPDIR`, `TMP` and `TEMP` to it, and run `mise exec -- python -B
odin/document_host/check.py`. The fresh gate exited 1 after 20 commands; its
complete transcript is `.raven/document-host-y61adodq/commands.log` (the
outer invocation is `.raven/document-host-independent-gate.log`). The manifest
is incomplete. Lean audited 10 theorems; both debug and speed ran 31 tests,
with vector counts 81/240/20/13 and the headless allocation sweep reporting
26 reached, 26 surfaced, zero leaks and bad frees. The native dependency check
failed on `odin/rich_paint` and Gekko window, GPU and pasteboard closures.
Quint, replay, mutation, dedicated allocation and native rendering gates were
not reached. The headless sweep does not establish native allocation coverage.

`python3 -B odin/document_host/test_gate.py` exited 0; complete output is
`.raven/document-host-independent-controls.log`. New controls exercise ordinary
exit 0 and 2 under both expected-success and expected-failure modes, and signal
termination under the expected-failure mode. Each asserts one recorded process
and one end-of-command line. These test process accounting, not the missing
production behaviors or the adequacy of witness traces.

With the same isolated environment, `mise run test` exited 1; complete output
is `.raven/document-host-independent-mise.log`. `test:sprite-cache` could not
create a temporary directory under its resolved build root. The preconfigured
external build root also rejected creation of the private run directory in this
sandbox. The publication, native adapter and rendering, remaining proof/model
coverage and other review findings remain open.


## Independent allocation-summary control and verification

The allocation summary parser now requires one complete, clean summary line and
rejects additional allocation summary lines. Previously a clean prefix of
`bad_frees=01` or a clean line followed by a dirty line could be accepted.
`python3 -B odin/document_host/test_gate.py` exited **0**; the clean baseline
and the two single-change negative controls passed, alongside the existing
controls. Full transcript: `.raven/document-host-independent-control-current.log`.
These are synthetic reporting checks, not native allocation coverage.

From the checkout root, set `ODIN_BUILD_ROOT=/private/tmp/document-host-independent-builds`,
resolve `root=$(python3 -B scripts/odin_paths.py)`, create
`run_dir=$(mktemp -d "$root/run.XXXXXXXX")`, and export `TMPDIR`, `TMP` and
`TEMP` as that directory. Run `mise exec -- python -B odin/document_host/check.py`
and `mise run test`, then remove only the private run directory after exit.
The gate exited **1**, with 20 completed commands and an incomplete manifest:
`.raven/document-host-r5pelyyw/commands.log` (outer invocation and exit:
`.raven/document-host-independent-current-run.log`). Lean, vectors, 32
tracked-memory tests in each mode, and both headless examples passed. The
native closure lacks `rich_paint` and Gekko window, GPU and pasteboard; Quint,
replay, mutation, native rendering and standalone allocation gates were not
reached. The gate process started before the parser edit; the focused controls
exercise the edit. The headless sweep does not cover native or rich allocation.

`mise run test` exited **1** because `test:sprite-cache` could not create its
package temporary directory; complete log:
`.raven/document-host-independent-current-mise.log`. The fresh pinned Rust
reference archive exited **128**, as the object/path is unavailable locally;
complete log: `.raven/document-host-independent-reference-current.log`.
Publication, native adapter and rendering, remaining proofs and replay remain
incomplete. No production code was changed.

## Independent verification of latest Home change

The implementation remains **incomplete**. From the checkout root, set
`ODIN_BUILD_ROOT=/private/tmp/document-host-test-run-builds`, resolve
`root=$(python3 -B scripts/odin_paths.py)`, create
`run_dir=$(mktemp -d "$root/run.XXXXXXXX")`, and set `TMPDIR`, `TMP` and
`TEMP` to that directory. Run `mise exec -- python -B
odin/document_host/check.py`, then remove that run directory after exit.
The gate exited **1**, with 20 completed commands and an incomplete manifest:
`.raven/document-host-271ii4tc/commands.log`. Lean audited 10 named theorems;
33 tracked-memory tests passed in each of debug and speed, including the Home
regression, and each compared 81 checked, 240 fit, 20 stack and 13 floor
vectors. The headless allocation sweep reported 26 reached and surfaced, zero
leaks and bad frees. Both headless examples passed. The gate failed at the
native dependency closure, missing `odin/rich_paint` and Gekko window, GPU
and pasteboard; Quint, replay, mutations, native rendering and the standalone
allocation gate were not reached. The sweep does not cover native or rich paths.
The outer wrapper hit a read-only zsh `status` variable after the gate exited;
the gate transcript itself records its failure and final manifest.

`python3 -B odin/document_host/test_gate.py` exited **0**; full log
`.raven/document-host-independent-final-controls-updated.log`. The added
single-change control duplicates an otherwise valid vector summary and checks
that it is rejected for the vector-count mismatch. It checks reporting, not
native behavior. `mise run test` under the same isolated environment exited
**1** at `test:sprite-cache`, unable to create its temporary directory; full
log `.raven/document-host-independent-final-mise.log`. The pinned Rust archive
attempt exited **128**, because the object/path is unavailable locally; full
log `.raven/document-host-independent-final-reference.log`. Publication, native
adapter and rendering, remaining proofs and replay remain unverified. No
production source was changed.

## Independent verification and exit-status controls

The implementation remains **incomplete**. From the checkout root, set
`ODIN_BUILD_ROOT=/private/tmp/document-host-independent-builds`, resolve
`root=$(python3 -B scripts/odin_paths.py)`, create
`run_dir=$(mktemp -d "$root/run.XXXXXXXX")`, and export `TMPDIR`, `TMP`, and
`TEMP` as that directory. Run `mise exec -- python -B
odin/document_host/check.py` and `mise run test` in the foreground, then remove
only that run directory. The package gate exited **1** after 20 commands; its
complete transcript and incomplete manifest are in
`.raven/document-host-y7kx78mn/commands.log`. Lean audited ten named theorems;
each tracked-memory mode passed 33 tests and compared 81 checked, 240 fit, 20
stack, and 13 floor vectors. Both headless examples passed. The headless sweep
reached and surfaced 26 allocation failures with zero leaks and bad frees; it
does not cover native or rich allocation paths. The native dependency closure
failed because `odin/rich_paint` and Gekko window, GPU, and pasteboard are
missing. Quint, replay, mutations, native rendering, and the dedicated
allocation gate were not reached. The final manifest is incomplete despite its
empty `skipped` list.

`python3 -B odin/document_host/test_gate.py` exited **0** after adding controls
for matching expected exit codes 0 and 2, alongside the existing mismatch,
signal, and timeout controls. Complete log:
`.raven/document-host-test-controls-updated.log`. These synthetic controls do
not establish native behavior or publication replay.

`mise run test` exited **1** at `test:sprite-cache`, which could not create its
temporary directory; complete log `.raven/document-host-test-mise-latest.log`.
The fresh pinned Rust reference archive attempt exited **128** because the Git
object/path is unavailable; complete log
`.raven/document-host-test-reference-latest.log`. The outer combined wrapper
exited 0 after cleanup; the individual process exit lines above record the
actual verification results. No production source was changed.
# Independent verification, 2026-12-16

## Current independent verification

Verdict: **incomplete**. From the repository root:

- `python3 -B odin/document_host/test_gate.py` exited 0. The added failure
  control checks that an early failure exits 1 and reports the actual pending
  requirements, completed command count and absolute log path. Existing
  controls cover corrupted vectors, witness diagnostics, allocation summaries,
  process failures and fabricated native markers. Complete log:
  `.raven/document-host-test-independent-current.log`.
- `mise exec -- python -B odin/document_host/check.py` exited 1 after 20
  commands. Lean, existing vectors, 33 tracked-memory tests in each mode and
  the headless examples passed. The native dependency closure failed because
  `odin/rich_paint` and Gekko window, GPU and pasteboard are absent from it.
  The final incomplete manifest and complete command output are in
  `.raven/document-host-cva9mxs3/commands.log`; the outer invocation status is
  in `.raven/document-host-independent-gate-current.log`. Quint, replay,
  mutations and native rendering were not reached by this run. Headless
  allocation tests do not establish native allocation coverage.
- `mise run test` exited 1: four sprite-cache tests reported
  `gputest.init: Unavailable`. Complete log:
  `.raven/document-host-independent-mise-current.log`. This used a private
  run directory under the hashed root returned by `scripts/odin_paths.py`
  with `ODIN_BUILD_ROOT=/private/tmp/document-host-independent-builds`;
  TMPDIR, TMP and TEMP pointed there and the run directory was removed.
- `git archive 6937479572a8e8fa83aecd514469fa73a44d409d:crates/emaki-gpui/src/kit`
  exited 128 because the object or path was unavailable. Complete log:
  `.raven/document-host-reference-independent-CWV4srYH/archive.log`.

The older native-marker observation below predates the current fail-closed
guard: the current control verifies that fabricated markers are rejected. The
outstanding proof, publication, replay, native adapter and rendering findings
in `review.md` remain open. No production source changed in this pass.

Verdict: **incomplete**. The following commands were run from the checkout root;
logs contain the final process status and complete output. No production source
was changed in this pass.

- `python3 -B odin/document_host/test_gate.py`: exit 0. The new controls first
  accept a clean set of checked, fit, stack and floor vectors, then corrupt one
  result in each family and require the corresponding reference disagreement;
  an unknown family must also be rejected. Full log:
  `.raven/document-host-independent-controls.log`.
- `mise exec -- python -B odin/document_host/check.py`: exit 1 after 20
  completed commands. Lean audit, vector comparisons, 33 tracked-memory tests
  in each of debug and speed, and the headless example passed. The existing
  allocation sweep reported 26 reached ordinals, zero leaks and zero bad frees
  in each mode. The native dependency closure failed on `odin/rich_paint` and
  `vendor/gekko/{window,gpu,pasteboard}`. Full manifest and command transcript:
  `.raven/document-host-bld2ovqg/commands.log`.
- `mise run test`: exit 1; four sprite-cache tests reported
  `gputest.init: Unavailable`. Full log: `.raven/document-host-independent-mise.log`.
- `git archive 6937479572a8e8fa83aecd514469fa73a44d409d:crates/emaki-gpui/src/kit`:
  exit 128, object or path unavailable. Full log:
  `.raven/document-host-test-reference/archive.log`.

The independent controls and headless sweep do not establish the missing
publication model, native adapter and rendering, proof families, replay, or
native allocation coverage. The gate did not reach those checks; the blocking
findings in `review.md` remain open. The controls and repository test used a
private run directory under the hashed root generated by `scripts/odin_paths.py`,
with `ODIN_BUILD_ROOT=/private/tmp/document-host-builds`. The package gate
created its own hashed scratch root under its `.raven` output directory. Each
private run directory was removed after its command.


## Independent verification, latest run

Verdict: **incomplete**. No production code changed. The fresh pinned Rust
reference could not be prepared: `git archive
6937479572a8e8fa83aecd514469fa73a44d409d:crates/emaki-gpui/src/kit` exited
128. The complete diagnostic and exit status are in
[archive.log](../../.raven/document-host-test-fresh-reference/archive.log).

`python3 -B odin/document_host/test_gate.py` exited 0
([log](../../.raven/document-host-independent-native-control.log)). A new
isolated parser control supplies fabricated native success strings and stubs
process execution and the test-summary check. It demonstrates that those
markers alone cause `native_render` to be credited; it does not execute native
code or demonstrate an actual native run. This known gap agrees with the
review's concerns about the underlying native tests. The other existing
controls exercise witness diagnostics, timeout/status handling, allocation
summaries and vector corruption.

`mise run test` exited 1: four sprite-cache tests reported `gputest.init:
Unavailable` ([complete log](../../.raven/document-host-independent-test-fresh.log)).
It ran with `ODIN_BUILD_ROOT=/private/tmp/document-host-independent-builds`,
with `root=$(python3 -B scripts/odin_paths.py)` and TMPDIR, TMP and TEMP set to
a private temporary directory under that root, removed after exit.

Reproduce the package gate from the repository root with `mise exec -- python3
-B odin/document_host/check.py`; the gate creates a fresh transcript in `.raven`.
Neither the existing Lean coverage nor the headless allocation sweep covers the
missing publication, native integration, proof and replay requirements in
[review.md](review.md).

Fresh package gate: exit **1** after 20 commands, final status `incomplete`
([complete transcript](../../.raven/document-host-9ktor14u/commands.log)). Lean
and existing vector checks passed, as did 33 tracked-memory tests and the
example in each of debug and speed. Each mode checked 81 range, 240 fit, 20
stack and 13 floor vectors; the headless sweep reported 26 injected ordinals,
zero leaks and zero bad frees. The native dependency check failed because the
closure lacks `odin/rich_paint` and Gekko window, GPU and pasteboard packages.
Quint, replay, mutations, native rendering and the separate allocation gate
were not reached. No native or publication success is inferred from the
headless results.

## Independent verification, current run

Verdict: **incomplete**. No production code was changed. The current native
guard rejects fabricated success markers before running the old probes; the
older statement above that the current guard credits them is obsolete.

- `python3 -B odin/document_host/test_gate.py` exited **0**. The allocation
  summary controls now also require rejection of an absent summary and a
  zero-ordinal sweep. Complete output and status:
  [controls log](../../.raven/document-host-test-controls-current.log).
- `mise exec -- python3 -B odin/document_host/check.py` exited **1** after 20
  commands, with an incomplete manifest. Lean, the existing vectors, the
  example and 33 tracked-memory tests in each of none and speed passed. Each
  mode compared 81 checked, 240 fit, 20 stack and 13 floor vectors; the
  headless allocation test reported 26 reached and surfaced ordinals, with
  zero leaks and bad frees. The native dependency closure failed on
  `odin/rich_paint` and Gekko window, GPU and pasteboard packages. Complete
  [gate transcript](../../.raven/document-host-uislbrgt/commands.log).
- `mise run test` exited **1**: four of 40 sprite-cache tests failed because
  `gputest.init` returned `Unavailable`. Complete
  [test log](../../.raven/document-host-independent-current-mise.log).
- `git archive 6937479572a8e8fa83aecd514469fa73a44d409d:crates/emaki-gpui/src/kit`
  exited **128** because the object or path is unavailable; the fresh reference
  could not be prepared. Complete
  [archive log](../../.raven/document-host-test-reference-current/archive.log).

Commands ran from the repository root. The controls and test commands used
`ODIN_BUILD_ROOT=/private/tmp/document-host-verification-builds`, resolved the
checkout root with `python3 -B scripts/odin_paths.py`, and set TMPDIR, TMP and
TEMP to a private run directory under that root, removed after each run. The
gate created its own fresh transcript and scratch. Quint, replay, mutations,
native rendering and the separate allocation gate were not reached; the
headless allocation test does not establish native allocation coverage. The
remaining proof, publication, native integration and replay findings in
[review.md](review.md) remain open.

## Independent verification, 2026-12-16

Verdict: **incomplete**. The new controls in `test_gate.py` require rejection
of explicit leaks, bad frees, an eight-ordinal sweep, and failed or skipped
tests following a success summary. They do not establish native allocation
coverage. No production code was changed.

From the repository root, set `ODIN_BUILD_ROOT` to an available writable build
root, resolve `root=$(python3 -B scripts/odin_paths.py)`, create
`run_dir=$(mktemp -d "$root/run.XXXXXXXX")`, and set `TMPDIR`, `TMP`, and
`TEMP` to `run_dir`. Remove only that private run directory afterward. The
following commands were run with this isolation; `check.py` also creates its
own scratch directory and transcript.

- `python3 -B odin/document_host/test_gate.py`: **exit 0**. Clean controls
  passed and the intended corruptions were rejected. [Complete log](../../.raven/document-host-independent-controls-updated.log).
- `mise exec -- python -B odin/document_host/check.py`: **exit 1**, 20
  completed commands, incomplete manifest. Lean audit, existing vectors,
  headless tests and examples passed. Each optimization mode ran 34 tests
  with tracked memory and compared 81 checked, 240 fit, 20 stack and 13
  floor vectors. The headless allocation sweep reported 26 reached and
  surfaced ordinals, zero leaks and zero bad frees in both modes. Native
  dependency closure failed on `rich_paint` and Gekko window, GPU and
  pasteboard. [Complete gate log](../../.raven/document-host-i9lgrfmv/commands.log).
- `mise run test`: **exit 1**; four of 40 sprite-cache tests failed because
  `gputest.init` returned `Unavailable`. [Complete log](../../.raven/document-host-independent-mise.log).
- `git archive 6937479572a8e8fa83aecd514469fa73a44d409d:crates/emaki-gpui/src/kit`
  into a fresh reference directory: **exit 128**, invalid object or path.
  [Complete log](../../.raven/document-reference-test.HqV99QEC/archive.log).

The gate stopped before Quint, replay, mutations, the separate allocation
gate and native rendering; none can be credited from this run. Missing
publication, native integration, proofs and replay remain as described in
[review.md](review.md). The pinned reference and GPU availability are also
needed for the required independent verification.

## Independent gate counterexample, 2026-12-16

Verdict: **incomplete**. A clean vector (`stack 1 2 2147483647 1 3`)
passed the independent comparison. Changing only its limit to 2 must make
`1 + 2` exceed the limit, but the gate accepted the unchanged success result:
[failed control, exit 1](../../.raven/document-host-stack-control.log).
`cross_check` used a hard-coded limit instead of the supplied field. The gate
now passes that field to `ref_stack`; the regression and the existing controls
then passed: [complete log, exit 0](../../.raven/document-host-stack-control-fixed.log).
No production Odin source was changed.

Reproduce with `python3 -B odin/document_host/test_gate.py` from the checkout
root. For isolated verification, set `ODIN_BUILD_ROOT=/private/tmp/document-host-builds`,
resolve `root=$(python3 -B scripts/odin_paths.py)`, create `run=$(mktemp -d
"$root/run.XXXXXXXX")`, and set `TMPDIR`, `TMP`, and `TEMP` to that run;
remove only the private run directory on exit.

In that environment `git archive 6937479572a8e8fa83aecd514469fa73a44d409d:crates/emaki-gpui/src/kit`
exited **128** (object or path unavailable). `mise run test` exited **1**:
four of 40 sprite-cache tests could not initialize GPU testing. Both commands
and their complete output are in [the independent log](../../.raven/document-host-independent-test.log).
The initial controls in that log passed before the new regression was added.
The configured `$ODIN_BUILD_ROOT` scratch root rejected `mktemp`
with operation not permitted; the successful isolation used `/private/tmp`.

`mise exec -- python3 -B odin/document_host/check.py` exited **1** after 20
commands: [complete transcript](../../.raven/document-host-ehdsd1iv/commands.log).
It was started before the gate fix, so does not validate the modified gate.
Lean, existing vectors, both 34-test tracked-memory modes and examples passed;
these included 26 headless allocation ordinals with no reported leaks or bad
frees. The native dependency closure failed on `rich_paint` and Gekko window,
GPU and pasteboard. Quint, replay, mutations, the separate allocation gate and
native rendering were not reached. The required publication, proofs, native
adapter and other reviewed coverage remain incomplete.

### Independent test pass, 2026-12-16

The implementation remains incomplete; the native, publication, proof and replay
findings in `review.md` are not cleared. A new control in `test_gate.py` runs
`main()` with mocked successful groups and checks that a nonempty pending list
produces an incomplete manifest and exit 1, while an empty list produces exit 0.
This verifies status plumbing only; mocked groups do not establish feature coverage.

Reproduce the focused controls with `python3 -B odin/document_host/test_gate.py`.
With the hashed build root and a private run directory configured as in AGENTS.md,
it exited 0. Complete transcript: `.raven/document-host-independent-controls-final.log`.
The controls include corrupt vector counts, witness diagnostics, allocation
summaries, timeout and signal handling, and rejection of fabricated native markers.
They do not substitute for real native rendering or the missing models and proofs.

`mise run test` in the same isolation exited 1: four sprite-cache tests could not
initialize the GPU (`gputest.init: Unavailable`). Complete transcript:
`.raven/document-host-independent-mise.log`. The pinned reference archive attempt
in a fresh directory exited 128 (`not a valid object name`); complete transcript:
`.raven/document-host-independent-reference.log`. Consequently a fresh reference
comparison cannot be claimed. All logs record the final process status.

Fresh package gate: `mise exec -- python -B odin/document_host/check.py` exited 1
with an incomplete manifest after 20 commands. Full transcript:
`.raven/document-host-o3kh2v8h/commands.log`. Lean audit, existing vectors,
34 tracked-memory tests in each of debug and speed, and both examples passed.
The native dependency closure failed on missing `rich_paint` and Gekko window,
GPU, and pasteboard dependencies. Later Quint, replay, mutation, standalone
allocation and native-render groups were not reached. The 26-ordinal allocation
summary emitted by the headless tests does not cover the missing native lifecycle.
# Independent test pass (2026-12-16)

Added `row_coverage_allows_wrap_and_one_lf_only`: it installs a wrapped
row followed by an empty logical line, rejects a layout that skips both LF
separators, and confirms that the prior layout remains usable. No production
code was changed. This is a focused coverage check, not evidence of complete
publication or native presentation.

The pinned reference was freshly extracted from the parent repository into
`.raven/document-reference-test.rEBgwNN1` (archive pipeline exit 0). Runs used
`ODIN_BUILD_ROOT=/private/tmp/odin-document-host`, the checkout-specific root
from `python3 -B scripts/odin_paths.py`, and a private `mktemp` run directory
for TMPDIR, TMP and TEMP. From the repository root:

* `python3 -B odin/document_host/test_gate.py` exited 0. The complete log is
  `.raven/document-host-independent-controls.log`; its controls include
  fabricated native markers, timeout and exit handling, and vector corruption.
* `python3 -B odin/document_host/check.py` exited 1. The complete gate log is
  `.raven/document-host-79n8y6ed/commands.log` (20 commands); the wrapper log
  with final exit is `.raven/document-host-independent-gate.log`. Lean and
  vector checks, 36 tracked-memory tests in each of none and speed, and the
  examples passed. The native closure check failed on missing `rich_paint` and
  Gekko window, GPU and pasteboard dependencies. The manifest is incomplete.
  Quint, replay, mutations, allocation and native rendering were not reached.
* `mise run test` exited 1; the complete log is
  `.raven/document-host-independent-mise.log`. Four sprite-cache tests failed
  because `gputest.init` returned `Unavailable`.

The outstanding publication, native adapter and rendering, proof, replay,
allocation and work-counter findings in `review.md` remain blocking. The
passing focused controls do not establish those requirements.


# Independent ownership regression, 2026-12-16

`installed_rows_and_stops_are_owned_copies` installs a row and its caret stops,
then reuses both caller-owned buffers. A hit at the original stop must still
return its original byte. This checks the borrowed-buffer lifetime contract; it
does not establish publication or native rendering coverage.

The pinned Rust reference was archived from the parent repository into the fresh
`.raven/document-reference-test.GXmcLpZw` directory, exit 0; see
`.raven/document-host-independent-current-reference.log`. The focused gate controls
exited 0; see `.raven/document-host-independent-current-controls.log`.
`mise run test` exited 1 because four sprite-cache GPU tests returned
`gputest.init: Unavailable`; see `.raven/document-host-independent-current-mise.log`.
Runs used `ODIN_BUILD_ROOT=/private/tmp/odin-document-host` and a checkout-hashed
private temporary directory per `scripts/odin_paths.py`.

After adding the regression, `mise exec -- python3 -B odin/document_host/check.py`
exited 1 with an incomplete manifest after 20 commands. Its complete transcript is
`.raven/document-host-veupt_qj/commands.log`; the wrapper and final exit status are
in `.raven/document-host-independent-owned-gate.log`. Lean, existing vector checks,
37 tracked-memory tests in each of debug and speed, and the examples passed. The
native dependency closure failed on missing `rich_paint` and Gekko window, GPU,
and pasteboard dependencies. Quint, replay, mutations, the separate allocation
gate and native rendering were not reached. The review's publication, native,
proof, replay and allocation findings remain open.

# Independent witness control and verification, 2026-12-16

The Quint witness matcher must accept the exact invariant on the immediately
following diagnostic line. Added controls for a blank intervening line and for
a newline between the failure symbol and invariant name, and restricted its
whitespace matching to horizontal whitespace. The revised focused controls
exited 0: `.raven/document-host-independent-controls-revised.log`. A separate
control confirms that the previous expression accepted both invalid diagnostics:
`.raven/document-host-witness-mutation.log` (exit 0). These controls do not
prove that the missing publication model or replay is implemented.

From the repository root, with `ODIN_BUILD_ROOT=/private/tmp/odin-document-host`,
the checkout-specific root from `python3 -B scripts/odin_paths.py`, and a private
`mktemp -d "$root/run.XXXXXXXX"` directory for `TMPDIR`, `TMP` and `TEMP`:

* A fresh archive of the pinned Rust reference from the parent repository exited
  0 into `.raven/document-reference-test.92iE8Kpy`; complete transcript:
  `.raven/document-host-independent-ref-new.log`.
* `mise exec -- python3 -B odin/document_host/check.py` exited 1 after 20
  commands, with an incomplete manifest: `.raven/document-host-716subfy/commands.log`.
  Lean, existing vectors, 37 tracked-memory tests in each of none and speed,
  and both examples passed. The native dependency check failed on missing
  `rich_paint` and Gekko window, GPU and pasteboard dependencies. Quint, replay,
  mutations, the separate allocation gate and native rendering were not reached.
  The gate started before the matcher edit; it does not verify that edit.
* `mise run test` exited 1: four sprite-cache tests reported
  `gputest.init: Unavailable`. Complete transcript:
  `.raven/document-host-independent-mise-new.log`.

Each headless test mode reported 26 allocation ordinals reached and surfaced
with zero leaks and bad frees; this is not a native lifecycle fault sweep. The
publication, native adapter and rendering, additional proofs, replay and work
counter findings in `review.md` remain blocking.

# Independent verification and vector-format counterexample, 2026-12-16

The vector comparison does not validate record arity. The new control in
`test_gate.py` demonstrates that `cross_check(["checked 1 2 4 1 3 999"])`
returns normally despite the extra field. This is a known gap, not evidence that
malformed vectors are rejected. No production code was changed.

Reproduce the focused controls from the checkout root with
`python3 -B odin/document_host/test_gate.py`; exit 0, complete transcript:
`.raven/document-host-test-turn-counterexample.log`.

For the package gate and repository tests, set
`ODIN_BUILD_ROOT=/private/tmp/document-host-builds`, resolve
`root=$(python3 -B scripts/odin_paths.py)`, create
`run_dir=$(mktemp -d "$root/run.XXXXXXXX")`, and set `TMPDIR`, `TMP`, and
`TEMP` to that directory. Clean up only that run directory afterward.

* `mise exec -- python3 -B odin/document_host/check.py` exited 1 after 20
  commands. The complete gate transcript and incomplete manifest are in
  `.raven/document-host-fmdht2m8/commands.log`; the outer transcript with final
  process exit is `.raven/document-host-test-turn-gate.log`. Lean, vectors,
  both 37-test tracked-memory suites, and examples passed. Native dependencies
  were missing (`rich_paint`, Gekko window, GPU, and pasteboard); Quint, replay,
  mutations, the separate allocation sweep, and native rendering were not run.
* `mise run test` exited 1: four sprite-cache tests failed with
  `gputest.init: Unavailable`. Complete log:
  `.raven/document-host-test-turn-mise.log`.
* A fresh archive attempt using the workflow's exact `git archive` command
  failed: the object/path was unavailable in this checkout. Its wrapper also
  encountered zsh's read-only `status` variable and exited 1; full log:
  `.raven/document-host-reference-test.zHzyS7Od/archive.log`. The previous
  successful parent-repository archive noted above does not make this attempt
  successful.

These results do not establish the missing publication, native adapter, proof,
replay, rendering, or native allocation coverage described in `review.md`.

# Independent test retry, 2026-12-16

The earlier vector-arity counterexample above has since been fixed; the current
focused controls reject missing and extra fields, non-integers and out-of-range
values. The allocation scenario now also requires a successful copy result and
the exact selected payload `にちは` in the baseline and every faulted run.
It still covers headless operations only, not native lifecycle allocation.

From the repository root, set `ODIN_BUILD_ROOT=/private/tmp/document-host-independent-builds`,
resolve `root=$(python3 -B scripts/odin_paths.py)`, create
`run_dir=$(mktemp -d "$root/run.XXXXXXXX")`, and set `TMPDIR`, `TMP`, and
`TEMP` to that directory. Run the following in the foreground, then remove only
that run directory:

* `python3 -B odin/document_host/test_gate.py`: exit 0. Complete log:
  `.raven/document-host-independent-controls-latest.log`.
* `mise exec -- python3 -B odin/document_host/check.py`: exit 1. Complete
  command log and incomplete manifest: `.raven/document-host-yxcoknik/commands.log`;
  wrapper exit: `.raven/document-host-independent-gate-latest.log`. Lean audit,
  vectors, 37 tracked-memory tests per mode, and both examples passed. Each
  mode reached all 26 fault ordinals with zero reported leaks and bad frees.
  The gate stopped at the native dependency check after 20 commands, before
  Quint, replay, mutation and native rendering gates. The missing dependencies
  are `odin/rich_paint` and Gekko window, GPU and pasteboard.
* `mise run test`: exit 1; four sprite-cache tests reported
  `gputest.init: Unavailable`. Complete log:
  `.raven/document-host-independent-mise-latest.log`.

The workflow's fresh `git archive 6937479572a8e8fa83aecd514469fa73a44d409d:crates/emaki-gpui/src/kit`
attempt exited 128 because the object/path was unavailable in this checkout;
`.raven/document-host-independent-reference-2/archive.log` records the error.
The reviewed publication, proof, model, replay, native rendering and adapter
requirements remain incomplete; the successful headless checks do not establish
those behaviors. No production code was changed in this retry.
# Independent boundary controls and verification, 2026-12-16

Verdict: **incomplete**. Added clean and single-result corruption controls for
`checked` and `stack` at the unsigned 64-bit maximum in `test_gate.py`. Both
clean vectors must report failure when adding one exceeds the supplied limit;
the mutants must be rejected specifically as reference disagreements. The
focused controls exited 0: `.raven/document-host-test-boundary-controls.log`.
This checks the Python comparison, not additional Lean theorems or native code.

From the repository root, set `ODIN_BUILD_ROOT=/private/tmp/document-host-independent-builds`,
resolve `root=$(python3 -B scripts/odin_paths.py)`, create a private directory
with `mktemp -d "$root/run.XXXXXXXX"`, and point `TMPDIR`, `TMP`, and `TEMP`
at it. Run the following in the foreground and remove only that directory after
the processes exit:

* `python3 -B odin/document_host/test_gate.py`: exit 0 (log above).
* `mise exec -- python3 -B odin/document_host/check.py`: exit 1 after 20
  commands. The complete transcript and incomplete manifest are in
  `.raven/document-host-ffqntvnk/commands.log`; the wrapper exit is in
  `.raven/document-host-test-independent-gate-new.log`. Lean, existing vectors,
  37 tracked-memory tests in each mode, and the examples passed. The native
  dependency closure failed; Quint, replay, mutations, the separate allocation
  gate and native rendering were not reached.
* `mise run test`: exit 1; four sprite-cache tests failed to initialize GPU
  testing. Complete log: `.raven/document-host-test-independent-mise-new.log`.
* The workflow's pinned `git archive` command into a fresh reference directory
  exited 128 because the object or path could not be resolved. Complete log:
  `.raven/document-host-test-independent-reference-new.log`.

Publication, native integration, further proofs, replay and native allocation
coverage remain open as described in `review.md`. No production code changed.

# Independent failure-diagnostic control, 2026-12-16

Verdict: **incomplete**. The test-summary gate accepted a successful summary
followed by a separate `FAIL:` diagnostic. `finished` now rejects standalone
`FAIL:` and `FAILED:` diagnostics, and `test_gate.py` checks both forms. This
strengthens summary validation; it does not establish native test coverage.
No production Odin source was changed.

From the repository root, set `ODIN_BUILD_ROOT=/private/tmp/document-host-independent-builds`,
resolve `root=$(python3 -B scripts/odin_paths.py)`, create a private run with
`mktemp -d "$root/run.XXXXXXXX"`, and set `TMPDIR`, `TMP`, and `TEMP` to it.
Run the commands below in the foreground and remove only that run afterward.

* `python3 -B odin/document_host/test_gate.py`: exit 0;
  `.raven/document-host-test-final-controls.log`.
* `mise exec -- python3 -B odin/document_host/check.py`: exit 1 after 20
  commands; `.raven/document-host-h2bttywn/commands.log` contains the full
  transcript and incomplete manifest, and `.raven/document-host-test-final-gate.log`
  records the wrapper exit. Lean, vectors, both 37-test tracked-memory suites
  and examples passed. Each suite reported 26 headless allocation ordinals with
  zero leaks and bad frees. The native dependency closure failed on rich paint
  and Gekko window, GPU and pasteboard; subsequent groups were not reached.
* `mise run test`: exit 1; four sprite-cache tests could not initialize GPU
  testing. Complete log: `.raven/document-host-test-final-mise.log`.
* The workflow's pinned `git archive` into a fresh reference directory exited
  128 because the object/path could not be resolved. Complete log:
  `.raven/document-host-test-final-reference.log`.

The publication, native adapter and rendering, additional proofs, replay and
native allocation findings remain open. The headless sweep is not a native
lifecycle fault sweep.

# Independent verification retry, 2026-12-16

Verdict: **incomplete**. No production code or test gates changed in this retry.
The existing focused controls exercised vector corruption, witness diagnostics,
allocation summaries, process failures, and rejection of fabricated native
markers; they do not establish the missing native or publication behavior.

From the repository root, set `ODIN_BUILD_ROOT=/private/tmp/document-host-independent-builds`,
resolve `root=$(python3 -B scripts/odin_paths.py)`, create a private directory
with `mktemp -d "$root/run.XXXXXXXX"`, and set `TMPDIR`, `TMP`, and `TEMP` to
that directory. Run the commands in the foreground and remove only that private
directory after they finish.

* The workflow's pinned `git archive` into a fresh reference directory exited
  **128**, because the object/path could not be resolved. Complete log:
  `.raven/document-host-test-fresh-reference.log`.
* `python3 -B odin/document_host/test_gate.py` exited **0**. Complete log:
  `.raven/document-host-test-fresh-controls.log`.
* `mise exec -- python3 -B odin/document_host/check.py` exited **1** after
  20 commands. Complete transcript and incomplete manifest:
  `.raven/document-host-7sfta69n/commands.log`; wrapper exit:
  `.raven/document-host-test-fresh-gate.log`. Lean, vectors, 37 tracked-memory
  tests in each mode, and the examples passed. The native dependency closure
  failed; Quint, replay, mutations, the separate allocation gate and native
  rendering were not reached.
* `mise run test` exited **1**: four of 40 sprite-cache tests reported
  `gputest.init: Unavailable`. Complete log:
  `.raven/document-host-test-fresh-mise.log`.

The publication, native adapter and rendering, additional proofs, replay and
native allocation findings in `review.md` remain open. A successful headless
allocation summary does not establish a native lifecycle fault sweep.

# Independent decimal-vector gate control, 2026-12-16

Verdict: **incomplete**. The Python vector checker previously accepted Python
integer spellings such as `+1`, `1_0`, and non-ASCII digits. It now requires
ASCII decimal tokens (negative decimal tokens still reach the unsigned-range
check). Added negative controls for each spelling. This is a format check, not
additional proof, replay, or native rendering coverage. No production code
was changed.

From the repository root, set `ODIN_BUILD_ROOT=/private/tmp/document-host-independent-builds`,
resolve `root=$(python3 -B scripts/odin_paths.py)`, create a private run with
`mktemp -d "$root/run.XXXXXXXX"`, and set `TMPDIR`, `TMP`, and `TEMP` to it.
Run each command in the foreground and remove only that run afterward:

* `python3 -B odin/document_host/test_gate.py`: exit 0; complete log
  `.raven/document-host-independent-decimal-controls.log`. An initial run
  failed because the first change misclassified negative numbers; the final
  run includes the correction.
* `mise exec -- python3 -B odin/document_host/check.py`: exit 1 after 20
  commands; complete transcript and incomplete manifest
  `.raven/document-host-8t0d_wsv/commands.log`, wrapper exit
  `.raven/document-host-independent-decimal-gate.log`. Lean, vectors, 37 tests
  in each optimization mode and examples passed. Both modes reported 26
  headless fault ordinals with zero leaks and bad frees. The native dependency
  check failed; Quint, replay, mutations, the separate allocation gate and
  native rendering were not reached.
* `mise run test`: exit 1; four sprite-cache tests failed with
  `gputest.init: Unavailable`. Complete log:
  `.raven/document-host-independent-new-mise.log`.
* The workflow's `git archive` into a fresh directory exited 128 because the
  pinned object/path could not be resolved; complete log:
  `.raven/document-host-independent-new-reference.log`.

Publication, native integration and adapter, remaining proofs, replay, native
allocation and the other findings in `review.md` remain open. The headless
allocation sweep does not establish native lifecycle coverage.


# Independent verification, 2026-12-16

Verdict: **incomplete**. No production or test source was changed in this pass.
The existing focused controls exercise gate failure diagnostics, vector
corruption, witness matching and allocation summary validation; they do not
prove the missing publication, native adapter, rendering or replay behavior.

From the repository root, set `ODIN_BUILD_ROOT=/private/tmp/document-host-independent-builds`,
resolve `root=$(python3 -B scripts/odin_paths.py)`, create a private run with
`mktemp -d "$root/run.XXXXXXXX"`, and set `TMPDIR`, `TMP` and `TEMP` to that
run. Execute each command in the foreground and clean up only the private run.

* The workflow's pinned `git archive` into a fresh reference directory exited
  **128** because the object/path could not be resolved. Complete log:
  `.raven/document-host-independent-current-ref.log`.
* `python3 -B odin/document_host/test_gate.py` exited **0**. Complete log:
  `.raven/document-host-independent-current-controls2.log`.
* `mise exec -- python3 -B odin/document_host/check.py` exited **1** after 20
  commands. The full transcript and incomplete manifest are in
  `.raven/document-host-k0tlczdo/commands.log`; the wrapper exit is recorded in
  `.raven/document-host-independent-current-gate2.log`. Lean, vectors, the
  examples and 37 tracked-memory tests in each of none and speed passed. Each
  mode reported 26 headless fault ordinals with zero leaks and bad frees. The
  native dependency closure failed on `rich_paint` and Gekko window, GPU and
  pasteboard. Quint, replay, mutations, the separate allocation gate and native
  rendering were not reached.
* `mise run test` exited **1**; four sprite-cache tests reported
  `gputest.init: Unavailable`. Complete log:
  `.raven/document-host-independent-current-mise2.log`.

The headless fault sweep does not cover native lifecycle allocations. The
publication, native integration, additional proofs, models and replay findings
in `review.md` remain open.
# Independent allocation callback control, 2026-12-16

Verdict: **incomplete**. The headless allocation scenario now requires exactly
one copy callback, in addition to a successful copy and the expected payload,
for the baseline and every injected allocation failure. This does not cover
native lifecycle allocation or the other outstanding review findings.

Run from the repository root with `ODIN_BUILD_ROOT=/private/tmp/document-host-independent-builds`;
resolve `root=$(python3 -B scripts/odin_paths.py)`, create a private run with
`mktemp -d "$root/run.XXXXXXXX"`, and point `TMPDIR`, `TMP`, and `TEMP` there.
Run these commands in the foreground and remove only that private run afterward:

* `python3 -B odin/document_host/test_gate.py`: exit 0; complete log
  `.raven/document-host-copy-isolated-controls.log`.
* `mise exec -- python3 -B odin/document_host/check.py`: exit 1 after 20
  commands. The complete transcript and incomplete manifest are in
  `.raven/document-host-sgeit68u/commands.log`; the wrapper exit is in
  `.raven/document-host-copy-isolated-gate.log`. Lean, vectors, examples and
  37 tracked-memory tests in each optimization mode passed. Each mode reported
  26 reached fault ordinals with zero leaks and bad frees. The native dependency
  check failed on `rich_paint` and Gekko window, GPU and pasteboard; Quint,
  replay, mutation, separate allocation and native rendering gates did not run.
* `mise run test`: exit 1; four sprite-cache tests reported `gputest.init:
  Unavailable`. Complete log: `.raven/document-host-copy-isolated-mise.log`.
* The workflow's pinned `git archive` to a fresh directory exited 128 because
  the specified object/path could not be resolved. Complete log:
  `.raven/document-host-independent-copy-reference.log`.

An earlier gate and repository test run used a wrapper that did not propagate
the private temporary environment; those results are not isolated verification.
Publication, native integration and adapter, remaining proofs and replay remain
open. No production code was changed.

# Independent arithmetic controls and verification, 2026-12-16

Verdict: **incomplete**. Added exhaustive small-domain controls to
`test_gate.py` for the independent checked-addition, stack, and fit references.
These cover zero, exact boundaries and clamping, independently of whether the
Lean vector generator emits a particular case. They do not prove the missing
Lean theorems or exercise the native implementation.

For reproduction from the checkout root, set `ODIN_BUILD_ROOT="$PWD/.raven/independent-build"`,
resolve `root=$(python3 -B scripts/odin_paths.py)`, create
`run_dir=$(mktemp -d "$root/run.XXXXXXXX")`, and export `TMPDIR`, `TMP`, and
`TEMP` to that directory. Run the following in the foreground, capture combined
output and exit status, then remove only the private run directory:

* `python3 -B odin/document_host/test_gate.py`: exit 0, including the new
  exhaustive controls. Complete log: `.raven/document-host-independent-new-controls.log`.
* `mise exec -- python -B odin/document_host/check.py`: exit 1 after 20
  completed commands. Complete gate transcript and incomplete manifest:
  `.raven/document-host-o92yfdd2/commands.log`. Lean, existing vectors, both
  37-test tracked-memory suites and examples passed. Native dependency closure
  failed on `rich_paint` and Gekko window, GPU and pasteboard; Quint, replay,
  mutations, separate allocation, and native rendering were not reached.
* `mise run test`: exit 1; four sprite-cache GPU tests reported
  `gputest.init: Unavailable`. Complete combined log with exit lines:
  `.raven/document-host-independent-tests.log`.
* The prescribed pinned `git archive` into a fresh reference directory exited
  128 because Git could not resolve the object/path; the same combined log
  records the failure. The fresh reference requirement remains unmet.

The gate's tracked headless allocation output is not a native fault sweep.
Publication, actual Darwin callbacks and rendering, the missing proof families,
publication traces, replay and mutation controls remain unverified and open.
No production code was changed.
