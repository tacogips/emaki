#+build darwin
package emaki_window_commands

// Production JSON command dispatch on the main thread for a live ^win.Host.
//
// One call: admit the host, freeze the request, decode it once for policy, authorize the
// decoded kind, run the real borrowed bridge (cmd.execute_decoded_borrowed) on the window's own
// stable session, catalog and a staged camera, then reconcile the controller, the host
// bookkeeping and the display request exactly once. See design.md for the invariants and
// implementation.md for the mapping to this file.
//
// The package never copies or rebinds the session, keeps no scene, queue or retained state,
// performs no file IO and never saves.

import "core:mem"
import "core:strings"
import NS "core:sys/darwin/Foundation"
import cmd "../diagram_command"
import dg "../diagram"
import edit "../diagram_edit"
import input "../diagram_input"
import win "../diagram_window"

// ---- classification -------------------------------------------------------------------

// The decoded command kind. Zero is None: a nil or unclassified command, always denied.
Kind :: enum u8 {
	None,
	Apply_Ops,
	Undo,
	Redo,
	Set_Camera,
	Zoom_At,
	Fit_To_Content,
	List_Shapes,
	Scene_Outline,
	Get_Element,
	Export_Svg,
	Export_Jsonl,
}

// What a kind can do to the window. Zero is Deny.
Class :: enum u8 {
	Deny,
	Read, // committed data only
	Export, // returns bytes in the reply
	Navigate, // camera and interrupted interaction only
	Write, // one revision transition or none
}

// The only place a decoded union is inspected. The switch is exhaustive on purpose: a new
// command variant does not compile until it is classified here and in class_of.
kind_of :: proc(c: cmd.Command) -> Kind {
	switch _ in c {
	case cmd.Cmd_Apply_Ops:
		return .Apply_Ops
	case cmd.Cmd_Undo:
		return .Undo
	case cmd.Cmd_Redo:
		return .Redo
	case cmd.Cmd_Set_Camera:
		return .Set_Camera
	case cmd.Cmd_Zoom_At:
		return .Zoom_At
	case cmd.Cmd_Fit_To_Content:
		return .Fit_To_Content
	case cmd.Cmd_List_Shapes:
		return .List_Shapes
	case cmd.Cmd_Scene_Outline:
		return .Scene_Outline
	case cmd.Cmd_Get_Element:
		return .Get_Element
	case cmd.Cmd_Export_Svg:
		return .Export_Svg
	case cmd.Cmd_Export_Jsonl:
		return .Export_Jsonl
	case nil:
		return .None
	}
	return .None
}

class_of :: proc(k: Kind) -> Class {
	switch k {
	case .None:
		return .Deny
	case .List_Shapes, .Scene_Outline, .Get_Element:
		return .Read
	case .Export_Svg, .Export_Jsonl:
		return .Export
	case .Set_Camera, .Zoom_At, .Fit_To_Content:
		return .Navigate
	case .Apply_Ops, .Undo, .Redo:
		return .Write
	}
	return .Deny
}

// Authority is conjunctive. `may_write` is !read_only and lifecycle and controller editable.
authorized :: proc(k: Kind, may_write: bool) -> bool {
	switch class_of(k) {
	case .Deny:
		return false
	case .Read, .Export, .Navigate:
		return true
	case .Write:
		return may_write
	}
	return false
}

host_may_write :: proc(h: ^win.Host) -> bool {
	return !h.read_only && h.lc.editable && h.ctrl.editable
}

// ---- reply ----------------------------------------------------------------------------

// Zero is Rejected: success is never inferred from a zero-initialized reply.
Disposition :: enum u8 {
	Rejected, // nothing was decoded for execution or executed; the host is unchanged
	Failed, // decode or bridge failure before publication; the host is unchanged
	Succeeded, // the bridge published its outcome (a query, export, navigation or revision)
}

Reason :: enum u8 {
	None,
	Nil_Reply, // reserved: a nil output performs no work and has no reply to hold it
	Off_Main_Thread,
	Nil_Host,
	Bad_Allocator,
	Host_Failed,
	Not_Live, // closed, stopping, drained, destroyed or not accepting
	Busy,
	Saving,
	Partial_Host, // an owner is missing
	Authority, // binding, source or lifecycle identity disagree
	Unbound, // controller not ready or detached
	Binding, // controller binding differs from the host's, or the session view is invalid
	Stale_Generation,
	Overlay_Exhausted,
	Out_Of_Memory, // freezing the request failed
	Unclassified, // nil or unknown decoded command
	Denied_Read_Only,
	Decode_Error, // typed command error from the decoder (kept in reply.decoded.error)
	Command_Error, // typed command error from the bridge (reply.result.error)
	Native_Failure, // native bridge or decoder status (reply.native)
}

