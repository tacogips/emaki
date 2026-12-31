#+test
package typeset

// Bounds, PNG validation and the publication machine. Pure tests: no compiler.

import "core:testing"

// ---------------------------------------------------------------------------
// Bounds helpers (the Lean oracle compares the same procedures in oracle_test)

@(test)
fits_and_mul_never_wrap :: proc(t: ^testing.T) {
	MAX := max(u64)
	testing.expect(t, fits(0, 100, 100))
	testing.expect(t, !fits(0, 100, 101))
	testing.expect(t, !fits(101, 100, 0))
	testing.expect(t, fits(MAX, MAX, 0))
	testing.expect(t, !fits(MAX, MAX, 1))
	testing.expect(t, fits(0, MAX, MAX))
	testing.expect(t, !fits(1, MAX, MAX))
	p, ok := mul_capped(4000, 4000, MAX_PIXELS)
	testing.expect(t, ok && p == 16_000_000)
	_, ok = mul_capped(4000, 4001, MAX_PIXELS)
	testing.expect(t, !ok)
	_, ok = mul_capped(MAX, 2, MAX)
	testing.expect(t, !ok)
	_, ok = mul_capped(MAX, 1, MAX)
	testing.expect(t, ok)
	_, ok = mul_capped(0, MAX, 0)
	testing.expect(t, ok)
}

@(test)
page_and_scale_limits_are_exact :: proc(t: ^testing.T) {
	px, ok := scale_px(4096)
	testing.expect(t, ok && px == 8192)
	_, ok = scale_px(4097)
	testing.expect(t, !ok)
	_, ok = scale_px(max(u64))
	testing.expect(t, !ok)
	testing.expect(t, dims_ok(1, 1) && dims_ok(8192, 8192))
	testing.expect(t, !dims_ok(0, 1) && !dims_ok(1, 0) && !dims_ok(8193, 1) && !dims_ok(1, 8193))
	// the decode buffer: 63,995,904 samples fit, one more row does not
	n, rok := raw_size(8192, 1953, 4)
	testing.expect(t, rok && n == 8192 * 4 * 1953 + 1953)
	_, rok = raw_size(8192, 1954, 4)
	testing.expect(t, !rok)
	_, rok = raw_size(1, 1, 0)
	testing.expect(t, !rok)
	_, rok = raw_size(1, 1, 5)
	testing.expect(t, !rok)
	_, rok = raw_size(0, 5, 4)
	testing.expect(t, !rok)
	testing.expect(t, alloc_admit(0, MAX_PROVIDER_ALLOC))
	testing.expect(t, !alloc_admit(0, MAX_PROVIDER_ALLOC + 1))
	testing.expect(t, alloc_admit(MAX_PROVIDER_ALLOC - 1, 1))
	testing.expect(t, !alloc_admit(MAX_PROVIDER_ALLOC, 1))
	testing.expect(t, !alloc_admit(max(u64), 1))
	testing.expect(t, axis_matches(true, 480, 960) && !axis_matches(true, 480, 961) && !axis_matches(true, 480, 959))
	testing.expect(t, axis_matches(false, 96, 192) && axis_matches(false, 96, 194))
	testing.expect(t, !axis_matches(false, 96, 195) && !axis_matches(false, 96, 0))
	testing.expect(t, !axis_matches(true, 4097, 8194))
	testing.expect(t, !use_fixed_height(3000, 60) && use_fixed_height(3001, 0) && use_fixed_height(0, 61))
}

