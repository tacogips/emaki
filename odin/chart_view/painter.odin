#+build darwin
// Package chart_view: the reusable Gekko painter of the chart view.
//
// It turns the measured scene of the headless interaction package (stacked chart,
// legend, axes, tooltip) plus donut and quota gauges and a few host decorations into one
// ordered, clipped frame. Gekko manages a persistent instance
// buffer for flat spans, Gekko paths for curved geometry and CoreText sprites for text.
// It imports interaction, ../charts and Gekko rendering packages. It has no window
// dependency. The host owns the renderer, the command buffer, the pass, commit and
// presentation, and the painter never commits, presents or releases borrowed objects.
//
// Ownership: one host thread owns a stable, noncopyable Painter. A Painter holds exactly
// one in-flight frame whose lifetime is the checked state machine of lifetime.odin
// (proved in metal_notes/Lifetime.lean, modeled in metal_notes/lifetime.qnt).
package chart_view

import "base:runtime"
import "core:mem"
import charts "../charts"
import qs "../../vendor/gekko/quad_store"
import gm "../../vendor/gekko/gpu"
import paths "../../vendor/gekko/paths"
import gtext "../../vendor/gekko/text"
import ci "interaction"
import sc "../sprite_cache"

Status :: enum u8 {
	Ok,
	Bad_Argument,
	Not_Ready,
	Busy, // the one in-flight frame is occupied
	Closed, // admissions stopped
	Stale, // token of another generation or owner
	Protocol, // observation contradicts the encoded sequence
	Zero_Target, // zero pixel or logical extent: wait for valid metrics
	Chart_Failed, // the chart could not prepare a scene
	Measure_Failed, // CoreText measurement failed (the measurer was reinstalled)
	Text_Failed, // sprite shaping, rasterizing or upload failed
	Path_Failed, // a prepared path failed
	GPU_Failed, // a buffer, encoder or attachment check failed
	Allocation_Failed,
	Overflow,
	Limit,
	Wrap_Mismatch, // wrapped line count disagrees with the scene (hit geometry)
}

Painter_Config :: struct {
	sprite_entries:  int,
	sprite_bytes:    int,
	measure_entries: int,
	measure_bytes:   int, // text bytes of the measurement cache
	scratch_bytes:   int, // arena for temporary path geometry
	max_instances:   int,
}

// Keep the chart limit within the range supported by the Gekko quad store.
MAX_INSTANCES_LIMIT :: qs.MAX_RECORDS

default_painter_config :: proc() -> Painter_Config {
	return Painter_Config {
		sprite_entries = 512,
		sprite_bytes = 48 << 20,
		measure_entries = 4096,
		measure_bytes = 1 << 20,
		scratch_bytes = 16 << 20,
		max_instances = 1 << 20,
	}
}

// Counters for work-bound, allocation and cache tests. Monotone, never reset by the painter.
Painter_Stats :: struct {
	prepares:         u64, // painter_prepare calls that built or reused a frame
	reuses:           u64, // identical frames served without rebuilding
	encodes:          u64,
	stage_failures:   u64,
	instances:        u64, // quad records written by the last rebuild
	spans:            u64, // spans of the last rebuild
	draw_runs:        u64, // quad draws, path draws and text draws issued by encodes
	quad_draws:       u64,
	path_draws:       u64,
	text_draws:       u64,
	path_rebuilds:    u64, // native path preparations (buffer creation)
	unrounded_tops:   u64, // rounded tops drawn as plain quads (path pool exhausted)
	fallback_fills:   u64, // rounded swatches or backgrounds drawn as plain quads (pool exhausted)
	pool_exhausted:   u64, // path preparations refused because the per-frame pool was full
	buffer_creations: u64, // native instance buffer creations
	buffer_uploads:   u64,
	uploaded_bytes:   u64,
	growth_events:    u64, // capacity growth of reusable arrays
	sprite_hits:      u64,
	sprite_misses:    u64,
	sprite_evictions: u64,
	sprite_high_water: int,
	measure_hits:     u64,
	measure_misses:   u64,
	measure_flushes:  u64,
	native_measures:  u64, // CoreText line shapings for measurement
	rows_visited:     u64, // copied from the chart at the last rebuild
	columns:          u64,
}

