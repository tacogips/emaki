#+test
#+build darwin
package page_images

// Directed arithmetic checks and the comparison of every Lean oracle row against the
// production procedures. These are SAMPLED checks of the implementation; the universal
// statements are the theorems in proofs/Verified.lean.

import "core:fmt"
import "core:log"
import "core:strconv"
import "core:strings"
import "core:testing"
import fx "fixtures"
import page "../page"

@(test)
test_target_admit_directed :: proc(t: ^testing.T) {
	testing.expect_value(t, target_admit(32, 24), Entry_Tag.Ok)
	testing.expect_value(t, target_bytes(32, 24), u64(3072))
	testing.expect_value(t, target_admit(0, 100000), Entry_Tag.Zero_Axis)
	testing.expect_value(t, target_admit(max(u32), 0), Entry_Tag.Zero_Axis)
	testing.expect_value(t, target_admit(16384, 1024), Entry_Tag.Ok)
	testing.expect_value(t, target_admit(16384, 1025), Entry_Tag.Overflow)
	testing.expect_value(t, target_admit(16385, 1), Entry_Tag.Overflow)
	testing.expect_value(t, target_admit(max(u32), max(u32)), Entry_Tag.Overflow)
	testing.expect_value(t, render_entry(true, false, 0, 0), Entry_Tag.Cancelled)
	testing.expect_value(t, render_entry(false, false, 0, 0), Entry_Tag.Page_Out_Of_Range)
	testing.expect_value(t, render_entry(false, true, 0, 5), Entry_Tag.Zero_Axis)
}

@(test)
test_pixel_offsets :: proc(t: ^testing.T) {
	off, ok := pixel_offset(12, 16, 11, 15)
	testing.expect(t, ok)
	testing.expect_value(t, off, u64(4 * (15 * 12 + 11)))
	testing.expect(t, off + 3 < target_bytes(12, 16))
	_, bad_x := pixel_offset(12, 16, 12, 0)
	_, bad_y := pixel_offset(12, 16, 0, 16)
	testing.expect(t, !bad_x && !bad_y)
}

@(test)
test_thumbnail_edge_directed :: proc(t: ^testing.T) {
	testing.expect_value(t, thumbnail_edge(4000, 3000, 32, 24), u64(32))
	testing.expect_value(t, thumbnail_edge(400, 100, 100, 100), u64(400))
	testing.expect_value(t, thumbnail_edge(2000, 40, 40, 40), u64(2000))
	testing.expect_value(t, thumbnail_edge(12, 16, 120, 160), u64(16))
	testing.expect_value(t, thumbnail_edge(7, 3, 2, 2), u64(5))
	testing.expect_value(t, thumbnail_edge(3000, 4000, 24, 32), u64(32))
	// swapped axes mirror the plain case
	testing.expect_value(t, thumbnail_edge(3000, 4000, 24, 32), thumbnail_edge(4000, 3000, 32, 24))
}

// Route the Lean byte oracle through the same row kernel used by render.
@(private)
unpremultiply :: proc(p, a: u32) -> u32 {
	if p > 255 || a > 255 {
		return 256
	}
	pixel := [4]u8{u8(p), 0, 0, u8(a)}
	if !page.unpremultiply_rgba8(pixel[:]) {
		return 256
	}
	return u32(pixel[0])
}

@(test)
test_unpremultiply_exhaustive :: proc(t: ^testing.T) {
	for a in u32(0) ..= 255 {
		for p in u32(0) ..= 255 {
			v := unpremultiply(p, a)
			if a == 0 {
				testing.expect(t, v == 0)
			} else {
				testing.expect(t, v <= 255)
				testing.expect(t, v == min(255, (255 * p + a / 2) / a))
			}
			if a == 255 {
				testing.expect(t, v == p)
			}
		}
	}
}

@(test)
test_word_step_directed :: proc(t: ^testing.T) {
	s, e, n, ok := word_step(7, 0, 0, 3)
	testing.expect(t, ok && s == 0 && e == 3 && n == 3)
	_, _, n2, ok2 := word_step(7, 3, -1, 3)
	testing.expect(t, !ok2 && n2 == 3) // a miss consumes nothing
	_, _, _, ok3 := word_step(7, 3, 2, 3) // before the cursor
	testing.expect(t, !ok3)
	_, _, _, ok4 := word_step(7, 0, 5, 3) // ends past the text
	testing.expect(t, !ok4)
	_, _, _, ok5 := word_step(7, 0, 0, 0) // empty word
	testing.expect(t, !ok5)
	_, _, _, ok6 := word_step(7, 8, 8, 1) // cursor past the text
	testing.expect(t, !ok6)
}

