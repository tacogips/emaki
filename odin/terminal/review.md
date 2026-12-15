# Review: `odin/terminal` (Headless Terminal Shell Editor Core)

- **Baseline:** `6937479572a8e8fa83aecd514469fa73a44d409d` (`.raven/terminal-reference/crates/emaki-core/src/term.rs`, `crates/emaki-gpui/src/term_view.rs`, `proofs/Emaki/Sgr.lean`, `proofs/Emaki/Term.lean`)
- **Targets reviewed:** `odin/terminal/{design.md,implementation.md,tests.md,types.odin,session.odin,edit.odin,key.odin,submit.odin,sgr.odin,helpers_test.odin,terminal_test.odin,support_test.odin,differential_test.odin,boundary_test.odin,alloc_test.odin,integration_test.odin,terminal.qnt,proofs/Verified.lean,consumer/main.odin,replay/main.odin}` and `tests/terminal_oracle/{check.py,main.odin}`; cross-checked against `odin/document/document.odin` and `odin/vim/vim.odin`. (Untracked sibling native-phase directories `odin/terminal/native_notes/` and `odin/terminal/process/` were observed on disk in progress and were left untouched; `odin/terminal/view/` and `odin/terminal/app/` do not yet exist.)
- **Toolchain:** `odin version dev-2026-12-nightly:709b1cf`, `quint 0.35.0`, `.raven/raven` (macOS 64-bit)
- **Verdict:** **REQUEST CHANGES** — The headless core implementation (`types.odin`, `session.odin`, `edit.odin`, `key.odin`, `submit.odin`, `sgr.odin`), Lean proofs (`Verified.lean`, **92 theorems / 217 declarations**, axiom audit clean), and Quint model (`terminal.qnt`, **8/8 named runs** and **1,000 × 60-step** invariant simulation clean) are structurally sound and faithfully match the Rust baseline, `Sgr.lean`, and the five invariants in `design.md`. However, the five newly added, previously uncompiled test files contain **two blocking compile errors** (`differential_test.odin:178-179` and `integration_test.odin:342-343`) that break compilation of `odin/terminal` and **every downstream Odin gate** (`odin check`, `odin test` debug/speed, `consumer`, `replay`, `tests/terminal_oracle/check.py`, and `deps.py`), plus a **guaranteed tracking-allocator memory leak** in `integration_test.odin:305` (discarded owned `Request` without `request_destroy`). Because `replay` cannot compile, the ITF replay and tamper-detection gates are blocked as well; in addition, the full native scope (`view/`, `app/`, native callbacks, Metal 1x/2x pixels, process fixtures, and `--smoke`) remains pending outside the core package.

---

## Independent verification results

All checks were executed independently in the foreground from the repository root with a private run directory under `$HOME/.builds/odin/emaki/tmp` for `TMPDIR`/`TMP`/`TEMP` and complete logs saved under `.raven/terminal-review/`. No source, test, proof, model, or `mise.toml` files were modified during this review.

