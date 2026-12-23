#+test
package document_host

import "core:testing"
import "../document"
import dv "../document_view"
import "../stream"

// A fresh Host bound to one snapshot. The producer is destroyed before return.
@(private = "file")
snapshot_host :: proc(t: ^testing.T, h: ^Host, entries: []string) {
	feed: stream.Stream
	stream.stream_init(&feed)
	defer stream.stream_destroy(&feed)
	for content in entries {
		_, ok, err := stream.stream_submit_text(&feed, content)
		testing.expect(t, ok && err == .None)
	}
	testing.expect_value(t, host_init(h), Error.None)
	testing.expect_value(t, bind(h, &feed).err, Error.None)
}

@(private = "file")
expect_state :: proc(t: ^testing.T, h: ^Host, sel: document.Selection, hits: []uint, loc := #caller_location) {
	got, _ := selection_bytes(h)
	testing.expect_value(t, got, sel, loc = loc)
	query, _ := dv.query(&h.s.view)
	testing.expect_value(t, query, "needle", loc = loc)
	count, _ := mark_count(h, .Search)
	if !testing.expect_value(t, count, uint(len(hits)), loc = loc) {return}
	for from, i in hits {
		mark, ok := mark_at(h, .Search, uint(i))
		testing.expect(t, ok && mark.from == from && mark.to == from + 6, loc = loc)
	}
}

// "intro" then "x needle 日😀y". Byte 18 is just after 日 in the second entry.
@(private = "file")
BASE :: [2]string{"intro", "x needle 日😀y"}

@(private = "file")
selected_base :: proc(t: ^testing.T, h: ^Host, sel: document.Selection) {
	base := BASE
	snapshot_host(t, h, base[:])
	_, result := search(h, "needle")
	testing.expect_value(t, result.err, Error.None)
	testing.expect_value(t, set_sel(h.s, sel).err, Error.None)
}

@(test)
continuity_follows_moved_entries_in_both_directions :: proc(t: ^testing.T) {
	old, next: Host
	selected_base(t, &old, {18, 2})
	defer host_destroy(&old)
	before, _ := snapshot(&old)
	// The first entry grows, so the old offsets now land elsewhere.
	snapshot_host(t, &next, {"intro needle grown", "x needle 日😀y"})
	defer host_destroy(&next)
	testing.expect_value(t, carry_stream(&next, &old), Error.None)
	expect_state(t, &next, {31, 2}, {6, 21})
	picked, _ := selected_text(&next)
	testing.expect_value(t, picked, "tro needle grown\nx needle 日")
	// The source is only read.
	after, _ := snapshot(&old)
	testing.expect(t, after.version == before.version && after.generation == before.generation && after.selection == before.selection)
	expect_state(t, &old, {18, 2}, {8})
}

@(test)
continuity_keeps_both_sides_of_a_separator :: proc(t: ^testing.T) {
	old, next: Host
	selected_base(t, &old, {5, 6})
	defer host_destroy(&old)
	snapshot_host(t, &next, {"intro!!", "x needle 日😀y"})
	defer host_destroy(&next)
	testing.expect_value(t, carry_stream(&next, &old), Error.None)
	expect_state(t, &next, {5, 8}, {10}) // the end of the first content, the start of the second
}

@(test)
continuity_clears_only_disappeared_ranges :: proc(t: ^testing.T) {
	cases := [3]struct {entries: []string, hits: []uint}{
		{{"intro needle"}, {6}}, // the anchor's entry is gone, the head's survives
		{{"intro", "x needle"}, {8}}, // shortened past the anchor
		{{"intro", "x needle ééé"}, {8}}, // the anchor offset is inside a scalar
	}
	for c in cases {
		old, next, returned: Host
		selected_base(t, &old, {18, 2})
		snapshot_host(t, &next, c.entries)
		testing.expect_value(t, carry_stream(&next, &old), Error.None)
		expect_state(t, &next, {0, 0}, c.hits)
		// A returned entry does not revive the cleared selection.
		base := BASE
		snapshot_host(t, &returned, base[:])
		testing.expect_value(t, carry_stream(&returned, &next), Error.None)
		expect_state(t, &returned, {0, 0}, {8})
		host_destroy(&returned)
		host_destroy(&next)
		host_destroy(&old)
	}
}

@(test)
continuity_keeps_the_query_through_an_empty_feed :: proc(t: ^testing.T) {
	old, empty, again: Host
	selected_base(t, &old, {18, 2})
	defer host_destroy(&old)
	snapshot_host(t, &empty, {})
	defer host_destroy(&empty)
	testing.expect_value(t, carry_stream(&empty, &old), Error.None)
	expect_state(t, &empty, {0, 0}, {})
	base := BASE
	snapshot_host(t, &again, base[:])
	defer host_destroy(&again)
	testing.expect_value(t, carry_stream(&again, &empty), Error.None)
	expect_state(t, &again, {0, 0}, {8})
}

@(test)
continuity_leaves_other_sources_fresh :: proc(t: ^testing.T) {
	old, text_host: Host
	selected_base(t, &old, {18, 2})
	defer host_destroy(&old)
	testing.expect_value(t, carry_stream(&old, &old), Error.Invalid_Config)
	testing.expect_value(t, host_init(&text_host), Error.None)
	defer host_destroy(&text_host)
	testing.expect_value(t, carry_stream(&text_host, &old), Error.None) // unbound
	testing.expect_value(t, bind(&text_host, dv.Text_Source{text = "a needle in plain text"}).err, Error.None)
	testing.expect_value(t, carry_stream(&text_host, &old), Error.None)
	sel, _ := selection_bytes(&text_host)
	count, _ := mark_count(&text_host, .Search)
	testing.expect(t, sel == document.Selection{} && count == 0)
}
