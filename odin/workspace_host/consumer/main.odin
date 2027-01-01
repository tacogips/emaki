#+build darwin
package main

import "core:fmt"
import rh "emaki:recovery_host"
import demo "./demo"
import pdf "emaki:pdf_source"
import "core:os"
import "core:strings"
import host "emaki:workspace_host"
import page "emaki:page"
import opt "./options"
import scans "emaki:scan_reader"

main :: proc() {
	when host.TEARDOWN_FIXTURE {
		os.exit(teardown(os.args[1:]))
	} else {
		os.exit(run(os.args[1:]))
	}
}

run :: proc(args: []string) -> int {
	opts, valid := opt.parse(args)
	if !valid {
		fmt.eprintln("usage: workspace [--focus TITLE] [--vim] [--wrap] [--video PATH] [--images DIR] [--library PATH]... [--smoke | --offscreen] [--] [FILE]")
		fmt.eprintln("FILE is read once. The workspace never writes it.")
		return 2
	}
	// A relative movie name joins the working directory without cleaning, so that
	// symbolic links keep their meaning.
	movie_buffer: string
	defer delete(movie_buffer)
	if opts.video != "" && opts.video[0] != '/' {
		full, ok := movie_absolute(opts.video)
		if !ok {
			fmt.eprintln("cannot open video: the working directory or the name cannot be used")
			return 1
		}
		movie_buffer, opts.video = full, full
	}
	if opts.video != "" && !movie_readable(opts.video) {
		fmt.eprintln("cannot open video: it must be a readable local regular file and not a symlink")
		return 1
	}
	// An explicit scans request that cannot open fails before any window or other source.
	// The source outlives every workspace below and is closed last.
	scan_source: scans.Source
	if opts.images != "" {
		opened, ok := open_scans(opts.images)
		if !ok {return 1}
		scan_source = opened
	}
	defer if opts.images != "" {scans.close(&scan_source)}
	scratch: []u8
	if opts.path != "" {scratch = make([]u8, opt.MAX_BYTES+1)}
	defer delete(scratch)
	base, err := pane_inputs(opts, scratch, opts.libraries[:opts.library_count])
	if err != .None {
		fmt.eprintfln("cannot read source: %v", err)
		return 1
	}
	storage: [host.MAX_PANES]host.Pane_Spec
	copy(storage[:],base[:])
	specs := storage[:len(base)]
	doc: pdf.Source
	reading := opts.mode == .Interactive || book_requested(opts.focus)
	if reading {
		src, open_err, resource := demo.open()
		if open_err == .None && resource == .None {
			doc = src
			storage[1].doc_text = demo.MARKDOWN
			storage[2].rich_text = demo.RICH
			storage[len(base)] = {kind=.Reader,title="Reader",width=base[0].width}
			storage[len(base)+1] = {kind=.Catalog,title="Catalog",width=base[0].width}
			specs = storage[:len(base)+2]
		} else {
			fmt.eprintfln("PDF unavailable: %v %v", open_err, resource)
			if opts.mode == .Smoke || book_requested(opts.focus) {return 1}
		}
	}
	defer if doc.state != nil {pdf.close(&doc)}
	if opts.images != "" {
		storage[len(specs)] = {kind=.Scans,title="Scans",width=base[0].width}
		specs = storage[:len(specs)+1]
	}
	if opts.mode == .Interactive {specs = interactive_specs(storage[:],len(specs))}
	// A typed title matches a pane without case. The pane's own title is passed on.
	for spec in specs {
		if opt.equal_ascii_fold(opts.focus, spec.title) {
			opts.focus = spec.title
			break
		}
	}
	if opts.focus != "" {
		known := false
		for spec in specs {known = known || spec.title == opts.focus}
		if !known {fmt.eprintfln("unknown pane %q, opening Code", opts.focus)}
	}
	scan_pages: page.Page_Source
	if opts.images != "" {scan_pages = scans.source(scan_source)}
	if opts.mode == .Offscreen {
		// A mixed request runs every driver, so no requested source is skipped.
		if opts.video != "" && !video_offscreen(specs,opts.focus,opts.video,&doc,scan_pages) {return 1}
		if opts.images != "" {
			if !scans_offscreen(specs,opts.focus,&doc,scan_source) {return 1}
		} else if reading {
			if doc.state == nil || !book_offscreen(specs,opts.focus,&doc) {return 1}
		} else if opts.video == "" {
			if !offscreen(specs,opts.focus) {return 1}
		}
		fmt.println("WORKSPACE_HOST_CONSUMER_OK")
		return 0
	}
	smoke: Smoke
	ws: host.Workspace
	// The smoke run is a scripted driver and keeps the plain Rich pane.
	cfg := consumer_config(opts.focus,opts.video,&doc,scan_pages)
	recovery_path_buf: [4096]u8
	code_path_storage: string
	defer delete(code_path_storage)
	if opts.mode == .Interactive {
		cfg = interactive_config(opts.focus,opts.video,&doc,scan_pages)
		cfg.recovery, _ = rh.user_config(recovery_path_buf[:])
		cfg.code_path = opts.path
		if opts.path != "" && opts.path[0] != '/' {
			full, ok := movie_absolute(opts.path)
			if ok {code_path_storage, cfg.code_path = full, full}
		}
	}
	cfg.user = &smoke
	echo: Echo
	echo_init(&echo,&ws)
	defer echo_destroy(&echo)
	cfg.observer = {user = &echo, stream_submitted = echo_submitted, stream_service = echo_service}
	if opts.mode == .Smoke {cfg.clipboard = probe_board(&smoke.board)}
	if e := host.init(&ws, cfg, specs[:]); e != .None {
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
		if reading {
			window.tick = book_tick
			window.smoke_installer = nil
			window.smoke_frame = nil
		}
	}
	report, ok := host.run_window(&ws,window)
	if host.destroy(&ws) != .None || !ok {return 1}
	if window.smoke {
		if !smoke.complete || report.submitted == 0 || report.submitted != report.finished || report.failed != 0 || report.released != len(specs) {return 1}
		fmt.printfln("WORKSPACE_LIVE_OK panes=%d submitted=%d finished=%d failed=%d released=%d",len(specs),report.submitted,report.finished,report.failed,report.released)
	}
	return 0
}

