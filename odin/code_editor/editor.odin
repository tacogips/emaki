// Package emaki_code_editor is the reusable code editor of the historical
// kit/code_editor.rs. It composes the editor engine, the Rust Hop session, the
// IME binding, checked formatting and the code_input keymap. A host that owns
// these parts separately uses Host_Refs. A standalone caller uses Editor.
package emaki_code_editor

import "base:runtime"
import ci "../code_input"
import ed "../editor"
import hl "../highlight"
import hp "../hop/session"
import "../workspace_host/code_ime"
import ime "../../vendor/gekko/ime"

Config :: struct {
	language:     hl.Language_Id,
	line_numbers: bool,
	read_only:    bool,
	vim:          bool,
	wrap:         bool, // soft wrap; a host that draws the text applies it
}

config_default :: proc() -> Config {
	return {line_numbers = true}
}

FORMAT_NOTE_BYTES :: 128

// Owns every part. It must not move after attach_ime, because the IME binding
// keeps the engine address.
Editor :: struct {
	engine:          ed.Engine,
	hop:             hp.Session,
	ime:             code_ime.Binding,
	format_note:     [FORMAT_NOTE_BYTES]u8,
	format_note_len: int,
	format_rev:      u64,
	config:          Config,
	allocator:       runtime.Allocator,
	ready:           bool,
}

// A non-owning view of the same parts for one call.
Host_Refs :: struct {
	engine:          ^ed.Engine,
	hop:             ^hp.Session,
	format_note:     []u8,
	format_note_len: ^int,
	format_rev:      ^u64,
	composing:       bool, // the host's IME binding holds marked text
	allocator:       runtime.Allocator,
}

// On failure every initialized part is released and ce stays zero.
init :: proc(ce: ^Editor, text: string, cfg: Config, allocator := context.allocator) -> ed.Error {
	ensure(!ce.ready, "Editor already initialized")
	ce^ = {}
	engine_cfg := ed.config_default()
	engine_cfg.language = cfg.language
	engine_cfg.line_numbers = cfg.line_numbers
	engine_cfg.read_only = cfg.read_only
	engine_cfg.vim_enabled = cfg.vim
	if err := ed.engine_init(&ce.engine, text, engine_cfg, allocator); err != .None {
		ce^ = {}
		return err
	}
	if err := hp.session_init(&ce.hop, hp.DEFAULT_KEYS, allocator, .Rust); err != .None {
		ed.engine_destroy(&ce.engine)
		ce^ = {}
		return from_hop(err)
	}
	ce.config, ce.allocator, ce.ready = cfg, allocator, true
	return .None
}

// False while the IME session is bound, busy or pinned. Safe on zero storage.
destroy :: proc(ce: ^Editor) -> bool {
	if ce.ime.inited {
		if code_ime.pinned(&ce.ime) {return false}
		if code_ime.rollback(&ce.ime) != .None || !code_ime.destroy(&ce.ime) {return false}
	}
	hp.session_destroy(&ce.hop)
	if ce.ready {ed.engine_destroy(&ce.engine)}
	ce^ = {}
	return true
}

// Creates the IME binding. Call code_ime.publish after attaching its session.
attach_ime :: proc(ce: ^Editor, hooks: ime.Hooks) -> ime.Error {
	return code_ime.init(&ce.ime, &ce.engine, ce, hooks, ce.allocator)
}

blur :: proc(ce: ^Editor) {
	if !ce.ready {return}
	ed.engine_on_blur(&ce.engine)
	hp.session_cancel(&ce.hop)
	if ce.ime.inited {
		code_ime.revoke(&ce.ime)
		// A pinned binding rolls back when its delivery unwinds.
		if !code_ime.pinned(&ce.ime) {_ = code_ime.rollback(&ce.ime)}
	}
}

// The engine a painter observes. It is the marked projection while composing.
visible_engine :: proc(ce: ^Editor) -> ^ed.Engine {
	return code_ime.visible(&ce.ime, &ce.engine) if ce.ime.inited else &ce.engine
}

composing :: proc(ce: ^Editor) -> bool {
	return code_ime.composing(&ce.ime)
}

refs :: proc(ce: ^Editor) -> Host_Refs {
	return {
		engine = &ce.engine,
		hop = &ce.hop,
		format_note = ce.format_note[:],
		format_note_len = &ce.format_note_len,
		format_rev = &ce.format_rev,
		composing = composing(ce),
		allocator = ce.allocator,
	}
}

// A Command chord is an edit from outside text interpretation. It never lands
// on a mark, so the composition rolls back first.
handle_key :: proc(ce: ^Editor, key: string, mods: ci.Key_Mods, clip: ci.Clipboard) -> Key_Outcome {
	if mods.cmd && composing(ce) && code_ime.rollback(&ce.ime) != .None {
		return {owned = true, handled = true}
	}
	return dispatch_key(refs(ce), key, mods, clip)
}

// Text committed outside a marked session.
handle_text :: proc(ce: ^Editor, text: string) -> Key_Outcome {
	if composing(ce) {return {}}
	return dispatch_text(refs(ce), text)
}
