# Emaki Widgets Design Review (Revision 2)

## Verdict

**APPROVED (`approved: true`)**

The revised `odin/widgets/design.md` resolves all five blocking findings from Revision 1 (`R1`–`R5`) and satisfies every functional, boundary, proof, replay, rendering, mutation, and performance requirement in `.riela/workflows/widgets/README.md`. Independent re-verification against the checkout's actual Gekko, Emaki, and Raven sources found no remaining blocking defects or unresolved contract requirements.

## Scope & Independent Verification

Re-audited `odin/widgets/design.md` against:
- Workflow and project rules: `.riela/workflows/widgets/README.md`, `AGENTS.md`, `ODIN-PACKAGES.md`, `.agents/skills/odin-package-design/{SKILL.md,scripts/deps.py}`, `tests/gpu_boundary.py`, `scripts/odin_paths.py`, `mise.toml`.
- Reference implementation & clients: `.raven/widget-reference/crates/emaki-gpui/src/kit/widgets.rs`, `app.rs`, `kit/media/view.rs`, `kit/diagram_canvas/mod.rs` (commit `6937479572a8e8fa83aecd514469fa73a44d409d`).
- Actual Gekko & Emaki APIs: `odin/decor/palette.odin`, `odin/editor_scene/scene.odin`, `odin/drawing_window/gpu_test.odin`, `vendor/gekko/ui/{geometry,scene,input}.odin`, `vendor/gekko/shapes/{shapes.odin,shapes.metal}`, `vendor/gekko/atlas/{atlas.odin,checks.odin,atlas.metal}`, `vendor/gekko/text/{line,raster,index}.odin`, `vendor/gekko/gpu/{pass,resources}.odin`, `vendor/gekko/gputest/{command,observe}.odin`, `vendor/gekko/window/input.odin`.
- Pinned Raven CLI & Lean audit tooling: `vendor/raven/cli/{lean,quint}.odin`, `lean-odin/audit_axioms.py`.

Only `odin/widgets/design-review.md` was written.

## Resolution of Prior Blocking Findings (`R1`–`R5`)

### R1 — Relative internal imports and external consumer boundaries — **RESOLVED**
- `design.md:17` specifies relative imports for library, replay, and standalone test packages (`../gekko/ui` in `odin/widgets`; `..`, `../../decor`, `../../gekko/{text,shapes,atlas,gpu}` in `odin/widgets/paint`; `..` and `../../../vendor/raven/quint-odin` in `odin/widgets/replay`), matching `vendor/raven/cli/quint.odin:49` (which builds `RAVEN_RUNNER` without `-collection` flags) and standalone `odin test`.
- Verified `odin/gekko -> ../vendor/gekko`, `vendor/raven/quint-odin`, and every transitive import of `odin/decor`, `odin/document`, `vendor/gekko/{ui,text,shapes,atlas,gpu,metal,gputest,gputest/lifecycle}` against the `deps.py` table at `design.md:205-209`. All entries match the actual repository closures, and requiring exact canonical directory membership closes the `deps.py` subtree-match gap between `W` and `W/paint`.
- Verified no `AppKit` imports exist anywhere in `vendor/gekko/{text,shapes,atlas,gpu,metal,gputest}`, confirming the `otool -L` checks (`State` omits Metal/AppKit/CoreText; `View` and offscreen `example` omit AppKit) are feasible.

### R2 — Rendering geometry, disabled text color, and crop-before-pack ordering — **RESOLVED**
- `design.md:135-136` gates fill emission and rasterization on `Box.visible` and positive converted visible pixel extent under `edge_to_pixel(t, s, D) = clamp(ceil((s*t - 32)/64), 0, D)` (signed mathematical ceiling). Verified algebraically that `k in [edge_to_pixel(t0), edge_to_pixel(t1))` iff `0 <= k < D` and pixel center `k + 1/2 in [s*t0/64, s*t1/64)`. Setting both `shapes.Inst.clip` and `shapes.Inst.box` to the integer visible pixel box without expansion eliminates ghost AA fringes from invisible or sub-pixel zero-center controls (`shapes.metal:35-51, 101-111`) and guarantees zero pixel overlap even on touching fractional rows.
- `design.md:137` specifies `palette.text` for enabled labels and `decor.rgba_mul_alpha(palette.text, 0.5)` for disabled labels.
- `design.md:135, 137-138` pins the exact pipeline: shape all items for row metrics; skip raster/upload for invisible or zero-pixel items; skip `bitmap_empty`; place and intersect with the visible pixel box before shelf-packing; upload only the surviving cropped sub-rect via `atlas.upload` with checked offset `(crop.top - placed.top)*bm.stride + (crop.left - placed.left)*4` and original `bm.stride` (verified against `vendor/gekko/atlas/checks.odin:53-80` and `atlas.metal:51-58`); emit uniform `[0, 0, W, H]` scissor so `atlas.odin:644-652` uses the `ATLAS_BATCH_CAP = 85` uniform-scissor instanced path counted by `gputest.observe`.

### R3 — Scale-aware `State.stage` and exact `1/64` pt tick geometry — **RESOLVED**
- `design.md:57, 106-108` passes `scale: int` (`1` or `2`) and `viewport: [2]f64` to both `stage` and `update`, requiring exact integral `dimension * scale` in `1..16384`.
- Verified `1/64` pt signed `i64` tick bounds (`|t| <= 2^23 = 8,388,608`, raw components and clip extents `<= 131072` pt, rechecked after rounding): every coordinate, width/height, endpoint, and `scale`-multiplied shape edge (`|s*t| <= 2^24`) converts exactly to IEEE-754 `f32` via `/ 64.0`, so `ui.rect_bounds` reproduces exact endpoints without rounding drift.

