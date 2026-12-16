#+test
package element_host

import "base:runtime"
import "core:testing"
import "../page"

// ---------------------------------------------------------------------------
// Shared contextual renderer double. Every handle is its 1-based mount order; ids[h-1] is the
// key id it was mounted for. Hooks record ordered effects and optionally re-enter the registry.

Output_Mode :: enum u8 {
	Token,
	Empty,
	Placeholder,
	Pixels_On_Token, // a token tag that carries pixel storage (malformed)
	Bad_Pdf, // a Pdf tag with an invalid range (malformed)
}

Probe :: struct {
	tag:          u8,
	log:          ^[dynamic]u8, // shared document/release order log
	next_handle:  uintptr,
	mounts:       int,
	draws:        int,
	direct_draws: int,
	retired:      [dynamic]uintptr,
	hidden:       [dynamic]uintptr,
	shown:        [dynamic]uintptr,
	ids:          [dynamic]u64,
	docs:         [dynamic]u64,
	released:     int,
	released_hosts: [dynamic]u64,
	fail_draw:    Error,
	fail_mount:   Error,
	mount_nil:    bool,
	output:       Output_Mode,
	cancel:       ^page.Cancel_Token, // cancelled while a draw is in flight
	nested:       ^Registry, // when set, every hook tries to mutate this registry
	nested_busy:  int,
	nested_other: int,
}

probe_free :: proc(p: ^Probe) {
	delete(p.retired)
	delete(p.hidden)
	delete(p.shown)
	delete(p.ids)
	delete(p.docs)
	delete(p.released_hosts)
}

nested_dummy := Renderer {
	draw = probe_draw,
}

probe_nested :: proc(p: ^Probe) {
	if p.nested == nil {
		return
	}
	n := p.nested
	count :: proc(pp: ^Probe, e: Error) {
		if e == .Busy {
			pp.nested_busy += 1
		} else {
			pp.nested_other += 1
		}
	}
	_, oerr := open(n)
	count(p, oerr)
	count(p, register(n, "zz", &nested_dummy))
	count(p, unregister(n, "zz"))
	count(p, destroy(n))
	count(p, release(n, Host{1, 1}))
	count(p, report(n, Host{1, 1}, 1, nil))
	_, ierr := inspect(n, Host{1, 1})
	count(p, ierr)
}

probe_result :: proc(p: ^Probe, slot: rawptr) -> Result {
	switch p.output {
	case .Token:
		return Result{tag = .Token, token = u64(uintptr(slot))}
	case .Empty:
		return Result{}
	case .Placeholder:
		return Result{tag = .Placeholder}
	case .Pixels_On_Token:
		bm, _ := page.bitmap_init(2, 2, context.allocator)
		return Result{tag = .Token, pdf = Pdf_Pixels{bitmap = bm}}
	case .Bad_Pdf:
		bm, _ := page.bitmap_init(2, 2, context.allocator)
		return Result{tag = .Pdf, pdf = Pdf_Pixels{bitmap = bm}}
	}
	return {}
}

probe_mount :: proc(user: rawptr, ctx: Context, allocator: runtime.Allocator) -> (rawptr, Error) {
	p := cast(^Probe)user
	probe_nested(p)
	p.mounts += 1
	if p.mount_nil {
		return nil, .None
	}
	p.next_handle += 1
	append(&p.ids, ctx.key.id)
	if p.fail_mount != .None {
		return rawptr(p.next_handle), p.fail_mount
	}
	return rawptr(p.next_handle), .None
}

probe_draw_element :: proc(user: rawptr, ctx: Context, slot: rawptr, req: Request) -> (Result, Error) {
	p := cast(^Probe)user
	probe_nested(p)
	p.draws += 1
	if p.cancel != nil {
		page.cancel_token_cancel(p.cancel^)
	}
	res := probe_result(p, slot)
	if p.fail_draw != .None {
		return res, p.fail_draw
	}
	return res, .None
}

probe_draw :: proc(user: rawptr, kind, payload: string, req: Request) -> (Result, Error) {
	p := cast(^Probe)user
	if p == nil {
		return Result{tag = .Token, token = 77}, .None
	}
	probe_nested(p)
	p.direct_draws += 1
	if p.fail_draw != .None {
		return probe_result(p, nil), p.fail_draw
	}
	if p.output != .Token {
		return probe_result(p, nil), .None
	}
	return Result{tag = .Token, token = 77}, .None
}

probe_retire :: proc(user: rawptr, slot: rawptr) {
	p := cast(^Probe)user
	probe_nested(p)
	append(&p.retired, uintptr(slot))
}

probe_visibility :: proc(user: rawptr, slot: rawptr, visible: bool) {
	p := cast(^Probe)user
	probe_nested(p)
	if visible {
		append(&p.shown, uintptr(slot))
	} else {
		append(&p.hidden, uintptr(slot))
	}
}

