# Integrated release regression repairs

Pending independent Neon design approval. Source edits are deferred to
implementation; this document records the verified defects on the current
integrated candidate, the exact minimal repairs within scope, and the required
verification gates.

## Scope and invariants

Only the following files are in scope for this repair:

- `docs/migration/emaki-repair-release-controls.md`
- `odin/workspace_host/consumer/lasso_test.odin`
- `odin/workspace_host/consumer/reload_test.odin`
- `odin/document_host/continuity_test.odin`
- `odin/viewer_source/viewer_source.qnt`
- `tests/viewer_source/consumer/consumer_test.odin`
- `tests/rich_layout_integration/clamp_test.odin`

Constraints across all four repairs:

- Preserve all production code, package boundaries, pinned submodules, vendored
  sources, task wiring, test declarations, reviewed test counts, fixtures,
  negative controls, and seeds unchanged.
- Never fix a failure by skipping checks, weakening invariants, increasing
  retries, changing seeds, or treating errors as passing.
- Run all verification offline under private run directories created via
  `scripts/odin_paths.py` and `.raven/raven builds run`, with zero leaks or
  invalid frees (`ODIN_TEST_FAIL_ON_BAD_MEMORY=true`).

## Current candidate inspection and root causes

All four defects observed on the previous integrated candidate were verified
against the current checkout and remain present.

### 1. Consumer test compilation blocking `verify:scan-reader` and `verify:code-ime`

- **Observed failures**:
  - `verify:scan-reader` passed 96 of 98 steps and failed `host-test-consumer-none`
    and `host-test-consumer-speed`.
  - `verify:code-ime` passed its Lean proof, Quint model/replay, `code_ime` unit
    tests, all 6 mutation controls, and `code-ime-{none,speed}` selector fixtures,
    then failed in `tests/code_ime/check.py` `run_pixels`.
- **Verified current root cause**:
  `odin test odin/workspace_host/consumer` aborts at compile time on two errors:
  1. `odin/workspace_host/consumer/lasso_test.odin` lines 88 (`drag`) and 98
     (`open_stroke_painted`) slice non-addressable by-value array parameter
     `c: [4][2]f64` as `c[1:]`, producing `Cannot slice array, value is not addressable`
     and `Undeclared name: at`.
  2. `odin/workspace_host/consumer/reload_test.odin` line 262 (`reload_resize`)
     assigns `height: int` directly to `s.m.height` (`f64` in
     `vendor/gekko/window/types.odin:130`).
  Because `tests/code_ime/check.py` `run_pixels` invokes
  `odin test odin/workspace_host/consumer` filtered to
  `main.marked_code_pixels_at_1x,main.marked_code_pixels_at_2x` in `none` and
  `speed` modes, pixel behavior has not yet executed and must be explicitly
  verified after compilation is restored.
- **Minimal repair**:
  - In `odin/workspace_host/consumer/lasso_test.odin` lines 88 and 98, replace
    `for at in c[1:] {lasso_pointer_at(s, .Move, at, token)}` with indexed
    iteration `for i in 1 ..< len(c) {lasso_pointer_at(s, .Move, c[i], token)}`.
  - In `odin/workspace_host/consumer/reload_test.odin` line 262, convert
    `height` explicitly: `s.m.height, s.m.pixel_h = f64(height), height * int(s.m.scale)`.
  - Keep all test names, assertions, pixel checks, and memory checks intact.

### 2. Real failures in `verify:viewer-source` (`boundary`, `quint`, `native`)

Inspection of `tests/viewer_source/check.py` confirms that none of `boundary`,
`quint`, or `native` are intended negative tests; all three are real failures
still present in the current checkout:

1. **`boundary`**: `odin/document_host/continuity_test.odin` begins with
   `package document_host` and lacks the `#+test` build tag. When
   `tests/viewer_source/check.py` runs
   `.agents/skills/odin-package-design/scripts/deps.py odin/document_host/native --collection emaki=odin --forbid-tests-under odin --require odin/viewer_source`,
   it rejects `continuity_test.odin` as test source compiled into production.
   - **Minimal repair**: add `#+test` at line 1 of
     `odin/document_host/continuity_test.odin`.
2. **`quint`**: `tests/viewer_source/check.py` runs each of the 12 `WITNESSES`
   with `quint run odin/viewer_source/viewer_source.qnt --invariant=<witness> --max-steps=40 --max-samples=20000 --seed=12345`
   and requires exit code `1` (violation reported, proving reachability).
   `witness_no_publish_clear` (`not(op == "publish" and prePending and not(pending))`)
   exited `0` even though `originTest` (`odin/viewer_source/viewer_source.qnt:414`)
   reaches it. In `action step` (`odin/viewer_source/viewer_source.qnt:264-290`),
   duplicate boolean literals in `Set(...)` (such as `Set(true, true, true, false)`,
   `Set(false, false, false, true)`, `Set(true, true, false)`, `Set(false, true, true)`,
   and `Set(false, true, true, true)`) deduplicate to `Set(false, true)` (50/50),
   and `serialPick` only reuses the live `serial` 1/7 of the time (`sr == 6` out of
   `0..6`), while 4 of 13 events (`stop`, `fail`, `quiesce`, `close`) are terminal.
   This starves `attach -> begin -> commit -> publish(serial == live, current == true)`
   within 20,000 samples at seed `12345`.
   - **Minimal repair**: in `odin/viewer_source/viewer_source.qnt` `action step`,
     replace the deduplicated boolean `Set(...)` draws with integer-backed draws
     over `0.to(k).oneOf()` that preserve the full `{false, true}` state space
     with the intended sampling weights, and increase live `serial` reuse in
     `serialPick` (while still drawing stale/non-matching serials so stale
     publication refusal stays reachable). Retain all 13 `EVENTS`, all
     transitions, `safe`, all 12 witnesses, all 23 named `run *Test` traces, and
     the existing seed (`12345`) and sample/step limits (`20000` / `40`) in
     `tests/viewer_source/check.py`.
