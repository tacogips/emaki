# pdfstrip-09-pdf-cache-overlay (TASK-PDF-006)

- **planId**: `pdfstrip-09-pdf-cache-overlay` · **planPath**: `impl-plans/active/pdfstrip-09-pdf-cache-overlay.md` · **Wave** 3 · **dependsOn**: `pdfstrip-03-page-core`, `pdfstrip-05-hayro-spike`
- **Design**: design-pdf-viewer.md §10 (owning window, consumers, Offscreen withdrawal, eviction and admission, Deferred retry triggers (a)–(c), all required tests), §11 (overlay). Read the S5 entry in the Spike Record (`impl-plans/progress/pdfstrip-05-hayro-spike.md`).

## Intent & Context
Build the bounded per-window `PageBitmapCache` that every PDF view and embed shares, and the scale-invariant overlay painter. The policy lives in a **pure core** so the residency tests run headless.

## Non-goals
- No views (plans 12, 13, 14).
- No hayro dependency (rendering goes through `PageSource::render`).
- No changes to `lib.rs` (plan 01 already declares `cache` and `overlay`).

## File-level changes and pinned contract (plans 12, 13 and 14 depend on it)
- `crates/emaki-pdf-gpui/src/cache.rs`:
  - `pub enum Lod { Thumbnail, Page }`, `#[derive(Clone, Copy, PartialEq, Eq, Hash, Debug)] pub struct CacheKey { pub source_id: u64, pub page: u32, pub lod: Lod, pub width_px: u32 }`
  - `pub struct ConsumerId(u64)`, `pub struct CacheConfig { pub max_entries: usize /*256*/, pub max_bytes: u64 /*512 MiB*/ }`
  - `pub enum EvictReason { Lru, DemandPressure, SourceReleased, WindowClosed }`
  - `pub trait AtlasEvictor { fn drop_image(&mut self, image: Arc<RenderImage>, reason: EvictReason); }` and `impl AtlasEvictor for gpui::Window` (calls `Window::drop_image`; ignores `WindowClosed`, which is never delivered)
  - `pub enum CacheLookup { Ready(Arc<RenderImage>), Pending, Deferred, Missing }`
  - `pub fn rgba_to_render_image(bmp: RgbaBitmap) -> Arc<RenderImage>`: swizzle to BGRA and build one `image::Frame`. Imitate `crates/emaki-gpui/src/kit/media/` frame construction.
  - **Pure core** `pub struct CacheCore` (no gpui `Context`):
    - `register_consumer(source_id) -> ConsumerId`, `set_demand(c, &[CacheKey])`, `set_visible(c, bool)` (false = empty demand, still registered)
    - `get(&mut self, key) -> CacheLookup` (touches LRU), `mark_painted(key)`
    - `jobs_to_start(&mut self) -> Vec<(CacheKey, CancelToken, u64 /*generation*/)>` (demanded, missing, not deferred, or retry-triggered)
    - `complete(key, generation, Arc<RenderImage>, bytes) -> Admission::{Inserted, Refused, Stale}`
    - `release_consumer(c)`, `maintain()` (eviction steps 1→2→3 until both caps hold)
    - `take_pending_drops() -> Vec<(Arc<RenderImage>, EvictReason)>`, `discard_pending_as_window_closed()`
    - getters `live_entries()`, `live_bytes()`, `deferred_keys()`
  - Entity wrapper `pub struct PageBitmapCache { core: CacheCore, window: AnyWindowHandle, sources: HashMap<u64, Arc<dyn PageSource>> }`:
    - `new(window, config)`, `register_consumer(&mut self, source: Arc<dyn PageSource>) -> ConsumerId`
    - `request(&mut self, c, keys, cx: &mut Context<Self>)`: `set_demand` + `jobs_to_start` + `cx.background_executor().spawn(render)` → on completion, `complete` via `this.update`
    - `get`, `mark_painted`
    - `flush(&mut self, evictor: &mut impl AtlasEvictor)`
    - `release_consumer(&mut self, c, cx)`: core release, then `cx.defer` → `window.update(cx, |_, w, cx| cache.update(cx, |c, _| c.flush(w)))`. On `Err` (window closed), call `discard_pending_as_window_closed`.
- `crates/emaki-pdf-gpui/src/overlay.rs`:
  - `pub fn highlight_px_rects(origin: Point<Pixels>, page_px: (u32, u32), rects: &[NormRect]) -> Vec<Bounds<Pixels>>`, which uses `NormRect::to_px`
  - `paint_highlights(window, origin, page_px, rects, color)` via `window.paint_quad(fill(..))`
  - `paint_lasso(window, points: &[Point<Pixels>], color)` via `PathBuilder::stroke`. Imitate `crates/emaki-gpui/src/kit/lasso_overlay.rs` painting.
- `crates/emaki-pdf-gpui/tests/cache_residency.rs`: the headless tests below, using a `Recorder: AtlasEvictor` and `rgba_to_render_image`.

## Pitfalls
- The `image` crate (`image::Frame`, `image::RgbaImage`/`ImageBuffer`) is available to `emaki-pdf-gpui` through plan 01's manifest. Do not edit any `Cargo.toml`.
- Exactly one drop per painted removal, delivered through `take_pending_drops`.
- Unpainted entries are dropped silently.
- A deferred key is retried **only** on triggers (a) budget freed, (b) its own consumer's demand changed, (c) a union-demand change leaves a resident entry undemanded. An identical frame never re-queues it.
- An oversized item is always refused. Admission evicts only entries **older** than the incoming one.
- Source cleanup (`SourceReleased`) runs only when a source's consumer count reaches 0.
- `on_release` has no `Window`, so never call `Window` APIs from `release_consumer` directly.

## Tests (`input → expected`), all on `CacheCore`
- 500-page scroll with a 12-page window, forward and back → every frame satisfies `live_entries ≤ max`, `live_bytes ≤ max` and `inserted − evicted == live`; one drop per evicted painted image.
- Two-consumer close: A and B demand K (painted). `release(A)` → K live, no drop. `release(B)` → exactly one `(K, SourceReleased)`.
- Window closed: `discard_pending_as_window_closed` → no recorder call.
- Offscreen: A demands {K, J} and B demands {K}. `set_visible(A, false)` → K kept and its job not cancelled; J's job is cancelled and J becomes an LRU candidate. `set_visible(true)` + `set_demand` → restored without re-registering.
- Entry cap: `max_entries = 256` with 257 demanded thumbnails → `live ≤ 256`, one deferred, `DemandPressure` drops counted, and 10 stable frames start no job.
- Byte cap: `live_bytes ≤ max_bytes`.
- Oversized item → `Refused`.
- Trigger (c): `max_entries = 1`. A is resident and painted, B is deferred. `set_visible(A, false)` → B appears in `jobs_to_start` without any change to B's demand. Completing B → one `(A, Lru)` drop, `live == 1`. 10 stable frames → no job.
- Stale generation → `Stale`, not inserted.
- `highlight_px_rects` at 120 px with a thin rect → width ≥ 1 px.

## Acceptance Criteria
1. `mise run check-pkg emaki-pdf-gpui` exits 0.
2. `mise x -- cargo nextest run -p emaki-pdf-gpui cache overlay` passes, and plan 05's spike tests still pass.
3. `cache.rs` is under 1000 lines (split the core into `cache` submodules only if `cache.rs` declares them; `cache.rs` is yours).

## Verification
These are the commands above. Record the exit codes and test names.

## Progress log
`impl-plans/progress/pdfstrip-09-pdf-cache-overlay.md`

Implementation phase complete; independent review and serial integration remain pending. See the plan-local progress log for evidence.