| Check | Command | Exit | Result & Complete Log |
| --- | --- | --- | --- |
| Package check (`-vet`) | `mise exec -- odin check odin/terminal -no-entry-point -vet` | `1` | **FAIL** — 2 type/redeclaration errors in `differential_test.odin:178-179` and `integration_test.odin:342-343` (`.raven/terminal-review/check-vet.log`) |
| Native tests (`-debug -vet`, strict mem) | `mise exec -- odin test odin/terminal -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/terminal-review/test-debug` | `1` | **FAIL** — same compile errors; 0 of 53 tests could run (`.raven/terminal-review/test-debug.log`) |
| Native tests (`-o:speed -vet`, strict mem) | `mise exec -- odin test odin/terminal -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/terminal-review/test-speed` | `1` | **FAIL** — same compile errors; 0 of 53 tests could run (`.raven/terminal-review/test-speed.log`) |
| Consumer build (`-vet`) | `mise exec -- odin build odin/terminal/consumer -vet -out:.raven/terminal-review/consumer` | `1` | **FAIL** — blocked by untagged `*_test.odin` compile errors in imported `odin/terminal` (`.raven/terminal-review/consumer-build.log`) |
| Consumer linked libs & run | `otool -L .raven/terminal-review/consumer` & `.raven/terminal-review/consumer` | `1` / `127` | **BLOCKED** — consumer binary not produced (`.raven/terminal-review/consumer-otool.log`, `.raven/terminal-review/consumer-run.log`) |
| Dependency check (`consumer` & `core`) | `mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/terminal/consumer --require odin/terminal --forbid vendor/gekko --forbid odin/terminal/process` (and same for `odin/terminal`) | `1` | **FAIL** — `deps.py` invokes Odin compilation and fails on the same 2 test compile errors (`.raven/terminal-review/deps-consumer.log`, `.raven/terminal-review/deps-core.log`). Static `import` inspection confirms zero Gekko/GPU/process/view imports. |
| Rust SGR differential oracle | `mise exec -- python -B tests/terminal_oracle/check.py` | `1` | **FAIL** — Rust oracle built/generated vectors, then `odin build tests/terminal_oracle -vet` failed on the same 2 test compile errors in `odin/terminal` (`.raven/terminal-review/sgr-oracle.log`) |
| Raven Lean proof & axiom audit | `mise exec -- .raven/raven lean prove odin/terminal/proofs/Verified.lean` | `0` | **PASS** — `axiom audit ok: odin/terminal/proofs/Verified.lean (217 declarations, 92 theorems, only propext/Classical.choice/Quot.sound)` (`.raven/terminal-review/lean-prove.log`) |
| Raven Quint check | `mise exec -- .raven/raven quint check odin/terminal/terminal.qnt` | `0` | **PASS** — clean, 0 errors (`.raven/terminal-review/quint-check.log`) |
| Quint named witness runs (8 traces) | `mise exec -- quint test odin/terminal/terminal.qnt --match 'Test$' --backend typescript --seed=12345 --out-itf '.raven/terminal-review/itf/{test}.itf.json'` | `0` | **PASS** — **8/8 passing** (`guardTest`, `draftTest`, `submitOnceTest`, `focusTest`, `cancelTest`, `staleTest`, `completeFirstTest`, `closeTest`) in 132ms; all 8 non-empty `.itf.json` files exported under `.raven/terminal-review/itf/` (`.raven/terminal-review/quint-test-named.log`) |
| Quint invariant simulation (1,000 samples) | `mise exec -- quint run odin/terminal/terminal.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript --verbosity=1` | `0` | **PASS** — `[ok] No violation found (17632ms at 57 traces/second)` (`.raven/terminal-review/quint-run-1000.log`) |
| Replay runner build (`-o:speed -vet`) | `mise exec -- odin build odin/terminal/replay -o:speed -vet -vet-packages:main -out:.raven/terminal-review/replay` | `1` | **FAIL** — blocked by the same 2 test compile errors in `odin/terminal` (`.raven/terminal-review/replay-build.log`) |
| Named & seeded ITF replay + tamper check | `.raven/terminal-review/replay` on `.raven/terminal-review/itf/*Test.itf.json` & `RAVEN_RUNNER=odin/terminal/replay .raven/raven quint test ...` | N/A | **BLOCKED** — replay binary failed to build due to High #1 |

---

## Independent audit summary

