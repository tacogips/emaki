#+build darwin
package vim_route

// The native macOS side of the opt-in Vim binding: the portable policy of odin/vim_policy
// under its existing names, plus text-client settling and event delivery. The application
// (odin/mac/vim_native.odin) and the Quint replay (odin/mac/vim_replay) call these.
//
//   settle   one text-client resynchronization after a committed engine change
//   deliver  decides and executes exactly one owner for one key event
//
// Mirrors odin/mac/proofs/VimRoute.lean (decide) and odin/mac/vim_route.qnt.

import "../../editor"
import policy "../../vim_policy"
import msync "../sync"

Route :: policy.Route
Facts :: policy.Facts
decide :: policy.decide
KEY_RETURN :: policy.KEY_RETURN
KEY_TAB :: policy.KEY_TAB
KEY_BACKSPACE :: policy.KEY_BACKSPACE
KEY_ESCAPE :: policy.KEY_ESCAPE
KEY_KEYPAD_ENTER :: policy.KEY_KEYPAD_ENTER
Key_Event :: policy.Key_Event
Key_Kind :: policy.Key_Kind
PRIVATE_FIRST :: policy.PRIVATE_FIRST
PRIVATE_LAST :: policy.PRIVATE_LAST
decode_modal :: policy.decode_modal
Mode_Facts :: policy.Mode_Facts
read_only_allows :: policy.read_only_allows
Ex_Action :: policy.Ex_Action
MSG_MAX :: policy.MSG_MAX
trim_ascii :: policy.trim_ascii
classify_ex :: policy.classify_ex
append_bounded :: policy.append_bounded
ex_message :: policy.ex_message
Dispatch :: policy.Dispatch
dispatch_message :: policy.dispatch_message
dispatch_key :: policy.dispatch_key
needs_damage :: policy.needs_damage
status_text :: policy.status_text

// Resynchronizes the text client after a committed engine change. Never call with a live
// mark. Returns false when the text client lost synchronization.
settle :: proc(sy: ^msync.Sync, d: Dispatch) -> bool {
	if !d.ran || d.err != .None {
		return true
	}
	if d.restored {
		return msync.after_restore(sy)
	}
	if d.rev_after != d.rev_before || d.sel_after != d.sel_before {
		return msync.resync(sy)
	}
	return true
}

// ---- delivery ----------------------------------------------------------------------------

Deps :: struct {
	user:     rawptr,
	shortcut: proc(user: rawptr, ev: Key_Event), // at most once, only for Route.Shortcut
	gekko:    proc(user: rawptr, ev: Key_Event), // at most once, only for Route.Gekko
	// Called before the engine dispatch when the route is Engine and a mark is live
	// (permission was lost): must finish the mark. Returns false to stop the delivery.
	finish_mark: proc(user: rawptr) -> bool,
}

Delivery :: struct {
	route:    Route,
	kind:     Key_Kind,
	swallowed: bool, // Engine route with an undecodable key: consumed, nothing executed
	dispatch: Dispatch,
	sync_ok:  bool,
}

// Decides and executes exactly one owner for one key event. The caller passes the live
// facts (everything except `escape`, which is derived from the event here).
deliver :: proc(eng: ^editor.Engine, sy: ^msync.Sync, f: Facts, ev: Key_Event, deps: Deps) -> (out: Delivery) {
	f := f
	out.sync_ok = true
	key: string
	ctrl: bool
	if f.vim && f.has_event && !f.command {
		key, ctrl, out.kind = decode_modal(ev)
		f.escape = out.kind == .Escape
	}
	out.route = decide(f)
	switch out.route {
	case .Ignore:
	case .Shortcut:
		if deps.shortcut != nil {
			deps.shortcut(deps.user, ev)
		}
	case .Gekko:
		if deps.gekko != nil {
			deps.gekko(deps.user, ev)
		}
	case .Engine:
		if out.kind == .Unmapped {
			out.swallowed = true
			return
		}
		if f.marked && deps.finish_mark != nil && !deps.finish_mark(deps.user) {
			return
		}
		out.dispatch = dispatch_key(eng, key, ctrl)
		out.sync_ok = settle(sy, out.dispatch)
	}
	return
}
