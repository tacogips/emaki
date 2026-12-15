# Review: `odin/protocol` (Headless Command Protocol)

- **Baseline:** `6937479` (`.raven/protocol-reference/crates/emaki-core/src/protocol.rs`, `protocol/wire.rs`, `protocol/tests.rs`)
- **Targets reviewed:** `odin/protocol/{design.md,implementation.md,tests.md,types.odin,codec.odin,engine.odin,helpers_test.odin,codec_test.odin,engine_test.odin,oracle_test.odin,protocol.qnt,proofs/Protocol.lean,consumer/main.odin,replay/main.odin}`; cross-checked against `odin/{rich_commands/commands.odin,rich/rich.odin,document/history.odin,drawing/drawing.odin,stream/stream.odin,lasso/extract.odin,editor/editor.odin,heightmap/heightmap.odin}`
- **Toolchain:** `odin version dev-2026-12-nightly:709b1cf`, `quint 0.35.0`, `.raven/raven` (macOS 64-bit)
- **Verdict:** **REQUEST CHANGES** — The Odin implementation (`types.odin`, `codec.odin`, `engine.odin`), external consumer, replay runner, Quint model, and all **35/35** native tests (including the newly added `oracle_test.odin`, previously uncompiled/unrun) pass every foreground verification gate cleanly with `-vet`, strict memory tracking (`ODIN_TEST_FAIL_ON_BAD_MEMORY=true`), zero leaks, zero bad frees, zero Gekko/GPU dependencies (`/usr/lib/libSystem.B.dylib` only), and passing tamper detection. However, independent proof-correspondence review uncovered one **Medium (blocking)** defect in `odin/protocol/proofs/Protocol.lean`: `seek` omits the liveness guard (`id ∈ s.cur.ids`), so a stale seek on an absent/undone ID overwrites the restored video position in Lean (directly contradicting `engine.odin:657-667`, `protocol.qnt:164-168`, and `design.md:224-225`), and `inPatch`/`refresh_eq`/`patch_empty_iff` are generic `Fin 8 → Nat` tautologies unconnected to any modeled transition (`design.md:301-303`). Several non-blocking **Low** items (stream ID exhaustion error class, Quint/replay scope gaps, test-matrix polish, and stale/contradictory counts and status in `tests.md` and `implementation.md`) are also recorded below.

---

## Independent verification results

All checks were executed independently in the foreground from the repository root with `TMPDIR="$HOME/.builds/odin/emaki/tmp"` and complete logs captured under `.raven/`. No code, test, proof, model, or `mise.toml` files were edited during this review.

