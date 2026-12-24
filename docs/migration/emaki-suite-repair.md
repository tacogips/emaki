# Suite repair for the current Gekko

Design for slice `emaki-suite-repair`, base 4a77c454. That commit only moves `vendor/gekko` from f701f792 to 5a7fe71. Its parent, f707e219, is "the old tree" below. Line numbers refer to 4a77c454. This is maintenance: one confirmed test repair, a full inventory of the suite, and a repair at the cause for whatever else the inventory finds.

## 1. Blocker outside the slice

`vendor/gekko/vendor/raven` is checked out at b62f5e1, but Gekko 5a7fe71 pins c696bee. b62f5e1 is the revision the old Gekko pinned, so it is a leftover of the pin move. Two consequences:

- `git diff --name-only 4a77c454` lists `vendor/gekko` on an otherwise clean checkout. The gate reads that list and stops with `vendor pin or source changed: vendor/gekko` before it runs any task. Its attempt 3 did exactly that.
- No role may edit `vendor/`, so no role can repair it.

The owner of the workflow has to run this in the checkout, before the gate:

```sh
git -C vendor/gekko submodule update --init --checkout vendor/raven
```

c696bee is already in the local object store. The nested tree has no local edits. Everything else in this slice can proceed without it.

## 2. Verified state

| Fact | Evidence |
| --- | --- |
| `TYPED_SCROLL_UP` and `TYPED_BOTTOM_SCROLL` are `f64` | `tests/viewer_source/consumer/consumer_test.odin:62`, `:63` |
| They are passed to `vertical, horizontal: i32`, so the package does not compile | `consumer_test.odin:258`, `:284`; `vendor/gekko/window/synthetic.odin:93` |
| **The failure is old.** The old tree with Gekko f701f792 gives the same two errors. The rest of its `native` stage passes | clone made by `base_copy.sh`, section 4 |
| Gekko did not change this call. `synthetic.odin` is identical at both pins, and the `i32` signature dates from the first window commit, 1aec62e | `git -C vendor/gekko diff f701f792 5a7fe71 -- window/synthetic.odin` |
| With the constants typed `i32`, every stage of `verify:viewer-source` passes on Gekko 5a7fe71 | scratch copy: boundary, policy, lean, quint, replay, mutants, native, native-mutants |
| The repaired consumer also passes on the old Gekko | scratch copy, `-o:none`, 3 tests |
| No other test or program package has an unexplained compile error | sweep of 408 targets, below |
| `verify:viewer-source` already exists and is already in `[tasks.test]` | `mise.toml:2310`, `:257` |

The sweep built every directory under `odin`, `tests` and `examples` that has a `@(test)` or a `main`, with default flags. 18 targets failed. One is the known failure. The other 17 report a missing collection, define, generated file or entry point that such a plain build does not supply. I read their errors but did not run their tasks. The inventory decides whether any of them is a real failure.

Compiling is not running. Failures at run time are still unknown, and finding them is the point of section 4.

### A weakness in the same test

The scroll in phase 2 is meant to leave the pinned bottom, so that phase 3 can prove a kept anchor. Nothing checks that it did. With `-300` instead of `300` the test still passes, because a view pinned at the bottom also keeps its top row. The repair therefore adds the missing assertion. It removes and loosens nothing.

## 3. User journey, invariants and boundaries

Journey: a developer on a clean checkout runs a task of the suite and gets a result that describes the product, not a stale harness.

- **R1** A repair changes the cause. No check, trace, theorem, mutant, task or dependency is deleted, skipped, retried or loosened.
- **R2** An expected value changes only with evidence from outside the code under test: the Rust reference, a proof, a hand calculation or a documented platform rule. The notes quote it.
- **R3** Each failure is labelled `old` or `new Gekko`, and the label comes from running the same task on the old tree.
- **R4** A row in the inventory counts only for the sources it ran on.

