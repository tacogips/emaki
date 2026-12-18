# Stream Composer Review

**Verdict: Rejected (`approved: false`)**

Inspected the actual code under `odin/stream_composer/`, the fresh integrated verification log `.raven/stream-composer-check.log`, and the fresh evidence directory `.raven/stream-composer.yr7v0tpt/` (including `manifest.json` and all 10 stage logs and sublogs) against `.riela/workflows/stream-composer/README.md`, `odin/stream_composer/design.md`, and `6937479:crates/emaki-gpui/src/kit/stream_composer.rs`.

## What passed cleanly

- **Core architecture & package boundaries**: Implementation stays under `odin/stream_composer/`, composes existing `stream`, `document_view`, `editor`, `editor_scene`, `metalview`, `rich_editor`, `rich_paint`, `element_host`, `mac/sync`, `mac/vim_route`, and `vendor/gekko/window` packages without modifying them or importing Metal directly (`deps/direct-imports.log`, `deps/source-closures.log`, `deps/linked-libraries.log`, `deps/visibility.log`).
- **Lean & vectors**: `.raven/raven lean prove` and `lean olean` audited 21 named theorems (only `propext`/`Classical.choice`/`Quot.sound`), `check_notification.py` rejected the stale-observer and odd-height mutants, and 77 Lean oracle vectors passed in debug and speed with 5 decision mutants rejected (`lean/lean-proof.log`, `lean.log`, `vectors.log`).
- **Quint & replay**: 6 directed + 100 seeded random Rust-backend traces (seeds 42 and 137, 4,161 states covering IME, two submit failure phases, stale IDs, selection/copy, and close/reopen) replayed in debug and speed with `leaks=0 bad_frees=0` and corrupt-trace controls rejected (`quint.log`, `replay.log`).
- **Unchanged regressions**: In `.raven/stream-composer-check.log`, `mise run verify:document-view ::: test:stream ::: test:rich-editor ::: test:editor-integration` (including `verify:packages`, `parity:rich-editor`, `parity:stream`, and `verify:editor-boundary`) completed with `exit 0`.
- **Manifest contract**: `.raven/stream-composer.yr7v0tpt/manifest.json` is valid, atomic, has `complete: true`, `failures: []`, `skipped: []`, and all 10 distinct nonempty relative logs.

## Blocking findings

### 1. Large-history behavior is completely untested and unreported (omission)

- **Requirement**: `.riela/workflows/stream-composer/README.md` requires *"No full transcript copy or full history reshaping per chunk in the hot path. Test and report large history behavior."* Approved `odin/stream_composer/design.md:590-597` specifies measuring 1,000 and 100,000 entries at a fixed viewport plus a multi-MiB single entry grown by small chunks (1,000 visible and offscreen updates each, older simultaneous streams, locked reading, bottom following, resize), asserting no offscreen reshaping for unchanged projection, bounded visible rows/bytes, logarithmic index work, and amortized linear stream copying, and reporting counts, copied bytes, shape calls, peak live bytes, allocations, prefix visits, and median/p95 timing with toolchain/hardware.
- **Evidence**: No test, benchmark, or report for large-history behavior exists anywhere in `odin/stream_composer/*_test.odin`, `odin/stream_composer/check.py`, or `.raven/stream-composer.yr7v0tpt/`.
- **Required fix**: Add checked large-history tests and instrumentation (covering 1,000 / 100,000 entries and multi-MiB chunked growth, asserting bounded visible row reshaping/uploads/allocations and logarithmic prefix work, and comparing against cold flattening outside timed loops), execute them in `check.py`, and record the measured report in the evidence logs and reports.

### 2. Memory leak, stale visibility state, and missing real rendering / Rich state-reset verification for `Options.media` and custom elements

- **Memory leak (`odin/stream_composer/custom.odin:63-87`)**: `report_custom` guards cleanup with `defer if filled < n`, then fills all `n` entries in lines 71-80 so `filled == n`. If `eh.report(s.options.registry, b.host, 1, staged)` returns an error at line 85, `filled == n` skips the `defer` and leaks `staged` and every cloned `k.kind` and `k.payload` string.
- **Stale visibility & missing hide (`odin/stream_composer/custom.odin:81-94`, `surface.odin:181-198`)**: `b.report` and `b.reported = true` are installed at line 90 before `eh.set_visible(s.options.registry, b.host, 1, true)` at line 91. If `set_visible` fails, a subsequent `report_custom` call with unchanged elements takes the early return at lines 81-84 and never retries `set_visible(..., true)`, leaving the host permanently hidden. In addition, `eh.set_visible(..., 1, false)` is never called when the Rich pane becomes non-usable/hidden (`!s.usable`).
- **Missing real GPU/painter integration and Rich state reset tests**:
  - `odin/stream_composer/custom_test.odin` never calls `encode_frame` with `Options.media` or `Options.registry`/`Options.custom`; it only invokes private `report_custom` and `custom_media_draw(s, nil, &req)` with `enc = nil`, and never tests `eh.report` or `eh.set_visible` failures.
  - No test in `odin/stream_composer/` verifies Rich state reset on submit for `Options.store`, `Toggle_Style`, `Align`, `Draft.spans`, or `Draft.blocks` (required by README: *"reset only the submitted editor including rich state"*).
