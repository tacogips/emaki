#+feature dynamic-literals
#+build darwin
// ITF replay runner for odin/pdf_source/pdf.qnt.
//
// Each trace drives the real package: generated PDF bytes (odin/pdf_source/fixture, in memory,
// overwritten right after open), the real open_bytes, Page_Source_Table callbacks, cancel
// token, counting allocators and lease release calls. Actions are dispatched from `op` and the
// recorded inputs of the row (fixture, page, w, h, cancel, slot, fail) only. Every observable
// is derived from the native package after init and after each action and compared with the
// row. Nothing expected is ever copied into an actual value. Borrowed rows expire when
// q.replay returns; nothing from a row is retained.
//
// Besides the model fields, the runner checks known fixture facts that the model abstracts:
// first-block text of held text leases (re-read through the lease, also after close), image
// placement bounds and counts, and pixel samples of rendered bitmaps.
//
// Usage: pdf-replay [--mutate] TRACE.itf.json...
//   --mutate  corrupts the observed token count on the first row after init (every trace
//             with one action has such a row); success means the replay rejected it
//             (exit 0), acceptance of the mutant is a failure (exit 1).
package main

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:sync"
import pdf ".."
import fixture "../fixture"
import page "../../page"
import q "../../../vendor/raven/quint-odin"

SLOTS :: 2

// ---------------------------------------------------------------------------------------
// Counting allocator that refuses the Nth request and tracks live blocks

Counting :: struct {
	backing: runtime.Allocator,
	fail_at: int,
	count:   int,
	live:    int,
	mu:      sync.Mutex,
}

counting_make :: proc(c: ^Counting, fail_at: int) -> runtime.Allocator {
	c.backing = runtime.heap_allocator()
	c.fail_at = fail_at
	return runtime.Allocator{procedure = counting_proc, data = c}
}

