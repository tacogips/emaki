# Design review: `odin/pdf_bridge`

**Verdict: Approved (`approved: true`)**

Independently reviewed [design.md](design.md), [proofs/PdfBridge.lean](proofs/PdfBridge.lean), and [bridge.qnt](bridge.qnt) against:
- Workflow and verification contract: `.riela/workflows/pdf-bridge/README.md`, `.riela/workflows/pdf-bridge/verify.py`, `tests/gpu_boundary.py`, `AGENTS.md`, and `.agents/skills/odin-package-design/SKILL.md`.
- Rust reference intent at `6937479572a8e8fa83aecd514469fa73a44d409d`: `crates/emaki-gpui/src/kit/custom_element.rs` and `crates/emaki-gpui/src/kit/pdf_embed/renderer.rs`.
- Real Odin packages and callers: `odin/element_host/{types,host,registry,pdf,markdown}.odin`, `odin/element_host/host_integration/main.odin`, `odin/rich/rich.odin`, `odin/rich_editor/{panel,frame,draw,layout,window}.odin`, `odin/rich_paint/{types,geometry,plan,encode,painter,ordered}.odin`, `odin/rich_images/images.odin`, `odin/page/{coords,embed_spec}.odin`, `odin/editor_video/bindings.odin`, `vendor/gekko/gpu/{pass,resources}.odin`, `vendor/gekko/metal/renderer.odin`, `vendor/gekko/images/{types,plan,upload,painter}.odin`, and `vendor/gekko/text/line.odin`.
- Pinned toolchain and proof evidence: Odin `dev-2026-12-nightly:709b1cf`, Lean `4.36.0`, Quint `0.35.0`, `vendor/raven/cli/quint.odin`, contract stamp `.raven/pdf-bridge-contract.json` (all three file SHA-256 digests match), proof log `.raven/pdf-bridge-prove.log` (`axiom audit ok`, 132 declarations, 46 theorems, only `propext`/`Classical.choice`/`Quot.sound`, `quint check` exit 0), and independent Quint simulations (`2000` samples x `60` steps seed `12345`, `500` samples x `100` steps seed `42`, both exit 0 with 0 `safe` violations).

## Resolution of prior findings

1. **Empty-to-empty revision OOM realizability (`bridge.qnt:46`, `design.md:56, 62`) — Resolved.**
   - `bridge.qnt` now gates `"alloc"` failure in `report` on `i.pay != 0 or s.pay != 0`. Verified against `odin/element_host/host.odin:256-312` and Odin's zero-size allocation behavior: when `i.pay != 0`, staging and `element_host.report` perform non-zero allocations; when `i.pay == 0` and `s.pay != 0`, `element_host.report` allocates `kept` (`len(old) > 0`); when `i.pay == 0` and `s.pay == 0` on a newer revision, zero allocations occur and tombstones retire cleanly. A directed trace for empty revision advance with a mounted tombstone and `alloc` fault is required.
2. **Panel-binding and panel-switch lifecycle (`design.md:20-21, 23, 62`) — Resolved.**
   - `init` binds the initial non-nil ready panel. First `sync` (positive revision) and same-revision `sync`/`encode` require `panel == b.panel` (returning `Stale` on mismatch, `Invalid` on nil/unready panel). Only after a first committed `sync` may `sync(b, next_panel, revision)` atomically switch `b.panel = next_panel` at a strictly greater revision upon `host.report` commit, ending the borrow of the old panel on commit and preserving the prior binding on failure. Directed tests cover all mismatch, rollback, and post-rebind rejection cases.
3. **Persistent failure suppression and hook-free nested probes (`proofs/PdfBridge.lean:63-68`, `bridge.qnt:7, 27-30, 61-66, 76, 91-94, 124, 137-141`, `design.md:23, 48, 52, 54, 58, 62`) — Resolved.**
   - `PdfBridge.lean` adds `suppress` and proven theorem `suppression`.
   - `bridge.qnt` models persistent `failed`/`reason` state and the explicit `retry` op without equating `paint` with `retry`, preserves failure records across hide/show, unchanged reports, same-page selection, pre-cancellation, and limit skips, and verifies recovery after `retry` or admissible demand change.
   - `design.md:52` specifies a concrete hook-free nested-probe mechanism for live states (including empty/hidden): trigger a newer-revision `sync` with a ready 1-book candidate panel (or 1-book staging input in the decision core) whose controlled allocator disarms, invokes the nested `page`/`paint` operation under the live `busy` guard (`Busy` before argument checks), and returns `Out_Of_Memory` so outer state and binding remain unchanged.
4. **Prior clarifications — Resolved.**
   - Relative imports for `odin/pdf_bridge`, any decision subpackage, and `odin/pdf_bridge/replay` (matching `vendor/raven/cli/quint.odin:63`) vs. external `emaki:pdf_bridge` in `consumer` (`design.md:13`).
   - `set_visible` returns `Stale` before first committed `sync` (`design.md:22`), matching `odin/element_host/host.odin:179`.
   - Anisotropic-safe `fit` converts bitmap pixels to logical extents via `req.scale` before uniform minimum fit (`design.md:36`), matching `vendor/gekko/images/plan.odin:115-129`.
   - `DEFAULT_LIMITS` bounds validation and full `encode` pre-checks (`painter.ready`, `painter.renderer == b.renderer`, `gpu.ready`, renderer value snapshot equality — valid since `gekko_metal.Renderer` has only comparable enum/pointer fields — `gpu.owns_command`, `gpu.owns_texture`, `text.scale_for_target`, and `fallback.draw != rp.routing_provider().draw`) before layout/render (`design.md:20, 23, 44`).
   - Direct `rich_editor.Panel` + `encode_frame` composition and the missing pre-encode hook in `rich_editor.Client` are explicitly scoped (`design.md:13`).

## Verified design properties

- **Package and GPU boundaries:** Single Darwin composition package using Gekko `gpu`, `images`, and `text` only (no `gekko/metal`, `vendor:darwin/Metal`, `gputest`, file resolver, or second editor), with `#+test` isolation and `tests/gpu_boundary.py` / `deps.py` compatibility.
- **Editor and media composition:** Exact mask parity with `rich_paint.build_panel` using public `rp.rect_intersect`, `rp.irect_to_rect`, and `rp.media_placement`; `rich_editor.encode_frame`'s `ordered_media` keeps attached video observers first while the scoped PDF provider handles PDFs and forwards non-PDF IDs to `fallback`; scissor restoration via `gpu.set_clip(..., req.clip_px)` after `images.emit_draws` matches `odin/rich_paint/types.odin:109`.
- **Ownership, budgeting, and formal contracts:** Per-slot handle conservation, full-charge admission with cropped-charge retention, eviction before changed admissible raster without evicting on inadmissible limit skips, release-in-flight via Gekko retained command buffers, and Bukko `element_host.Provider` contract are consistent across `design.md`, `proofs/PdfBridge.lean`, and `bridge.qnt`.

## Non-blocking implementation reminders

- Keep `sync` zero-allocation on both unchanged same-revision reports and newer empty-to-empty reports (`len == 0`) so allocator-fault sweeps and Quint replay match `bridge.qnt:45-46` without fabricating outcomes.
- When abstracting upload/emit for headless `replay/` (whether via a decision subpackage or headless core entry points), ensure `replay/` drives the exact same production `busy` guard, staging, failure-suppression, and `element_host.Registry` transitions that `Bridge` calls, with zero test hooks in production code.
