// Package typeset is the real typesetting provider for markup requests. It
// hands a Typst region to one separately pinned Typst compiler as it is, and
// translates a LaTeX region with a closed typed grammar first. The compiler
// runs in a private scratch tree inside a sandbox profile and limits, and a
// page set is published only after successful exit, reap, validation of the
// complete declared set, and scratch cleanup. A session can remember resource
// stops, and sequential renders can share a document time budget.
//
// Dependency direction is typeset -> markup_cache -> markup. Neither of those
// packages learns about the compiler, an external program supplied by
// absolute path. What a document can reach is decided by the confinement of
// confine.odin, not by what the source says.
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
	pin:          Compiler_Pin,
	// lifetime: session and document owners keep these at fixed addresses through the render.
	stops:        ^Stops,
	again:        bool,
	document:     ^Document_Time,
}

// render typesets request index of d directly. The returned Result is owned by
// the caller and allocated from result. Transport errors return a zero Result.
// detail, when given, is reset and then says why there are no pages.
render :: proc(
	cfg: ^Config,
	d: ^m.Document,
	index: int,
	scratch: runtime.Allocator,
	result: runtime.Allocator,
	detail: ^Detail = nil,
) -> (
	m.Result,
	m.Error,
) {
	return render_with(cfg, Hooks{}, d, index, scratch, result, nil, detail)
}

// render_cached typesets through a live cache. The returned Result is owned by
// the caller and allocated from the cache allocator. A result without pages
// that this call did not compute has the reason Not_Recorded.
render_cached :: proc(
	cfg: ^Config,
	c: ^mc.Cache,
	d: ^m.Document,
	index: int,
	scratch: runtime.Allocator,
	detail: ^Detail = nil,
) -> (
	m.Result,
	mc.Failure,
) {
	return render_cached_with(cfg, Hooks{}, c, d, index, scratch, nil, detail)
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
	bump(&g_stats.images_decoded)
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
	detail: ^Detail = nil,
) -> (
	m.Result,
	m.Error,
) {
	if detail != nil {
		detail^ = {}
	}
	f: Frame
	frame_init(&f, cfg, scratch, hooks)
	prov := m.Provider {
		data    = &f,
		typeset = direct_typeset,
	}
	res, err := m.render(d, index, prov, result)
	final_detail(&f, d, index, &res, err, .None, detail)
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
	detail: ^Detail = nil,
) -> (
	m.Result,
	mc.Failure,
) {
	if detail != nil {
		detail^ = {}
	}
	f: Frame
	frame_init(&f, cfg, scratch, hooks)
	prov := mc.Provider {
		identity   = cfg.identity,
		generation = cfg.generation,
		data       = &f,
		typeset    = cached_typeset,
	}
	res, failure := mc.render(c, d, index, prov)
	final_detail(&f, d, index, &res, .None, failure, detail)
	frame_release(&f)
	if info != nil {
		info^ = f.info
		info.peak = f.budget.peak
		info.live_after = f.budget.live
	}
	return res, failure
}

// Settles the reason of this call and copies it to the caller.
@(private)
final_detail :: proc(
	f: ^Frame,
	d: ^m.Document,
	index: int,
	res: ^m.Result,
	err: m.Error,
	failure: mc.Failure,
	out: ^Detail,
) {
	requests := m.requests(d)
	body := requests[index].text if index >= 0 && index < len(requests) else ""
	o := Outcome_Info {
		error   = err,
		failure = failure,
		status  = m.view(res).status,
		ran     = f.called,
		index   = index,
		body    = body,
	}
	settle_detail(&f.detail, o)
	f.detail.unresolved = f.info.flight.lost != 0
	if out != nil {
		out^ = f.detail
	}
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