3. **`native`**: `tests/viewer_source/consumer/consumer_test.odin` lines 62-63
   define `TYPED_SCROLL_UP :: f64(300)` and `TYPED_BOTTOM_SCROLL :: f64(-1e7)`,
   which fail to compile at lines 258 and 284 because
   `win.send_synthetic_scroll` (`vendor/gekko/window/synthetic.odin:93`) takes
   `vertical, horizontal: i32`.
   - **Minimal repair**: change lines 62-63 to `TYPED_SCROLL_UP :: i32(300)` and
     `TYPED_BOTTOM_SCROLL :: i32(-10_000_000)`.

### 3. Obsolete weight oracle in `tests/rich_layout_integration/clamp_test.odin`

- **Observed failure**:
  `verify:font-catalog` depends on `test:rich-layout-native`, which runs
  `odin/font_catalog/native_check.py`. `rich_layout_integration` debug failed
  1 of 40 tests: `clamped_sizes_preserve_weight_and_style` expected
  `Menlo-Regular` and `Menlo-Italic` for base weight `599.5` at clamped sizes
  `1` and `400`, but production returned `Menlo-Bold` and `Menlo-BoldItalic`.
- **Independent contract verification**:
  The approved nearest-weight contract (`odin/rich_layout/native-weight-design.md`,
  `odin/rich_layout/font_match.odin`, `odin/font_catalog/proofs/Verified.lean:229`,
  `odin/font_catalog/implementation.md:64-65`, and
  `tests/font_catalog/native_test.odin:360-371`) minimizes absolute weight
  distance and breaks ties to the lower supported weight. For Menlo (static
  faces at weights `400` and `700`), the midpoint is `550`: weights up to and
  including `550` select `Menlo-Regular` / `Menlo-Italic`, and weights strictly
  above `550` (including `550.5` and `599.5`) select `Menlo-Bold` /
  `Menlo-BoldItalic`. Production `odin/rich_layout/font_match.odin` matches the
  contract and must remain unchanged.
- **Minimal repair**:
  In `tests/rich_layout_integration/clamp_test.odin` lines 515 and 537:
  - Update the comment on line 515 to reflect Menlo's nearest-weight midpoint
    at `550` (Regular/Italic at `550`, Bold/BoldItalic above `550`).
  - Update `bases` on line 537 to cover both sides of the real `550` cutoff
    while preserving all earlier weight/italic cases and explicit span override
    assertions:
    - `{550, false, false}` (midpoint tie -> Regular/Italic)
    - `{550.5, false, true}` (just above midpoint -> Bold/BoldItalic)
    - `{599.5, false, true}` (preserved earlier case -> Bold/BoldItalic)
    - `{600, false, true}` (preserved case -> Bold/BoldItalic)
    - `{600, true, true}` (preserved italic bold case -> BoldItalic)
  - Keep `clamped_sizes_preserve_weight_and_style` as a single `@(test)`
    procedure so the reviewed `rich_layout_integration` test count (`40` in
    `odin/font_catalog/native_check.py`) remains exact, and keep all clamped
    size (`0 -> 1`, `800 -> 400`) and explicit bold/italic override assertions
    unchanged.

## Verification plan (owned by verification step)

After independent Neon design approval and implementation of the six scoped
source files:

1. **Hygiene and scope**:
   - `git diff --check HEAD`
   - Scoped inventory, test-declaration preservation, `mise.toml` invariance,
     submodule pin, and `scripts/check_odin_parity.py` checks.
2. **Isolated consumer and pixel reproduction**:
   - `odin test odin/workspace_host/consumer` in `-o:none` and `-o:speed` with
     `-collection:emaki=odin -vet -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`
     (full package and filtered to
     `main.marked_code_pixels_at_1x,main.marked_code_pixels_at_2x`).
   - `odin test odin/document_host` to confirm `continuity_test.odin` executes
     under `#+test`.
3. **Full verification gates**:
   - `mise run --jobs 1 --continue-on-error verify:scan-reader ::: verify:code-ime ::: verify:viewer-source ::: verify:font-catalog ::: test:rich-layout ::: test:document-host-contracts`
   - Confirm all 98 `verify:scan-reader` steps pass, both `verify:code-ime`
     pixel tests execute and pass in `none` and `speed` modes, all
     `verify:viewer-source` stages (`boundary`, `policy`, `lean`, `quint`,
     `replay`, `mutants`, `native`) pass at seed `12345`, `rich_layout` (130)
     and `rich_layout_integration` (40) pass in debug and speed builds, and
     `test:document-host-contracts` passes with zero leaks or bad frees.
4. **Independent Neon review**:
   - Review the implemented diff against the release failures, test coverage,
     hardcoding, and readability before acceptance.