### R4 — Concrete public API, error taxonomy/precedence, and state/ticket edge cases — **RESOLVED**
- `design.md:21-98` specifies all public types, signatures, and the single `Error` enum with deterministic first-failure precedence across lifecycle, pin/staging, viewport/scale, palette (including `palette != nil && palette.ready` and finite channels in `[0, 1]`), font, slice counts, row origins/clips, zero/duplicate IDs, and strict UTF-8 / 7-scalar hard-break validation matching `vendor/gekko/text/index.odin`.
- `design.md:94-95, 118-123, 131, 139` resolves every prior corner case: zero-handle `close` no-op vs terminal closed state; inactive and orphan `Up` no-ops; `Cancel`, captured nonfinite `Up`, `Leave`, `Deactivate`, and `close` clearing `has_pointer` and `hot` (preventing stale hover resurrection on subsequent `publish`), while commit-triggered cancellation preserves `has_pointer` for repick; ordered commit `effects` delivered before table swap and action-change `follow_up` cancel delivered against the new table; unpinned zero-ticket empty-scene `encode` after target validation; pinning immediately before first emit with explicit valid ticket returned on partial-emit failure; and deferred dirty-fill refresh on unpinned `encode` (avoiding mapped-buffer races while pinned).

### R5 — Proof linkage, Quint encoding/CLI, failpoints, boundaries, mutations, and benchmark — **RESOLVED**
- **Lean (`design.md:143-163`)**: Verified all six commands against `vendor/raven/cli/lean.odin:229-279` and `lean-odin/audit_axioms.py:44-110`: `.raven/raven lean prove` audits `Verified.lean`, `.raven/raven lean olean` publishes `Verified.olean` to `$OLEAN`, `LEAN_PATH="$OLEAN"` lets `Oracle.lean` `import Verified` for typechecking, `audit_axioms.py defs` auditing, and `--run` execution. Pixel-box monotonicity and disjointness are included in `Verified.lean`.
- **Quint & replay (`design.md:165-178`)**: Tick + finite/`NaN`/`+Inf`/`-Inf` encoding, logical resource counters distinct from `mem.Tracking_Allocator` checks, and Quint 0.35.0 Rust-backend directed and multi-seed random CLI invocations match `vendor/raven/cli/quint.odin:142-164`.
- **Mutations (`design.md:185`)**: Independently hand-traced both witnesses (`ID=7, action=9, origin=(0,0), metric=(8,16), viewport/clip=64x64, scale=1` -> box `[0, 0, 24, 24)`):
  - `edge` (`.Ordinary -> .Overlay`, step 3 `Move(24, 12)`): clean misses (`hot=0, changed=false, effects=[]`), mutated hits (`hot=7, pointer_intent=true, changed=true, effects=[positional Move(7, 24, 12)]`); all other fields equal.
  - `staleRelease` (remove release-pick guard, step 3 `Down(12, 12)`, step 4 `Up(25, 12)`): clean leaves `activated=false, activation={}`, mutated produces `activated=true, activation={1, 7, 9}`; all other fields equal.
  - Isolated `.raven/mut.XXXXXXXX` symlink layout cleanly resolves all relative and collection imports while isolating copied `odin/widgets`.
- **Failpoints, boundaries, and benchmark (`design.md:184, 195-197, 201-215`)**: Compile-time `when #config(WIDGETS_TEST_HOOKS, false)` gating, `tests/gpu_boundary.py` lexical scan, negative external/internal compile probes, 8-row `1024x512` pt (`2048x1024` px at 2x) benchmark geometry covering `0, 1, 16, 85, 86, 128` buttons across the `ATLAS_BATCH_CAP = 85` boundary, and `RIELA_WIDGET_EVIDENCE/manifest.json` stage contract are all complete and feasible.

## Non-Blocking Implementation Notes

1. **`widgets.validate` visibility & precedence (`design.md:96-97`)**: Export `validate(viewport: [2]f64, scale: int, rows: []Row) -> Error` as a public procedure in `odin/widgets` so `odin/widgets/paint` can share it across the package boundary. In `View.update`, check `scale` and `viewport`, then `palette` and `font`, before invoking `widgets.validate(viewport, scale, rows)` so the documented first-failure precedence (`Invalid_Scale` -> `Invalid_Viewport` -> `Invalid_Palette` -> `Invalid_Font` -> count/row/ID/label errors) holds deterministically.
2. **Signed mathematical ceiling in Odin (`design.md:135`)**: Odin's `/` operator truncates toward zero on signed integers; implement `edge_to_pixel` using floor division (`math.floor_div(n + 63, 64)` or arithmetic shift `(n + 63) >> 6`) so negative tick coordinates match the Lean `Int` mathematical ceiling.
3. **Full viewport/scissor on `gpu.begin_clear` (`design.md:189`)**: In native tests and benchmarks using `gputest.pass` + `gpu.begin_clear`, call `gpu.restore_full(enc, size)` (matching `gputest.open`) before `paint.encode` if any prior pass state needs explicit viewport/scissor setup.
