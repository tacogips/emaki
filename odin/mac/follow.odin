#+build darwin
package main

import cf "../caret_follow"

host_follow :: proc(h: ^Host) {
	_ = cf.presented(&h.follow, rawptr(h.native.view))
}

host_disposition :: proc(user: rawptr, sequence: u32, committed: bool) {
	// lifetime: run_window owns the host through the last disposition and timer release.
	h := (^Host)(user)
	if !committed || h == nil || h.mode == .Smoke || h.failed || .Attached not_in h.up {return}
	host_follow(h)
	if h.follow.valid {_ = timer_start(h)}
}
