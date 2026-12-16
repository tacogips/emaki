#+test
package element_host

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

// Compares production behavior with the vectors printed by proofs/Oracle.lean. check.py sets
// ELEMENT_HOST_VECTORS. Without it the test prints a marker the gate rejects. Every family
// must be present and nonempty, every line must parse, and no line may be unknown or truncated.
//
//   offset  <csv literal byte lengths> <csv expected anchor offsets>
//   fifo    <n> <csv retired ids> <csv fifo ids>          n mounted rows deleted together
//   restore <f> <l> <r> <csv retired ids> <csv fifo ids>  f tombstones, l live mounts, restore fifo[r]

parse_csv :: proc(s: string) -> (out: []u64, ok: bool) {
	if s == "-" {
		return {}, true
	}
	parts := strings.split(s, ",", context.temp_allocator)
	out = make([]u64, len(parts), context.temp_allocator)
	for p, i in parts {
		v, vok := strconv.parse_u64(p)
		if !vok {
			return nil, false
		}
		out[i] = v
	}
	return out, true
}

same_ids :: proc(a, b: []u64) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

@(test)
vector_csv_parser_rejects_invalid_numbers :: proc(t: ^testing.T) {
	empty, empty_ok := parse_csv("-")
	testing.expect(t, empty_ok && len(empty) == 0)
	values, values_ok := parse_csv("0,16,18446744073709551615")
	testing.expect(t, values_ok && same_ids(values, []u64{0, 16, max(u64)}))
	_, invalid_ok := parse_csv("1,nope,2")
	testing.expect(t, !invalid_ok)
	_, overflow_ok := parse_csv("18446744073709551616")
	testing.expect(t, !overflow_ok)
}

// Input whose directives sit at the given literal byte lengths. The first literal ends with a
// newline when nonempty; later ones start and end with one.
offset_input :: proc(lens: []u64) -> string {
	b := strings.builder_make(context.temp_allocator)
	for l, k in lens {
		if k == 0 {
			if l > 0 {
				remaining := l - 1
				for remaining >= 3 {
					strings.write_string(&b, "日")
					remaining -= 3
				}
				for _ in 0 ..< remaining { strings.write_byte(&b, 'x') }
				strings.write_byte(&b, '\n')
			}
		} else {
			strings.write_byte(&b, '\n')
			if l >= 2 {
				remaining := l - 2
				for remaining >= 3 {
					strings.write_string(&b, "日")
					remaining -= 3
				}
				for _ in 0 ..< remaining { strings.write_byte(&b, 'x') }
				strings.write_byte(&b, '\n')
			}
		}
		strings.write_string(&b, "![[d.pdf#page=1]]")
	}
	return strings.to_string(b)
}

check_offset :: proc(lens, want: []u64) -> bool {
	input := offset_input(lens)
	md: Markdown
	if markdown_init(&md, input, context.allocator) != .None {
		return false
	}
	defer markdown_destroy(&md)
	els := markdown_elements(&md)
	if len(els) != len(want) {
		return false
	}
	for e, i in els {
		if u64(e.pos) != want[i] {
			return false
		}
	}
	total: u64
	for l in lens {
		total += l
	}
	return u64(len(md.buffer.data)) == total + 3 * u64(len(lens))
}

check_fifo :: proc(t: ^testing.T, n: int, want_ret, want_fifo: []u64) -> bool {
	g: Rig
	rig_init(t, &g, "a")
	keys := make([]Key, n, context.temp_allocator)
	for i in 0 ..< n {
		keys[i] = mk(u64(i))
	}
	_ = report(&g.r, g.h, 1, keys)
	for k in keys {
		draw_key(t, &g.r, g.h, 1, k)
	}
	_ = report(&g.r, g.h, 1, nil)
	ok := same_ids(retired_ids(&g.p), want_ret) && same_ids(fifo_ids(&g), want_fifo)
	rig_free(t, &g)
	return ok
}

