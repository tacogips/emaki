# Design review: `odin/space_editor`

**Verdict: Approved (`approved: true`)**

Independently reviewed `odin/space_editor/design.md`, `odin/space_editor/proofs/SpaceEditor.lean`, and `odin/space_editor/editor.qnt` against:
- Scope and verification gates: `.riela/workflows/space-editor/README.md`, `.riela/workflows/space-editor/verify.py`, `AGENTS.md`, `ODIN-PACKAGES.md`, `tests/gpu_boundary.py`, and `.agents/skills/odin-package-design/SKILL.md`.
- Real sibling packages and callers: `odin/space/{design.md,design-review.md,space.odin,geometry.odin,replay/main.odin}`, `odin/rich_editor/{design.md,panel.odin,dispatch.odin,compose.odin,layout.odin,frame.odin,support_test.odin}`, `odin/rich_commands/{commands.odin,ime.odin}`, `odin/rich_layout/{plan_types.odin,query.odin,build.odin}`, `odin/document/document.odin`, and `vendor/gekko/window/{types.odin,frame.odin}`.
- Historical behavior reference at `6937479`: `design-docs/specs/design-space.md`, `design-docs/user-qa/space-qa.md`, `impl-plans/completed/space-p08-example.md`, and `src/space/{camera,space}.ts`.
- Pinned toolchain verification (all run in foreground, exit `0`, matching `.raven/space-editor-prove.log`):
  - Odin `dev-2026-12-nightly:709b1cf`, Lean `4.36.0`, Quint `0.35.0`.
  - `.raven/raven lean prove odin/space_editor/proofs/SpaceEditor.lean`: exit `0`, `axiom audit ok: odin/space_editor/proofs/SpaceEditor.lean (44 declarations, 18 theorems, only propext/Classical.choice/Quot.sound)`.
  - `.raven/raven quint check odin/space_editor/editor.qnt`: exit `0`.
  - `quint test --backend rust odin/space_editor/editor.qnt`: exit `0`, 3 passing (`reuseTest`, `focusTest`, `restoreTest`).
  - `quint run --backend rust --invariant safe --max-samples 100 --max-steps 60 --seed 12345 odin/space_editor/editor.qnt`: exit `0`, 100/100 traces (61 states each), no invariant violations.
  - Independent Python evaluation of all numerical coordinate witnesses (`design.md:250-262`): exact match within `< 1e-12`.

## Verification of contract and proof obligations

1. **Historical mapping, package boundary, and ownership (`design.md:3-78`)**:
   - The mapping from `6937479` plans 06–10, `design-space.md` §§5–11, and `space-qa.md` preserves real editable panels, default billboards, single display stack, and application-owned mind-map graph semantics outside `space` and Gekko. Remaining AppKit window/IME and Gekko texture-pass follow-ups are stated explicitly, along with the scope boundary that headless checks do not certify live keyboard or GPU presentation.
   - Package boundaries match `verify.py`'s `deps.py` closure check (`--require odin/space_editor --require odin/space --require odin/rich_editor --forbid-tests-under odin/space_editor`), using relative imports, `#+test` for test sources, no new dependencies, no direct platform/GPU calls, and `quint-odin` confined to `replay/`.
   - Keeping `Scene`, `Scratch`, and in-place `rich_editor.Panel` bindings inside a fixed-address heap `Storage` owned via a pointer on a noncopyable `Host` shell cleanly satisfies the stable-address requirements of `space.Scene` (`self: ^Scene`), `space.Scratch` (`self: ^Scratch`), and `rich_editor.Panel` while enabling atomic pointer-swap `load()` and safe in-place teardown of retired storage without moving panels.
   - Reading committed text via `rich_commands.text(&panel.cmds)` while exposing active preview text via `rich_editor.state(&panel)` accurately accounts for `rich_editor`'s preview-owner architecture (`panel.odin:147-148, 361-363`, `compose.odin:22-28`) without modifying `odin/rich_editor`.
   - `close()` correctly accounts for `rich_editor.destroy` discarding preview even at generation exhaustion (`panel.odin:202-215`), preflights quiescence so `Busy` leaves all resources owned for retry, and destroys panels before scratch, scene, and backing storage.

