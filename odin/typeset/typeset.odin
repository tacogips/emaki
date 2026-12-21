// Package typeset is the real typesetting provider for markup requests. It
// parses the embedded Typst and LaTeX regions with a closed typed grammar in
// Odin, re-emits only safe fixed syntax, runs one separately pinned Typst
// compiler in a private scratch tree and publishes a page set only after
// successful exit, reap, validation of every PNG and scratch cleanup.
//
// Dependency direction is typeset -> markup_cache -> markup. Neither of those
// packages learns about the compiler. The compiler is a trusted external
// program supplied by absolute path. The closed grammar and the private
// scratch tree are the controls here, not an operating system sandbox.
//
// Ownership: the configuration and document are borrowed for the call. Scratch
// storage comes from the caller's fallible allocator, which must support
// frees, and is returned before the call returns. The result is one
// independent markup.Result released by markup.result_destroy while the
// result allocator (or the cache allocator) is still live. See design.md.
package typeset

import "base:runtime"
import m "../markup"
import mc "../markup_cache"

// Config is immutable for the duration of every render that uses it.
Config :: struct {
	// Absolute path of the pinned compiler. Never searched for on PATH.
	compiler:     string,
	// Absolute path of an existing directory that receives one private
	// subdirectory per invocation.
	scratch_root: string,
	// Cache identity and generation. Change the generation for any policy,
	// engine or font change so older entries are never reused.
	identity:     u64,
	generation:   u64,
	// Process deadline in milliseconds, 1 to 10000. Zero means 10000.
	deadline_ms:  int,
	// Optional cancellation flag read atomically while a child runs. A nonzero
	// value kills and reaps the child and cancels the flight.
	cancel:       ^i32,
}

// render typesets request index of d directly. The returned Result is owned by
// the caller and allocated from result. Transport errors return a zero Result.
render :: proc(
	cfg: ^Config,
	d: ^m.Document,
	index: int,
	scratch: runtime.Allocator,
	result: runtime.Allocator,
) -> (
	m.Result,
	m.Error,
) {
	return render_with(cfg, Hooks{}, d, index, scratch, result, nil)
}

// render_cached typesets through a live cache. The returned Result is owned by
// the caller and allocated from the cache allocator.
render_cached :: proc(
	cfg: ^Config,
	c: ^mc.Cache,
	d: ^m.Document,
	index: int,
	scratch: runtime.Allocator,
) -> (
	m.Result,
	mc.Failure,
) {
	return render_cached_with(cfg, Hooks{}, c, d, index, scratch, nil)
}

// Image is a decoded page for consumers that verify rasters.
Image :: struct {
	width, height: int,
	rgba:          []u8,
}

// decode_image fully validates a PNG and returns RGBA8 pixels. The caller
// releases it with image_destroy and the same allocator.
decode_image :: proc(png: []u8, a: runtime.Allocator) -> (img: Image, ok: bool) {
	info, rgba, err := png_rgba(png, a)
	if err != .None {
		return {}, false
	}
	return Image{width = int(info.width), height = int(info.height), rgba = rgba}, true
}

image_destroy :: proc(img: ^Image, a: runtime.Allocator) {
	delete(img.rgba, a)
	img^ = {}
}

@(private)
render_with :: proc(
	cfg: ^Config,
	hooks: Hooks,
	d: ^m.Document,
	index: int,
	scratch: runtime.Allocator,
	result: runtime.Allocator,
	info: ^Run_Info,
) -> (
	m.Result,
	m.Error,
) {
	f: Frame
	frame_init(&f, cfg, scratch, hooks)
	prov := m.Provider {
		data    = &f,
		typeset = direct_typeset,
	}
	res, err := m.render(d, index, prov, result)
	frame_release(&f)
	if info != nil {
		info^ = f.info
		info.peak = f.budget.peak
		info.live_after = f.budget.live
	}
	return res, err
}

@(private)
render_cached_with :: proc(
	cfg: ^Config,
	hooks: Hooks,
	c: ^mc.Cache,
	d: ^m.Document,
	index: int,
	scratch: runtime.Allocator,
	info: ^Run_Info,
) -> (
	m.Result,
	mc.Failure,
) {
	f: Frame
	frame_init(&f, cfg, scratch, hooks)
	prov := mc.Provider {
		identity   = cfg.identity,
		generation = cfg.generation,
		data       = &f,
		typeset    = cached_typeset,
	}
	res, failure := mc.render(c, d, index, prov)
	frame_release(&f)
	if info != nil {
		info^ = f.info
		info.peak = f.budget.peak
		info.live_after = f.budget.live
	}
	return res, failure
}

@(private)
direct_typeset :: proc(data: rawptr, req: m.Request, body: string) -> m.Reply {
	f := (^Frame)(data)
	switch run_request(f, req, body) {
	case .Pages:
		return m.Reply{status = .Pages, pages = f.pages[:]}
	case .Rejected, .Worker_Failed:
		return m.Reply{status = .Rejected}
	case .Invalid:
		return m.Reply{status = .Invalid_Result}
	case .Temporary, .Cancelled:
		return m.Reply{status = .Unsupported}
	}
	return m.Reply{status = .Unsupported}
}

@(private)
cached_typeset :: proc(data: rawptr, req: m.Request, body: string) -> (m.Reply, mc.Outcome) {
	f := (^Frame)(data)
	switch run_request(f, req, body) {
	case .Pages:
		return m.Reply{status = .Pages, pages = f.pages[:]}, .Reply
	case .Rejected:
		return m.Reply{status = .Rejected}, .Reply
	case .Worker_Failed:
		return m.Reply{status = .Rejected}, .Worker_Failed
	case .Invalid:
		return m.Reply{status = .Invalid_Result}, .Reply
	case .Temporary:
		return m.Reply{status = .Unsupported}, .Temporary
	case .Cancelled:
		return m.Reply{status = .Unsupported}, .Cancelled
	}
	return m.Reply{status = .Unsupported}, .Temporary
}