| Check | Command | Exit | Result & Log |
| --- | --- | --- | --- |
| Package check (`-vet`) | `odin check odin/protocol -no-entry-point -vet` | `0` | Clean, 0 warnings/errors (`.raven/protocol-review-check-vet.log`) |
| Native tests (`-debug -vet`, strict mem) | `odin test odin/protocol -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/protocol-debug` | `0` | **35/35 passed** in 1.03s, 0 leaks, 0 bad frees (`.raven/protocol-review-debug.log`) |
| Native tests (`-o:speed -vet`, strict mem) | `odin test odin/protocol -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/protocol-speed` | `0` | **35/35 passed** in 139.37ms, 0 leaks, 0 bad frees (`.raven/protocol-review-speed.log`) |
| Native tests (`-o:speed -vet -disable-assert`, strict mem) | `odin test odin/protocol -o:speed -vet -disable-assert -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/protocol-speed-noassert` | `0` | **35/35 passed** in 89.02ms, 0 leaks, 0 bad frees (`.raven/protocol-review-speed-noassert.log`) |
| Consumer build (`-vet`) | `odin build odin/protocol/consumer -vet -out:.raven/protocol-consumer` | `0` | Clean build (`.raven/protocol-review-consumer-build.log`) |
| Consumer run | `.raven/protocol-consumer` | `0` | `protocol consumer ok: text 8 bytes, revision 1` (`.raven/protocol-review-consumer-run.log`) |
| Consumer linked libs | `otool -L .raven/protocol-consumer` | `0` | `/usr/lib/libSystem.B.dylib` only (no Metal/AppKit/GPU) (`.raven/protocol-review-consumer-otool.log`) |
| Consumer transitive deps | `mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/protocol/consumer --require odin/protocol --forbid vendor/gekko` | `0` | 14 headless Odin packages, 0 `vendor/gekko` or UI/GPU imports (`.raven/protocol-review-deps.log`) |
| Raven Lean proof & axiom audit | `.raven/raven lean prove odin/protocol/proofs/Protocol.lean` | `0` | `axiom audit ok: odin/protocol/proofs/Protocol.lean (215 declarations, 85 theorems, only propext/Classical.choice/Quot.sound)` (`.raven/protocol-review-lean.log`) |
| Raven Quint check | `.raven/raven quint check odin/protocol/protocol.qnt` | `0` | Clean (`.raven/protocol-review-quint-check.log`) |
| Quint invariant simulation (1,000 samples) | `quint run odin/protocol/protocol.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345` | `0` | `[ok] No violation found` (`max=61, min=61, average=61.00`) (`.raven/protocol-review-quint-run-1000.log`) |
| Replay runner build (`-o:speed -vet`) | `odin build odin/protocol/replay -o:speed -vet -vet-packages:main -out:.raven/protocol-replay` | `0` | Clean build (`.raven/protocol-review-replay-build.log`) |
| Quint directed `_run` witnesses | `quint test odin/protocol/protocol.qnt --match '_run$' --backend typescript --seed=12345 --out-itf '.raven/protocol-review-traces.6QCeMhks/{test}.itf.json'` | `0` | **7/7 passing** (`identical_run`, `branch_run`, `reversed_run`, `stacked_run`, `stream_run`, `canvas_run`, `selection_run`) (`.raven/protocol-review-witness-gen.log`) |
| Directed witness ITF replay | `.raven/protocol-replay .raven/protocol-review-traces.6QCeMhks/*_run.itf.json` | `0` | `Replayed 7 traces (emaki_protocol) leaks=0 bad_frees=0`; 67 steps, max history depth 5, positive coverage on all 18 modeled ops (`.raven/protocol-review-witness-replay.log`) |
| Tamper check (`PROTOCOL_TAMPER=id`) | `PROTOCOL_TAMPER=id .raven/protocol-replay .raven/protocol-review-traces.6QCeMhks/*_run.itf.json` | `1` (expected fail) | Caught at `branch_run` step 2 (`elem`): `res.direct.rid` and `res.coded.rid` expected `2` actual `1` (`.raven/protocol-review-tamper-id.log`) |
| Tamper check (`PROTOCOL_TAMPER=patch`) | `PROTOCOL_TAMPER=patch .raven/protocol-replay .raven/protocol-review-traces.6QCeMhks/*_run.itf.json` | `1` (expected fail) | Caught at `branch_run` step 1 (`ins`): `res.direct.groups` and `res.coded.groups` expected `[0, 1, 7]` actual `[0, 1]` (`.raven/protocol-review-tamper-patch.log`) |
| Randomized Quint ITF replay | `RAVEN_RUNNER=odin/protocol/replay .raven/raven quint test odin/protocol/protocol.qnt safe 100 60 12345` | `0` | `[ok] No violation found`; `Replayed 100 traces (emaki_protocol) leaks=0 bad_frees=0` in `.raven/traces.7485916000`; 6,000 steps, max depth 6, positive changed coverage on all 18 modeled ops (`.raven/protocol-review-quint-test.log`) |

---

## Independent audit summary

