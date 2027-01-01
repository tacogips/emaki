#+test
#+build darwin
package file_window

import "core:fmt"
import "core:os"
import "core:testing"
import ed "../editor"
import fe "../file_editor"

_ :: fmt
_ :: os
_ :: testing
_ :: ed
_ :: fe

when #config(ODIN_TEST_INLINE, false) {
	// lifetime: the process owns this window and the choices it calls.
	@(private = "file")
	mark_fixture: struct {
		window: File_Window,
		asked: int,
		answer: fe.Choice,
		path: string,
	}

	@(private = "file")
	open_mark_fixture :: proc(t: ^testing.T, root: string, path := "") -> bool {
		mark_fixture.asked, mark_fixture.answer, mark_fixture.path = 0, .Decline, path
		return testing.expect_value(t, window_open(&mark_fixture.window, {
			root = root,
			hidden = true,
			choices = {
				confirm_discard = proc(_: rawptr) -> fe.Choice {
					mark_fixture.asked += 1
					return mark_fixture.answer
				},
				pick_save = proc(_: rawptr, _: string) -> fe.Pick {
					return {mark_fixture.path, .Picked}
				},
				confirm_save_path = proc(_: rawptr, _: string) -> fe.Choice {return .Accept},
			},
		}), Open_Error.None)
	}

	@(private = "file")
	close_mark_fixture :: proc(t: ^testing.T) {
		w := &mark_fixture.window
		if w.phase == .Live {
			mark_fixture.answer = .Accept
			window_unmark(w)
			testing.expect(t, window_invoke(w, .Close))
		}
		testing.expect_value(t, window_destroy(w), Destroy_Error.None)
		mark_fixture.path = ""
	}

	@(test)
	quit_while_marked :: proc(t: ^testing.T) {
		root := os.get_env("RAVEN_RUN_DIR", context.temp_allocator)
		for command in ([3]Command{.Quit, .Close, .New}) {
			if !open_mark_fixture(t, root) {return}
			defer close_mark_fixture(t)
			w := &mark_fixture.window
			window_insert(w, "ab")
			window_select(w, 1, 0)
			window_mark(w, "かな")
			if !testing.expect(t, window_has_marked(w)) {return}
			for expected in 1 ..= 2 {
				testing.expect(t, window_invoke(w, command))
				testing.expect_value(t, mark_fixture.asked, expected)
				testing.expect_value(t, w.phase, Phase.Live)
				testing.expect(t, !window_has_marked(w))
				testing.expect_value(t, window_text(w), "aかなb")
				testing.expect_value(t, ed.engine_text(fe.session_engine(&w.session)), "aかなb")
				loc, length := window_selection(w)
				testing.expect(t, loc == 3 && length == 0)
			}
			mark_fixture.answer = .Accept
			window_unmark(w)
			testing.expect(t, window_invoke(w, .Quit))
			testing.expect_value(t, w.phase, Phase.Closing)
		}
	}

	@(test)
	save_while_marked :: proc(t: ^testing.T) {
		root := os.get_env("RAVEN_RUN_DIR", context.temp_allocator)
		path := fmt.tprintf("%s/marked-file.txt", root)
		if !open_mark_fixture(t, root, path) {return}
		defer close_mark_fixture(t)
		w := &mark_fixture.window
		window_mark(w, "かな")
		if !testing.expect(t, window_has_marked(w)) {return}
		testing.expect(t, window_invoke(w, .Save))
		testing.expect(t, !window_has_marked(w))
		data, err := os.read_entire_file(path, context.temp_allocator)
		testing.expect_value(t, err, nil)
		testing.expect_value(t, string(data), "かな")
	}

	@(test)
	select_all_keeps_mark :: proc(t: ^testing.T) {
		root := os.get_env("RAVEN_RUN_DIR", context.temp_allocator)
		if !open_mark_fixture(t, root) {return}
		defer close_mark_fixture(t)
		w := &mark_fixture.window
		window_insert(w, "ab")
		window_select(w, 1, 0)
		window_mark(w, "かな")
		if !testing.expect(t, window_has_marked(w)) {return}
		loc, length := window_selection(w)
		window_select_all(w)
		testing.expect(t, window_has_marked(w))
		after_loc, after_length := window_selection(w)
		testing.expect(t, after_loc == loc && after_length == length)
		window_unmark(w)
		window_select_all(w)
		after_loc, after_length = window_selection(w)
		testing.expect(t, after_loc == 0 && after_length == 4)
	}
}
