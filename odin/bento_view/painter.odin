#+build darwin
// Package bento_view is the reusable Darwin Metal painter of the Bento view.
//
// It turns the measured snapshot of the headless interaction package (cards, header
// chrome, controls, icons, badges, chips, stat tiles, spinners, placeholder, drag chip and
// tooltip) into one ordered, clipped Metal frame: contiguous instance records for every
// analytic shape (rounded rectangles, borders, capsules, discs and arcs) in a persistent
// shared buffer drawn through one pipeline, and CoreText sprites for text. The painter
// imports interaction and Gekko metal and text only; it has no window dependency. The host
// owns the renderer, the command buffer, the pass, commit and presentation; the painter
// never commits, presents or releases borrowed objects.
//
// Ownership: one host thread owns a stable, noncopyable Painter. A Painter holds exactly
// one in-flight frame whose lifetime is the checked state machine of
// interaction/lifetime.odin (proved in proofs/View.lean, modeled in view.qnt).
package bento_view

import "base:runtime"
import gm "../../vendor/gekko/metal"
import gtext "../../vendor/gekko/text"
import bi "interaction"
import MTL "vendor:darwin/Metal"
import NS "core:sys/darwin/Foundation"

Status :: enum u8 {
	Ok,
	Bad_Argument,
	Not_Ready,
	Busy, // the one in-flight frame is occupied
	Closed, // admissions stopped
	Stale, // token of another generation or owner
	Protocol, // observation contradicts the encoded sequence
	Zero_Target, // zero pixel or logical extent: wait for valid metrics
	Suspended, // the view has no live layout (empty drawable or viewport)
	Measure_Failed, // CoreText measurement failed (the measurer latched and was reset)
	Text_Failed, // sprite shaping, rasterizing or upload failed
	Metal_Failed, // a buffer, pipeline, encoder or attachment check failed
	Allocation_Failed,
	Overflow,
	Limit, // a configured bound (instances, sprite working set) was exceeded
}

Painter_Config :: struct {
	sprite_entries:  int,
	sprite_bytes:    int,
	measure_entries: int,
	measure_bytes:   int,
	max_instances:   int,
}

// Largest accepted max_instances: twice the records still fit in int bytes.
MAX_INSTANCES_LIMIT :: max(int) / (2 * size_of(Inst))

default_painter_config :: proc() -> Painter_Config {
	return Painter_Config {
		sprite_entries = 1024,
		sprite_bytes = 48 << 20,
		measure_entries = 4096,
		measure_bytes = 1 << 20,
		max_instances = 1 << 20,
	}
}

// Painter_Stats are monotone counters for work-bound, allocation and cache tests. The
// painter never resets them.
Painter_Stats :: struct {
	prepares:         u64, // painter_prepare calls that built or reused a frame
	reuses:           u64, // identical frames served without rebuilding
	rebuilds:         u64,
	encodes:          u64,
	stage_failures:   u64,
	visible_cards:    u64, // cards inside the viewport across all rebuilds
	skipped_cards:    u64, // cards culled across all rebuilds before instance or sprite work
	instances:        u64, // records written by the last rebuild
	spans:            u64, // spans of the last rebuild
	draws:            u64, // draw calls issued by encodes (instance and text)
	inst_draws:       u64,
	text_draws:       u64,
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
	native_measures:  u64,
}

