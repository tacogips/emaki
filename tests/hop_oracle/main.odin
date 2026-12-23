package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"
import doc "../../odin/document"
import hop "../../odin/hop"

number :: proc(s: string) -> uint {
	n, ok := strconv.parse_uint(s, 10)
	assert(ok)
	return n
}

main :: proc() {
	dir := os.args[1]
	table, err := os.read_entire_file(fmt.tprintf("%s/targets", dir), context.allocator)
	assert(err == nil)
	defer delete(table)
	rows := strings.split(string(table), "\n")
	defer delete(rows)
	hits := make([dynamic]hop.Target)
	defer delete(hits)
	last := max(uint)
	d: doc.Document
	defer doc.document_destroy(&d)
	checked := 0
	for row, i in rows {
		if len(row) == 0 {continue}
		fields := strings.split(row," ",context.temp_allocator)
		id := number(fields[0])
		if id != last {
			if d.ready {doc.document_destroy(&d)}
			text, e := os.read_entire_file(fmt.tprintf("%s/input-%d",dir,id), context.allocator)
			assert(e == nil)
			assert(doc.document_init(&d, string(text)) == .None)
			delete(text)
			last = id
		}
		scan := hop.Scan{row_from=number(fields[1]),row_to=number(fields[2]),head=number(fields[3])}
		kind := hop.Kind(number(fields[4]))
		assert(hop.scan_targets(&hits, &d, scan, kind, rune(number(fields[5]))) == .None)
		assert(len(fields) == 7 + int(number(fields[6])))
		if len(hits) != len(fields)-7 {fmt.panicf("case %d count %d expected %s",i,len(hits),fields[6])}
		for hit, rank in hits {
			if hit.byte != number(fields[rank+7]) {fmt.panicf("case %d rank %d at %d expected %s",i,rank,hit.byte,fields[rank+7])}
			assert(doc.document_line_col_to_offset(&d, hit.row, hit.col) == hit.byte)
		}
		checked += 1
		free_all(context.temp_allocator)
	}
	assert(checked == 4099)
	fmt.println("Matched Rust target order and scalar boundaries for",checked,"Hop queries")
	check_sessions(dir)
	check_custom_rust_alphabets()
}

// ---- Rust label sessions ---------------------------------------------------------
//
// Every row of `sessions` was produced by the pinned HopSession::start and
// feed_char. Documents, seeds, expected inputs and head bytes are rebuilt here
// without the production label code. Only the recorded inputs are fed to fresh
// production Sessions with the Rust policy and every step is compared exactly.

Seen :: struct {
	n:    uint,
	head: uint,
	fed:  [dynamic]u64,
}

xorshift :: proc(x: u64) -> u64 {
	v := x
	v ~= v << 13
	v ~= v >> 7
	v ~= v << 17
	return v
}

// The pinned assign_labels: expand the last leaf until there are enough.
expand_label :: proc(n, rank: int) -> []rune {
	keys := []rune{'a','s','d','g','h','k','l','q','w','e','r','t','y','u','i','o','p','z','x','c','v','b','n','m','f','j'}
	labels := make([dynamic][dynamic]rune, context.temp_allocator)
	for k in keys {
		l := make([dynamic]rune, context.temp_allocator)
		append(&l, k)
		append(&labels, l)
	}
	for len(labels) < n {
		last := pop(&labels)
		for k in keys {
			l := make([dynamic]rune, context.temp_allocator)
			append(&l, ..last[:])
			append(&l, k)
			append(&labels, l)
		}
	}
	return labels[rank][:]
}

fnv_u :: proc(h: ^u64, v: u64, width: uint) {
	for i in 0 ..< width {
		h^ = (h^ ~ ((v >> (8 * i)) & 0xff)) * 0x100000001b3
	}
}

step_text :: proc(s: ^hop.Session, res: hop.Result, full: bool) -> string {
	b := strings.builder_make(context.temp_allocator)
	switch res.kind {
	case .Jump:
		fmt.sbprintf(&b, "1 %d", res.byte)
	case .Cancel:
		fmt.sbprintf(&b, "2")
	case .Pending:
		count := hop.session_count(s)
		if full {
			fmt.sbprintf(&b, "0 %d", count)
		}
		h := u64(0xcbf29ce484222325)
		for i in 0 ..< count {
			t, ok := hop.session_target(s, i)
			assert(ok)
			suffix := hop.session_suffix(s, i)
			if full {
				fmt.sbprintf(&b, " %d %d", t.byte, len(suffix))
				for r in suffix {
					fmt.sbprintf(&b, " %d", u32(r))
				}
			} else {
				fnv_u(&h, u64(t.byte), 8)
				fnv_u(&h, u64(len(suffix)), 8)
				for r in suffix {
					fnv_u(&h, u64(u32(r)), 4)
				}
			}
		}
		if !full {
			fmt.sbprintf(&b, "3 %d %d", count, h)
		}
	}
	return strings.to_string(b)
}

