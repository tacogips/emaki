# Review: `odin/document_host`

**Verdict: Rejected (`approved: false`)**

## Scope and verification evidence audited

- **Git baseline & isolation**: `git diff HEAD --stat` is empty; no tracked files, vendor packages, existing Emaki packages, or workflow definitions were modified. Only `odin/document_host/` was added under `odin/`.
- **Fresh verification log**: `.raven/document-host-workflow.log` (exited `0`) mirroring `.raven/document-host-s6n2lvdg/commands.log` (2,471 lines, 57 completed commands, trailing manifest `{"status": "complete", "passed": ["lean", "vectors", "odin test", "example", "deps", "quint", "replay", "mutations", "allocation", "native_render"], "pending": [], "skipped": [], "log": ".../.raven/document-host-s6n2lvdg/commands.log", "commands": 57}`).
- **Why this run is rejected despite `verify` passing**: `check.py` cleared `PENDING` and reported `status: "complete"` over a partial headless skeleton (`implementation.md:9` explicitly states "This is a partial implementation of design.md", and `tests.md:182,190` warns that `complete` must not be accepted while these gaps remain). Multiple required behaviors, proofs, Quint models, Darwin adapter checks, dependency closures, and work counters are omitted, and the `native_render`, `quint` witness, and `mutations` gates contain false-positive controls.

---

## Blocking findings

### 1. Core `Host` publication, navigation, interaction, rich media, and `native.Surface` are unimplemented
- **Publication & geometry index missing (`host.odin`, `geometry.odin`, `native/layout.odin`)**: None of `configure(Metrics)`, `sample()`, `install_rows()`, `measure()`, `publish()`, `invalidate()`, `hit()`, `index16()`, `bounds16()`, `frame()`, `block_text()`, `search()`, `state()`, `line()`, `blocks()`, `spans()`, `entry()`, `overlay()`, or `stats()` (`design.md:20-33`) exist. All six helpers in `geometry.odin` (`choose_stop`, `fit_slot`, `stack_step`, `row_window`, `visible_intersection`, `admit`) are unreferenced outside tests.
- **No wrapped-row hit testing, drag, vertical navigation with preferred `x`, scroll, lasso, or Hop (`host.odin:87-92, 688-689, 754-763`)**: `Input` omits pointer, scroll, lasso, retry, and tick variants. `j`, `k`, `Up`, `Down`, `Home`, and `End` unconditionally return `Error.Needs_Layout`. No selection drag, Shift-click, outside clamp, preferred-`x` retention, `dv.scroll_by`/`dv.scroll_to` (or `initial_top` / end-pinning), lasso capture/two-tick extraction, or `Cmd+J` Hop exists.
- **No rich-source metadata or media presentation (`host.odin`, `native/layout.odin`)**: Missing `Rich_Source` readiness/block/span/`U+FFFC` validation and deep-copy staging (`design.md:39`), `U+FFFC -> U+200B` substitution and marker filtering (`design.md:88`), below-line fitted media stack (`design.md:52,89,101`), typed `Providers` callbacks (`Image`/`Video`/`Canvas`/`Custom` returning `Drawn`/`Unsupported`/`Failed`) with clipped fallback placeholder and selection outline (`design.md:107`), and streaming indicator (`●`, `design.md:50`).
- **No `native.Surface` lifecycle or per-line caching (`native/layout.odin`)**: `native/layout.odin` only runs a single whole-text `rl.build` with hardcoded `"Helvetica"`, `FONT_SIZE :: 16`, `LINE_HEIGHT :: 20`. Missing `Surface.{init, attach, resize, prepare, encode, abandoned, submitted, settle, poll_window, detach, destroy}`, per-line plan cache, `RP.Limits.max_panels = 4097` / `max_frames = 1`, pre-encoder clear/overlay pass ordering (`design.md:99-115`), `native.run`, and `native.system_copy`.

### 2. Missing AppKit `NSTextInputClient` Darwin adapter and upstream reproductions
- **Zero Darwin text-client / responder implementation (`native/`)**: None of the 11 `NSTextInputClient` protocol methods, responder actions (`performKeyEquivalent:`, `keyDown:`, `cancelOperation:`, `copy:`, `cut:`, `paste:`, `selectAll:`, `undo:`, `redo:`), static `window.Class_Installer` (`emaki_document_client` ivar), or flipped/unflipped view-window-screen coordinate conversions (`design.md:77-81`) exist. Therefore zero actual Darwin adapter checks appear in the verification log (required by `.riela/workflows/document-host/README.md:26-27`).
- **Missing upstream limitation reproductions (`design.md:83, 88`, `implementation.md:80-82`)**: Neither executable reproduction (Gekko `ime` `insert_text`/`mark` mutating `Session`, and `RL.layout_block` width handling) was implemented or logged.