probe_document :: proc(user: rawptr, h: Host, rev: u64, keys: []Key) {
	p := cast(^Probe)user
	probe_nested(p)
	append(&p.docs, rev)
	if p.log != nil {
		append(p.log, p.tag)
	}
}

probe_release :: proc(user: rawptr, h: Host) {
	p := cast(^Probe)user
	probe_nested(p)
	p.released += 1
	append(&p.released_hosts, h.serial)
	if p.log != nil {
		append(p.log, p.tag + 100)
	}
}

make_renderer :: proc(p: ^Probe) -> Renderer {
	return Renderer {
		user         = p,
		draw         = probe_draw,
		mount        = probe_mount,
		draw_element = probe_draw_element,
		retire       = probe_retire,
		visibility   = probe_visibility,
		document     = probe_document,
		release_host = probe_release,
	}
}

small_req :: proc() -> Request {
	return Request{width = 4, height = 4, allocator = context.allocator}
}

// Handles retired, as key ids, in retirement order.
retired_ids :: proc(p: ^Probe, allocator := context.temp_allocator) -> []u64 {
	out := make([]u64, len(p.retired), allocator)
	for h, i in p.retired {
		out[i] = p.ids[int(h) - 1]
	}
	return out
}

draw_key :: proc(t: ^testing.T, r: ^Registry, h: Host, rev: u64, k: Key, loc := #caller_location) {
	res, err := render_element(r, Context{h, rev, k}, small_req())
	testing.expect_value(t, err, Error.None, loc)
	result_destroy(&res)
}

// ---------------------------------------------------------------------------

@(test)
aliases_notify_once_and_missing_kind_is_a_placeholder :: proc(t: ^testing.T) {
	p: Probe
	defer probe_free(&p)
	rt := make_renderer(&p)
	r: Registry
	testing.expect_value(t, init(&r, context.allocator), Error.None)
	testing.expect_value(t, register(&r, "a", &rt), Error.None)
	testing.expect_value(t, register(&r, "b", &rt), Error.None)
	res, err := render(&r, "x", "p", small_req())
	testing.expect_value(t, err, Error.Missing)
	testing.expect_value(t, res.reason, Placeholder_Reason.Missing)
	testing.expect_value(t, res.kind, "x")
	testing.expect_value(t, res.label, "Unsupported element: ")
	h, oerr := open(&r)
	testing.expect_value(t, oerr, Error.None)
	testing.expect_value(t, register(&r, "c", &rt), Error.In_Use)
	testing.expect_value(t, report(&r, h, 1, nil), Error.None)
	testing.expect_value(t, len(p.docs), 1)
	testing.expect_value(t, release(&r, h), Error.None)
	testing.expect_value(t, release(&r, h), Error.Stale)
	testing.expect_value(t, p.released, 1)
	testing.expect_value(t, destroy(&r), Error.None)
}

@(test)
only_reported_visible_keys_reach_the_renderer :: proc(t: ^testing.T) {
	p: Probe
	defer probe_free(&p)
	rt := make_renderer(&p)
	r: Registry
	testing.expect_value(t, init(&r, context.allocator), Error.None)
	defer destroy(&r)
	testing.expect_value(t, register(&r, "a", &rt), Error.None)
	h, _ := open(&r)
	key := Key{1, "a", "one"}
	testing.expect_value(t, report(&r, h, 5, []Key{key}), Error.None)
	_, err := render_element(&r, Context{h, 5, Key{1, "a", "two"}}, small_req())
	testing.expect_value(t, err, Error.Stale)
	_, err = render_element(&r, Context{h, 4, key}, small_req())
	testing.expect_value(t, err, Error.Stale)
	testing.expect_value(t, p.mounts, 0)
	res, err2 := render_element(&r, Context{h, 5, key}, small_req())
	testing.expect_value(t, err2, Error.None)
	testing.expect_value(t, res.token, u64(1))
	testing.expect_value(t, set_visible(&r, h, 5, false), Error.None)
	_, err = render_element(&r, Context{h, 5, key}, small_req())
	testing.expect_value(t, err, Error.Hidden)
	testing.expect_value(t, len(p.hidden), 1)
}

