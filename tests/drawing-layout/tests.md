# Drawing layout test evidence

## Status: NOT VERIFIED BY EXECUTION

Every command I tried in this node (`mise exec -- python -B tests/drawing-layout/check.py`, `python3 -B -m py_compile`, `odin`, `lean`) was refused for approval. Nothing below was compiled, proved or run. The command node must run the check itself and treat any failure as a repair item.

Reproduce from the checkout root:

    mise exec -- python -B tests/drawing-layout/check.py

Success looks like `drawing-layout check: PASS; log=.raven/drawing-layout-<id>/check.log` and `status=0` in `.raven/drawing-layout-check.log`. The per-run directory holds `logs/NN-*.stdout|stderr`, `bin/`, `lean/`, `vector-cases.txt` and `vectors.lean.txt`.

## Static review (done, by reading and grep)

| Check | Result |
| --- | --- |
| Fixture `tests/drawing-layout/fixture/layout.odin` sha256 | `9c4afd0d…cd354`, matches the pinned digest |
| `layout.odin` has exactly one `math.floor(w)` and one `math.floor(h)` | confirmed (lines 206 and 207) |
| No `make/new/append/delete/free`, `context.allocator`, `samples`, `gekko/ui` or package-level state in `layout.odin` | none found by grep |
| New test names in `layout_gekko_test.odin` equal `NEW_TESTS` in `check.py` | 9 of 9 |
| The 7 existing tests named in `EXISTING_TESTS` exist | 7 of 7 |
| `layout_gekko_test.odin` starts with `#+test` | yes (it also has `#+build darwin` on line 2) |

## Tester node retry (still not executed)

`mise exec -- python -B tests/drawing-layout/check.py` and `mise exec -- lean --version` were refused for approval again, so there are no compile, proof, test, comparison or leak results. The previous recorded run, `.raven/drawing-layout-hve302jn`, passed the source, dependency and Raven build gates. It failed at `06-lean-prove` on `by_contra` at `Adapter.lean:72`. The implementer has since replaced that with `Classical.byContradiction`.

Read-only review of `Adapter.lean` (not a proof check):

- **`omega` and nonlinear terms:** Each use treats `N / D * D`, `D * (N / D)`, `T * D`, `256 * E * D` and `B * D` as atoms. `div_sandwich`, `visible_iff` and `residual_iff` add bridging equalities (`e1`, `e2`, `h`) that relate the atoms, so the `omega` steps look sound.
- **`threshold_iff`:** The contradiction branch has what it needs: `N / D + 1 ≤ T`, `(N / D + 1) * D ≤ T * D`, `T * D ≤ N` and `N < (N / D + 1) * D`.
- **`fit_iff`:** `rw [← h]` rewrites `(L + 16) * D ≤ N` into `L + 16 ≤ surrogate N D`. `omega` then closes the goal with `surrogate N D` as an atom.
- **Lemma names:** `Nat.div_le_div_right`, `Nat.mul_div_cancel`, `Nat.mul_le_mul_right`, `Nat.div_eq_of_lt` and `Nat.div_add_mod` are the names I expect to exist, but I haven't checked them against 4.36.0. If one is wrong, `lean-prove` fails there.
- **Vectors:** `main` prints `HEADER`, then keyed `V` or `I` rows, then `END|n`. `check.py` requires each of those, rejects duplicate keys and requires the `END` count to equal the row count.

Gates in `check.py` that fail closed (read from the source): the fixture digest, exactly one `math.floor(w)` and one `math.floor(h)`, forbidden allocation constructs and package state, the new test names against `NEW_TESTS`, the `Finished N tests` count for debug and speed, a lemma-presence and axiom-allowlist check on the proofs, per-group comparison counts with a hit-check requirement, the Lean-to-Odin join with duplicate and missing rows rejected, and two single-line mutants (`floor(w)` to `ceil(w)` and `floor(h)` to `ceil(h)`). Each mutant is required to fail the full comparison.

Gaps I would close once commands run:

1. Run the check twice to confirm the digest and the counts are stable.
2. Confirm in the debug test log that leak tracking prints no leak report.
3. If the height mutant survives, add height cases rather than loosening the gate.

## Update (retry 7)

The `floor(h)->ceil(h)` mutant described below survived because it is output-equivalent (the viewport height feeds no returned field). `gate_mutant_height` now mutates `canvas_h := h - l.toolbar_h` to use `math.floor(h)` instead. See implementation.md, "Retry 7". Not yet run; unverified.

## Change I made

`tests/drawing-layout/check.py` now has a second semantic mutant, `gate_mutant_height`. It changes `math.floor(h)` to `math.ceil(h)` in an isolated copy and requires the full comparison to exit 1 with `END compare FAIL`. The first mutant only exercised the width path. I did not modify production or any existing test.

## Unverified risks, in the order I expect them to fail

1. **Lean proofs.** I couldn't check the lemma names or `omega` steps against 4.36.0 (`lean-prove`, `lean-checked`). The `Checked.lean` examples restate each theorem with explicit types, so a weakened theorem should fail there.
2. **`odin test` output format.** `gate_native_tests` parses `Finished N tests` and the `[emaki_drawing_window.<name>]` lines. A different format fails closed, but it would be a false failure.
3. **Collection import.** The `-collection:prod=` import goes through symlinked sibling packages in `isolated_copy` and the mirror.
4. **Height-mutant detection.** I assumed the height-decision group trips on `ceil(h)`. If the mutant survives, the gate fails with "survived the full comparison". That would show the comparison is too weak, so strengthen the height cases rather than loosening the gate.
5. **Vector key `w:1098:0:p`.** `directed_vector_checks` assumes the key means the predecessor of the center. If the Lean key encoding differs, that check gives a false failure.
6. **`ODIN_BUILD_ROOT`.** `check.py` points it at the run's evidence directory, so scratch lives under `.raven/`. That matches the task's rule to keep scratch out of the home directory.

## Not done

- No leak-tracking result, debug or speed test count, comparison count, or mutant record.
- No independent run of the Lean proofs or the Lean-to-Odin join.

## Tester node retry 4 (still not executed)

`mise exec -- python -B tests/drawing-layout/check.py` was refused for approval again, so nothing here was compiled, proved or run. The last recorded run, `.raven/drawing-layout-eqpo4n4f`, passed the source, dependency, Lean and both native-test gates (16 tests each). It failed the frozen comparison at `display`, size 1100 x nextup(76).

Read-only review of the `display_group` fix in `compare/main.odin`:

- It makes one host per size and predicts the controller refusal from the frozen canvas bounds, using the f32 strict-advance rule.
- `display.failed` is now expected to equal that prediction, and layout and hits are still compared.
- I found no defect by reading, but this is not evidence.

Still unverified: the regex fix for the debug test report, the speed-mode tests, the frozen comparison, the Lean-to-Odin join and both mutants. Run the check from the root and treat any failure as a repair item. I did not modify production.

## Tester node retry 5 (still not executed)

`mise exec -- python -B tests/drawing-layout/check.py` was refused for approval again (it needs approval, and a variant that used shell redirection was blocked before it ran). There are no new compile, proof, test, comparison or leak results. I did not modify production.

The last recorded run, `.raven/drawing-layout-ndklw0tn`, passed the source, dependency, Lean and both native-test gates (16 tests each, leak tracking on). It failed the frozen comparison with `group display: cases=34 expected 36`.

Read-only review of the Retry 5 fix in `compare/main.odin` (`display_group`, around lines 446-452):

- When the host refuses the canvas bounds at scale 2, the loop breaks. The fix adds one case for the skipped scale-1 resample, so each size counts 2 cases and the total is 18 x 2 = 36.
- Only `nextup(76)` is refused, so before the fix the total was 34 (36 minus the one skipped case). That matches the logged count, so the diagnosis is consistent.
- Weak point: the counter is bumped by hand, not by a real comparison. If a second size became refused, the count would still hold, but the scale-1 comparison would be silently skipped. The `display.failed` check against the frozen prediction does catch any disagreement over which sizes are refused, so the risk is limited to cases where both implementations agree on a refusal.
- Suggested strengthening once commands run: have the driver print the number of refused sizes, and have `check.py` require it to equal 1 (`nextup(76)`).

