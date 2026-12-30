#+test
package media_playback

// Compares every tagged row printed by proofs/Oracle.lean with the production
// procedures and with odin/rich. The path comes from MEDIA_PLAYBACK_VECTORS, set
// by the check.py harness (and its stale control), which generates the oracle
// rows. When the variable is set, an unreadable file, duplicate ID, unexpected
// tag, count mismatch or any disagreement fails: nothing is skipped. A
// standalone `odin test` without the harness has no oracle file to compare
// against, so it records a skipped note and passes; check.py always sets the
// variable, so the vector gate there is unchanged.

import "core:c"
import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:testing"
import "../rich"

foreign import vec_libc "system:System"

@(default_calling_convention = "c")
foreign vec_libc {
	@(link_name = "getenv")
	vec_getenv :: proc(name: cstring) -> cstring ---
	@(link_name = "open")
	vec_open :: proc(path: cstring, flags: c.int, #c_vararg args: ..any) -> c.int ---
	@(link_name = "read")
	vec_read :: proc(fd: c.int, buf: rawptr, n: c.size_t) -> c.ssize_t ---
	@(link_name = "write")
	vec_write :: proc(fd: c.int, buf: rawptr, n: c.size_t) -> c.ssize_t ---
	@(link_name = "close")
	vec_close :: proc(fd: c.int) -> c.int ---
}

@(private = "file")
VECTOR_OPS :: [?]string{"grid", "posms", "next", "est", "seek", "layout", "nlayout", "dec", "init", "wake", "look", "drop"}

@(private = "file")
read_vectors :: proc(path: string) -> (data: []u8, ok: bool) {
	cpath := strings.clone_to_cstring(path, context.temp_allocator)
	fd := vec_open(cpath, 0)
	if fd < 0 {
		return nil, false
	}
	defer vec_close(fd)
	buf := make([dynamic]u8, 0, 1 << 16)
	chunk: [4096]u8
	for {
		n := vec_read(fd, &chunk[0], len(chunk))
		if n < 0 {
			delete(buf)
			return nil, false
		}
		if n == 0 {
			break
		}
		append(&buf, ..chunk[:int(n)])
	}
	return buf[:], true
}

@(private = "file")
num :: proc(s: string) -> (v: u64, ok: bool) {
	return strconv.parse_u64(s, 10)
}

@(private = "file")
dec_name :: proc(d: Decision) -> string {
	switch d {
	case .Wait:
		return "wait"
	case .Show:
		return "show"
	case .Lookahead:
		return "look"
	}
	return "?"
}

@(private = "file")
vector_request :: proc(rate: u32, pin: bool) -> Request {
	return Request {
		start_slot = 0,
		estimated_end = 1 << 40,
		playing = true,
		pin_first = pin,
		info = Info{w = 1, h = 1, rate = rate, duration_ms = 1 << 40},
	}
}

// Drives the reducer to the first Read.
@(private = "file")
open_drive :: proc(d: ^Drive) {
	advance(d, Input{kind = .Start})
	advance(d, Input{kind = .Opened})
}

@(private = "file")
eval_row :: proc(op: string, in_: []string, out: []string) -> (actual: string, ok: bool) {
	switch op {
	case "grid":
		s := num(in_[0]) or_return
		r := num(in_[1]) or_return
		v, err := grid_ms(s, u32(r))
		if err != .None {
			return "error", true
		}
		return fmt.tprintf("%d", v), true
	case "posms":
		s := num(in_[0]) or_return
		r := num(in_[1]) or_return
		p: rich.Media_Playback
		rich.playback_init(&p)
		defer rich.playback_destroy(&p)
		rich.loaded(&p, 0, u32(r))
		rich.presented(&p, s)
		a := rich.position_ms(&p)
		b := position_ms_of(s, u32(r))
		if a != b {
			return fmt.tprintf("rich=%d own=%d", a, b), true
		}
		return fmt.tprintf("%d", a), true
	case "next":
		s := num(in_[0]) or_return
		v, err := next_slot(s)
		if err != .None {
			return "none", true
		}
		return fmt.tprintf("%d", v), true
	case "est":
		d := num(in_[0]) or_return
		r := num(in_[1]) or_return
		p: rich.Media_Playback
		rich.playback_init(&p)
		defer rich.playback_destroy(&p)
		rich.loaded(&p, d, u32(r))
		a := rich.playback_view(&p).last_slot
		b := estimate_last_slot(d, u32(r))
		if a != b {
			return fmt.tprintf("rich=%d own=%d", a, b), true
		}
		return fmt.tprintf("%d", a), true
	case "seek":
		d := num(in_[0]) or_return
		r := num(in_[1]) or_return
		t := num(in_[2]) or_return
		p: rich.Media_Playback
		rich.playback_init(&p)
		defer rich.playback_destroy(&p)
		rich.loaded(&p, d, u32(r))
		a := rich.seek(&p, t)
		b := seek_slot(t, u32(r), estimate_last_slot(d, u32(r)))
		if a != b {
			return fmt.tprintf("rich=%d own=%d", a, b), true
		}
		return fmt.tprintf("%d", a), true
	case "layout":
		w := num(in_[0]) or_return
		h := num(in_[1]) or_return
		row, bytes, err := layout(u32(w), u32(h))
		switch err {
		case .None:
			return fmt.tprintf("ok %d %d", row, bytes), true
		case .Metadata:
			return "metadata", true
		case .Overflow:
			return "overflow", true
		case .Path, .Unsupported, .Probe, .Open, .Decode, .Truncated, .Discontinuity, .Allocation, .Protocol, .Cancelled, .No_Frames, .Invalid_Element, .Missing_FFmpeg, .Missing_FFprobe:
			return "other", true
		}
	case "nlayout":
		w := num(in_[0]) or_return
		h := num(in_[1]) or_return
		st := num(in_[2]) or_return
		acc := num(in_[3]) or_return
		err := native_layout(w, h, st, acc)
		switch err {
		case .None:
			return "ok", true
		case .Metadata:
			return "metadata", true
		case .Truncated:
			return "truncated", true
		case .Path, .Unsupported, .Probe, .Open, .Decode, .Discontinuity, .Overflow, .Allocation, .Protocol, .Cancelled, .No_Frames, .Invalid_Element, .Missing_FFmpeg, .Missing_FFprobe:
			return "other", true
		}
	case "dec":
		e := num(in_[0]) or_return
		p := num(in_[1]) or_return
		o := num(in_[2]) or_return
		res := num(in_[3]) or_return
		pin := num(in_[4]) or_return
		return dec_name(present_decision(e, p, o, res, pin == 1)), true
	case "init":
		r := num(in_[0]) or_return
		e := num(in_[1]) or_return
		pin := num(in_[2]) or_return
		d := drive_init(vector_request(u32(r), pin == 1))
		open_drive(&d)
		a := advance(&d, Input{kind = .Item, item = .Frame, slot = 0, pts_ms = 0, elapsed_ms = e})
		if a.kind == .Show {
			return "show", true
		}
		if a.kind == .Read && d.mode == .Lookahead {
			return "look", true
		}
		return fmt.tprintf("action=%v", a.kind), true
	case "wake":
		r := num(in_[0]) or_return
		e1 := num(in_[1]) or_return
		e2 := num(in_[2]) or_return
		d := drive_init(vector_request(u32(r), true))
		open_drive(&d)
		advance(&d, Input{kind = .Item, item = .Frame, slot = 0, pts_ms = 0, elapsed_ms = 0})
		advance(&d, Input{kind = .Ack, accepted = true})
		pts, _ := grid_ms(1, u32(r))
		w := advance(&d, Input{kind = .Item, item = .Frame, slot = 1, pts_ms = pts, elapsed_ms = e1})
		if w.kind != .Wait {
			return fmt.tprintf("prior=%v", w.kind), true
		}
		a := advance(&d, Input{kind = .Wake, elapsed_ms = e2})
		if a.kind == .Wait {
			return "wait", true
		}
		if a.kind == .Show {
			return "show", true
		}
		return fmt.tprintf("action=%v", a.kind), true
	case "look":
		valid := in_[1] == "1"
		d := drive_init(vector_request(10, false))
		open_drive(&d)
		first := advance(&d, Input{kind = .Item, item = .Frame, slot = 0, pts_ms = 0, elapsed_ms = 500})
		if first.kind != .Read || d.mode != .Lookahead {
			return fmt.tprintf("prior=%v", first.kind), true
		}
		in2 := Input {
			kind       = .Item,
			elapsed_ms = 500,
		}
		switch in_[0] {
		case "frame":
			in2.item = .Frame
			if valid {
				in2.slot, in2.pts_ms = 1, 100
			} else {
				in2.slot, in2.pts_ms = 0, 0 // duplicate slot: a discontinuity
			}
		case "eof":
			in2.item = .EOF
		case "failure":
			in2.item = .Failure
			in2.err = .Decode
		case:
			return "badkind", true
		}
		a := advance(&d, in2)
		if a.kind == .Release {
			return "release", true
		}
		if a.kind == .Show {
			return "show", true
		}
		return fmt.tprintf("action=%v", a.kind), true
	case "drop":
		valid := in_[1] == "1"
		kind: Item_Kind
		switch in_[0] {
		case "frame":
			kind = .Frame
		case "eof":
			kind = .EOF
		case "failure":
			kind = .Failure
		case:
			return "badkind", true
		}
		return "1" if drop_if_newer(kind, valid) else "0", true
	}
	return "", false
}

// The test runner captures stdout, so the evidence goes to MEDIA_PLAYBACK_VECTORS_REPORT.
@(private = "file")
vec_report: strings.Builder

@(private = "file")
vec_note :: proc(format: string, args: ..any) {
	fmt.sbprintfln(&vec_report, format, ..args)
}

@(private = "file")
vec_flush :: proc() {
	path := string(vec_getenv("MEDIA_PLAYBACK_VECTORS_REPORT"))
	if len(path) == 0 {
		return
	}
	cpath := strings.clone_to_cstring(path, context.temp_allocator)
	fd := vec_open(cpath, 0x1 | 0x200 | 0x400, c.int(0o644)) // O_WRONLY | O_CREAT | O_TRUNC
	if fd < 0 {
		return
	}
	text := strings.to_string(vec_report)
	if len(text) > 0 {
		vec_write(fd, raw_data(text), c.size_t(len(text)))
	}
	vec_close(fd)
}

@(test)
test_lean_vectors :: proc(t: ^testing.T) {
	vec_report = strings.builder_make(context.temp_allocator)
	defer vec_flush()
	path := string(vec_getenv("MEDIA_PLAYBACK_VECTORS"))
	if len(path) == 0 {
		vec_note("VECTORS SKIPPED MEDIA_PLAYBACK_VECTORS is not set")
		return
	}
	data, read_ok := read_vectors(path)
	if !read_ok {
		vec_note("VECTORS MISSING file unreadable")
		testing.expect(t, false, "vector file unreadable")
		return
	}
	defer delete(data)

	ops := VECTOR_OPS
	seen := make(map[string]bool, 1024, context.temp_allocator)
	per_op := make(map[string]int, 16, context.temp_allocator)
	header := ""
	rows := 0
	bad := 0
	for line in strings.split_lines(string(data), context.temp_allocator) {
		if len(line) == 0 {
			continue
		}
		if line[0] == '#' {
			header = line
			continue
		}
		fields := strings.split(line, " ", context.temp_allocator)
		eq := -1
		for f, i in fields {
			if f == "=" {
				eq = i
				break
			}
		}
		if len(fields) < 4 || eq < 3 {
			vec_note("VECTORS BAD ROW %q", line)
			bad += 1
			continue
		}
		id, op := fields[0], fields[1]
		known := false
		for o in ops {
			if o == op {
				known = true
			}
		}
		if !known || !strings.has_prefix(id, fmt.tprintf("%s-", op)) {
			vec_note("VECTORS UNEXPECTED TAG %q", line)
			bad += 1
			continue
		}
		if id in seen {
			vec_note("VECTORS DUPLICATE ID %s", id)
			bad += 1
			continue
		}
		seen[id] = true
		per_op[op] += 1
		rows += 1
		expected := strings.join(fields[eq + 1:], " ", context.temp_allocator)
		actual, ok := eval_row(op, fields[2:eq], fields[eq + 1:])
		if !ok {
			vec_note("VECTORS UNEVALUABLE %q", line)
			bad += 1
			continue
		}
		if actual != expected {
			vec_note("VECTORS MISMATCH %s expected=%q actual=%q", id, expected, actual)
			bad += 1
		}
	}
	// The header must announce exactly the counts that were read.
	want := strings.builder_make(context.temp_allocator)
	strings.write_string(&want, "# counts")
	for o in ops {
		fmt.sbprintf(&want, " %s=%d", o, per_op[o])
	}
	if header != strings.to_string(want) {
		vec_note("VECTORS HEADER MISMATCH want=%q have=%q", strings.to_string(want), header)
		bad += 1
	}
	for o in ops {
		if per_op[o] == 0 {
			vec_note("VECTORS MISSING OP %s", o)
			bad += 1
		}
	}
	testing.expect(t, rows >= 256, "fewer than 256 tagged vectors")
	testing.expectf(t, bad == 0, "%d vector problems", bad)
	if bad == 0 && rows >= 256 {
		vec_note("VECTORS OK rows=%d unique=%d", rows, len(seen))
	}
}