@(test)
page_set_admission_is_atomic_per_page :: proc(t: ^testing.T) {
	tot := Totals{}
	ok: bool
	for i in 0 ..< 32 {
		tot, ok = admit_page(tot, 10, 10, 100)
		testing.expectf(t, ok, "page %d", i + 1)
	}
	before := tot
	tot, ok = admit_page(tot, 10, 10, 100)
	testing.expect(t, !ok && tot == before, "the 33rd page is refused and changes nothing")
	// area cap: 4000 x 4000 fills it, one more pixel does not
	tot, ok = admit_page({}, 4000, 4000, 1)
	testing.expect(t, ok && tot.pixels == MAX_PIXELS)
	before = tot
	tot, ok = admit_page(tot, 1, 1, 1)
	testing.expect(t, !ok && tot == before)
	// encoded length cap
	tot, ok = admit_page({}, 1, 1, MAX_PNG_TOTAL)
	testing.expect(t, ok)
	before = tot
	tot, ok = admit_page(tot, 1, 1, 1)
	testing.expect(t, !ok && tot == before)
	_, ok = admit_page({}, 1, 1, MAX_PNG_TOTAL + 1)
	testing.expect(t, !ok)
	_, ok = admit_page({}, 1, 1, 0)
	testing.expect(t, !ok)
	_, ok = admit_page({}, 8193, 1, 1)
	testing.expect(t, !ok)
	// machine maxima never wrap
	_, ok = admit_page(Totals{pages = 0, pixels = max(u64), bytes = max(u64)}, 1, 1, 1)
	testing.expect(t, !ok)
	_, ok = admit_page(Totals{pages = max(u64), pixels = 0, bytes = 0}, 1, 1, 1)
	testing.expect(t, !ok)
}

// ---------------------------------------------------------------------------
// PNG construction helpers

Png_Opts :: struct {
	w, h:        u32,
	ctype:       u8,
	depth:       u8,
	interlace:   u8,
	split:       bool, // two IDAT chunks
	bad_adler:   bool,
	bad_deflate: bool,
	gap_chunk:   bool, // a text chunk between two IDAT chunks
	no_iend:     bool,
	trailing:    bool,
}

put_be32 :: proc(out: ^[dynamic]u8, v: u32) {
	append(out, u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v))
}

put_chunk :: proc(out: ^[dynamic]u8, typ: string, data: []u8) {
	table := crc_table()
	put_be32(out, u32(len(data)))
	start := len(out)
	append_string(out, typ)
	append(out, ..data)
	put_be32(out, crc32(&table, out[start:]))
}

// zlib with stored deflate blocks.
zlib_stored :: proc(raw: []u8, o: Png_Opts) -> [dynamic]u8 {
	z: [dynamic]u8
	append(&z, 0x78, 0x01)
	off := 0
	for {
		n := min(len(raw) - off, 65535)
		last := off + n == len(raw)
		append(&z, u8(1) if last else u8(0), u8(n), u8(n >> 8), u8(~n), u8((~n) >> 8))
		if o.bad_deflate {
			z[len(z) - 2] ~= 0xFF
		}
		append(&z, ..raw[off:off + n])
		off += n
		if last {
			break
		}
	}
	a := adler32(raw)
	if o.bad_adler {
		a ~= 1
	}
	put_be32(&z, a)
	return z
}

make_png :: proc(raw: []u8, o: Png_Opts) -> [dynamic]u8 {
	out: [dynamic]u8
	append(&out, 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A)
	hdr: [dynamic]u8
	defer delete(hdr)
	put_be32(&hdr, o.w)
	put_be32(&hdr, o.h)
	append(&hdr, o.depth if o.depth != 0 else 8, o.ctype, 0, 0, o.interlace)
	put_chunk(&out, "IHDR", hdr[:])
	z := zlib_stored(raw, o)
	defer delete(z)
	if o.split || o.gap_chunk {
		half := len(z) / 2
		put_chunk(&out, "IDAT", z[:half])
		if o.gap_chunk {
			put_chunk(&out, "tEXt", []u8{'a', 0, 'b'})
		}
		put_chunk(&out, "IDAT", z[half:])
	} else {
		put_chunk(&out, "IDAT", z[:])
	}
	if !o.no_iend {
		put_chunk(&out, "IEND", nil)
	}
	if o.trailing {
		append(&out, 0)
	}
	return out
}

GRAY_RAW := [?]u8{
	0, 10, 20, 30, 40,
	1, 5, 5, 5, 5,
	2, 1, 1, 1, 1,
	3, 0, 0, 0, 0,
	4, 1, 1, 1, 1,
}

