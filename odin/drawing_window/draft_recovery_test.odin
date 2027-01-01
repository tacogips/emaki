#+test
#+build darwin
package emaki_drawing_window

import "core:fmt"
import "core:os"
import "core:testing"
import "core:time"

import "../recovery"
import rh "../recovery_host"
import codec "../rich_codec"

@(test)
drawing_recovery_camera_only :: proc(t: ^testing.T) {
	root := os.get_env("RAVEN_RUN_DIR", context.temp_allocator)
	if root == "" do return
	dir, err := os.make_directory_temp(root, "draw-camera-XXXXXX", context.temp_allocator)
	if !testing.expect_value(t, err, nil) do return
	defer os.remove_all(dir)
	h, ok := host_make_demo(false)
	if !testing.expect(t, ok) do return
	defer host_free(h)
	rh.guard_open(&h.recovery.guard, {base = dir, below = "records"})
	defer drawing_recovery_close(h)
	drawing_recovery_bind(h)
	before := probe_of(h)
	old := h.recovery.generation
	model_generation := h.lc.gen
	h.doc.live[0].camera.pan_x += 30
	h.doc.live[0].camera.zoom *= 2
	host_after(h, before, {})
	testing.expect_value(t, h.lc.gen, model_generation)
	testing.expect(t, h.recovery.generation > old)
	if !testing.expect_value(t, recovery.flush(&h.recovery.guard.keeper, 2_000_000_000), recovery.Error.None) do return
	testing.expect(t, drawing_recovery_close(h))
	store: recovery.Store
	defer recovery.close(&store)
	if !testing.expect_value(t, recovery.open(&store, dir, "records"), recovery.Error.None) do return
	found, find_err := recovery.find(&store, "drawing", nil, 1)
	defer recovery.found_destroy(&found)
	if !testing.expect(t, find_err == .None && len(found.records) == 1) do return
	env: codec.Doc_Envelope
	defer codec.destroy(&env)
	if !testing.expect_value(t, codec.decode(&env, found.records[0].committed).code, codec.Error.None) do return
	doc := codec.view(&env)
	testing.expect_value(t, doc.canvases[0].camera.pan_x, h.doc.live[0].camera.pan_x)
	testing.expect_value(t, doc.canvases[0].camera.zoom, h.doc.live[0].camera.zoom)
}

@(test)
drawing_recovery_process :: proc(t: ^testing.T) {
	mode := os.get_env("EMAKI_RECOVERY_CASE", context.temp_allocator)
	if mode == "" do return
	root := os.get_env("RAVEN_RUN_DIR", context.temp_allocator)
	h, ok := host_make_demo(false)
	if !testing.expect(t, ok) do return
	defer host_free(h)
	rh.guard_open(&h.recovery.guard, {base = root, below = "records"})
	defer drawing_recovery_close(h)
	drawing_recovery_bind(h)
	next := doc_view(&h.doc)
	next.text = "aé日\n"
	bytes: codec.Encoded
	defer codec.encoded_destroy(&bytes)
	if !testing.expect_value(t, codec.encode(&bytes, next).code, codec.Error.None) do return
	before := probe_of(h)
	if !testing.expect_value(t, doc_adopt(&h.doc, codec.json(&bytes)), Load_Error.None) do return
	host_after(h, before, {events = {.Changed, .Redraw}})
	if mode == "fatal" {
		host_close(nil, h, {}, .Requested)
		return
	}
	fmt.println("RECOVERY_READY")
	start := time.tick_now()
	for time.tick_since(start) < 8 * time.Second {
		recovery.tick(&h.recovery.guard.keeper, i64(time.tick_since(start)))
		time.sleep(100 * time.Millisecond)
	}
	testing.expect(t, false, "the parent never killed its child")
}
