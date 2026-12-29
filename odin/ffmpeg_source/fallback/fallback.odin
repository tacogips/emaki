#+build darwin
package ffmpeg_fallback

import "base:runtime"
import "core:strings"
import "core:unicode/utf8"
import ff ".."
import ma "../../media_access"
import mp "../../media_playback"
import "../../media_playback/platform"

Error :: enum u8 {None, Invalid, Folder, Out_Of_Memory}

Config :: struct {
	folders:      []string, // copied by init
	any_local:    bool, // mutually exclusive with folders
	tool_folders: []string, // searched only during init; trusted host configuration
	mode:         platform.Mode,
	primary:      mp.Source, // zero selects platform.source(mode)
	allocator:    runtime.Allocator, // thread safe and alive through the last frame release
}

Fallback :: struct {
	roots:     ma.Roots,
	provider:  ff.Provider,
	primary:   mp.Source,
	secondary: mp.Source,
	absent:    mp.Error,
	allocator: runtime.Allocator,
	any_local: bool,
	ready:     bool,
}

// Initialize at a stable address. A failed initialization of a zero value
// leaves it zero. Missing tools are reported only if the primary refuses a file.
init :: proc(f: ^Fallback, config: Config) -> Error {
	if f == nil || f.ready || config.allocator.procedure == nil ||
	   config.any_local == (len(config.folders) > 0) || len(config.folders) > ma.MAX_ROOTS {
		return .Invalid
	}
	primary := config.primary
	if primary == {} {primary = platform.source(config.mode)}
	if !mp.source_valid(primary) {return .Invalid}
	for folder in config.folders {
		if len(folder) == 0 || folder[0] != '/' {return .Folder}
	}
	if !config.any_local {
		roots_error := ma.roots_init(&f.roots, config.folders, config.allocator)
		if roots_error != .None {
			return .Out_Of_Memory if roots_error == .Out_Of_Memory else .Folder
		}
	}

	tools: ff.Tools
	f.absent = ff.find(&tools, config.tool_folders)
	if f.absent == .None {
		// lifetime: f owns provider and stays at one address through every session.
		decoder, err := ff.source(
			&f.provider, string(tools.ffmpeg[:tools.ffmpeg_len]),
			string(tools.ffprobe[:tools.ffprobe_len]), config.allocator, .Common,
		)
		if err != .None {
			destroy(f)
			return .Invalid
		}
		f.secondary = decoder
	}
	f.allocator = config.allocator
	f.primary = primary
	f.any_local = config.any_local
	f.ready = true
	return .None
}

// Caller closes every session and stream before destroy.
destroy :: proc(f: ^Fallback) {
	if f == nil {return}
	ma.roots_destroy(&f.roots)
	f^ = {}
}

missing :: proc(f: ^Fallback) -> mp.Error {
	if f == nil || !f.ready {return .None}
	return f.absent
}

// lifetime: the caller owns f and any injected primary until all uses end.
source :: proc(f: ^Fallback) -> mp.Source {
	if f == nil || !f.ready {return {}}
	return {ctx = f, probe = probe, open = open}
}

@(private)
retryable :: proc(e: mp.Error) -> bool {
	#partial switch e {
	case .Unsupported, .Probe, .Open, .Decode, .Metadata, .Discontinuity, .Truncated, .No_Frames:
		return true
	}
	return false
}

// Returns an owned path. Allocation failures are final as well.
@(private)
checked_path :: proc(f: ^Fallback, path: string) -> (string, mp.Error) {
	if f.any_local {
		if len(path) == 0 || len(path) > mp.MAX_PATH_BYTES || path[0] != '/' ||
		   strings.has_prefix(path, "//") || strings.contains(path, "://") ||
		   strings.index_byte(path, 0) >= 0 || !utf8.valid_string(path) {return "", .Path}
		checked, err := strings.clone(path, f.allocator)
		if err != nil {return "", .Allocation}
		return checked, .None
	}
	checked, refusal := ma.check(&f.roots, path, f.allocator)
	switch refusal {
	case .None:
		return checked, .None
	case .Out_Of_Memory:
		return "", .Allocation
	case .Empty, .Too_Long, .Invalid, .Parent, .Outside, .No_Root,
	     .Not_Found, .Link, .Not_A_File, .Unreadable:
		return "", .Path
	}
	return "", .Path
}