@(test)
png_filters_decode_to_the_independent_expectation :: proc(t: ^testing.T) {
	png := make_png(GRAY_RAW[:], Png_Opts{w = 4, h = 5, ctype = 0})
	defer delete(png)
	info, rgba, err := png_rgba(png[:], context.allocator)
	defer delete(rgba)
	testing.expect_value(t, err, Png_Error.None)
	testing.expect_value(t, info.width, u32(4))
	testing.expect_value(t, info.height, u32(5))
	// expectation computed by hand for None, Sub, Up, Average and Paeth rows
	want := [5][4]u8{{10, 20, 30, 40}, {5, 10, 15, 20}, {6, 11, 16, 21}, {3, 7, 11, 16}, {4, 8, 12, 17}}
	for y in 0 ..< 5 {
		for x in 0 ..< 4 {
			px := rgba[(y * 4 + x) * 4:][:4]
			testing.expect_value(t, px[0], want[y][x])
			testing.expect_value(t, px[1], want[y][x])
			testing.expect_value(t, px[2], want[y][x])
			testing.expect_value(t, px[3], u8(255))
		}
	}
	// the same image split over two IDAT chunks is the same image
	split := make_png(GRAY_RAW[:], Png_Opts{w = 4, h = 5, ctype = 0, split = true})
	defer delete(split)
	_, rgba2, err2 := png_rgba(split[:], context.allocator)
	defer delete(rgba2)
	testing.expect_value(t, err2, Png_Error.None)
	testing.expect(t, string(rgba) == string(rgba2))
}

@(test)
png_rgba_and_alpha_formats_decode :: proc(t: ^testing.T) {
	rgba_raw := []u8{0, 1, 2, 3, 4, 5, 6, 7, 8}
	png := make_png(rgba_raw, Png_Opts{w = 2, h = 1, ctype = 6})
	defer delete(png)
	_, px, err := png_rgba(png[:], context.allocator)
	defer delete(px)
	testing.expect_value(t, err, Png_Error.None)
	want_rgba := []u8{1, 2, 3, 4, 5, 6, 7, 8}
	testing.expect(t, string(px) == string(want_rgba))
	rgb := make_png([]u8{0, 9, 8, 7}, Png_Opts{w = 1, h = 1, ctype = 2})
	defer delete(rgb)
	_, px2, err2 := png_rgba(rgb[:], context.allocator)
	defer delete(px2)
	testing.expect_value(t, err2, Png_Error.None)
	want_rgb := []u8{9, 8, 7, 255}
	testing.expect(t, string(px2) == string(want_rgb))
}

