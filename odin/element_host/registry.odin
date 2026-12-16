package element_host

// registry.odin: registration, routing, direct dispatch and result settlement.
//
// Routes are borrowed immutable Renderer tables keyed by kind. Identity of a renderer is its
// table address, so aliases collapse in document/release notifications. Routes freeze while
// any host is open. One guard flag spans every public operation including callbacks, so a
// callback that re-enters the same registry receives .Busy.

import "base:intrinsics"
import "base:runtime"
import "core:unicode/utf8"
import "../page"

Route :: struct {
	kind:     string, // owned by the registry allocator
	renderer: ^Renderer, // borrowed
}

Registry :: struct {
	allocator:   runtime.Allocator,
	incarnation: u64, // zero means closed
	busy:        bool,
	routes:      []Route,
	head, tail:  ^Host_State, // open hosts in creation order
	open_hosts:  int,
	last_serial: u64, // last assigned host serial
}

@(private)
last_incarnation: u64

@(private)
next_incarnation :: proc() -> u64 {
	for {
		old := intrinsics.atomic_load(&last_incarnation)
		if old == max(u64) {
			return 0
		}
		if _, ok := intrinsics.atomic_compare_exchange_strong(&last_incarnation, old, old + 1); ok {
			return old + 1
		}
	}
}

@(private)
enter :: proc(r: ^Registry) -> Error {
	if r == nil {
		return .Invalid
	}
	if r.busy {
		return .Busy
	}
	r.busy = true
	return .None
}

@(private)
leave :: proc(r: ^Registry) {
	r.busy = false
}

// enter_live additionally requires an initialized registry.
@(private)
enter_live :: proc(r: ^Registry) -> Error {
	if err := enter(r); err != .None {
		return err
	}
	if r.incarnation == 0 {
		r.busy = false
		return .Closed
	}
	return .None
}

// init starts a registry from zero. r must stay at a stable address until destroy.
init :: proc(r: ^Registry, allocator: runtime.Allocator) -> Error {
	if r == nil {
		return .Invalid
	}
	if r.busy {
		return .Busy
	}
	if r.incarnation != 0 {
		return .In_Use
	}
	if allocator.procedure == nil {
		return .Invalid
	}
	inc := next_incarnation()
	if inc == 0 {
		r^ = {}
		return .Overflow
	}
	r^ = {}
	r.allocator = allocator
	r.incarnation = inc
	return .None
}

// destroy releases open hosts in creation order, then routes, then zeroes the registry.
// Zero or already closed values succeed.
destroy :: proc(r: ^Registry) -> Error {
	if r == nil {
		return .Invalid
	}
	if r.busy {
		return .Busy
	}
	if r.incarnation == 0 {
		return .None
	}
	r.busy = true
	for r.head != nil {
		close_host(r, r.head)
	}
	for route in r.routes {
		free_string(route.kind, r.allocator)
	}
	delete(r.routes, r.allocator)
	r^ = {}
	return .None
}

// ---------------------------------------------------------------------------
// Small owned-string helpers

@(private)
clone_string :: proc(s: string, allocator: runtime.Allocator) -> (out: string, ok: bool) {
	if len(s) == 0 {
		return "", true
	}
	buf, err := make([]u8, len(s), allocator)
	if err != nil {
		return "", false
	}
	copy(buf, transmute([]u8)s)
	return string(buf), true
}

@(private)
free_string :: proc(s: string, allocator: runtime.Allocator) {
	if len(s) > 0 {
		delete(s, allocator)
	}
}

@(private)
valid_kind :: proc(kind: string) -> bool {
	return len(kind) > 0 && utf8.valid_string(kind)
}

@(private)
keys_equal :: proc(a, b: Key) -> bool {
	return a.id == b.id && a.kind == b.kind && a.payload == b.payload
}

// ---------------------------------------------------------------------------
// Registration

@(private)
renderer_valid :: proc(rt: ^Renderer) -> bool {
	if rt == nil || rt.draw == nil {
		return false
	}
	group := rt.mount != nil || rt.draw_element != nil || rt.retire != nil
	if group && !(rt.mount != nil && rt.draw_element != nil && rt.retire != nil) {
		return false
	}
	if rt.visibility != nil && !group {
		return false
	}
	return true
}

