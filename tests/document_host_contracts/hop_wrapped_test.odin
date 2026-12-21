#+build darwin
#+test
package document_host_contracts

// Hop label keys on a soft wrapped line through the public Host. No GPU,
// window or system clipboard is involved. Expected UTF-16 locations come from
// the fixed text "a 日本 b c". The units are a=0, space=1, 日=2, 本=3, space=4,
// b=5, space=6 and c=7. The fake wrap puts "a 日本" (bytes 0 to 5) on the first
// row and "b c" on the second row.

import "core:testing"
import dh "../../odin/document_host"
import dv "../../odin/document_view"
import "../../odin/heightmap"

@(test)
host_hop_label_keys_land_on_either_wrapped_row :: proc(t: ^testing.T) {
	body := "a 日本 b c"
	// Hop ranks targets by distance from the caret, so the nearest word start
	// on the second row gets the first label.
	expected := [3]u64{7, 2, 0}
	keys := [3]rune{'a', 's', 'd'}
	for pick in 0 ..< 3 {
		h: dh.Host
		if !testing.expect_value(t, dh.host_init(&h), dh.Error.None) {return}
		defer dh.host_destroy(&h)
		testing.expect_value(t, dh.bind(&h, dv.Text_Source{text = body}).err, dh.Error.None)
		testing.expect_value(t, dh.configure(&h, {width = 100, height = 50, scale = 1}), dh.Error.None)
		testing.expect_value(t, dh.dispatch(&h, dh.Focus(true)).err, dh.Error.None)
		ticket, err := dh.sample(&h)
		testing.expect_value(t, err, dh.Error.None)
		first := []dh.Stop{{byte = 0}, {byte = 5, x = 30}}
		last := []dh.Stop{{byte = 5}, {byte = len(body), x = 50}}
		rows := []dh.Row{{y = 0, h = 20, start = 0, end = 5, stops = first},
		                 {y = 20, h = 20, start = 5, end = len(body), stops = last}}
		testing.expect_value(t, dh.stage_rows(&h, ticket, rows), dh.Error.None)
		updates := []heightmap.Text_Update{{line = 0, height = 40}}
		again, e := dh.measure(&h, ticket, updates, true)
		testing.expect_value(t, e, dh.Error.None)
		if again {
			ticket, _ = dh.sample(&h)
			again, e = dh.measure(&h, ticket, updates, true)
			testing.expect_value(t, e, dh.Error.None)
		}
		testing.expect(t, !again)
		// The caret starts at the first scalar of the second row.
		testing.expect_value(t, dh.set_selection16(&h, {location = 5}, false).err, dh.Error.None)
		testing.expect_value(t, dh.dispatch(&h, dh.Key_Input{rune = 'j', cmd = true}).err, dh.Error.None)
		targets, active := dh.hop_targets(&h)
		testing.expect(t, active && len(targets) == 3)
		r := dh.dispatch(&h, dh.Key_Input{rune = keys[pick]})
		testing.expect(t, r.consumed && r.selection_changed && r.err == .None)
		_, still := dh.hop_targets(&h)
		testing.expect(t, !still)
		sel, serr := dh.selection16(&h)
		testing.expect_value(t, serr, dh.Error.None)
		testing.expect_value(t, sel.location, expected[pick])
		testing.expect_value(t, sel.length, u64(0))
	}
}
