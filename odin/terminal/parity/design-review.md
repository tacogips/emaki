# Terminal parity and finding closure — independent design review (Round 3)

## Verdict

**Approved (`approved: true`).**

Independent verification of [design.md](design.md) against `.riela/workflows/terminal-parity/README.md`, the pinned Rust baseline (`git show 6937479:crates/emaki-core/src/term.rs` and `crates/emaki-gpui/src/term_view.rs`), all historical reviews (`odin/terminal/review.md`, `odin/terminal/emphasis/review.md`, `odin/terminal/native_notes/review-r3.md`), current `odin/terminal/{core,process,view,app}` sources, public vendored Gekko APIs (`vendor/gekko/{gpu,text,window,ime}`), `odin/{hop,vim}`, `tests/{gpu,gekko}_boundary.py`, `odin/terminal/emphasis/{cache.qnt,check.py,replay/main.odin}`, `mise.toml`, `core:testing/runner.odin`, and `.riela/workflows/terminal-parity/verify.py` confirms that both Round 2 blockers and all three Round 2 clarifications are fully resolved while retaining all Round 1 fixes. No blocking safety, parity, boundary, or testability defects remain.

---

## Round 2 resolution check

| Round 2 item | Verification against `design.md` and source | Status |
|---|---|---|
| Blocker 1 · `entry_retire_sprites` refusal state | `design.md` lines 103–105 specify leaving `sprite_ok`, `scale`, coverage, and all slots untouched when refusal occurs with zero moves, clearing `sprite_ok`/`scale`/coverage immediately after the first move so partial multi-strip retirement can never appear warm, and letting callers (`view_row_entry`, `view_release_rows`, `view_evict`, `view_retire_sprites`, `entry_ensure_sprites`) control invalidation independently. Matches `retire_test.odin:86-87`, `emphasis_cache_test.odin`, `emphasis/cache.qnt:117-118, 134, 156, 173-174, 317, 369, 377`, and `emphasis/replay/main.odin:465, 470`. | **Resolved** |
| Blocker 2a · Public Gekko APIs (`gm.quad_pixel_box`, `gm.target_size`) | `design.md` line 99 uses only the existing public `gm` import (`vendor/gekko/gpu/pass.odin:28, 40, 47`), reading attachment extents via `gm.target_size(gm.color_target(rpd))` in `view_encode` (matching `vendor/gekko/text/composite.odin:87-96`) and deriving device-free `view_hop_start` extents from `v.m.pixel_w`/`v.m.pixel_h` or rounded logical × scale when both are zero. Satisfies `tests/gpu_boundary.py` and `tests/gekko_boundary.py`. | **Resolved** |
| Blocker 2b · `sprites_made` vs `TRACK_IMAGES` empty-row accounting | `design.md` lines 106–108 and 135 increment `v.stats.sprites_made` per successful `text.upload` (including textureless empty rows via an explicit `empty_upload` flag that skips pinning and drawing, preserving `emphasis_work_test.odin:108, 147, 150` and `emphasis/check.py:302-307` as well as synthetic ready sprites in `retire_test.odin`), while `TRACK_IMAGES` tracks only non-nil row/strip texture handles (`observer.created`, `observer.retired`, `observer.released`), matching `emphasis/replay/main.odin:172-193`. | **Resolved** |
| Clarification 1 · Watchdog child test selection | `design.md` line 60 spawns `os.args[0]` with Odin's runtime `-tests:adapter_shutdown_watchdog` flag (verified in `core:testing/runner.odin:378, 400`) and a child-only environment selector under `-define:TERMINAL_FIXTURES=true` with no compile-time `ODIN_TEST_NAMES` conflict. | **Resolved** |
| Clarification 2 · `row_signature` and `missing-invalidation` compatibility | `design.md` line 77 checks prompt role inside `entry_matches`, retains the exact 6-argument `row_signature(spans, from, n, blink_on, mark_from, mark_to)` for `emphasis_fault_test.odin:107`, and preserves the exact single-line `view_row_entry` hit condition (`rowcache.odin:150`) and `entry_ensure_sprites` warm-hit block (`rowcache.odin:290-292`) for `emphasis/check.py:612, 629`. | **Resolved** |
| Clarification 3 · Explicit memory-tracking/debug flags in parity replay | `design.md` lines 164–173 pass `-debug -o:none` / `-o:speed`, `-define:ODIN_TEST_TRACK_MEMORY=true`, and `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, matching `emphasis/check.py:46-47`. | **Resolved** |

---

## Independent verification summary

- **Scope & constraints:** Edits remain scoped to `odin/terminal` and `tests/terminal_oracle`, with new reports in `odin/terminal/parity`, no PTY/dependency/compiler changes, no real shell execution, and no edits to historical reports, fixed checks, workflow, or `ODIN-PARITY.md`.
- **Core & process correctness:** Covers C1–C7, revision headroom (`revision <= max(u64) - 2` before dispatch), epoch/delivery saturation guards, full `K = (generation, serial, kind)` checks for both envelopes and rejected starts (preserving public `session_retire(s, generation, serial)`), optional nil-by-default `Config.accept_row`, and bounded `shutdown_deadline` watchdog isolation.
- **View, presentation & lifetime:** Covers V1–V6 and E1–E11, including `#a0c0d0` prompt tint (G−R = 32 < 40, preserving `gpu_selection_and_caret_{1x,2x}` verbatim), `#56446b` block caret (relative luminance contrast 6.38:1 vs `FG` and 4.50:1 vs `#a0c0d0`, ≥ 64 channel delta from `BG` and `SHELL_BG`), device-free two-pass Hop sizing/disjoint placement, checked oversized-row slicing and staging, transient `window.defer_frame` + `pending_retry` wakeups, and rollback in `view_init`, `view_proj_start`, `h_init`, and `app/main.odin:start_dirs`.
- **Verification contract (P1–P4):** Specifies audited `parity/Parity.lean` proofs, independent `parity/host.qnt` and `parity/view.qnt` Quint specs with fail-closed `#config(TERMINAL_PARITY_REPLAY, false)` replay in both `-debug -o:none` and `-o:speed`, explicit P3 mutation sensitivity controls (preserving all six existing `emphasis/check.py` anchors and adding unique Return provenance and strip-rebasing controls), and full foreground native + Metal validation gates (`verify.py` and `mise run test`).

---

## Non-blocking implementation notes

1. **`Retired` owner-category bit (`design.md` line 108):** When implementing the owner category passed into `retire_sprite`, store the tracked/row-vs-label flag on `Retired` (`odin/terminal/view/view.odin:34-37`) so `view_collect` and `view_release_all` (`rowcache.odin:515-517, 534-536`) emit `observer.released` only for tracked row/strip handles and call `text.sprite_destroy` without observer notification for retired label handles.
2. **Defaulted parameter on `retire_sprite`:** Give the new owner-category parameter on `retire_sprite` a default value so existing 2-argument call sites in `retire_test.odin` and `emphasis_cache_test.odin` continue to compile unchanged while keeping the exact `\tsp^ = {}\n\tv.stats.sprites_retired += 1\n` anchor for `emphasis/check.py:622`.
