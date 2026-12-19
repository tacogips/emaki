#+build darwin
package main

import "core:fmt"
import "core:os"
import host "emaki:workspace_host"
import opt "./options"

main :: proc() {
	os.exit(run(os.args[1:]))
}

run :: proc(args: []string) -> int {
	opts, valid := opt.parse(args)
	if !valid {
		fmt.eprintln("usage: workspace [--focus TITLE] [--vim] [--smoke | --offscreen] [--] [FILE]")
		return 2
	}
	scratch: []u8
	if opts.path != "" {scratch = make([]u8, opt.MAX_BYTES+1)}
	defer delete(scratch)
	specs, err := pane_inputs(opts, scratch)
	if err != .None {
		fmt.eprintfln("cannot read source: %v", err)
		return 1
	}
	if opts.focus != "" {
		known := false
		for spec in specs {known = known || spec.title == opts.focus}
		if !known {fmt.eprintfln("unknown pane %q, opening Code", opts.focus)}
	}
	if opts.mode == .Offscreen {
		if !offscreen(specs[:],opts.focus) {return 1}
		fmt.println("WORKSPACE_HOST_CONSUMER_OK")
		return 0
	}
	smoke: Smoke
	ws: host.Workspace
	if e := host.init(&ws, {requested_title=opts.focus,user=&smoke}, specs[:]); e != .None {
		fmt.eprintfln("workspace initialization failed: %v", e)
		return 1
	}
	window := host.Window_Options{title="Emaki Workspace",width=1200,height=760,smoke=opts.mode == .Smoke}
	if window.smoke {
		// Keep the sample article taller than the viewport for the wheel check.
		window.width,window.height = 980,640
		window.tick = tick
		window.smoke_installer = smoke_install
		window.smoke_frame = smoke_frame
	}
	report, ok := host.run_window(&ws,window)
	if host.destroy(&ws) != .None || !ok {return 1}
	if window.smoke {
		// Keep the sample article taller than the viewport for the wheel check.
		window.width,window.height = 980,640
		if !smoke.complete || report.submitted == 0 || report.submitted != report.finished || report.failed != 0 || report.released != len(specs) {return 1}
		fmt.printfln("WORKSPACE_LIVE_OK panes=%d submitted=%d finished=%d failed=%d released=%d",len(specs),report.submitted,report.finished,report.failed,report.released)
	}
	return 0
}
