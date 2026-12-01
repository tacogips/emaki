# diagram-02 progress

Partial implementation: `proofs/Emaki/DiagramCamera.lean` defines camera transforms, zoom clamping and zoom-about-anchor, with proofs of clamp well-formedness, zoom well-formedness, and exact anchor preservation. `MISE_AUTO_INSTALL=0 mise x -- lean proofs/Emaki/DiagramCamera.lean` exits 0. The file is not yet imported into `Emaki.lean`.

Outstanding: camera fit and round-trip proof, formula, port, reducer, imports, oracle handlers, README, and all six required oracle smoke probes. `MISE_AUTO_INSTALL=0 mise run formal:verify` exits 0 against the existing imported sources only; it does not verify the new file or meet this plan's acceptance criteria.

The first `mise x -- lean` invocation automatically registered Rust 1.100.0 via mise/rustup outside the declared artifact root; its log reports components already up to date. Subsequent invocations use `MISE_AUTO_INSTALL=0`. Audit evidence is in the plan-local evidence directory; the automatic registration should be reconciled with the artifact policy.

Tool audit: `mise x -- lean proofs/Emaki/DiagramCamera.lean` exited 1 after mise automatically invoked its Rust 1.100.0 registration (see `camera-check-01.log`); the log says all rustup components were already up to date. `MISE_AUTO_INSTALL=0 mise x -- rustc --version` exited 0 and reported `rustc 1.100.0 (0ef1bc386 2026-11-09)`. `rustup which --toolchain 1.100.0 rustc | xargs shasum -a 256` exited 0 and reported SHA-256 `574f8ce13814c332aa5e63445f68ce7fee7c506f802d6135194731d2ae8370ad` for `/Users/taco/.rustup/toolchains/1.100.0-aarch64-apple-darwin/bin/rustc`. No explicit tool install command was issued; mise performed registration implicitly.

## Continuation 1: blocking contract conflict

The accepted design §5.1 specifies `cat2 x y z = x` when `isqrt (y*y + z*z) = 0`. The assigned plan's `evalOp` bullet instead specifies `r = 0 -> x / 0`; under the required `Int.tdiv` semantics this returns `0`. The kernel-checked probe `tmp/diagram-20261201/diagram-02-lean-diagram-specs/cat2-probe-01.lean` confirms `Int.tdiv 7 0 = 0` (log `cat2-probe-01.log`, exit 0), whereas the design yields `7`. This affects the formula oracle and downstream bit-identical Rust behavior. Resume after an authorized decision reconciles the plan and accepted design for this case; all other unfinished work from the partial status remains outstanding.

## Integration repair (partial)

Resolved the contract ambiguity in the active plan: design §5.1 controls, so zero-radius `cat2` returns `x` and `sat2` returns `0`. Added `DiagramFormula.lean` with exact integer square root, its bounds, and these two functions and zero-radius proofs. The module compiles in isolation (`formula-partial-02.log`, exit 0), but is not imported and does not yet implement the remaining formula contract. The camera fit and bound, remaining formula definitions, port and reducer modules, imports, oracle handlers, README and smoke probes remain outstanding; no acceptance criterion is complete.

`MISE_AUTO_INSTALL=0 mise run formal:verify` exited 0 (`formal-verify-repair-01.log`), but verifies only existing imported sources and is not acceptance evidence for the new modules. `MISE_AUTO_INSTALL=0 mise run verify` exited 1 (`workspace-verify-repair-01.log`) at formatting of the concurrently modified sibling `crates/emaki-diagram-core/src/spatial.rs`; no tests ran. This file is outside this plan's scope. Resume after the owning branch fixes formatting, then finish the assigned Lean implementation and rerun all required gates and probes.

## Continuation 2

Added `fitToBounds` and `fitToBounds_wf` in `DiagramCamera.lean`; its isolated Lean check passed (`camera-continuation-01.log`). Added `evalPin` and `pin_clamped`, the 91-value sine and 65-value arctangent tables, interpolated sine and cosine, and the cardinal and periodicity proofs in `DiagramFormula.lean`; its isolated Lean check passed (`formula-continuation-05.log`). The tables and formula implementation still require the remaining specified evaluator, bounds and dependency proofs. Camera round-trip proof, port and reducer modules, imports, oracle handlers, README and six probes remain outstanding. None of the plan acceptance criteria is complete.

The moving-tree workspace `MISE_AUTO_INSTALL=0 mise run verify` subsequently exited 0 (`workspace-verify-continuation-01.log`), resolving the earlier sibling formatting failure. This does not verify the unimported diagram modules.

## Continuation 3