// A separate host fault after a successful publication. The reply bytes stay valid.
Fault :: enum u8 {
	None,
	Sync_Failed, // controller_sync did not return Ok
	Cancel_Failed, // the interrupting Escape did not return Ok
	Lifecycle_Failed, // host_after latched a lifecycle or host failure
}

Reply :: struct {
	disposition:    Disposition,
	reason:         Reason,
	fault:          Fault,
	kind:           Kind, // last decoded kind (None when decoding failed)
	native:         cmd.Status, // status of the failing stage for Native_Failure
	decoded:        cmd.Decoded_Command, // retained only when decoding failed
	result:         cmd.Json_Result,
	published:      bool, // the edit generation advanced
	camera_changed: bool,
	gen_before:     u64,
	gen_after:      u64,
}

// Releases both owned slots, including after a partial failure. Safe on a zero value and
// when repeated. The reply may outlive the host while the result allocator lives.
reply_destroy :: proc(r: ^Reply) {
	if r == nil {return}
	cmd.decoded_destroy(&r.decoded)
	cmd.json_result_destroy(&r.result)
	r^ = Reply{}
}

reject :: proc(out: ^Reply, why: Reason) {
	out.disposition = .Rejected
	out.reason = why
}

// ---- admission ------------------------------------------------------------------------

on_main_thread :: proc() -> bool {
	return bool(NS.Thread.isMainThreadStatic())
}

// Pure read of the host: why it cannot take a command, or None. Nothing is repaired.
admission :: proc(h: ^win.Host) -> Reason {
	if h == nil {return .Nil_Host}
	if h.failed || h.lc.failed {return .Host_Failed}
	if h.lc.phase != .Live {return .Not_Live}
	if h.busy {return .Busy}
	if h.lc.saving {return .Saving}
	need := win.Ups{.Catalog, .Session, .Controller, .Presenter}
	if !(need <= h.up) {return .Partial_Host}
	if !win.host_accepting(h) {return .Not_Live}
	if !win.host_single_authority(h) {return .Authority}
	c := &h.ctrl
	if !c.ready || !c.bound {return .Unbound}
	b := c.binding
	hb := h.binding
	if b.session != hb.session || b.catalog != hb.catalog {return .Binding}
	if b.session_epoch != hb.session_epoch || b.catalog_epoch != hb.catalog_epoch {return .Binding}
	if b.session_epoch == 0 || b.catalog_epoch == 0 {return .Binding}
	if h.sess.current == nil {return .Authority}
	live, st := input.check_binding(hb)
	if st != .Ok {return .Binding}
	g := live.snap.generation
	if g == 0 || c.gen_seen != g || h.lc.gen != g {return .Stale_Generation}
	return .None
}

// Whether acting on `k` could need to bump the overlay revision (cancel a gesture, discard a
// draft, intersect the selection) while the revision counter cannot advance.
overlay_blocked :: proc(h: ^win.Host, k: Kind) -> bool {
	if h.ctrl.overlay_rev != max(u64) {return false}
	#partial switch class_of(k) {
	case .Write:
		return true // the generation synchronization always marks the overlay
	case .Navigate:
		return h.ctrl.drag.kind != .None || h.ctrl.draft.active
	}
	return false
}

// ---- dispatch -------------------------------------------------------------------------

// Executes one JSON command on the live window. Main thread only, serialized with input,
// drawing, save and destruction, between host operations. `out` must be zero or destroyed
// and must not alias the request. A nil `out` performs no work.
execute :: proc(
	h: ^win.Host,
	text: string,
	out: ^Reply,
	result_allocator: mem.Allocator,
	scratch_allocator := context.allocator,
) {
	if out == nil {return}
	out^ = Reply{}
	if !on_main_thread() {
		reject(out, .Off_Main_Thread)
		return
	}
	run_admitted(h, text, out, result_allocator, scratch_allocator)
}