@(test)
png_violations_are_refused_with_their_cause :: proc(t: ^testing.T) {
	good := make_png(GRAY_RAW[:], Png_Opts{w = 4, h = 5, ctype = 0})
	defer delete(good)
	check(t, "good", good[:], .None)
	check(t, "empty", nil, .Truncated)
	check(t, "signature only", good[:8], .Truncated)
	check(t, "signature only plus byte", good[:9], .Truncated)
	sig := clone_bytes(good[:])
	defer delete(sig)
	sig[1] = 'X'
	check(t, "bad signature", sig, .Bad_Signature)
	for cut in ([]int{12, 33, 40, len(good) / 2, len(good) - 13, len(good) - 1}) {
		check(t, "truncated", good[:cut], .Truncated)
	}
	crc := clone_bytes(good[:])
	defer delete(crc)
	crc[len(crc) - 12 - 20] ~= 0x01 // inside the IDAT payload
	check(t, "bad crc", crc, .Bad_CRC)
	trail := make_png(GRAY_RAW[:], Png_Opts{w = 4, h = 5, ctype = 0, trailing = true})
	defer delete(trail)
	check(t, "trailing", trail[:], .Trailing)
	no_end := make_png(GRAY_RAW[:], Png_Opts{w = 4, h = 5, ctype = 0, no_iend = true})
	defer delete(no_end)
	check(t, "missing IEND", no_end[:], .Truncated)
	gap := make_png(GRAY_RAW[:], Png_Opts{w = 4, h = 5, ctype = 0, gap_chunk = true})
	defer delete(gap)
	check(t, "idat gap", gap[:], .Bad_Chunk)
	adler := make_png(GRAY_RAW[:], Png_Opts{w = 4, h = 5, ctype = 0, bad_adler = true})
	defer delete(adler)
	check(t, "adler", adler[:], .Bad_Checksum)
	deflate := make_png(GRAY_RAW[:], Png_Opts{w = 4, h = 5, ctype = 0, bad_deflate = true})
	defer delete(deflate)
	check(t, "stored length", deflate[:], .Bad_Stream)
	zero := make_png(GRAY_RAW[:], Png_Opts{w = 0, h = 5, ctype = 0})
	defer delete(zero)
	check(t, "zero width", zero[:], .Limit)
	wide := make_png(GRAY_RAW[:], Png_Opts{w = 8193, h = 1, ctype = 0})
	defer delete(wide)
	check(t, "over dimension", wide[:], .Limit)
	deep := make_png(GRAY_RAW[:], Png_Opts{w = 4, h = 5, ctype = 0, depth = 16})
	defer delete(deep)
	check(t, "depth 16 with 8 bit sized data", deep[:], .Bad_Stream)
	shallow := make_png(GRAY_RAW[:], Png_Opts{w = 4, h = 5, ctype = 0, depth = 3})
	defer delete(shallow)
	check(t, "depth 3", shallow[:], .Unsupported)
	wide_index := make_png(GRAY_RAW[:], Png_Opts{w = 4, h = 5, ctype = 3, depth = 16})
	defer delete(wide_index)
	check(t, "16 bit palette", wide_index[:], .Unsupported)
	lace := make_png(GRAY_RAW[:], Png_Opts{w = 4, h = 5, ctype = 0, interlace = 1})
	defer delete(lace)
	check(t, "interlace", lace[:], .Unsupported)
	pal := make_png(GRAY_RAW[:], Png_Opts{w = 4, h = 5, ctype = 3})
	defer delete(pal)
	check(t, "palette without PLTE", pal[:], .Bad_Chunk)
	// data length against the header: one row short, one byte long
	short := make_png(GRAY_RAW[:20], Png_Opts{w = 4, h = 5, ctype = 0})
	defer delete(short)
	check(t, "short data", short[:], .Bad_Stream)
	long_raw := make([]u8, 26)
	defer delete(long_raw)
	copy(long_raw, GRAY_RAW[:])
	long := make_png(long_raw, Png_Opts{w = 4, h = 5, ctype = 0})
	defer delete(long)
	check(t, "long data", long[:], .Bad_Stream)
	bad_filter := clone_bytes(GRAY_RAW[:])
	defer delete(bad_filter)
	bad_filter[5] = 5
	filt := make_png(bad_filter, Png_Opts{w = 4, h = 5, ctype = 0})
	defer delete(filt)
	check(t, "filter 5", filt[:], .Bad_Filter)
}

check :: proc(t: ^testing.T, name: string, data: []u8, want: Png_Error, loc := #caller_location) {
	_, err := png_validate(data, context.allocator)
	testing.expectf(t, err == want, "%s: got %v want %v", name, err, want, loc = loc)
}

clone_bytes :: proc(b: []u8) -> []u8 {
	out := make([]u8, len(b))
	copy(out, b)
	return out
}

@(test)
inflate_decodes_a_fixed_huffman_stream_and_checks_the_trailer :: proc(t: ^testing.T) {
	// literal 'a' then a length 9 distance 1 match, derived by hand from RFC 1951
	z := []u8{0x78, 0x9C, 0x4B, 0x84, 0x03, 0x00, 0x14, 0xE1, 0x03, 0xCB}
	out: [10]u8
	testing.expect_value(t, inflate_zlib(z, out[:]), Png_Error.None)
	testing.expect(t, string(out[:]) == "aaaaaaaaaa")
	bad := clone_bytes(z)
	defer delete(bad)
	bad[9] ~= 1
	testing.expect_value(t, inflate_zlib(bad, out[:]), Png_Error.Bad_Checksum)
	short_out: [9]u8
	testing.expect_value(t, inflate_zlib(z, short_out[:]), Png_Error.Bad_Stream)
	long_out: [11]u8
	testing.expect_value(t, inflate_zlib(z, long_out[:]), Png_Error.Bad_Stream)
	testing.expect_value(t, inflate_zlib(z[:9], out[:]), Png_Error.Truncated)
	hdr := clone_bytes(z)
	defer delete(hdr)
	hdr[1] = 0x9D
	testing.expect_value(t, inflate_zlib(hdr, out[:]), Png_Error.Bad_Stream)
}

