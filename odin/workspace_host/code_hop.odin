#+build darwin
package emaki_workspace_host

import ce "../code_editor"
import ci "../code_input"
import hp "../hop"
import sw "../strip_window"
import "core:unicode/utf8"

// The Hop session, chords and labels live in ../code_editor. This file converts
// native key codes, reports failures and delivers Command-Enter to the observer.

KEY_ESCAPE :: u16(53)
KEY_RETURN :: u16(36)
KEY_KEYPAD_ENTER :: u16(76)

code_hop_active :: proc(b: ^Pane_Box) -> bool {
	return b.code_ready && hp.session_active(&b.hop)
}

// Returns owned when Hop or the submit chord consumed the delivery. An owned
// reply with handled false stops ordinary editing while a session stays live,
// so a later committed scalar can still reach code_hop_text.
code_hop_key :: proc(b: ^Pane_Box, ev: sw.Key_Event) -> (reply: sw.Reply, owned: bool) {
	if !b.code_ready {return {}, false}
	buf: [utf8.UTF_MAX]u8
	key: string
	switch ev.code {
	case KEY_ESCAPE: key = ci.KEY_ESCAPE_NAME
	case KEY_RETURN, KEY_KEYPAD_ENTER: key = ci.KEY_ENTER_NAME
	case:
		bytes, width := utf8.encode_rune(ev.shortcut if ev.shortcut != 0 else rune_for_code(ev.code))
		buf = bytes
		key = string(buf[:width])
	}
	out := ce.hop_key(code_host_refs(b), key, code_key_mods(ev.mods))
	if !out.owned {return {}, false}
	if out.submitted {
		obs := b.ws.cfg.observer
		if obs.submitted != nil {obs.submitted(obs.user,b.spec_index,b.ws.dec_keys[b.spec_index])}
	}
	return code_hop_reply(b,out), true
}

code_hop_start :: proc(b: ^Pane_Box) -> sw.Reply {
	return code_hop_reply(b,ce.hop_start(code_host_refs(b)))
}

// A committed scalar while a session is live.
code_hop_text :: proc(b: ^Pane_Box, text: string) -> (reply: sw.Reply, owned: bool) {
	if !b.code_ready {return {}, false}
	out := ce.hop_text(code_host_refs(b),text)
	if !out.owned {return {}, false}
	return code_hop_reply(b,out), true
}

code_hop_result :: proc(b: ^Pane_Box, res: hp.Result) -> sw.Reply {
	return code_hop_reply(b,ce.hop_apply(&b.eng,res))
}

code_hop_reply :: proc(b: ^Pane_Box, out: ce.Key_Outcome) -> sw.Reply {
	if out.err != .None {fail(b.ws,.Component)}
	return {handled=out.handled,damage=out.damage}
}
