#+build darwin
package emaki_workspace_host

import "base:runtime"
import "core:fmt"
import "core:strings"

import "../composer"
import cn "../composer/native"
import "../document"
import dr "../diagram_recovery"
import "../editor"
import "../recovery"
import rh "../recovery_host"
import rc "../rich_commands"
import codec "../rich_codec"
import re "../rich_editor"
import sw "../strip_window"
import win "../../vendor/gekko/window"
import "./code_ime"
import graph "./diagram_pane"

@(private)
Text_Stamp :: struct {revision, projection: u64}

@(private)
Pane_Stamp :: union {Text_Stamp, re.Content_Stamp, Draw_Stamp, dr.Stamp}

@(private)
Recovery_Pane :: struct {
	ws: ^Workspace, // lifetime: workspace owns this slot and joins before destroying it
	index: int,
	key: recovery.Key,
	id: recovery.Owner_Id,
	generation, opened: u64,
	stamp: Pane_Stamp,
	pending: recovery.Record,
}

@(private)
Workspace_Recovery :: struct {
	guard: rh.Guard,
	panes: [5]Recovery_Pane,
	count: int,
	offered: bool,
}

@(private)
recovery_box :: proc(p: ^Recovery_Pane) -> ^Pane_Box {
	b := p.ws.boxes[p.index]
	if b == nil || b.dead do return nil
	return b
}

@(private)
workspace_generation :: proc(user: rawptr) -> u64 {
	p := (^Recovery_Pane)(user)
	b := recovery_box(p)
	if b == nil do return p.generation
	stamp: Pane_Stamp
	#partial switch b.kind {
	case .Code:
		stamp = Text_Stamp{editor.engine_revision(&b.eng), b.ime.projection}
	case .Rich:
		stamp = re.content_stamp(&b.panel)
	case .Stream:
		view := composer.controller_recovery(&b.stream.controller)
		stamp = Text_Stamp{view.revision, view.mark_serial}
	case .Draw:
		stamp = draw_stamp(b)
	case .Diagram:
		stamp = dr.stamp(&b.graph.ctrl, &b.graph.session)
	}
	if stamp != p.stamp {
		p.generation += 1
		p.stamp = stamp
	}
	return p.generation
}

@(private)
rich_snapshot_encode :: proc(data: rawptr, allocator: runtime.Allocator) -> (string, bool) {
	s := (^rc.Persistence_Snapshot)(data)
	encoded: codec.Encoded
	defer codec.encoded_destroy(&encoded)
	if rc.snapshot_encode(s, &encoded, allocator).code != .None do return "", false
	result, err := strings.clone(codec.json(&encoded), allocator)
	return result, err == nil
}

@(private)
rich_snapshot_release :: proc(data: rawptr, allocator: runtime.Allocator) {
	s := (^rc.Persistence_Snapshot)(data)
	rc.snapshot_destroy(s)
	free(s, allocator)
}

@(private)
workspace_capture :: proc(user: rawptr, out: ^recovery.Snapshot, allocator: runtime.Allocator) -> recovery.Capture {
	p := (^Recovery_Pane)(user)
	b := recovery_box(p)
	if b == nil do return .Later
	gen := workspace_generation(p)
	#partial switch b.kind {
	case .Code:
		if !b.code_ready || code_ime.pinned(&b.ime) do return .Later
		mark, from, to, _ := code_ime.unsettled(&b.ime)
		snapshot, ok := rh.text_snapshot(editor.engine_text(&b.eng), mark, from, to, gen, allocator)
		if !ok do return .Failed
		out^ = snapshot
	case .Stream:
		if b.stream == nil || b.stream.adapter.busy do return .Later
		view := composer.controller_recovery(&b.stream.controller)
		snapshot, ok := rh.text_snapshot(view.committed, view.marked, int(view.from), int(view.to), gen, allocator)
		if !ok do return .Failed
		out^ = snapshot
	case .Draw:
		return draw_capture(b, gen, out, allocator)
	case .Diagram:
		return dr.snapshot(&b.graph.ctrl, &b.graph.session, gen, out, allocator)
	case .Rich:
		if !b.panel_ready do return .Later
		data, alloc_err := new(rc.Persistence_Snapshot, allocator)
		if alloc_err != nil do return .Failed
		mark, from, to, err := re.recovery_snapshot(&b.panel, data, allocator)
		if err != .None {
			free(data, allocator)
			return .Later if err == .Busy else .Failed
		}
		owned_mark, copy_err := strings.clone(mark, allocator)
		if copy_err != nil {
			rich_snapshot_release(data, allocator)
			return .Failed
		}
		out^ = {
			generation = gen, marked = owned_mark, mark_from = from, mark_to = to,
			data = data, encode = rich_snapshot_encode, release = rich_snapshot_release,
		}
	case:
		return .Later
	}
	return .Ready
}