@(test)
png_decode_fails_cleanly_under_allocation_failure :: proc(t: ^testing.T) {
	png := make_png(GRAY_RAW[:], Png_Opts{w = 4, h = 5, ctype = 0})
	defer delete(png)
	refused := 0
	for at in 0 ..< 6 {
		b: Budget
		budget_init(&b, context.allocator)
		b.fail_at = at
		b.fail_count = 1
		_, err := png_validate(png[:], budget_allocator(&b))
		if err == .Oom {
			refused += 1
		} else {
			testing.expect_value(t, err, Png_Error.None)
		}
		testing.expect_value(t, b.live, 0)
	}
	testing.expect(t, refused >= 2)
}

// ---------------------------------------------------------------------------
// The publication machine

@(test)
a_complete_flight_publishes_once :: proc(t: ^testing.T) {
	s := Flight{}
	for a in ([]Action {
			{op = .Prepare, ok = true}, {op = .Launch, ok = true}, {op = .Exit, ok = true},
			{op = .Page, ok = true, w = 10, h = 10, n = 100}, {op = .Page, ok = true, w = 10, h = 10, n = 100},
			{op = .Validate, ok = true, n = 2}, {op = .Cleanup, ok = true}, {op = .Publish},
		}) {
		next, ok := flight_step(s, a)
		testing.expectf(t, ok, "%v", a.op)
		s = next
	}
	testing.expect(t, s.published && s.phase == .Published && s.verdict == .Pages)
	testing.expect_value(t, s.totals.pages, u64(2))
	testing.expect_value(t, s.launches, 1)
	testing.expect_value(t, s.reaps, 1)
	_, again := flight_step(s, Action{op = .Publish})
	testing.expect(t, !again, "a second publication is refused")
}

@(test)
no_path_publishes_early_or_with_a_live_child :: proc(t: ^testing.T) {
	apply :: proc(s: Flight, ops: []Action) -> (Flight, bool) {
		cur := s
		for a in ops {
			n, ok := flight_step(cur, a)
			if !ok {
				return cur, false
			}
			cur = n
		}
		return cur, true
	}
	pre := []Action{{op = .Prepare, ok = true}, {op = .Launch, ok = true}}
	// pages cannot be recorded or published while the child runs
	_, ok := apply({}, {pre[0], pre[1], {op = .Page, ok = true, w = 1, h = 1, n = 1}})
	testing.expect(t, !ok)
	_, ok = apply({}, {pre[0], pre[1], {op = .Validate, ok = true, n = 1}})
	testing.expect(t, !ok)
	_, ok = apply({}, {pre[0], pre[1], {op = .Cleanup, ok = true}})
	testing.expect(t, !ok, "cleanup is refused while the child is owned")
	// abort requires its reap before cleanup, and cannot reap twice
	s, aok := apply({}, {pre[0], pre[1], {op = .Abort, kind = ABORT_TIMEOUT}})
	testing.expect(t, aok && s.owned && s.verdict == .Temporary)
	_, ok = apply(s, {{op = .Cleanup, ok = true}})
	testing.expect(t, !ok)
	_, ok = apply(s, {{op = .Exit, ok = true}})
	testing.expect(t, !ok, "an aborting child cannot exit")
	s, aok = apply(s, {{op = .Reap}, {op = .Cleanup, ok = true}})
	testing.expect(t, aok && !s.owned && !s.scratch && s.launches == 1 && s.reaps == 1)
	_, ok = flight_step(s, Action{op = .Reap})
	testing.expect(t, !ok, "no double reap")
	// a wait that confirmed nothing ends ownership without counting a reap
	lost, lok := apply({}, {pre[0], pre[1], {op = .Abort, kind = ABORT_WAIT_FAILED}, {op = .Reap, kind = REAP_LOST}, {op = .Cleanup, ok = true}})
	testing.expect(t, lok && !lost.owned && !lost.scratch && lost.reaps == 0 && lost.lost == 1 && lost.verdict == .Temporary)
	_, ok = flight_step(s, Action{op = .Publish})
	testing.expect(t, !ok)
	// publication is refused before cleanup and after a cleanup failure
	good := []Action {
		pre[0], pre[1], {op = .Exit, ok = true}, {op = .Page, ok = true, w = 5, h = 5, n = 5}, {op = .Validate, ok = true, n = 1},
	}
	s, aok = apply({}, good)
	testing.expect(t, aok && s.verdict == .Pages)
	_, ok = flight_step(s, Action{op = .Publish})
	testing.expect(t, !ok, "no publication before cleanup")
	s, aok = apply(s, {{op = .Cleanup, ok = false}})
	testing.expect(t, aok && s.verdict == .Temporary && s.totals.pages == 0 && s.scratch)
	_, ok = flight_step(s, Action{op = .Publish})
	testing.expect(t, !ok, "cleanup failure suppresses publication")
}