counting_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	c := cast(^Counting)data
	sync.mutex_lock(&c.mu)
	defer sync.mutex_unlock(&c.mu)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		c.count += 1
		if c.fail_at != 0 && c.count == c.fail_at {
			return nil, .Out_Of_Memory
		}
		out, err := c.backing.procedure(c.backing.data, mode, size, alignment, old_memory, old_size, loc)
		if err == nil && old_memory == nil {
			c.live += 1
		}
		return out, err
	case .Free:
		if old_memory != nil {
			c.live -= 1
		}
	}
	return c.backing.procedure(c.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// ---------------------------------------------------------------------------------------
// Replay state

Held :: struct {
	held:     bool,
	kind:     int, // 0 none, 1 text, 2 images
	gen:      int, // generation of the source it came from (bookkeeping of the opens)
	fixture:  int,
	pg:       int,
	text:     page.Text_Layer_Lease,
	images:   page.Image_Region_Lease,
	counting: ^Counting,
}

// The retained outline owner of the real package, with the allocator that produced it.
Held_Outline :: struct {
	held:     bool,
	fx:       int,
	path:     string, // static literal
	result:   pdf.Outline_Result,
	counting: ^Counting,
}

State :: struct {
	started: bool,
	// Outline inputs recorded from the row, sticky like the model's, and observations.
	opath:   string, // static literal
	ofx:     int,
	obud:    string, // static literal
	ofail:   int,
	orows:   int,
	ol:      Held_Outline,
	op:      string, // static literal
	// Inputs recorded from the action rows.
	fixture: int,
	pg:      int,
	w, h:    int,
	cancel:  bool,
	slot:    int,
	fail:    string,
	// Real objects.
	source:  pdf.Source,
	gen:     int, // successful opens performed by this runner
	open_fx: int,
	tok:     page.Cancel_Token,
	tok_n:   int,
	slots:   [SLOTS]Held,
	// Observations of the real calls.
	result:  string,
	bw, bh:  int,
	plen:    int,
}

mutate_flag: bool
mutated: bool

// Releases one held lease; false when its allocator reports leftover blocks.
release_held :: proc(h: ^Held) -> bool {
	switch h.kind {
	case 1:
		page.text_layer_lease_release(&h.text)
	case 2:
		page.image_region_lease_release(&h.images)
	}
	balanced := true
	if h.counting != nil {
		if h.counting.live != 0 {
			fmt.eprintln("a released lease left", h.counting.live, "allocations behind")
			balanced = false
		}
		free(h.counting)
	}
	h^ = {}
	return balanced
}

// Releases the retained outline twice (the second call must be a no-op); false when the
// allocator reports leftover blocks or the owner is not cleared.
release_outline_held :: proc(h: ^Held_Outline) -> bool {
	balanced := true
	pdf.release_outline(&h.result)
	pdf.release_outline(&h.result)
	if h.result.items != nil || h.result.allocator.procedure != nil {
		fmt.eprintln("a released outline owner was not cleared")
		balanced = false
	}
	if h.counting != nil {
		if h.counting.live != 0 {
			fmt.eprintln("a released outline left", h.counting.live, "allocations behind")
			balanced = false
		}
		free(h.counting)
	}
	h^ = {}
	return balanced
}

destroy_state :: proc(s: ^State) {
	for i in 0 ..< SLOTS {
		release_held(&s.slots[i])
	}
	release_outline_held(&s.ol)
	pdf.close(&s.source)
	page.cancel_token_release(&s.tok)
	s^ = {}
}

sub :: proc(row: q.Row, name: string) -> (q.Row, bool) {
	r, ok := row[name].(q.Row)
	return r, ok
}

get_int :: proc(r: q.Row, name: string, lo, hi: i64) -> (int, bool) {
	n, ok := q.integer(r[name])
	if !ok || n < lo || n > hi {
		fmt.eprintln("malformed input", name)
		return 0, false
	}
	return int(n), true
}

get_str :: proc(r: q.Row, name: string) -> (string, bool) {
	v, ok := r[name].(string)
	if !ok {
		fmt.eprintln("malformed input", name)
	}
	return v, ok
}

// ---------------------------------------------------------------------------------------
// Known fixture facts, independent of the model

fixture_bytes :: proc(id: int) -> []u8 {
	switch id {
	case 0:
		return fixture.multi_page([]string{"Lean", "Second"}, 2)
	case 1:
		return fixture.images(.Repeated, 0, [4]int{0, 0, 300, 200}, false)
	case 3:
		return fixture.outlined()
	case 4:
		return fixture.encrypted(true)
	}
	junk := make([]u8, 16)
	for i in 0 ..< len(junk) {
		junk[i] = 'x'
	}
	return junk
}

fact_text :: proc(id, pg: int) -> string {
	if id == 0 {
		return "Lean" if pg == 0 else "Second"
	}
	return ""
}

near :: proc(a: u16, b: int, tol: int) -> bool {
	d := int(a) - b
	return d >= -tol && d <= tol
}

// Image placement (40,100)-(140,150) on a 300 x 200 page, unrotated and uncropped.
check_image_facts :: proc(regions: []page.Image_Region) -> bool {
	if len(regions) != 3 {
		fmt.eprintln("expected three image placements, got", len(regions))
		return false
	}
	for r, i in regions {
		if r.id != u32(i) {
			fmt.eprintln("image IDs are not sequential")
			return false
		}
	}
	first := regions[0].rect
	if !near(first.x0, 1333, 2) || !near(first.y0, 2500, 2) || !near(first.x1, 4667, 2) || !near(first.y1, 5000, 2) {
		fmt.eprintln("first image placement is off:", first)
		return false
	}
	if regions[2].rect != first {
		fmt.eprintln("a repeated placement must repeat its rectangle")
		return false
	}
	return true
}

check_bitmap_facts :: proc(bm: page.Rgba_Bitmap) -> bool {
	w, h := int(bm.width), int(bm.height)
	if len(bm.pixels) != w * h * 4 {
		fmt.eprintln("bitmap length is not packed RGBA")
		return false
	}
	// The top-left corner lies outside every drawn thing and must be opaque white.
	if bm.pixels[0] < 250 || bm.pixels[1] < 250 || bm.pixels[2] < 250 || bm.pixels[3] != 255 {
		fmt.eprintln("the top-left sample is not opaque white")
		return false
	}
	drawn := 0
	for i := 0; i < len(bm.pixels); i += 4 {
		if bm.pixels[i + 3] != 255 {
			fmt.eprintln("found a non-opaque pixel")
			return false
		}
		if bm.pixels[i] < 250 || bm.pixels[i + 1] < 250 || bm.pixels[i + 2] < 250 {
			drawn += 1
		}
	}
	if drawn == 0 {
		fmt.eprintln("the page drew nothing")
		return false
	}
	return true
}

// ---------------------------------------------------------------------------------------
// Actions

set_inputs :: proc(s: ^State, fixture_id, pg, slot: int, fail: string) {
	s.fixture, s.pg, s.slot, s.fail = fixture_id, pg, slot, fail
	s.w, s.h, s.cancel = 0, 0, false
	s.bw, s.bh, s.plen = 0, 0, 0
}

init :: proc(s: ^State, row: q.Row) -> bool {
	destroy_state(s)
	tok, res := page.cancel_token_create()
	if res != .None {
		return false
	}
	s.started = true
	s.tok = tok
	s.op = "init"
	s.open_fx = -1
	set_inputs(s, -1, -1, -1, "none")
	s.result = "none"
	s.opath, s.ofx, s.obud, s.ofail, s.orows = "none", -1, "none", 0, 0
	return true
}

act_open :: proc(s: ^State, row: q.Row) -> bool {
	rs, rok := sub(row, "s")
	if !s.started || !rok || s.source.state != nil {
		return false
	}
	id, iok := get_int(rs, "fixture", 0, 3)
	if !iok || id == 2 {
		return false
	}
	data := fixture_bytes(id)
	defer delete(data)
	src, err, res := pdf.open_bytes(data)
	// The source must not depend on the caller's storage after open returns.
	for i in 0 ..< len(data) {
		data[i] = 0xAA
	}
	if err != .None || res != .None {
		fmt.eprintln("native open refused a fixture the model accepted:", err, res)
		return false
	}
	s.source = src
	s.gen += 1
	s.open_fx = id
	s.op = "open"
	set_inputs(s, id, -1, -1, "none")
	s.result = "ok"
	return true
}

act_open_fail :: proc(s: ^State, row: q.Row) -> bool {
	if !s.started || s.source.state != nil {
		return false
	}
	data := fixture_bytes(2)
	defer delete(data)
	src, err, res := pdf.open_bytes(data)
	s.op = "open_fail"
	set_inputs(s, 2, -1, -1, "none")
	if err == .None && res == .None {
		fmt.eprintln("native open accepted bytes that are not a PDF")
		pdf.close(&src)
		return false
	}
	if src.state != nil {
		fmt.eprintln("a failed open published a source")
		return false
	}
	s.result = "invalid_document" if err == .Invalid_Document else "other"
	return true
}

act_close :: proc(s: ^State, row: q.Row) -> bool {
	if !s.started || s.source.state == nil {
		return false
	}
	pdf.close(&s.source)
	s.op = "close"
	set_inputs(s, s.open_fx, -1, -1, "none")
	s.result = "ok"
	return true
}

// The model's failure input is exactly "none" or "oom"; anything else is a malformed row.
valid_fail :: proc(fail: string) -> bool {
	if fail == "none" || fail == "oom" {
		return true
	}
	fmt.eprintln("malformed fail input", fail)
	return false
}

// Maps a resource status for an injected single refusal.
settle_resource :: proc(res: page.Resource_Error, oom: bool) -> (outcome: string, ok: bool) {
	switch res {
	case .None:
		return "", true
	case .Out_Of_Memory:
		return "oom", oom
	case .Overflow:
		return "overflow", false
	}
	return "", false
}

acquire :: proc(s: ^State, row: q.Row, images: bool) -> bool {
	rs, rok := sub(row, "s")
	if !s.started || !rok || s.source.state == nil {
		return false
	}
	sl, sok := get_int(rs, "slot", 0, SLOTS - 1)
	pg, pok := get_int(rs, "page", 0, 1_000_000)
	fail, fok := get_str(rs, "fail")
	if !sok || !pok || !fok || s.slots[sl].held {
		return false
	}
	if !valid_fail(fail) {
		return false
	}
	oom := fail == "oom"
	counting := new(Counting)
	allocator := counting_make(counting, 1 if oom else 0)
	view := pdf.page_source(s.source)
	s.op = "acquire_images" if images else "acquire_text"
	set_inputs(s, s.open_fx, pg, sl, fail)

	held := Held {
		held     = true,
		kind     = 2 if images else 1,
		gen      = s.gen,
		fixture  = s.open_fx,
		pg       = pg,
		counting = counting,
	}
	res: page.Resource_Error
	present := true
	if images {
		held.images, res = page.page_source_image_regions(view, u32(pg), allocator)
	} else {
		held.text, present, res = page.page_source_text_layer(view, u32(pg), allocator)
	}
	outcome, rok2 := settle_resource(res, oom)
	if !rok2 {
		fmt.eprintln("unexpected resource status", res)
		release_held(&held)
		return false
	}
	switch {
	case res != .None:
		// A refused allocation installs nothing and leaves nothing behind.
		s.result = outcome
		return release_held(&held)
	case !present:
		s.result = "absent"
		return release_held(&held)
	}
	s.result = "ok"
	s.slots[sl] = held
	return true
}

acquire_text :: proc(s: ^State, row: q.Row) -> bool {return acquire(s, row, false)}
acquire_images :: proc(s: ^State, row: q.Row) -> bool {return acquire(s, row, true)}

act_release :: proc(s: ^State, row: q.Row) -> bool {
	rs, rok := sub(row, "s")
	if !s.started || !rok {
		return false
	}
	sl, sok := get_int(rs, "slot", 0, SLOTS - 1)
	if !sok || !s.slots[sl].held {
		return false
	}
	if !release_held(&s.slots[sl]) {
		return false
	}
	s.op = "release"
	set_inputs(s, s.fixture, -1, sl, "none")
	s.result = "ok"
	return true
}

act_bad_page :: proc(s: ^State, row: q.Row) -> bool {
	if !s.started || s.source.state == nil {
		return false
	}
	view := pdf.page_source(s.source)
	n := page.page_source_page_count(view)
	if _, present := page.page_source_page_meta(view, n); present {
		fmt.eprintln("metadata exists one past the end")
		return false
	}
	text, has, tres := pdf.extract_page_text(s.source, n)
	if has || tres != .None || len(text) != 0 {
		fmt.eprintln("page text exists one past the end")
		return false
	}
	rects, lres := pdf.locate_text(s.source, n, "Lean")
	if len(rects) != 0 || lres != .None {
		fmt.eprintln("locations exist one past the end")
		return false
	}
	layer, lpresent, layer_res := page.page_source_text_layer(view, n)
	page.text_layer_lease_release(&layer)
	regions, ires := page.page_source_image_regions(view, n)
	empty_regions := len(regions.regions) == 0
	page.image_region_lease_release(&regions)
	if lpresent || layer_res != .None || !empty_regions || ires != .None {
		fmt.eprintln("a layer or regions exist one past the end")
		return false
	}
	_, rerr, rres := page.page_source_render(view, n, 10, 10, nil)
	if rerr.kind != .Page_Out_Of_Range || rres != .None {
		fmt.eprintln("render accepted a page one past the end")
		return false
	}
	s.op = "bad_page"
	set_inputs(s, s.open_fx, int(n), -1, "none")
	s.result = "absent"
	return true
}

act_render :: proc(s: ^State, row: q.Row) -> bool {
	rs, rok := sub(row, "s")
	if !s.started || !rok || s.source.state == nil {
		return false
	}
	pg, pok := get_int(rs, "page", 0, 1_000_000)
	w, wok := get_int(rs, "w", 0, 100_000)
	h, hok := get_int(rs, "h", 0, 100_000)
	use_token, tok_ok := rs["cancel"].(bool)
	fail, fok := get_str(rs, "fail")
	if !pok || !wok || !hok || !tok_ok || !fok {
		fmt.eprintln("malformed render inputs")
		return false
	}
	if !valid_fail(fail) {
		return false
	}
	oom := fail == "oom"
	counting: Counting
	allocator := counting_make(&counting, 1 if oom else 0)
	token := s.tok
	token_ptr: ^page.Cancel_Token = nil
	if use_token {
		token_ptr = &token
	}
	view := pdf.page_source(s.source)
	bm, rerr, res := page.page_source_render(view, u32(pg), u32(w), u32(h), token_ptr, allocator)
	s.op = "render"
	set_inputs(s, s.open_fx, pg, -1, fail)
	s.w, s.h, s.cancel = w, h, use_token
	balanced := true
	outcome: string
	switch {
	case res != .None:
		resolved, resolved_ok := settle_resource(res, oom)
		if !resolved_ok || len(bm.pixels) != 0 || rerr.kind != .None {
			fmt.eprintln("a resource failure published a result", res)
			balanced = false
		}
		outcome = resolved
	case rerr.kind == .Cancelled:
		outcome = "cancelled"
	case rerr.kind == .Page_Out_Of_Range:
		outcome = "page_out_of_range"
	case rerr.kind == .Backend:
		outcome = "backend"
		if len(rerr.message) == 0 {
			fmt.eprintln("a backend error without a diagnostic")
			balanced = false
		}
	case:
		outcome = "ok"
		s.bw, s.bh, s.plen = int(bm.width), int(bm.height), len(bm.pixels)
		if !check_bitmap_facts(bm) {
			balanced = false
		}
	}
	if rerr.kind != .None {
		if len(bm.pixels) != 0 {
			fmt.eprintln("an error published a bitmap")
			balanced = false
		}
		page.render_error_destroy(&rerr)
	}
	if len(bm.pixels) > 0 {
		page.bitmap_destroy(&bm)
	}
	if counting.live != 0 {
		fmt.eprintln("render left", counting.live, "allocations behind")
		balanced = false
	}
	s.result = outcome
	return balanced
}

act_new_token :: proc(s: ^State, row: q.Row) -> bool {
	if !s.started {
		return false
	}
	page.cancel_token_release(&s.tok)
	tok, res := page.cancel_token_create()
	if res != .None {
		return false
	}
	s.tok = tok
	s.tok_n += 1
	s.op = "new_token"
	set_inputs(s, s.fixture, -1, -1, "none")
	s.result = "ok"
	return true
}

act_cancel :: proc(s: ^State, row: q.Row) -> bool {
	if !s.started {
		return false
	}
	page.cancel_token_cancel(s.tok)
	s.op = "cancel"
	set_inputs(s, s.fixture, -1, -1, "none")
	s.result = "ok"
	return true
}

// ---------------------------------------------------------------------------------------
// Outlines

// Model budget names to the real per-call work request.
budget_of :: proc(name: string) -> (budget: u64, literal: string, ok: bool) {
	switch name {
	case "zero":
		return 0, "zero", true
	case "low":
		return 1, "low", true
	case "default":
		return 64_000_000, "default", true
	case "max":
		return max(u64), "max", true
	}
	fmt.eprintln("malformed budget", name)
	return 0, "", false
}

status_name :: proc(s: pdf.Outline_Status) -> string {
	switch s {
	case .Ok:
		return "ok"
	case .Invalid_Document:
		return "invalid_document"
	case .Locked:
		return "locked"
	case .Backend:
		return "backend"
	case .Out_Of_Memory:
		return "oom"
	case .Overflow:
		return "overflow"
	case .Entry_Limit:
		return "entry_limit"
	case .Byte_Limit:
		return "byte_limit"
	case .Work_Limit:
		return "work_limit"
	}
	return "unknown"
}

// Rows of the populated fixture compared with fixed expectations, outside the model: stable
// order, exact UTF-8 titles, depth, one-based pages and the unresolved row.
check_rows :: proc(fx: int, items: []pdf.Outline_Item) -> bool {
	for item in items {
		if len(item.title) == 0 || item.has_page != (item.page != 0) {
			fmt.eprintln("an outline row is malformed")
			return false
		}
	}
	if fx != 3 {
		return len(items) == 0
	}
	expected := fixture.OUTLINED_ROWS
	if len(items) != len(expected) {
		fmt.eprintln("outline row count", len(items))
		return false
	}
	for want, i in expected {
		got := items[i]
		if got.title != want.title || got.depth != want.depth || got.page != want.page || got.has_page != (want.page != 0) {
			fmt.eprintln("outline row", i, "differs from the fixture")
			return false
		}
	}
	return true
}

// Observed facts of a row list: count, unresolved rows, deepest depth, sum of resolved pages,
// first title and the UTF-8 length of the second title.
outline_facts :: proc(items: []pdf.Outline_Item) -> (n, unres, depth, psum, len1: int, first: string) {
	n = len(items)
	for item in items {
		if !item.has_page {
			unres += 1
		} else {
			psum += int(item.page)
		}
		depth = max(depth, int(item.depth))
	}
	if n > 0 {
		first = items[0].title
	}
	if n > 1 {
		len1 = len(items[1].title)
	}
	return
}

act_outline :: proc(s: ^State, row: q.Row) -> bool {
	rs, rok := sub(row, "s")
	if !s.started || !rok || s.ol.held {
		return false
	}
	path, pok := get_str(rs, "opath")
	fx, fok := get_int(rs, "ofx", -1, 4)
	bud_name, bok := get_str(rs, "obud")
	fail, lok := get_int(rs, "ofail", 0, 1)
	if !pok || !fok || !bok || !lok || (path != "source" && path != "bytes") {
		return false
	}
	budget, bud_lit, budok := budget_of(bud_name)
	if !budok {
		return false
	}
	path_lit := "source" if path == "source" else "bytes"
	counting := new(Counting)
	allocator := counting_make(counting, fail)
	r: pdf.Outline_Result
	status: pdf.Outline_Status
	if path_lit == "source" {
		// The model reads the fixture of the handle, also after close and before any open.
		if fx != s.open_fx {
			free(counting)
			return false
		}
		r, status = pdf.outline(s.source, budget, allocator)
	} else {
		if fx < 0 {
			free(counting)
			return false
		}
		data := fixture_bytes(fx)
		defer delete(data)
		r, status = pdf.outline_bytes(data, budget, allocator)
		// The result must not depend on the caller's storage after return.
		for i in 0 ..< len(data) {
			data[i] = 0xAA
		}
	}
	s.op = "outline"
	set_inputs(s, s.open_fx, -1, -1, "none")
	s.opath, s.ofx, s.obud, s.ofail = path_lit, fx, bud_lit, fail
	s.result = status_name(status)
	s.orows = 0
	if status != .Ok {
		// A failure is a zero owner with nothing left behind.
		balanced := r.items == nil && r.allocator.procedure == nil && counting.live == 0
		if !balanced {
			fmt.eprintln("a failed outline published or leaked", status, counting.live)
		}
		pdf.release_outline(&r)
		free(counting)
		return balanced
	}
	if !check_rows(fx, r.items) {
		pdf.release_outline(&r)
		free(counting)
		return false
	}
	s.orows = len(r.items)
	if len(r.items) == 0 {
		// No outline is an empty success that owns nothing.
		balanced := r.items == nil && counting.live == 0
		pdf.release_outline(&r)
		free(counting)
		return balanced
	}
	s.ol = Held_Outline {
		held     = true,
		fx       = fx,
		path     = path_lit,
		result   = r,
		counting = counting,
	}
	return true
}

act_release_outline :: proc(s: ^State, row: q.Row) -> bool {
	if !s.started || !s.ol.held {
		return false
	}
	ok := release_outline_held(&s.ol)
	s.op = "release_outline"
	set_inputs(s, s.open_fx, -1, -1, "none")
	s.result = "ok"
	return ok
}

// Compares the retained owner with the row, re-reading the real rows now: after close, after
// later calls and after the input bytes were overwritten.
outline_matches :: proc(row: q.Row, name: string, h: ^Held_Outline) -> bool {
	r, ok := sub(row, name)
	if !ok {
		fmt.eprintln("missing outline record", name)
		return false
	}
	n, unres, depth, psum, len1 := 0, 0, 0, 0, 0
	first, path, fx := "", "none", -1
	if h.held {
		if !check_rows(h.fx, h.result.items) {
			return false
		}
		n, unres, depth, psum, len1, first = outline_facts(h.result.items)
		path, fx = h.path, h.fx
	}
	return bool_is(r, "held", h.held) && field_is(r, "fx", i64(fx)) && str_is(r, "path", path) && field_is(r, "n", i64(n)) && field_is(r, "unres", i64(unres)) && field_is(r, "depth", i64(depth)) && field_is(r, "psum", i64(psum)) && str_is(r, "first", first) && field_is(r, "len1", i64(len1))
}

// ---------------------------------------------------------------------------------------
// Comparison

field_is :: proc(r: q.Row, name: string, actual: i64) -> bool {
	n, ok := q.integer(r[name])
	if !ok || n != actual {
		fmt.eprintln("mismatch", name, "expected", r[name], "actual", actual)
		return false
	}
	return true
}

str_is :: proc(r: q.Row, name: string, actual: string) -> bool {
	v, ok := r[name].(string)
	if !ok || v != actual {
		fmt.eprintln("mismatch", name, "expected", r[name], "actual", actual)
		return false
	}
	return true
}

bool_is :: proc(r: q.Row, name: string, actual: bool) -> bool {
	v, ok := r[name].(bool)
	if !ok || v != actual {
		fmt.eprintln("mismatch", name, "expected", r[name], "actual", actual)
		return false
	}
	return true
}

// Compares one slot with the real lease, re-reading the held data through the lease itself.
slot_matches :: proc(row: q.Row, name: string, h: ^Held) -> bool {
	r, ok := sub(row, name)
	if !ok {
		fmt.eprintln("missing slot record", name)
		return false
	}
	kind, n, txt := "none", 0, ""
	switch h.kind {
	case 1:
		kind = "text"
		n = len(h.text.layer.blocks)
		if n > 0 {
			txt = h.text.layer.blocks[0].text
		}
		// Known fixture fact, independent of the row.
		if h.held && txt != fact_text(h.fixture, h.pg) {
			fmt.eprintln("held text differs from the fixture:", txt)
			return false
		}
	case 2:
		kind = "images"
		n = len(h.images.regions)
		if h.held && h.fixture == 1 && h.pg == 0 && !check_image_facts(h.images.regions) {
			return false
		}
	}
	gen, fixture_id, pg := 0, -1, -1
	if h.held {
		gen, fixture_id, pg = h.gen, h.fixture, h.pg
	}
	return bool_is(r, "held", h.held) && field_is(r, "gen", i64(gen)) && field_is(r, "fx", i64(fixture_id)) && field_is(r, "pg", i64(pg)) && str_is(r, "kind", kind) && field_is(r, "n", i64(n)) && str_is(r, "txt", txt)
}

matches :: proc(s: ^State, row: q.Row) -> bool {
	if !s.started || !str_is(row, "op", s.op) {
		return false
	}
	rs, rok := sub(row, "s")
	if !rok {
		fmt.eprintln("missing state record")
		return false
	}
	// Inputs recorded by the actions.
	if !field_is(rs, "fixture", i64(s.fixture)) || !field_is(rs, "page", i64(s.pg)) {return false}
	if !field_is(rs, "w", i64(s.w)) || !field_is(rs, "h", i64(s.h)) || !bool_is(rs, "cancel", s.cancel) {return false}
	if !field_is(rs, "slot", i64(s.slot)) || !str_is(rs, "fail", s.fail) {return false}
	// Observations derived from the real handle, view and token.
	live := s.source.state != nil
	pages := 0
	if live {
		pages = int(page.page_source_page_count(pdf.page_source(s.source)))
	}
	if !bool_is(rs, "live", live) || !field_is(rs, "gen", i64(s.gen)) || !field_is(rs, "openFx", i64(s.open_fx)) {return false}
	tok_n := s.tok_n
	if mutate_flag && !mutated && s.op != "init" {
		mutated = true
		tok_n += 1 // the single deliberate corruption of an observed value, first row after init
	}
	if !field_is(rs, "pages", i64(pages)) || !field_is(rs, "tok", i64(tok_n)) {return false}
	if !bool_is(rs, "tokCancelled", page.cancel_token_is_cancelled(s.tok)) {return false}
	if !slot_matches(rs, "l0", &s.slots[0]) || !slot_matches(rs, "l1", &s.slots[1]) {return false}
	if !str_is(rs, "opath", s.opath) || !field_is(rs, "ofx", i64(s.ofx)) || !str_is(rs, "obud", s.obud) || !field_is(rs, "ofail", i64(s.ofail)) || !field_is(rs, "orows", i64(s.orows)) {return false}
	if !outline_matches(rs, "ol", &s.ol) {return false}
	if !str_is(rs, "result", s.result) || !field_is(rs, "bw", i64(s.bw)) || !field_is(rs, "bh", i64(s.bh)) || !field_is(rs, "plen", i64(s.plen)) {return false}
	return true
}

run :: proc() -> int {
	model := q.Model(State) {
		selector = "op",
		actions = {
			"init" = init,
			"open" = act_open,
			"open_fail" = act_open_fail,
			"close" = act_close,
			"acquire_text" = acquire_text,
			"acquire_images" = acquire_images,
			"release" = act_release,
			"bad_page" = act_bad_page,
			"render" = act_render,
			"new_token" = act_new_token,
			"cancel" = act_cancel,
			"outline" = act_outline,
			"release_outline" = act_release_outline,
		},
		matches = matches,
	}
	defer delete(model.actions)
	args := os.args[1:]
	if len(args) > 0 && args[0] == "--mutate" {
		mutate_flag = true
		args = args[1:]
	}
	if len(args) == 0 {
		fmt.eprintln("usage: pdf-replay [--mutate] TRACE.itf.json...")
		return 2
	}
	rejected := false
	for path in args {
		state: State
		ok := q.replay(model, &state, path)
		destroy_state(&state) // clean up even on divergence
		free_all(context.temp_allocator)
		if !ok {
			rejected = true
			break
		}
	}
	if mutate_flag {
		if rejected && mutated {
			fmt.println("The mutated expected value was rejected")
			return 0
		}
		fmt.eprintln("the mutated trace was not rejected (or no row after init was reached)")
		return 1
	}
	if rejected {
		return 1
	}
	fmt.println("Replayed", len(args), "traces")
	return 0
}

main :: proc() {
	os.exit(run())
}
