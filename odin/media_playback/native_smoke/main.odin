package main

// Native smoke: generates synthetic clips under argv[1], decodes them through
// the AVFoundation provider and compares pixels and timestamps with a table
// declared here (never derived from decoding). Prints
// `NATIVE SMOKE OK checks=<n>` and exits nonzero on any failure.

import mp ".."
import "../../rich"
import "../avfoundation"
import "../fixture_gen"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

checks := 0
failures := 0

check :: proc(ok: bool, what: string, loc := #caller_location) {
	checks += 1
	if !ok {
		failures += 1
		fmt.eprintfln("FAIL: %s (line %d)", what, loc.line)
	} else {
		fmt.printfln("NATIVE PASS %s", what)
	}
}

// ---------------------------------------------------------------------------
// Independent colour table. Frame i has these four quadrants and marker.

PALETTE := [12][3]u8 {
	{230, 30, 30},
	{30, 200, 30},
	{30, 30, 230},
	{230, 230, 30},
	{230, 30, 230},
	{30, 230, 230},
	{240, 130, 20},
	{130, 30, 200},
	{20, 100, 100},
	{250, 250, 250},
	{20, 20, 20},
	{130, 130, 130},
}

TOLERANCE :: 48 // documented H.264 colour tolerance per channel; alpha is exact

frame_spec :: proc(i: int, pts: i64) -> fixture_gen.Frame_Spec {
	return fixture_gen.Frame_Spec {
		pts_value = pts,
		quad = {PALETTE[i % 12], PALETTE[(i + 3) % 12], PALETTE[(i + 6) % 12], PALETTE[(i + 9) % 12]},
		marker = PALETTE[(i + 5) % 12],
	}
}

// Oriented quadrant k (TL, TR, BL, BR) shows native quadrant perm[k].
PERM_R0 := [4]int{0, 1, 2, 3}
PERM_R90 := [4]int{2, 0, 3, 1}
PERM_R180 := [4]int{3, 2, 1, 0}
PERM_R270 := [4]int{1, 3, 0, 2}

make_spec :: proc(w, h: int, timescale: i32, pts: []i64, end: i64, rotation: int) -> fixture_gen.Spec {
	frames := make([]fixture_gen.Frame_Spec, len(pts))
	for p, i in pts {
		frames[i] = frame_spec(i, p)
	}
	return fixture_gen.Spec{w = w, h = h, timescale = timescale, frames = frames, end_value = end, rotation = rotation}
}

absdiff :: proc(a, b: u8) -> int {
	if a > b {
		return int(a - b)
	}
	return int(b - a)
}

near :: proc(px: [4]u8, rgb: [3]u8) -> bool {
	return absdiff(px[0], rgb[0]) <= TOLERANCE && absdiff(px[1], rgb[1]) <= TOLERANCE && absdiff(px[2], rgb[2]) <= TOLERANCE && px[3] == 255
}

sample :: proc(f: mp.Frame, x, y: int) -> [4]u8 {
	p := y * f.stride + x * 4
	return {f.bytes[p], f.bytes[p + 1], f.bytes[p + 2], f.bytes[p + 3]}
}

// frame_ok compares the four quadrant centres and the marker with frame
// `index` of the declared table.
frame_ok :: proc(f: mp.Frame, perm: [4]int, index: int) -> bool {
	spec := frame_spec(index, 0)
	w, h := int(f.w), int(f.h)
	if f.stride != w * 4 || len(f.bytes) != w * 4 * h {
		return false
	}
	pts := [4][2]int{{w / 4, h / 4}, {3 * w / 4, h / 4}, {w / 4, 3 * h / 4}, {3 * w / 4, 3 * h / 4}}
	for k in 0 ..< 4 {
		if !near(sample(f, pts[k].x, pts[k].y), spec.quad[perm[k]]) {
			return false
		}
	}
	return near(sample(f, w / 2, h / 2), spec.marker)
}

// ---------------------------------------------------------------------------
// Direct stream driving

Got :: struct {
	slot, pts: u64,
	ok:        bool,
}

Run :: struct {
	got:    [dynamic]Got,
	end:    mp.Item_Kind,
	err:    mp.Error,
	sticky: bool,
	open:   mp.Error,
}

