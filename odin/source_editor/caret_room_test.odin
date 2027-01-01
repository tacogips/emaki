#+build darwin
#+test
package emaki_source_editor

import "core:slice"
import "core:testing"
import ed "../rich_editor"
import rp "../rich_paint"
import gt "../../vendor/gekko/gputest"
import text "../../vendor/gekko/text"

@(test)
gutter_is_the_hosts_choice :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(t, &f, "H") {return}
	defer fixture_close(t, &f)
	config := f.source.config
	config.line_numbers = false
	testing.expect_value(t, set_config(&f.source, config), ed.Error.None)
	if !fixture_sample(t, &f) {return}
	p := frame(&f.source)
	testing.expect(t, p.gutter.width == 0 && p.text.x == AREA.x)

	device: gt.Fixture
	if !testing.expect_value(t, gt.init(&device), gt.Status.Ok) {return}
	defer testing.expect_value(t, gt.destroy(&device), gt.Status.Ok)
	r := gt.renderer(&device)
	tp: text.Painter
	if !testing.expect_value(t, text.painter_init(&tp, r), text.Error.None) {return}
	defer text.painter_destroy(&tp)
	painter: rp.Painter
	if !testing.expect_value(t, rp.painter_init(&painter, r, &tp, context.allocator), rp.Error.None) {return}
	defer testing.expect_value(t, rp.painter_destroy(&painter), rp.Error.None)
	if !testing.expect(t, open_paint(&f.source, r)) {return}
	defer close_paint(&f.source)

	unnumbered, off_ok := render(t, &f, &device, &painter)
	if !off_ok {return}
	defer delete(unnumbered)
	config.line_numbers = true
	testing.expect_value(t, set_config(&f.source, config), ed.Error.None)
	if !fixture_sample(t, &f) {return}
	gutter := frame(&f.source).gutter
	testing.expect(t, gutter.width > 0)
	numbered, on_ok := render(t, &f, &device, &painter)
	if !on_ok {return}
	defer delete(numbered)

	blue_off, blue_on := 0, 0
	for y in int(gutter.y) ..< int(gutter.y + 20) {
		for x in int(gutter.x) ..< int(gutter.x + gutter.width) {
			i := 4 * (y * f.metrics.pixel_w + x)
			if int(unnumbered[i + 2]) - int(unnumbered[i]) > 25 {blue_off += 1}
			if int(numbered[i + 2]) - int(numbered[i]) > 25 {blue_on += 1}
		}
	}
	testing.expect(t, blue_off == 0 && blue_on > 0, "only the numbered viewport paints number ink")
}

@(test)
caret_room_keeps_gutter_clean :: proc(t: ^testing.T) {
	device: gt.Fixture
	if !testing.expect_value(t, gt.init(&device), gt.Status.Ok) {return}
	defer testing.expect_value(t, gt.destroy(&device), gt.Status.Ok)
	r := gt.renderer(&device)
	tp: text.Painter
	if !testing.expect_value(t, text.painter_init(&tp, r), text.Error.None) {return}
	defer text.painter_destroy(&tp)
	painter: rp.Painter
	if !testing.expect_value(t, rp.painter_init(&painter, r, &tp, context.allocator), rp.Error.None) {return}
	defer testing.expect_value(t, rp.painter_destroy(&painter), rp.Error.None)
	for scale in ([2]f64{1, 2}) {
		f: Fixture
		if !fixture_open(t, &f, "H", scale = scale) {return}
		defer fixture_close(t, &f)
		if !testing.expect(t, open_paint(&f.source, r)) {return}
		on, ok := render(t, &f, &device, &painter)
		if !ok {return}
		defer delete(on)
		f.panel.style.caret = {}
		if !fixture_sample(t, &f) {return}
		off, plain := render(t, &f, &device, &painter)
		if !plain {return}
		defer delete(off)
		p := frame(&f.source)
		changed := false
		for y in int(p.gutter.y * scale) ..< int((p.gutter.y + 20) * scale) {
			at := 4 * y * f.metrics.pixel_w
			first := at + 4 * int(p.gutter.x * scale)
			seam := at + 4 * int(p.text.x * scale)
			room := seam + 4 * int(2 * scale)
			testing.expect(t, slice.equal(on[first:seam], off[first:seam]))
			changed ||= !slice.equal(on[seam:room], off[seam:room])
		}
		testing.expect(t, changed, "caret actually painted in its reserved space")
	}
}
