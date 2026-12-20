#+build darwin
package main

import "core:fmt"
import ed "emaki:editor"
import re "emaki:rich_editor"
import host "emaki:workspace_host"

// No borrowed selection escapes the synchronous write. Simulate another
// application replacing the board between copy and paste.
Clipboard_Probe :: struct {
	expected: string,
	writes, reads: int,
	matched, reject: bool,
}

PASTE_SAMPLE :: "コピー 🙂"

probe_board :: proc(p: ^Clipboard_Probe) -> re.Clipboard {
	return {
		user=p,
		write=proc(user: rawptr, value: string) -> bool {
			p := (^Clipboard_Probe)(user)
			p.writes += 1
			p.matched = value == p.expected && len(value) > 0
			return p.matched && !p.reject
		},
		read=proc(user: rawptr) -> (string,bool,bool) {
			p := (^Clipboard_Probe)(user)
			p.reads += 1
			return PASTE_SAMPLE,true,true
		},
	}
}

probe_clipboard :: proc(ws: ^host.Workspace, s: ^Smoke, b: ^host.Pane_Box) -> bool {
	text :: proc(b: ^host.Pane_Box) -> string {
		if b.kind == .Code {return ed.engine_text(&b.eng)}
		return re.state(&b.panel).content.text
	}
	p := &s.board
	clip,provided := ws.cfg.clipboard.(re.Clipboard)
	if !provided || clip.user != p || clip.write == nil || clip.read == nil {return false}
	// Engines may invalidate their text storage on the next edit.
	original := text(b)
	bytes := make([]u8,len(original))
	defer delete(bytes)
	copy(bytes,original)
	p^ = {expected=string(bytes),reject=true}
	defer p^ = {}
	if !send_equivalent(ws,0,"a") || !send_equivalent(ws,7,"x") ||
	   !p.matched || p.writes != 1 || p.reads != 0 || text(b) != p.expected {return false}
	// A failed cut must leave both the document and its selection intact.
	p^ = {expected=string(bytes)}
	// Deliberately place C on the physical L key to exercise strip priority.
	if !send_equivalent(ws,37,"c") ||
	   !p.matched || p.writes != 1 || p.reads != 0 || text(b) != p.expected {return false}
	if !send_equivalent(ws,9,"v") || text(b) != PASTE_SAMPLE || !send_equivalent(ws,6,"z") ||
	   text(b) != p.expected || p.reads != 1 || p.writes != 1 {return false}
	fmt.eprintfln("workspace clipboard %v rejected cut, copied once, pasted once and restored",b.kind)
	return true
}