check_sessions :: proc(dir: string) {
	data, err := os.read_entire_file(fmt.tprintf("%s/sessions", dir), context.allocator)
	assert(err == nil)
	defer delete(data)
	lines := strings.split(string(data), "\n")
	defer delete(lines)
	seen := make([dynamic]Seen)
	defer {
		for s in seen {delete(s.fed)}
		delete(seen)
	}
	x := u64(0x0123456789abcdef)
	rows := 0
	long_seeded := 0
	long_jumps := 0
	trailer := 0
	for line in lines {
		if len(line) == 0 {continue}
		if strings.has_prefix(line, "END ") {
			trailer = int(number(line[4:]))
			continue
		}
		assert(trailer == 0, "row after the trailer")
		parts := strings.split(line, " ; ", context.temp_allocator)
		head_fields := strings.split(parts[0], " ", context.temp_allocator)
		assert(len(head_fields) >= 4, "malformed row header")
		seed := u64(number(head_fields[0]))
		n := number(head_fields[1])
		head_word := number(head_fields[2])
		nin := int(number(head_fields[3]))
		assert(len(head_fields) == 4 + nin, "malformed input list")
		fed := make([dynamic]u64)
		for f in head_fields[4:] {append(&fed, u64(number(f)))}
		assert(len(parts) == 1 + 1 + nin, "steps must be one start plus one per fed scalar")
		defer free_all(context.temp_allocator)

		// independent document and head
		want_text := strings.concatenate({"漢", strings.repeat(" word", int(n), context.temp_allocator)}, context.temp_allocator)
		got_text, rerr := os.read_entire_file(fmt.tprintf("%s/hopinput-%d", dir, rows), context.temp_allocator)
		assert(rerr == nil)
		assert(string(got_text) == want_text, "serialized input differs from the independent document")
		head := uint(0) if head_word == 0 else 4 + 5 * (head_word - 1)

		if rows < 240 {
			x = xorshift(x)
			assert(seed == x, "seed differs from the independent generator")
			assert(n == 3 + uint(x % 35), "seeded count")
			assert(head_word == 0)
			rank := int((x >> 8) % u64(n))
			label := expand_label(int(n), rank)
			want_in := make([dynamic]u64, context.temp_allocator)
			switch rows % 4 {
			case 0:
			case 1: append(&want_in, u64(label[0]))
			case 2: for r in label {append(&want_in, u64(r))}
			case 3: append(&want_in, u64('!'))
			}
			assert(len(want_in) == len(fed), "seeded inputs differ from the independent label")
			for v, i in want_in {assert(fed[i] == v)}
			if n > 26 {long_seeded += 1}
		} else {
			assert(seed == 0)
		}

		d: doc.Document
		assert(doc.document_init(&d, want_text) == .None)
		s: hop.Session
		assert(hop.session_init(&s, hop.DEFAULT_KEYS, context.allocator, .Rust) == .None)
		full := n <= 130
		scan := hop.Scan{row_from = 0, row_to = max(uint), head = head}
		res, serr := hop.session_start(&s, &d, .Word, scan, 1)
		assert(serr == .None)
		step_i := 0
		check_step :: proc(s: ^hop.Session, res: hop.Result, full: bool, want: string, row, at: int) {
			got := step_text(s, res, full)
			if got != want {
				fmt.panicf("row %d step %d differs\n got %s\nwant %s", row, at, got[:min(len(got), 400)], want[:min(len(want), 400)])
			}
		}
		check_step(&s, res, full, parts[1], rows, step_i)
		if rows < 240 && res.kind == .Pending {
			// ordered scalar positions 2 + 5r for the whole initial label set
			for i in 0 ..< hop.session_count(&s) {
				t, _ := hop.session_target(&s, i)
				assert(t.byte == 4 + 5 * i)
				assert(utf8.rune_count_in_string(want_text[:t.byte]) == int(2 + 5 * i))
			}
		}
		for v in fed {
			assert(res.kind == .Pending, "reference fed past a terminal step")
			step_i += 1
			res, serr = hop.session_feed(&s, &d, rune(v), 1)
			assert(serr == .None)
			check_step(&s, res, full, parts[1 + step_i], rows, step_i)
		}
		if res.kind != .Pending {
			assert(hop.session_phase(&s) == .Idle)
			assert(hop.session_count(&s) == 0)
			assert(len(s.runes) == 0 && len(s.offsets) == 0)
			if res.kind == .Jump && n > 26 && len(fed) > 1 {long_jumps += 1}
		}
		hop.session_destroy(&s)
		doc.document_destroy(&d)
		append(&seen, Seen{n = n, head = head_word, fed = fed})
		rows += 1
	}
	assert(trailer == rows, "missing or extra session rows")
	assert(rows >= 240)
	assert(long_seeded > 0, "the seeds must include more than 26 targets")
	assert(long_jumps > 0, "no multi-scalar Rust jump was exercised")
	for need in ([]uint{0, 1, 2, 25, 26, 27, 37, 50, 51, 52, 4095, 4096, 4097}) {
		found := false
		for sn, i in seen {
			if i >= 240 && sn.n == need {found = true}
		}
		assert(found, "a boundary count has no rows")
	}
	has :: proc(seen: [dynamic]Seen, n: uint, want: []u64) -> bool {
		for sn, i in seen {
			if i < 240 || sn.n != n || sn.head != 0 || len(sn.fed) != len(want) {continue}
			same := true
			for v, j in want {
				if sn.fed[j] != v {same = false}
			}
			if same {return true}
		}
		return false
	}
	assert(has(seen, 27, {'j'}) && has(seen, 27, {'j', 'a'}) && has(seen, 27, {'j', 's'}) && has(seen, 27, {'j', 'd'}))
	assert(has(seen, 52, {'j', 'j'}))
	deep := false
	for sn, i in seen {
		if i >= 240 && sn.n == 4096 && len(sn.fed) == 164 {deep = true}
	}
	assert(deep, "the deepest label past depth 12 was not traversed")
	fmt.println("Matched Rust label sessions for", rows, "rows including", long_seeded, "seeded cases above 26 targets")
}