// run_stream opens a stream at `start`, reads to the end and checks each frame
// with `want(slot) -> frame index`.
run_stream :: proc(
	src: mp.Source,
	path: string,
	info: mp.Info,
	start: u64,
	frame_of_slot: []int,
	perm: [4]int,
) -> Run {
	r: Run
	token, ce := mp.cancel_new(context.allocator)
	if ce != .None {
		r.open = ce
		return r
	}
	defer mp.cancel_free(token)
	stream, oe := src.open(src.ctx, path, info, start, token)
	r.open = oe
	if oe != .None {
		return r
	}
	for _ in 0 ..< len(frame_of_slot) + 4 {
		it := stream.next(stream.ctx, token)
		if it.kind == .Frame {
			fr := it.frame
			good := false
			if fr.slot < u64(len(frame_of_slot)) {
				good = frame_ok(fr, perm, frame_of_slot[fr.slot])
			}
			expect_pts, _ := mp.grid_ms(fr.slot, info.rate)
			append(&r.got, Got{fr.slot, fr.pts_ms, good && fr.pts_ms == expect_pts && fr.w == info.w && fr.h == info.h})
			mp.release_frame(&it.frame)
			continue
		}
		r.end = it.kind
		r.err = it.err
		break
	}
	again := stream.next(stream.ctx, token)
	r.sticky = again.kind == r.end
	stream.close(stream.ctx)
	return r
}

expect_run :: proc(name: string, r: Run, first_slot: u64, total_slots: int) {
	defer delete(r.got)
	check(r.open == .None, tag(name, ": open"))
	want := total_slots - int(first_slot)
	if want < 0 {
		want = 0
	}
	check(len(r.got) == want, tag(name, ": frame count"))
	all_ok := true
	for g, i in r.got {
		if g.slot != first_slot + u64(i) || !g.ok {
			all_ok = false
		}
	}
	check(all_ok, tag(name, ": slots, times and pixels"))
	check(r.end == .EOF && r.err == .None, tag(name, ": ends with EOF"))
	check(r.sticky, tag(name, ": EOF is sticky"))
}

tag :: proc(a, b: string) -> string {
	s, _ := strings.concatenate({a, b}, context.temp_allocator)
	return s
}

identity_map :: proc(n: int) -> []int {
	m := make([]int, n)
	for i in 0 ..< n {
		m[i] = i
	}
	return m
}

probe :: proc(src: mp.Source, path: string, out: mp.Output) -> (mp.Info, mp.Error) {
	token, ce := mp.cancel_new(context.allocator)
	if ce != .None {
		return {}, ce
	}
	defer mp.cancel_free(token)
	return src.probe(src.ctx, path, out, token)
}

rate_out :: proc(r: u32) -> mp.Output {
	return mp.Output{rate = rich.Opt(u32){true, r}}
}

write_text :: proc(path, text: string) {
	_ = os.write_entire_file_from_string(path, text)
}

join :: proc(dir, name: string) -> string {
	s, _ := strings.concatenate({dir, "/", name})
	return s
}

make_clip :: proc(path: string, spec: fixture_gen.Spec) -> bool {
	ok, why := fixture_gen.write_clip(path, spec)
	if !ok {
		fmt.eprintfln("clip %s: %s", path, why)
	}
	delete(spec.frames)
	return ok
}

// ---------------------------------------------------------------------------
// Cancellation with a barrier after reader registration

Cancel_Case :: struct {
	src:        mp.Source,
	path:       string,
	info:       mp.Info,
	token:      ^mp.Cancel,
	registered: sync.Sema,
	go:         sync.Sema,
	open_err:   mp.Error,
	result:     mp.Item_Kind,
	closed:     bool,
}

cancel_worker :: proc(data: rawptr) {
	cc := cast(^Cancel_Case)data
	stream, e := cc.src.open(cc.src.ctx, cc.path, cc.info, 0, cc.token)
	cc.open_err = e
	sync.sema_post(&cc.registered)
	if e != .None {
		return
	}
	sync.sema_wait(&cc.go)
	it := stream.next(stream.ctx, cc.token)
	cc.result = it.kind
	if it.kind == .Frame {
		mp.release_frame(&it.frame)
	}
	stream.close(stream.ctx)
	cc.closed = true
}