// A tracking allocator in front of the caller's allocator. Every allocation or resize the
// painter makes goes through it, so warmed frames can be asserted to make no heap call and
// tests can fail the n-th call.
Heap :: struct {
	inner:        runtime.Allocator,
	calls:        u64, // allocations and resizes issued
	allocs:       u64, // successful allocations
	frees:        u64,
	fail_at:      u64, // fail the n-th call counted from arming (1 based); 0 disables
	armed_calls:  u64,
	failures:     u64,
}

heap_live :: proc(h: ^Heap) -> u64 {
	return h.allocs - h.frees
}

@(private)
heap_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> (out: []byte, err: runtime.Allocator_Error) {
	h := (^Heap)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		h.calls += 1
		if h.fail_at != 0 {
			h.armed_calls += 1
			if h.armed_calls == h.fail_at {
				h.fail_at = 0
				h.armed_calls = 0
				h.failures += 1
				return nil, .Out_Of_Memory
			}
		}
	}
	out, err = h.inner.procedure(h.inner.data, mode, size, alignment, old_memory, old_size, loc)
	if err == nil {
		#partial switch mode {
		case .Alloc, .Alloc_Non_Zeroed:
			h.allocs += 1
		case .Resize, .Resize_Non_Zeroed:
			if old_memory == nil {
				h.allocs += 1
			} else if size == 0 {
				h.frees += 1
			}
		case .Free:
			if old_memory != nil {
				h.frees += 1
			}
		}
	}
	return
}

Painter :: struct {
	alloc:     runtime.Allocator, // the tracking allocator below
	heap:      Heap,
	ready:     bool,
	renderer:  ^gm.Renderer, // borrowed until painter_destroy
	tp:        gtext.Painter,
	pp:        paths.Painter,
	tp_ready:  bool,
	pp_ready:  bool,
	life:      Life,
	frame:     Frame,
	measure:   Measure_Cache,
	sprites:   sc.Cache,
	native:    sc.Native, // the sprite backend, bound by address
	arena:     mem.Arena,
	arena_mem: []byte,
	cfg:       Painter_Config,
	stats:     Painter_Stats,
}

// painter_init prepares a zero Painter over a ready renderer, which must outlive it. The
// allocator must support growth and free. Keep the Painter at a stable address and never
// copy it. On failure everything acquired so far is released and the Painter is zeroed.
painter_init :: proc(p: ^Painter, renderer: ^gm.Renderer, allocator: runtime.Allocator, cfg: Painter_Config) -> Status {
	if p == nil || p.ready || allocator.procedure == nil {
		return .Bad_Argument
	}
	if !gm.ready(renderer) {
		return .Not_Ready
	}
	if cfg.sprite_entries <= 0 || cfg.sprite_bytes <= 0 || cfg.measure_entries <= 0 || cfg.scratch_bytes <= 0 || cfg.max_instances <= 0 {
		return .Bad_Argument
	}
	// The measurement cache must hold at least one caret stop, or every measure would latch
	// a failure. The instance bound keeps every byte-size product (records, doubling) in int.
	if cfg.measure_bytes < size_of(Stop_Pair) || cfg.max_instances > MAX_INSTANCES_LIMIT {
		return .Bad_Argument
	}
	p^ = {}
	p.cfg = cfg
	p.heap.inner = allocator
	p.alloc = runtime.Allocator {
		procedure = heap_proc,
		data      = &p.heap,
	}
	p.renderer = renderer
	life_init(&p.life, uintptr(p))

	if e := paths.painter_init(&p.pp, renderer); e != .None {
		painter_release(p)
		return .Path_Failed
	}
	p.pp_ready = true
	if e := gtext.painter_init(&p.tp, renderer, p.alloc); e != .None {
		painter_release(p)
		return .Text_Failed
	}
	p.tp_ready = true

	buf, merr := make([]byte, cfg.scratch_bytes, p.alloc)
	if merr != nil {
		painter_release(p)
		return .Allocation_Failed
	}
	p.arena_mem = buf
	mem.arena_init(&p.arena, buf)

	if st := measure_init(&p.measure, p.alloc, &p.stats, cfg.measure_entries, cfg.measure_bytes); st != .Ok {
		painter_release(p)
		return st
	}
	if st := sprites_init(p, cfg.sprite_entries, cfg.sprite_bytes); st != .Ok {
		painter_release(p)
		return st
	}
	frame_init(&p.frame, p.alloc)
	if qs.init(&p.frame.store, renderer) != .None {
		painter_release(p)
		return .GPU_Failed
	}
	p.ready = true
	return .Ok
}