Package boundaries and public API do not change. The confirmed repair touches one test file and no production code. The slice is marked as maintenance in the gate, so that is allowed. Metal and window code stays in Gekko. No Lean or Quint work is needed, because no state or arithmetic changes.

Ownership in the test: `bottom_row` is a clone made with `p.alloc`, and the existing `defer` frees it. It has to be a clone, because `typed_top_row` returns `p.last`, which the next call frees.

## 4. Inventory method

Two scripts are ready in the notes directory `notes/emaki-suite-repair`. I ran both.

`inventory.py CHECKOUT RESULTS [--workers 2] [--budget SECONDS] [TASK ...]`

- Reads `mise.toml` and finds 113 direct dependencies of `[tasks.test]`, 162 tasks with the indirect ones.
- Runs each task once, after its dependencies, as `mise run --force --skip-deps TASK`. Without `--skip-deps`, two invocations would rebuild `.raven/raven` while the other executes it. `--force` matters for `build:cli`, which mise otherwise skips when its outputs are current.
- Appends time, task, exit code, seconds, source digest, command and log name to `results.tsv`. The digest covers the checked out submodule revisions and leaves out `docs`.
- Records a task behind a failed dependency as `BLOCKED`. That is not a run.
- Can be repeated until it prints `remaining 0`. `--budget` stops new tasks from starting, which suits a limited command time.
- Kills its running tasks when it is told to stop, and records them as `STOPPED`. That is not a run either.
- Exits 1 on any failure, block or remainder, and 2 if sources changed during the run.

`base_copy.sh CHECKOUT DEST` clones the old tree with Gekko f701f792 and Raven at their recorded pins. It uses shared object stores and leaves the checkout alone. Run `inventory.py` on it with `MISE_TRUSTED_CONFIG_PATHS` set to DEST.

### Focus and visible windows

I searched the 162 tasks for activation. Every `smoke:*` and `manual:*` task, which are the ones that start the interactive apps, is outside the set. Three points need care:

| Task | What it does | Decision |
| --- | --- | --- |
| `verify:composer`, reached also by `test:composer` | orders a real window with `nonactivating = true` and fails if it becomes active or key (`odin/composer/check.py:88`, `odin/composer/journey/main.odin:397`) | run |
| `test:workspace-host` | its drain probe opens a 320×180 utility panel with `activate = false` and watches for activation (`tests/workspace_drain/main.odin:332`) | run, it is a gate task |
| `test:macos-activation` | tests the activation helper with the launch calls patched | run |

So I found no dependency that has to be left out. If a task turns out to activate anything, stop it, record it under "not run" with the reason and go on.

`[tasks.test]` also has 14 `run` commands of its own (`mise.toml:258`). They are not dependencies. Run them after the inventory if time allows, otherwise list them as not run.

### Results so far

These ran on the unrepaired base with an earlier version of the runner, without `--force`. They are orientation, not evidence for the final tree: `builds:prepare`, `build:port-raven`, `test:macos-activation`, `verify:workspace-wake`, `test:pdf-window` and `test:video-pass` (251 s) exit 0. `test:workspace-host` was stopped by my command time limit after more than 14 minutes, while other builds shared the machine. All test packages it had finished by then passed, but the task has no result.

## 5. Repair procedure for each failure

1. Read the complete log and find the first failing command.
2. Run the same task on the old tree. Fails there with the same cause: `old`. Passes there: `new Gekko`, and name the Gekko commit or changed line. A different cause means two failures.
3. Decide what is wrong: a stale harness, a test, the product or the machine. A missing tool or no network is a machine problem. Report it, do not work around it.
4. Fix the smallest cause. A stale file list in a harness gets the missing file. A product bug gets a product fix and a test that fails without it.
5. Run the task again by name, then every task that reaches a changed file.
6. If the fix needs a new API, a Gekko change, a design decision or more than about 100 production lines, leave the check failing and record a follow-up with the evidence.

