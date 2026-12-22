#+build darwin
package main

import "core:fmt"
import demo "./demo"
import pdf "emaki:pdf_source"
import "core:os"
import host "emaki:workspace_host"
import opt "./options"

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
		fmt.eprintln("usage: workspace [--focus TITLE] [--vim] [--video PATH] [--smoke | --offscreen] [--] [FILE]")
		return 2
	}
	if opts.video != "" && !movie_readable(opts.video) {
		fmt.eprintln("cannot open video: it must be a readable local regular file and not a symlink")
		return 1
	}
	scratch: []u8
	if opts.path != "" {scratch = make([]u8, opt.MAX_BYTES+1)}
	defer delete(scratch)
	base, err := pane_inputs(opts, scratch)
	if err != .None {
		fmt.eprintfln("cannot read source: %v", err)
		return 1
	}
	storage: [host.MAX_PANES]host.Pane_Spec
	copy(storage[:],base[:])
	specs := storage[:len(base)]
	doc: pdf.Source
	reading := opts.mode == .Interactive || (opts.focus == "Reader" || opts.focus == "Catalog")
	if reading {
		src, open_err, resource := demo.open()
		if open_err == .None && resource == .None {
			doc = src
			storage[1].doc_text = demo.MARKDOWN
			storage[2].rich_text = demo.RICH
			storage[len(base)] = {kind=.Reader,title="Reader",width=base[0].width}
			storage[len(base)+1] = {kind=.Catalog,title="Catalog",width=base[0].width}
			specs = storage[:]
		} else {
			fmt.eprintfln("PDF unavailable: %v %v", open_err, resource)
			if opts.mode == .Smoke {return 1}
		}
	}
	defer if doc.state != nil {pdf.close(&doc)}
	if opts.focus != "" {
		known := false
		for spec in specs {known = known || spec.title == opts.focus}
		if !known {fmt.eprintfln("unknown pane %q, opening Code", opts.focus)}
	}
	if opts.mode == .Offscreen {
		if opts.video != "" {
			if !video_offscreen(specs,opts.video,opts.focus) {return 1}
		} else if reading {
			if doc.state == nil || !book_offscreen(specs,&doc) {return 1}
		} else if !offscreen(specs[:],opts.focus) {return 1}
		fmt.println("WORKSPACE_HOST_CONSUMER_OK")
		return 0
	}
	smoke: Smoke
	ws: host.Workspace
	cfg := host.Config{requested_title=opts.focus,user=&smoke,video=opts.video}
	if doc.state != nil {cfg.book = pdf.page_source(doc); cfg.embeds = demo.provider(&doc)}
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

when host.TEARDOWN_FIXTURE {
	teardown :: proc(args: []string) -> int {
		if len(args) != 1 || (args[0] != "commit" && args[0] != "early" && args[0] != "discard" && args[0] != "refuse" && args[0] != "timeout" && args[0] != "ime") {return 2}
		opts,_ := opt.parse(nil)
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