workspace_recovery_bind :: proc(ws: ^Workspace) {
	r := &ws.recovery
	rh.guard_open(&r.guard, ws.cfg.recovery, ws.allocator)
	if !rh.guard_on(&r.guard) do return
	for b, i in ws.boxes[:ws.nboxes] {
		kind, path, file: string
		#partial switch b.kind {
		case .Code:
			kind, path = rh.KIND_TEXT, ws.cfg.code_path
			if path != "" do file = ws.specs[i].code_text
		case .Rich:
			kind = rh.KIND_RICH
		case .Stream:
			kind = rh.KIND_STREAM
		case .Draw:
			kind = rh.KIND_DRAWING
		case .Diagram:
			kind = rh.KIND_DIAGRAM
		case:
			continue
		}
		key, keyed := rh.key_for_path(kind, path)
		if !keyed {
			r.guard.message = recovery.error_text(.Root)
			continue
		}
		p := &r.panes[r.count]
		p.ws, p.index, p.key = ws, i, key
		p.opened = workspace_generation(p)
		stored: recovery.Snapshot
		if workspace_capture(p, &stored, ws.allocator) != .Ready {
			r.guard.message = recovery.error_text(.Memory)
			continue
		}
		p.id = recovery.owner_bind(&r.guard.keeper, {p, workspace_generation, workspace_capture}, key, file, stored)
		r.count += 1
	}
}

workspace_recovery_destroy :: proc(ws: ^Workspace) -> bool {
	r := &ws.recovery
	if !rh.guard_close(&r.guard) do return false
	for &p in r.panes[:r.count] do recovery.record_destroy(&p.pending)
	r^ = {}
	return true
}

workspace_recovery_close_request :: proc(w: ^win.Window, user: rawptr, request: win.Close_Request) -> win.Close_Answer {
	app := (^sw.App)(user)
	ws := (^Workspace)(app.cfg.user)
	return .Allow if rh.may_close(&ws.recovery.guard) else .Refuse
}

@(private)
recovery_offer_untitled :: proc(ws: ^Workspace) {
	r := &ws.recovery
	sets: [5]recovery.Found
	defer for &f in sets do recovery.found_destroy(&f)
	count, damaged := 0, 0
	for &p, i in r.panes[:r.count] {
		if !p.key.untitled do continue
		records, err := recovery.offer(&r.guard.keeper, p.key.kind, nil, recovery.RECORDS_MAX, ws.allocator)
		if err != .None do continue
		sets[i] = records
		count += records.total
		damaged += records.damaged
	}
	if damaged != 0 do r.guard.message = rh.DAMAGED
	if count == 0 do return
	answer := rh.ask(&r.guard, .Untitled, {count = count, damaged = damaged})
	for &p, i in r.panes[:r.count] {
		f := &sets[i]
		#partial switch answer {
		case .Restore:
			if len(f.records) == 0 do continue
			p.pending = f.records[0]
			f.records[0] = {}
		case .Discard:
			for &record in f.records do _ = recovery.drop_record(&r.guard.keeper, &record)
		}
	}
}

@(private)
recovery_offer_named :: proc(ws: ^Workspace) {
	r := &ws.recovery
	for &p in r.panes[:r.count] {
		if p.key.untitled || recovery_box(&p) == nil do continue
		row, restore := rh.pick(&r.guard, p.key.kind, p.key.document, ws.specs[p.index].code_text, true, ws.allocator)
		if restore do p.pending = row
	}
}

@(private)
recovery_ready :: proc(ws: ^Workspace, p: ^Recovery_Pane) -> bool {
	b := recovery_box(p)
	if b == nil || composing(ws) || ws.st.held != 0 || b.gesture.route != .None do return false
	if b.kind == .Diagram && graph.drafting(&b.graph) do return false
	if (b.kind == .Code || b.kind == .Stream || b.kind == .Rich) && text_pinned(b) do return false
	return recovery.owner_settled(&ws.recovery.guard.keeper, p.id)
}