A failure that comes and goes is a failure. Find the race and do not record only the run that passed. A lower load is not a fix.

## 6. Files

| File | Change |
| --- | --- |
| `tests/viewer_source/consumer/consumer_test.odin` | repair of section 7 |
| other files | only as section 5 requires, each listed in the notes |
| `mise.toml` | no change expected |
| `docs/migration/emaki-suite-repair.md` | the implementer adds a results section |

The task keeps its current content, and its entry in `[tasks.test]` stays:

```toml
[tasks."verify:viewer-source"]
depends = ["build:port-raven"]
description = "Verify live source replacement in the running viewer: policy, Lean, Quint replay, mutation controls and hidden native runs"
run = "python -B tests/viewer_source/check.py"
```

## 7. The confirmed repair

`notes/emaki-suite-repair/consumer_test.patch` holds the complete change, and `git apply --check` accepts it:

- `TYPED_SCROLL_UP :: i32(300)` and `TYPED_BOTTOM_SCROLL :: i32(-10_000_000)`. The values stay the same. Both are whole numbers inside the `i32` range, so the type change loses nothing.
- `Typed_Probe` gets `bottom_row: string` and `scrolled_up: bool`.
- Phase 2 clones the top row before the scroll and keeps the result of `send_synthetic_scroll`.
- Phase 3 requires `kept` to be an earlier row than `bottom_row`. Both have the form `twoNN word` with two digits, so string order is row order.
- The test expects `scrolled_up`, and the `defer` frees `bottom_row`.

## 8. Acceptance

| Check | Expectation and where it comes from |
| --- | --- |
| Scroll up by 300 | A probe copied `two59 word` at the bottom and `two44 word` after the scroll. That is 15 rows, or 300 points at 20 points a row. The assertion asks only for an earlier row, so it does not depend on the font. |
| Scroll down by 10,000,000 | Entry two has rows 00 to 79, so the last row is `two79 word`. The existing check in phase 9 requires it. |
| `verify:viewer-source` | exit 0, all eight stages `PASS`, consumer 3 tests in both modes |
| Gate tasks | exit 0 for all seven, then `verify:viewer-source` |
| Inventory | `remaining 0` on the final sources, or each open row explained |

Mutation controls on the repaired test. I ran all three in a scratch copy. Repeat them there, never in the checkout.

| Control | Required result |
| --- | --- |
| `TYPED_SCROLL_UP` = `i32(-300)` | fails at `p.scrolled_up`. Without the new assertion this survives. |
| `TYPED_BOTTOM_SCROLL` = `i32(10_000_000)` | fails at `p.bottom_kept` |
| Both constants back to `f64` | two compile errors, at the two calls |

The restored file must pass again. Any other repair gets its own control: undo the fix and see the check fail for that reason.

## 9. Implementation steps

1. Read this file and `AGENTS.md`. Set `N` to the notes directory. Check section 1 with `git -C vendor/gekko status --short`. If it still prints ` M vendor/raven`, say so in the notes and in the final report. Do not touch `vendor/`.
2. Apply the repair: `git apply "$N/consumer_test.patch"`.
3. Copy `odin`, `tests` and a link to `vendor` into `$TMPDIR` and repeat the three controls and the restored run there.
4. Run `python3 -B "$N/inventory.py" . "$N/inventory" --budget 400` in the foreground and repeat until it prints `remaining 0`. Edit no source while it runs. Never start another `mise` command in the checkout at the same time. `--budget` does not shorten a running task, and `test:workspace-host` alone can take more than 10 minutes. Use a command session that you can poll until it exits, with a limit of two hours, not one that is cut off after 10 minutes.
5. For the first failure, make the old tree with `"$N/base_copy.sh" . "$TMPDIR/old"`. Run failing tasks there by name with results in `"$N/inventory-old"`.
6. Repair every failure as in section 5.
7. After the last source change, run the complete inventory again. The digest has changed, so the runner starts over by itself. If time does not allow that, run at least the gate tasks, `verify:viewer-source` and every task that reaches a changed file, and mark the other rows as results of the earlier sources.
8. Write `$N/implementation.md`: one row per task with command, exit code and duration. Then each failure with its first failing command, cause, label, proof on the old tree and repair. Then the tasks not run with reasons, the follow-ups, and the state of the section 1 blocker.
9. Add a short results section to this document. Check that `git status --short` shows only intended files.
10. Remove the scratch copies and their Raven homes. `readlink .raven` in each copy names its home. Remove only homes you created.

