#+build darwin
#+test
package ffmpeg_fallback

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:testing"
import mp "../../media_playback"

INFO :: mp.Info{w = 64, h = 48, rate = 10, duration_ms = 1000}

Fake :: struct {
	probe_error, open_error, next_error: mp.Error,
	probes, opens, reads, closes, releases: int,
	frames: int,
	start: u64,
	info: mp.Info,
}

fake_source :: proc(f: ^Fake) -> mp.Source {
	// lifetime: the test owns f until the source and stream are done.
	return {ctx = f, probe = fake_probe, open = fake_open}
}

fake_probe :: proc(ctx: rawptr, path: string, out: mp.Output, c: ^mp.Cancel) -> (mp.Info, mp.Error) {
	f := cast(^Fake)ctx
	f.probes += 1
	return INFO, f.probe_error
}

fake_open :: proc(ctx: rawptr, path: string, info: mp.Info, start: u64, c: ^mp.Cancel) -> (mp.Stream, mp.Error) {
	f := cast(^Fake)ctx
	f.opens += 1
	f.start, f.info = start, info
	if f.open_error != .None {return {}, f.open_error}
	// lifetime: the test owns f until the returned fake stream closes.
	return {ctx = f, next = fake_next, close = fake_close}, .None
}

fake_next :: proc(ctx: rawptr, c: ^mp.Cancel) -> mp.Item {
	f := cast(^Fake)ctx
	f.reads += 1
	if f.reads <= f.frames {
		return {kind = .Frame, frame = {slot = f.start, pts_ms = f.start * 100}}
	}
	if f.next_error != .None {
		// Deliberately attach a lease to check cleanup on replacement.
		// lifetime: the test owns f until the last fake release.
		return {kind = .Failure, err = f.next_error, frame = {token = f, release = fake_release}}
	}
	return {kind = .EOF}
}

fake_release :: proc(ctx: rawptr) { (cast(^Fake)ctx).releases += 1 }
fake_close :: proc(ctx: rawptr) { (cast(^Fake)ctx).closes += 1 }

test_env :: proc(t: ^testing.T, key: string) -> string {
	value := os.get_env(key, context.temp_allocator)
	testing.expectf(t, len(value) > 0, "missing %s", key)
	return value
}

work_path :: proc(t: ^testing.T, name: string) -> string {
	return fmt.tprintf("%s/%s", test_env(t, "FFMPEG_FALLBACK_WORK"), name)
}

init_fake :: proc(t: ^testing.T, f: ^Fallback, primary, alternative: ^Fake) -> bool {
	if !testing.expect_value(t, init(f, {
		folders = {work_path(t, "media")},
		primary = fake_source(primary),
		allocator = context.allocator,
	}), Error.None) {return false}
	if alternative != nil {
		f.secondary = fake_source(alternative)
		f.absent = .None
	} else {
		f.secondary = {}
		f.absent = .Missing_FFmpeg
	}
	return true
}

@(test)
routes_by_error :: proc(t: ^testing.T) {
	for e in mp.Error {
		want := false
		#partial switch e {
		case .Unsupported, .Probe, .Open, .Decode, .Metadata, .Discontinuity, .Truncated, .No_Frames:
			want = true
		}
		testing.expectf(t, retryable(e) == want, "routing for %v", e)
	}
}

@(test)
replaces_before_first_frame :: proc(t: ^testing.T) {
	f: Fallback
	primary := Fake{next_error = .Decode}
	alternative := Fake{frames = 1}
	if !init_fake(t, &f, &primary, &alternative) {return}
	defer destroy(&f)
	src := source(&f)
	stream, err := src.open(src.ctx, "clip.mkv", INFO, 7, nil)
	if !testing.expect_value(t, err, mp.Error.None) {return}
	item := stream.next(stream.ctx, nil)
	testing.expect_value(t, item.kind, mp.Item_Kind.Frame)
	testing.expect_value(t, item.frame.slot, u64(7))
	testing.expect_value(t, item.frame.pts_ms, u64(700))
	testing.expect_value(t, alternative.info, INFO)
	mp.release_frame(&item.frame)
	testing.expect_value(t, stream.next(stream.ctx, nil).kind, mp.Item_Kind.EOF)
	stream.close(stream.ctx)
	testing.expect_value(t, primary.closes, 1)
	testing.expect_value(t, primary.releases, 1)
	testing.expect_value(t, alternative.opens, 1)
	testing.expect_value(t, alternative.closes, 1)

	alternative.open_error = .Open
	stream, err = src.open(src.ctx, "clip.mkv", INFO, 7, nil)
	if !testing.expect_value(t, err, mp.Error.None) {return}
	item = stream.next(stream.ctx, nil)
	testing.expect_value(t, item.kind, mp.Item_Kind.Failure)
	testing.expect_value(t, item.err, mp.Error.Open)
	testing.expect_value(t, stream.next(stream.ctx, nil).kind, mp.Item_Kind.EOF)
	stream.close(stream.ctx)
	testing.expect_value(t, primary.closes, 2)
	testing.expect_value(t, primary.releases, 2)
	testing.expect_value(t, alternative.closes, 1)
}

