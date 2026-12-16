#+test
package element_host

import "core:testing"
import "../page"

// Independent registry-level checks: alias identity, route order, frozen routing, callback
// reentry, error normalization, malformed successes and request validation.

order_string :: proc(log: []u8) -> string {
	// A..: 'A'+tag for a document notification, 'a'+tag for a release notification.
	buf := make([]u8, len(log), context.temp_allocator)
	for v, i in log {
		buf[i] = u8('A') + v if v < 100 else u8('a') + (v - 100)
	}
	return string(buf)
}

new_registry :: proc(t: ^testing.T) -> ^Registry {
	r := new(Registry)
	testing.expect_value(t, init(r, context.allocator), Error.None)
	return r
}

free_registry :: proc(t: ^testing.T, r: ^Registry) {
	testing.expect_value(t, destroy(r), Error.None)
	free(r)
}

@(test)
distinct_tables_notify_separately_and_aliases_collapse :: proc(t: ^testing.T) {
	log: [dynamic]u8
	defer delete(log)
	pa := Probe{tag = 0, log = &log}
	pb := Probe{tag = 1, log = &log}
	defer probe_free(&pa)
	defer probe_free(&pb)
	ta := make_renderer(&pa)
	tb := make_renderer(&pb)
	// Same user and identical procs but a distinct table address is a distinct renderer.
	tc := make_renderer(&pb)
	r := new_registry(t)
	defer free_registry(t, r)
	testing.expect_value(t, register(r, "a", &ta), Error.None)
	testing.expect_value(t, register(r, "b", &ta), Error.None)
	testing.expect_value(t, register(r, "c", &tb), Error.None)
	testing.expect_value(t, register(r, "d", &tc), Error.None)
	h, _ := open(r)
	testing.expect_value(t, report(r, h, 1, nil), Error.None)
	testing.expect_value(t, order_string(log[:]), "ABB")
	clear(&log)
	testing.expect_value(t, report(r, h, 1, nil), Error.None) // same revision, still notified
	testing.expect_value(t, order_string(log[:]), "ABB")
	clear(&log)
	testing.expect_value(t, release(r, h), Error.None)
	testing.expect_value(t, order_string(log[:]), "abb")
}

@(test)
replacement_keeps_position_and_removal_closes_the_gap :: proc(t: ^testing.T) {
	log: [dynamic]u8
	defer delete(log)
	pa := Probe{tag = 0, log = &log}
	pb := Probe{tag = 1, log = &log}
	defer probe_free(&pa)
	defer probe_free(&pb)
	ta := make_renderer(&pa)
	tb := make_renderer(&pb)
	r := new_registry(t)
	defer free_registry(t, r)
	testing.expect_value(t, register(r, "a", &ta), Error.None)
	testing.expect_value(t, register(r, "b", &tb), Error.None)
	testing.expect_value(t, register(r, "c", &ta), Error.None)
	testing.expect_value(t, register(r, "a", &ta), Error.None) // identical registration
	h, _ := open(r)
	_ = report(r, h, 1, nil)
	testing.expect_value(t, order_string(log[:]), "AB")
	testing.expect_value(t, release(r, h), Error.None)
	clear(&log)
	// a replaced in place by tb: routes [a:tb, b:tb, c:ta] -> B then A
	testing.expect_value(t, register(r, "a", &tb), Error.None)
	h, _ = open(r)
	_ = report(r, h, 1, nil)
	testing.expect_value(t, order_string(log[:]), "BA")
	testing.expect_value(t, release(r, h), Error.None)
	clear(&log)
	// remove a: routes [b:tb, c:ta] still B then A; remove b: [c:ta] only A
	testing.expect_value(t, unregister(r, "a"), Error.None)
	testing.expect_value(t, unregister(r, "a"), Error.Missing)
	testing.expect_value(t, unregister(r, "b"), Error.None)
	h, _ = open(r)
	_ = report(r, h, 1, nil)
	testing.expect_value(t, order_string(log[:]), "A")
	testing.expect_value(t, release(r, h), Error.None)
}