// Releases whatever is acquired, in reverse order, and zeroes the owner. Safe on a
// partially initialized Painter. Callers must have retired the frame.
@(private)
painter_release :: proc(p: ^Painter) {
	frame_destroy(p)
	sprites_destroy(p)
	measure_destroy(&p.measure)
	if p.arena_mem != nil {
		delete(p.arena_mem, p.alloc)
	}
	if p.tp_ready {
		gtext.painter_destroy(&p.tp)
	}
	if p.pp_ready {
		paths.painter_destroy(&p.pp)
	}
	p^ = {}
}

// painter_close stops admissions. `drained` must be true only after the window's drain
// barrier proved every committed handler finished (Gekko window_cleanup invokes the close
// hook after that point). Without it an encoded, submitted or faulted frame stays occupied
// and its storage retained.
painter_close :: proc(p: ^Painter, drained: bool) -> Status {
	if p == nil || !p.ready {
		return .Not_Ready
	}
	life_close(&p.life, drained)
	if life_reusable(&p.life) {
		frame_reset(p)
	}
	return .Ok
}

// painter_destroy releases the frame, caches, text and path painters and zeroes the owner.
// It refuses (Busy, nothing released) while GPU work may still reference the frame; call
// painter_close with the drain evidence first. The renderer is released by its owner afterwards.
painter_destroy :: proc(p: ^Painter) -> Status {
	if p == nil {
		return .Bad_Argument
	}
	if !p.ready {
		painter_release(p)
		return .Ok
	}
	if !life_reusable(&p.life) {
		return .Busy
	}
	painter_release(p)
	return .Ok
}

painter_stats :: proc(p: ^Painter) -> Painter_Stats {
	return p.stats
}

// Reads the lifetime record (tests and hosts that reconcile).
painter_life :: proc(p: ^Painter) -> Life {
	return p.life
}

// painter_heap exposes the tracking allocator for failure injection and accounting.
painter_heap :: proc(p: ^Painter) -> ^Heap {
	return &p.heap
}

// painter_measurer returns the CoreText measurer that must be installed in the chart
// before layout. Its context lives as long as the Painter.
painter_measurer :: proc(p: ^Painter) -> ci.Measurer {
	return ci.Measurer {
		user = &p.measure,
		width = measure_width_proc,
		fit = measure_fit_proc,
	}
}

painter_attach :: proc(p: ^Painter, chart: ^ci.Chart) {
	p.measure.failed = false
	ci.chart_set_measurer(chart, painter_measurer(p))
}

// Detaches the measurer (the chart restores its estimator) before the Painter is destroyed.
painter_detach :: proc(chart: ^ci.Chart) {
	ci.chart_set_measurer(chart, ci.Measurer{})
}

// Width of one unwrapped line in the painter's font, for host layout (gauges, controls).
painter_text_width :: proc(p: ^Painter, text: string, size: f32) -> f32 {
	if len(text) == 0 {
		return 0
	}
	return measure_width_proc(&p.measure, text, size)
}

painter_measure_failed :: proc(p: ^Painter) -> bool {
	return p.measure.failed
}

@(private)
rect_of :: proc(r: charts.Rect2) -> gm.Rect {
	return gm.Rect{f64(r.x), f64(r.y), f64(r.width), f64(r.height)}
}
