#+build darwin
package emaki_workspace_host

import "base:intrinsics"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:sys/posix"
import NS "core:sys/darwin/Foundation"
import AK "vendor:darwin/AppKit"
import win "../../vendor/gekko/window"
import dec "./decision"

// Observations of the real process and the owned native window during an
// unattended run. Samples come from AppKit state, never from options. The
// decision package judges them and latches any violation.
//
// Records go to the descriptor named by EMAKI_WORKSPACE_INERT_FD so the
// established stdout and stderr transcripts keep their exact shape. Without
// that descriptor nothing is written, but a violation still latches and is
// reported on stderr.
INERT_FD_ENV :: "EMAKI_WORKSPACE_INERT_FD"
INERT_EXIT :: 72
ACCESSORY_POLICY :: 1 // NSApplicationActivationPolicyAccessory
OCCLUSION_VISIBLE :: 2 // NSWindowOcclusionStateVisible

INERT_REASON :: 384 // the missing inputs and one line of process facts
INERT_LINE :: 768

// Window facts that need the owned native handle.
Inert_Window :: struct {
	main_app, key, main, visible, listed: bool, // main_app: the application has a main window
}

// One judged sample together with what it was judged from.
Inert_Observation :: struct {
	sample: dec.Inert_Sample,
	facts: win.Unattended_Process_Facts,
	no_window, no_native: bool,
}

Inert :: struct {
	log: dec.Inert_Log,
	// The first refusal, kept for every later report. first_len is zero until then.
	first: [INERT_REASON]u8,
	first_len: int,
	first_phase: dec.Inert_Phase,
	sink: posix.FD,
	has_sink, opened: bool,
	// Windowless tests substitute the observation. Production leaves it nil.
	probe: proc(w: ^win.Window, native: win.Native) -> Inert_Observation,
}

inert_open :: proc(i: ^Inert) {
	if i.opened {return}
	i.opened = true
	if n,ok := strconv.parse_int(string(posix.getenv(INERT_FD_ENV))); ok && n > 2 {
		i.sink = posix.FD(n)
		i.has_sink = true
	}
}

// Judges one reading. Without the application or an input the sample stays
// empty, so it is refused.
inert_observation :: proc(facts: win.Unattended_Process_Facts, has_window, has_native: bool,
                          forbidden: u32, window: Inert_Window) -> Inert_Observation {
	o := Inert_Observation{facts = facts, no_window = !has_window, no_native = !has_native}
	s := &o.sample
	s.forbidden = forbidden
	if !facts.exists || !has_window || !has_native {return o}
	s.accessory = facts.policy == ACCESSORY_POLICY
	s.active = facts.active
	s.running = facts.running
	s.app_key = facts.key_window || window.main_app
	s.key_window,s.main_window,s.visible = window.key,window.main,window.visible
	s.listed = window.listed
	return o
}

inert_reason :: proc(buf: []u8, o: Inert_Observation) -> string {
	facts: [INERT_REASON]u8
	return fmt.bprintf(buf, "window=%s native=%s %s", "missing" if o.no_window else "present",
	                   "missing" if o.no_native else "present", win.unattended_facts_text(facts[:], o.facts))
}

inert_sample :: proc(w: ^win.Window, native: win.Native) -> Inert_Observation {
	forbidden := win.unattended_forbidden_count()
	facts := win.unattended_process_facts() // one reading; it never creates the application
	window: Inert_Window
	if facts.exists && w != nil && native.window != nil {
		app := (^NS.Object)(AK.Application.sharedApplication())
		window.main_app = intrinsics.objc_send(^NS.Object, app, "mainWindow") != nil
		state := win.unattended_window_state(w)
		window.key,window.main,window.visible = state.key,state.main,state.visible
		// An accessory process keeps hidden windows in its window list, so list
		// membership proves nothing. What the desktop can see is occlusion state:
		// NSWindowOcclusionStateVisible means the window is actually on screen.
		occlusion := intrinsics.objc_send(NS.UInteger, (^NS.Object)(native.window), "occlusionState")
		window.listed = occlusion & NS.UInteger(OCCLUSION_VISIBLE) != 0
	}
	return inert_observation(facts, w != nil, native.window != nil, forbidden, window)
}

// The stderr report of a violation: the sample in hand and the first refusal.
inert_violation_line :: proc(buf: []u8, i: ^Inert, phase: dec.Inert_Phase, s: dec.Inert_Sample) -> string {
	return fmt.bprintf(buf, "WORKSPACE_INERT_VIOLATION phase=%v sample=%v first=%v %s",
	                   phase, s, i.first_phase, string(i.first[:i.first_len]))
}

// Sample before the phase continues. A violation fails every later check; at
// close it also ends the process with its own status, before any release or
// fault injection can mask it.
observe_inert :: proc(ws: ^Workspace, w: ^win.Window, native: win.Native, phase: dec.Inert_Phase) -> bool {
	if ws == nil || !ws.unattended {return true}
	i := &ws.inert
	inert_open(i)
	o := i.probe(w, native) if i.probe != nil else inert_sample(w, native)
	s := o.sample
	if !dec.inert_ok(s) && i.first_len == 0 {
		i.first_phase = phase
		i.first_len = len(inert_reason(i.first[:], o))
	}
	first := phase not_in i.log.seen
	ok := dec.inert_record(&i.log, phase, s)
	// Every phase reports its first sample and any unsafe one.
	if i.has_sink && (first || !dec.inert_ok(s)) {
		buf: [512]u8
		line := fmt.bprintfln(buf[:], "INERT phase=%v ok=%v sample=%v", phase, dec.inert_ok(s), s)
		for len(line) > 0 {
			n := posix.write(i.sink, raw_data(line), uint(len(line)))
			if n <= 0 {break}
			line = line[n:]
		}
	}
	if !ok {
		report: [INERT_LINE]u8
		fmt.eprintln(inert_violation_line(report[:], i, phase, s))
		if phase == .Close {os.exit(INERT_EXIT)}
	}
	return ok
}

// Called once the run returned. A missing phase or a latched violation ends
// the process with the inert status, never as an expected fixture fault.
inert_verdict :: proc(ws: ^Workspace, required: dec.Inert_Phases) {
	if ws == nil || !ws.unattended {return}
	if !dec.inert_accepts(ws.inert.log, required) {
		fmt.eprintfln("WORKSPACE_INERT_VIOLATION seen=%v required=%v violated=%v", ws.inert.log.seen, required, ws.inert.log.violated)
		os.exit(INERT_EXIT)
	}
}