@(test)
routes_freeze_while_any_host_is_open_even_empty :: proc(t: ^testing.T) {
	p: Probe
	defer probe_free(&p)
	rt := make_renderer(&p)
	r := new_registry(t)
	defer free_registry(t, r)
	testing.expect_value(t, register(r, "a", &rt), Error.None)
	h, _ := open(r)
	testing.expect_value(t, register(r, "a", &rt), Error.In_Use) // replacement by self
	testing.expect_value(t, register(r, "b", &rt), Error.In_Use)
	testing.expect_value(t, register(r, "", nil), Error.In_Use) // before argument checks
	testing.expect_value(t, unregister(r, "a"), Error.In_Use)
	testing.expect_value(t, unregister(r, "absent"), Error.In_Use)
	pdf: Pdf_Renderer
	testing.expect_value(t, register_pdf(r, &pdf), Error.In_Use)
	testing.expect_value(t, release(r, h), Error.None)
	testing.expect_value(t, register(r, "b", &rt), Error.None)
}

@(test)
every_hook_sees_the_registry_busy :: proc(t: ^testing.T) {
	r := new_registry(t)
	defer free_registry(t, r)
	p: Probe
	defer probe_free(&p)
	p.nested = r
	rt := make_renderer(&p)
	testing.expect_value(t, register(r, "a", &rt), Error.None)
	h, _ := open(r)
	k := Key{1, "a", "x"}
	testing.expect_value(t, report(r, h, 1, []Key{k}), Error.None) // document hook
	_, err := render_element(r, Context{h, 1, k}, small_req()) // mount, draw_element
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, set_visible(r, h, 1, false), Error.None) // visibility
	testing.expect_value(t, report(r, h, 2, nil), Error.None) // retire (revision change)
	_, err = render(r, "a", "x", small_req()) // direct draw
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, release(r, h), Error.None) // release_host
	testing.expect_value(t, p.nested_other, 0)
	// document x2, mount, draw_element, visibility, retire, direct draw, release_host: 8 hooks
	// each attempting 7 operations
	testing.expect_value(t, p.nested_busy, 8 * 7)
}

@(test)
destroy_inside_hook_is_busy_and_destroy_with_open_hosts_releases_in_order :: proc(t: ^testing.T) {
	log: [dynamic]u8
	defer delete(log)
	p := Probe{tag = 0, log = &log}
	defer probe_free(&p)
	rt := make_renderer(&p)
	r := new(Registry)
	defer free(r)
	testing.expect_value(t, init(r, context.allocator), Error.None)
	testing.expect_value(t, register(r, "a", &rt), Error.None)
	h1, _ := open(r)
	h2, _ := open(r)
	k1 := Key{1, "a", "x"}
	k2 := Key{2, "a", "x"}
	_ = report(r, h1, 1, []Key{k1})
	_ = report(r, h2, 1, []Key{k2})
	draw_key(t, r, h1, 1, k1)
	draw_key(t, r, h2, 1, k2)
	clear(&log)
	testing.expect_value(t, destroy(r), Error.None)
	testing.expect_value(t, order_string(log[:]), "aa")
	testing.expect_value(t, len(p.retired), 2)
	testing.expect_value(t, retired_ids(&p)[0], u64(1))
	testing.expect_value(t, retired_ids(&p)[1], u64(2))
	testing.expect_value(t, p.released, 2)
	testing.expect_value(t, p.released_hosts[0], h1.serial)
	testing.expect_value(t, p.released_hosts[1], h2.serial)
	// destroyed registry is closed; its tokens are expired
	testing.expect_value(t, release(r, h1), Error.Closed)
	testing.expect_value(t, destroy(r), Error.None)
}