check_restore :: proc(t: ^testing.T, f, l, r: int, want_ret, want_fifo: []u64) -> bool {
	g: Rig
	rig_init(t, &g, "a")
	first := make([]Key, f, context.temp_allocator)
	for i in 0 ..< f {
		first[i] = mk(u64(i))
	}
	live := make([]Key, l, context.temp_allocator)
	for i in 0 ..< l {
		live[i] = mk(u64(100 + i))
	}
	_ = report(&g.r, g.h, 1, first)
	for k in first {
		draw_key(t, &g.r, g.h, 1, k)
	}
	_ = report(&g.r, g.h, 1, live)
	for k in live {
		draw_key(t, &g.r, g.h, 1, k)
	}
	clear(&g.p.retired)
	next := []Key{}
	if r < f {
		next = []Key{first[r]}
	}
	_ = report(&g.r, g.h, 1, next)
	ok := same_ids(retired_ids(&g.p), want_ret) && same_ids(fifo_ids(&g), want_fifo)
	rig_free(t, &g)
	return ok
}

check_admission :: proc(t: ^testing.T, v: []u64) -> bool {
	if len(v) != 8 || v[4] > 1 || v[5] > 1 || v[6] > 2 || v[7] > 1 { return false }
	g: Rig
	rig_init(t, &g, "a", "b")
	defer rig_free(t, &g)
	other, open_err := open(&g.r)
	if open_err != .None { return false }
	key := Key{v[1], "a", "日a"}
	if report(&g.r, g.h, v[0], []Key{key}) != .None { return false }
	query := Key{v[3], "a", "日a"}
	if v[5] == 1 { query.kind = "b" }
	if v[6] == 1 { query.payload = "日b" }
	if v[6] == 2 { query.payload = "日" }
	h := g.h
	if v[4] == 1 { h = other }
	res, err := render_element(&g.r, Context{h, v[2], query}, small_req())
	defer result_destroy(&res)
	if v[7] == 1 { return err == .None && res.tag == .Token && g.p.mounts == 1 }
	return err == .Stale && res.tag == .Empty && g.p.mounts == 0
}

@(test)
lean_vectors_match_production :: proc(t: ^testing.T) {
	path := os.get_env("ELEMENT_HOST_VECTORS", context.temp_allocator)
	defer free_all(context.temp_allocator)
	if len(path) == 0 {
		fmt.println("element_host vectors: not provided")
		return
	}
	data, err := os.read_entire_file_from_path(path, context.allocator)
	if err != nil {
		testing.fail_now(t, "cannot read vectors")
	}
	defer delete(data)
	n_admit, n_offset, n_fifo, n_restore, bad: int
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		if len(line) == 0 {
			continue
		}
		f := strings.fields(line, context.temp_allocator)
		if len(f) == 0 {
			bad += 1
			fmt.printfln("element_host vectors: malformed whitespace-only line")
			continue
		}
		ok := false
		switch f[0] {
		case "admit":
			if len(f) == 9 {
				v := make([]u64, 8, context.temp_allocator)
				valid := true
				for i in 0 ..< 8 {
					n, parsed := strconv.parse_u64(f[i+1])
					if !parsed { valid = false }
					v[i] = n
				}
				if valid { ok = check_admission(t, v); n_admit += 1 }
			}
		case "offset":
			if len(f) == 3 {
				lens, lok := parse_csv(f[1])
				want, wok := parse_csv(f[2])
				if lok && wok && len(lens) > 0 {
					ok = check_offset(lens, want)
					n_offset += 1
				}
			}
		case "fifo":
			if len(f) == 4 {
				n, nok := strconv.parse_int(f[1])
				ret, rok := parse_csv(f[2])
				fifo, fok := parse_csv(f[3])
				if nok && rok && fok && n >= 0 && n <= 1000 {
					ok = check_fifo(t, n, ret, fifo)
					n_fifo += 1
				}
			}
		case "restore":
			if len(f) == 6 {
				fi, fok := strconv.parse_int(f[1])
				li, lok := strconv.parse_int(f[2])
				ri, rok := strconv.parse_int(f[3])
				ret, retok := parse_csv(f[4])
				fifo, fifook := parse_csv(f[5])
				if fok && lok && rok && retok && fifook && fi >= 0 && fi <= 16 && li >= 0 && li <= 1000 && ri >= 0 {
					ok = check_restore(t, fi, li, ri, ret, fifo)
					n_restore += 1
				}
			}
		}
		if !ok {
			bad += 1
			fmt.printfln("element_host vectors: mismatch or malformed line: %s", line)
		}
	}
	testing.expect_value(t, bad, 0)
	testing.expect(t, n_admit > 0 && n_offset > 0 && n_fifo > 0 && n_restore > 0, "every vector family needs at least one line")
	fmt.printfln("element_host vectors: compared admit=%d offset=%d fifo=%d restore=%d", n_admit, n_offset, n_fifo, n_restore)
}