Still unverified, and never completed in any run: the frozen comparison, the Lean-to-Odin join, the `floor(w)` to `ceil(w)` mutant and the height mutant. Run the check from the root and treat any failure as a repair item.

## Tester node, latest retry (still not executed)

`mise exec -- python -B tests/drawing-layout/check.py` was refused for approval again. Nothing was compiled or run in this node. I changed no files except this one, and no production code.

Latest recorded run: `.raven/drawing-layout-swpy4u1s` (`status=1`, 285.9 s).

| Gate | Result in that run |
| --- | --- |
| sources, dependencies | PASS (fixture `9c4afd0d…`, closure 78 files) |
| lean-proofs | PASS (8 theorems, axioms `Classical.choice`, `Quot.sound`, `propext`) |
| native-tests-debug, native-tests-speed | PASS (16 tests each, leak tracking on) |
| frozen compare (clean copy) | binary exit 0, 28,369 cases, 0 mismatches. `check.py` then failed with `compare totals are incomplete` |
| compare on checkout, Lean-to-Odin join, mutants | not run |

That failure came from the checker, not from production or the comparison. The old `check.py` required 36 display resizes, but 2 of the 18 sizes are refused by the controller and skip the scale-1 resample. The run reported `display_resizes=34`.

Read-only review of the current fix:

- **`compare/main.odin`:** a refused size counts the skipped scale-1 resample as a case and increments `display_skipped`. So the display group is still 36 cases, and `TOTAL` now prints `display_skipped=<n>`.
- **`check.py`:** it requires `skipped == DISPLAY_REFUSED_SIZES (2)` and `resizes + skipped == 36`. With the old data that gives 34 + 2 = 36, which is consistent.
- **Remaining weak spot:** `DISPLAY_REFUSED_SIZES = 2` is a hard-coded count. A change in which sizes are refused fails the gate loudly, which is the intended behavior. It is not a skipped comparison.
- **Coverage gap:** for the two refused sizes, `display.scale_independent` and the controller bounds checks are skipped. Layout and hits are still compared at scale 2.

First thing to confirm on the next run: `GROUP name=display cases=36` and `TOTAL ... display_resizes=34 display_skipped=2`. After that, gates 14 onward (checkout compare, vector join, `floor(w)` and `floor(h)` mutants) have never completed and should be read from the log.

## Tester node, retry 8 (still not executed)

`mise exec -- python -B tests/drawing-layout/check.py` was refused for approval again, including a variant with output redirection. There are no new compile, proof, test, comparison or leak results. I did not modify production or any other file.

Retry 8 changed `DIRECTED_WIDTHS` (now 15 values reaching all 14 row counts), added per-row `HEIGHT rows=R canvas_invalid=A canvas_valid=B` output, and made `display_group` build a fresh host for the scale-1 resample of a controller-refused size. `check.py` now requires `display_skipped == 0` and `display_resizes == 36`.

Unverified, in the order I expect failures:

1. The Lean vector key count grew with the new widths, so the join may disagree with the Odin row count.
2. The `HEIGHT` lines may not show both `canvas_valid` and `canvas_invalid` at each row threshold.
3. The nil-host path in `display_group` after a failed `host_make_demo`.
4. The `display_skipped == 0` requirement: if the fresh-host path regresses to skipping, the gate fails closed.
5. The checkout comparison, the Lean-to-Odin join and both mutants (`floor(w)` to `ceil(w)`, residual `floor(h)`) have never completed in any recorded run.

The command node must run the check from the repo root and treat any failure as a repair item. Look for `GATE semantic-mutant-height: PASS` and `AGGREGATE EXIT 0`.
