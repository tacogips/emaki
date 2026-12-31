#+test
#+build darwin
package emaki_workspace_host

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

import "../composer"
import "../editor"
import "../recovery"
import rh "../recovery_host"
import rc "../rich_commands"
import codec "../rich_codec"
import re "../rich_editor"
import "../strip"
import sw "../strip_window"
import ime "../../vendor/gekko/ime"
import "./code_ime"

@(private)
recovery_specs :: proc() -> [4]Pane_Spec {
	width := strip.proportion(1, 2)
	return {{kind = .Code, title = "Code", width = width}, {kind = .Rich, title = "Rich", width = width},
		{kind = .Stream, title = "Stream", width = width}, {kind = .Document, title = "Document", width = width}}
}

@(test)
workspace_recovery_process :: proc(t: ^testing.T) {
	mode := os.get_env("EMAKI_RECOVERY_CASE", context.temp_allocator)
	if mode == "" do return
	root := os.get_env("RAVEN_RUN_DIR", context.temp_allocator)
	specs := recovery_specs()
	ws: Workspace
	if !testing.expect_value(t, init(&ws, {recovery = {base = root, below = "records"}}, specs[:]), Error.None) do return
	defer destroy(&ws)
	_, code_err := editor.engine_insert_text(&ws.boxes[0].eng, "aé日\n")
	testing.expect_value(t, code_err, editor.Error.None)
	rich := &ws.boxes[1].panel
	rich.focused = true
	testing.expect_value(t, re.dispatch(rich, {kind = .Insert, text = "aé日\n"}).err, re.Error.None)
	stream := &ws.boxes[2].stream.controller
	composer.controller_set_focus(stream, true)
	_, stream_err := composer.controller_insert(stream, "aé日\n")
	testing.expect_value(t, stream_err, composer.Edit_Error.None)
	if mode == "fatal" {
		app: sw.App
		app.cfg.user = &ws
		workspace_close(nil, &app, {}, .Requested)
		return
	}
	fmt.println("RECOVERY_READY")
	start := time.tick_now()
	for time.tick_since(start) < 8 * time.Second {
		workspace_recovery_tick(&ws, i64(time.tick_since(start)))
		time.sleep(100 * time.Millisecond)
	}
	testing.expect(t, false, "the parent never killed its child")
}

@(test)
workspace_restore_without_taking_focus :: proc(t: ^testing.T) {
	root := os.get_env("RAVEN_RUN_DIR", context.temp_allocator)
	if root == "" do return
	dir, err := os.make_directory_temp(root, "ws-restore-XXXXXX", context.temp_allocator)
	if !testing.expect_value(t, err, nil) do return
	defer os.remove_all(dir)
	for focus in 0..<4 {
		specs := recovery_specs()
		ws: Workspace
		if !testing.expect_value(t, init(&ws, {recovery = {base = dir, below = "records"}}, specs[:]), Error.None) do return
		defer destroy(&ws)
		for b, i in ws.boxes[:ws.nboxes] do b.focused = i == focus
		composer.controller_set_focus(&ws.boxes[2].stream.controller, focus == 2)
		if !testing.expect_value(t, recovery.flush(&ws.recovery.guard.keeper, 5_000_000_000), recovery.Error.None) do return
		for &p in ws.recovery.panes[:ws.recovery.count] {
			p.pending.ref.len = 37
			p.pending.committed = "aé日\n"
			if p.key.kind == rh.KIND_RICH {
				p.pending.committed = "{\"format\":\"emaki-doc-v1\",\"docFormat\":\"rich\",\"language\":null,\"text\":\"abc\",\"spans\":[],\"blocks\":[],\"elements\":[],\"canvases\":[]}"
				p.pending.marked, p.pending.mark_from, p.pending.mark_to = "かな", 1, 2
			}
		}
		recovery_apply(&ws)
		testing.expect_value(t, editor.engine_text(&ws.boxes[0].eng), "aé日\n")
		testing.expect_value(t, rc.text(&ws.boxes[1].panel.cmds), "aかなc")
		testing.expect_value(t, composer.controller_draft(&ws.boxes[2].stream.controller), "aé日\n")
		for b, i in ws.boxes[:ws.nboxes] do testing.expect_value(t, b.focused, i == focus)
	}
}

