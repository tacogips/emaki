#+test
package drawing

import "core:testing"

@(test)
revision_distinguishes_equal_history_depths :: proc(t: ^testing.T) {
	canvas: Canvas_Doc
	if !testing.expect_value(t, canvas_init(&canvas, 1, "revision"), Error.None) do return
	defer canvas_destroy(&canvas)
	first := revision(&canvas)
	_, err := add_shape(&canvas, Line{{0, 0}, {1, 1}}, {})
	if !testing.expect_value(t, err, Error.None) do return
	added := revision(&canvas)
	testing.expect(t, added != first && undo(&canvas))
	undone := revision(&canvas)
	id, err2 := add_shape(&canvas, Line{{0, 0}, {2, 2}}, {})
	if !testing.expect_value(t, err2, Error.None) do return
	testing.expect(t, revision(&canvas) != added && revision(&canvas) != undone)
	deleted, delete_err := delete_shape(&canvas, id)
	testing.expect(t, deleted && delete_err == .None)
	after_delete := revision(&canvas)
	testing.expect(t, undo(&canvas) && revision(&canvas) != after_delete)
	after_undo := revision(&canvas)
	testing.expect(t, redo(&canvas) && revision(&canvas) != after_undo)
}