test_cancel_barrier :: proc(src: mp.Source, path: string, info: mp.Info) {
	token, _ := mp.cancel_new(context.allocator)
	cc := Cancel_Case {
		src   = src,
		path  = path,
		info  = info,
		token = token,
	}
	th := thread.create_and_start_with_data(&cc, cancel_worker)
	sync.sema_wait(&cc.registered) // the reader is registered once open returned
	claimed := mp.cancel_latch(token)
	check(claimed, "cancel: registered interrupt claimed")
	check(mp.service_claim(token), "cancel: interrupt serviced once")
	sync.sema_post(&cc.go)
	thread.join(th)
	thread.destroy(th)
	check(cc.open_err == .None, "cancel: open succeeded")
	check(cc.result == .Cancelled, "cancel: next reports cancellation")
	check(cc.closed, "cancel: stream closed")
	signals, releases := mp.cancel_counts(token)
	check(signals == 1 && releases == 1, "cancel: interrupt signalled and released exactly once")
	mp.cancel_free(token)

	// Cancellation latched before open still opens, then signals and closes.
	token2, _ := mp.cancel_new(context.allocator)
	mp.cancel_latch(token2)
	stream, e := src.open(src.ctx, path, info, 0, token2)
	check(e == .None, "cancel: open racing cancellation succeeds")
	if e == .None {
		it := stream.next(stream.ctx, token2)
		check(it.kind == .Cancelled, "cancel: latched token cancels the first read")
		stream.close(stream.ctx)
		s2, r2 := mp.cancel_counts(token2)
		check(s2 == 1 && r2 == 1, "cancel: latched registration signalled and released once")
	}
	mp.cancel_free(token2)
}

// ---------------------------------------------------------------------------
// Session end-to-end smoke through a real rich.Video row

session_smoke :: proc(path: string) {
	store: rich.Rich_Store
	rich.store_init(&store)
	buf: rich.Text_Buffer
	check(rich.buffer_init(&buf, "x") == .None, "session: buffer")
	id, aerr := rich.append_element(&store, &buf, .Block, rich.Video{src = path}, rich.clamp_metrics(100, 60, 60))
	check(aerr == .None && id != 0, "session: video element")

	s: mp.Session
	check(mp.session_init(&s, avfoundation.source(), mp.Output{}, context.allocator) == .None, "session: init")
	check(mp.bind(&s, &store, id) == .None, "session: bind")

	idle := false
	for _ in 0 ..< 4000 {
		mp.pump(&s)
		if mp.snapshot(&s).phase == .Idle {
			idle = true
			break
		}
		time.sleep(5 * time.Millisecond)
	}
	check(idle, "session: probe reaches Idle")
	view, found := rich.playback(&store, id)
	check(found && view.state == .Ready && view.rate == 10, "session: row Ready at 10 Hz")

	check(mp.play(&s).kind == .OK, "session: play")
	ended := false
	for _ in 0 ..< 8000 {
		mp.pump(&s)
		f, st := mp.acquire_frame(&s)
		if st.kind == .OK {
			mp.release_frame(&f)
		}
		v, _ := rich.playback(&store, id)
		if v.state == .Ended {
			ended = true
			break
		}
		time.sleep(5 * time.Millisecond)
	}
	check(ended, "session: playback reaches Ended")
	view, found = rich.playback(&store, id)
	check(found && view.last_slot == 9 && view.last_slot_exact, "session: exact last slot 9")

	mp.dispose(&s)
	joined := false
	for _ in 0 ..< 2000 {
		if mp.join_destroy(&s).kind == .OK {
			joined = true
			break
		}
		time.sleep(5 * time.Millisecond)
	}
	check(joined, "session: joined")
	rich.buffer_destroy(&buf)
	rich.store_destroy(&store)
}

// Reproducer: drive pause and play through the real session and rich row.
// The independently decoded reference and release accounting are still needed.
b_session_reproducer :: proc(path: string) {
 store: rich.Rich_Store
 rich.store_init(&store)
 buf: rich.Text_Buffer
 if rich.buffer_init(&buf, "x") != .None { return }
 id, err := rich.append_element(&store, &buf, .Block, rich.Video{src = path}, rich.clamp_metrics(100, 60, 60))
 if err != .None { rich.buffer_destroy(&buf); rich.store_destroy(&store); return }
 s: mp.Session
 if mp.session_init(&s, avfoundation.source(), rate_out(3), context.allocator) != .None { rich.buffer_destroy(&buf); rich.store_destroy(&store); return }
 if mp.bind(&s, &store, id) == .None {
  for _ in 0 ..< 4000 {
   mp.pump(&s)
   if mp.snapshot(&s).phase == .Idle { break }
   time.sleep(5 * time.Millisecond)
  }
  check(mp.play(&s).kind == .OK, "B reproducer: play")
  paused := false
  for _ in 0 ..< 8000 {
   mp.pump(&s)
   f, st := mp.acquire_frame(&s)
   if st.kind == .OK {
    slot := f.slot
    mp.release_frame(&f)
    if slot == 1 {
     paused = mp.pause(&s).kind == .OK
     check(mp.play(&s).kind == .OK, "B reproducer: resume")
     break
    }
   }
   time.sleep(5 * time.Millisecond)
  }
  check(paused, "B reproducer: reached pause")
  ended := false
  for _ in 0 ..< 8000 {
   mp.pump(&s)
   f, st := mp.acquire_frame(&s)
   if st.kind == .OK { mp.release_frame(&f) }
   v, found := rich.playback(&store, id)
   if found && v.state == .Ended { ended = true; break }
   time.sleep(5 * time.Millisecond)
  }
  check(ended, "B reproducer: reached end")
 }
 mp.dispose(&s)
 joined := false
 for _ in 0 ..< 2000 {
  if mp.join_destroy(&s).kind == .OK { joined = true; break }
  time.sleep(5 * time.Millisecond)
 }
 check(joined, "B reproducer: joined")
 if joined { rich.buffer_destroy(&buf); rich.store_destroy(&store) }
}

