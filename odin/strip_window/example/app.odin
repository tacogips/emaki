#+build darwin
package emaki_strip_window_example

// The example composition: alternating editor and canvas columns (enough to force
// Offscreen and Overscan), argument parsing and the finite --smoke driver. The host library
// knows nothing about either pane kind.

import "core:fmt"
import "core:strings"
import strip "../../strip"
import ctl "../../strip_controller"
import sw ".."
import window "../../../vendor/gekko/window"

WINDOW_TITLE :: "Carousel"
WINDOW_WIDTH :: 960.0
WINDOW_HEIGHT :: 600.0
COLUMNS :: 8
EDITOR_SEED :: "Hello\nsecond line\n"

Pane_Entry :: struct {
	id:     sw.Pane_Id,
	canvas: bool,
	editor: ^Editor_Pane,
	draw:   ^Canvas_Pane,
}

Example :: struct {
	entries: [COLUMNS]Pane_Entry,
	count:   int,
	smoke:   Smoke,
	do_smoke: bool,
}

Cli :: struct {
	smoke: bool,
	ok:    bool,
	msg:   string,
}

// Pure argument validation. `args` includes the program name.
parse_cli :: proc(args: []string) -> (cli: Cli) {
	rest := args
	if len(rest) > 0 {
		rest = rest[1:]
	}
	for a in rest {
		if a == "--smoke" {
			if cli.smoke {
				cli.msg = "duplicate --smoke"
				return
			}
			cli.smoke = true
			continue
		}
		cli.msg = "unknown option"
		return
	}
	cli.ok = true
	return
}

// Registers COLUMNS panes after the renderer and painters exist, then focuses the first.
setup :: proc(app: ^sw.App, user: rawptr) -> bool {
	ex := (^Example)(user)
	h := &app.host
	for i in 0 ..< COLUMNS {
		is_canvas := i % 2 == 1
		title := fmt.tprintf("%s %d", "描画" if is_canvas else "編集", i + 1)
		reg := sw.Registration {
			kind  = ctl.Pane_Kind.Draw_Canvas if is_canvas else ctl.Pane_Kind.Code_Editor,
			title = title,
			width = strip.proportion(1, 3),
		}
		entry := Pane_Entry {
			canvas = is_canvas,
		}
		if is_canvas {
			entry.draw = canvas_pane_new(app.renderer, &app.tp)
			if entry.draw == nil {
				return false
			}
			reg.user = entry.draw
			reg.ops = canvas_ops()
		} else {
			entry.editor = editor_pane_new(EDITOR_SEED)
			if entry.editor == nil {
				return false
			}
			reg.user = entry.editor
			reg.ops = editor_ops()
		}
		id, st := sw.host_add_pane(h, reg, sw.now_ms(app))
		if st != .Ok {
			// Rejected: ownership stays here.
			if is_canvas {
				canvas_destroy(0, entry.draw)
			} else {
				editor_destroy(0, entry.editor)
			}
			return false
		}
		entry.id = id
		ex.entries[ex.count] = entry
		ex.count += 1
	}
	return sw.host_command(h, strip.cmd_focus_column(0), sw.now_ms(app)) == .Ok
}

entry_editor :: proc(ex: ^Example) -> ^Editor_Pane {
	return ex.entries[0].editor
}

entry_canvas :: proc(ex: ^Example) -> ^Canvas_Pane {
	return ex.entries[1].draw
}

// Process entry: returns the exit status (0 clean, 1 failure, 2 invalid arguments).
run_app :: proc(args: []string) -> int {
	cli := parse_cli(args)
	if !cli.ok {
		fmt.eprintfln("strip-window: %s", cli.msg)
		fmt.eprintln("usage: strip-window [--smoke]")
		return 2
	}
	ex := new(Example)
	if ex == nil {
		fmt.eprintln("strip-window: out of memory")
		return 1
	}
	ex.do_smoke = cli.smoke
	cfg := sw.Run_Config {
		title   = WINDOW_TITLE,
		width   = WINDOW_WIDTH,
		height  = WINDOW_HEIGHT,
		host    = sw.host_default_config(),
		smoke   = cli.smoke,
		user    = ex,
		setup   = setup,
		verdict = verdict,
	}
	if cli.smoke {
		cfg.tick = smoke_tick
	}
	status := sw.run(cfg)
	free(ex)
	return status
}

smoke_ids :: proc(app: ^sw.App) -> string {
	sb: strings.Builder
	strings.builder_init(&sb, context.temp_allocator)
	buf: [COLUMNS]sw.Pane_Id
	n, st := ctl.pane_ids(&app.host.ctl, buf[:])
	if st != .Ok {
		return "?"
	}
	for i in 0 ..< n {
		if i > 0 {
			strings.write_string(&sb, ",")
		}
		fmt.sbprintf(&sb, "%d", buf[i])
	}
	return strings.to_string(sb)
}

// Final judgement. Prints the deterministic semantic result and the measured counters.
verdict :: proc(app: ^sw.App, user: rawptr, r: window.Result) -> bool {
	ex := (^Example)(user)
	if !ex.do_smoke {
		return true
	}
	return smoke_verdict(app, ex, r)
}