- **Required fix**: Free `staged` on `eh.report` failure (or transfer ownership cleanly with an `installed := false` defer), track `b.visible` separately from `b.reported` so failed `set_visible` retries and hidden/suspended panes call `eh.set_visible(..., 1, false)`, add tests covering `eh.report`/`eh.set_visible` failures and Rich `Options.store`/style/block/element reset on submit, and exercise `Options.media` + `Options.custom` through real `encode_frame` GPU rendering with pixel verification.

### 3. Weak pixel oracle, missing native window event coverage, and no leak tracking in the standalone consumer

- **No memory leak / bad-free accounting in the standalone consumer (`odin/stream_composer/example/main.odin:53-65, 415-430`)**: `probe_allocator` forwards directly to `context.allocator` without a `mem.Tracking_Allocator`. Memory leaks or bad frees during real AppKit window execution (`vim`, `code`, `rich`) are never detected or failed on, violating README (*"teardown and resource accounting. Fail on skips, leaks, native diagnostics"*).
- **Native window smoke omits pointer, scroll, resize, and multiline input (`odin/stream_composer/example/main.odin:138-152, 272-336`)**: `on_pointer` and `on_scroll` are registered callbacks never triggered by `advance()`, and the probe never exercises multiline input/newline editing or real resize/drag selection in the native window.
- **Weak two-pane pixel oracle (`odin/stream_composer/surface_test.odin:101-110`)**: Only checks `upper > 8 && lower > 8` dark pixels (`r,g,b < 140` for `x >= 50*scale`). It does not verify pane stability/isolation (history-only updates leaving editor pixels unchanged and editor-only updates leaving history pixels unchanged), cross-pane clipping/seam boundaries when both panes render together, caret/selection/IME underline pixel evidence in both modes, or Rich media/custom provider pixels.
- **Weak Metal validation stderr oracle (`odin/stream_composer/tools/native_stderr.awk`)**: Rejects unexpected stderr lines, but exits 0 if stderr is empty instead of requiring the `Metal API Validation Enabled` startup notice to appear (`seen == 1`).
- **Required fix**: Wrap the standalone consumer's allocators in `mem.Tracking_Allocator` and fail nonzero on any leak or bad free; exercise pointer selection, independent wheel scrolling, and multiline input/submit in the native window consumer; strengthen GPU pixel readback tests to verify before/after pane isolation, seam clipping, caret/selection/underline, and Rich media/custom draws; require `Metal API Validation Enabled` in `native_stderr.awk`.

### 4. Omitted Odin test packages (`rows`, `example`) and missing owner-level independent-instance & ID-exhaustion tests

- **Omitted test packages (`odin/stream_composer/check.py:651-652`)**: `build_stage` runs only `odin/stream_composer` (58 tests) and `odin/stream_composer/decisions` (3 tests). It omits `odin/stream_composer/rows` (10 tests: `rows_test.odin`, `independent_test.odin`) and `odin/stream_composer/example` (4 tests in `main_test.odin`, two of which — `foreground_request_explicitly_ignores_other_apps` and `activation_retries_remain_available_after_focus_loss` — are never executed anywhere in `check.py`).
- **Missing owner-level coverage**:
  - Checked ID exhaustion (`next_id == max(u64)`) is tested only on scalar `decisions.issue`, never on `Composer` (`submit` / `start_stream` returning `.Overflow` while preserving draft, history, and `next_id`) or `History`.
  - Independent-instance Rust parity (`empty_submit_is_unchanged_and_states_are_independent` with two concurrent `Composer` instances issuing ID 0 independently for both Code and Rich modes) is not directly tested in `owner_test.odin`.
- **Required fix**: Run `odin/stream_composer/rows` (10) and `odin/stream_composer/example` (4) with checked counts and memory tracking in `debug` and `speed` stages; add owner-level checked ID exhaustion tests and independent-instance Rust-parity unit tests.

### 5. Evidence logs omit required tool/version records and top-level stage logs (`deps.log`, `native.log`, `lean.log`) omit commands/fingerprints/outputs

- **Missing tool versions (`odin/stream_composer/check.py`)**: README requires *"Record input fingerprints, tools, commands, seeds, outputs and statuses."* None of the logs in `.raven/stream-composer.yr7v0tpt/` record tool paths or versions (`odin version`, `lean --version`, `quint --version`, `.raven/raven`, `otool`, `python --version`).
- **Thin summary-only top-level logs**:
  - `deps.log` (127 bytes) contains only four boolean lines with no commands, fingerprints, statuses, or sublog references (`deps/*.log`).
  - `native.log` (125 bytes) contains only five boolean lines with no commands, fingerprints, or smoke/test outputs (`native/*.log`).
  - `lean.log` (1,016 bytes) logs only `check_notification.py` and omits the `lean/lean-proof.log` (`raven lean prove` / `lean olean` axiom audit) commands, fingerprints, and outputs.
- **Minor check-hygiene gaps to fix at the same time**:
  - `odin/stream_composer/tools/check_vectors.py:72-73` runs debug vectors with `[]` instead of `-o:none -debug` and omits `-define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.
  - `odin/stream_composer/check.py:684` runs `odin test odin/document_view` in `editor.log` without `EMAKI_DOCUMENT_VIEW_VECTORS`, emitting `document_view vectors: not provided` (consider passing freshly generated vectors or documenting clearly why `verify:document-view` covers vectors).
- **Required fix**: Record resolved tool paths and version outputs in `check.py` evidence logs, include full commands/fingerprints/statuses/sublog summaries in `lean.log`, `deps.log`, and `native.log`, and pass explicit `-o:none -debug` plus memory-tracking fail flags in `check_vectors.py`.