@(test)
keeps_failure_after_first_frame :: proc(t: ^testing.T) {
	f: Fallback
	primary := Fake{frames = 1, next_error = .Decode}
	alternative: Fake
	if !init_fake(t, &f, &primary, &alternative) {return}
	defer destroy(&f)
	src := source(&f)
	stream, err := src.open(src.ctx, "clip.mkv", INFO, 0, nil)
	if !testing.expect_value(t, err, mp.Error.None) {return}
	defer stream.close(stream.ctx)
	first := stream.next(stream.ctx, nil)
	testing.expect_value(t, first.kind, mp.Item_Kind.Frame)
	mp.release_frame(&first.frame)
	failed := stream.next(stream.ctx, nil)
	testing.expect_value(t, failed.kind, mp.Item_Kind.Failure)
	testing.expect_value(t, failed.err, mp.Error.Decode)
	mp.release_frame(&failed.frame)
	testing.expect_value(t, alternative.opens, 0)
}

@(test)
names_missing_program :: proc(t: ^testing.T) {
	f: Fallback
	primary := Fake{probe_error = .Probe, open_error = .Open, next_error = .Decode}
	if !init_fake(t, &f, &primary, nil) {return}
	defer destroy(&f)
	src := source(&f)
	for absent in ([?]mp.Error{.Missing_FFmpeg, .Missing_FFprobe}) {
		f.absent = absent
		primary.probe_error = .Probe
		primary.open_error = .Open
		_, p_err := src.probe(src.ctx, "clip.mkv", {}, nil)
		testing.expect_value(t, p_err, absent)
		_, o_err := src.open(src.ctx, "clip.mkv", INFO, 0, nil)
		testing.expect_value(t, o_err, absent)
		primary.open_error = .None
		stream, err := src.open(src.ctx, "clip.mkv", INFO, 0, nil)
		if !testing.expect_value(t, err, mp.Error.None) {return}
		item := stream.next(stream.ctx, nil)
		testing.expect_value(t, item.kind, mp.Item_Kind.Failure)
		testing.expect_value(t, item.err, absent)
		mp.release_frame(&item.frame)
		stream.close(stream.ctx)
	}
	testing.expect_value(t, missing(&f), mp.Error.Missing_FFprobe)
	testing.expect_value(t, mp.error_text(.Missing_FFmpeg), "ffmpeg not found: needed for this video")
	testing.expect_value(t, mp.error_text(.Missing_FFprobe), "ffprobe not found: needed for this video")

	primary.probe_error = .None
	primary.next_error = .None
	primary.frames = primary.reads + 1
	info, e := src.probe(src.ctx, "clip.mkv", {}, nil)
	testing.expect_value(t, e, mp.Error.None)
	testing.expect_value(t, info, INFO)
	stream, err := src.open(src.ctx, "clip.mkv", INFO, 0, nil)
	if !testing.expect_value(t, err, mp.Error.None) {return}
	item := stream.next(stream.ctx, nil)
	testing.expect_value(t, item.kind, mp.Item_Kind.Frame)
	mp.release_frame(&item.frame)
	stream.close(stream.ctx)
}

@(test)
confines_paths :: proc(t: ^testing.T) {
	f: Fallback
	primary, alternative: Fake
	if !init_fake(t, &f, &primary, &alternative) {return}
	defer destroy(&f)
	src := source(&f)
	_, bad_output := src.probe(src.ctx, "clip.mkv", {w = {present = true, value = 64}}, nil)
	testing.expect_value(t, bad_output, mp.Error.Metadata)
	for path in ([?]string{work_path(t, "outside.mkv"), "../outside.mkv", "link.mkv", "missing.mkv"}) {
		_, pe := src.probe(src.ctx, path, {}, nil)
		_, oe := src.open(src.ctx, path, INFO, 0, nil)
		testing.expect_value(t, pe, mp.Error.Path)
		testing.expect_value(t, oe, mp.Error.Path)
	}
	testing.expect_value(t, primary.probes + primary.opens + alternative.probes + alternative.opens, 0)
}

@(test)
init_refuses :: proc(t: ^testing.T) {
	f: Fallback
	testing.expect_value(t, init(&f, {allocator = context.allocator}), Error.Invalid)
	testing.expect_value(t, init(&f, {folders = {"relative"}, allocator = context.allocator}), Error.Folder)
	testing.expect_value(t, init(&f, {folders = {work_path(t, "media")}}), Error.Invalid)
	testing.expect_value(t, source(&f), mp.Source{})
	destroy(&f)
}

