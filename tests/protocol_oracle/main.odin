package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import p "../../odin/protocol"

unhex :: proc(text: string) -> []u8 {
	assert(len(text)%2 == 0)
	raw := make([]u8, len(text)/2)
	for &v, i in raw {
		n, ok := strconv.parse_uint(text[2*i:][:2], 16)
		assert(ok && n <= 255)
		v = u8(n)
	}
	return raw
}

check_frame :: proc(raw: []u8) {
	cmd: p.Decoded
	defer p.decoded_destroy(&cmd)
	assert(p.decode(raw, &cmd) == .None)
	out: p.Encoded
	defer p.encoded_destroy(&out)
	assert(p.encode(cmd.command, &out) == .None)
	assert(string(out.bytes) == string(raw))
	// Invalid retries must leave the last successfully decoded command alive.
	for n in 0..<len(raw) {
		assert(p.decode(raw[:n], &cmd) != .None)
	}
	assert(p.encode(cmd.command, &out) == .None)
	assert(string(out.bytes) == string(raw))
}

main :: proc() {
	data, err := os.read_entire_file(os.args[1], context.allocator)
	assert(err == nil)
	defer delete(data)
	rows := strings.split(string(data), "\n")
	defer delete(rows)
	assert(len(rows) == 131 && rows[130] == "")
	frames := 0
	e: p.Engine
	defer p.engine_destroy(&e)
	for row, step in rows[:130] {
		f := strings.split(row, "\t")
		defer delete(f)
		assert(len(f) == 10)
		raw := unhex(f[1])
		defer delete(raw)
		if f[0] != "reset" {
			check_frame(raw)
			res, status := p.dispatch_encoded(&e, raw)
			assert(status == .None)
			assert(res.patch.revision == number(f[3]))
			g := res.patch.groups
			switch f[2] {
			case "none": assert(g == {})
			case "selection": assert(.Selection in g)
			case "document":
				// Rust calls a video seek a document change even though its revision is stable.
				if f[0] == "seek" {
					assert(.Rich in g && .Document not_in g)
				} else {
					assert(.Document in g)
				}
			case "stream": assert(.Entries in g || .Composer in g)
			case "canvas": assert(.Canvas in g)
			case "lasso": assert(.Lasso in g)
			case: panic("unknown Rust patch")
			}
			frames += 1
		} else {
			p.engine_destroy(&e)
			assert(p.engine_init(&e, string(raw)) == .None)
		}
		if !compare(&e, f) {
			fmt.eprintfln("Step %d Rust %s Odin %v", step, row, p.snapshot(&e))
			panic("protocol snapshot diverged")
		}
	}
	assert(frames == 120)
	fmt.println("Matched 130 Rust snapshots and 120 independent EMP/1 encodings and rejected every truncated prefix")
}

number :: proc(s: string) -> u64 {
	n, ok := strconv.parse_uint(s, 10)
	assert(ok)
	return u64(n)
}

matches :: proc(value, hex: string) -> bool {
	raw := unhex(hex)
	defer delete(raw)
	return value == string(raw)
}

// Compare the public state common to both engines. The Rust single patch
// tag in column 2 has been replaced with independent change bits in EMP/1.
compare :: proc(e: ^p.Engine, f: []string) -> bool {
	s := p.snapshot(e)
	if s.revision != number(f[3]) || u64(s.selection.anchor) != number(f[4]) ||
	   u64(s.selection.head) != number(f[5]) || !matches(s.text, f[6]) {
		return false
	}
	if s.has_lasso != (f[9] != "-") || (s.has_lasso && !matches(s.lasso.text, f[9])) {
		return false
	}
	if f[7] != "" {
		rows := strings.split(f[7], ",")
		defer delete(rows)
		if uint(len(rows)) != s.entry_count {return false}
		for row, i in rows {
			v := strings.split(row, ":")
			defer delete(v)
			r, ok := p.snapshot_entry(e, uint(i))
			if !ok || len(v) != 3 || r.id != number(v[0]) ||
			   r.streaming != (v[1] == "1") || !matches(r.content, v[2]) {return false}
		}
	} else if s.entry_count != 0 {return false}
	if f[8] == "" {return len(s.shapes) == 0}
	ids := strings.split(f[8], ",")
	defer delete(ids)
	if len(ids) != len(s.shapes) {return false}
	for id, i in ids {
		if number(id) != s.shapes[i].id {return false}
	}
	return true
}
