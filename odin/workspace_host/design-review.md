# Workspace Host Design Review

**Verdict:** APPROVED (ready to freeze and implement)

**Reviewed contract inputs (matching `.raven/workspace-host-contract.json`):**
- `odin/workspace_host/design.md` (`sha256:5f57db9327c5ce6980a3d1c706c9e70450ad2ce22307753099923f8f42d00352`)
- `odin/workspace_host/proofs/Workspace.lean` (`sha256:108a150e6aae11031675752023b78ee1f99b18217ac2089eeab7ac523776cae6`)
- `odin/workspace_host/workspace.qnt` (`sha256:c2cd730312b7a384f8e8895530ad6416838aae9a521951b0f95682b3bc22b8c5`)

**Pinned toolchain & evidence verified:**
- Odin `dev-2026-12-nightly:709b1cf`, Lean `4.36.0`, Quint `0.35.0`.
- Fresh prove log `~/.builds/raven/emaki-3a6fb8a01c60403a/workspace-host-prove.log`:
  - `.raven/raven lean prove odin/workspace_host/proofs/Workspace.lean` exited `0` (`axiom audit ok: odin/workspace_host/proofs/Workspace.lean (76 declarations, 43 theorems, only propext/Classical.choice/Quot.sound)`).
  - `.raven/raven quint check odin/workspace_host/workspace.qnt` exited `0`.
- `.raven/workspace-host-contract.json` exists and matches all three contract files byte-for-byte.
- Independent Quint simulation (`mise exec -- quint run odin/workspace_host/workspace.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend rust`) exited `0` (`[ok] No violation found`, 1000 samples, depth 60).
- Historical reference `6937479572a8e8fa83aecd514469fa73a44d409d:crates/emaki-gpui/src/app.rs` (`DEMO_MD`, `DEMO_DIAGRAM`, `VimEditorPane`, open integrations) and bundled `odin/diagram_catalog/assets/flowchart.shapes.jsonl` verified.
- Independently cross-checked against real callers and implementations in `odin/strip_window` (`native.odin`, `host.odin`, `compose.odin`, `encode.odin`, `canvas.odin`, `routing.odin`, `types.odin`, `example/app.odin`), `odin/strip_controller` (`controller.odin`, `types.odin`), `odin/editor`, `odin/editor_scene`, `odin/highlight`, `odin/vim_status` (`line.odin`, `prepared_text.odin`, `theme.odin`), `odin/document_host`, `odin/rich_editor` (`frame.odin`, `native.odin`, `window.odin`), `odin/rich_paint` (`painter.odin`, `atlas.odin`, `encode.odin`), `odin/drawing`, `odin/drawing_view` (`types.odin`, `frame.odin`), `odin/diagram_catalog`, `odin/diagram_command`, `odin/diagram_presenter`, `odin/diagram_view` (`types.odin`, `frame.odin`), `vendor/gekko/window/classes.odin`, `vendor/gekko/ime/appkit.odin`, `vendor/gekko/gpu/pass.odin`, `vendor/gekko/text/interleave.odin`, `vendor/gekko/gputest`, `tests/gpu_boundary.py`, and `.riela/workflows/workspace-host/verify.py`.

---

## Resolution of Prior Blocking Findings