// ---- Custom Rust alphabets -------------------------------------------------------
//
// The compiled Rust generator records DEFAULT_KEYS sessions only, so these compare
// production sessions with a port of the pinned assign_labels over rune sequences.

// The pinned assign_labels: expand the last leaf until there are enough. Temp allocated.
assign_labels :: proc(n: int, keys: []rune) -> [][]rune {
	labels := make([dynamic][]rune, context.temp_allocator)
	for k in keys {
		l := make([]rune, 1, context.temp_allocator)
		l[0] = k
		append(&labels, l)
	}
	for len(labels) < n {
		last := pop(&labels)
		for k in keys {
			l := make([]rune, len(last) + 1, context.temp_allocator)
			copy(l, last)
			l[len(last)] = k
			append(&labels, l)
		}
	}
	return labels[:n]
}

has_runes_prefix :: proc(label, typed: []rune) -> bool {
	if len(typed) > len(label) {return false}
	for r, i in typed {
		if label[i] != r {return false}
	}
	return true
}

check_custom_rust_alphabets :: proc() {
	sessions := 0
	for keys in ([]string{"abc", "ab", "あいう", "αβ"}) {
		alphabet := utf8.string_to_runes(keys)
		defer delete(alphabet)
		for n in 2 ..= 40 {
			defer free_all(context.temp_allocator)
			text := strings.repeat("x ", n + 1, context.temp_allocator)
			d: doc.Document
			assert(doc.document_init(&d, text) == .None)
			defer doc.document_destroy(&d)
			s: hop.Session
			assert(hop.session_init(&s, keys, context.allocator, .Rust) == .None)
			defer hop.session_destroy(&s)
			want := assign_labels(n, alphabet)
			scan := hop.Scan{row_from = 0, row_to = max(uint), head = 0}
			for label, rank in want {
				res, err := hop.session_start(&s, &d, .Word, scan, 1)
				assert(err == .None && res.kind == .Pending)
				for x in 0 ..< len(label) {
					live := uint(0)
					for other, i in want {
						if !has_runes_prefix(other, label[:x]) {continue}
						target, ok := hop.session_target(&s, live)
						assert(ok && target.byte == uint(2 * (i + 1)), "custom live target")
						suffix := hop.session_suffix(&s, live)
						assert(len(suffix) == len(other) - x && has_runes_prefix(other[x:], suffix), "custom suffix")
						live += 1
					}
					assert(hop.session_count(&s) == live, "custom live count")
					res, err = hop.session_feed(&s, &d, label[x], 1)
					assert(err == .None)
				}
				assert(res.kind == .Jump && res.byte == uint(2 * (rank + 1)), "custom jump")
			}
			res, err := hop.session_start(&s, &d, .Word, scan, 1)
			assert(err == .None && res.kind == .Pending)
			res, err = hop.session_feed(&s, &d, '!', 1)
			assert(err == .None && res.kind == .Cancel && res.reason == .Miss)
			sessions += 1
		}
	}
	fmt.println("Matched the pinned label rule over", sessions, "custom alphabet sessions")
}