@(test)
failed_first_draw_retires_and_retries_with_the_same_serial :: proc(t: ^testing.T) {
	p: Probe
	defer probe_free(&p)
	rt := make_renderer(&p)
	r: Registry
	testing.expect_value(t, init(&r, context.allocator), Error.None)
	defer destroy(&r)
	testing.expect_value(t, register(&r, "a", &rt), Error.None)
	h, _ := open(&r)
	key := Key{1, "a", ""}
	testing.expect_value(t, report(&r, h, 1, []Key{key}), Error.None)
	p.fail_draw = .Backend
	res, err := render_element(&r, Context{h, 1, key}, small_req())
	testing.expect_value(t, err, Error.Backend)
	testing.expect_value(t, res.reason, Placeholder_Reason.Backend)
	testing.expect_value(t, len(p.retired), 1)
	snap, _ := inspect(&r, h)
	_, serial := snapshot_row(snap, 0)
	testing.expect_value(t, serial, u64(0))
	p.fail_draw = .None
	_, err = render_element(&r, Context{h, 1, key}, small_req())
	testing.expect_value(t, err, Error.None)
	snap, _ = inspect(&r, h)
	_, serial = snapshot_row(snap, 0)
	testing.expect_value(t, serial, u64(1))
}

@(test)
deleted_mounts_keep_sixteen_tombstones_and_undo_restores :: proc(t: ^testing.T) {
	p: Probe
	defer probe_free(&p)
	rt := make_renderer(&p)
	r: Registry
	testing.expect_value(t, init(&r, context.allocator), Error.None)
	defer destroy(&r)
	testing.expect_value(t, register(&r, "a", &rt), Error.None)
	h, _ := open(&r)
	keys: [17]Key
	for i in 0 ..< 17 {
		keys[i] = Key{u64(i), "a", "p"}
	}
	testing.expect_value(t, report(&r, h, 1, keys[:]), Error.None)
	for k in keys {
		draw_key(t, &r, h, 1, k)
	}
	testing.expect_value(t, report(&r, h, 1, nil), Error.None)
	snap, _ := inspect(&r, h)
	testing.expect_value(t, snap.fifo_len, 16)
	testing.expect_value(t, len(p.retired), 1) // the oldest fell out
	testing.expect_value(t, p.retired[0], uintptr(1))
	testing.expect_value(t, report(&r, h, 1, []Key{keys[16]}), Error.None)
	snap, _ = inspect(&r, h)
	_, serial := snapshot_row(snap, 0)
	testing.expect_value(t, serial, u64(17))
	testing.expect_value(t, snap.fifo_len, 15)
	// A new revision starts cold and retires everything.
	testing.expect_value(t, report(&r, h, 2, []Key{keys[16]}), Error.None)
	snap, _ = inspect(&r, h)
	_, serial = snapshot_row(snap, 0)
	testing.expect_value(t, serial, u64(0))
	testing.expect_value(t, snap.fifo_len, 0)
	testing.expect_value(t, len(p.retired), 17)
}

@(test)
invalid_registration_shapes_are_rejected :: proc(t: ^testing.T) {
	r: Registry
	testing.expect_value(t, init(&r, runtime.Allocator{}), Error.Invalid)
	testing.expect_value(t, init(&r, context.allocator), Error.None)
	defer destroy(&r)
	bad := Renderer{}
	testing.expect_value(t, register(&r, "a", &bad), Error.Invalid)
	partial := Renderer{draw = probe_draw, mount = probe_mount}
	testing.expect_value(t, register(&r, "a", &partial), Error.Invalid)
	vis_only := Renderer{draw = probe_draw, visibility = probe_visibility}
	testing.expect_value(t, register(&r, "a", &vis_only), Error.Invalid)
	ok := Renderer{draw = probe_draw}
	testing.expect_value(t, register(&r, "", &ok), Error.Invalid)
	testing.expect_value(t, register(&r, "a", nil), Error.Invalid)
	testing.expect_value(t, register(&r, "\xff", &ok), Error.Invalid)
	testing.expect_value(t, register(&r, "a", &ok), Error.None)
	testing.expect_value(t, unregister(&r, "zz"), Error.Missing)
	testing.expect_value(t, destroy(nil), Error.Invalid)
}

@(test)
markdown_positions_and_literals :: proc(t: ^testing.T) {
	md: Markdown
	input := "日\r\n![[a.pdf#page=1]]\n![[b.PDF#pages=1-2]]"
	testing.expect_value(t, markdown_init(&md, input, context.allocator), Error.None)
	defer markdown_destroy(&md)
	els := markdown_elements(&md)
	testing.expect_value(t, len(els), 2)
	testing.expect_value(t, els[0].pos, uint(5))
	testing.expect_value(t, els[1].pos, uint(9))
	plain: Markdown
	testing.expect_value(t, markdown_init(&plain, "![[a.pdf.bak]]\n```\n![[x.pdf#page=1]]\n```\n", context.allocator), Error.None)
	defer markdown_destroy(&plain)
	testing.expect_value(t, len(markdown_elements(&plain)), 0)
	testing.expect_value(t, markdown_init(&plain, "x", context.allocator), Error.In_Use)
}