// Heap is a tracking allocator in front of the caller's allocator. Every allocation or
// resize the painter makes goes through it, so warmed frames can be asserted to make no heap
// call and tests can fail the n-th call.
Heap :: struct {
	inner:       runtime.Allocator,
	calls:       u64,
	allocs:      u64,
	frees:       u64,
	fail_at:     u64, // fail the n-th call counted from arming (1 based); 0 disables
	armed_calls: u64,
	failures:    u64,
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

SHADER_SOURCE :: #load("bento.metal", string)

Painter :: struct {
	alloc:    runtime.Allocator, // the tracking allocator below
	heap:     Heap,
	ready:    bool,
	renderer: ^gm.Renderer, // borrowed until painter_destroy
	pipeline: ^MTL.RenderPipelineState, // owned
	tp:       gtext.Painter,
	tp_ready: bool,
	life:     bi.Life,
	frame:    Frame,
	measure:  Measure_Cache,
	sprites:  Sprite_Cache,
	cfg:      Painter_Config,
	stats:    Painter_Stats,
}

// painter_init prepares a zero Painter over a ready renderer, which must outlive it. The
// allocator must support growth and free. Keep the Painter at a stable address and never
// copy it. On failure everything acquired so far is released and the Painter is zeroed.
painter_init :: proc(p: ^Painter, renderer: ^gm.Renderer, allocator: runtime.Allocator, cfg: Painter_Config) -> Status {
	if p == nil || p.ready || allocator.procedure == nil {
		return .Bad_Argument
	}
	if renderer == nil || renderer.state != .Ready || renderer.device == nil || renderer.queue == nil {
		return .Not_Ready
	}
	if cfg.sprite_entries <= 0 || cfg.sprite_bytes <= 0 || cfg.measure_entries <= 0 || cfg.max_instances <= 0 {
		return .Bad_Argument
	}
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
	bi.life_init(&p.life, uintptr(p))

	if st := pipeline_init(p); st != .Ok {
		painter_release(p)
		return st
	}
	if e := gtext.painter_init(&p.tp, renderer, p.alloc); e != .None {
		painter_release(p)
		return .Text_Failed
	}
	p.tp_ready = true
	if st := measure_init(&p.measure, p.alloc, &p.stats, cfg.measure_entries, cfg.measure_bytes); st != .Ok {
		painter_release(p)
		return st
	}
	sprites_init(&p.sprites, p.alloc, &p.stats, cfg.sprite_entries, cfg.sprite_bytes)
	frame_init(&p.frame, p.alloc)
	p.ready = true
	return .Ok
}

// pipeline_init compiles the shape shader and builds the one pipeline, blending exactly
// like the Gekko quad pipeline: straight alpha, source-over, alpha applied once.
@(private)
pipeline_init :: proc(p: ^Painter) -> Status {
	NS.scoped_autoreleasepool()
	device := p.renderer.device
	src := NS.String.alloc()->initWithOdinString(SHADER_SOURCE)
	if src == nil {
		return .Metal_Failed
	}
	options := MTL.CompileOptions.alloc()->init()
	if options == nil {
		src->release()
		return .Metal_Failed
	}
	options->setFastMathEnabled(false)
	library, _ := device->newLibraryWithSource(src, options)
	options->release()
	src->release()
	if library == nil {
		return .Metal_Failed
	}
	vfn := library->newFunctionWithName(NS.AT("bento_vertex"))
	ffn := library->newFunctionWithName(NS.AT("bento_fragment"))
	library->release()
	if vfn == nil || ffn == nil {
		if vfn != nil {
			vfn->release()
		}
		if ffn != nil {
			ffn->release()
		}
		return .Metal_Failed
	}
	desc := MTL.RenderPipelineDescriptor.alloc()->init()
	if desc == nil {
		vfn->release()
		ffn->release()
		return .Metal_Failed
	}
	desc->setVertexFunction(vfn)
	desc->setFragmentFunction(ffn)
	desc->setRasterSampleCount(1)
	att := desc->colorAttachments()->object(0)
	att->setPixelFormat(gm.PIXEL_FORMAT)
	att->setBlendingEnabled(true)
	att->setRgbBlendOperation(.Add)
	att->setAlphaBlendOperation(.Add)
	att->setSourceRGBBlendFactor(.SourceAlpha)
	att->setSourceAlphaBlendFactor(.One)
	att->setDestinationRGBBlendFactor(.OneMinusSourceAlpha)
	att->setDestinationAlphaBlendFactor(.OneMinusSourceAlpha)
	pipe_err: ^NS.Error
	pipeline := device->newRenderPipelineStateWithDescriptor_error(desc, &pipe_err)
	desc->release()
	vfn->release()
	ffn->release()
	if pipeline == nil {
		return .Metal_Failed
	}
	p.pipeline = pipeline
	return .Ok
}

// painter_release frees whatever is acquired, in reverse order, and zeroes the owner. Safe
// on a partially initialized Painter. Callers must have retired the frame.
@(private)
painter_release :: proc(p: ^Painter) {
	frame_destroy(p)
	sprites_destroy(&p.sprites)
	measure_destroy(&p.measure)
	if p.tp_ready {
		gtext.painter_destroy(&p.tp)
	}
	if p.pipeline != nil {
		NS.scoped_autoreleasepool()
		p.pipeline->release()
	}
	p^ = {}
}

// painter_close stops admissions. `drained` must be true only after the window's drain
// barrier proved every committed handler finished. Without it an encoded, submitted or
// faulted frame stays occupied and its storage retained.
painter_close :: proc(p: ^Painter, drained: bool) -> Status {
	if p == nil || !p.ready {
		return .Not_Ready
	}
	bi.life_close(&p.life, drained)
	if bi.life_reusable(&p.life) {
		frame_reset(p)
	}
	return .Ok
}

// painter_destroy releases the frame, caches and pipeline and zeroes the owner. It refuses
// (Busy, nothing released) while GPU work may still reference the frame.
painter_destroy :: proc(p: ^Painter) -> Status {
	if p == nil {
		return .Bad_Argument
	}
	if !p.ready {
		painter_release(p)
		return .Ok
	}
	if !bi.life_reusable(&p.life) {
		return .Busy
	}
	painter_release(p)
	return .Ok
}

painter_stats :: proc(p: ^Painter) -> Painter_Stats {
	return p.stats
}

painter_life :: proc(p: ^Painter) -> bi.Life {
	return p.life
}

painter_heap :: proc(p: ^Painter) -> ^Heap {
	return &p.heap
}

// painter_measurer returns the CoreText measurer to install in the view before layout. Its
// context lives as long as the Painter.
painter_measurer :: proc(p: ^Painter) -> bi.Measurer {
	return bi.Measurer{user = &p.measure, width = measure_width_proc, fit = measure_fit_proc}
}

// painter_attach installs the shaped-text measurer in a view and invalidates its layout.
painter_attach :: proc(p: ^Painter, v: ^bi.View) {
	p.measure.failed = false
	bi.view_set_measurer(v, painter_measurer(p))
}

painter_detach :: proc(v: ^bi.View) {
	bi.view_set_measurer(v, bi.Measurer{})
}

// painter_text_width is the shaped width of one unwrapped line, for host layout.
painter_text_width :: proc(p: ^Painter, text: string, size: f32, bold: bool) -> f32 {
	if len(text) == 0 {
		return 0
	}
	return measure_width_proc(&p.measure, text, size, bold)
}

painter_measure_failed :: proc(p: ^Painter) -> bool {
	return p.measure.failed
}

// painter_idle is true when the frame can be prepared again.
painter_idle :: proc(p: ^Painter) -> bool {
	return p != nil && p.ready && bi.life_reusable(&p.life)
}

// painter_take_dirty returns the redraw obligation left by a stage failure or an abandoned
// attempt.
painter_take_dirty :: proc(p: ^Painter) -> bool {
	d := p.life.dirty
	p.life.dirty = false
	return d
}