@(test)
refused_pages_and_failures_map_to_their_verdicts :: proc(t: ^testing.T) {
	run :: proc(ops: []Action) -> Flight {
		s := Flight{}
		for a in ops {
			n, ok := flight_step(s, a)
			if ok {
				s = n
			}
		}
		return s
	}
	base := []Action{{op = .Prepare, ok = true}, {op = .Launch, ok = true}, {op = .Exit, ok = true}}
	corrupt := run({base[0], base[1], base[2], {op = .Page, ok = false}, {op = .Validate, ok = true, n = 1}})
	testing.expect_value(t, corrupt.verdict, Verdict.Invalid)
	testing.expect_value(t, corrupt.totals.pages, u64(0))
	oom := run({base[0], base[1], base[2], {op = .Page, ok = false, kind = 1}, {op = .Validate, ok = true, n = 1}})
	testing.expect_value(t, oom.verdict, Verdict.Temporary)
	empty := run({base[0], base[1], base[2], {op = .Validate, ok = true, n = 1}})
	testing.expect_value(t, empty.verdict, Verdict.Invalid)
	incomplete := run({base[0], base[1], base[2], {op = .Page, ok = true, w = 1, h = 1, n = 1}, {op = .Validate, ok = false}})
	testing.expect_value(t, incomplete.verdict, Verdict.Invalid)
	testing.expect_value(t, incomplete.totals.pages, u64(0))
	over_area := run({base[0], base[1], base[2], {op = .Page, ok = true, w = 4000, h = 4000, n = 1}, {op = .Page, ok = true, w = 1, h = 1, n = 1}})
	testing.expect_value(t, over_area.verdict, Verdict.Invalid)
	testing.expect_value(t, over_area.totals.pixels, u64(0))
	exit_failed := run({base[0], base[1], {op = .Exit, ok = false}})
	testing.expect_value(t, exit_failed.verdict, Verdict.Worker_Failed)
	signaled := run({base[0], base[1], {op = .Exit, ok = false, kind = 1}})
	testing.expect_value(t, signaled.verdict, Verdict.Temporary)
	cancelled := run({base[0], base[1], {op = .Abort, kind = ABORT_CANCEL}, {op = .Reap}})
	testing.expect_value(t, cancelled.verdict, Verdict.Cancelled)
	launch_failed := run({base[0], {op = .Launch, ok = false}})
	testing.expect_value(t, launch_failed.verdict, Verdict.Temporary)
	testing.expect_value(t, launch_failed.launches, 0)
	prepare_failed := run({{op = .Prepare, ok = false}})
	testing.expect_value(t, prepare_failed.verdict, Verdict.Temporary)
	// a transient failure is never retained: the retry starts clean and publishes
	again := run({base[0], {op = .Launch, ok = false}, {op = .Cleanup, ok = true}, {op = .Retry}})
	testing.expect(t, again.phase == .Idle && again.verdict == .None && again.attempts == 1)
}