@(test)
cancel_is_final :: proc(t: ^testing.T) {
	f: Fallback
	primary := Fake{probe_error = .Cancelled, open_error = .Cancelled, next_error = .Decode}
	alternative: Fake
	if !init_fake(t, &f, &primary, &alternative) {return}
	defer destroy(&f)
	src := source(&f)
	_, p_err := src.probe(src.ctx, "clip.mkv", {}, nil)
	_, o_err := src.open(src.ctx, "clip.mkv", INFO, 0, nil)
	testing.expect_value(t, p_err, mp.Error.Cancelled)
	testing.expect_value(t, o_err, mp.Error.Cancelled)

	c, cancel_error := mp.cancel_new(context.allocator)
	if !testing.expect_value(t, cancel_error, mp.Error.None) {return}
	defer mp.cancel_free(c)
	primary.open_error = .None
	stream, e := src.open(src.ctx, "clip.mkv", INFO, 0, c)
	if !testing.expect_value(t, e, mp.Error.None) {return}
	_ = mp.cancel_latch(c)
	item := stream.next(stream.ctx, c)
	testing.expect_value(t, item.kind, mp.Item_Kind.Cancelled)
	testing.expect_value(t, item.err, mp.Error.Cancelled)
	mp.release_frame(&item.frame)
	stream.close(stream.ctx)
	testing.expect_value(t, alternative.probes + alternative.opens, 0)
	testing.expect_value(t, primary.closes, 1)
}

Fail_Alloc :: struct {
	backing: runtime.Allocator,
	left: int,
}

fail_alloc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int,
                   old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	// lifetime: allocation_failures owns the allocator state through destroy.
	f := cast(^Fail_Alloc)data
	if mode == .Alloc || mode == .Alloc_Non_Zeroed {
		if f.left == 0 {return nil, .Out_Of_Memory}
		f.left -= 1
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
allocation_failures :: proc(t: ^testing.T) {
	f: Fallback
	primary: Fake
	limit: Fail_Alloc = {context.allocator, 0}
	// lifetime: limit and primary stay alive through destroy and all stream closes.
	config := Config{
		folders = {work_path(t, "media"), work_path(t, "media")},
		primary = fake_source(&primary),
		allocator = {fail_alloc, &limit},
	}
	init_complete := false
	for n in 0 ..< 32 {
		limit.left = n
		e := init(&f, config)
		if e == .None {
			init_complete = true
			break
		}
		testing.expect_value(t, e, Error.Out_Of_Memory)
		testing.expect_value(t, source(&f), mp.Source{})
	}
	defer destroy(&f)
	if !testing.expect(t, init_complete) {return}
	src := source(&f)
	open_complete := false
	for n in 0 ..< 32 {
		limit.left = n
		stream, e := src.open(src.ctx, "clip.mkv", INFO, 0, nil)
		if e == .None {
			stream.close(stream.ctx)
			open_complete = true
			break
		}
		testing.expect_value(t, e, mp.Error.Allocation)
		testing.expect_value(t, stream, mp.Stream{})
		testing.expect_value(t, primary.opens, primary.closes)
	}
	testing.expect(t, open_complete)
	testing.expect_value(t, primary.opens, 2) // wrap allocation refusal, then success
	testing.expect_value(t, primary.closes, 2)
}

@(test)
any_local_opens_through_links :: proc(t: ^testing.T) {
	f: Fallback
	primary: Fake
	config := Config{any_local = true, primary = fake_source(&primary), allocator = context.allocator}
	invalid := config
	invalid.folders = {work_path(t, "media")}
	testing.expect_value(t, init(&f, invalid), Error.Invalid)
	if !testing.expect_value(t, init(&f, config), Error.None) {return}
	defer destroy(&f)
	path := work_path(t, "media/link.mkv")
	if !testing.expect(t, os.exists(path)) {return}
	src := source(&f)
	_, probe_err := src.probe(src.ctx, path, {}, nil)
	testing.expect_value(t, probe_err, mp.Error.None)
	stream, err := src.open(src.ctx, path, INFO, 0, nil)
	if !testing.expect_value(t, err, mp.Error.None) {return}
	stream.close(stream.ctx)
	for bad in ([]string{"", "clip.mkv", "/bad\x00.mkv", "/bad\xff.mkv", "//host/clip.mkv", "/http://host/clip.mkv"}) {
		_, bad_probe := src.probe(src.ctx, bad, {}, nil)
		_, open_err := src.open(src.ctx, bad, INFO, 0, nil)
		testing.expect_value(t, bad_probe, mp.Error.Path)
		testing.expect_value(t, open_err, mp.Error.Path)
	}
	testing.expect_value(t, primary.probes, 1)
	testing.expect_value(t, primary.opens, 1)
}
