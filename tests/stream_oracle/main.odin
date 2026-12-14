package main

import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import st "../../odin/stream"

as_hex :: proc(text: string) -> string {
	return string(hex.encode(transmute([]u8)text, context.temp_allocator))
}

step :: proc(s: ^st.Stream, row: string) {
	f := strings.split(row, ",", context.temp_allocator)
	assert(len(f) == 6)
	n: [5]uint
	for part, i in f[:5] {
		v, ok := strconv.parse_uint(part)
		assert(ok)
		n[i] = uint(v)
	}
	text, e := hex.decode(transmute([]u8)f[5], context.temp_allocator)
	assert(e == nil)
	err: st.Error
	id: u64
	has_id := false
	switch n[0] {
	case 0:
		st.stream_destroy(s)
		st.stream_init(s)
	case 1:
		_, err = st.stream_edit_composer(s, {from = n[1], to = n[2], insert = string(text)}, {anchor = n[3], head = n[4]})
	case 2:
		id, has_id, err = st.stream_submit_composer(s)
	case 3:
		id, err = st.stream_start_stream(s)
		has_id = true
	case 4:
		_, err = st.stream_append_by_id(s, u64(n[1]), string(text))
	case 5:
		st.stream_finish_by_id(s, u64(n[1]))
	case 6:
		st.stream_navigate_history(s, n[1])
	case:
		panic("unknown action")
	}
	assert(err == .None && st.stream_is_well_formed(s))
	sel := st.stream_selection(s)
	nav, has_nav := st.stream_nav_index(s)
	mode := st.stream_mode(s)
	assert(mode == .Normal || mode == .Insert)
	fmt.printf("%d:%d:%s:%d:%d:%d:%s", i64(id) if has_id else -1,
		st.stream_next_id(s), as_hex(st.stream_composer(s)), sel.anchor, sel.head,
		i64(nav) if has_nav else -1, "INSERT" if mode == .Insert else "NORMAL")
	for i in 0 ..< st.stream_count(s) {
		entry, ok := st.stream_entry_at(s, i)
		assert(ok)
		fmt.printf("|%d:%v:%t:%s", entry.id, entry.role, entry.streaming, as_hex(entry.content))
	}
	fmt.println()
}

main :: proc() {
	data, err := os.read_entire_file(os.args[1], context.allocator)
	assert(err == nil)
	defer delete(data)
	lines := strings.split(string(data), "\n")
	defer delete(lines)
	s: st.Stream
	st.stream_init(&s)
	defer st.stream_destroy(&s)
	for line in lines {
		if len(line) == 0 {continue}
		step(&s, line)
		free_all(context.temp_allocator)
	}
}