### 1. Functional parity & source-level fixes (`types.odin`, `engine.odin` vs `protocol.rs`)
- **Command inventory (`types.odin:68-187`):** All 20 Rust `FrontendCommand` variants, 3 `Media` variants (`rich.Image`, `rich.Video`, `rich.Custom`), and 2 `Lasso_Hit` variants (`Text_Span`, `Media_Element`) are represented as native Odin discriminated unions over named payload structs (including distinct empty structs) with `command_tag` mapping `1..20` (`0` for `nil`).
- **Reused packages, no duplicate engines:** `engine.odin` delegates text/selection/rich/paired history to `rich_commands` (`rc`), geometry/extraction to `lasso`, shapes/history to `drawing`, chat/composer to `stream`, and uniform row/viewport constants (`20`, `600`) to `editor`. No second editor, parallel undo log (`rich_done`/`rich_undone`), or cloned backend for diffing exists.
- **Source-level fixes verified:**
  - *Paired history:* `rc` owns the single paired undo/redo history; `do_history` (`engine.odin:586-650`) respects effective `rows == 0 || depth == 0` so undo never falls through to older core-only entries past the 1,000-entry rich cap or byte trimming.
  - *Monotone identity & seek survival:* `e.next_rich` starts at `1`, increments only on commit, rejects `max(u64)` with `.Id_Exhausted`, and is never reset by store restoration. `do_seek` (`engine.odin:653-691`) requires a live `rich.Video` with that ID, compares `min(v.t_ms, dur)` against `cur` before mutating, reserves `e.seeks` before mutation, and `do_history` reapplies `e.seeks` infallibly after `rc.undo`/`rc.redo`.
  - *Inline insertion adapter:* `do_insert_element` (`engine.odin:698-782`) floors `anchor` with `document_clamp_char_boundary`, prepares a validated store via `rich.store_restore` (mapping existing rows with `rich.map_element`, appending `.Inline` with `rich.clamp_metrics(1, 1, 1)`), calls `rc.edit` once while the original directed selection is live so undo restores it verbatim, and swaps `c.store` with `prepared` after commit.
  - *No-ops and effect-derived patches:* `do_insert_text` skips empty cuts with empty insertion (`from == to && n == 0`), while nonempty identical replacements commit through `rc.edit` and advance revision once. `do_history` predicts both `Selection` (including `selected_text` changes when offsets stay equal) and `Rich` (with seek overlay) before `rc.undo`/`rc.redo`. `do_scroll`, `do_composer_insert`, `do_append`, `do_finish`, `do_navigate`, and `do_lasso` each emit exact group deltas matching field-by-field projection comparisons.
  - *Scroll:* `clamp_top` and `settle_scroll` (`engine.odin:265-288`) match `heightmap.clamp_scroll` and `editor.engine_scroll_to_caret` with the documented shrink-clamp difference.

### 2. Canonical EMP/1 codec & strictness (`codec.odin` vs `design.md`)
- Exact 5-byte header (`'E'`, `'M'`, `'P'`, `VERSION = 1`, `tag`), little-endian scalars, length-prefixed UTF-8 `S`, exact bounds (`MAX_FRAME = 1,048,576`, `MAX_STRING = 262,144`, `MAX_LASSO = 4,096`).
- `command_size` (`codec.odin:98-148`) shares exact validation between direct `dispatch` (`engine.odin:329`) and `encode` (`codec.odin:194`), including nil-union refusal, UTF-8 validation, count/size bounds, and inactive-poster refusal (`!v.poster.present && len(v.poster.value) != 0 -> .Invalid_Data`).
- `parse_frame` (`codec.odin:395-516`) is a single two-pass reader: pass 1 allocates nothing, checks `len(frame) > MAX_FRAME` before scanning, checks remaining bytes before every scalar/string/point/target read (reserving 4 bytes for target count when checking points and 25 bytes minimum per target), rejects non-0/1 booleans, unknown outer/nested tags, invalid UTF-8, and trailing bytes. Pass 2 re-runs over the owned frame copy to populate `points`/`targets` and borrowed string slices.
- Both `encode` (`codec.odin:280-282`) and `decode` (`codec.odin:556-558`) build complete new owners before retiring the previous destination, making self-aliased replacement safe and preserving destination + views on error.