@(private)
probe :: proc(ctx: rawptr, path: string, out: mp.Output, c: ^mp.Cancel) -> (mp.Info, mp.Error) {
	// lifetime: the source borrows the caller's live Fallback.
	f := cast(^Fallback)ctx
	if e := mp.output_valid(out); e != .None {return {}, e}
	if mp.cancelled(c) {return {}, .Cancelled}
	checked, path_error := checked_path(f, path)
	if path_error != .None {return {}, path_error}
	defer delete(checked, f.allocator)
	info, err := f.primary.probe(f.primary.ctx, checked, out, c)
	if !retryable(err) {return info, err}
	if mp.cancelled(c) {return {}, .Cancelled}
	if f.absent != .None {return {}, f.absent}
	return f.secondary.probe(f.secondary.ctx, checked, out, c)
}

@(private)
Wrapped :: struct {
	owner:     ^Fallback, // lifetime: the caller keeps Fallback live until close
	path:      string, // owned path
	info:      mp.Info,
	start:     u64,
	inner:     mp.Stream,
	committed: bool, // a frame was delivered, or this is already the secondary
	done:      bool,
}

@(private)
secondary_open :: proc(f: ^Fallback, path: string, info: mp.Info, start: u64, c: ^mp.Cancel) -> (mp.Stream, mp.Error) {
	if mp.cancelled(c) {return {}, .Cancelled}
	if f.absent != .None {return {}, f.absent}
	return f.secondary.open(f.secondary.ctx, path, info, start, c)
}

@(private)
open :: proc(ctx: rawptr, path: string, info: mp.Info, start: u64, c: ^mp.Cancel) -> (mp.Stream, mp.Error) {
	// lifetime: the source borrows the caller's live Fallback.
	f := cast(^Fallback)ctx
	if mp.cancelled(c) {return {}, .Cancelled}
	checked, path_error := checked_path(f, path)
	if path_error != .None {return {}, path_error}
	keep_path := false
	defer if !keep_path {delete(checked, f.allocator)}
	inner, err := f.primary.open(f.primary.ctx, checked, info, start, c)
	if retryable(err) {return secondary_open(f, checked, info, start, c)}
	if err != .None {return {}, err}
	if inner.next == nil || inner.close == nil {
		if inner.close != nil {inner.close(inner.ctx)}
		return {}, .Protocol
	}
	stream, alloc_error := new(Wrapped, f.allocator)
	if alloc_error != nil {
		inner.close(inner.ctx)
		return {}, .Allocation
	}
	stream^ = {owner = f, path = checked, info = info, start = start, inner = inner}
	keep_path = true
	// lifetime: the returned stream owns stream until close.
	return {ctx = stream, next = next, close = close}, .None
}

@(private)
next :: proc(ctx: rawptr, c: ^mp.Cancel) -> mp.Item {
	// lifetime: the returned stream owns w until close.
	w := cast(^Wrapped)ctx
	if w.done {return {kind = .EOF}}
	item := w.inner.next(w.inner.ctx, c)
	if item.kind == .Frame {
		w.committed = true
		return item
	}
	if w.committed || item.kind != .Failure || !retryable(item.err) {
		return item
	}

	mp.release_frame(&item.frame)
	w.inner.close(w.inner.ctx)
	w.inner = {}
	w.committed = true
	// This open can occur later than the first, so repeat the filesystem walk.
	path, err := checked_path(w.owner, w.path)
	if err == .None {
		w.inner, err = secondary_open(w.owner, path, w.info, w.start, c)
		delete(path, w.owner.allocator)
	}
	if err != .None {
		w.done = true
		if err == .Cancelled {return {kind = .Cancelled, err = err}}
		return {kind = .Failure, err = err}
	}
	return w.inner.next(w.inner.ctx, c)
}

@(private)
close :: proc(ctx: rawptr) {
	// lifetime: the returned stream owns w until this call.
	w := cast(^Wrapped)ctx
	if w.inner.close != nil {w.inner.close(w.inner.ctx)}
	a := w.owner.allocator
	delete(w.path, a)
	free(w, a)
}