// The absolute form of a relative movie name. The caller owns the result.
movie_absolute :: proc(path: string) -> (string, bool) {
	cwd, cwd_err := os.get_working_directory(context.allocator)
	if cwd_err != nil {return "", false}
	defer delete(cwd)
	full, err := strings.concatenate({cwd, "/", path})
	if err != nil || !opt.movie_path(full) {
		delete(full)
		return "", false
	}
	return full, true
}

when host.TEARDOWN_FIXTURE {
	teardown :: proc(args: []string) -> int {
		if len(args) != 1 || (args[0] != "commit" && args[0] != "early" && args[0] != "discard" && args[0] != "refuse" && args[0] != "timeout" && args[0] != "ime") {return 2}
		opts,_ := opt.parse(nil)
		opts.vim = true // the probe edits through Vim, as before the default changed
		specs,err := pane_inputs(opts,nil)
		if err != .None {return 1}
		specs[0],specs[1],specs[3] = specs[1],specs[3],specs[0]
		p := host.Teardown_Probe{discard=args[0]=="discard",fault=args[0]}
		ws: host.Workspace
		if host.init(&ws,{user=&p},specs[:]) != .None {return 1}
		report,ok := host.run_window(&ws,{title="Emaki teardown",width=980,height=640,smoke=true,tick=host.teardown_tick,inert_required={.Init,.Service,.Draw,.Close}})
		clear := ws.close_returned && ws.destroys == 5 && ws.app == nil && !ws.attached
		freed := host.destroy(&ws)
		fmt.eprintfln("WORKSPACE_OBS final ok=%v clean=%v cleanup=%v steps=%d cancels=%d retired=%d checks=%d released=%d bad=%v",
		              ok,clear,freed,p.step,p.cancels,p.retired,p.checks,report.released,p.bad)
		if !ok || !clear || freed != .None || p.bad || p.step != 10 || p.checks != 2 ||
		   p.permission != {1,1,1,1,1} || p.released != p.permission || p.destroyed != {1,1,1,1,1} ||
		   report.submitted != report.finished || report.submitted != int(p.seq)-int(p.discard) {return 1}
		fmt.printfln("WORKSPACE_TEARDOWN_OK %s seq=%d submitted=%d finished=%d failed=%d steps=%d cancels=%d retired=%d checks=%d released=%d",
			args[0],p.seq,report.submitted,report.finished,report.failed,p.step,p.cancels,p.retired,p.checks,report.released)
		return 0
	}
}
