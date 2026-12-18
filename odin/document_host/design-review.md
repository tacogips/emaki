# Design review: `odin/document_host`

**Verdict: Approved (`approved: true`)**

Independently reviewed revised [design.md](design.md) against:
- Pinned Rust reference (`6937479572a8e8fa83aecd514469fa73a44d409d`): `.raven/document-reference/document_view.rs` and `document_view/interaction.rs`.
- Real Emaki and Gekko packages: `odin/document_view/{view,anchor,model,styles,snapshot}.odin`, `odin/document_view/check.py`, `odin/heightmap/heightmap.odin`, `odin/rich/rich.odin`, `odin/rich_layout/{types,plan_types,build,runs,geometry,preflight}.odin`, `odin/rich_paint/{types,painter,plan,encode,ledger}.odin`, `odin/hop/{labels,scan}.odin`, `odin/mac/frames.odin`, and `odin/gekko/{window/{types,session,appkit,classes},gpu/{pass,resources},text/{painter,raster,interleave,prepared},ime/appkit,pasteboard/pasteboard}.odin`.
- Pinned toolchain and repository gates: Odin `dev-2026-12-nightly:709b1cf`, Lean `4.36.0`, Quint `0.35.0`, `vendor/raven/cli/{quint,lean}.odin`, `.agents/skills/odin-package-design/scripts/deps.py`, `tests/gpu_boundary.py` (0 references), `ODIN-PACKAGES.md`, and `.riela/workflows/document-host/{README.md,evidence.py,verify.py}`.

## Resolution of prior blocking findings

1. **`rich_paint` panel, viewport, origin, media, and pass-ordering contracts — Resolved**
   - `RP.Limits.max_panels = 4097` (4096 visible logical text lines + 1 media panel) and `max_frames = 1` are configured on a local copy of `RP.DEFAULT_LIMITS` at `attach`, with explicit pre-encode counting, `.Limit` error, and publication retirement on excess (`design.md:99`). Verified against `odin/rich_paint/painter.odin:91-116` and `ledger.odin:68-77`.
   - Shallow per-line `rl.View` keeps `view.text` equal to that line's display copy and `Glyph.bytes` line-local (`design.md:99`), matching CoreText fallback slicing in `odin/rich_paint/plan.odin:158-161`.
   - Single-source covering integer boxes are derived directly from continuous `f64`/`f32` row and cluster coordinates (`[floor(Y), ceil(B))` and `[floor(left), ceil(right))`), never translating pre-rounded `RL` `IRect`s (`design.md:97`). Per-line `inputs.viewport` uses the outward integer cover of the pane translated by `(0, -L)` so `RP`'s `text_mask` matches `panel_clip` (`plan.odin:629-632`). Media stacks quantize once at `ceil(L + complete RL text height)` and are emitted through one final media-only panel with `origin = panel_origin` and whole-pane integer `inputs.viewport`, feeding the exact same clipped `IRect` to `DV`, `RP`, outlines, hit testing, lasso, and `bounds16` (`design.md:101`).
   - Clear/overlay pass ordering runs `gpu.color_target`, `gpu.check_overlay`, `gpu.overlay_pass`, `RP.begin_frame(..., clear_pass=false)`, all `RP.prepare_panel` calls, and overlay preflight before opening any encoder (`gpu.begin_clear`/`end_overlay` then `gpu.begin_overlay` + `RP.encode_panel` + overlays + `gpu.end_overlay`), preserving `window.defer_frame`'s pre-encoder contract (`odin/gekko/window/appkit.odin:68-77`, `gpu/pass.odin:69-129`, `text/interleave.odin:133-225`).
   - `data.spans` passed to `RL.build` carries only nonempty local `font_size` ranges with all other style/highlight fields absent, while `options.marks` carries `DV` `.Rich` then `.Search` marks (`design.md:51, 88`), matching `odin/rich_layout/runs.odin:63-109` and `build.odin:782-791`.
   - Attached `U+FFFC` -> `U+200B` markers are filtered from `Row.ime.glyphs` as well as ink, decorations, selection fill, and text targets (`design.md:88`), preventing marker `bounds16` queries from hitting a zero-width text glyph.