@(test)
nil_closed_and_double_init_registries :: proc(t: ^testing.T) {
	testing.expect_value(t, init(nil, context.allocator), Error.Invalid)
	testing.expect_value(t, destroy(nil), Error.Invalid)
	zero: Registry
	testing.expect_value(t, destroy(&zero), Error.None)
	h, err := open(&zero)
	testing.expect_value(t, err, Error.Closed)
	testing.expect_value(t, h, Host{})
	testing.expect_value(t, report(&zero, Host{1, 1}, 1, nil), Error.Closed)
	testing.expect_value(t, release(&zero, Host{1, 1}), Error.Closed)
	_, ierr := inspect(&zero, Host{1, 1})
	testing.expect_value(t, ierr, Error.Closed)
	_, rerr := render(&zero, "a", "", small_req())
	testing.expect_value(t, rerr, Error.Closed)
	testing.expect_value(t, register(&zero, "a", &nested_dummy), Error.Closed)
	testing.expect_value(t, register(nil, "a", &nested_dummy), Error.Invalid)
	r := new_registry(t)
	defer free_registry(t, r)
	testing.expect_value(t, init(r, context.allocator), Error.In_Use)
	// Busy wins everywhere while inside an operation.
	r.busy = true
	testing.expect_value(t, init(r, context.allocator), Error.Busy)
	testing.expect_value(t, destroy(r), Error.Busy)
	_, oerr := open(r)
	testing.expect_value(t, oerr, Error.Busy)
	r.busy = false
}

@(test)
incarnations_are_unique_and_expire_stale_tokens :: proc(t: ^testing.T) {
	p: Probe
	defer probe_free(&p)
	rt := make_renderer(&p)
	r: Registry
	testing.expect_value(t, init(&r, context.allocator), Error.None)
	_ = register(&r, "a", &rt)
	h, _ := open(&r)
	first := r.incarnation
	testing.expect(t, first != 0)
	testing.expect_value(t, destroy(&r), Error.None)
	testing.expect_value(t, init(&r, context.allocator), Error.None)
	defer destroy(&r)
	testing.expect(t, r.incarnation != first && r.incarnation != 0)
	_ = register(&r, "a", &rt)
	h2, _ := open(&r)
	testing.expect_value(t, h2.serial, u64(1)) // serials restart per incarnation
	// the same address and the same serial, but an earlier incarnation
	testing.expect_value(t, report(&r, h, 1, nil), Error.Stale)
	testing.expect_value(t, set_visible(&r, h, 1, true), Error.Stale)
	testing.expect_value(t, release(&r, h), Error.Stale)
	_, err := render_element(&r, Context{h, 1, Key{1, "a", ""}}, small_req())
	testing.expect_value(t, err, Error.Stale)
	_, ierr := inspect(&r, h)
	testing.expect_value(t, ierr, Error.Stale)
	// zero, foreign and unknown tokens
	for bad in ([]Host{{}, {r.incarnation, 0}, {r.incarnation, 99}, {r.incarnation + 1, 1}}) {
		testing.expect_value(t, report(&r, bad, 1, nil), Error.Stale)
		testing.expect_value(t, release(&r, bad), Error.Stale)
	}
	testing.expect_value(t, len(p.docs), 0)
	testing.expect_value(t, p.released, 1) // only the first registry's teardown notified
	testing.expect_value(t, release(&r, h2), Error.None)
	testing.expect_value(t, p.released, 2)
}

@(test)
host_serials_are_never_reused_and_overflow_is_reported :: proc(t: ^testing.T) {
	r := new_registry(t)
	defer free_registry(t, r)
	h1, _ := open(r)
	testing.expect_value(t, release(r, h1), Error.None)
	h2, _ := open(r)
	testing.expect_value(t, h2.serial, h1.serial + 1)
	testing.expect_value(t, report(r, h1, 1, nil), Error.Stale)
	r.last_serial = max(u64) - 1
	h3, err := open(r)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, h3.serial, max(u64))
	h4, err4 := open(r)
	testing.expect_value(t, err4, Error.Overflow)
	testing.expect_value(t, h4, Host{})
	testing.expect_value(t, release(r, h3), Error.None)
	_, err = open(r)
	testing.expect_value(t, err, Error.Overflow) // still never wraps
}

