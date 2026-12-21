#+build darwin
#+test
package document_host_contracts

// Public Host probes for scroll anchoring across entry replacement, viewport
// resize and missing or surviving entries, and for copy transfer of Japanese
// and astral text through a local fake sink. No GPU, window or system
// clipboard is involved. Expected tops come from the fixed line count and the
// entry layout below, not from the code under test.

import "core:strings"
import "core:testing"
import dh "../../odin/document_host"
import dv "../../odin/document_view"
import "../../odin/heightmap"
import "../../odin/lasso"
import stream "../../odin/stream"

// Five Japanese lines per entry.
ENTRY_TEXT :: "一行目\n二行目\n三行目\n四行目\n五行目"

anchor_entries :: proc(ids: []u64, first_extra: string = "") -> []stream.Entry_View {
	out := make([]stream.Entry_View, len(ids), context.temp_allocator)
	for id, i in ids {
		out[i] = {id = id, role = .Assistant, content = ENTRY_TEXT}
	}
	if first_extra != "" && len(out) > 0 {
		out[0].content = strings.concatenate({first_extra, ENTRY_TEXT}, context.temp_allocator)
	}
	return out
}

anchor_open :: proc(t: ^testing.T, h: ^dh.Host, entries: []stream.Entry_View, height: f32) -> bool {
	if !testing.expect_value(t, dh.host_init(h), dh.Error.None) {return false}
	if !testing.expect_value(t, dh.bind(h, entries).err, dh.Error.None) {
		dh.host_destroy(h)
		return false
	}
	if !testing.expect_value(t, dh.configure(h, {width = 200, height = height, scale = 1}), dh.Error.None) {
		dh.host_destroy(h)
		return false
	}
	return true
}

@(test)
host_anchor_follows_entry_when_an_earlier_entry_grows :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	h: dh.Host
	if !anchor_open(t, &h, anchor_entries({1, 2, 3}), 80) {return}
	defer dh.host_destroy(&h)
	count, _ := dh.line_count(&h)
	testing.expect_value(t, count, uint(15))
	// Line 7 is the third line of entry 2.
	l7, ok := dh.line(&h, 7)
	testing.expect(t, ok)
	testing.expect_value(t, dh.scroll_to(&h, l7.top + 2), dh.Error.None)
	top, _ := dh.scroll_top(&h)
	testing.expect_value(t, top, l7.top + 2)
	// Entry 1 gains two lines, so the same entry line is now line 9.
	grown := anchor_entries({1, 2, 3}, "零行目\n壱行目\n")
	testing.expect_value(t, dh.refresh_entries(&h, grown, 1).err, dh.Error.None)
	count, _ = dh.line_count(&h)
	testing.expect_value(t, count, uint(17))
	l9, _ := dh.line(&h, 9)
	top, _ = dh.scroll_top(&h)
	testing.expect_value(t, top, l9.top + 2)
	// A smaller viewport (80 down to 40) keeps the same top line.
	testing.expect_value(t, dh.configure(&h, {width = 200, height = 40, scale = 1}), dh.Error.None)
	top, _ = dh.scroll_top(&h)
	testing.expect_value(t, top, l9.top + 2)
	// A stale producer version is refused and changes nothing.
	stale := dh.refresh_entries(&h, anchor_entries({1, 2, 3}), 0)
	testing.expect(t, stale.err != .None)
	top, _ = dh.scroll_top(&h)
	testing.expect_value(t, top, l9.top + 2)
}

@(test)
host_anchor_falls_back_for_a_missing_entry_and_recovers :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	h: dh.Host
	if !anchor_open(t, &h, anchor_entries({1, 2, 3}), 40) {return}
	defer dh.host_destroy(&h)
	l7, _ := dh.line(&h, 7)
	testing.expect_value(t, dh.scroll_to(&h, l7.top), dh.Error.None)
	// Entry 2 disappears, so the absolute line 7 is used.
	testing.expect_value(t, dh.refresh_entries(&h, anchor_entries({1, 3}), 1).err, dh.Error.None)
	count, _ := dh.line_count(&h)
	testing.expect_value(t, count, uint(10))
	top, _ := dh.scroll_top(&h)
	testing.expect_value(t, top, l7.top)
	// It returns before any measure with entry 1 two lines longer, so the
	// pending anchor finds entry 2 again at absolute line 9 and not line 7.
	testing.expect_value(t, dh.refresh_entries(&h, anchor_entries({1, 2, 3}, "零行目\n壱行目\n"), 2).err, dh.Error.None)
	l9, _ := dh.line(&h, 9)
	testing.expect(t, l9.top != l7.top)
	top, _ = dh.scroll_top(&h)
	testing.expect_value(t, top, l9.top)
	// A source replacement retires the old entries and keeps text readable.
	testing.expect_value(t, dh.bind(&h, dv.Text_Source{text = "新しい\n文書"}).err, dh.Error.None)
	top, _ = dh.scroll_top(&h)
	testing.expect_value(t, top, 0)
	count, _ = dh.line_count(&h)
	testing.expect_value(t, count, uint(2))
	body, body_ok := dh.text(&h)
	testing.expect(t, body_ok && body == "新しい\n文書")
}

