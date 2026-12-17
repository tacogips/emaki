#+build darwin
#+test
package document_host_native

import "core:testing"
import host ".."
import dv "../../document_view"

@(test)
second_row_uses_utf16_and_reversed_byte_selection :: proc(t: ^testing.T) {
	h: host.Host
	testing.expect_value(t, host.host_init(&h), host.Error.None)
	defer host.host_destroy(&h)
	// The second row starts at UTF-16 offset 3 and UTF-8 byte 5.
	testing.expect_value(t, host.bind(&h, dv.Text_Source{text = "🙂\n日本語"}).err, host.Error.None)
	testing.expect_value(t, host.set_selection16(&h, {3, 2}, true).err, host.Error.None)
	layout: Layout
	testing.expect_value(t, layout_init(&layout), Error.None)
	defer layout_destroy(&layout)
	view, err := layout_host(&layout, &h, 200, 100)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	testing.expect_value(t, view.inputs.selection.anchor, uint(11))
	testing.expect_value(t, view.inputs.selection.head, uint(5))
	testing.expect(t, len(view.backgrounds) > 0)
	for bg in view.backgrounds {
		testing.expect(t, bg.rect.y >= LINE_HEIGHT)
	}
	index, hit := index_at_point(&layout, 0, 30)
	testing.expect(t, hit)
	testing.expect_value(t, index, 3)
	testing.expect_value(t, host.set_selection16(&h, {3, 0}, false).err, host.Error.None)
	fresh, next := layout_host(&layout, &h, 200, 100)
	testing.expect_value(t, next, Error.None)
	testing.expect_value(t, len(fresh.backgrounds), 0)
}