// ---------------------------------------------------------------------------

main :: proc() {
	if len(os.args) < 2 || len(os.args[1]) == 0 || os.args[1][0] != '/' {
		fmt.eprintln("usage: native_smoke <absolute private run directory>")
		os.exit(2)
	}
	dir := os.args[1]
	src := avfoundation.source()
	balance0 := avfoundation.native_balance()

	// Clip A: ten 10 Hz frames.
	a_path := join(dir, "a.mov")
	a_pts: [10]i64
	for i in 0 ..< 10 {
		a_pts[i] = i64(i) * 100
	}
	if !make_clip(a_path, make_spec(100, 60, 1000, a_pts[:], 1000, 0)) {
		os.exit(1)
	}
	a_info, a_err := probe(src, a_path, mp.Output{})
	check(a_err == .None, "A: probe")
	check(a_info.w == 100 && a_info.h == 60 && a_info.rate == 10, "A: size and rate")
	check(a_info.duration_ms == 1000, "A: explicit final duration 1000 ms")

	ident10 := identity_map(10)
	expect_run("A all frames", run_stream(src, a_path, a_info, 0, ident10, PERM_R0), 0, 10)
	for s in ([?]u64{5, 6, 9}) {
		expect_run(fmt.tprintf("A seek %d", s), run_stream(src, a_path, a_info, s, ident10, PERM_R0), s, 10)
	}
	past := run_stream(src, a_path, a_info, 12, ident10, PERM_R0)
	check(past.open == .None && len(past.got) == 0 && past.end == .EOF && past.sticky, "A: seek past end is immediate EOF")
	delete(past.got)

	// Overestimated duration: the estimate never manufactures frames.
	over := a_info
	over.duration_ms = 6000
	expect_run("A overestimated duration", run_stream(src, a_path, over, 0, ident10, PERM_R0), 0, 10)

	// Output scaling to 50x30.
	scaled_out := mp.Output {
		w = rich.Opt(u32){true, 50},
		h = rich.Opt(u32){true, 30},
	}
	s_info, s_err := probe(src, a_path, scaled_out)
	check(s_err == .None && s_info.w == 50 && s_info.h == 30, "scale: probe honours output size")
	expect_run("A scaled 50x30", run_stream(src, a_path, s_info, 0, ident10, PERM_R0), 0, 10)
	_, bad_err := probe(src, a_path, mp.Output{w = rich.Opt(u32){true, 50}})
	check(bad_err != .None, "scale: partial dimensions rejected")

	// Clip B: 3 Hz, resume at slot 1 (333 ms) through 5.
	b_path := join(dir, "b.mov")
	b_pts: [6]i64
	for i in 0 ..< 6 {
		b_pts[i] = i64(i) * 1000
	}
	if !make_clip(b_path, make_spec(100, 60, 3000, b_pts[:], 6000, 0)) {
		os.exit(1)
	}
	b_info, b_err := probe(src, b_path, rate_out(3))
	check(b_err == .None && b_info.rate == 3, "B: probe at 3 Hz")
	ident6 := identity_map(6)
	rb := run_stream(src, b_path, b_info, 1, ident6, PERM_R0)
	check(len(rb.got) == 5 && rb.got[0].slot == 1 && rb.got[0].pts == 333 && rb.got[4].slot == 5 && rb.got[4].pts == 1666, "B: resume at 333 ms through slot 5")
	expect_run("B resume 1", rb, 1, 6)
	b_session_reproducer(b_path)

	// VFR clips mapped onto the 10 Hz grid.
	v1_path := join(dir, "v1.mov")
	v1_pts := [3]i64{0, 140, 900}
	if !make_clip(v1_path, make_spec(100, 60, 1000, v1_pts[:], 1000, 0)) {
		os.exit(1)
	}
	v1_info, v1_err := probe(src, v1_path, rate_out(10))
	check(v1_err == .None, "VFR1: probe")
	v1_map := []int{0, 0, 1, 1, 1, 1, 1, 1, 1, 2} // A,A,B at 0,100,200 ...
	expect_run("VFR [0,140,900]", run_stream(src, v1_path, v1_info, 0, v1_map, PERM_R0), 0, 10)
	// Seek to slot 1 (100 ms) lands inside A's hold: it still shows A, then B from slot 2, i.e.
	// exactly the tail of the sequential decode (tests.rs VFR seek).
	expect_run("VFR [0,140,900] seek 1", run_stream(src, v1_path, v1_info, 1, v1_map, PERM_R0), 1, 10)

	v2_path := join(dir, "v2.mov")
	v2_pts := [3]i64{0, 100, 900}
	if !make_clip(v2_path, make_spec(100, 60, 1000, v2_pts[:], 1000, 0)) {
		os.exit(1)
	}
	v2_info, v2_err := probe(src, v2_path, rate_out(10))
	check(v2_err == .None, "VFR2: probe")
	v2_map := []int{0, 1, 1, 1, 1, 1, 1, 1, 1, 2} // B held through 800 ms
	expect_run("VFR [0,100,900]", run_stream(src, v2_path, v2_info, 0, v2_map, PERM_R0), 0, 10)
	expect_run("VFR [0,100,900] seek 5", run_stream(src, v2_path, v2_info, 5, v2_map, PERM_R0), 5, 10)

	// Rotation: preferredTransform of 90 degrees swaps the oriented size.
	for rot in ([?]int{90, 180, 270}) {
		r_path := join(dir, fmt.tprintf("rot%d.mov", rot))
		r_pts := [4]i64{0, 100, 200, 300}
		if !make_clip(r_path, make_spec(100, 60, 1000, r_pts[:], 400, rot)) {
			os.exit(1)
		}
		r_info, r_err := probe(src, r_path, rate_out(10))
		check(r_err == .None, "rotation: probe")
		perm := PERM_R90
		want_w, want_h := u32(60), u32(100)
		if rot == 180 {
			perm = PERM_R180
			want_w, want_h = 100, 60
		} else if rot == 270 {
			perm = PERM_R270
		}
		check(r_info.w == want_w && r_info.h == want_h, "rotation: oriented size")
		expect_run(fmt.tprintf("rotation %d", rot), run_stream(src, r_path, r_info, 0, identity_map(4), perm), 0, 4)
	}

	// Padded rows: 90 pixels per row is not a multiple of the buffer alignment.
	p_path := join(dir, "padded.mov")
	p_pts := [3]i64{0, 100, 200}
	if !make_clip(p_path, make_spec(90, 60, 1000, p_pts[:], 300, 0)) {
		os.exit(1)
	}
	p_info, p_err := probe(src, p_path, rate_out(10))
	check(p_err == .None && p_info.w == 90, "padded: probe")
	expect_run("padded rows", run_stream(src, p_path, p_info, 0, identity_map(3), PERM_R0), 0, 3)

	// Missing, corrupt and URL inputs.
	_, missing_err := probe(src, join(dir, "missing.mov"), mp.Output{})
	check(missing_err != .None, "missing file is rejected")
	bad_path := join(dir, "corrupt.mov")
	write_text(bad_path, "this is not a movie file")
	_, corrupt_err := probe(src, bad_path, mp.Output{})
	check(corrupt_err != .None, "corrupt file is rejected")
	_, url1 := probe(src, "http://example.invalid/a.mov", mp.Output{})
	_, url2 := probe(src, "file:///tmp/a.mov", mp.Output{})
	_, url3 := probe(src, "relative.mov", mp.Output{})
	check(url1 == .Path && url2 == .Path && url3 == .Path, "URLs and relative paths are rejected")
	utoken, _ := mp.cancel_new(context.allocator)
	_, open_url := src.open(src.ctx, "http://example.invalid/a.mov", a_info, 0, utoken)
	check(open_url == .Path, "open rejects URLs")
	mp.cancel_free(utoken)

	// Real cancellation, then fresh playback.
	test_cancel_barrier(src, a_path, a_info)
	expect_run("fresh playback after cancel", run_stream(src, a_path, a_info, 0, ident10, PERM_R0), 0, 10)

	// End-to-end through the session and a real rich.Video row.
	session_smoke(a_path)
	tail_smoke(a_path)
	audio_tail_smoke(dir)

	check(avfoundation.native_balance() == balance0, "native handles balanced after all streams closed")

	if failures > 0 {
		fmt.eprintfln("NATIVE SMOKE FAILED failures=%d checks=%d", failures, checks)
		os.exit(1)
	}
	fmt.printfln("NATIVE SMOKE OK checks=%d", checks)
}
