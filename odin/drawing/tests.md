# Drawing canvas test record

> Historical migration record. Test results and paths describe the checkout used for this review cycle.

Package `drawing`, Odin dev-2026-12, macOS. Contract: [design.md](design.md).
Build record: [implementation.md](implementation.md).

## Status: NOT VERIFIED — no check was executed

In this test stage the shell refused every `odin` call ("requires approval",
including `odin version`), as it did for the implementation stage. I did not
override the sandbox. So **nothing was compiled, proved, model-checked,
replayed or run**, in debug or in speed. No pass is claimed. No log exists under
`.raven` for this stage.

| Check | Status |
| --- | --- |
| `odin test` debug (`-debug -vet`, bad-memory fail) | not run |
| `odin test` speed (`-o:speed -vet`) | not run |
| `odin build odin/drawing/replay` debug / speed | not run |
| `.raven/raven lean prove proofs/Canvas.lean` | not run |
| `.raven/raven quint check drawing.qnt` | not run |
| `quint test ... --match '_run$'` and ITF replay | not run |
| `RAVEN_RUNNER=... quint test ... safe` | not run |

## What this stage did

* Read AGENTS.md, design.md and implementation.md.
* Desk-reviewed all of `drawing.odin` against the design: edit/cursor history
  (capacity invariant across add, delete, clear, undo, redo and redo pruning),
  stage-then-commit atomicity, ownership on prune and destroy, restore ID
  ordering, numeric policy. No logic defect found.
* One speculative compile fix in `drawing.odin` (`free_kind`): the combined
  case `case Rect, Ellipse, Line, Arrow, nil:` was split into `case nil:` and
  `case Rect, Ellipse, Line, Arrow:`. I was not sure Odin accepts `nil` inside
  a multi-type case; the split is valid either way and changes no behavior.
* Did not add test code. The 28 tests in `drawing_test.odin` already include
  the requested categories (the three transcribed Rust tests; boundary tests
  for boxes, camera, IDs and nonfinite values; deep-ownership and aliasing
  tests; fail-the-n-th-allocation tests for init, restore, add, delete and
  clear; undo/redo with allocation failing; a randomized differential run
  against a snapshot-stack reference). Adding more code that cannot be compiled
  risks breaking the whole test package, so extra tests wait for a first
  green build.

## Coverage gaps to consider after the first build

* The differential reference lives in the same test file as the code it checks,
  so it is independent in logic but not in authorship. Rust-output fixtures
  from the coordinator's differential harness would be stronger.
* The Quint/replay integration has never run. Expect first-run failures there
  (see "Likeliest trouble spots" in implementation.md).
* Speed-mode only matters for float evaluation order and inlining of
  `#force_inline` helpers. Compare the debug and speed results.

## Commands (run from the repository root, each to completion)

Keep stdout, stderr, the command and the exit status of each under `.raven`.

```sh
mkdir -p .raven/logs
odin test odin/drawing -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-debug
odin test odin/drawing -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-speed
.raven/raven lean prove odin/drawing/proofs/Canvas.lean
.raven/raven quint check odin/drawing/drawing.qnt
traces=$(mktemp -d .raven/drawing.XXXXXXXX)
quint test odin/drawing/drawing.qnt --match '_run$' --backend typescript --seed=12345 --out-itf "$traces/{test}.itf.json"
odin build odin/drawing/replay -debug -vet -vet-packages:main -out:.raven/drawing-replay-debug
.raven/drawing-replay-debug "$traces"/*_run.itf.json
odin build odin/drawing/replay -o:speed -vet -vet-packages:main -out:.raven/drawing-replay-speed
.raven/drawing-replay-speed "$traces"/*_run.itf.json
RAVEN_RUNNER=odin/drawing/replay .raven/raven quint test odin/drawing/drawing.qnt safe 100 60 12345
```

`mise.toml` already defines `test:drawing` with these steps (plus
`parity:drawing`). The coordinator runs it with `mise run test:drawing`.