### 3. False-positive controls and lifecycle bugs in `native_render` (`native/render_test.odin`, `native/smoke/main.odin`)
- **Hardcoded highlight in offscreen readback (`native/render_test.odin:139, 150-152`)**: The test calls `host.set_selection16(&h, {0, 3}, false)` but never reads the selection back; it overwrites `view.backgrounds` with a hand-written `rl.Rect{0, 0, 48, 20}` red box and asserts that the same `{0, 0, 48*s, 20*s}` box is red. The test passes even if `set_selection16` does nothing. It also omits bidi/secondary stops, tall wrapped rows, independent `text.line_init`/`line_stops` checks, media/provider/fallback/outline/clip-edge probes, and `Surface` publication.
- **Fake hit-testing, bypassed native input, and no-op scroll in window smoke (`native/smoke/main.odin`)**:
  - `h_pointer` (`native/smoke/main.odin:206-228`) computes character index via a local hardcoded `probe_index(x)` (`round(x / 16)`) and calls `host.set_selection16` directly instead of exercising production hit-testing/drag.
  - `h_draw` (`native/smoke/main.odin:270-276`) hardcodes `rl.Rect{sel.location * 16, 0, sel.length * 16, 20}` instead of projecting selection from shaped geometry.
  - `h_scroll` (`native/smoke/main.odin:233-243`) records deltas without forwarding scroll to `Host` or updating layout.
  - `send_input` (`native/smoke/main.odin:432-448`) dispatches `Key_Input` and `Edit_Kind` directly in Odin, bypassing `h_key` (which only handles `KEY_ESCAPE` to close), `performKeyEquivalent:`, `keyDown:`, `doCommandBySelector:`, and all `NSTextInputClient` selectors.
  - **Premature `RP.submit` / unchecked `RP.complete` (`native/smoke/main.odin:176-180, 262-264, 311`)**: `h_draw` calls `rp.submit` before Gekko commits the command buffer (violating `design.md:115`, which requires promoting via `RP.submit` only after confirming `window.gpu_snapshot.submitted`), returns `true` on `a.pending` without encoding, and `h_close` calls `rp.complete` unconditionally without confirming settlement.
  - `native/smoke/main.odin` does not run with a tracking allocator to verify `leaks=0 bad_frees=0`.

### 4. Incomplete Lean proofs and Oracle vector coverage (`proofs/Verified.lean`, `proofs/Oracle.lean`, `vectors_test.odin`)
- **Omitted theorems and vector families (`design.md:144-154`)**: `row_window`, `visible_intersection`, `choose_stop` (and float-to-lattice boundary tests), and `admit` have no Lean theorems and no Oracle vectors.
- **Weak `floorPos` theorem (`proofs/Verified.lean:93-96`)**: `floorPos_zero` only proves `floorPos us 0 ≤ us.length`; it does not prove greatest-prefix `≤` clamped request, boundary round-trips, ordered endpoints, idempotence, or text containment (`design.md:146`).
- **Missing proportional-error bound (`proofs/Verified.lean:55-69`)**: `fitH` omits the proportional-error-under-one-point theorem (`design.md:149`), and `capCount` has no Oracle vectors.
- **Silent pass when env var is missing (`vectors_test.odin:32-35`)**: Direct `odin test odin/document_host` without `DOCUMENT_HOST_VECTORS` prints `"not provided"` and returns success instead of failing.

