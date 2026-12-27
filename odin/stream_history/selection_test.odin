#+test
package emaki_stream_history

import "core:math/rand"
import "core:strings"
import "core:testing"
import "../stream"

// The oracle: all contents joined, sliced at summed lengths.
joined_slice :: proc(s: ^stream.Stream, lo, hi: Pos, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	from, to := 0, 0
	for i in 0 ..< int(stream.stream_count(s)) {
		v, _ := stream.stream_entry_at(s, uint(i))
		if i == lo.entry {from = strings.builder_len(b) + lo.byte}
		if i == hi.entry {to = strings.builder_len(b) + hi.byte}
		strings.write_string(&b, v.content)
		strings.write_byte(&b, '\n')
	}
	return strings.to_string(b)[from:to]
}

@(test)
copy_is_stable :: proc(t: ^testing.T) {
	state := rand.create(4321)
	context.random_generator = rand.default_random_generator(&state)
	pieces := [?]string{"a", "b\n", "\r\n", "\t", "é", "日本", "\u2028", ""}
	for round in 0 ..< 500 {
		defer free_all(context.temp_allocator)
		s: stream.Stream
		stream.stream_init(&s)
		defer stream.stream_destroy(&s)
		ids: [dynamic]u64
		defer delete(ids)
		grow := proc(s: ^stream.Stream, ids: ^[dynamic]u64, pieces: []string, steps: int) {
			for _ in 0 ..< steps {
				switch rand.int_max(5) {
				case 0:
					id, _ := stream.stream_start_stream(s)
					append(ids, id)
				case 1:
					if _, ok, _ := stream.stream_submit_text(s, "typed"); ok {}
				case:
					if len(ids) > 0 {
						_, _ = stream.stream_append_by_id(s, ids[rand.int_max(len(ids))], pieces[rand.int_max(len(pieces))])
					}
				}
			}
		}
		first, _ := stream.stream_start_stream(&s)
		append(&ids, first)
		grow(&s, &ids, pieces[:], 40)
		position :: proc(s: ^stream.Stream) -> Pos {
			e := rand.int_max(int(stream.stream_count(s)))
			v, _ := stream.stream_entry_at(s, uint(e))
			return {e, rand.int_max(len(v.content) + 1)}
		}
		lo, hi := position(&s), position(&s)
		if pos_less(hi, lo) {lo, hi = hi, lo}
		want := strings.clone(joined_slice(&s, lo, hi), context.temp_allocator)
		cuts: [dynamic]Cut
		defer delete(cuts)
		testing.expect_value(t, freeze(&cuts, &s, lo, hi), Error.None)
		got, any, err := copy_range(&s, lo, hi, cuts[:], context.temp_allocator)
		testing.expectf(t, err == .None && got == want && any == (len(want) > 0), "round %d: %q, want %q", round, got, want)
		grow(&s, &ids, pieces[:], 40)
		// The same endpoints again keep the cuts, as a later key would.
		testing.expect_value(t, freeze(&cuts, &s, lo, hi), Error.None)
		after, _, _ := copy_range(&s, lo, hi, cuts[:], context.temp_allocator)
		testing.expectf(t, after == want, "round %d: %q after appends, was %q", round, after, want)
	}
}
