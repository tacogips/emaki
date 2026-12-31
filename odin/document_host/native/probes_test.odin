#+build darwin
#+test
package document_host_native

// Independent Gekko text shaping probes: Core Text stops from gekko/text
// are compared against the rich_layout plan the Host publishes, so a wrong
// stop in either engine fails here. Expected bytes/offsets are hand-derived
// from the fixture strings.

import "core:testing"
import rl "../../rich_layout"
import NS "core:sys/darwin/Foundation"

import host ".."
import dv "../../document_view"
import text "../../../vendor/gekko/text"

@(test)
independent_line_stops_and_bidi_secondary_agree_with_plan :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	layout: Layout
	testing.expect_value(t, layout_init(&layout), Error.None)
	defer layout_destroy(&layout)

	// --- Japanese width: Gekko stop at UTF-16 offset 3 vs RL glyph extent.
	h: host.Host
	testing.expect_value(t, host.host_init(&h), host.Error.None)
	defer host.host_destroy(&h)
	testing.expect_value(t, host.bind(&h, dv.Text_Source{text = "こんにちは"}).err, host.Error.None)
	view, lerr := layout_host(&layout, &h, 300, 100)
	testing.expect_value(t, lerr, Error.None)
	rl_end := 0.0
	for piece, i in view.rows[0].pieces {
		for g, j in piece.glyphs {
			if g.bytes.from < 9 { // first three 3-byte scalars
				rl_end = max(rl_end, f64(rl.glyph_origin(view, 0, i, j).x + g.advance.x))
			}
		}
	}
	testing.expect(t, rl_end > 0)
	gt_line: text.Line
	if !testing.expect_value(t, text.line_init(&gt_line, "こんにちは", "Helvetica", 16), text.Error.None) {
		return
	}
	defer text.line_destroy(&gt_line)
	found_gt := false
	for stop in text.line_stops(&gt_line) {
		if stop.utf16_offset == 3 {
			found_gt = true
			testing.expectf(t, abs(stop.primary - rl_end) <= 0.01,
				"Gekko stop x=%v rl glyph end=%v", stop.primary, rl_end)
		}
	}
	testing.expect(t, found_gt)

	// The Hebrew run spans bytes [3,9). Both boundaries have two screen
	// positions, while byte 5 inside the run has only one.
	h2: host.Host
	testing.expect_value(t, host.host_init(&h2), host.Error.None)
	defer host.host_destroy(&h2)
	body := "ab אבג cd"
	testing.expect_value(t, host.bind(&h2, dv.Text_Source{text = body}).err, host.Error.None)
	bview, berr := layout_host(&layout, &h2, 300, 100)
	if !testing.expect_value(t, berr, Error.None) { return }
	gt2: text.Line
	if !testing.expect_value(t, text.line_init(&gt2, body, "Helvetica", 16), text.Error.None) { return }
	defer text.line_destroy(&gt2)
	stops := make([dynamic]host.Stop, 0, context.allocator)
	defer delete(stops)
	for p, i in bview.rows[0].positions {
		append(&stops, host.Stop{byte = p.offset, x = f64(p.x), secondary = p.secondary, ordinal = u32(i)})
	}
	boundaries, interior := 0, 0
	for stop in text.line_stops(&gt2) {
		if stop.byte_offset != 3 && stop.byte_offset != 9 && stop.byte_offset != 5 { continue }
		expected := stop.byte_offset != 5
		testing.expect_value(t, stop.has_secondary, expected)
		primary, secondary := 0, 0
		for pos in stops {
			if pos.byte != uint(stop.byte_offset) { continue }
			if pos.secondary {
				secondary += 1
				testing.expect(t, abs(stop.secondary - pos.x) < 0.01)
			} else {
				primary += 1
				testing.expect(t, abs(stop.primary - pos.x) < 0.01)
			}
		}
		testing.expect_value(t, primary, 1)
		testing.expect_value(t, secondary, 1 if expected else 0)
		if expected {
			boundaries += 1
			testing.expect(t, stop.secondary > stop.primary)
			// Both endpoints share x, so the smaller byte wins the tie.
			picked, ok := host.choose_stop(stops[:], stop.secondary)
			testing.expect(t, ok && stops[picked].byte == 3 && stops[picked].secondary)
		} else {
			interior += 1
		}
	}
	testing.expect(t, boundaries == 2 && interior == 1)
}