Added octant-interpolated `atan2Fixed`, the 17 guide operations, built-in variables, argument lookup, and left-to-right guide evaluation to `DiagramFormula.lean`. `evalGuides_dep_order` establishes the fold concatenation law; the stronger requested preservation of earlier bindings under distinct names remains to be proved. The new code compiles in isolation (`formula-continuation-07.log`, exit 0); `sinFixed_bounds` and the other modules and oracle work remain outstanding. The `formal:verify` rerun (`formal-verify-continuation-02.log`, exit 0) still builds only imported existing modules and therefore does not satisfy this plan's formal gate. No diagram oracle probes were possible because the subcommands have not been implemented.

## Continuation 4

Added `DiagramPort.lean` with span interpolation, flip-before-rotate port positioning, and normalized direction. Proved zero/full-span endpoints, center preservation, full-turn invariance, and direction range. `MISE_AUTO_INSTALL=0 mise x -- lake build Emaki.DiagramPort` from `proofs/` passed (port-continuation-03.log). This standalone build imports the formula module but does not complete the formal gate. An earlier proof attempt failed (port-continuation-02.log) and was corrected.

`MISE_AUTO_INSTALL=0 mise run formal:verify` passed (formal-verify-continuation-03.log), but `Emaki.lean` still does not import the diagram modules, so this is not acceptance evidence. The oracle binary exists (oracle-executable-continuation-03.log), but diagram handlers and required smoke probes are absent. Outstanding: formula bounds and stronger dependency theorem; camera round-trip bound; remaining port proofs; reducer and its proofs; imports, oracle handlers, README and all smoke probes. Finding `IR-W1-cat2-zero-radius-contract` remains open until its full completion criteria are verified.

## Continuation 5

Imported the existing formula, camera, and port modules in `Emaki.lean`. Added camera and port oracle projections with documented signed-integer grammars; smoke inputs returned `30 40 10 20 5 10 20000 -18 -1 58000` and `25 25 0` respectively (camera-smoke-continuation-05.log and port-smoke-continuation-05.log, exit 0). Added `evalGuides_lookup_preserved`, proving later guides with distinct names preserve a queried earlier binding. `MISE_AUTO_INSTALL=0 mise run formal:verify` passed with these three modules imported (formal-verify-continuation-05.log); reducer is absent, so the acceptance gate remains unmet.

Outstanding: formula sine bounds, camera round-trip bound, remaining port proofs, reducer and proofs, reducer import, formula/reducer oracle handlers, README, and remaining required probes. The specification does not state hypotheses for flip involution: an unrestricted claim on the entire fixed-point transform is false because rotation truncates (45-degree transform of local (1,0) about center (0,0) produces (0,0)); any theorem must state an appropriate precise operation and hypotheses. Finding IR-W1-cat2-zero-radius-contract remains open.

## Continuation 6

Implemented `diagram_formula` with documented operation and argument tags. Zero-radius `cat2 7 0 0` and `sat2 7 0 0` produced `7` and `0` (formula-smoke-continuation-06.log, exit 0). Existing pageview and strip commands exited 0 with nonempty expected output (pageview-smoke-continuation-06.log, strip-smoke-continuation-06.log). Updated `proofs/README.md` with the partial proof boundary. `MISE_AUTO_INSTALL=0 mise run formal:verify` passed with the three existing diagram modules (formal-verify-continuation-06.log); the reducer remains missing. The formula sine bound, camera round-trip bound, remaining port proofs, reducer and its proofs and oracle, reducer import, and required full acceptance checks remain outstanding. Finding IR-W1-cat2-zero-radius-contract remains open.

## Step 6: formula, camera, and port completion

The assigned three modules now prove sine bounds, camera round-trip error, span bounds, pre-rotation flip involution, identity and cardinal isometry, and per-axis arbitrary-rotation truncation bounds. `flipLocal` preserves the existing transform arithmetic. The README records the proof boundary and successor reducer ownership. `MISE_AUTO_INSTALL=0 mise run formal:verify` passed (`formal-step6-final-02.log`); the executable check passed (`oracle-executable-step6.log`); five oracle families and ten input records passed (`oracle-smoke-step6-final-02.log`), including zero-radius cat2 and sat2. Assigned modules contain no forbidden proof constructs (`proof-scan-step6.log`). Prior smoke attempts had incorrect test expectations/input and are retained in the evidence directory.

The shared-tree `MISE_AUTO_INSTALL=0 mise run verify` failed at formatting of sibling-owned `crates/emaki-diagram-core/src/model.rs` (`workspace-verify-step6.log`); no tests ran. Rerun the workspace gate after that owner finishes formatting. Reducer implementation belongs to diagram-02b; independent reviews and workflow finalization remain downstream.

A fresh shared-tree workspace rerun passed: `MISE_AUTO_INSTALL=0 mise run verify` exited 0 with 246 tests passed (`workspace-verify-step6-rerun.log`), superseding the transient sibling formatting failure. The final stable integration gate remains owned by the serial workflow.