@(test)
test_refcount_decisions :: proc(t: ^testing.T) {
	_, ok := retain_decision(0)
	testing.expect(t, !ok)
	_, ok = retain_decision(max(u64))
	testing.expect(t, !ok)
	nv, ok2 := retain_decision(1)
	testing.expect(t, ok2 && nv == 2)
	_, last, ok3 := drop_decision(1)
	testing.expect(t, ok3 && last)
	_, last2, ok4 := drop_decision(2)
	testing.expect(t, ok4 && !last2)
	_, _, ok5 := drop_decision(0)
	testing.expect(t, !ok5)
	// the atomic wrappers agree
	c := u64(1)
	testing.expect(t, refs_retain(&c) && c == 2)
	testing.expect(t, !refs_drop(&c) && c == 1)
	testing.expect(t, refs_drop(&c) && c == 0)
	testing.expect(t, !refs_retain(&c) && c == 0) // never revived
	sat := max(u64)
	testing.expect(t, !refs_retain(&sat) && sat == max(u64))
}

@(test)
test_path_key_vectors :: proc(t: ^testing.T) {
	// Independent computation of the wrapping FNV-1a over bytes followed by a zero byte.
	ref :: proc(paths: []string) -> u64 {
		h := u64(14695981039346656037)
		for p in paths {
			for b in transmute([]u8)p {
				h = (h ~ u64(b)) * 1099511628211
			}
			h = (h ~ 0) * 1099511628211
		}
		return h
	}
	cases := [][]string{{}, {"a"}, {"a", "b"}, {"b", "a"}, {"a", "a"}, {"ab"}, {"a", ""}, {"猫.png", "犬.png"}}
	for c in cases {
		testing.expect_value(t, path_key(c), ref(c))
	}
	testing.expect_value(t, path_key({}), u64(0xcbf29ce484222325))
	testing.expect(t, path_key({"a", "b"}) != path_key({"b", "a"}))
	testing.expect(t, path_key({"ab"}) != path_key({"a", "b"}))
}

// ---------------------------------------------------------------------------
// Lean oracle comparison

@(private = "file")
tag_name :: proc(e: Entry_Tag) -> string {
	switch e {
	case .Ok:
		return "ok"
	case .Cancelled:
		return "cancelled"
	case .Page_Out_Of_Range:
		return "page_out_of_range"
	case .Zero_Axis:
		return "zero_axis"
	case .Overflow:
		return "overflow"
	}
	return "?"
}

@(private = "file")
field_names :: proc(op: string) -> string {
	switch op {
	case "admit":
		return "tag bytes"
	case "entry":
		return "tag"
	case "edge":
		return "edge"
	case "unpremul":
		return "value"
	case "wstep":
		return "ok start end next"
	case "retain":
		return "ok new"
	case "drop":
		return "ok last new"
	case "offset":
		return "ok offset"
	case "capacity":
		return "ok"
	case "srcadmit":
		return "ok"
	}
	return ""
}

@(private = "file")
b2s :: proc(b: bool) -> int {
	return 1 if b else 0
}

// Evaluate one row with the production procedures. Returns the output tokens joined by a
// single space, or ok = false when the row cannot be parsed.
@(private = "file")
eval_row :: proc(op: string, args: []string) -> (out: string, ok: bool) {
	n := make([]u64, len(args), context.temp_allocator)
	for a, i in args {
		if a == "-" {
			n[i] = max(u64)
			continue
		}
		v, vok := strconv.parse_u64(a, 10)
		if !vok {
			return "", false
		}
		n[i] = v
	}
	switch op {
	case "admit":
		if len(n) != 2 || n[0] > u64(max(u32)) || n[1] > u64(max(u32)) {
			return "", false
		}
		tag := target_admit(u32(n[0]), u32(n[1]))
		bytes := target_bytes(u32(n[0]), u32(n[1])) if tag == .Ok else 0
		return fmt.tprintf("%s %d", tag_name(tag), bytes), true
	case "entry":
		if len(n) != 4 {
			return "", false
		}
		tag := render_entry(n[0] != 0, n[1] != 0, u32(n[2]), u32(n[3]))
		return fmt.tprintf("%s", tag_name(tag)), true
	case "edge":
		if len(n) != 4 {
			return "", false
		}
		return fmt.tprintf("%d", thumbnail_edge(u32(n[0]), u32(n[1]), u32(n[2]), u32(n[3]))), true
	case "unpremul":
		if len(n) != 2 {
			return "", false
		}
		return fmt.tprintf("%d", unpremultiply(u32(n[0]), u32(n[1]))), true
	case "wstep":
		if len(n) != 4 {
			return "", false
		}
		hit := -1 if n[2] == max(u64) else int(n[2])
		s, e, nx, wok := word_step(uint(n[0]), uint(n[1]), hit, uint(n[3]))
		if !wok {
			return fmt.tprintf("0 0 0 %d", n[1]), true
		}
		return fmt.tprintf("1 %d %d %d", s, e, nx), true
	case "retain":
		nv, rok := retain_decision(n[0])
		if !rok {
			return fmt.tprintf("0 %d", n[0]), true
		}
		return fmt.tprintf("1 %d", nv), true
	case "drop":
		nv, last, dok := drop_decision(n[0])
		if !dok {
			return "0 0 0", true
		}
		return fmt.tprintf("1 %d %d", b2s(last), nv), true
	case "offset":
		if len(n) != 4 {
			return "", false
		}
		off, ook := pixel_offset(u32(n[0]), u32(n[1]), u32(n[2]), u32(n[3]))
		if !ook {
			return "0 0", true
		}
		return fmt.tprintf("1 %d", off), true
	case "capacity":
		return fmt.tprintf("%d", b2s(capacity_ok(n[0], n[1], n[2]))), true
	case "srcadmit":
		return fmt.tprintf("%d", b2s(source_admit(i64(n[0]), i64(n[1])))), true
	}
	return "", false
}