### 3. Ownership, lifetimes, aliasing & package boundary
- `Engine`, `Encoded`, and `Decoded` are zero-initializable single-owner values with repeatable `*_destroy` that release recursively and zero the owner. `engine_init` (`engine.odin:146-165`) guards re-init with `ensure(!e.ready, ...)` and unwinds cleanly on failure.
- Every fallible step in `engine.odin` is staged/reserved before the last fallible commit point; all allocation-fault sweeps (init, encode, decode, direct/coded random corpora, media, and lasso) pass with zero leaks and zero bad frees.
- Public API surface is clean: all representation helpers in `codec.odin` and `engine.odin` are `@(private)`. `consumer/main.odin` compiles with `-vet` using only exported declarations and links only `/usr/lib/libSystem.B.dylib`.
- *Boundary note (acceptable per `design.md:25-27`):* `engine.odin:7` imports `../editor` solely for two constants (`DEFAULT_VIEWPORT_HEIGHT` and `config_default().line_height`), pulling `odin/editor`, `odin/decor`, `odin/heightmap`, `odin/highlight`, and `odin/vim` into `protocol/consumer`'s transitive source list (all headless). `engine.odin:618,620` reads `c.undos[...].image` / `c.redos[...].image` (struct fields on `rc.Rich_Commands` whose element type `rc.Rich_Entry` is `@(private)` in `rich_commands`), without writing them (`design.md:215`).

### 4. Lean proofs, Quint model & replay
- `odin/protocol/proofs/Protocol.lean` passes `.raven/raven lean prove` (`215` declarations, `85` theorems, zero `sorry`/`admit`, standard axioms only), proving identity uniqueness/bounds under `insElem`/`edit`/`undo`/`redo`/`seek`, branch retirement (`fresh_after_undo`, `issued_not_saved`), identical-replacement vs noop cut (`identical_pushes`, `noop_skipped`), undo/redo restoration, stream row isolation/empty-append, and conditional codec prefix lifting (`coded_eq_direct`, `prefix_agree`). **However**, see Medium #1 below for two proof-correspondence gaps (`seek` missing liveness guard; generic patch theorems unconnected to transitions).
- `odin/protocol/protocol.qnt` independently models 18 of 20 commands with token byte widths, marker IDs, paired history, seek map, canvas order/history, and stream/composer state; `safe` holds over 1,000 samples x 60 steps and all 7 `*_run` witnesses pass. `odin/protocol/replay/main.odin` decodes only inputs, converts token indices from actual engine text, drives both direct and coded engines through the public API, detects both `PROTOCOL_TAMPER=id` and `PROTOCOL_TAMPER=patch` on both engines, and replays 107 total traces (6,067 steps) with `leaks=0 bad_frees=0`. See Low #2 for model/replay scope gaps vs `design.md`.

### 5. Native tests (`codec_test.odin`, `engine_test.odin`, `oracle_test.odin`, `helpers_test.odin`)
- All 35 tests compile cleanly with `-vet` and pass across `-debug`, `-o:speed`, and `-o:speed -disable-assert` with strict memory tracking.
- The newly added `oracle_test.odin` (8 tests: ASCII text/selection/revision oracle, canvas/stream oracle, binary delimiters & Unicode, extreme scalars, max lasso & string round-trips, single-bit-flip strictness over all fixtures, media/lasso allocation-failure sweep, and 200-step `run_encoded` vs `run_direct` session check) compiled and passed on the first run with zero leaks or bad frees. See Low #3 for remaining acceptance-matrix gaps and minor quirks.

---

## Actionable findings

### High (blocking)

None.

### Medium (blocking)