@(private)
find_route :: proc(r: ^Registry, kind: string) -> int {
	for route, i in r.routes {
		if route.kind == kind {
			return i
		}
	}
	return -1
}

@(private)
route_for :: proc(r: ^Registry, kind: string) -> ^Renderer {
	i := find_route(r, kind)
	if i < 0 {
		return nil
	}
	return r.routes[i].renderer
}

Route_Request :: struct {
	kind:     string,
	renderer: ^Renderer,
}

// install stages every entry and commits all of them together. Entries must have distinct
// kinds. On any allocation failure the previous routes and their order stay untouched.
@(private)
install :: proc(r: ^Registry, entries: []Route_Request) -> Error {
	added := 0
	for e in entries {
		if find_route(r, e.kind) < 0 {
			added += 1
		}
	}
	if added == 0 {
		for e in entries {
			r.routes[find_route(r, e.kind)].renderer = e.renderer
		}
		return .None
	}
	n := len(r.routes)
	if n > max(int) / size_of(Route) - added {
		return .Overflow
	}
	next, merr := make([]Route, n + added, r.allocator)
	if merr != nil {
		return .Out_Of_Memory
	}
	copy(next, r.routes)
	filled := n
	for e in entries {
		if find_route(r, e.kind) >= 0 {
			continue
		}
		owned, ok := clone_string(e.kind, r.allocator)
		if !ok {
			for k in n ..< filled {
				free_string(next[k].kind, r.allocator)
			}
			delete(next, r.allocator)
			return .Out_Of_Memory
		}
		next[filled] = Route{owned, e.renderer}
		filled += 1
	}
	// Commit: replacements in place, then publish the grown slice.
	for e in entries {
		if i := find_route(r, e.kind); i >= 0 {
			next[i].renderer = e.renderer
		}
	}
	delete(r.routes, r.allocator)
	r.routes = next
	return .None
}

// register copies kind and borrows renderer until the last alias disappears. Replacement
// keeps the route's position. Routes freeze while any host is open.
register :: proc(r: ^Registry, kind: string, renderer: ^Renderer) -> Error {
	if err := enter_live(r); err != .None {
		return err
	}
	defer leave(r)
	if r.open_hosts > 0 {
		return .In_Use
	}
	if !valid_kind(kind) || !renderer_valid(renderer) {
		return .Invalid
	}
	return install(r, []Route_Request{{kind, renderer}})
}

// register_pdf stages "pdf-page" then "pdf-book" on the same table and commits both together.
register_pdf :: proc(r: ^Registry, pdf: ^Pdf_Renderer) -> Error {
	if err := enter_live(r); err != .None {
		return err
	}
	defer leave(r)
	if r.open_hosts > 0 {
		return .In_Use
	}
	if pdf == nil || !pdf.ready {
		return .Invalid
	}
	return install(r, []Route_Request{{"pdf-page", &pdf.renderer}, {"pdf-book", &pdf.renderer}})
}

unregister :: proc(r: ^Registry, kind: string) -> Error {
	if err := enter_live(r); err != .None {
		return err
	}
	defer leave(r)
	if r.open_hosts > 0 {
		return .In_Use
	}
	if !valid_kind(kind) {
		return .Invalid
	}
	idx := find_route(r, kind)
	if idx < 0 {
		return .Missing
	}
	n := len(r.routes)
	next: []Route
	if n > 1 {
		merr: runtime.Allocator_Error
		next, merr = make([]Route, n - 1, r.allocator)
		if merr != nil {
			return .Out_Of_Memory
		}
		copy(next[:idx], r.routes[:idx])
		copy(next[idx:], r.routes[idx + 1:])
	}
	free_string(r.routes[idx].kind, r.allocator)
	delete(r.routes, r.allocator)
	r.routes = next
	return .None
}

// ---------------------------------------------------------------------------
// Notifications to distinct renderers in route order

@(private)
first_alias :: proc(r: ^Registry, i: int) -> bool {
	for j in 0 ..< i {
		if r.routes[j].renderer == r.routes[i].renderer {
			return false
		}
	}
	return true
}

@(private)
notify_document :: proc(r: ^Registry, h: Host, rev: u64, keys: []Key) {
	for route, i in r.routes {
		if route.renderer.document != nil && first_alias(r, i) {
			route.renderer.document(route.renderer.user, h, rev, keys)
		}
	}
}