@(test)
every_reachable_state_keeps_the_publication_invariants :: proc(t: ^testing.T) {
	actions := [?]Action {
		{op = .Prepare, ok = true},
		{op = .Prepare, ok = false},
		{op = .Launch, ok = true},
		{op = .Launch, ok = false},
		{op = .Exit, ok = true},
		{op = .Exit, ok = false},
		{op = .Exit, ok = false, kind = 1},
		{op = .Abort, kind = ABORT_TIMEOUT},
		{op = .Abort, kind = ABORT_WAIT_FAILED},
		{op = .Abort, kind = ABORT_CANCEL},
		{op = .Abort, kind = 3},
		{op = .Reap},
		{op = .Reap, kind = REAP_LOST},
		{op = .Reap, kind = 2},
		{op = .Page, ok = true, w = 100, h = 100, n = 50},
		{op = .Page, ok = false, w = 1, h = 1, n = 1},
		{op = .Page, ok = true, w = 4000, h = 4000, n = 1},
		{op = .Validate, ok = true, n = 1},
		{op = .Validate, ok = true, n = 2},
		{op = .Validate, ok = false},
		{op = .Cleanup, ok = true},
		{op = .Cleanup, ok = false},
		{op = .Publish},
		{op = .Retry},
	}
	tally: Walk
	walk(&tally, Flight{}, 9, actions[:])
	testing.expect_value(t, tally.violations, 0)
	testing.expect(t, tally.states > 1000, "the walk must reach many states")
	testing.expect(
		t,
		tally.published > 0 && tally.cancelled > 0 && tally.worker_failed > 0 && tally.invalid > 0 && tally.retried_after_temporary > 0,
	)
}

Walk :: struct {
	states, published, cancelled, retried_after_temporary, worker_failed, invalid: int,
	violations:                                                                   int,
}

walk :: proc(w: ^Walk, s: Flight, depth: int, list: []Action) {
	check_state(w, s)
	if depth == 0 {
		return
	}
	for a in list {
		n, ok := flight_step(s, a)
		if ok {
			walk(w, n, depth - 1, list)
		}
	}
}

check_state :: proc(w: ^Walk, s: Flight) {
	{
		w.states += 1
		bad := false
		bad ||= s.launches - s.reaps - s.lost != (1 if s.owned else 0)
		bad ||= s.published && !(s.phase == .Published && s.verdict == .Pages && !s.owned && !s.scratch && s.totals.pages >= 1)
		bad ||= (s.phase == .Idle || s.phase == .Prepared || s.phase == .Running || s.phase == .Aborting) && (s.totals.pages != 0 || s.published)
		bad ||= s.verdict != .Pages && s.published
		bad ||= s.totals.pages > MAX_PAGES || s.totals.pixels > MAX_PIXELS || s.totals.bytes > MAX_PNG_TOTAL
		bad ||= s.owned && s.phase != .Running && s.phase != .Aborting
		bad ||= !s.scratch && (s.phase == .Prepared || s.phase == .Running || s.phase == .Aborting || s.phase == .Exited || s.phase == .Validated || s.phase == .Reaped)
		bad ||= s.verdict == .Pages && s.phase != .Validated && s.phase != .Cleaned && s.phase != .Published
		bad ||= s.verdict == .Pages && s.total != s.totals.pages
		bad ||= s.phase == .Idle && s.verdict != .None
		if bad {
			w.violations += 1
		}
		if s.published {
			w.published += 1
		}
		#partial switch s.verdict {
		case .Cancelled:
			w.cancelled += 1
		case .Worker_Failed:
			w.worker_failed += 1
		case .Invalid:
			w.invalid += 1
		}
		if s.phase == .Idle && s.attempts > 0 {
			w.retried_after_temporary += 1
		}
	}
}
