# Design Review: `odin/text_cache`

Verdict: **APPROVED** (`approved: true`)

Independently reviewed revised `odin/text_cache/design.md` (Riela `text-cache-session-157`, attempt 2) against:
- Reference sources under `.raven/text-cache-reference/crates/emaki-gpui/src/kit/{text_cache.rs,layout.rs,text_element.rs,rich_editor/rich_text_element.rs}` (commit `6937479572a8e8fa83aecd514469fa73a44d409d`)
- Production Odin packages `odin/rich_layout`, `odin/rich_editor`, `odin/rich_paint`, `odin/typography`, `odin/decor`, `odin/rich`, `odin/highlight`, and `vendor/gekko/text`
- Proof coverage (standalone Quint 0.35.0 `--backend rust` + Lean via `.raven/raven`) and resource/lifetime constraints
- All five actionable findings from the prior design review

---

## Resolution of Prior Review Findings

1. **[Resolved] Dynamic index metadata charging, commit-without-allocation, and `R <= B`:**
   - Ticket storage is fixed inline (64 slots in the cache header, zero dynamic bytes, reported separately).
   - The single chained hash index starts lazily at `nil` / `cap == 0` / `R == 0` (valid for all budgets including `B == 0`) and is freed with its full byte charge subtracted whenever visible count drops to zero (including `clear` or `invalidate` with outstanding retired leases).
   - Admission computes post-eviction capacity `max(cap, 8, pow2(n))` and `ΔM` on each trial, enforces checked `F <= R <= B` and `C <= available` then `ΔM <= available - C` (avoiding `u64` overflow), pre-allocates any replacement bucket array *before* unlinking victims so OOM aborts unchanged and commit performs zero allocations, and explicitly specifies exact-fit tests at `B = C + 8 * size_of(rawptr)` and one byte below.
2. **[Resolved] Ticket safety across destroy + reinitialization and payload/cost boundary:**
   - `owner_id` is allocated from a single non-generic process-wide monotonic checked `u64` CAS counter starting at `0` (issuing `>= 1`, returning `.Exhausted` unchanged at `max(u64)`, never recycled, independent of struct address). Checked exhaustion is specified for `epoch`, `ticket_serial`, `pins`, `entry_id`/`insert_seq`, `parent_edge_count`, and the 64-slot ticket table.
   - Store API commits to parametric `Cache(Shape_Payload, Layout_Payload)` with init-bound non-failing `shape_destroy`/`layout_destroy` and typed cost-validation procedures verifying `Cost{odin_bytes, native_bytes}`.
   - Deterministic native estimate formula is explicitly defined: `512*T + 128*A + 64*S + 256*Fnt + 2*U + 48*I + 16*G` (nonzero for every nonempty shape and owned-glyph layout; zero for empty shapes and aliased full-row layouts that retain no CF handles).
3. **[Resolved] `rich_layout` preflight order, validation compatibility, and off-lattice total-fit fallback:**
   - Both cached and uncached paths run `rich_layout.validate` (document UTF-8, `t.family_list_for_slot` ignoring inactive `Font_Slot.name`, and raw finiteness on every float in `Content` and `Options` before clamping/defaults) and complete `native_fonts_init` (`t.parse_font_family_list` and family resolution) *before* `begin_frame`, preserving Contract 4 on all invalid requests.
   - `rich_layout.validate` preserves existing range-clamping/splitting compatibility (`spans`, `marks`, `tokens`, `marked`, finite `span.font_size` clamp to `[1, 400]`, finite `line_height <= 0` default to `size * 1.35`), cleanly separated from strict `text_cache` key preflight.
   - Off-lattice `plan_total_fit_rows` proposals (such as `"a \u0301b"`) discard the proposal and spacings and fall back to greedy breaks in both paths.