// Everything after the thread gate. Package-private so the tests can reach the same code from
// a worker thread; the public entry point above is the only caller outside the package.
@(private = "package")
run_admitted :: proc(
	h: ^win.Host,
	text: string,
	out: ^Reply,
	result_allocator: mem.Allocator,
	scratch_allocator: mem.Allocator,
) {
	out^ = Reply{}
	if h == nil {
		reject(out, .Nil_Host)
		return
	}
	if result_allocator.procedure == nil || scratch_allocator.procedure == nil {
		reject(out, .Bad_Allocator)
		return
	}
	if why := admission(h); why != .None {
		reject(out, why)
		return
	}
	// admission proved !h.busy, so host_enter cannot refuse (and never counts a drop here).
	if !win.host_enter(h) {
		reject(out, .Busy)
		return
	}
	// host_leave clears busy and applies the coalesced work that arrived during the section
	// (resize, blur, Space release, postponed title, abandoned draw). A fault latched by that
	// unwind after a publication is reported on the reply without touching its bytes.
	defer {
		win.host_leave(h)
		if out.disposition == .Succeeded && out.fault == .None && (h.failed || h.lc.failed) {
			out.fault = .Lifecycle_Failed
		}
	}

	// Freeze the request: it may alias the outgoing revision's strings.
	frozen, ferr := strings.clone(text, scratch_allocator)
	if ferr != nil {
		reject(out, .Out_Of_Memory)
		return
	}
	defer if len(frozen) > 0 {delete(frozen, scratch_allocator)}

	// The one decode: policy inspects this tree and the bridge executes the same one.
	cmd.decode_command(frozen, &out.decoded, result_allocator)
	switch out.decoded.status {
	case .Ok:
	case .Command_Error:
		out.disposition = .Failed
		out.reason = .Decode_Error
		return
	case .Out_Of_Memory, .Capacity, .Generation_Exhausted, .Geometry, .Invalid_Input:
		out.disposition = .Failed
		out.reason = .Native_Failure
		out.native = out.decoded.status
		return
	}
	// Released when the call ends, on every path: only a failed decode stays in the reply.
	defer cmd.decoded_destroy(&out.decoded)
	out.kind = kind_of(out.decoded.command)
	if out.kind == .None {
		reject(out, .Unclassified)
		return
	}
	if !authorized(out.kind, host_may_write(h)) {
		reject(out, .Denied_Read_Only)
		return
	}
	if overlay_blocked(h, out.kind) {
		reject(out, .Overlay_Exhausted)
		return
	}

	before := win.probe_of(h)
	staged := before.cam
	cmd.execute_decoded_borrowed(&h.sess, &staged, h.active_cat, &out.decoded, &out.result, result_allocator, scratch_allocator)
	if out.result.status != .Ok {
		out.disposition = .Failed
		if out.result.status == .Command_Error {
			out.reason = .Command_Error
		} else {
			out.reason = .Native_Failure
			out.native = out.result.status
		}
		return
	}

	// The bridge published. From here no step may undo or repeat the command.
	out.disposition = .Succeeded
	out.reason = .None
	out.gen_before = before.gen
	reconcile(h, before, staged, out)
}

// Brings the controller, host bookkeeping and display request in line with a publication.
@(private = "file")
reconcile :: proc(h: ^win.Host, before: win.Probe, staged: dg.Diagram_Camera, out: ^Reply) {
	gen_now := edit.snapshot(&h.sess).generation
	gen_changed := gen_now != before.gen
	cam_changed := staged != before.cam
	out.gen_after = gen_now
	out.published = gen_changed
	out.camera_changed = cam_changed

	fault := Fault.None
	if gen_changed {
		// Discards stale drags and drafts and intersects the selection in order.
		if st := input.controller_sync(&h.ctrl); st != .Ok {
			fault = .Sync_Failed
		}
		clear_pointer_state(h)
	}
	if cam_changed {
		if h.ctrl.drag.kind != .None || h.ctrl.draft.active {
			o: input.Outcome
			st := input.handle_event(&h.ctrl, input.Key_Event{cmd = .Escape}, &o, h.allocator)
			input.outcome_destroy(&o)
			if st != .Ok && fault == .None {
				fault = .Cancel_Failed
			}
		}
		clear_pointer_state(h)
		// Installed even after an unexpected cancellation fault.
		input.controller_set_camera(&h.ctrl, staged)
	}
	win.host_after(h, before)
	if fault != .None {
		win.fail(h, "window_commands: host fault after publication")
	} else if h.failed || h.lc.failed {
		fault = .Lifecycle_Failed
	}
	out.fault = fault
}

// The old native drag and release must not commit after a publication or camera change.
@(private = "file")
clear_pointer_state :: proc(h: ^win.Host) {
	h.capture = false
	h.token = 0
	h.swallow = false
}