2. **Coordinate mapping, input routing, gestures, and transactions (`design.md:79-214`)**:
   - Body validation (`b in [1e-6, 1e6]`, remaining extent `/ b in [1, 1e6]`, origin zero, gutter disabled, metrics scale `1`, positive ceil pixel extents) satisfies `rich_editor`'s `rect_ok` (`< 1e7`), `text_area` (`floor(w) > 0, floor(h) > 0`), and `window.metrics_valid` (`width, height, scale > 0`, `pixel_w, pixel_h > 0`).
   - Scroll handling accurately reflects `odin/rich_layout/build.odin:258` (`y = viewport.y - scroll_y`) and `odin/rich_editor/dispatch.odin:561, 638-639` (`scroll_y -= dy`), avoiding double scroll subtraction and matching `6937479:src/space/space.ts:144` wheel zoom (`exp(0.002 * d)` with exponent clamped/rejected outside `[-13, 13]`, keeping the factor inside `space.zoom`'s `[1e-6, 1e9]` domain).
   - Focus/blur/invalidation/removal reconciliation (`panel Up` -> `space.cancel` -> `panel Cancel` while focused -> `configure(unfocused)` -> `space.blur`) explicitly discards provisional IME text before `rich_editor.configure`'s `lose_focus` (`layout.odin:99-106`) could commit it, and same-panel `down` cancels any remaining preview before `rich_editor.dispatch(.Down)` (`dispatch.odin:580`) could accept it.
   - Captured outside drags forward unrestricted `panel_point` coordinates without repicking (respecting `rich_editor.dispatch(.Drag)`'s clip-retaining behavior in `dispatch.odin:552-620`) and cancel capture + invalidate on failed inverse.
   - Camera flight (`4t^3` / `1 - 4(1 - t)^3`, linear target/pitch/near/far/FOV, shortest wrapped yaw, log-linear distance) matches `6937479:src/space/camera.ts` and preserves valid camera invariants across `t in [0, 1]`.
   - Mind-map application layer (`collapse`, `move`, `relink`, `undo`, `redo`, `save`, `load`) isolates graph semantics from host/Gekko, stages and preflights before mutation, separates graph history from text history, and validates redundant snapshot invariants (bijection, single root, parent walks/acyclic, centres, visibility, exact derived cubic connectors) before publishing.
   - All five independent numerical witnesses (`design.md:252-262`) verified analytically and via Python: orthographic identity `(330, 260) -> local (40, 30) -> panel (20, 16)`, outside `(190, 260) -> (-80/3, 16)`, resized height `1200 -> (210, 500)`, `+90°` Z-rotated rectangle `(20, 16)..(30, 20) -> (390, 440), (390, 410), (402, 410), (402, 440)`, and perspective centre `z = 100` at depth `200 -> (270, 230)`.

3. **Lean proof audit (`proofs/SpaceEditor.lean`, `design.md:217-228`)**:
   - Imports `Std` only, with no `sorry`, custom axioms, or `native_decide`.
   - Proves ownership invariant preservation across removal (`removal_valid`), live routing (`routed_live`), and non-deliverability of captured drags to removed planes for arbitrary matched or unmatched pointer IDs (`no_late_drag`), plus the kernel-checked `removal_vector`.
   - Proves the two-sided unique serial bijection (`unique_join`) and unchanged publication on missing documents (`reject_missing`), plus kernel-checked shuffled/duplicate/surplus `join_vectors`.
   - Scope and abstractions (`Nat` serials/pointers, no wrap, no Odin memory/graph/floating-point claims) are stated accurately.

4. **Quint model and replay contract (`editor.qnt`, `design.md:230-284`)**:
   - Models focus, capture, pointer mismatch, removal, serial reuse, active IME mark/commit, restore, and rejected malformed restore (`epoch`, `issued`, `child`, `focus`, `owner`, `pointer`, `marked`, `left`, `right`) with all reachable status paths (`ok`, `full`, `stale`, `busy`, `miss`, `unfocused`, `wrongPointer`, `invalid`).
   - Every transition matches actual `odin/space` and `odin/rich_editor` semantics: repeated `mark` stays inside `[0, 1)` on the preview (`compose.odin:219-224`), repeated `commit` of `"x"` on `"x"` succeeds (`document.odin:458-494`), `mark`/`commit` preserve active `dragging` (`dispatch.odin:92-101`), `up`/`cancel` preserve focus and composition (`dispatch.odin:74-76`, `space.odin:798-813`), and fixed replay points `(255, 260)` and `(555, 260)` map to panel `(105, 10)` inside Helvetica 16/20 row 0 (`[0, 20)`), reliably triggering `dragging = true` on `down`.
   - Verification, `controls.py`, and `consumer/main.odin` plans match `.riela/workflows/space-editor/README.md` and `verify.py`.

## Non-blocking implementation notes

1. **Finish reveal/layout inside `frame()` before issuing token (`design.md:66-77, 100-109`)**:
   - Because `rich_editor.layout` can update `p.scroll_y` and `bump(p)` when `p.reveal` is pending (`odin/rich_editor/layout.odin:149-176`), ensure `frame()` runs `rich_editor.layout` on live displayed panels *before* recording `generation` into the work list and returning `(epoch, revision)` so subsequent `geometry()` / `ime_bounds()` calls read a current view without mutating panel state.
   - Preflight `host.busy == 0` and every live panel's quiescence (`p.busy == 0 && p.adapters == 0 && !p.media_attached`, matching `odin/rich_editor/panel.odin:206`) before `remove`, `load` swap, or `close`.

2. **Wheel sign for line units and flight interruption (`design.md:138-142, 160`)**:
   - With panel `dy` positive-up (`odin/rich_editor/dispatch.odin:638-639`), use `d = -dy` for `precise == true` and `d = -dy * 16` for `precise == false`, reject `0.002 * d` outside `[-13, 13]` before `math.exp`, and stop any active camera flight on wheel zoom while routing plain focused-body wheel directly to `rich_editor.dispatch(.Scroll)`.

3. **Validation details for `update`, `input`, and `load` (`design.md:51-52, 129-135, 165-173, 239-240`)**:
   - In `update(key, plane)`, reject changed `width` or `height` with `.Invalid` rather than silently overwriting so fixed panel/body extents remain consistent with the plane.
   - In `input(key, event)`, restrict event kinds strictly to `{Insert, Select, Key, Mark, Commit, Cancel, Unmark}`, validate UTF-8 and non-reversed UTF-16 ranges (`from <= to`), and enforce `Stale` -> `Hidden` -> `Unfocused` -> `Read_Only` precedence before delegating to `rich_editor.dispatch`.
   - Validate host snapshot magic/version before invoking `space.restore` so `badRestore` returns `.Invalid` without touching live state.

4. **Touch tracking, build tags, replay imports, and teardown (`design.md:146-153, 230-284`)**:
   - Track the two active touch slots plus a pinch-survivor state so third+ touches (and their moves/ends) are ignored without unbounded allocations, duplicate active IDs are rejected, pinch rolls back `space` camera atomically if `space.pan` fails after `space.zoom`, and the survivor produces no orbit, selection, or tap-blur before lift.
   - Use `#+build darwin` on `odin/space_editor` sources (and `#+build darwin` + `#+test` on tests), avoid any direct `vendor/gekko/metal` or Darwin framework imports (`tests/gpu_boundary.py`), and keep relative imports in `odin/space_editor/` and `odin/space_editor/replay/` since `.raven/raven quint test` builds `RAVEN_RUNNER` without `-collection:` flags.
   - Exercise both clean and failed (`Busy`) teardown paths in tests/consumer alongside `controls.py`.
