#+build darwin
package main

import "core:fmt"
import "core:os"
import pdf "emaki:pdf_source"
import demo "../consumer/demo"
import host "emaki:workspace_host"
import strip "emaki:strip"
import va "emaki:view_access"
import win "../../../vendor/gekko/window"

main :: proc() {
	if len(os.args) != 2 || (os.args[1] != "preinit" && os.args[1] != "partial" && os.args[1] != "reader") {os.exit(2)}
	if !exercise(os.args[1] != "preinit",os.args[1] == "reader") {os.exit(1)}
	fmt.println("WORKSPACE_STARTUP_OK",os.args[1])
}

exercise :: proc(partial,reader: bool) -> bool {
	probe := host.Startup_Probe{partial=partial}
	win.fake_init(&probe.fake)
	defer win.fake_destroy(&probe.fake)
	probe.fake.fail_slot,probe.fake.fail_acquire = .Block,true
	specs := [?]host.Pane_Spec{
		{kind=.Rich,title="Rich",rich_text="入力",width=strip.proportion(1,2)},
		{kind=.Draw,title="Draw",width=strip.proportion(1,2)},
		{kind=.Document,title="Document",doc_text="Owned",width=strip.proportion(1,2)},
	}
	ws: host.Workspace
	cfg: host.Config
	// Both partial and reader run the native setup-refusal path.
	if partial {cfg.rich_editing = true}
	doc: pdf.Source
	if reader {
		src,e,res := demo.open()
		if e != .None || res != .None {return false}
		doc = src
		cfg.book = pdf.page_source(doc)
		specs[1] = {kind=.Reader,title="Reader",width=strip.proportion(1,2)}
		specs[2] = {kind=.Catalog,title="Catalog",width=strip.proportion(1,2)}
		probe.stop_after = 1
	}
	defer if doc.state != nil {pdf.close(&doc)}
	if host.init(&ws,cfg,specs[:]) != .None {return false}
	ws.startup = &probe
	options := host.Window_Options{title="Emaki startup",width=800,height=600,smoke=true}
	// The native cases reach init and close even though init is rejected. The
	// recording backend never creates a native window to observe.
	if partial {options.inert_required = {.Init,.Close}}
	report,ok := host.run_window(&ws,options)
	stopped := !va.is_open(&ws.access) && !ws.book.live && !ws.book.gpu.ready && ws.book.pages.self == nil && ws.closed && ws.st.stopped && !ws.attached && ws.app == nil
	freed := host.destroy(&ws)
	fmt.eprintfln("startup failure=%v setup_error=%v init=%d setup=%d accepted=%d close=%d fallback=%d session_free=%d live_release=%d permission=%v local=%v entry=%v exit=%v returned=%v stopped=%v cleanup=%v",
		report.window_failure,report.first_err,probe.inits,probe.setups,probe.accepted,probe.closes,probe.fallbacks,
		probe.sessions_freed,probe.released_live,probe.permissions,probe.local,probe.entry,probe.exit,probe.returned,stopped,freed)
	if ok || !stopped || freed != .None || report.cleanup_failed || !probe.returned || probe.sessions_freed != 1 ||
	   report.submitted != 0 || report.finished != 0 || report.failed != 0 {return false}
	if partial {
		expected := probe.stop_after+1
		perm,local: [host.MAX_PANES]int
		for i in 0..<len(specs) {
			if i < expected {perm[i] = 1} else {local[i] = 1}
		}
		return report.window_failure == .Init_Rejected && report.first_err == .Component && report.released == expected &&
		       probe.inits == 1 && probe.setups == 1 && probe.accepted == expected && probe.closes == 1 &&
		       probe.fallbacks == 0 && probe.access_seen && probe.entry && probe.exit && probe.released_live == 1 &&
		       probe.permissions == perm && probe.local == local
	}
	acquired,released: [win.Slot]int
	for e in probe.fake.ledger {
		if e.op == .Acquire {acquired[e.slot] += 1}
		if e.op == .Release {released[e.slot] += 1}
	}
	fmt.eprintfln("backend acquired=%v released=%v",acquired,released)
	// Slots follow spec order. Each requested pane is released locally exactly
	// once; every unlisted slot, up to MAX_PANES, must stay at zero.
	unwound := [host.MAX_PANES]int{
		0 = 1, // Rich
		1 = 1, // Draw
		2 = 1, // Document
	}
	return report.window_failure == .Block && report.first_err == .None && report.released == 0 &&
	       acquired == {.Renderer=1,.Block=0,.View=0,.Delegates=0,.Timer=0} && released == acquired && probe.fallbacks == 1 &&
	       probe.inits == 0 && probe.setups == 0 && probe.accepted == 0 && probe.closes == 0 &&
	       probe.permissions == {} && probe.local == unwound
}