4. **[Resolved] Workspace cache controls, CF handle ownership, full-row alias, and Pass 2 capture-then-publish:**
   - Preserves `workspace_init(w, a)` and uncached `build(p, w, data, options)` unchanged while adding minimal `Workspace` controls (`workspace_init_with_cache`, `workspace_cache_clear`, `workspace_cache_stats`, and a private per-Workspace native call probe) and routing `rich_editor/layout.odin`'s existing `rl.build_commands` call with zero edits to `rich_editor`.
   - `cf_text` is explicitly retained (+1) alongside `CTTypesetter` and immutable `CFAttributedString` for nonempty shapes (all three `nil` for empty shapes), with reverse unwind on failure and typesetter destroyed before attributed string and text.
   - Full-row alias uses `alias_full_row = true` (no raw pointer, no duplicate row charge) resolved through the protected parent shape's `face_of` map; Pass 2 captures rows into a detached layout while emitting geometry and calls `publish_layout` only after all rows succeed.
5. **[Resolved] Deterministic cascading eviction order, Quint/Lean edge cases, and reference differences:**
   - Iterative greedy victim planning rescans from the beginning on `(is_recent, is_shape, last_epoch, insert_seq)` with `live_children - planned_removed_children == 0` (including a synthetic planner fixture test for the stale-parent-after-recent-child edge case); `publish_layout` refreshes its visible parent's `last_epoch` on commit.
   - Quint explicitly covers `publish_layout` on a retired parent, duplicate visible key publication, full 64-slot ticket exhaustion, clean destroy + reinit at the same address rejecting a saved pre-destroy ticket with reissued slot/serial, index growth/ΔM/OOM, cascading eviction, last-visible index teardown with retired pins, and all checked exhaustion limits.
   - Lean obligations cover `ΔM` in the overflow-guarded admission equivalence (`C + ΔM <= B - (R - F) <-> R - F + C + ΔM <= B`) and transitive parent protection (`pins(L) > 0 => L live => edges(parent(L)) >= 1`).
   - Reference differences accurately document absent `TextRun.background_color` and `UnderlineStyle.wavy` on `rich_layout.Style`, explicit size in shape keys, shape reuse on width miss, and atomic admission replacing Rust's overdraft-permitting `evict_stale()`.

---

## Independent Verification Evidence

- Foreground verification command exited **0**; complete log: `.raven/text-cache-design-review.FHD8q2fx/verify.log`.
  - Checked guarded 64-bit admission arithmetic `(C <= B - (R - F)) && (ΔM <= (B - (R - F)) - C)` against exact natural arithmetic `(R - F + C + ΔM) <= B` and `u64` non-overflow across 153,000 boundary tuples including `0`, `1`, `8`, `64`, `2^32`, `max(u64) - 64`, `max(u64) - 1`, `max(u64)`.
  - Verified all referenced symbols across `odin/rich_layout`, `odin/rich_editor`, `odin/rich_paint`, `odin/typography`, and `vendor/gekko/text`.
  - Verified `odin/rich_layout` pre-change dependency closure via `.agents/skills/odin-package-design/scripts/deps.py odin/rich_layout --require vendor/gekko/text --forbid odin/rich_paint` (exit 0).
- Audited every float field in `rich_layout.Content`, `rich_layout.Options`, `typography.Text_Style_Spec`, `decor.Palette`, `decor.Line_Format_Style`, `decor.Mark_Style`, `rich.Rich_Span`, `rich.Block_Layout`, `rich.Element_Metrics`, and `highlight.Line_Token` against the Editor Preflight section: complete coverage, no missing float field.

## Non-Blocking Implementation Notes

- When implementing the admission planner in `odin/text_cache`, storing `planned_evict` / `planned_removed_children` and an intrusive victim-plan link on nodes (or using detached temporary arrays under `store_allocator` cleared/freed on every exit) both satisfy the contract; either way, ensure `publish` restores all temporary planning state before returning on rejection or OOM.
- During `rich_layout` integration, ensure `begin_frame` returning `.Exhausted` counts a bypass and falls back cleanly to the uncached build path without failing the build, matching the Store Protocol table.