1. **Code Vim status band (`design.md:32, 63`):** Resolved. Removes `vim_status.Presenter.prepare_bar`/`emit` on sub-window panes and correctly notes that `prepare_text` and `bounded_text` are `@(private)` in `odin/vim_status/prepared_text.odin`. Uses public `editor.engine_vim_snapshot`, `vim_status.line`, `vim_status.default_theme`, and `vim_status.write_left` with bounded UTF-8 runs painted into the Code pane's clipped bottom status band via `strip_window.canvas_fill`/`canvas_text`. Also consults `editor.engine_cursor_shape` for Normal block vs Insert bar carets without duplicate scene carets.
2. **First responder with `.Text_Client` + `ime.install` (`design.md:28, 48, 59`):** Resolved. Registers the view → stable `App`/window mapping in the init wrapper **before** `strip_window.native_init` calls `makeFirstResponder:` (`native.odin:395`), overrides `acceptsFirstResponder` locally to return `true` for the live workspace view regardless of `ime.bound_session`, and cleans up the mapping on failed init or final close.
3. **`.Text_Client` shortcut, IME, smoke filtering, and detach protocol (`design.md:50-59`):** Resolved. Specifies `performKeyEquivalent:` (checking `strip_controller.chord_action`, consumer `Cmd+1..5` focus, then focused edit shortcuts, forwarding unmatched equivalents such as `Cmd+Q` to `super`, and unifying Edit-menu actions without double delivery), active-composition precedence (`panel.comp.active || ime.has_marked_text(&bridge.session)`), `native_unscripted` smoke filtering with scoped one-shot test authorization, `timer_ensure` on every live dispatch, `bridge_mark`/`bridge_insert`/`bridge_unmark`/`bridge_cancel`/`bridge_do_command` settlement with `ime.ns_to_utf8` error handling and `session.last` updates, and deferred `ime.detach` gated on `!bridge.in_delivery && bridge.session.pins == 0 && bridge.session.busy == 0`.
4. **Component lifecycles, numerical bounds, and shared pane geometry (`design.md:28, 30-34, 65, 83, 85`):** Resolved.
   - Rich requires `rich_editor.configure` and `rich_editor.layout` before `rich_editor.prepare` (recording `panel.generation` after `layout`), supplies complete validated `window.Metrics` in `rich_editor.Viewport`, fills clipped body background via Canvas before panel ink, owns one `rich_paint.Painter` per physical slot destroyed in `ops.destroy` before `native_close` destroys `app.tp`, and treats `false` from `Custom_Op.encode` (including Rich pool exhaustion) as fatal in line with `strip_window/native.odin:588-594`.
   - Verified `rich_paint.begin_frame` / `prepare_panel` / `encode_panel` compatibility inside `Custom_Op.encode`: while `gpu.begin_clear` has opened the shared encoder on `cmd`, `cmd->status()` remains `.NotEnqueued`, `validate_pass_descriptor` accepts color attachment 0 with finite `BG_COLOR`, `rich_paint` uploads via CPU `replaceRegion` (no nested encoder), and `slot_retire` runs before `native_free_slot` so atomic slot state (`SLOT_OK`/`SLOT_ERR` vs `SLOT_FREE`/`SLOT_PENDING`) cleanly distinguishes terminal completion (`submit` + `complete`) from discard (`abort`).
   - Zoom bounds align with actual packages: Draw `[0.2, 4.0]` (`drawing.set_zoom`) and Diagram `[0.05, 16.0]` (`500..160000` at `ZOOM_SCALE = 10000`).
   - Metrics bounds (`pixel <= 16384`, `logical in [1, 16384]`, nominal/actual scale in `[0.25, 8]`) are enforced in workspace wrappers before `strip_window.native_resize`/`native_draw` and offscreen composition.
   - Shared pane geometry (`design.md:30-34`) preserves exact `Registration.title` for `strip_window`'s 24 pt column header and defines the pane-local clipped chrome band (`c = min(24, h)`), optional Code Vim status band (`b = min(25, h - c)`), and component viewport (`(x, y+c, w, h-c-b)`), shared across layout, paint clipping, hit testing, IME screen conversion, and offscreen sample geometry.

---

## Proof & Model Verification

- **`proofs/Workspace.lean`:** 14 named theorems (`lookup_first`, `lookup_member`, `lookup_present`, `choose_live`, `missing_first`, `paint_exact`, `keyboard_exact`, `capture_unique`, `empty_valid`, `pin_valid`, `finish_valid`, `pin_progress`, `finish_exact`, `stale`, `once`, `release_after_last`), zero `sorry`, zero FFI, standard Lean axioms only (`propext`, `Classical.choice`, `Quot.sound`). Now explicitly proves first-match-wins (`lookup_first`).
- **`workspace.qnt`:** Type-checks cleanly (`raven quint check` exit 0) and holds `safe` across 1000 traces at depth 60 (`seed=12345`, 0 violations). Guards `known(id)` across pane mutations/effects and `id != 0` on move/up delivery; `design.md:42, 97` also mandates explicit `id != 0` checks and deterministic Odin unit tests for both-slots-occupied close, delayed reverse finish, duplicate stale serial after reuse, offscreen captured pane, and zero-key inputs.
- **Boundary & `verify.py` compliance:** Package split (`workspace_host` / `decision` / `consumer` / `replay`) satisfies `odin-package-design`, `tests/gpu_boundary.py` (Foundation + ObjectiveC runtime only, no AppKit or Metal imports), and `.riela/workflows/workspace-host/verify.py` (`deps.py`, `-vet` `-o:none`/`-o:speed` tests, `--offscreen`, `--smoke`, Quint ITF replay, and `controls.py`).

---

## Non-Blocking Notes for Implementation

1. **Superseding note in `design.md:3`:** The introductory paragraph mentions the earlier `75 declarations, 42 theorems` prove log; the fresh prove gate has since passed with `76 declarations, 43 theorems` and a matching `.raven/workspace-host-contract.json` stamp. Do not modify `design.md` after freeze.
2. **Rich partial-frame encode failure:** If `rich_editor.prepare` or `rich_paint.encode_panel` fails inside `Custom_Op.encode`, abort the open `rich_paint` frame immediately and clear the per-slot open-frame flag before returning `false` so `slot_retire` does not double-abort; if a subsequent pane's `Custom_Op.encode` fails in the same frame, `slot_retire` will observe `SLOT_FREE` (or explicit offscreen discard) and abort Rich's open frame once.
3. **`focus` command sequence:** Confirmed `strip_controller.open_pane` issues `cmd_open_adjacent` (`controller.odin:1143`), so `workspace_host.focus` must use `strip_controller.pane_location` + `host_command(cmd_focus_column)` + `host_command(cmd_focus_pane_step)` as specified.