@(test)
callback_codes_are_passed_through_or_mapped_to_callback :: proc(t: ^testing.T) {
	p: Probe
	defer probe_free(&p)
	rt := Renderer{user = &p, draw = probe_draw}
	r := new_registry(t)
	defer free_registry(t, r)
	_ = register(r, "a", &rt)
	passthrough := []Error{.Needs_Context, .Invalid_Spec, .Invalid_Source, .Unavailable, .Out_Of_Range, .Backend, .Callback, .Overflow, .Out_Of_Memory, .Cancelled}
	for code in passthrough {
		p.fail_draw = code
		res, err := render(r, "a", "", small_req())
		testing.expect_value(t, err, code)
		testing.expect(t, res.tag == .Placeholder || err == .Overflow || err == .Out_Of_Memory || err == .Cancelled)
	}
	unmapped := []Error{.Invalid, .Busy, .In_Use, .Closed, .Missing, .Stale, .Hidden, .Duplicate_Id}
	for code in unmapped {
		p.fail_draw = code
		res, err := render(r, "a", "", small_req())
		testing.expect_value(t, err, Error.Callback)
		testing.expect_value(t, res.reason, Placeholder_Reason.Callback)
		testing.expect_value(t, res.label, "Element renderer failed")
	}
	// every label is the exact static text
	labels := [Placeholder_Reason]string {
		.Missing        = "Unsupported element: ",
		.Needs_Context  = "PDF embed needs a host context",
		.Invalid_Spec   = "Invalid PDF embed",
		.Invalid_Source = "Invalid PDF source",
		.Unavailable    = "PDF source unavailable",
		.Out_Of_Range   = "PDF page out of range",
		.Backend        = "PDF rendering failed",
		.Callback       = "Element renderer failed",
	}
	for want, reason in labels {
		testing.expect_value(t, placeholder_label(reason), want)
	}
}

@(test)
malformed_successes_and_error_outputs_are_cleaned_up :: proc(t: ^testing.T) {
	p: Probe
	defer probe_free(&p)
	rt := Renderer{user = &p, draw = probe_draw}
	r := new_registry(t)
	defer free_registry(t, r)
	_ = register(r, "a", &rt)
	// Empty, Placeholder, token with pixel storage and a Pdf with an invalid range are Callback.
	for mode in ([]Output_Mode{.Empty, .Placeholder, .Pixels_On_Token, .Bad_Pdf}) {
		p.output = mode
		res, err := render(r, "a", "", small_req())
		testing.expect_value(t, err, Error.Callback)
		testing.expect_value(t, res.tag, Result_Tag.Placeholder)
		testing.expect(t, res.pdf.bitmap.pixels == nil)
	}
	// An explicit error wins over output, and the output storage is destroyed (tracked leak check).
	p.output = .Pixels_On_Token
	p.fail_draw = .Unavailable
	_, err := render(r, "a", "", small_req())
	testing.expect_value(t, err, Error.Unavailable)
	// result_destroy clears the bitmap whatever the tag says and is safe twice.
	bm, _ := page.bitmap_init(1, 1, context.allocator)
	res := Result{tag = Result_Tag(200), pdf = Pdf_Pixels{bitmap = bm}}
	result_destroy(&res)
	result_destroy(&res)
	result_destroy(nil)
	testing.expect_value(t, res.tag, Result_Tag.Empty)
}