### 1. Functional parity & invariants (`types.odin`, `session.odin`, `edit.odin`, `key.odin`, `submit.odin` vs `term.rs` & `design.md`)
- **Initial state & prompt (`session.odin:15-65, 349-383`):** Exact two-line `BANNER`, `emaki:<basename>$ ` prompt (root `/` preserved, trailing slashes stripped, ASCII control bytes `< 0x20` and `0x7F` sanitized to `?` without splitting multibyte UTF-8 scalars), initial Insert mode at EOF, unfocused until `session_set_focus(s, true)`. Rejects relative `cwd`, embedded NUL, or invalid UTF-8 in `cwd`/`home`.
- **Containment (`edit.odin:10-161`):** Every raw and derived edit funnels through `guard_replace` (`Ready`, `focused`, `owner != .Hop`, `P <= f <= t <= N`, exact scalar boundaries via `document_clamp_char_boundary`, valid UTF-8 without CR/LF/NUL) and commits via `document.document_apply_edit` (which handles self-aliased insertions safely by staging new text and line index before freeing the old storage). Revision saturation at `max(u64)` fails cleanly with `.Failed, .Overflow` without wrapping. Typing intersects selection with `[P, N)` (snapping before `P` to `P`); backspace deletes previous scalar or tail intersection and refuses at/before `P`; cut/paste require `from >= P` (`from < to` for cut).
- **History & draft (`edit.odin:318-374`, `submit.odin:235-243, 298-302`):** Stores owned trimmed nonempty commands including duplicates, builtins (`clear`, `cd`), and failed runs. First `Up` clones the exact tail (preserving spaces) as `draft` before calling `apply_replace(..., detach = false)`; further `Up` saturates at `0`; `Down` advances or restores `draft` and exits browsing; idle `Down` and empty history are identities; user edits detach browsing without mutating history.
- **Authority, identity, cancellation & close (`key.odin:15-149`, `submit.odin:172-455`):**
  - `session_key` never submits (`enter` in Insert returns unconsumed); `session_submit(s, delivery)` requires a strictly increasing `delivery > s.last_delivery` (consumed even on rejection), `Ready`, `focused`, `owner == .Ordinary`, no Vim prompt, and Insert mode.
  - Vim delegation (`key.odin:97-149`) clones `s.vim` via `vim.controller_clone` before `vim.handle_key`; any rejected `.Replace` effect (e.g. `dd`/`x`/`o`/`O`/linewise `p` touching `< P` or injecting `\n`) discards the staged controller (preventing register pollution) and clears only pending prefix/count via `vim.blur`. `Undo`, `Redo`, and `Ex_Command` effects are ignored and never dispatched.
  - At most one request is live; `session_complete` validates `.Running` and exact `(generation, serial, kind)`. `session_cancel` transitions `.Running -> .Cancelling` and emits `Stop`; `session_complete` returns `.Wrong_Phase` while `.Cancelling`; `session_retire` appends `[cancelled]` and one prompt and returns to `Ready` Insert. `session_close` is absorbing and idempotent.
  - `cd` emits `.Change_Dir` with trimmed literal path (`cd` bare uses `home` or emits local red `cd: HOME not set` without a request); `cwd` is published only on matching completion with `valid_cwd(c.cwd)`. No process-wide `chdir` exists.

### 2. SGR pen transitions & streaming decoder (`sgr.odin`, `submit.odin:14-77` vs `Sgr.lean` & `term.rs`)
- `sgr_one`, `sgr_extended`, and `sgr_apply` (`sgr.odin:113-239`) match `.raven/terminal-reference/proofs/Emaki/Sgr.lean` across empty/0 reset, attributes 1–9 and 21–25/27–29, `4:0` underline clear, basic/bright fg/bg, default 39/49, and both colon and semicolon forms of `38`/`48` indexed and RGB (with documented saturation at `MAX_SGR_VALUE = 0xFFFFFF` before `% 256`).
- `ANSI16` (`sgr.odin:88-105`) preserves the exact Nord RGB palette of Rust `term.rs` for codes 31–36 (`#bf616a`, `#a3be8c`, `#ebcb8b`, `#81a1c1`, `#b48ead`, `#88c0d0`).
- Streaming UTF-8 decoder (`sgr.odin:503-563`) implements Unicode 3.9 maximal-subpart U+FFFD substitution, strips C1 controls `U+0080..U+009F`, normalizes CRLF / drops bare CR and other controls while keeping LF and TAB, drops unfinished escapes at EOF, ignores non-SGR CSI and OSC/DCS/APC/PM/SOS payloads, caps parameters at `MAX_SGR_PARAMS = 32`, and coalesces contiguous equal-pen runs.
- Per-submission bounds (`MAX_STREAM_BYTES = 512 KiB`, `MAX_DIAGNOSTIC_BYTES = 4096`, `MAX_CLEAN_BYTES`, `MAX_SPANS_PER_SUBMISSION = 4096`) are enforced at core ingress in `build_output`, finishing stdout before stderr with a fresh red `pen_error()` for stderr/diagnostics/truncation marker. See Low #1 and Low #2 below for two non-blocking edge cases in `sgr.odin` / `submit.odin`.

