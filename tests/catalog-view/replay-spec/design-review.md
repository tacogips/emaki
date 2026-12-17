> Historical review of the original replay design. The extension for hidden
> replacement after f7a9c04 requires a separate review.

# Public Catalog Replay Design Review

## Verdict

**APPROVED (`approved: true`)**

Independently reviewed the revised [design.md](file:///Users/taco/gits/tacogips/emaki/.raven/pin-consumers.joVWMuBf/model/tests/catalog-view/replay-spec/design.md) (118 lines) and [Replay.lean](file:///Users/taco/gits/tacogips/emaki/.raven/pin-consumers.joVWMuBf/model/tests/catalog-view/replay-spec/Replay.lean) (178 lines, SHA-256 `982550cc330ff46da67d0846c10c3fa9059eb633e3c4c79245a20c54dc45c77c`) against:
- `.riela/workflows/catalog-replay/README.md`, `tests/catalog-view/design.md`, `tests/catalog-view/design-review.md`, `tests/catalog-view/check.py`, `tests/catalog-view/test_gate.py`, and `tests/catalog-view/consumer/main.odin`,
- `odin/catalog_view/{view,nav}.odin`, `odin/pdf_reader/{registry,reader,frame,pages,geometry}.odin`, `odin/pdf_cache/{cache,core,image}.odin`, `odin/pdf_cache/withdraw_integration.md`, `odin/page_catalog/{grid,gesture}.odin`, `odin/page/coords.odin`, and `odin/pdf_viewport/pdf_viewport.odin`,
- Pinned Rust references `.raven/reference/page-catalog/{catalog_grid,catalog_view}.rs` (SHA-256 verified: `36c7c856620c6172cbe7cb91534e34e33d0b47846ade07403cf14c0e0bb15b62` and `ea367f86df111a62a4b539b0d68f232c3c0485aace4c2950e690670d1cf3a0b6`),
- Pinned Raven CLI sources `vendor/raven/cli/{quint,lean}.odin`, `lean-odin/audit_axioms.py`, and `.agents/skills/odin-package-design/SKILL.md`.

All four prior blocking findings and all three non-blocking notes have been resolved accurately without modifying production code (`git status --short` shows only `tests/catalog-view/replay-spec/`). No new blocking issues were found.

---

## Independent Verification of `Replay.lean`

- **Command executed (foreground, checkout root, scoped scratch from `scripts/odin_paths.py`, scratch cleaned on exit):**
  `RAVEN_LEAN_OLEAN="$run/olean" mise exec -- .raven/raven lean prove tests/catalog-view/replay-spec/Replay.lean`
- **Exit status:** `0`
- **Complete log:** `.raven/catalog-replay-design-review.log`
- **Toolchain & digest:** Lean `4.36.0` (`arm64-apple-darwin24.6.0`), `Replay.lean` SHA-256 `982550cc330ff46da67d0846c10c3fa9059eb633e3c4c79245a20c54dc45c77c`.
- **Axiom audit output:**
  `axiom audit ok: tests/catalog-view/replay-spec/Replay.lean (263 declarations, 110 theorems, only propext/Classical.choice/Quot.sound)`
- **Prior design logs checked:** `/private/tmp/catalog-design.snLWJ2aO/.raven/{prove-final.log,offsets.log}` match the same SHA-256 and audit output (`complete exit=0`).
- **Statement & proof review:**
  - Zero `sorry`, `admit`, custom `axiom`, `native_decide`, `unsafe`, `implemented_by`, `extern`, `partial`, or `IO`.
  - **Stale-generation invariants (`Cache`, `Work`, `advance`, `Current`, `progress`, `history`, `stale_forever`, `withdrawn_forever`, `reissue`):** Faithfully abstracts single-key monotonic generations with gaps, `Pending`/`Missing`/`Ready` transitions, withdrawal without evicting `Ready`, and `apply_slot`'s `Pending && generation == g` check (`odin/pdf_cache/cache.odin:469`). `withdrawn_forever` strengthens the stale-generation proof so arbitrary subsequent histories starting from `⟨old, .missing, a⟩` (immediately post-withdrawal) can neither make `.poll old` non-inert nor install `.ready old`, reducing to `stale_forever` upon the first fresh launch (`old < fresh`). `reissue` binds the concrete `oldResultTest` and `reissueTest` transitions.
  - **Frame & lease conservation (`Phase`, `Slot`, `Action`, `step`, `Balanced`, `preserves`, `conserved`, `stale_signal`, `two_slots`):** Faithfully models reusable host slots, strictly increasing `Frame_Id` issuance, `Prepared`/`Submitted(none | some ok)` phases, single-signal acceptance, sweep retirement, and lease accounting across valid and invalid actions. `preserves`, `conserved`, and `two_slots` prove the three conservation laws for all finite histories; `stale_signal` proves an older ID cannot signal a reused slot.
  - Scope assumptions and limits in `design.md` lines 93–95 accurately state what is proved vs. checked by public replay without overclaiming.

---

## Resolution of Prior Blocking Findings

1. **Hidden `cv.replace` defect (`odin/catalog_view/view.odin:494-496`) — Resolved.**
   - `design.md` lines 24 and 27–29 restrict `cv.replace` to `visible == true`, explicitly document `view.odin:494-496` as an excluded pre-existing production defect (never modeling the broken `demand_active == true && !pc.demanded(K)` pair as expected state), and require rejecting hidden replacement before dispatch.
   - `abortTest` (line 87) now uses empty clip while visible (which survives range reset under `view.odin:490-493`) and `hiddenTest` (line 85) runs replacement after `show`.

2. **Select normalization (`odin/page/coords.odin:96`) — Resolved.**
   - `design.md` line 12 specifies exact integer floor `(floor(clamp(dx,0,120) * 10000 / 120), floor(clamp(dy,0,160) * 10000 / 160))`.
   - Independently verified in Python against Odin's exact `grid.fraction` (`f64`) -> `grid.to_norm` (`f32`) -> `page.local_axis` (`f32 / 1.0 * 10000.0`, `floor_f32`) path: `0` mismatches across all `121` offsets for `d = 120` and all `161` offsets for `d = 160` (`282/282` exact matches).
   - `selectTest` (line 82) explicitly exercises the non-quarter odd-scroll case (`scroll = 1`, local `y = 41` -> `(5000, 2562)`).

3. **`set_card_size(120)` before geometry-computing setters — Resolved.**
   - `design.md` line 11 requires `set_card_size(120)` before any `set_range`, `set_viewport`, or `replace` (and restricts keys/scrolling to after viewport). Verified against `view.odin:538-552, 629-649, 758, 812, 835, 1193`: no other operation invokes `geometry()` or `commit_layout()` before `set_card_size(120)`, and `set_card_size(120)` at full `[0,12)` produces integral `max_scroll = 2016`, matching `design.md` line 14.

4. **Clip-suppressed Browse `pointer_up` (`odin/catalog_view/view.odin:1424-1430`) — Resolved.**
   - `design.md` line 23 explicitly distinguishes releases outside `c.rect` (`Event_Kind.None, consumed = false`), inside `c.rect` and `outer_clip` (`Page_Activated, consumed = true`), and inside `c.rect` but outside `outer_clip` (`Event_Kind.None, consumed = true`).
   - `enterTest` (line 79) explicitly witnesses both `(60, 160)` (`None, consumed = true`) and `(60, 168)` (`None, consumed = false`) at `248×112`, `scroll = 0`.

## Resolution of Prior Non-Blocking Notes

- **Dirty bit on miss-retiring `pointer_down` (`view.odin:1308, 1328`):** Explicitly specified in `design.md` line 23 and witnessed in `escapeTest` (line 80).
- **`stage_audit` Darwin guard for `tests/catalog-view/replay/*.odin`:** Explicitly specified in `design.md` line 100 (`#+test` line 1, `#+build darwin` line 2, plus `test_gate.py` negative controls).
- **`Replay.lean` strengthening:** Added `withdrawn_forever` (`Replay.lean:64-76`) and linked to `oldResultTest` in `design.md` line 93.

---

## Independent Source & Requirement Verification Summary

- **Public API & observation surface:** Every `cv.*`, `rd.*`, and `pc.*` procedure and struct field cited in `design.md` (including `pc.cache_core`, `pc.inspect`, `pc.demanded`, `pc.cache_payloads`, `pc.cache_uploads`, `cache.upload_attempts`, `rd.registry_*`, `rd.reader_*`, `rd.frame_*`, `rd.ticket_abort`) is exported and accessible from an external package without private inspection or production edits.
- **Scenarios & worker barriers:** All 6 worker tests (`oldResultTest`, `reissueTest`, `sharedTest`, `distinctTest`, `lastReleaseTest`, `windowTest`) and all 13 interaction/lifecycle tests (`arrowsTest`, `wheelTest`, `enterTest`, `escapeTest`, `reflowTest`, `selectTest`, `fullTest`, `replaceTest`, `hiddenTest`, `emptyTest`, `abortTest`, `reuseTest`, `leasedTest`) trace consistently against `view.odin`, `nav.odin`, `grid.odin`, `gesture.odin`, `registry.odin`, `reader.odin`, `frame.odin`, `pages.odin`, `geometry.odin`, `pdf_viewport.odin`, `cache.odin`, `core.odin`, and `image.odin`.
- **Gate, staging, controls & evidence:** `stage_replay(g)` integration before pending full-gate requirements, `--replay-only` mode, depth-3 staging (`#+test` stripped, relative imports verified), Rust-backend Quint `0.35.0` CLI flags (seeds `12345`/`12346`, `100` traces, depth `40`, no fallback), vetted binary replay, strict JSON/ITF rejection controls, both unique mutation anchors (`odin/catalog_view/nav.odin:83` -> `arrowsTest` step 5 `scroll` `136` vs `168`; `odin/pdf_reader/pages.odin:403` -> `reuseTest` step 8 `accepted` `false` vs `true`), and the 8-stage `CATALOG_REPLAY_EVIDENCE/manifest.json` contract (`lean`, `witnesses`, `random`, `replay`, `worker`, `vetted`, `closure`, `mutations`) satisfy all obligations in `.riela/workflows/catalog-replay/README.md` and `tests/catalog-view/design.md`.

## Blocking Findings

None.