1. **Lean proof-correspondence mismatch in `odin/protocol/proofs/Protocol.lean` (`seek` unguarded + disconnected patch tautologies)**
   - **Location:** `odin/protocol/proofs/Protocol.lean:128-137, 300-328, 430-454`
   - **Detail:**
     - `def seek (s : St) (id t : Nat) : St := { s with seeks := (id, t) :: s.seeks }` (`Protocol.lean:129`) unconditionally records `(id, t)` even when `id ∉ s.cur.ids`. Consequently, in the Lean model, seeking an absent/undone identity (e.g., `seek (undo (seek (insElem init sel) 1 5)) 1 9`) updates `seeks` so that a subsequent `redo` yields `pos = some 9`, whereas `engine.odin:657-667`, `protocol.qnt:164-168`, `engine_test.odin:150-155`, and `design.md:218,224-225` all reject stale seeks on absent/abandoned IDs and preserve `5` on `redo`. `pos_absent` (`Protocol.lean:320`) only shows `pos s id = none` while absent, not that `seek` is a no-op when `id ∉ s.cur.ids`.
     - `inPatch`, `refresh`, `refresh_eq`, and `patch_empty_iff` (`Protocol.lean:430-454`) are generic tautologies over arbitrary `before after : Fin 8 → Nat` functions and are not connected to any modeled protocol transition (`insElem`, `edit`, `applyCut`, `undo`, `redo`, `seek`, `startS`, `appendS`, `finishS`) or state projection, falling short of `design.md:301-303` ("Prove patch reconstruction and exact emptiness for these transitions using independently defined effects and projection").
     - Additionally, `design.md:300-301` calls out repeated finish alongside empty append; `append_empty` is proved (`Protocol.lean:376`), whereas `finish_idempotent` (`finishS id (finishS id s) = finishS id s`) is not stated explicitly (only implicit from `finish_isolated`).
   - **Action:**
     1. Guard `seek` with liveness (`if id ∈ s.cur.ids then { s with seeks := (id, t) :: s.seeks } else s`), prove `seek_absent : id ∉ s.cur.ids → seek s id t = s` and a theorem that a stale seek between `undo` and `redo` leaves the restored `pos` unchanged, and re-verify `inv_seek` / `pos_seek` / `pos_seek_other`.
     2. Connect `inPatch`/`refresh`/`patch_empty_iff` to a projection over the modeled protocol state and transitions (proving per-transition exact changed-group characterization and emptiness for no-ops/misses such as `applyCut` no-op, empty `undo`/`redo`, absent `seek`, `appendS` with `0` or inactive ID, and repeated `finishS`).
     3. Add explicit `finish_idempotent` (and optionally `sinv_append`/`sinv_finish` and `inv_init`/`sinv_init`). Re-run `.raven/raven lean prove odin/protocol/proofs/Protocol.lean`.

### Low (non-blocking)

1. **Stream ID exhaustion maps to `.Overflow` instead of `.Id_Exhausted` (`odin/protocol/engine.odin:849-870`)**
   - **Detail:** `do_insert_element` (`engine.odin:700-702`) and `do_canvas_add` (`engine.odin:793-795`) both return `.Id_Exhausted` when their ID counters reach `max(u64)`. `do_submit` and `do_start` delegate to `stream.stream_submit_composer` / `stream.stream_start_stream`, which return `document.Error.Overflow` at `s.next_id == max(u64)` (because `stream.Error :: document.Error` has no `.Id_Exhausted`), so `from_doc` reports `.Overflow` instead of `.Id_Exhausted` (`design.md:87-88`).
   - **Action:** Check `stream.stream_next_id(&e.chat) == max(u64)` in `do_start` (and in `do_submit` when `len(stream.stream_composer(&e.chat)) > 0`) to return `.Id_Exhausted`, and add canvas/stream exhaustion assertions alongside `test_exhaustion_and_overflow_preserve_state`.

2. **Quint model & replay scope gaps vs `design.md:310-320` (`odin/protocol/protocol.qnt`, `odin/protocol/replay/main.odin`)**
   - **Detail:**
     - `protocol.qnt` covers 18 of 20 commands, omitting tag 7 (`Scroll_To`) and tag 20 (`Lasso_Select`), whereas `design.md:310-316` requested fixed lasso fixtures with independently calculated outcomes and deterministic `*_run` witnesses for all tags. (Honest omission is documented in `protocol.qnt:21-22` and `implementation.md:127-128`.)
     - `replay/main.odin:605-616` verifies all modeled fields and `Result` on both `st.direct` and `st.coded`, but does not also compare unmodeled `F` fields (`core_undo`/`core_bytes`/`reduced`, `selected`, `scroll`, `composer_selection`, `elements` order, `shapes` geometry, `has_lasso`/`lasso`) between `st.direct` and `st.coded` (`design.md:320`).
   - **Action:** Optionally add fixed-fixture `lasso` (and a `scroll` witness or multi-line token) to `protocol.qnt` + `replay/main.odin`, and add a direct-vs-coded full-`Snapshot` equality check in `replay/main.odin:compare`.