@(test)
workspace_mark_ranges :: proc(t: ^testing.T) {
	specs := recovery_specs()
	ws: Workspace
	if !testing.expect_value(t, init(&ws, {}, specs[:]), Error.None) do return
	defer destroy(&ws)
	code, rich, stream := ws.boxes[0], ws.boxes[1], ws.boxes[2]
	rich.panel.focused = true
	composer.controller_set_focus(&stream.stream.controller, true)
	_, code_err := editor.engine_insert_text(&code.eng, "abc")
	_, stream_err := composer.controller_insert(&stream.stream.controller, "abc")
	testing.expect_value(t, code_err, editor.Error.None)
	testing.expect_value(t, stream_err, composer.Edit_Error.None)
	testing.expect_value(t, re.dispatch(&rich.panel, {kind = .Insert, text = "abc"}).err, re.Error.None)
	if !testing.expect_value(t, code_ime.init(&code.ime, &code.eng, code, {}, context.allocator), ime.Error.None) do return
	code_ime.publish(&code.ime)
	defer code_ime.released(&code.ime)
	cases := [?]struct {from, to: int}{{0, 0}, {1, 1}, {3, 3}, {1, 2}}
	for c in cases {
		if !testing.expect_value(t, code_ime.mark(&code.ime, code_ime.capture(&code.ime), "かな", {2, 0}, {uint(c.from), uint(c.to - c.from)}), code_ime.Refusal.None) do return
		mark, from, to, active := code_ime.unsettled(&code.ime)
		testing.expect(t, active)
		testing.expect_value(t, mark, "かな")
		testing.expect_value(t, from, c.from)
		testing.expect_value(t, to, c.to)
		testing.expect_value(t, editor.engine_text(&code.eng), "abc")
		_ = code_ime.cancel(&code.ime, code_ime.capture(&code.ime))
		if !testing.expect_value(t, composer.controller_set_marked(&stream.stream.controller, "かな", {6, 6}, true, uint(c.from), uint(c.to)), composer.Edit_Error.None) do return
		target := rc.Optional_Range{true, {uint(c.from), uint(c.to)}}
		if !testing.expect_value(t, re.dispatch(&rich.panel, {kind = .Mark, text = "かな", target = target}).err, re.Error.None) do return
		for i in 1..=2 {
			pane := Recovery_Pane{ws = &ws, index = i}
			snapshot: recovery.Snapshot
			if !testing.expect_value(t, workspace_capture(&pane, &snapshot, context.allocator), recovery.Capture.Ready) do return
			defer recovery.snapshot_destroy(&snapshot, context.allocator)
			testing.expect_value(t, snapshot.marked, "かな")
			testing.expect_value(t, snapshot.mark_from, c.from)
			testing.expect_value(t, snapshot.mark_to, c.to)
			if i == 2 {
				testing.expect_value(t, snapshot.committed, "abc")
				testing.expect(t, composer.controller_marked(&stream.stream.controller))
			} else {
				body, ok := snapshot.encode(snapshot.data, context.allocator)
				if !testing.expect(t, ok) do return
				defer delete(body)
				env: codec.Doc_Envelope
				defer codec.destroy(&env)
				testing.expect_value(t, codec.decode(&env, body).code, codec.Error.None)
				testing.expect_value(t, codec.view(&env).text, "abc")
				testing.expect(t, rich.panel.comp.active)
			}
		}
		composer.controller_cancel_preedit(&stream.stream.controller)
		_ = re.dispatch(&rich.panel, {kind = .Cancel})
	}
}

@(test)
workspace_recovery_releases_timer :: proc(t: ^testing.T) {
	if os.get_env("RAVEN_RUN_DIR", context.temp_allocator) == "" do return
	exe, err := os.get_executable_path(context.temp_allocator)
	if !testing.expect_value(t, err, nil) do return
	env, env_err := os.environ(context.temp_allocator)
	if !testing.expect_value(t, env_err, nil) do return
	entries, alloc_err := make([dynamic]string, 0, len(env) + 1, context.temp_allocator)
	if !testing.expect_value(t, alloc_err, nil) do return
	for v in env {
		if !strings.has_prefix(v, "EMAKI_INERT_CLOSE_CASE=") do append(&entries, v)
	}
	append(&entries, "EMAKI_INERT_CLOSE_CASE=recovery")
	command := [2]string{exe, "-tests:emaki_workspace_host.inert_close_child"}
	state, out, stderr, child_err := os.process_exec({command = command[:], env = entries[:]}, context.temp_allocator)
	if !testing.expect_value(t, child_err, nil) do return
	testing.expectf(t, state.exited && state.exit_code == 0 && !strings.contains(string(stderr), "WORKSPACE_CLOSE_FATAL"),
		"workspace close exit %d\n%s%s", state.exit_code, string(out), string(stderr))
}