## 10. Gekko gaps and duplicates

No new gap. The repair uses `send_synthetic_scroll` as pinned. No code duplicated between Emaki and Bukko came up in the files read here.

## 11. Left open

- Adopting `region_blur`, unattended resident windows and unattended status items.
- The `smoke:*` and `manual:*` tasks, which need a visible or active app.
- The stack lifetime warning for `rich_editor.prepare` at `odin/workspace_host/draw.odin:190`. It is a warning, no check fails, and I did not look into it.
- Phase 8 of the consumer starts at the bottom already when its scroll is made too small, so that scroll is only a precondition. Phase 9 still checks the row.
- Work that section 5 step 6 turns into a follow-up.

## 12. Limits of this design

The complete suite has not been run, on either tree. The scratch stages ran through a driver that calls the stage functions of `check.py`, in four parallel groups, not through mise. In that scratch copy `boundary` and `lean` first failed because `.raven` was a plain directory. They passed after `cli/build_paths.py` linked it. Those stages used the repaired constants without the new assertion. The consumer package with the complete patch passed separately in `-o:none` and `-o:speed`.

## 13. Results (implementation, 2026-12-24)

### Inventory

All 162 tasks reached from `[tasks.test]` ran. On the sources with the first two repairs, 161 exited 0. `verify:typeset` failed. It passed when rerun after its repair. The 14 `run` commands of `[tasks.test]` also exit 0 on the final sources. After the last change, which touches only `odin/typeset/*_test.odin`, `verify:typeset`, `verify:packages`, `verify:viewer-source` and `test:rich-layout` were rerun and exit 0. The other 158 inventory rows were not.

### Failures and repairs

All three are old: each reproduces on the old tree (f707e219 with Gekko f701f792). None is caused by the new Gekko.

| Failure | Cause | Repair |
| --- | --- | --- |
| `verify:viewer-source`: two compile errors | `f64` constants passed to `send_synthetic_scroll(i32)` | Section 7, plus the missing assertion that the scroll up happened |
| `verify:workspace-video`: `--focus Reader` reads a page with no ink | A sampled turn polled finished pages after its readback, so the older frame passed as finished | `consumer/video.odin`: a sampled turn does not poll, as `book_pixels.odin` already does |
| `verify:typeset`: deadline, cancellation, signal and wait-failure tests get `Pages` under load | The compiler can finish before the first poll. The provider acts only while the child runs, as `Config.cancel` documents, so the product is right | Those cases run a child that cannot finish first (`stall_compiler`, `sleep 30`). Expected values are unchanged and retries use the pinned compiler |

Controls: with a 2 s delay before the first poll, 5 of the 85 typeset tests fail on the old tree and with the old tests, and all 85 pass with the repair. The three controls of section 8 behave as stated.

### Left open

- The section 1 blocker is cleared: the workflow owner moved `vendor/gekko/vendor/raven` to c696bee, the revision Gekko pins. The results above were measured with b62f5e1. With c696bee only `verify:packages` and `verify:viewer-source` are rerun by the implementer; the notes record their exit codes.
- `an_attached_duplicate_joins_the_single_flight` (`cache_test.odin`) still relies on a 250 ms delay against a 700 ms hold. It did not fail.
- The design said no production change was expected. The only change under `odin/` outside tests is in the offscreen consumer driver.
- Section 11 is otherwise unchanged.