3. **Test-matrix coverage gaps & minor quirks (`odin/protocol/engine_test.odin`, `odin/protocol/oracle_test.odin`)**
   - **Detail:**
     - **No direct-vs-coded `Harness` test exercises a non-zero `.Scroll` patch:** `test_scroll_matches_editor_engine` (`engine_test.odin:437-509`) runs on a single direct `Engine` and discards `Result` (`_, err := dispatch(...)`), while `test_extreme_scalars_agree` (`oracle_test.odin:256-261`) runs on 3 lines (`max_top == 0`). No test asserts `{.Scroll}` on `Scroll_To`, `{}` on clamped repeat, or `{.Scroll}` on shrink-reclamp across both direct and coded paths.
     - **Media matrix gaps (`design.md:280`):** No engine test covers `duration_ms == 0`, `max(u64)` duration/position in `Insert_Element`, oversized initial `position_ms > duration_ms` preserved on insert and clamped on seek, `Seek_Video` on an `Image`/`Custom` element ID, or explicit assertions on `Image.alt`, `Video.poster`, `Video.playing`, and `Custom.{kind,payload}` from `snapshot`.
     - **`oracle_test.odin` minor quirks:**
       - Lines `171-174`: `chunk := "é\n\x00#" if next_rand(&seed) % 2 == 1 else ""` is immediately overwritten by `if len(chunk) == 0 { chunk = "k" }`, so `test_canvas_and_stream_oracle` never sends an empty `Append_Stream` chunk (if kept, guard `hit` with `len(chunk) > 0` instead).
       - Lines `221-249`: `test_binary_delimiters_and_unicode_through_every_text_command` omits `Insert_Element` with `rich.Video` (`src` and `poster`).
       - Line `309`: comment says "length bumped by one", whereas line `321` writes `bumped[7] = 5` (`327,680`, not `262,145`; `codec_test.odin:215` already tests `262,145`).
     - **Remaining acceptance-matrix gaps (`design.md:279-286`):** byte-budget core history eviction; live media string aliasing (`Insert_Element` borrowing `snapshot().elements[0].media`) and live lasso text aliasing (`Insert_Text` borrowing `snapshot().lasso.text`); lasso same-text-different-crop (`selection_equal` crop branch); and an explicit 0-allocation assertion on a rejected frame scan.
   - **Action:** Add a `Harness`-backed scroll patch test, media edge-case assertions, the dead-branch fix in `oracle_test.odin:171-174` (plus `Video` in line `234`), live media/lasso aliasing, same-text-different-crop lasso, and a 0-alloc rejected-scan check.

4. **Stale and contradictory status/counts in `odin/protocol/tests.md` and `odin/protocol/implementation.md`**
   - **Detail:**
     - `tests.md:5-10,76,89` still states that no test, consumer, Lean, Quint, or dependency check has been compiled or run (written when the test agent lacked shell approval).
     - `implementation.md:6,9,119` has stale/contradictory figures: reports `27` native tests (actual: **35** with `oracle_test.odin`), `87` Lean theorems (actual `.raven/raven lean prove` output: **85 theorems**, 215 declarations), and line `119` still states **"Not machine-checked."** contradicting line `8-9` and the passing Raven Lean audit.
   - **Action:** Refresh `tests.md` and `implementation.md` with the verified counts (`35` tests, `85` theorems, machine-checked via `.raven/raven lean prove`), updated gap list, and log paths after addressing Medium #1.
