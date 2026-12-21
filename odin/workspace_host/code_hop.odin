#+build darwin
package emaki_workspace_host

import "core:unicode/utf8"
import "../document"
import ed "../editor"
import hp "../hop"
import sw "../strip_window"

// Rust key_down gives the Hop session precedence over every other key, then
// starts a word hop on Command-J and emits Submitted on Command-Enter. This file
// binds the existing odin/hop Session to the Code pane engine. It adds no second
// scanner or label model. The Rust label policy is selected because the
// historical first key jumps immediately for small target counts.
//
// The session generation is the engine revision. Any edit between a start and a
// key cancels the session without a jump. A jump only moves the selection and
// never edits text or adds history.

KEY_ESCAPE :: u16(53)

code_hop_active :: proc(b: ^Pane_Box) -> bool {
	return b.code_ready && hp.session_active(&b.hop)
}

// Returns owned when Hop or the submit chord consumed the delivery. An owned
// reply with handled false stops ordinary editing while a session stays live,
// so a later committed scalar can still reach code_hop_text.
code_hop_key :: proc(b: ^Pane_Box, ev: sw.Key_Event) -> (reply: sw.Reply, owned: bool) {
	if !b.code_ready {return {}, false}
	if code_hop_active(b) {
		if ev.code == KEY_ESCAPE {
			hp.session_cancel(&b.hop)
			return {handled=true,damage=true}, true
		}
		return {}, true
	}
	if .Command not_in ev.mods {return {}, false}
	if ev.code == 36 || ev.code == 76 {
		obs := b.ws.cfg.observer
		if obs.submitted != nil {obs.submitted(obs.user,b.spec_index,b.ws.dec_keys[b.spec_index])}
		return {handled=true}, true
	}
	key := ev.shortcut if ev.shortcut != 0 else rune_for_code(ev.code)
	if key != 'j' {return {}, false}
	return code_hop_start(b), true
}

code_hop_start :: proc(b: ^Pane_Box) -> sw.Reply {
	if !b.hop.ready && hp.session_init(&b.hop,hp.DEFAULT_KEYS,b.allocator,.Rust) != .None {
		fail(b.ws,.Component)
		return {handled=true}
	}
	e := &b.eng
	from,to := ed.engine_visible_lines(e)
	res,err := hp.session_start(&b.hop,ed.engine_doc(e),.Word,
		{head=ed.engine_selection(e).head,row_from=from,row_to=to},ed.engine_revision(e))
	if err != .None {
		hp.session_cancel(&b.hop)
		fail(b.ws,.Component)
		return {handled=true}
	}
	return code_hop_result(b,res)
}

// A committed scalar while a session is live. The first scalar of the text
// is the key. A malformed first scalar cancels as invalid input.
code_hop_text :: proc(b: ^Pane_Box, text: string) -> (reply: sw.Reply, owned: bool) {
	if !code_hop_active(b) || len(text) == 0 {return {}, false}
	r,w := utf8.decode_rune_in_string(text)
	if r == utf8.RUNE_ERROR && w <= 1 {r = -1}
	res,err := hp.session_feed(&b.hop,ed.engine_doc(&b.eng),r,ed.engine_revision(&b.eng))
	if err != .None {
		hp.session_cancel(&b.hop)
		fail(b.ws,.Component)
		return {handled=true,damage=true}, true
	}
	return code_hop_result(b,res), true
}

code_hop_result :: proc(b: ^Pane_Box, res: hp.Result) -> sw.Reply {
	switch res.kind {
	case .Jump:
		ed.engine_set_selection(&b.eng,document.selection_cursor(res.byte))
		return {handled=true,damage=true}
	case .Pending:
		return {handled=true,damage=true}
	case .Cancel:
		return {handled=true,damage=true}
	}
	return {handled=true}
}
