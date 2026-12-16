#+build darwin
package stream_composer

import "base:intrinsics"
import NS "core:sys/darwin/Foundation"
import ed "../editor"
import ms "../mac/sync"
import vr "../mac/vim_route"
import ime "../../vendor/gekko/ime"
import win "../../vendor/gekko/window"

@(private)
Modal_Event :: struct {
	s: ^Owner,
	event: ^NS.Object,
}

@(private)
modal_interpret :: proc(user: rawptr,_: vr.Key_Event) {
	e := (^Modal_Event)(user)
	v := (^NS.Object)(e.s.host.native.view)
	intrinsics.objc_send(nil,v,"emakiInterpret:",e.event)
}

@(private)
modal_finish :: proc(user: rawptr) -> bool {
	s := (^Modal_Event)(user).s
	r := resolve_mark(s)
	settle_native(s,r)
	return r.err == .None
}

// Host equivalents have already run. Unknown Command chords must never
// fall through to the modal engine or generate text.
@(private)
modal_down :: proc(s: ^Owner,event: ^NS.Object) {
	engine := &s.input.code
	sync := &s.input.input.code
	mods := win.modifiers_from_flags(intrinsics.objc_send(u64,event,"modifierFlags"))
	ev := vr.Key_Event{key_code=intrinsics.objc_send(u16,event,"keyCode"),
	                   command=.Command in mods,control=.Control in mods,
	                   option=.Option in mods,shift=.Shift in mods}
	owned: []u8
	if chars := intrinsics.objc_send(^NS.String,event,"charactersIgnoringModifiers"); chars != nil {
		err: ime.Error
		owned,err = ime.ns_to_utf8(chars,s.a)
		if err != .None {settle_native(s,{err=session_error(err)});return}
		ev.chars = string(owned)
	}
	defer delete(owned,s.a)
	f := vr.Facts{has_event=true,alive=!sync.dead,busy=sync.in_native || sync.in_hook,
	              vim=true,focused=s.viewport.focused,command=ev.command,
	              marked=ms.composing(sync),allows_text=ed.engine_allows_text_input(engine)}
	if !ev.command && f.alive && !f.busy {cancel_capture(s)}
	ctx := Modal_Event{s,event}
	out := vr.deliver(engine,sync,f,ev,{user=&ctx,gekko=modal_interpret,finish_mark=modal_finish})
	if out.route != .Engine || out.swallowed {return}
	d := out.dispatch
	err := code_error(d.err)
	if !out.sync_ok {err = .Native}
	if d.restored && err == .None {ed.engine_scroll_to_caret(engine)}
	r := Result{handled=true,changed=d.rev_before != d.rev_after || d.sel_before != d.sel_after,
	            redraw=vr.needs_damage(d,d.ran),err=err}
	// The composer never dispatches Ex file or application actions.
	finish_input(s,r)
	settle_native(s,r)
}