workspace_recovery_tick :: proc(user: rawptr, now_ns: i64) {
	ws := (^Workspace)(user)
	r := &ws.recovery
	if ws.closed || ws.failed do return
	if !r.offered && ws.app != nil && win.deliverable(ws.app.win) {
		r.offered = true
		recovery_offer_named(ws)
		recovery_offer_untitled(ws)
	}
	waiting := false
	for &p in r.panes[:r.count] {
		if p.pending.ref.len == 0 do continue
		if recovery_box(&p) == nil {
			recovery.record_destroy(&p.pending)
		} else if recovery_ready(ws, &p) {
			ws.ime_pending_detach = true
		} else {
			waiting = true
		}
	}
	if waiting && r.guard.message != rh.RESTORE_FAILED {
		r.guard.message = rh.WAITING
	} else if !waiting && r.guard.message == rh.WAITING {
		r.guard.message = ""
	}
	if ws.ime_pending_detach do service_text_client(ws)
	recovery.tick(&r.guard.keeper, now_ns)
	message, changed := rh.note(&r.guard)
	if changed && ws.app != nil {
		title := ws.driver.title
		if message != "" do title = fmt.tprintf("%s — %s", title, message)
		_ = win.set_title(ws.app.native, title)
	}
}

// An automatic movie belongs to the opening baseline if no work preceded it.
@(private)
recovery_movie_baseline :: proc(p: ^Recovery_Pane) {
	stored: recovery.Snapshot
	if workspace_capture(p, &stored, p.ws.allocator) != .Ready {
		p.ws.recovery.guard.message = recovery.error_text(.Memory)
		return
	}
	recovery.owner_saved(&p.ws.recovery.guard.keeper, p.id, p.key, "", stored)
	p.opened = stored.generation
}

@(private)
restore_rich :: proc(b: ^Pane_Box, row: ^recovery.Record) -> re.Error {
	if row.marked == "" && row.mark_from == row.mark_to do return re.load_document(&b.panel, row.committed)
	if b.panel.busy != 0 || b.panel.comp.active do return .Busy
	commands: rc.Rich_Commands
	if rc.init(&commands, "", nil, b.allocator) != .None do return .Allocation
	defer rc.destroy(&commands)
	if rc.load_json(&commands, row.committed).code != .None do return .Command
	text := rc.text(&commands)
	if row.mark_from < 0 || row.mark_to < row.mark_from || row.mark_to > len(text) do return .Command
	target := rc.bytes_range_to_utf16(text, {uint(row.mark_from), uint(row.mark_to)})
	_, err := rc.replace_ime(&commands, {true, target}, row.marked, .Commit)
	if err != .None do return .Command
	encoded: codec.Encoded
	defer codec.encoded_destroy(&encoded)
	if rc.to_json(&commands, &encoded, b.allocator).code != .None do return .Command
	return re.load_document(&b.panel, codec.json(&encoded))
}

recovery_apply :: proc(ws: ^Workspace) {
	if ws.closed || ws.failed || ws.frame.valid || ws.text_client.owner != nil do return
	for &p in ws.recovery.panes[:ws.recovery.count] {
		r := &p.pending
		if r.ref.len == 0 do continue
		b := recovery_box(&p)
		if b == nil {
			recovery.record_destroy(r)
			continue
		}
		if !recovery_ready(ws, &p) do continue
		ok := false
		#partial switch b.kind {
		case .Draw:
			ok = draw_restore(b, r)
		case .Diagram:
			ok = r.marked == "" && dr.restore(&b.graph.session, r.committed, b.allocator)
		case .Rich:
			err := restore_rich(b, r)
			if err == .Busy {
				ws.ime_pending_detach = true
				continue
			}
			ok = err == .None
		case .Code, .Stream:
			if b.kind == .Stream && b.stream.adapter.busy {
				ws.ime_pending_detach = true
				continue
			}
			text, err := recovery.effective_text(r, ws.allocator)
			if err == .None {
				defer delete(text, ws.allocator)
				if b.kind == .Code {
					_, e := editor.engine_apply_edit(&b.eng, document.Edit{0, uint(len(editor.engine_text(&b.eng))), text},
						document.selection_cursor(uint(len(text))), .Programmatic, true)
					ok = e == .None
				} else {
					_, e := composer.controller_restore(&b.stream.controller, text)
					ok = e == .None
					if ok do cn.embedded_reveal(&b.stream.adapter)
				}
			}
		}
		if ok {
			recovery.owner_adopt(&ws.recovery.guard.keeper, p.id, r)
			ws.access_dirty = true
			if ws.app != nil do sw.host_damage(&ws.app.host)
		} else {
			ws.recovery.guard.message = rh.RESTORE_FAILED
		}
		recovery.record_destroy(r)
	}
}