### 5. Missing `publication.qnt`, shallow `input.qnt`, false-positive witness checks, and debug-only replay (`input.qnt`, `replay/main.odin`, `check.py`)
- **`publication.qnt` does not exist (`README.md:9`, `design.md:156-158`)**: No Quint model or replay exists for publication, measurement, stale tickets, resize ABA, lasso ticks/emission/cancellation, or refresh Escape cancellation.
- **`input.qnt` covers only `vim_step`**: It does not drive `Host`/`document_view` transitions (focus, anchor/head/affinity/preferred `x`, drag, scroll, copy payload/count, Hop, visual-row moves).
- **Replay omits `-o:speed` and cross-model dispatch (`check.py:354-359, 387-404`, `design.md:158`)**: `build_replay` only builds `-o:none -debug`; there is no `--model input` / `--model publication` dispatch or cross-feed rejection control.
- **False-positive witness check (`check.py:379-382`)**: The four `witness_*` `quint run` commands pass `expect=None` without verifying `[violation]` and the specific invariant name `inv` in stdout (or checking/replaying the written ITF file). Any unrelated exit-1 failure (CLI error, ENOENT, syntax error) would pass as a witness (this was flagged four times in `tests.md:114,126,138,153` and left unfixed).
- **Weak mutation suite (`check.py:316-325, 407-436`)**: Two of the four native mutants (`stack_off_by_one`, `admit_stale_serial`) mutate dead functions never called in production; `mutations_replay` only runs the 6 focused traces in debug mode; required mutations (`design.md:172`: surrogate floor→ceil, reset preferred `x`, admit stale pass on Host, skip media clip, wrong scale, early retirement) are absent.

### 6. Unchecked dependency closures and forbidden `vendor/raven` import (`check.py:287-311`, `replay/main.odin:17`, `example/main.odin`)
- **Forbidden `vendor/raven` import in `replay/main.odin:17`**: `import q "../../../vendor/raven/quint-odin"` violates `design.md:180` ("Forbid ... `vendor/raven`. Keep ITF decoding in replay using core facilities.").
- **Missing `deps.py` closure checks (`check.py:287-311`)**: `deps()` only checks `odin/document_host` and `odin/document_host/example`. It never runs `deps.py` on `odin/document_host/replay` or `odin/document_host/native`, never re-added `--forbid odin/document_host/replay` or `--forbid odin/document_host/native` to `odin/document_host` (`implementation.md:133`), and `example/main.odin` does not import/exercise `odin/document_host/native` as required by `design.md:182`.

### 7. Narrow allocation sweep, weak fault assertions, and missing work counters (`alloc_test.odin`, `host.odin`)
- **Narrow fault coverage (`alloc_test.odin:67-159`)**: Exercises only 26 headless ordinals (no rich-source staging, layout/projection, `dv.publish`, lasso extraction fault, `RP.prepare_panel`, or provider failure; `design.md:169`).
- **Unchecked retries and intermediate state (`alloc_test.odin:95, 120, 132, 135, 148, 155-157`)**: Retries ignore returned errors, `Cmd+C` ignores its result, and faulted runs never assert that failed operations preserved prior text/epoch/selection or that `sink.calls == 1`.
- **No deterministic work counters (`README.md:7`, `design.md:103, 169`)**: No `stats()` counters exist for lines compared/shaped, rows/stops/runs/slots visited, measures, publications, panel ops, provider calls, glyph misses/uploads, or allocations, and no test asserts unchanged-frame zero-work vs. changed-frame bounded work or small vs. large offscreen tails.

### 8. Omitted headless cases and edge bugs (`host.odin`, `ranges.odin`, `host_test.odin`)
- **Omitted tests (`host_test.odin`, `design.md:164-171`)**: No live `stream.Stream` test (`refresh_stream` is only tested with `nil` for `.Wrong_Source` at `host_test.odin:307`), no `Rich_Source`, no empty/trailing LF/CRLF, no malformed UTF-8 rejection test, no `search()` across separators, no ZWJ/tabs/bidi, and no repeated replacement with reused IDs / pending capture / delayed callbacks.
- **Unchecked empty-index panic (`ranges.odin:119-130`)**: Exported `units_at` indexes `idx.units[max(lo - 1, 0)]` without checking `len(idx.units) == 0`.
- **Uppercase shifted Cmd shortcuts escape edit denial (`host.odin:492-499`)**: `switch k.rune { case 'x', 'v', 'z': ... }` does not handle uppercase `'X'`, `'V'`, `'Z'` (e.g. Shift+Cmd+Z redo) or `'A'`/`'C'`.

### 9. Gate and documentation inconsistency (`check.py`, `implementation.md`, `tests.md`)
- `check.py` must not mark `status: "complete"` until all required features, proofs, models, replay modes, Darwin adapter checks, dependency closures, work counters, and non-trivial controls are actually implemented and verified.
- Reconcile `implementation.md` and `tests.md` after implementation so they accurately reflect the current codebase and verified evidence rather than contradicting each other with stale retry notes.