2. **`Host` adapter, `document_view` lifecycle, and `native.Surface` surface — Resolved**
   - `install_rows(Ticket, []Line_Batch) -> (Rows_ID, Error)` and the complete `native.Surface` lifecycle (`init`, `attach`, `resize`, `prepare`, `encode -> (sequence, Error)`, `abandoned`, `submitted`, `settle`, `poll_window`, `detach`, `destroy`) are specified in the Public Surface table (`design.md:24-28`).
   - Ticket consumption, staged `Rows_ID` reuse across `needs_reprepaint` resamples, activation after stable `final=true` measurement, and wrap+slot storage in the navigation index are consistent and complete (`design.md:30-33`).
   - Both `dv.Live.text_revision` and `pass_serial` strictly increment on every `sample()` (`design.md:92`), satisfying `odin/document_view/snapshot.odin:160-177`.
   - Fresh-bind `initial_top` is scoped strictly to the initial bind's first settled measurement, clears on first settlement, any committed `refresh_*`, or explicit user scroll, and specifies the `measure(..., final=true) -> dv.scroll_to(0) -> resample -> confirm` sequence (`design.md:87, 90`), verified against `odin/document_view/anchor.odin:104-199` and `odin/heightmap/heightmap.odin:609-623`.
   - Committed `refresh_*` calls `dv.escape` once and returns its cancellation event (`design.md:41`), matching `odin/document_view/view.odin:462-511`.
   - Ownership ambiguities are resolved: `Host.init` mints an internal process-wide atomic nonzero lifetime (`design.md:19`); `Metrics` alone owns `fit` (`design.md:22`); lasso polyline rasterization via `gpu.emit_quads` and `Surface`-owned pinned `text.Sprite` caching with bounded eviction are specified (`design.md:109`); `Providers` `Unsupported`/`Failed` semantics match `odin/rich_paint/encode.odin:66-105` (`design.md:107`); window draw reconciliation via `window.gpu_snapshot` matches `odin/gekko/window/session.odin:488-600` (`design.md:115`).

3. **Behavior map, interaction, AppKit routing, and validation — Resolved**
   - Streaming indicator (`●`) is explicitly mapped via `dv.block_of`, `dv.entry.streaming`, and `dv.last_line` (`design.md:50`).
   - Hop ranking, `hop.DEFAULT_KEYS` alphabet, 4096-target cap, suffix narrowing, and headless exclusion of `odin/hop` match `odin/hop/{labels,scan}.odin` (`design.md:55, 59`).
   - Read-only Vim semantics (`j/k` visual with retained x, `0/$` logical, Visual `v`, `vim_enabled == false`, and the `RejectMotion`/`RejectG`/`RejectArgument` swallow reducer) are unambiguous (`design.md:55, 61, 63`).
   - All 11 `NSTextInputClient` selectors + protocol, responder actions, single static `window.Class_Installer` with dedicated `emaki_document_client` ivar, `performKeyEquivalent:` / `keyDown:` / `interpretKeyEvents:` / `doCommandBySelector:` single-delivery order, and flipped/unflipped view-window-screen coordinate conversions are specified (`design.md:77-81`).
   - Unsigned `Range16` validation (`NSNotFound` and `location + length` overflow) is separated from directed selection endpoints (`design.md:75`), and `Rich_Store` readiness (`store != nil && store.ready`), `blocks`, and `Rich_Span.font_size` validation match `odin/rich/rich.odin` and `odin/rich_layout/preflight.odin:128-138` (`design.md:39`).

4. **Toolchain, GPU boundary, and verification controls — Resolved**
   - `replay/` is built directly with `odin build odin/document_host/replay -collection:emaki=odin -vet` for `none` (with `-debug`) and `speed`, avoiding `vendor/raven/cli/quint.odin:49`, and explicitly dispatches `--model input` vs `--model publication` with negative corruption and cross-feed controls (`design.md:158`).
   - `python3 -B tests/gpu_boundary.py` is required and the lexical scan rule (including `MetalKit` and comments/tests) is stated (`design.md:176`).
   - Concrete `deps.py` targets and `--require`/`--forbid` directory sets are specified for all four closures (`odin/document_host`, `replay`, `native`, `example`), `check.py` is explicitly package-scoped, and the verification manifest matches `.riela/workflows/document-host/evidence.py` (`design.md:176-186`).

## Non-blocking implementation notes

- **Screen-point conversion selector (`design.md:81`)**: `-[NSWindow convertPointFromScreen:]` (macOS 10.12+) and `-[NSWindow convertRectFromScreen:]` on a zero-size rect (used in `odin/mac/geometry.odin:128` and `odin/rich_editor/window.odin:693`) both work on Darwin; verify the exact `objc_send` return-type ABI on arm64 when implementing `native/client_darwin.odin`.
- **Line-local `inputs.viewport` narrowing (`design.md:99`)**: Guard `floor(-L)` and `ceil(pane_h - L) - floor(-L)` against `i32` range overflow before constructing `rl.IRect` for `RP.prepare_panel`.
- **Shallow `rl.View` `Paint_Meta` (`design.md:97, 99`)**: When appending derived line-local selection `rl.Background` entries after mark highlights in each visible text line's shallow `rl.View`, pass `Paint_Meta{selection = .Native}` with empty `classes` and `edits` so `rich_paint/plan.odin:179-215` validates cleanly.