// Compares every row of the file named by PAGE_IMAGES_ORACLE. Without the variable the
// test only records that no oracle was supplied; check.py always supplies one.
@(test)
test_lean_oracle :: proc(t: ^testing.T) {
	path := fx.env("PAGE_IMAGES_ORACLE")
	if len(path) == 0 {
		log.infof("oracle: no PAGE_IMAGES_ORACLE supplied, skipping comparison")
		return
	}
	data, rerr := read_file(path, MAX_ENCODED_PAGE)
	if !error_is_ok(rerr) {
		report_line(fmt.tprintf("ORACLE MISSING path unreadable status=%v", rerr))
		testing.expectf(t, false, "oracle file unreadable: %v", rerr)
		return
	}
	defer delete(data)
	lines := strings.split(string(data), "\n", context.temp_allocator)
	seen := make(map[string]int, 16, context.temp_allocator)
	header := ""
	total := 0
	for line in lines {
		if len(line) == 0 {
			continue
		}
		if line[0] == '#' {
			header = line
			continue
		}
		eq := strings.index(line, " = ")
		if eq < 0 {
			report_line(fmt.tprintf("ORACLE BAD ROW %q", line))
			testing.expectf(t, false, "oracle: malformed row %q", line)
			return
		}
		left := strings.fields(line[:eq], context.temp_allocator)
		expected := line[eq + 3:]
		if len(left) < 2 {
			report_line(fmt.tprintf("ORACLE BAD ROW %q", line))
			testing.expectf(t, false, "oracle: malformed row %q", line)
			return
		}
		id, op := left[0], left[1]
		actual, ok := eval_row(op, left[2:])
		if !ok {
			report_line(fmt.tprintf("ORACLE UNEVALUABLE case=%s", id))
			testing.expectf(t, false, "oracle: cannot evaluate case %s", id)
			return
		}
		if actual != expected {
			exp_tokens := strings.fields(expected, context.temp_allocator)
			act_tokens := strings.fields(actual, context.temp_allocator)
			names := strings.fields(field_names(op), context.temp_allocator)
			field := "result"
			exp_value, act_value := expected, actual
			for i in 0 ..< min(len(exp_tokens), len(act_tokens)) {
				if exp_tokens[i] != act_tokens[i] {
					if i < len(names) {
						field = names[i]
					}
					exp_value, act_value = exp_tokens[i], act_tokens[i]
					break
				}
			}
			report_line(fmt.tprintf("ORACLE MISMATCH case=%s field=%s expected=%s actual=%s", id, field, exp_value, act_value))
			testing.expectf(t, false, "oracle mismatch case=%s field=%s expected=%s actual=%s", id, field, exp_value, act_value)
			return
		}
		seen[op] += 1
		total += 1
	}
	// The header counts must equal the rows seen, and the exhaustive family is complete.
	if !strings.has_prefix(header, "# counts") {
		report_line("ORACLE MISSING header")
		testing.expectf(t, false, "oracle: header missing")
		return
	}
	for tok in strings.fields(header[len("# counts"):], context.temp_allocator) {
		eq := strings.index(tok, "=")
		op := tok[:eq]
		want, _ := strconv.parse_int(tok[eq + 1:], 10)
		if seen[op] != want {
			report_line(fmt.tprintf("ORACLE COUNT op=%s expected=%d actual=%d", op, want, seen[op]))
			testing.expectf(t, false, "oracle: %s rows expected %d got %d", op, want, seen[op])
			return
		}
	}
	if seen["unpremul"] != 65536 || seen["edge"] < 1000 || seen["admit"] < 200 {
		report_line("ORACLE INCOMPLETE")
		testing.expectf(t, false, "oracle: required row families are incomplete")
		return
	}
	report_line(fmt.tprintf("ORACLE OK rows=%d unpremul=%d edge=%d admit=%d", total, seen["unpremul"], seen["edge"], seen["admit"]))
}
