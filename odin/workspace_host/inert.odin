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

Inert :: struct {
	log: dec.Inert_Log,
	sink: posix.FD,
	has_sink, opened: bool,
	// Windowless tests substitute the observation. Production leaves it nil.
	probe: proc(w: ^win.Window, native: win.Native) -> dec.Inert_Sample,
}

inert_open :: proc(i: ^Inert) {
	if i.opened {return}
	i.opened = true
	if n,ok := strconv.parse_int(string(posix.getenv(INERT_FD_ENV))); ok && n > 2 {
		i.sink = posix.FD(n)
		i.has_sink = true
	}
}

inert_sample :: proc(w: ^win.Window, native: win.Native) -> dec.Inert_Sample {
	s: dec.Inert_Sample
	s.forbidden = win.unattended_forbidden_count()
	// Read the singleton only when it already exists. This never creates it.
	if !win.unattended_app_exists() || w == nil || native.window == nil {return s}
	app := (^NS.Object)(AK.Application.sharedApplication())
	if app == nil {return s}
	s.accessory = intrinsics.objc_send(NS.Integer, app, "activationPolicy") == NS.Integer(ACCESSORY_POLICY)
	s.active = intrinsics.objc_send(bool, app, "isActive")
	s.running = intrinsics.objc_send(bool, app, "isRunning")
	s.app_key = intrinsics.objc_send(^NS.Object, app, "keyWindow") != nil ||
	            intrinsics.objc_send(^NS.Object, app, "mainWindow") != nil
	state := win.unattended_window_state(w)
	s.key_window,s.main_window,s.visible = state.key,state.main,state.visible
	// An accessory process keeps hidden windows in its window list, so list
	// membership proves nothing. What the desktop can see is occlusion state:
	// NSWindowOcclusionStateVisible means the window is actually on screen.
	occlusion := intrinsics.objc_send(NS.UInteger, (^NS.Object)(native.window), "occlusionState")
	s.listed = occlusion & NS.UInteger(OCCLUSION_VISIBLE) != 0
	return s
}

// Sample before the phase continues. A violation fails every later check; at
// close it also ends the process with its own status, before any release or
// fault injection can mask it.
observe_inert :: proc(ws: ^Workspace, w: ^win.Window, native: win.Native, phase: dec.Inert_Phase) -> bool {
	if ws == nil || !ws.unattended {return true}
	i := &ws.inert
	inert_open(i)
	s := i.probe(w, native) if i.probe != nil else inert_sample(w, native)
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
		fmt.eprintfln("WORKSPACE_INERT_VIOLATION phase=%v sample=%v", phase, s)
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