@(private)
notify_release :: proc(r: ^Registry, h: Host) {
	for route, i in r.routes {
		if route.renderer.release_host != nil && first_alias(r, i) {
			route.renderer.release_host(route.renderer.user, h)
		}
	}
}

// ---------------------------------------------------------------------------
// Requests and settlement

@(private)
cancelled :: proc(req: Request) -> bool {
	return req.cancel != nil && page.cancel_token_is_cancelled(req.cancel^)
}

@(private)
check_request :: proc(req: Request) -> Error {
	if req.allocator.procedure == nil || req.width == 0 || req.height == 0 {
		return .Invalid
	}
	if u64(req.width) * u64(req.height) > u64(max(int)) / 4 {
		return .Overflow
	}
	if cancelled(req) {
		return .Cancelled
	}
	return .None
}

// normalize maps a callback's code to one the registry passes through.
@(private)
normalize :: proc(e: Error) -> Error {
	#partial switch e {
	case .Needs_Context, .Invalid_Spec, .Invalid_Source, .Unavailable, .Out_Of_Range, .Backend, .Callback, .Overflow, .Out_Of_Memory, .Cancelled:
		return e
	}
	return .Callback
}

@(private)
failure_result :: proc(e: Error) -> Result {
	reason: Placeholder_Reason
	#partial switch e {
	case .Needs_Context:
		reason = .Needs_Context
	case .Invalid_Spec:
		reason = .Invalid_Spec
	case .Invalid_Source:
		reason = .Invalid_Source
	case .Unavailable:
		reason = .Unavailable
	case .Out_Of_Range:
		reason = .Out_Of_Range
	case .Backend:
		reason = .Backend
	case .Callback:
		reason = .Callback
	case:
		return {}
	}
	return Result{tag = .Placeholder, reason = reason, label = placeholder_label(reason)}
}

@(private)
missing_result :: proc(kind: string) -> Result {
	return Result{tag = .Placeholder, reason = .Missing, label = placeholder_label(.Missing), kind = kind}
}

@(private)
finite_positive :: proc(x: f32) -> bool {
	return page.finite_f32(x) && x > 0
}

// success_valid checks a successful callback result without trusting any field.
@(private)
success_valid :: proc(res: Result, req: Request) -> bool {
	switch res.tag {
	case .Token:
		return res.pdf.bitmap.pixels == nil
	case .Pdf:
		p := res.pdf
		b := p.bitmap
		if b.width == 0 || b.height == 0 || b.pixels == nil {
			return false
		}
		cells := u64(b.width) * u64(b.height)
		if cells > u64(max(int)) / 4 || len(b.pixels) != int(cells) * 4 {
			return false
		}
		if p.lo >= p.hi || p.index < u64(p.lo) || p.index >= u64(p.hi) {
			return false
		}
		if !finite_positive(p.meta.width) || !finite_positive(p.meta.height) {
			return false
		}
		c := p.crop
		if c.x1 <= c.x0 || c.y1 <= c.y0 || c.x1 > req.width || c.y1 > req.height {
			return false
		}
		return c.x1 - c.x0 == b.width && c.y1 - c.y0 == b.height
	case .Empty, .Placeholder:
		return false
	}
	return false
}

// settle disposes of callback output and returns what the caller may publish. An explicit
// error wins over malformed output. Cancellation is rechecked before publication.
@(private)
settle :: proc(res: Result, err: Error, req: Request) -> (Result, Error) {
	out := res
	if err != .None {
		result_destroy(&out)
		e := normalize(err)
		return failure_result(e), e
	}
	if !success_valid(out, req) {
		result_destroy(&out)
		return failure_result(.Callback), .Callback
	}
	if cancelled(req) {
		result_destroy(&out)
		return {}, .Cancelled
	}
	return out, .None
}

// render dispatches directly by kind. Contextual renderers use their direct draw.
render :: proc(r: ^Registry, kind, payload: string, req: Request) -> (Result, Error) {
	if err := enter_live(r); err != .None {
		return {}, err
	}
	defer leave(r)
	if !valid_kind(kind) || !utf8.valid_string(payload) {
		return {}, .Invalid
	}
	rt := route_for(r, kind)
	if rt == nil {
		return missing_result(kind), .Missing
	}
	if err := check_request(req); err != .None {
		return {}, err
	}
	res, err := rt.draw(rt.user, kind, payload, req)
	return settle(res, err, req)
}