### 3. Ownership, lifetimes & package boundaries
- `Session` is initialized in place with an explicit persistent allocator (`session_init` guards re-init with `ensure(!s.ready, ...)` and unwinds partial init via `defer if cleanup { release(&out) }`), and `session_destroy` releases all owned allocations and zeroes the struct idempotently.
- All fallible mutations (`session_init`, `apply_replace`, `session_history_step`, `key_vim`, `session_submit`, `session_complete`, `session_retire`) stage buffers/clones and reserve dynamic arrays before committing.
- Static import audit of all `.odin` files in `odin/terminal`, `odin/terminal/consumer`, and `odin/terminal/replay` confirms:
  - `odin/terminal` core imports only `base:runtime`, `core:strings`, `core:unicode/utf8`, `../document`, `../vim` (plus `core:fmt`, `core:mem`, `core:testing` in `*_test.odin`).
  - `odin/terminal/consumer` imports only `..` (`emaki_terminal`) and `core:{fmt,mem,os,strings}`.
  - `odin/terminal/replay` imports only `..`, `../../vim`, `../../../vendor/raven/quint-odin`, and `core:{mem,os}`.
  - Zero `vendor/gekko`, `process`, `view`, `app`, or OS/process/GPU imports exist in core, consumer, or replay.

### 4. Lean proofs, Quint model & replay correspondence
- **`odin/terminal/proofs/Verified.lean`:** Machine-checked cleanly via `.raven/raven lean prove` (`217` declarations, `92` theorems, zero `sorry`/`admit`, standard axioms `propext`/`Classical.choice`/`Quot.sound` only). Every modeled transition (`splice`/`guard`/`applyEdit`/`applySeq`, `up`/`down`/`pushHist`, and `M`/`step`/`Inv`) accurately matches `edit.odin` and `submit.odin` with no contradictions. (See Low #4 for minor coverage notes.)
- **`odin/terminal/terminal.qnt`:** Passes `.raven/raven quint check`, 8/8 named witness runs (`guardTest`, `draftTest`, `submitOnceTest`, `focusTest`, `cancelTest`, `staleTest`, `completeFirstTest`, `closeTest`), and 1,000 samples × 60 steps of `safe` simulation with zero violations.
- **`odin/terminal/replay/main.odin`:** Well-structured integrity-preserving driver: `decode_action` decodes only `op` and `input` with `q.require_exact_fields(row, VARS)`, drives only public `term.*` transitions, and observes all 31 post-state and `pre_*` witness fields from the real `term.Session`. Currently unbuildable/unrun due to High #1.

---

## Actionable findings

### High (blocking)

1. **Two compile errors in newly added test files break `odin/terminal` and every downstream Odin gate**
   - **Locations:**
     - `odin/terminal/differential_test.odin:178-179`
     - `odin/terminal/integration_test.odin:342-343`
   - **Detail:**
     - `differential_test.odin:178-179` passes `n - m.p + 1` and `n - f + 1` (type `uint`) to `rng_below(&r, u64)` without `u64(...)` casts.
     - `integration_test.odin:342` writes `req, ss, _ := session_submit(&s, 3)`, redeclaring `ss` (already declared at line `322`), which also cascades to type errors at line `343`.
     - Because Odin typechecks every untagged `.odin` file in an imported package, these errors break `odin check odin/terminal -vet`, `odin test odin/terminal` (debug & speed), `odin build odin/terminal/consumer`, `odin build odin/terminal/replay`, `python -B tests/terminal_oracle/check.py`, `deps.py` on `odin/terminal` and `odin/terminal/consumer`, and therefore `mise run test:terminal-core` and `mise run verify:terminal-core`.
   - **Action:**
     1. Cast both arguments in `odin/terminal/differential_test.odin:178-179` to `u64`: `u64(n - m.p + 1)` and `u64(n - f + 1)`.
     2. Replace line `342` in `odin/terminal/integration_test.odin` with a non-redeclaring form (e.g. `req: Request; req, ss, _ = session_submit(&s, 3)` or a fresh `ss2`).
     3. Re-run all blocked Odin verification commands below in the foreground (`-vet` in both `-debug` and `-o:speed`, consumer build/otool/run, `deps.py`, `tests/terminal_oracle/check.py`, replay build, named + seeded ITF replay, and tamper check).

2. **Guaranteed memory leak in `odin/terminal/integration_test.odin:305` (owned `Request` discarded without `request_destroy`)**
   - **Location:** `odin/terminal/integration_test.odin:305-308` (`test_integration_vim_routing_and_tail_authority`)
   - **Detail:**
     ```odin
     _, ss, _ := session_submit(&s, session_last_delivery(&s) + 1)
     testing.expect_value(t, ss, Submit_Status.Dispatched)
     testing.expect_value(t, session_issued(&s), u64(1))
     ```
     On `.Dispatched`, `session_submit` returns an owned `Request` whose `command` (`"!abc?"`) and `cwd` (`"/work/proj"`) are allocated on tracking allocator `a`. Discarding it with `_` leaks both allocations and will fail `end_track(t, &tr)` and `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` as soon as High #1 is fixed.
   - **Action:** Capture `req` (`req, ss, _ := session_submit(...)`) and call `defer request_destroy(&req)` (or `request_destroy(&req)` after the assertions).

### Medium (blocking)

1. **Replay integrity tamper check unverified, and native terminal packages/gates (`view/`, `app/`, native callbacks, Metal 1x/2x, process fixtures, `--smoke`) not yet delivered**
   - **Locations:** `odin/terminal/replay/main.odin`, `odin/terminal/design.md:24-30, 231-243, 254-284`, `odin/terminal/tests.md:134-139`
   - **Detail:**
     - *Core replay integrity gate (`design.md:236`):* Because `odin/terminal/replay` fails to compile under High #1, neither the 8 named traces, the 100 seeded Raven Quint traces, nor the required negative tamper test ("Alter one expected field and require nonzero exit with row and field") have been verified against the current tree.
     - *Full terminal deliverable (`design.md:24-30, 238-243`):* Only the headless core (`odin/terminal`), `consumer/`, and `replay/` are complete in this track. `odin/terminal/view/` and `odin/terminal/app/` do not exist yet, while `odin/terminal/process/` and `odin/terminal/native_notes/` are untracked sibling native-phase work in progress. Native callback tests, Hop view integration, Metal 1x/2x offscreen pixel tests, isolated process fixture tests, and finite GUI `--smoke` remain unimplemented and unverified.
   - **Action:**
     1. Immediately after fixing High #1 and #2, build `odin/terminal/replay`, replay all 8 named traces plus 100 seeded Raven traces, and execute a foreground tamper test (copying one `.itf.json` under `.raven/`, mutating one expected field, and asserting nonzero exit reporting row and field).
     2. Complete and verify the sibling native track (`process/`, `view/`, `app/`, Metal 1x/2x, process fixtures, and coordinator `--smoke`) before closing the full terminal port.

### Low (non-blocking)

1. **Public `Decoder` can emit later 1-byte ASCII bytes after dropping an earlier multibyte scalar at `max_out` (`odin/terminal/sgr.odin:343-362`)**
   - **Detail:** When `len(d.out) < d.max_out` and a multibyte scalar exceeds `d.max_out`, `emit_bytes` drops the scalar and sets `d.truncated = true` without filling `d.out` to `d.max_out`. A subsequent 1-byte ASCII character in `emit_raw` checks only `uint(len(d.out)) >= d.max_out` and not `d.truncated`, so e.g. `"abcdあe"` with `max_out = 5` yields `"abcde"` (skipping `'あ'` and keeping `'e'`) instead of a clean prefix `"abcd"`. This cannot trigger via `session_complete` (where `STREAM_LIMIT` exceeds worst-case 3× expansion of `2 * MAX_STREAM_BYTES`), only via direct callers of the exported `Decoder` API.
   - **Action:** Guard `emit_raw` and `emit_bytes` against emitting after stream truncation (while allowing `build_output`'s post-stream diagnostic/marker headroom writes after bumping `d.max_out`), and add a unit test with `max_out = 5` and `"abcdあe"`.

2. **`diagnostic` is fed through the ANSI escape parser instead of literal plain-text sanitization (`odin/terminal/submit.odin:56-58`, `odin/terminal/sgr.odin:336-340`)**
   - **Detail:** `types.odin:139` documents `diagnostic` as plain text rendered in the error pen, and `sgr.odin:335` describes `decoder_literal` as appending trusted text under one pen. Because `decoder_literal` calls `decoder_feed`, any ESC sequence embedded in `diagnostic` (for example from a hostile path in a `cd` error) is parsed as ANSI SGR/OSC rather than sanitized literally, allowing color changes or swallowed text. UTF-8 validity and control-byte stripping are still preserved.
   - **Action:** Either sanitize `diagnostic` with a plain-text UTF-8/control filter (escaping or stripping ESC without entering `.Esc`/`.Csi`/`.Str`), or document that diagnostics are ANSI-filtered streams.

3. **Minor test-strength and design-clarity polish (`alloc_test.odin`, `boundary_test.odin`, `replay/main.odin`, `edit.odin`, `submit.odin`)**
   - **Detail:**
     - `odin/terminal/alloc_test.odin:132`: `!apply_alloc_op(&s, op, &req)` checks only that the retry did not return `.Out_Of_Memory`, not that it actually succeeded (`.Applied`/`.Dispatched`/`.Cleared`/`.Empty`); a retry returning `.Rejected_*` or `.Overflow` would pass silently.
     - `odin/terminal/boundary_test.odin:184-187`: `err` from `session_paste` and `session_replace` is assigned but not checked (`testing.expect_value(t, err, Error.None)`); minor spacing typo `=session_submit` at line `310`.
     - `odin/terminal/replay/main.odin:266-273`: verifies span `(from, to)` offsets against `terminal.qnt`, but does not check `sp.pen` (even for red `OUT_RAW[3]` and `CANCEL_DIAGNOSTIC`).
     - `odin/terminal/edit.odin:144-161` vs `design.md:103-105`: `session_paste` refuses a collapsed caret before `P` (`.Rejected_Range`) while `session_insert_text` snaps to `P` (flagged in `tests.md:123-126`). Clarify the intended contract in `design.md`.
     - `odin/terminal/submit.odin:117-124`: `finish_request` resets `s.owner = .Ordinary` on completion/retirement without returning a `Transition` (views must observe `session_owner`/`session_revision` after `session_complete`/`session_retire` to drop an active Hop session; noted in `tests.md:127-129`).
   - **Action:** Strengthen retry assertions in `alloc_test.odin:64-133`, check `err == .None` in `boundary_test.odin:184-187`, optionally check `sp.pen == term.pen_error()` in `replay/main.odin`, and document collapsed-caret paste behavior explicitly in `design.md`.

4. **Minor Lean/Quint completeness notes (`proofs/Verified.lean`, `terminal.qnt`)**
   - **Detail:** No soundness or correspondence contradictions were found. As minor polish: `Verified.lean` proves `up_down_roundtrip` for 1 `up` + 1 `down` (not general `k`-step round-trip or edit-detach), does not model `generation`/`kind` in `Ev.complete`, and states single-step `step_inv` without an explicit `List Ev` trace-induction lift; `terminal.qnt` omits `cd`, `clear`, and Vim prompt/operator interactions (already documented in `implementation.md:132`).
   - **Action:** Optional follow-up if strengthening core proofs; no blocking issue.

5. **Stale/contradictory status and naming in docs (`implementation.md`, `tests.md`, `design.md`, `sgr.odin`)**
   - **Detail:**
     - `odin/terminal/implementation.md:5-8` states coordinator verification passed (citing `24` native tests), while lines `99` and `113-117` still state "Nothing below has been executed... because I could not compile". On disk there are now **53** `@(test)` procedures (`24` in `terminal_test.odin`, `5` in `differential_test.odin`, `14` in `boundary_test.odin`, `3` in `alloc_test.odin`, `7` in `integration_test.odin`).
     - `odin/terminal/tests.md:134` states `process/` is not written, whereas `odin/terminal/process/` and `odin/terminal/native_notes/` now exist as untracked sibling files.
     - `odin/terminal/design.md:26` still names the package `terminal` rather than `emaki_terminal`; `odin/terminal/sgr.odin:262` comments that every field of the exported `Decoder` struct is private to the package.
   - **Action:** Refresh `implementation.md` and `tests.md` with actual verified results and test counts (`53`) after fixing High #1 and #2, and align the package-name note in `design.md` and comment in `sgr.odin:262`.

---

## Exact foreground commands to run after fixing High #1 and #2

```sh
set -eu
root="${ODIN_BUILD_ROOT:-$HOME/.builds/odin/emaki}"
mkdir -p "$root/tmp" .raven/terminal-recheck/itf
run_tmp=$(mktemp -d "$root/tmp/run.XXXXXXXX")
trap 'rm -rf "$run_tmp"' EXIT
export TMPDIR="$run_tmp" TMP="$run_tmp" TEMP="$run_tmp"

mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/terminal --forbid vendor/gekko --forbid odin/terminal/process
mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/terminal/consumer --require odin/terminal --forbid vendor/gekko --forbid odin/terminal/process
mise exec -- odin check odin/terminal -no-entry-point -vet
mise exec -- odin test odin/terminal -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/terminal-recheck/test-debug
mise exec -- odin test odin/terminal -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/terminal-recheck/test-speed
mise exec -- odin build odin/terminal/consumer -vet -out:.raven/terminal-recheck/consumer
otool -L .raven/terminal-recheck/consumer
.raven/terminal-recheck/consumer
mise exec -- python -B tests/terminal_oracle/check.py
mise exec -- .raven/raven lean prove odin/terminal/proofs/Verified.lean
mise exec -- .raven/raven quint check odin/terminal/terminal.qnt
mise exec -- odin build odin/terminal/replay -o:speed -vet -vet-packages:main -out:.raven/terminal-recheck/replay
mise exec -- quint test odin/terminal/terminal.qnt --match 'Test$' --backend typescript --seed=12345 --out-itf '.raven/terminal-recheck/itf/{test}.itf.json'
.raven/terminal-recheck/replay .raven/terminal-recheck/itf/*Test.itf.json
RAVEN_RUNNER=odin/terminal/replay mise exec -- .raven/raven quint test odin/terminal/terminal.qnt safe 100 60 12345
mise exec -- quint run odin/terminal/terminal.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript --verbosity=1
```

Also run a negative tamper check by copying `.raven/terminal-recheck/itf/guardTest.itf.json` to `.raven/terminal-recheck/tampered.itf.json`, altering one expected field (e.g. `p`), and verifying `.raven/terminal-recheck/replay .raven/terminal-recheck/tampered.itf.json` exits nonzero naming the row and field.