@(test)
request_validation_precedes_every_callback :: proc(t: ^testing.T) {
	p: Probe
	defer probe_free(&p)
	rt := make_renderer(&p)
	r := new_registry(t)
	defer free_registry(t, r)
	_ = register(r, "a", &rt)
	h, _ := open(r)
	k := Key{1, "a", ""}
	_ = report(r, h, 1, []Key{k})
	tok, cres := page.cancel_token_create()
	testing.expect_value(t, cres, page.Resource_Error.None)
	defer page.cancel_token_release(&tok)
	cases := []struct {
		req:  Request,
		want: Error,
	} {
		{Request{width = 0, height = 4, allocator = context.allocator}, .Invalid},
		{Request{width = 4, height = 0, allocator = context.allocator}, .Invalid},
		{Request{width = 4, height = 4}, .Invalid}, // zero allocator
		{Request{width = max(u32), height = max(u32), allocator = context.allocator}, .Overflow},
		{Request{width = 4, height = 4, allocator = context.allocator, cancel = &tok}, .None},
	}
	for c in cases {
		_, err := render_element(r, Context{h, 1, k}, c.req)
		testing.expect_value(t, err, c.want)
		_, err = render(r, "a", "", c.req)
		testing.expect_value(t, err, c.want)
	}
	// Invalid beats Overflow beats Cancelled; a cancelled token blocks mount and draw.
	page.cancel_token_cancel(tok)
	mounts, draws, direct := p.mounts, p.draws, p.direct_draws
	creq := Request{width = 4, height = 4, allocator = context.allocator, cancel = &tok}
	_, err := render_element(r, Context{h, 1, Key{2, "a", ""}}, creq)
	testing.expect_value(t, err, Error.Stale) // membership precedes request checks
	_, err = render_element(r, Context{h, 1, k}, creq)
	testing.expect_value(t, err, Error.Cancelled)
	_, err = render(r, "a", "", creq)
	testing.expect_value(t, err, Error.Cancelled)
	huge := Request{width = max(u32), height = max(u32), allocator = context.allocator, cancel = &tok}
	_, err = render(r, "a", "", huge)
	testing.expect_value(t, err, Error.Overflow)
	_, err = render(r, "missing", "", huge)
	testing.expect_value(t, err, Error.Missing)
	testing.expect_value(t, p.mounts, mounts)
	testing.expect_value(t, p.draws, draws)
	testing.expect_value(t, p.direct_draws, direct)
	// A nil-cell token is uncancelled.
	empty: page.Cancel_Token
	zreq := Request{width = 4, height = 4, allocator = context.allocator, cancel = &empty}
	_, err = render(r, "a", "", zreq)
	testing.expect_value(t, err, Error.None)
}

@(test)
direct_only_routes_never_mount_and_direct_dispatch_validates_inputs :: proc(t: ^testing.T) {
	p: Probe
	defer probe_free(&p)
	rt := Renderer{user = &p, draw = probe_draw}
	r := new_registry(t)
	defer free_registry(t, r)
	_ = register(r, "a", &rt)
	h, _ := open(r)
	k := Key{7, "a", "x"}
	_ = report(r, h, 1, []Key{k})
	res, err := render_element(r, Context{h, 1, k}, small_req())
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, res.token, u64(77))
	snap, _ := inspect(r, h)
	_, serial := snapshot_row(snap, 0)
	testing.expect_value(t, serial, u64(0))
	testing.expect_value(t, p.direct_draws, 1)
	_, err = render(r, "", "x", small_req())
	testing.expect_value(t, err, Error.Invalid)
	_, err = render(r, "a", "\xff", small_req())
	testing.expect_value(t, err, Error.Invalid)
	_, err = render(r, "a", "a\x00b", small_req()) // embedded zero bytes are ordinary payload
	testing.expect_value(t, err, Error.None)
}

@(test)
failed_mounts_retire_provisional_handles_and_nil_success_is_callback :: proc(t: ^testing.T) {
	p: Probe
	defer probe_free(&p)
	rt := make_renderer(&p)
	r := new_registry(t)
	defer free_registry(t, r)
	_ = register(r, "a", &rt)
	h, _ := open(r)
	k := Key{1, "a", ""}
	_ = report(r, h, 1, []Key{k})
	p.fail_mount = .Backend
	res, err := render_element(r, Context{h, 1, k}, small_req())
	testing.expect_value(t, err, Error.Backend)
	testing.expect_value(t, res.reason, Placeholder_Reason.Backend)
	testing.expect_value(t, len(p.retired), 1) // a non-nil handle next to an error is retired once
	testing.expect_value(t, p.draws, 0)
	p.fail_mount = .None
	p.mount_nil = true
	_, err = render_element(r, Context{h, 1, k}, small_req())
	testing.expect_value(t, err, Error.Callback)
	testing.expect_value(t, len(p.retired), 1)
	p.mount_nil = false
	draw_key(t, r, h, 1, k)
	snap, _ := inspect(r, h)
	_, serial := snapshot_row(snap, 0)
	testing.expect_value(t, serial, u64(1)) // failed attempts consumed no number
}