@(test)
host_published_frame_is_retired_by_source_replacement :: proc(t: ^testing.T) {
	h: dh.Host
	if !testing.expect_value(t, dh.host_init(&h), dh.Error.None) {return}
	defer dh.host_destroy(&h)
	testing.expect_value(t, dh.bind(&h, dv.Text_Source{text = "日本語"}).err, dh.Error.None)
	testing.expect_value(t, dh.configure(&h, {width = 100, height = 50, scale = 1}), dh.Error.None)
	ticket, _ := dh.sample(&h)
	// 日本語 is nine bytes. The stops are the byte edges of the three scalars.
	stops := []dh.Stop{{byte = 0, x = 0}, {byte = 3, x = 10}, {byte = 6, x = 20}, {byte = 9, x = 30}}
	rows := []dh.Row{{y = 0, h = 20, start = 0, end = 9, stops = stops}}
	testing.expect_value(t, dh.stage_rows(&h, ticket, rows), dh.Error.None)
	updates := []heightmap.Text_Update{{line = 0, height = 20}}
	again, e := dh.measure(&h, ticket, updates, true)
	testing.expect_value(t, e, dh.Error.None)
	if again {
		ticket, _ = dh.sample(&h)
		again, e = dh.measure(&h, ticket, updates, true)
		testing.expect_value(t, e, dh.Error.None)
	}
	if !testing.expect(t, !again) {return}
	runs := []dv.Run{{from = 0, to = 9, box = lasso.Box{0, 0, 30, 20}}}
	visible := []dv.Layout_Row{{line = 0, from = 0, to = 9, box = lasso.Box{0, 0, 30, 20}, runs = runs}}
	stamp, pe := dh.publish(&h, ticket, dh.Geometry{viewport = {0, 0, 100, 50}, rows = visible})
	testing.expect_value(t, pe, dh.Error.None)
	f, ok := dh.frame(&h, stamp)
	testing.expect(t, ok && len(f.targets) == 1)
	block, block_ok := dh.block_text(&h, stamp, 0)
	testing.expect(t, block_ok && block == "日本語")
	// Replacing the source retires the frame and the block text of the old stamp.
	testing.expect_value(t, dh.bind(&h, dv.Text_Source{text = "新しい\n文書"}).err, dh.Error.None)
	_, ok = dh.frame(&h, stamp)
	testing.expect(t, !ok)
	_, block_ok = dh.block_text(&h, stamp, 0)
	testing.expect(t, !block_ok)
	top, _ := dh.scroll_top(&h)
	testing.expect_value(t, top, 0)
}

Sink_Log :: struct {
	writes:  [dynamic]string,
	refuse:  bool,
}

sink_write :: proc(user: rawptr, text: string) -> bool {
	log := (^Sink_Log)(user)
	if log.refuse {return false}
	append(&log.writes, strings.clone(text))
	return true
}

@(test)
host_copy_transfers_japanese_and_astral_text_through_a_local_sink :: proc(t: ^testing.T) {
	log: Sink_Log
	defer {
		for w in log.writes {delete(w)}
		delete(log.writes)
	}
	h: dh.Host
	testing.expect_value(t, dh.host_init(&h, {sink = {&log, sink_write}}), dh.Error.None)
	defer dh.host_destroy(&h)
	// UTF-16 units: 日本語 is 0..3 and the surrogate pair is 3..5.
	testing.expect_value(t, dh.bind(&h, dv.Text_Source{text = "日本語😀 text"}).err, dh.Error.None)
	testing.expect_value(t, dh.dispatch(&h, dh.Focus(true)).err, dh.Error.None)
	copy_key :: proc(h: ^dh.Host) -> dh.Result {
		return dh.dispatch(h, dh.Key_Input{rune = 'c', cmd = true})
	}
	// An empty selection copies nothing.
	r := copy_key(&h)
	testing.expect(t, r.consumed && !r.copied)
	testing.expect_value(t, len(log.writes), 0)
	testing.expect_value(t, dh.set_selection16(&h, {location = 0, length = 3}, false).err, dh.Error.None)
	r = copy_key(&h)
	testing.expect(t, r.copied && r.err == .None)
	testing.expect_value(t, r.copied_bytes, len("日本語"))
	testing.expect_value(t, dh.set_selection16(&h, {location = 3, length = 2}, false).err, dh.Error.None)
	r = copy_key(&h)
	testing.expect(t, r.copied)
	testing.expect_value(t, r.copied_bytes, len("😀"))
	if testing.expect_value(t, len(log.writes), 2) {
		testing.expect_value(t, log.writes[0], "日本語")
		testing.expect_value(t, log.writes[1], "😀")
	}
	// A refusing sink reports Copy_Failed and keeps the selection.
	log.refuse = true
	r = copy_key(&h)
	testing.expect_value(t, r.err, dh.Error.Copy_Failed)
	testing.expect(t, !r.copied)
	sel, serr := dh.selection16(&h)
	testing.expect(t, serr == .None && sel.location == 3 && sel.length == 2)
	testing.expect_value(t, len(log.writes), 2)
	// Edit commands never reach the sink or the text.
	for k in ([]dh.Key_Input{{rune = 'x', cmd = true}, {rune = 'v', cmd = true}}) {
		e := dh.dispatch(&h, k)
		testing.expect(t, e.read_only && e.err == .Read_Only)
	}
	body, _ := dh.text(&h)
	testing.expect_value(t, body, "日本語😀 text")
}