@(test)
late_cancellation_rolls_back_the_provisional_mount :: proc(t: ^testing.T) {
	p: Probe
	defer probe_free(&p)
	rt := make_renderer(&p)
	r := new_registry(t)
	defer free_registry(t, r)
	_ = register(r, "a", &rt)
	h, _ := open(r)
	k := Key{1, "a", ""}
	_ = report(r, h, 1, []Key{k})
	tok, _ := page.cancel_token_create()
	defer page.cancel_token_release(&tok)
	p.cancel = &tok
	req := Request{width = 4, height = 4, allocator = context.allocator, cancel = &tok}
	_, err := render_element(r, Context{h, 1, k}, req)
	testing.expect_value(t, err, Error.Cancelled)
	testing.expect_value(t, len(p.retired), 1)
	snap, _ := inspect(r, h)
	_, serial := snapshot_row(snap, 0)
	testing.expect_value(t, serial, u64(0))
}

@(test)
redraw_failure_keeps_the_attached_slot :: proc(t: ^testing.T) {
	p: Probe
	defer probe_free(&p)
	rt := make_renderer(&p)
	r := new_registry(t)
	defer free_registry(t, r)
	_ = register(r, "a", &rt)
	h, _ := open(r)
	k := Key{1, "a", ""}
	_ = report(r, h, 1, []Key{k})
	draw_key(t, r, h, 1, k)
	p.fail_draw = .Backend
	_, err := render_element(r, Context{h, 1, k}, small_req())
	testing.expect_value(t, err, Error.Backend)
	testing.expect_value(t, len(p.retired), 0)
	testing.expect_value(t, p.mounts, 1)
	p.fail_draw = .None
	draw_key(t, r, h, 1, k)
	testing.expect_value(t, p.mounts, 1)
	snap, _ := inspect(r, h)
	_, serial := snapshot_row(snap, 0)
	testing.expect_value(t, serial, u64(1))
}

@(test)
mount_serial_exhaustion_is_checked_before_mount :: proc(t: ^testing.T) {
	p: Probe
	defer probe_free(&p)
	rt := make_renderer(&p)
	r := new_registry(t)
	defer free_registry(t, r)
	_ = register(r, "a", &rt)
	h, _ := open(r)
	k := Key{1, "a", ""}
	_ = report(r, h, 1, []Key{k})
	r.head.last_mount = max(u64)
	_, err := render_element(r, Context{h, 1, k}, small_req())
	testing.expect_value(t, err, Error.Overflow)
	testing.expect_value(t, p.mounts, 0)
	testing.expect_value(t, len(p.retired), 0)
	r.head.last_mount = max(u64) - 1
	draw_key(t, r, h, 1, k)
	snap, _ := inspect(r, h)
	_, serial := snapshot_row(snap, 0)
	testing.expect_value(t, serial, max(u64))
}

@(test)
unsupported_reported_kinds_are_admitted_and_get_a_placeholder :: proc(t: ^testing.T) {
	r := new_registry(t)
	defer free_registry(t, r)
	h, _ := open(r)
	k := Key{3, "unknown", "payload"}
	testing.expect_value(t, report(r, h, 1, []Key{k}), Error.None)
	res, err := render_element(r, Context{h, 1, k}, small_req())
	testing.expect_value(t, err, Error.Missing)
	testing.expect_value(t, res.reason, Placeholder_Reason.Missing)
	testing.expect_value(t, res.kind, "unknown")
	_, err = render_element(r, Context{h, 1, Key{3, "unknown", "other"}}, small_req())
	testing.expect_value(t, err, Error.Stale)
}
